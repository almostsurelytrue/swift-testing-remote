#import "CSimBridge.h"
#include "CBridgeProcess.h"

#if !__has_feature(objc_arc)
#error "CSimBridge requires ARC"
#endif

#import <AppKit/AppKit.h>
#import <dlfcn.h>
#import <objc/runtime.h>

NSErrorDomain const SDBErrorDomain = @"UIDriverIOS.Bridge";

#pragma mark - Private API declarations

// Selectors on private classes, declared so the compiler can type the calls.
// Signatures come from the runtime type encodings in Xcode 27 / macOS 27.
@interface NSObject (SDBPrivateAPI)
// SimServiceContext / SimDeviceSet
+ (nullable id)sharedServiceContextForDeveloperDir:(NSString *)developerDir error:(NSError **)error;
- (nullable id)defaultDeviceSetWithError:(NSError **)error;
- (nullable id)deviceSetWithPath:(NSString *)path error:(NSError **)error;
- (NSDictionary<NSUUID *, id> *)devicesByUDID;
// SimDevice / SimDeviceType
- (NSString *)stateString;
- (id)deviceType;
- (CGSize)mainScreenSize;
- (float)mainScreenScale;
- (void)sendAccessibilityRequestAsync:(id)request
                      completionQueue:(dispatch_queue_t)queue
                    completionHandler:(void (^)(id _Nullable response))handler;
// AXPTranslator / AXPTranslationObject / AXPTranslatorResponse
+ (instancetype)sharedInstance;
+ (id)emptyResponse;
- (void)setBridgeTokenDelegate:(id)delegate;
- (void)setSupportsDelegateTokens:(BOOL)supports;
- (void)setAccessibilityEnabled:(BOOL)enabled;
- (nullable id)frontmostApplicationWithDisplayId:(unsigned int)displayId bridgeDelegateToken:(NSString *)token;
- (nullable id)objectAtPoint:(CGPoint)point displayId:(unsigned int)displayId bridgeDelegateToken:(NSString *)token;
- (nullable id)macPlatformElementFromTranslation:(id)translation;
- (id)translation;
- (void)setBridgeDelegateToken:(NSString *)token;
- (pid_t)pid;
// SimulatorKit.SimDeviceLegacyHIDClient
- (nullable instancetype)initWithDevice:(id)device error:(NSError **)error;
- (void)sendWithMessage:(void *)message
           freeWhenDone:(BOOL)freeWhenDone
        completionQueue:(dispatch_queue_t)queue
             completion:(void (^)(NSError *_Nullable error))completion;
@end

// IndigoHIDMessageForMouseNSEvent takes the screen size (d0/d1) and divides the
// points by it, and lays out both touch payloads itself. Simulator.app passes
// ratio points with a size of 1x1, so this bridge does the same. Integer
// arguments that the function compares as 64-bit values are declared 64-bit.
typedef void *_Nullable (*SDBMouseEventFn)(CGPoint *point, CGPoint *_Nullable secondPoint, uint32_t target,
                                           uint64_t eventType, CGSize size, uint64_t edge);
typedef void *_Nullable (*SDBKeyboardEventFn)(uint32_t usage, uint32_t direction);
typedef void *_Nullable (*SDBButtonEventFn)(uint32_t source, uint32_t direction, uint32_t target);

static const uint32_t SDBDigitizerTargetMainScreen = 0x32;
static const uint32_t SDBButtonTargetHardware = 0x33;
static const uint32_t SDBDirectionDown = 1;
static const uint32_t SDBDirectionUp = 2;
static const NSTimeInterval SDBRequestTimeout = 5;

static SDBMouseEventFn SDBMouseEvent;
static SDBKeyboardEventFn SDBKeyboardEvent;
static SDBButtonEventFn SDBButtonEvent;

static NSError *SDBError(SDBErrorCode code, NSString *format, ...) NS_FORMAT_FUNCTION(2, 3);
static NSError *SDBError(SDBErrorCode code, NSString *format, ...) {
  va_list args;
  va_start(args, format);
  NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
  va_end(args);
  return [NSError errorWithDomain:SDBErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey: message}];
}

