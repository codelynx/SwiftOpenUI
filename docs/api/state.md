# State

The storage and identity types live in `Sources/SwiftOpenUI/State/`. See [state lifetimes](../architecture/state-management.md) for a working example.

## Property Wrappers

| Wrapper | Description |
|---------|-------------|
| `@State` | Private value-type state owned by the view. Changes trigger a rebuild of the enclosing `ViewHost`. |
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
| `OpenWindowAction` | Environment key for opening `Window` scenes by ID. GTK/Win32: functional via window registry. Web: resolves to no-op default. Usage: `@Environment(\.openWindow) var openWindow; openWindow(id: "settings")`. |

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
