package dev.experiment.demoapp;

import android.Manifest;
import android.app.Activity;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.content.res.Configuration;
import android.graphics.Color;
import android.net.Uri;
import android.text.Editable;
import android.text.TextWatcher;
import android.view.MotionEvent;
import android.view.View;
import android.widget.ArrayAdapter;
import android.widget.Button;
import android.widget.EditText;
import android.widget.ImageButton;
import android.widget.LinearLayout;
import android.widget.ListView;
import android.widget.RadioButton;
import android.widget.RadioGroup;
import android.widget.SeekBar;
import android.widget.Switch;
import android.widget.TextView;
import dev.uidriver.app.UIDriverIdle;
import java.util.ArrayList;
import java.util.List;

/**
 * The Android twin of ../UIBridge's iOS `ShowcaseDemo`: the same identifiers
 * and text, for UIDriver's newer actions (controls, gestures, scrolling, a
 * permission prompt, a deep link, an accessibility audit).
 */
final class ShowcaseScreen {
  private final Activity activity;
  private final LinearLayout root;
  private int quantity = 1;
  private TextView deepLink;
  private TextView microphone;

  ShowcaseScreen(Activity activity) {
    this.activity = activity;
    root = new LinearLayout(activity);
    root.setOrientation(LinearLayout.VERTICAL);
    root.setPadding(dp(16), dp(32), dp(16), 0);
    build();
    android.util.Log.i("DemoApp", "Showcase appeared");
  }

  View view() {
    return root;
  }

  static boolean isLink(Intent intent) {
    Uri data = intent == null ? null : intent.getData();
    return data != null && "showcase-demo".equals(data.getScheme());
  }

  /** showcase-demo://open?message=Hello */
  void handle(Intent intent) {
    if (isLink(intent)) {
      String message = intent.getData().getQueryParameter("message");
      deepLink.setText("Deep link: " + (message == null ? intent.getDataString() : message));
    }
  }

  void permissionResult(boolean granted) {
    microphone.setText("Microphone: " + (granted ? "granted" : "denied"));
  }

  private void build() {
    boolean dark = (activity.getResources().getConfiguration().uiMode & Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES;
    root.setBackgroundColor(dark ? Color.BLACK : Color.WHITE);
    add(text(R.id.appearanceLabel, "Appearance: " + (dark ? "dark" : "light"), dark));
    add(text(R.id.localeLabel, "Language: " + activity.getResources().getConfiguration().getLocales().get(0).getLanguage(), dark));

    Switch notifications = new Switch(activity);
    notifications.setId(R.id.notificationsToggle);
    notifications.setText("Notifications");
    add(notifications);

    LinearLayout volume = row();
    volume.addView(text(0, "Volume", dark));
    SeekBar slider = new SeekBar(activity);
    slider.setId(R.id.volumeSlider);
    slider.setContentDescription("Volume");
    slider.setMax(100);
    slider.setProgress(50);
    volume.addView(slider, new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1));
    add(volume);

    // A stepper: its label is the container's, as SwiftUI's Stepper reports it.
    LinearLayout stepper = row();
    stepper.setId(R.id.quantityStepper);
    TextView quantityText = text(0, "", dark);
    Button decrement = button(0, "−");
    decrement.setContentDescription("Quantity, Decrement");
    Button increment = button(0, "+");
    increment.setContentDescription("Quantity, Increment");
    Runnable showQuantity = () -> {
      quantityText.setText("Quantity: " + quantity);
      stepper.setContentDescription("Quantity: " + quantity);
    };
    decrement.setOnClickListener(v -> { quantity = Math.max(0, quantity - 1); showQuantity.run(); });
    increment.setOnClickListener(v -> { quantity = Math.min(10, quantity + 1); showQuantity.run(); });
    showQuantity.run();
    stepper.addView(quantityText, new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1));
    stepper.addView(decrement);
    stepper.addView(increment);
    add(stepper);

    RadioGroup sizes = new RadioGroup(activity);
    sizes.setId(R.id.sizePicker);
    sizes.setOrientation(RadioGroup.HORIZONTAL);
    TextView sizeLabel = text(R.id.sizeLabel, "Size: M", dark);
    for (String size : new String[] {"S", "M", "L"}) {
      RadioButton option = new RadioButton(activity);
      option.setId(View.generateViewId());
      option.setText(size);
      option.setChecked(size.equals("M"));
      // Material's 48 dp minimum touch target.
      option.setMinHeight(dp(48));
      option.setMinWidth(dp(64));
      option.setOnClickListener(v -> sizeLabel.setText("Size: " + size));
      sizes.addView(option);
    }
    add(sizes);
    add(sizeLabel);

    EditText field = new EditText(activity);
    field.setId(R.id.unicodeField);
    field.setHint("Type anything");
    field.setSingleLine(true);
    TextView echo = text(R.id.unicodeEcho, "Echo: ", dark);
    field.addTextChangedListener(new TextWatcher() {
      @Override public void beforeTextChanged(CharSequence s, int start, int count, int after) {}
      @Override public void onTextChanged(CharSequence s, int start, int before, int count) {}
      @Override public void afterTextChanged(Editable s) { echo.setText("Echo: " + s); }
    });
    add(field);
    add(echo);