static BOOL SDBWait(dispatch_semaphore_t semaphore, NSTimeInterval timeout) {
  return dispatch_semaphore_wait(semaphore, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeout * NSEC_PER_SEC))) == 0;
}

static BOOL SDBLoadFrameworks(NSString *developerDirectory, NSError **error) {
  static dispatch_once_t once;
  static NSString *failure;
  dispatch_once(&once, ^{
    NSString *simulatorKit = [developerDirectory
        stringByAppendingPathComponent:@"../SharedFrameworks/SimulatorKit.framework/SimulatorKit"];
    NSArray<NSString *> *paths = @[
      @"/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator",
      @"/System/Library/PrivateFrameworks/AccessibilityPlatformTranslation.framework/AccessibilityPlatformTranslation",
      simulatorKit.stringByStandardizingPath,
    ];
    void *simulatorKitHandle = NULL;
    for (NSString *path in paths) {
      void *handle = dlopen(path.fileSystemRepresentation, RTLD_NOW | RTLD_GLOBAL);
      if (!handle) {
        failure = [NSString stringWithFormat:@"dlopen %@: %s", path, dlerror()];
        return;
      }
      simulatorKitHandle = handle;
    }
    SDBMouseEvent = (SDBMouseEventFn)dlsym(simulatorKitHandle, "IndigoHIDMessageForMouseNSEvent");
    SDBKeyboardEvent = (SDBKeyboardEventFn)dlsym(simulatorKitHandle, "IndigoHIDMessageForKeyboardArbitrary");
    SDBButtonEvent = (SDBButtonEventFn)dlsym(simulatorKitHandle, "IndigoHIDMessageForButton");
    if (!SDBMouseEvent || !SDBKeyboardEvent || !SDBButtonEvent) {
      failure = @"SimulatorKit is missing an IndigoHIDMessageFor* function";
    }
  });
  if (failure && error) {
    *error = SDBError(SDBErrorFrameworkUnavailable, @"%@", failure);
  }
  return failure == nil;
}

#pragma mark - Translation dispatcher

/// AXPTranslator's `bridgeTokenDelegate`. AXPTranslator is a process-wide
/// singleton, so this routes each request to the right simulator by token.
@interface SDBTranslationDispatcher : NSObject
@property(nonatomic, readonly) dispatch_queue_t responseQueue;
@property(nonatomic, readonly) NSMutableDictionary<NSString *, id> *devicesByToken;
/// Tokens whose requests were abandoned because the app stopped in a debugger.
@property(nonatomic, readonly) NSMutableSet<NSString *> *interruptedTokens;
/// Tokens whose app let a request time out.
@property(nonatomic, readonly) NSMutableSet<NSString *> *unansweredTokens;
+ (instancetype)shared;
@end

static BOOL SDBIsPausedInDebugger(pid_t pid) {
  if (pid <= 0) {
    return NO;
  }
  CBPProcessInfo info = cbp_process_info(pid);
  return info.exists && info.traced && info.suspendCount > 0;
}

@implementation SDBTranslationDispatcher

+ (instancetype)shared {
  static SDBTranslationDispatcher *shared;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    Protocol *protocol = objc_getProtocol("AXPTranslationTokenDelegateHelper");
    if (protocol) {
      class_addProtocol(self, protocol);
    }
    shared = [self new];
  });
  return shared;
}

- (instancetype)init {
  if ((self = [super init])) {
    _responseQueue = dispatch_queue_create("UIDriverIOS.ax-responses", DISPATCH_QUEUE_CONCURRENT);
    _devicesByToken = [NSMutableDictionary dictionary];
    _interruptedTokens = [NSMutableSet set];
    _unansweredTokens = [NSMutableSet set];
  }
  return self;
}

/// Forgets what earlier operations with `token` ran into. Reading a tree or an
/// element takes many requests. Once one is abandoned, the rest of that
/// operation's fail at once instead of each waiting out the timeout (under the
/// lock that every simulator shares).
- (void)beginOperationForToken:(NSString *)token {
  @synchronized(self) {
    [self.interruptedTokens removeObject:token];
    [self.unansweredTokens removeObject:token];
  }
}

- (BOOL)isInterruptedForToken:(NSString *)token {
  @synchronized(self) {
    return [self.interruptedTokens containsObject:token];
  }
}

