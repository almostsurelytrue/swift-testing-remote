package dev.uidriver.agent;

import android.accessibilityservice.AccessibilityServiceInfo;
import android.app.UiAutomation;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.Point;
import android.graphics.Rect;
import android.hardware.display.DisplayManager;
import android.net.LocalServerSocket;
import android.net.LocalSocket;
import android.os.Bundle;
import android.os.SystemClock;
import android.util.Log;
import android.util.Xml;
import android.view.Display;
import android.view.InputDevice;
import android.view.InputEvent;
import android.view.KeyCharacterMap;
import android.view.KeyEvent;
import android.view.MotionEvent;
import android.view.accessibility.AccessibilityNodeInfo;
import android.view.accessibility.AccessibilityWindowInfo;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import org.json.JSONArray;
import java.io.BufferedOutputStream;
import java.io.BufferedReader;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.TimeoutException;
import org.json.JSONObject;
import org.xmlpull.v1.XmlSerializer;

/**
 * Serves UIDriver's requests over an abstract local socket, which the host
 * reaches with `adb forward tcp:0 localabstract:<socket>`.
 *
 * <p>Each request is one line of JSON with a `command`. Each response is a
 * header line, `ok <length>` or `error <length>`, followed by that many bytes:
 * the payload, or an error message. Requests on one connection are answered
 * in order. Requests from all connections are performed one at a time.
 */
final class Agent {
  private static final byte[] EMPTY = new byte[0];

  private final Context context;
  private final UiAutomation automation;
  private final String socketName;
  private final long idleExitMillis;
  private final Runnable onExit;
  private final Object performing = new Object();
  private volatile long lastRequest = SystemClock.uptimeMillis();
  private volatile boolean exiting;

  Agent(Context context, UiAutomation automation, String socketName, long idleExitMillis, Runnable onExit) {
    this.context = context;
    this.automation = automation;
    this.socketName = socketName;
    this.idleExitMillis = idleExitMillis;
    this.onExit = onExit;
    // Lets getWindows() report every window, so system dialogs over the app
    // can be read and answered.
    AccessibilityServiceInfo info = automation.getServiceInfo();
    if (info != null) {
      info.flags |= AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS;
      automation.setServiceInfo(info);
    }
  }

  /** Accepts connections until the agent exits. */
  void serve() throws IOException {
    // Throws if the name is taken: another agent is already serving it.
    LocalServerSocket server = new LocalServerSocket(socketName);
    Log.i(AgentInstrumentation.TAG, "Serving on @" + socketName + " as " + version());
    Thread watchdog = new Thread(() -> {
      while (!exiting) {
        SystemClock.sleep(5_000);
        if (SystemClock.uptimeMillis() - lastRequest > idleExitMillis) {
          Log.i(AgentInstrumentation.TAG, "No requests for " + idleExitMillis / 1000 + " s, exiting");
          exit();
        }
      }
    }, "watchdog");
    watchdog.setDaemon(true);
    watchdog.start();
    while (!exiting) {
      LocalSocket socket = server.accept();
      Thread connection = new Thread(() -> handle(socket), "connection");
      connection.setDaemon(true);
      connection.start();
    }
  }

  private void exit() {
    if (!exiting) {
      exiting = true;
      // Ends the instrumentation. The system then stops this process.
      onExit.run();
    }
  }