    TextView zoom = text(R.id.zoomLabel, "Zoom: none", dark);
    TextView rotation = text(R.id.rotationLabel, "Rotation: none", dark);
    GestureArea area = new GestureArea(activity, zoom, rotation);
    area.setId(R.id.gestureArea);
    area.setContentDescription("Gesture area");
    area.setBackgroundColor(Color.argb(50, 0, 0, 255));
    root.addView(area, new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, dp(70)));
    LinearLayout results = row();
    results.addView(zoom, new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1));
    results.addView(rotation, new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1));
    add(results);

    LinearLayout permission = row();
    Button ask = button(R.id.microphoneButton, "Use Microphone");
    boolean granted = activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED;
    microphone = text(R.id.microphoneStatus, "Microphone: " + (granted ? "granted" : "undetermined"), dark);
    ask.setOnClickListener(v -> activity.requestPermissions(new String[] {Manifest.permission.RECORD_AUDIO}, 1));
    permission.addView(ask);
    permission.addView(microphone);
    add(permission);

    LinearLayout links = row();
    deepLink = text(R.id.deepLinkLabel, "Deep link: none", dark);
    links.addView(deepLink, new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1));
    // Deliberately unlabeled and small, for accessibility audits.
    ImageButton tiny = new ImageButton(activity);
    tiny.setId(R.id.tinyButton);
    tiny.setBackgroundColor(Color.GRAY);
    links.addView(tiny, new LinearLayout.LayoutParams(dp(18), dp(18)));
    add(links);

    // Busy for 1.5 s, which UIDriver's idle synchronization waits out.
    LinearLayout loading = row();
    TextView loadStatus = text(R.id.loadStatus, "Load: idle", dark);
    Button load = button(R.id.loadButton, "Load");
    load.setOnClickListener(v -> {
      loadStatus.setText("Load: loading");
      UIDriverIdle.Token token = UIDriverIdle.begin("loading");
      root.postDelayed(() -> {
        loadStatus.setText("Load: done");
        token.end();
      }, 1500);
    });
    loading.addView(load);
    loading.addView(loadStatus);
    add(loading);

    List<String> items = new ArrayList<>();
    for (int i = 1; i <= 40; i++) {
      items.add("Item " + i);
    }
    ListView list = new ListView(activity);
    list.setId(R.id.itemsList);
    list.setAdapter(new ArrayAdapter<>(activity, android.R.layout.simple_list_item_1, items));
    root.addView(list, new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 0, 1));
  }

  private void add(View view) {
    root.addView(view, new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT));
  }

  private LinearLayout row() {
    LinearLayout row = new LinearLayout(activity);
    row.setOrientation(LinearLayout.HORIZONTAL);
    row.setGravity(android.view.Gravity.CENTER_VERTICAL);
    return row;
  }

  private TextView text(int id, String value, boolean dark) {
    TextView view = new TextView(activity);
    if (id != 0) {
      view.setId(id);
    }
    view.setText(value);
    view.setTextSize(16);
    view.setTextColor(dark ? Color.WHITE : Color.BLACK);
    view.setPadding(0, dp(4), dp(8), dp(4));
    return view;
  }

  private Button button(int id, String title) {
    Button view = new Button(activity);
    if (id != 0) {
      view.setId(id);
    }
    view.setText(title);
    view.setAllCaps(false);
    return view;
  }

  private int dp(int value) {
    return Math.round(value * activity.getResources().getDisplayMetrics().density);
  }

  /** Reports a two-finger pinch's direction and a two-finger rotation's turn. */
  private static final class GestureArea extends View {
    private final TextView zoom;
    private final TextView rotation;
    private float startDistance;
    private double startAngle;
    private float lastDistance;
    private double lastAngle;

    GestureArea(Activity activity, TextView zoom, TextView rotation) {
      super(activity);
      this.zoom = zoom;
      this.rotation = rotation;
    }

    @Override
    public boolean onTouchEvent(MotionEvent event) {
      switch (event.getActionMasked()) {
        case MotionEvent.ACTION_POINTER_DOWN:
          if (event.getPointerCount() == 2) {
            startDistance = lastDistance = distance(event);
            startAngle = lastAngle = angle(event);
          }
          return true;
        case MotionEvent.ACTION_MOVE:
          if (event.getPointerCount() >= 2) {
            lastDistance = distance(event);
            lastAngle = angle(event);
          }
          return true;
        case MotionEvent.ACTION_POINTER_UP:
          if (startDistance > 0) {
            if (Math.abs(lastDistance - startDistance) > startDistance * 0.2f) {
              zoom.setText("Zoom: " + (lastDistance > startDistance ? "in" : "out"));
            }
            double turn = lastAngle - startAngle;
            if (Math.abs(turn) > 15 && Math.abs(turn) < 345) {
              rotation.setText("Rotation: " + (turn > 0 ? "clockwise" : "counterclockwise"));
            }
            startDistance = 0;
          }
          return true;
        default:
          return true;
      }
    }

    private static float distance(MotionEvent event) {
      float dx = event.getX(1) - event.getX(0);
      float dy = event.getY(1) - event.getY(0);
      return (float) Math.hypot(dx, dy);
    }

    /** In degrees. Screen y points down, so a positive change turns clockwise. */
    private static double angle(MotionEvent event) {
      return Math.toDegrees(Math.atan2(event.getY(1) - event.getY(0), event.getX(1) - event.getX(0)));
    }
  }
}