- (BOOL)isUnansweredForToken:(NSString *)token {
  @synchronized(self) {
    return [self.unansweredTokens containsObject:token];
  }
}

- (void)registerDevice:(id)device token:(NSString *)token {
  @synchronized(self) {
    self.devicesByToken[token] = device;
  }
}

- (id (^)(id))accessibilityTranslationDelegateBridgeCallbackWithToken:(NSString *)token {
  id device;
  @synchronized(self) {
    device = self.devicesByToken[token];
  }
  dispatch_queue_t queue = self.responseQueue;
  Class responseClass = NSClassFromString(@"AXPTranslatorResponse");
  return ^id(id request) {
    if (!device || [self isInterruptedForToken:token] || [self isUnansweredForToken:token]) {
      return [responseClass emptyResponse];
    }
    // Requests about an element carry the app's pid. A stopped app never
    // answers, so give up as soon as a debugger has it paused instead of
    // waiting out the timeout, and mark the result as interrupted.
    pid_t pid = [[request translation] pid];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block id response;
    [device sendAccessibilityRequestAsync:request
                          completionQueue:queue
                        completionHandler:^(id result) {
                          response = result;
                          dispatch_semaphore_signal(done);
                        }];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:SDBRequestTimeout];
    while (!SDBWait(done, 0.05)) {
      if (SDBIsPausedInDebugger(pid)) {
        @synchronized(self) {
          [self.interruptedTokens addObject:token];
        }
        return [responseClass emptyResponse];
      }
      if (deadline.timeIntervalSinceNow <= 0) {
        @synchronized(self) {
          [self.unansweredTokens addObject:token];
        }
        return [responseClass emptyResponse];
      }
    }
    return response ?: [responseClass emptyResponse];
  };
}

- (CGRect)accessibilityTranslationConvertPlatformFrameToSystem:(CGRect)rect withToken:(NSString *)token {
  // Keep iOS screen coordinates (points, top-left origin).
  return rect;
}

- (id)accessibilityTranslationRootParentWithToken:(NSString *)token {
  return nil;
}

@end

#pragma mark - Nodes

@implementation SDBAXNode

- (instancetype)init {
  if ((self = [super init])) {
    _children = @[];
    _customActions = @[];
  }
  return self;
}

@end

static NSString *_Nullable SDBStringValue(id value) {
  if (!value || value == NSNull.null) {
    return nil;
  }
  if ([value isKindOfClass:NSString.class]) {
    return value;
  }
  if ([value isKindOfClass:NSAttributedString.class]) {
    return [value string];
  }
  if ([value respondsToSelector:@selector(stringValue)]) {
    return [value stringValue];
  }
  return [value description];
}

#pragma mark - Device

/// Serializes all AXPTranslator use in the process. The translator keeps
/// shared caches, and the simulator side is cheap to queue behind.
static NSLock *SDBAccessibilityLock(void) {
  static NSLock *lock;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    lock = [NSLock new];
  });
  return lock;
}

@interface SDBDevice ()
@property(nonatomic, readonly) id simDevice;
@property(nonatomic, readonly) NSString *token;
@property(nonatomic, readonly) dispatch_queue_t hidQueue;
@property(nonatomic, strong, nullable) id hidClient;
@end

@implementation SDBDevice

+ (nullable instancetype)deviceWithUDID:(NSString *)udid
                     developerDirectory:(NSString *)developerDirectory
                          deviceSetPath:(nullable NSString *)deviceSetPath
                                  error:(NSError **)error {
  if (!SDBLoadFrameworks(developerDirectory, error)) {
    return nil;
  }
  NSError *inner;
  id context = [NSClassFromString(@"SimServiceContext") sharedServiceContextForDeveloperDir:developerDirectory
                                                                                     error:&inner];
  id deviceSet = deviceSetPath ? [context deviceSetWithPath:deviceSetPath error:&inner]
                               : [context defaultDeviceSetWithError:&inner];
  NSUUID *uuid = [[NSUUID alloc] initWithUUIDString:udid];
  id device = uuid ? [deviceSet devicesByUDID][uuid] : nil;
  if (!device) {
    if (error) {
      *error = SDBError(SDBErrorDeviceNotFound, @"No simulator with UDID %@ in %@ (%@)", udid,
                        deviceSetPath ?: @"the default device set", inner.localizedDescription ?: @"not found");
    }
    return nil;
  }
  return [[self alloc] initWithSimDevice:device udid:udid];
}

