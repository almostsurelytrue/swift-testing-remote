package dev.uidriver.agent;

import android.app.Activity;
import android.app.Instrumentation;
import android.os.Bundle;
import android.util.Log;

/**
 * Starts the agent. `am instrument -w` gives an instrumentation a UiAutomation
 * connection through public API, which it keeps for as long as it runs: unlike
 * `uiautomator dump`, nothing reconnects per request.
 *
 * <p>Arguments (`am instrument -e name value`): `socket`, the abstract socket
 * to listen on (default `uidriver-agent`), and `idleExitSeconds`, how long to run
 * without requests before exiting (default 1800).
 */
public final class AgentInstrumentation extends Instrumentation {
  static final String TAG = "UIDriverAgent";
  private Bundle arguments;

  @Override
  public void onCreate(Bundle arguments) {
    super.onCreate(arguments);
    this.arguments = arguments == null ? new Bundle() : arguments;
    start();
  }

  @Override
  public void onStart() {
    Bundle results = new Bundle();
    try {
      String socket = arguments.getString("socket", "uidriver-agent");
      long idleExit = Long.parseLong(arguments.getString("idleExitSeconds", "1800"));
      new Agent(getContext(), getUiAutomation(), socket, idleExit * 1000, () -> {
        results.putString("stopped", "true");
        finish(Activity.RESULT_OK, results);
      }).serve();
    } catch (Throwable error) {
      Log.e(TAG, "The agent stopped", error);
      results.putString("error", String.valueOf(error));
      finish(Activity.RESULT_CANCELED, results);
    }
  }
}