  private void handle(LocalSocket socket) {
    try (LocalSocket connection = socket) {
      BufferedReader reader = new BufferedReader(new InputStreamReader(connection.getInputStream(), StandardCharsets.UTF_8));
      OutputStream out = new BufferedOutputStream(connection.getOutputStream(), 64 * 1024);
      String line;
      while ((line = reader.readLine()) != null) {
        lastRequest = SystemClock.uptimeMillis();
        String status = "ok";
        byte[] payload;
        String command = "?";
        try {
          JSONObject request = new JSONObject(line);
          command = request.getString("command");
          synchronized (performing) {
            payload = perform(command, request);
          }
        } catch (Throwable error) {
          Log.w(AgentInstrumentation.TAG, command + " failed", error);
          status = "error";
          String message = error.getMessage();
          payload = (message == null ? error.toString() : message).getBytes(StandardCharsets.UTF_8);
        }
        out.write((status + " " + payload.length + "\n").getBytes(StandardCharsets.UTF_8));
        out.write(payload);
        out.flush();
        if (command.equals("stop")) {
          exit();
        }
      }
    } catch (IOException ignored) {
      // The host went away.
    }
  }

  private byte[] perform(String command, JSONObject request) throws Exception {
    switch (command) {
      case "ping":
        return version().getBytes(StandardCharsets.UTF_8);
      case "snapshot":
        return snapshot(request.optInt("maxDepth", 64), request.optLong("idleMillis", 150), request.optLong("idleTimeoutMillis", 3000));
      case "tap":
        tap((float) request.getDouble("x"), (float) request.getDouble("y"), request.optLong("holdMillis", 50));
        return EMPTY;
      case "drag":
        drag((float) request.getDouble("x1"), (float) request.getDouble("y1"),
            (float) request.getDouble("x2"), (float) request.getDouble("y2"), request.optLong("durationMillis", 200));
        return EMPTY;
      case "type":
        type(request.getString("text"));
        return EMPTY;
      case "key":
        key(request.getInt("code"), request.optInt("meta", 0), request.optInt("repeat", 1));
        return EMPTY;
      case "activate":
        activate((float) request.getDouble("x"), (float) request.getDouble("y"));
        return EMPTY;
      case "screenshot":
        return screenshot();
      case "windows":
        return windows(request.optInt("maxDepth", 64), request.optLong("idleMillis", 150), request.optLong("idleTimeoutMillis", 3000));
      case "gesture":
        gesture(request.getJSONArray("fingers"), request.optLong("durationMillis", 300));
        return EMPTY;
      case "setProgress":
        return bytes(setProgress((float) request.getDouble("x"), (float) request.getDouble("y"), (float) request.getDouble("position")));
      case "adjust":
        adjust((float) request.getDouble("x"), (float) request.getDouble("y"), request.getInt("steps"));
        return EMPTY;
      case "getClipboard":
        return getClipboard().getBytes(StandardCharsets.UTF_8);
      case "setClipboard":
        setClipboard(request.getString("text"));
        return EMPTY;
      case "rotation":
        return Integer.toString(rotation()).getBytes(StandardCharsets.UTF_8);
      case "setRotation":
        setRotation(request.getInt("rotation"));
        return EMPTY;
      case "stop":
        return EMPTY;
      default:
        throw new IllegalArgumentException("Unknown command: " + command);
    }
  }

  /** The APK's version name, which the host sets to a hash of the agent's sources. */
  private String version() {
    try {
      return context.getPackageManager().getPackageInfo(context.getPackageName(), 0).versionName;
    } catch (Exception error) {
      return "unknown";
    }
  }

  // Screen contents