- (instancetype)initWithSimDevice:(id)simDevice udid:(NSString *)udid {
  if ((self = [super init])) {
    _simDevice = simDevice;
    _udid = [udid copy];
    _token = [NSString stringWithFormat:@"UIDriverIOS-%@", udid];
    _hidQueue = dispatch_queue_create("UIDriverIOS.hid", DISPATCH_QUEUE_SERIAL);
    [SDBTranslationDispatcher.shared registerDevice:simDevice token:_token];
  }
  return self;
}

- (NSString *)name {
  return [self.simDevice valueForKey:@"name"];
}

- (NSString *)stateString {
  return [self.simDevice stateString];
}

- (CGSize)screenSize {
  id type = [self.simDevice deviceType];
  CGSize pixels = [type mainScreenSize];
  double scale = [type mainScreenScale] ?: 1;
  return CGSizeMake(pixels.width / scale, pixels.height / scale);
}

- (double)screenScale {
  return [[self.simDevice deviceType] mainScreenScale];
}

#pragma mark Accessibility

- (id)translator {
  id translator = [NSClassFromString(@"AXPTranslator") sharedInstance];
  [translator setBridgeTokenDelegate:SDBTranslationDispatcher.shared];
  [translator setSupportsDelegateTokens:YES];
  [translator setAccessibilityEnabled:YES];
  return translator;
}

- (nullable NSAccessibilityElement *)elementForTranslation:(nullable id)translation {
  if (!translation) {
    return nil;
  }
  [translation setBridgeDelegateToken:self.token];
  NSAccessibilityElement *element = [[self translator] macPlatformElementFromTranslation:translation];
  [[element translation] setBridgeDelegateToken:self.token];
  return element;
}

- (SDBAXNode *)nodeForElement:(NSAccessibilityElement *)element remainingDepth:(NSInteger)depth {
  [[element translation] setBridgeDelegateToken:self.token];
  SDBAXNode *node = [SDBAXNode new];
  node.role = element.accessibilityRole;
  node.subrole = element.accessibilitySubrole;
  node.identifier = element.accessibilityIdentifier;
  node.label = element.accessibilityLabel;
  node.value = SDBStringValue(element.accessibilityValue);
  node.title = element.accessibilityTitle;
  node.placeholder = element.accessibilityPlaceholderValue;
  node.help = element.accessibilityHelp;
  node.frame = element.accessibilityFrame;
  node.enabled = element.isAccessibilityEnabled;
  node.selected = element.isAccessibilitySelected;
  node.focused = element.isAccessibilityFocused;
  node.pid = [[element translation] pid];
  NSMutableArray<NSString *> *actions = [NSMutableArray array];
  for (NSAccessibilityCustomAction *action in element.accessibilityCustomActions ?: @[]) {
    if (action.name) {
      [actions addObject:action.name];
    }
  }
  node.customActions = actions;
  if (depth > 0) {
    NSMutableArray<SDBAXNode *> *children = [NSMutableArray array];
    NSArray *elements = element.accessibilityChildren;
    if (elements.count == 0) {
      // Segmented controls report their segments as tabs, not children.
      elements = element.accessibilityTabs.count > 0 ? element.accessibilityTabs : element.accessibilityChildrenInNavigationOrder;
    }
    for (NSAccessibilityElement *child in elements ?: @[]) {
      [children addObject:[self nodeForElement:child remainingDepth:depth - 1]];
    }
    node.children = children;
  }
  return node;
}

/// Fails with `SDBErrorInterruptedByDebugger` if any of this operation's
/// requests was abandoned because the app stopped in a debugger.
- (BOOL)checkNotInterrupted:(NSError **)error {
  if ([SDBTranslationDispatcher.shared isInterruptedForToken:self.token]) {
    if (error) {
      *error = SDBError(SDBErrorInterruptedByDebugger, @"The app stopped in a debugger while answering");
    }
    return NO;
  }
  return YES;
}

