# How SwiftOpenUI renders a screen

[Documentation](../index.md) · [Backend implementation details](rendering-backends.md)

A Swift view describes the screen for a particular state. The core library defines that description and the rules for composing it. Each backend decides how to measure, display and update it. Follow [HelloWorld](../../Examples/Showcase/HelloWorld/main.swift) to see where the app selects its implementation.

## Trace a button press

1. The app supplies a scene such as `WindowGroup`. Its root view returns a hierarchy of values from `body`. [ViewBuilder](../../Sources/SwiftOpenUI/Views/ViewBuilder.swift) combines conditional and repeated content.
2. A renderer walks the hierarchy. For application views it evaluates `body`. For primitives such as `Text` it uses the backend's implementation. A primitive's `Never` body is a stopping point. A stack can receive several children from one custom view.
3. The host tracks state and observable reads during rendering. It connects the button's action to the platform event. A deferred action needs the [environment it was created in](deferred-callback-environment-binding.md).
4. A click changes state. The host schedules work. Where the backend can prove the structure is unchanged, it may update a property in place. Otherwise it rebuilds the affected content and restores [state by identity](state-management.md).

| Destination | What draws the view | Where to follow an update |
|---|---|---|
| Linux | GTK4 widgets and Cairo | [GTKViewHost](../../Sources/Backend/GTK4/Rendering/GTKViewHost.swift) |
| Windows | Win32 controls and Direct2D | [Win32ViewHost](../../Sources/Backend/Win32/Rendering/Win32ViewHost.swift) |
| Browser | DOM, CSS and Canvas 2D through JavaScriptKit | [WebViewHost](../../Sources/Backend/Web/Rendering/WebViewHost.swift) |
| Android | Kotlin builds Compose UI from Swift's JSON tree | [AndroidViewHost](../../Sources/Backend/Android/Rendering/AndroidViewHost.swift) and [JNI bridge](../../Sources/Backend/Android/Rendering/JNIBridge.swift) |

On Android the Activity owns the UI loop. Events cross JNI with a node ID. A state change can return a new JSON tree, which Compose reads during recomposition. See [Android design](android-backend-design.md).

## Locating a defect

If the same example fails everywhere, inspect core view construction, [layout](../api/layout.md) and identity first. If only one platform fails, trace its renderer, host and event handling. Compare the initial frame with a rebuild. A label that starts correct and becomes stale after a click points to different code than a label that is measured incorrectly on first display.

For a new renderer, start with the [backend guide](../guides/adding-a-backend.md).
