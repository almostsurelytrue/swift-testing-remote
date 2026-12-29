package dev.experiment.demoapp;

import android.app.Activity;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.text.Editable;
import android.text.TextWatcher;
import android.view.Gravity;
import android.view.View;
import android.widget.Button;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.TextView;

/** The Android twin of ../UIBridge's iOS DemoApp: same identifiers, same text. */
public class MainActivity extends Activity {
  private int count;
  private TextView countLabel;

  private ShowcaseScreen showcase;

  @Override
  protected void onCreate(Bundle savedInstanceState) {
    super.onCreate(savedInstanceState);
    // Serves idle state to UIDriver tests that ask for it (`waitsForIdle`).
    dev.uidriver.app.UIDriverIdle.startIfRequested(getIntent());
    // `-Showcase` (the `arguments` string-array extra) or a showcase-demo:// link
    // opens the showcase screen, as `-Showcase` does on iOS.
    String[] arguments = getIntent().getStringArrayExtra("arguments");
    boolean wantsShowcase = arguments != null && java.util.Arrays.asList(arguments).contains("-Showcase");
    if (wantsShowcase || ShowcaseScreen.isLink(getIntent())) {
      showcase = new ShowcaseScreen(this);
      setContentView(showcase.view());
      showcase.handle(getIntent());
      return;
    }
    // iOS reads START_COUNT from the launch environment. Here it's an intent extra.
    String start = getIntent().getStringExtra("START_COUNT");
    count = start == null ? 0 : Integer.parseInt(start);

    LinearLayout layout = new LinearLayout(this);
    layout.setOrientation(LinearLayout.VERTICAL);
    layout.setGravity(Gravity.CENTER);
    layout.setPadding(48, 0, 48, 0);

    countLabel = text(R.id.countLabel, "");
    layout.addView(countLabel);
    showCount();

    Button increment = button(R.id.incrementButton, "Increment");
    increment.setOnClickListener(v -> {
      count += 1;
      showCount();
    });
    layout.addView(increment);

    TextView message = text(R.id.delayedMessage, "Hello from the app");
    message.setVisibility(View.GONE);
    Button showMessage = button(R.id.showMessageButton, "Show Message");
    showMessage.setOnClickListener(v ->
        new Handler(Looper.getMainLooper()).postDelayed(() -> message.setVisibility(View.VISIBLE), 1000));
    layout.addView(showMessage);
    layout.addView(message);

    EditText name = new EditText(this);
    name.setId(R.id.nameField);
    name.setHint("Name");
    name.setSingleLine(true);
    layout.addView(name, new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT));

    TextView greeting = text(R.id.greetingLabel, "Hello!");
    layout.addView(greeting);
    name.addTextChangedListener(new TextWatcher() {
      @Override public void beforeTextChanged(CharSequence s, int start, int count, int after) {}
      @Override public void onTextChanged(CharSequence s, int start, int before, int count) {}
      @Override public void afterTextChanged(Editable s) {
        greeting.setText(s.length() == 0 ? "Hello!" : "Hello, " + s + "!");
      }
    });

    setContentView(layout);
  }

  @Override
  protected void onNewIntent(android.content.Intent intent) {
    super.onNewIntent(intent);
    if (ShowcaseScreen.isLink(intent)) {
      if (showcase == null) {
        showcase = new ShowcaseScreen(this);
        setContentView(showcase.view());
      }
      showcase.handle(intent);
    }
  }

  @Override
  public void onRequestPermissionsResult(int requestCode, String[] permissions, int[] results) {
    if (showcase != null) {
      showcase.permissionResult(results.length > 0 && results[0] == android.content.pm.PackageManager.PERMISSION_GRANTED);
    }
  }

  private void showCount() {
    countLabel.setText("Count: " + count);
  }

  private TextView text(int id, String value) {
    TextView view = new TextView(this);
    view.setId(id);
    view.setText(value);
    view.setTextSize(20);
    view.setGravity(Gravity.CENTER);
    view.setPadding(0, 16, 0, 16);
    return view;
  }

  private Button button(int id, String title) {
    Button view = new Button(this);
    view.setId(id);
    view.setText(title);
    view.setAllCaps(false);
    return view;
  }
}