- (nullable SDBAXNode *)frontmostApplicationWithMaxDepth:(NSInteger)maxDepth error:(NSError **)error {
  [SDBAccessibilityLock() lock];
  @try {
    [SDBTranslationDispatcher.shared beginOperationForToken:self.token];
    id translation = [[self translator] frontmostApplicationWithDisplayId:0 bridgeDelegateToken:self.token];
    NSAccessibilityElement *application = [self elementForTranslation:translation];
    if (!application) {
      if (error) {
        *error = SDBError(SDBErrorAccessibilityUnavailable,
                          @"The simulator returned no frontmost application (state: %@)", self.stateString);
      }
      return nil;
    }
    SDBAXNode *node = [self nodeForElement:application remainingDepth:maxDepth];
    if (![self checkNotInterrupted:error]) {
      return nil;
    }
    if ([SDBTranslationDispatcher.shared isUnansweredForToken:self.token]) {
      // Part of a tree would pass for all of it, with elements "gone".
      SDBAXNode *unanswered = [SDBAXNode new];
      unanswered.role = @"AXApplication";
      unanswered.pid = node.pid;
      return unanswered;
    }
    return node;
  } @finally {
    [SDBAccessibilityLock() unlock];
  }
}

- (nullable NSAccessibilityElement *)deepestElementAtPoint:(CGPoint)point {
  id translation = [[self translator] objectAtPoint:point displayId:0 bridgeDelegateToken:self.token];
  return [self elementForTranslation:translation];
}

- (nullable SDBAXNode *)elementAtPoint:(CGPoint)point error:(NSError **)error {
  [SDBAccessibilityLock() lock];
  @try {
    [SDBTranslationDispatcher.shared beginOperationForToken:self.token];
    NSAccessibilityElement *element = [self deepestElementAtPoint:point];
    if (![self checkNotInterrupted:error]) {
      return nil;
    }
    SDBAXNode *node = element ? [self nodeForElement:element remainingDepth:0] : nil;
    if (![self checkNotInterrupted:error]) {
      return nil;
    }
    BOOL unanswered = [SDBTranslationDispatcher.shared isUnansweredForToken:self.token];
    if (error && unanswered) {
      *error = SDBError(SDBErrorTimedOut, @"The app didn't say what's at (%g, %g) within %g seconds", point.x, point.y,
                        SDBRequestTimeout);
    } else if (error && !node) {
      *error = SDBError(SDBErrorNoElement, @"No element at (%g, %g)", point.x, point.y);
    }
    return unanswered ? nil : node;
  } @finally {
    [SDBAccessibilityLock() unlock];
  }
}

- (BOOL)pressElementAtPoint:(CGPoint)point error:(NSError **)error {
  [SDBAccessibilityLock() lock];
  @try {
    [SDBTranslationDispatcher.shared beginOperationForToken:self.token];
    NSAccessibilityElement *element = [self deepestElementAtPoint:point];
    if (!element || ![element accessibilityPerformPress]) {
      if (error) {
        *error = SDBError(SDBErrorAccessibilityUnavailable, @"Couldn't press the element at (%g, %g)", point.x,
                          point.y);
      }
      return NO;
    }
    return YES;
  } @finally {
    [SDBAccessibilityLock() unlock];
  }
}

#pragma mark HID

- (nullable id)hidClientWithError:(NSError **)error {
  @synchronized(self) {
    if (!self.hidClient) {
      Class clientClass = NSClassFromString(@"_TtC12SimulatorKit24SimDeviceLegacyHIDClient");
      NSError *inner;
      self.hidClient = [[clientClass alloc] initWithDevice:self.simDevice error:&inner];
      if (!self.hidClient && error) {
        *error = SDBError(SDBErrorHIDUnavailable, @"Couldn't connect to the simulator's HID system: %@",
                          inner.localizedDescription ?: @"SimDeviceLegacyHIDClient unavailable");
      }
    }
    return self.hidClient;
  }
}

