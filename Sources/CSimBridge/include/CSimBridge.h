// Objective-C glue over the private frameworks that drive a simulator without
// XCTest:
//
// - CoreSimulator (`SimServiceContext`, `SimDevice`): finds a device in-process.
// - AccessibilityPlatformTranslation (`AXPTranslator`): turns the simulated
//   app's iOS accessibility tree into macOS-style elements. Requests travel to
//   the simulator over `-[SimDevice sendAccessibilityRequestAsync:...]`.
// - SimulatorKit (`SimDeviceLegacyHIDClient`, `IndigoHIDMessageFor*`): sends
//   touch, keyboard, and hardware-button events to the simulator's HID system.
//
// Every call here blocks until the simulator answers or a timeout passes, so
// call them from a dedicated queue, never from Swift's cooperative pool.

#import <TargetConditionals.h>

#if !TARGET_OS_OSX
#error "UIDriverIOS drives simulators from the Mac. Build and test it for macOS (in Xcode, choose My Mac as the destination)."
#endif

#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSErrorDomain const SDBErrorDomain;

typedef NS_ERROR_ENUM(SDBErrorDomain, SDBErrorCode) {
  SDBErrorFrameworkUnavailable = 1,
  SDBErrorDeviceNotFound = 2,
  SDBErrorAccessibilityUnavailable = 3,
  SDBErrorHIDUnavailable = 4,
  SDBErrorTimedOut = 5,
  /// The app stopped in a debugger while answering, so the result would be incomplete.
  SDBErrorInterruptedByDebugger = 6,
  /// Nothing accessible is at the point asked about.
  SDBErrorNoElement = 7,
};

typedef NS_ENUM(NSInteger, SDBTouchPhase) {
  SDBTouchPhaseDown,
  SDBTouchPhaseMove,
  SDBTouchPhaseUp,
};

typedef NS_ENUM(NSInteger, SDBHardwareButton) {
  SDBHardwareButtonHome,
  SDBHardwareButtonLock,
  SDBHardwareButtonSide,
  SDBHardwareButtonSiri,
  SDBHardwareButtonApplePay,
};

/// One accessibility element, read out of the simulator into plain values.
@interface SDBAXNode : NSObject
@property(nonatomic, copy, nullable) NSString *role;
@property(nonatomic, copy, nullable) NSString *subrole;
@property(nonatomic, copy, nullable) NSString *identifier;
@property(nonatomic, copy, nullable) NSString *label;
@property(nonatomic, copy, nullable) NSString *value;
@property(nonatomic, copy, nullable) NSString *title;
@property(nonatomic, copy, nullable) NSString *placeholder;
@property(nonatomic, copy, nullable) NSString *help;
@property(nonatomic) CGRect frame;
@property(nonatomic) BOOL enabled;
@property(nonatomic) BOOL selected;
@property(nonatomic) BOOL focused;
@property(nonatomic) pid_t pid;
@property(nonatomic, copy) NSArray<NSString *> *customActions;
@property(nonatomic, copy) NSArray<SDBAXNode *> *children;
@end

/// An in-process handle to one CoreSimulator device.
@interface SDBDevice : NSObject

/// Loads the private frameworks from `developerDirectory` (the output of
/// `xcode-select -p`) and finds the device with `udid` in the device set at
/// `deviceSetPath`, or in CoreSimulator's default set if it's nil.
+ (nullable instancetype)deviceWithUDID:(NSString *)udid
                     developerDirectory:(NSString *)developerDirectory
                          deviceSetPath:(nullable NSString *)deviceSetPath
                                  error:(NSError **)error;

@property(nonatomic, readonly, copy) NSString *udid;
@property(nonatomic, readonly, copy) NSString *name;
@property(nonatomic, readonly, copy) NSString *stateString;
/// Main screen size in points (the coordinate space of `SDBAXNode.frame`).
@property(nonatomic, readonly) CGSize screenSize;
@property(nonatomic, readonly) double screenScale;

/// The frontmost application's accessibility tree, `maxDepth` levels deep.
/// Returns nil with `SDBErrorAccessibilityUnavailable` when no app is frontmost
/// or the simulator isn't answering, and with `SDBErrorInterruptedByDebugger`
/// when the app stopped in a debugger partway through. If the app stops
/// answering partway through, returns a bare application with no children
/// rather than part of the tree.
- (nullable SDBAXNode *)frontmostApplicationWithMaxDepth:(NSInteger)maxDepth
                                                   error:(NSError **)error;

/// The deepest accessibility element at `point` (in points), without children.
/// Returns nil with `SDBErrorNoElement` when there's none, and with
/// `SDBErrorTimedOut` when the app doesn't answer.
- (nullable SDBAXNode *)elementAtPoint:(CGPoint)point error:(NSError **)error;

/// Performs the default accessibility action (AXPress / accessibilityActivate)
/// on the deepest element at `point`, without synthesizing a touch.
- (BOOL)pressElementAtPoint:(CGPoint)point error:(NSError **)error;

/// One touch event for a single finger at `point` (in points).
- (BOOL)sendTouchPhase:(SDBTouchPhase)phase atPoint:(CGPoint)point error:(NSError **)error;

/// One touch event for two fingers at once (in points), for pinches,
/// rotations, and two-finger taps.
- (BOOL)sendTouchPhase:(SDBTouchPhase)phase
               atPoint:(CGPoint)point
           secondPoint:(CGPoint)secondPoint
                 error:(NSError **)error;

/// Increments (positive `steps`) or decrements the adjustable element at
/// `point` through accessibility (AXIncrement / AXDecrement), without a touch.
- (BOOL)adjustElementAtPoint:(CGPoint)point steps:(NSInteger)steps error:(NSError **)error;

/// One key event. `usage` is a USB HID keyboard usage (page 0x07) code.
- (BOOL)sendKeyUsage:(uint32_t)usage down:(BOOL)down error:(NSError **)error;

- (BOOL)sendHardwareButton:(SDBHardwareButton)button down:(BOOL)down error:(NSError **)error;

@end

NS_ASSUME_NONNULL_END