  /**
   * The active window, in the XML `uiautomator dump` writes, after the UI has
   * been idle (no accessibility events) for `idleMillis`. `uiautomator dump`
   * waits for a full second of idle and reconnects UiAutomation each time.
   * With animations off, a short idle window is enough.
   */
  private byte[] snapshot(int maxDepth, long idleMillis, long idleTimeoutMillis) throws IOException {
    if (idleMillis > 0) {
      try {
        automation.waitForIdle(idleMillis, idleTimeoutMillis);
      } catch (TimeoutException busy) {
        // Something keeps changing (a spinner, say). Describe it as it is.
      }
    }
    // A retained UiAutomation connection can cache a retired Compose subtree.
    // Fetch a fresh public accessibility tree for each snapshot, as a reconnect
    // would, without reconnecting the input transport.
    if (android.os.Build.VERSION.SDK_INT >= 34) automation.clearCache();
    AccessibilityNodeInfo root = automation.getRootInActiveWindow();
    Display display = context.getSystemService(DisplayManager.class).getDisplay(Display.DEFAULT_DISPLAY);
    Point size = new Point();
    display.getRealSize(size);
    Rect screen = new Rect(0, 0, size.x, size.y);

    ByteArrayOutputStream out = new ByteArrayOutputStream(64 * 1024);
    XmlSerializer xml = Xml.newSerializer();
    xml.setOutput(out, "UTF-8");
    xml.startDocument("UTF-8", true);
    xml.startTag("", "hierarchy");
    xml.attribute("", "rotation", Integer.toString(display.getRotation()));
    if (root != null) {
      dump(xml, root, 0, screen, maxDepth);
    }
    xml.endTag("", "hierarchy");
    xml.endDocument();
    return out.toByteArray();
  }

  /** One node and, `depth` levels down, its visible children, as `uiautomator dump` writes them. */
  private static void dump(XmlSerializer xml, AccessibilityNodeInfo node, int index, Rect screen, int depth) throws IOException {
    xml.startTag("", "node");
    xml.attribute("", "index", Integer.toString(index));
    attribute(xml, "text", node.getText());
    attribute(xml, "resource-id", node.getViewIdResourceName());
    // Compose publishes testTag as public accessibility extra data even when
    // the app does not opt into testTagsAsResourceId. Request the data through
    // the service API. Never reach into Compose's internal semantics tree.
    String testTagKey = "androidx.compose.ui.semantics.testTag";
    if (node.getAvailableExtraData().contains(testTagKey)) {
      node.refreshWithExtraData(testTagKey, new android.os.Bundle());
    }
    attribute(xml, "test-tag", node.getExtras().getCharSequence(testTagKey));
    attribute(xml, "class", node.getClassName());
    attribute(xml, "package", node.getPackageName());
    attribute(xml, "content-desc", node.getContentDescription());
    attribute(xml, "checkable", node.isCheckable());
    attribute(xml, "checked", node.isChecked());
    attribute(xml, "clickable", node.isClickable());
    attribute(xml, "enabled", node.isEnabled());
    attribute(xml, "focusable", node.isFocusable());
    attribute(xml, "focused", node.isFocused());
    attribute(xml, "scrollable", node.isScrollable());
    attribute(xml, "long-clickable", node.isLongClickable());
    attribute(xml, "password", node.isPassword());
    attribute(xml, "selected", node.isSelected());
    xml.attribute("", "bounds", visibleBounds(node, screen).toShortString());
    xml.attribute("", "drawing-order", Integer.toString(node.getDrawingOrder()));
    attribute(xml, "hint", node.getHintText());
    AccessibilityNodeInfo.RangeInfo range = node.getRangeInfo();
    if (range != null) {
      xml.attribute("", "range-min", Float.toString(range.getMin()));
      xml.attribute("", "range-max", Float.toString(range.getMax()));
      xml.attribute("", "range-current", Float.toString(range.getCurrent()));
    }
    if (depth > 1) {
      for (int i = 0; i < node.getChildCount(); i++) {
        AccessibilityNodeInfo child = node.getChild(i);
        if (child != null && child.isVisibleToUser()) {
          dump(xml, child, i, screen, depth - 1);
        }
      }
    }
    xml.endTag("", "node");
  }

  private static Rect visibleBounds(AccessibilityNodeInfo node, Rect screen) {
    Rect bounds = new Rect();
    node.getBoundsInScreen(bounds);
    if (!bounds.intersect(screen)) {
      bounds.setEmpty();
    }
    return bounds;
  }

  private static void attribute(XmlSerializer xml, String name, boolean value) throws IOException {
    xml.attribute("", name, value ? "true" : "false");
  }

