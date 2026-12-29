package dev.uidriver.app;

import android.content.Intent;
import android.net.LocalServerSocket;
import android.net.LocalSocket;
import android.os.Handler;
import android.os.Looper;
import android.util.Log;
import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;

/**
 * Tells UIDriver when the app is busy, so a test's actions and reads wait until it's idle: the
 * Android twin of the Swift {@code UIDriverIdle}. Compile this file into the app (it needs no
 * permissions and no libraries).
 *
 * <p>Call {@link #startIfRequested(Intent)} once, early (in the launch activity's {@code
 * onCreate}). It does nothing unless UIDriver launched the app with idle synchronization, which
 * passes an abstract socket name in the {@code UIDRIVER_IDLE_SOCKET} extra. Then mark work that
 * should hold tests back with {@link #begin(String)} and {@link Token#end()}.
 *
 * <p>The app is busy while marked work is in flight, and while its main thread has messages due
 * or doesn't answer within a second.
 */
public final class UIDriverIdle {
  public static final String EXTRA = "UIDRIVER_IDLE_SOCKET";
  private static final String TAG = "UIDriverIdle";

  private static final Object lock = new Object();
  private static final Map<Long, String> work = new LinkedHashMap<>();
  private static long next;
  private static boolean started;

  private UIDriverIdle() {}

  /** Work in flight, from {@link #begin(String)}. Ending it twice is harmless. */
  public static final class Token {
    private final long id;

    private Token(long id) {
      this.id = id;
    }

    public void end() {
      synchronized (lock) {
        work.remove(id);
      }
    }
  }

  /** Starts serving idle state if the intent asks for it. Returns whether it started. */
  public static boolean startIfRequested(Intent intent) {
    String name = intent == null ? null : intent.getStringExtra(EXTRA);
    if (name == null || name.isEmpty()) {
      return false;
    }
    synchronized (lock) {
      if (started) {
        return true;
      }
      try {
        LocalServerSocket server = new LocalServerSocket(name);
        Thread thread = new Thread(() -> accept(server), TAG);
        thread.setDaemon(true);
        thread.start();
        started = true;
        return true;
      } catch (IOException error) {
        Log.w(TAG, "Couldn't serve on " + name, error);
        return false;
      }
    }
  }

  /** Marks the start of work that should hold tests back. The app is busy until {@code end()}. */
  public static Token begin(String reason) {
    synchronized (lock) {
      next += 1;
      work.put(next, reason);
      return new Token(next);
    }
  }

  /** The beacon's reply: {@code idle}, or {@code busy} and tab-separated reasons. */
  static String reply(boolean mainThreadBusy) {
    List<String> reasons = new ArrayList<>();
    synchronized (lock) {
      reasons.addAll(new LinkedHashSet<>(work.values()));
    }
    if (mainThreadBusy) {
      reasons.add("main thread");
    }
    if (reasons.isEmpty()) {
      return "idle";
    }
    StringBuilder line = new StringBuilder("busy");
    for (String reason : reasons) {
      line.append('\t').append(reason.replace('\t', ' '));
    }
    return line.toString();
  }

  private static void accept(LocalServerSocket server) {
    while (true) {
      try {
        LocalSocket client = server.accept();
        Thread thread = new Thread(() -> serve(client), TAG + " client");
        thread.setDaemon(true);
        thread.start();
      } catch (IOException error) {
        Log.w(TAG, "Stopped accepting", error);
        return;
      }
    }
  }

  private static void serve(LocalSocket client) {
    Handler main = new Handler(Looper.getMainLooper());
    try (LocalSocket socket = client) {
      BufferedReader reader =
          new BufferedReader(new InputStreamReader(socket.getInputStream(), StandardCharsets.UTF_8));
      OutputStream output = socket.getOutputStream();
      String request;
      while ((request = reader.readLine()) != null) {
        String reply;
        if (request.equals("status")) {
          // Answer from the main thread: if it's stuck, the host's read times out (busy).
          String[] answer = new String[1];
          CountDownLatch done = new CountDownLatch(1);
          main.post(
              () -> {
                // Anything else due on the main thread now means it's still working.
                answer[0] = reply(!Looper.getMainLooper().getQueue().isIdle());
                done.countDown();
              });
          reply = done.await(5, TimeUnit.SECONDS) ? answer[0] : reply(true);
        } else {
          reply = "error\tunknown request";
        }
        output.write((reply + "\n").getBytes(StandardCharsets.UTF_8));
        output.flush();
      }
    } catch (IOException | InterruptedException error) {
      // The host hung up.
    }
  }
}