/// Sends a calloc'd Indigo message. SimulatorKit frees it.
- (BOOL)sendMessage:(void *)message error:(NSError **)error {
  id client = [self hidClientWithError:error];
  if (!client) {
    free(message);
    return NO;
  }
  dispatch_semaphore_t done = dispatch_semaphore_create(0);
  __block NSError *sendError;
  [client sendWithMessage:message
             freeWhenDone:YES
          completionQueue:self.hidQueue
               completion:^(NSError *result) {
                 sendError = result;
                 dispatch_semaphore_signal(done);
               }];
  if (!SDBWait(done, SDBRequestTimeout)) {
    sendError = SDBError(SDBErrorTimedOut, @"The simulator didn't acknowledge a HID event");
  }
  if (sendError && error) {
    *error = sendError;
  }
  return sendError == nil;
}

- (BOOL)sendTouchPhase:(SDBTouchPhase)phase atPoint:(CGPoint)point error:(NSError **)error {
  CGSize screen = self.screenSize;
  CGPoint ratio = CGPointMake(point.x / screen.width, point.y / screen.height);
  uint64_t eventType = phase == SDBTouchPhaseDown ? NSEventTypeLeftMouseDown
                       : phase == SDBTouchPhaseUp ? NSEventTypeLeftMouseUp
                                                  : NSEventTypeLeftMouseDragged;
  void *message = SDBMouseEvent(&ratio, NULL, SDBDigitizerTargetMainScreen, eventType, CGSizeMake(1, 1), 0);
  if (!message) {
    // SimulatorKit drops moves less than 16ms after the previous event.
    return YES;
  }
  return [self sendMessage:message error:error];
}

- (BOOL)sendTouchPhase:(SDBTouchPhase)phase
               atPoint:(CGPoint)point
           secondPoint:(CGPoint)secondPoint
                 error:(NSError **)error {
  CGSize screen = self.screenSize;
  CGPoint first = CGPointMake(point.x / screen.width, point.y / screen.height);
  CGPoint second = CGPointMake(secondPoint.x / screen.width, secondPoint.y / screen.height);
  uint64_t eventType = phase == SDBTouchPhaseDown ? NSEventTypeLeftMouseDown
                       : phase == SDBTouchPhaseUp ? NSEventTypeLeftMouseUp
                                                  : NSEventTypeLeftMouseDragged;
  void *message = SDBMouseEvent(&first, &second, SDBDigitizerTargetMainScreen, eventType, CGSizeMake(1, 1), 0);
  if (!message) {
    return YES;
  }
  return [self sendMessage:message error:error];
}

- (BOOL)adjustElementAtPoint:(CGPoint)point steps:(NSInteger)steps error:(NSError **)error {
  [SDBAccessibilityLock() lock];
  @try {
    [SDBTranslationDispatcher.shared beginOperationForToken:self.token];
    NSAccessibilityElement *element = [self deepestElementAtPoint:point];
    if (!element) {
      if (error) {
        *error = SDBError(SDBErrorAccessibilityUnavailable, @"No element at (%g, %g)", point.x, point.y);
      }
      return NO;
    }
    for (NSInteger i = 0; i < labs(steps); i++) {
      BOOL done = steps > 0 ? [element accessibilityPerformIncrement] : [element accessibilityPerformDecrement];
      if (!done) {
        if (error) {
          *error = SDBError(SDBErrorAccessibilityUnavailable, @"The element at (%g, %g) can't be adjusted", point.x, point.y);
        }
        return NO;
      }
    }
    return YES;
  } @finally {
    [SDBAccessibilityLock() unlock];
  }
}

- (BOOL)sendKeyUsage:(uint32_t)usage down:(BOOL)down error:(NSError **)error {
  void *message = SDBKeyboardEvent(usage, down ? SDBDirectionDown : SDBDirectionUp);
  return message && [self sendMessage:message error:error];
}

- (BOOL)sendHardwareButton:(SDBHardwareButton)button down:(BOOL)down error:(NSError **)error {
  uint32_t source;
  switch (button) {
    case SDBHardwareButtonHome: source = 0x0; break;
    case SDBHardwareButtonLock: source = 0x1; break;
    case SDBHardwareButtonSide: source = 0xbb8; break;
    case SDBHardwareButtonSiri: source = 0x400002; break;
    case SDBHardwareButtonApplePay: source = 0x1f4; break;
  }
  void *message = SDBButtonEvent(source, down ? SDBDirectionDown : SDBDirectionUp, SDBButtonTargetHardware);
  return message && [self sendMessage:message error:error];
}

@end