  /** Writes `value`, replacing characters XML can't carry with "." as `uiautomator dump` does. */
  private static void attribute(XmlSerializer xml, String name, CharSequence value) throws IOException {
    if (value == null) {
      xml.attribute("", name, "");
      return;
    }
    StringBuilder text = new StringBuilder(value.length());
    for (int i = 0; i < value.length(); i++) {
      char c = value.charAt(i);
      boolean control = c < 0x20 && c != '\t' && c != '\n' && c != '\r';
      text.append(control || c == 0xFFFE || c == 0xFFFF ? '.' : c);
    }
    xml.attribute("", name, text.toString());
  }

  /**
   * Every window on screen, bottom first, so later windows are on top: the
   * app's, and any system dialog, keyboard, or overlay above it.
   */
  private byte[] windows(int maxDepth, long idleMillis, long idleTimeoutMillis) throws IOException {
    if (idleMillis > 0) {
      try {
        automation.waitForIdle(idleMillis, idleTimeoutMillis);
      } catch (TimeoutException busy) {
        // Describe it as it is.
      }
    }
    if (android.os.Build.VERSION.SDK_INT >= 34) automation.clearCache();
    List<AccessibilityWindowInfo> windows = new ArrayList<>(automation.getWindows());
    // getWindows() lists the topmost window first.
    Collections.reverse(windows);
    Display display = context.getSystemService(DisplayManager.class).getDisplay(Display.DEFAULT_DISPLAY);
    Point size = new Point();
    display.getRealSize(size);
    Rect screen = new Rect(0, 0, size.x, size.y);
    ByteArrayOutputStream out = new ByteArrayOutputStream(64 * 1024);
    XmlSerializer xml = Xml.newSerializer();
    xml.setOutput(out, "UTF-8");
    xml.startDocument("UTF-8", true);
    xml.startTag("", "hierarchy");
    xml.attribute("", "rotation", Integer.toString(display.getRotation()));
    xml.attribute("", "windows", "true");
    int index = 0;
    for (AccessibilityWindowInfo window : windows) {
      AccessibilityNodeInfo root = window.getRoot();
      if (root != null) {
        dump(xml, root, index++, screen, maxDepth);
      }
    }
    xml.endTag("", "hierarchy");
    xml.endDocument();
    return out.toByteArray();
  }

  private byte[] screenshot() {
    Bitmap bitmap = automation.takeScreenshot();
    if (bitmap == null) {
      throw new IllegalStateException("The system didn't return a screenshot");
    }
    ByteArrayOutputStream out = new ByteArrayOutputStream(512 * 1024);
    bitmap.compress(Bitmap.CompressFormat.PNG, 100, out);
    bitmap.recycle();
    return out.toByteArray();
  }

  // Input, in screen pixels

  private void tap(float x, float y, long holdMillis) {
    long down = SystemClock.uptimeMillis();
    inject(touch(down, down, MotionEvent.ACTION_DOWN, x, y));
    if (holdMillis > 0) {
      SystemClock.sleep(holdMillis);
    }
    inject(touch(down, SystemClock.uptimeMillis(), MotionEvent.ACTION_UP, x, y));
  }

  /** Moves every ~10 ms along a straight line. */
  private void drag(float x1, float y1, float x2, float y2, long durationMillis) {
    long down = SystemClock.uptimeMillis();
    inject(touch(down, down, MotionEvent.ACTION_DOWN, x1, y1));
    int steps = (int) Math.max(2, durationMillis / 10);
    for (int step = 1; step <= steps; step++) {
      long wait = down + durationMillis * step / steps - SystemClock.uptimeMillis();
      if (wait > 0) {
        SystemClock.sleep(wait);
      }
      float progress = (float) step / steps;
      inject(touch(down, SystemClock.uptimeMillis(), MotionEvent.ACTION_MOVE, x1 + (x2 - x1) * progress, y1 + (y2 - y1) * progress));
    }
    inject(touch(down, SystemClock.uptimeMillis(), MotionEvent.ACTION_UP, x2, y2));
  }

