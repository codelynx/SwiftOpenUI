# State

The storage and identity types live in `Sources/SwiftOpenUI/State/`. See [state lifetimes](../architecture/state-management.md) for a working example.

## Property Wrappers

| Wrapper | Description |
|---------|-------------|
| `@State` | Private value-type state owned by the view. Changes trigger a rebuild of the enclosing `ViewHost`. |
| `@AppStorage` | Reads a preference from `UserDefaults`. Writes through the wrapper refresh views sharing the key and store, including across windows. Direct defaults writes do not trigger that refresh. On Web only the default store persists through reloads via [localStorage](../guides/web-setup.md#known-limitations). |
| `@Binding` | Two-way reference to a `@State` value owned elsewhere. Created via `$property` projected value. |
| `@ObservedObject` | Subscribes to an external `ObservableObject`. Rebuilds on any `@Published` change. |
| `@StateObject` | Like `@ObservedObject`, but the view owns the object's lifetime (created once, survives rebuilds). |
| `@EnvironmentObject` | Reads an `ObservableObject` injected via `.environmentObject()`. |
| `@Published` | Publishes changes from an `ObservableObject` property. Triggers subscriber rebuilds. |
| `@Bindable` | Projects writable properties of an observable object as bindings for controls. |
| `@FocusState` | Tracks focus state for input views. |

## Environment

| Type | Description |
|------|-------------|
| `EnvironmentValues` | Key-value bag threaded through the view tree. |
| `EnvironmentKey` protocol | Define custom keys with a `defaultValue`. |
| `.environment(_:_:)` | Modifier to set a key's value for a subtree. |
| `OpenWindowAction` | Read `@Environment(\.openWindow)`. On GTK4 and Win32, `openWindow(id:)` opens or focuses a single `Window` or creates a fresh window for an identified `WindowGroup`. Web defaults to a no-op. |

At launch GTK4 and Win32 open the first scene or, if specified, the windows marked `.defaultLaunchBehavior(.presented)` instead. Closing the last window quits an app without an active tray item. See [launch and reopening rules](../guides/desktop-integration.md#launch-and-reopen-windows) for the unnamed group fallback.

## Observation & Scroll

| Type / Modifier | Description |
|-----------------|-------------|
| `.onChange(of:perform:)` | Fires action when a tracked `Equatable` value changes between renders. GTK4, Win32 and Web track previous values by identity in host passes. Android lacks a renderer. |
| `ScrollViewReader` | View that provides a `ScrollViewProxy` for programmatic scrolling. |
| `ScrollViewProxy` | `scrollTo(_:anchor:)` finds an explicit ID or a ForEach element inside this reader on GTK4, Win32 and Web. Android renders the content without scrolling. |
| `UnitPoint` | Unit coordinate (0-1 range) for scroll anchor: `.top`, `.center`, `.bottom`, etc. |
| `.id(_:)` | Changes explicit identity. Changing this value can reset local state even where programmatic scrolling is unsupported. |

## Platform Notes

- **Thread-local storage**: `pthread_key_t` on Linux/macOS, `TlsAlloc` on Windows, simple global on Wasm (single-threaded).
- **Namespace conflict on macOS**: `ObservableObject` and `Published` clash with Combine. Tests qualify as `SwiftOpenUI.ObservableObject`. See `docs/issues/observable-namespace-conflict.md`.
