# UIDriverApp

Lets an app tell [UIDriver](UIDriver.md) when it's busy, so tests don't need waits for loading to finish.

It's safe to ship: it contains no test code, and does nothing unless a test launches the app with `.uiTest(waitsForIdle: true)`.

## iOS

[Add the package](../README.md#installation), and the `UIDriverApp` product to your app target. It needs iOS 17.

```swift
import UIDriverApp

@main
struct MyApp: App {

    init() {
        UIDriverIdle.startIfRequested()
    }

    var body: some Scene {
        WindowGroup { ContentView() }
    }
}
```

Then mark the work that tests should wait for:

```swift
let tasks = try await UIDriverIdle.track("loading tasks") {
    try await api.tasks()
}

// Or across callbacks:
let loading = UIDriverIdle.begin("loading")
loading.end()
```

The app also counts as busy while its main thread is blocked or a Core Animation animation is running, unless the animation repeats forever.

## Android

Compile [`UIDriverIdle.java`](../Sources/UIDriverApp/Android/src/dev/uidriver/app/UIDriverIdle.java) into your app. It needs no permissions or libraries.

```java
// In onCreate of the launch activity:
UIDriverIdle.startIfRequested(getIntent());

UIDriverIdle.Token loading = UIDriverIdle.begin("loading");
loading.end();
```

The app also counts as busy while its main looper has messages due. Animations aren't tracked, because the emulators run with animations off.

## Good to know

Begin work before the action that starts it returns, not from inside a task. Otherwise a test can see an idle moment in between.