  /**
   * One gesture with several fingers: `fingers` holds one path per finger,
   * each the same number of [x, y] samples spread over `durationMillis`.
   * Fingers go down in order at the first sample and lift in reverse at the last.
   */
  private void gesture(JSONArray fingers, long durationMillis) throws Exception {
    int count = fingers.length();
    int samples = fingers.getJSONArray(0).length();
    float[][] xs = new float[count][samples];
    float[][] ys = new float[count][samples];
    for (int f = 0; f < count; f++) {
      JSONArray path = fingers.getJSONArray(f);
      for (int s = 0; s < samples; s++) {
        JSONArray point = path.getJSONArray(s);
        xs[f][s] = (float) point.getDouble(0);
        ys[f][s] = (float) point.getDouble(1);
      }
    }
    long down = SystemClock.uptimeMillis();
    for (int f = 0; f < count; f++) {
      int action = f == 0 ? MotionEvent.ACTION_DOWN : MotionEvent.ACTION_POINTER_DOWN | (f << MotionEvent.ACTION_POINTER_INDEX_SHIFT);
      inject(pointers(down, SystemClock.uptimeMillis(), action, xs, ys, 0, f + 1));
    }
    for (int s = 1; s < samples; s++) {
      long wait = down + durationMillis * s / Math.max(1, samples - 1) - SystemClock.uptimeMillis();
      if (wait > 0) {
        SystemClock.sleep(wait);
      }
      inject(pointers(down, SystemClock.uptimeMillis(), MotionEvent.ACTION_MOVE, xs, ys, s, count));
    }
    for (int f = count - 1; f >= 0; f--) {
      int action = f == 0 ? MotionEvent.ACTION_UP : MotionEvent.ACTION_POINTER_UP | (f << MotionEvent.ACTION_POINTER_INDEX_SHIFT);
      inject(pointers(down, SystemClock.uptimeMillis(), action, xs, ys, samples - 1, f + 1));
    }
  }

  private static MotionEvent pointers(long downTime, long eventTime, int action, float[][] xs, float[][] ys, int sample, int count) {
    MotionEvent.PointerProperties[] properties = new MotionEvent.PointerProperties[count];
    MotionEvent.PointerCoords[] coords = new MotionEvent.PointerCoords[count];
    for (int f = 0; f < count; f++) {
      properties[f] = new MotionEvent.PointerProperties();
      properties[f].id = f;
      properties[f].toolType = MotionEvent.TOOL_TYPE_FINGER;
      coords[f] = new MotionEvent.PointerCoords();
      coords[f].x = xs[f][sample];
      coords[f].y = ys[f][sample];
      coords[f].pressure = 1;
      coords[f].size = 1;
    }
    return MotionEvent.obtain(downTime, eventTime, action, count, properties, coords, 0, 0, 1, 1, 0, 0, InputDevice.SOURCE_TOUCHSCREEN, 0);
  }

  private static byte[] bytes(boolean value) {
    return (value ? "true" : "false").getBytes(StandardCharsets.UTF_8);
  }

  /** The nearest node at the point (or above it) with a range: a slider or progress bar. */
  private AccessibilityNodeInfo rangeNode(float x, float y) {
    AccessibilityNodeInfo node = deepest(automation.getRootInActiveWindow(), (int) x, (int) y);
    while (node != null && node.getRangeInfo() == null) {
      node = node.getParent();
    }
    return node;
  }

  /** Sets a slider's value through accessibility. Returns false if it takes no exact value. */
  private boolean setProgress(float x, float y, float position) {
    AccessibilityNodeInfo node = rangeNode(x, y);
    if (node == null || !node.getActionList().contains(AccessibilityNodeInfo.AccessibilityAction.ACTION_SET_PROGRESS)) {
      return false;
    }
    AccessibilityNodeInfo.RangeInfo range = node.getRangeInfo();
    Bundle arguments = new Bundle();
    arguments.putFloat(AccessibilityNodeInfo.ACTION_ARGUMENT_PROGRESS_VALUE, range.getMin() + (range.getMax() - range.getMin()) * position);
    return node.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_SET_PROGRESS.getId(), arguments);
  }

  /** Steps an adjustable element forward (positive) or back through accessibility. */
  private void adjust(float x, float y, int steps) {
    AccessibilityNodeInfo node = rangeNode(x, y);
    if (node == null) {
      node = deepest(automation.getRootInActiveWindow(), (int) x, (int) y);
    }
    while (node != null && !node.isScrollable() && node.getRangeInfo() == null) {
      node = node.getParent();
    }
    if (node == null) {
      throw new IllegalStateException("Nothing adjustable at " + (int) x + "," + (int) y);
    }
    int action = steps > 0 ? AccessibilityNodeInfo.ACTION_SCROLL_FORWARD : AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD;
    for (int i = 0; i < Math.abs(steps); i++) {
      if (!node.performAction(action)) {
        throw new IllegalStateException("The element at " + (int) x + "," + (int) y + " didn't adjust");
      }
    }
  }

  /**
   * The clipboard's text. Apps in the background can't read the clipboard, so
   * this borrows the shell's permissions for the moment.
   */
  private String getClipboard() {
    automation.adoptShellPermissionIdentity();
    try {
      ClipboardManager clipboard = context.getSystemService(ClipboardManager.class);
      ClipData clip = clipboard.getPrimaryClip();
      if (clip == null || clip.getItemCount() == 0) {
        return "";
      }
      CharSequence text = clip.getItemAt(0).coerceToText(context);
      return text == null ? "" : text.toString();
    } finally {
      automation.dropShellPermissionIdentity();
    }
  }

  private void setClipboard(String text) {
    automation.adoptShellPermissionIdentity();
    try {
      context.getSystemService(ClipboardManager.class).setPrimaryClip(ClipData.newPlainText("UIDriver", text));
    } finally {
      automation.dropShellPermissionIdentity();
    }
  }

  /** `Surface.ROTATION_*`: 0, 1 (90), 2 (180), 3 (270). */
  private int rotation() {
    return context.getSystemService(DisplayManager.class).getDisplay(Display.DEFAULT_DISPLAY).getRotation();
  }

  /** Freezes the display at a `Surface.ROTATION_*` value (UiAutomation's freeze constants are the same numbers). */
  private void setRotation(int rotation) {
    if (!automation.setRotation(rotation)) {
      throw new IllegalStateException("The display didn't rotate to " + rotation);
    }
    long deadline = SystemClock.uptimeMillis() + 3000;
    while (rotation() != rotation && SystemClock.uptimeMillis() < deadline) {
      SystemClock.sleep(50);
    }
  }

  private static MotionEvent touch(long downTime, long eventTime, int action, float x, float y) {
    MotionEvent.PointerProperties properties = new MotionEvent.PointerProperties();
    properties.id = 0;
    properties.toolType = MotionEvent.TOOL_TYPE_FINGER;
    MotionEvent.PointerCoords coords = new MotionEvent.PointerCoords();
    coords.x = x;
    coords.y = y;
    coords.pressure = 1;
    coords.size = 1;
    return MotionEvent.obtain(downTime, eventTime, action, 1,
        new MotionEvent.PointerProperties[] {properties}, new MotionEvent.PointerCoords[] {coords},
        0, 0, 1, 1, 0, 0, InputDevice.SOURCE_TOUCHSCREEN, 0);
  }

  private void key(int code, int meta, int repeat) {
    for (int i = 0; i < repeat; i++) {
      long now = SystemClock.uptimeMillis();
      inject(new KeyEvent(now, now, KeyEvent.ACTION_DOWN, code, 0, meta, KeyCharacterMap.VIRTUAL_KEYBOARD, 0, 0, InputDevice.SOURCE_KEYBOARD));
      inject(new KeyEvent(now, SystemClock.uptimeMillis(), KeyEvent.ACTION_UP, code, 0, meta, KeyCharacterMap.VIRTUAL_KEYBOARD, 0, 0, InputDevice.SOURCE_KEYBOARD));
    }
  }

  /**
   * Types `text` as key presses when the virtual keyboard's key map covers
   * every character (ASCII, including newlines). Otherwise (accents, CJK,
   * emoji) it inserts the text at the focused field's cursor, replacing any
   * selection, through the accessibility set-text action.
   */
  private void type(String text) {
    KeyEvent[] events = KeyCharacterMap.load(KeyCharacterMap.VIRTUAL_KEYBOARD).getEvents(text.toCharArray());
    if (events != null) {
      for (KeyEvent event : events) {
        inject(KeyEvent.changeTimeRepeat(event, SystemClock.uptimeMillis(), 0));
      }
      return;
    }
    AccessibilityNodeInfo field = automation.findFocus(AccessibilityNodeInfo.FOCUS_INPUT);
    if (field == null || !field.isEditable()) {
      throw new IllegalStateException("Nothing editable has focus to type \"" + text + "\" into");
    }
    field.refresh();
    CharSequence shown = field.getText();
    String current = shown == null || field.isShowingHintText() ? "" : shown.toString();
    int start = field.getTextSelectionStart();
    int end = field.getTextSelectionEnd();
    if (start < 0 || end < 0 || start > current.length() || end > current.length()) {
      start = end = current.length();
    }
    int from = Math.min(start, end);
    int to = Math.max(start, end);
    Bundle arguments = new Bundle();
    arguments.putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, current.substring(0, from) + text + current.substring(to));
    if (!field.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, arguments)) {
      throw new IllegalStateException("The focused field didn't accept \"" + text + "\"");
    }
    Bundle selection = new Bundle();
    selection.putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_START_INT, from + text.length());
    selection.putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_END_INT, from + text.length());
    field.performAction(AccessibilityNodeInfo.ACTION_SET_SELECTION, selection);
  }

  /** Clicks the deepest clickable element at the point through accessibility, without a touch. */
  private void activate(float x, float y) {
    AccessibilityNodeInfo node = deepest(automation.getRootInActiveWindow(), (int) x, (int) y);
    while (node != null && !node.isClickable()) {
      node = node.getParent();
    }
    if (node == null) {
      throw new IllegalStateException("Nothing clickable at " + (int) x + "," + (int) y);
    }
    if (!node.performAction(AccessibilityNodeInfo.ACTION_CLICK)) {
      throw new IllegalStateException("The element at " + (int) x + "," + (int) y + " refused to click");
    }
  }

  private static AccessibilityNodeInfo deepest(AccessibilityNodeInfo node, int x, int y) {
    if (node == null) {
      return null;
    }
    Rect bounds = new Rect();
    node.getBoundsInScreen(bounds);
    if (!bounds.contains(x, y)) {
      return null;
    }
    // Later children draw on top.
    for (int i = node.getChildCount() - 1; i >= 0; i--) {
      AccessibilityNodeInfo child = node.getChild(i);
      if (child != null && child.isVisibleToUser()) {
        AccessibilityNodeInfo hit = deepest(child, x, y);
        if (hit != null) {
          return hit;
        }
      }
    }
    return node;
  }

  private void inject(InputEvent event) {
    try {
      // Waits until the app has handled the event, as `input` does.
      if (!automation.injectInputEvent(event, true)) {
        throw new IllegalStateException("The system didn't deliver " + event);
      }
    } finally {
      if (event instanceof MotionEvent) {
        ((MotionEvent) event).recycle();
      }
    }
  }
}
