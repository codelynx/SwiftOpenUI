# Rendering Backends

## Architecture

SwiftOpenUI uses a pluggable backend architecture. The core framework defines views, state, and layout — backends render them to native platform elements.

GTK4, Win32 and Web use `RenderBackend` to start an app and render widgets, windows or DOM elements. Android hosts a Swift session through JNI and sends a serialized view tree to Compose. The macOS examples run directly on Apple SwiftUI.

## RenderBackend Protocol

```swift
public protocol RenderBackend {
    func run<A: App>(_ appType: A.Type)
}
```

Desktop SwiftOpenUI runners call `run()` to perform these steps. Web hands control back to the browser. Android starts through [JNI](android-backend-design.md) and calling `AndroidBackend.run()` directly traps.
1. Create the platform's application/event loop
2. Instantiate the `App`
3. Walk the scene tree, rendering `WindowGroup` content to native widgets
4. Enter the run loop

## Backend Components

Each backend has three key parts:

| Component | Role | GTK4 | Win32 | Web | Android |
|-----------|------|------|-------|-----| --- |
| **Backend** | App lifecycle, window creation | `GTK4Backend` | `Win32Backend` | `WebBackend` | Activity + JNI |
| **Renderer** | View → native element mapping | `GTKRenderer` | `WinRenderer` | `WebRenderer` | AndroidRenderer + ComposeRenderHost |
| **ViewHost** | Reactive rebuilds on state change | `GTKViewHost` | `Win32ViewHost` | `WebViewHost` | AndroidViewHost |

## Rendering Dispatch

The native and Web renderers follow this general pattern. Android instead builds serializable nodes in a session and uses [explicit fallback renderers](android-backend-design.md#fallbacks).

1. **Primitive views** (Text, Button, etc.) — direct native element creation via a `Renderable` protocol extension
2. **Stateful composite views** — wrapped in a `ViewHost` for reactive rebuilds
3. **Stateless composite views** — recurse through `.body`

```swift
// Pseudocode for a directly rendered view
func renderView<V: View>(_ view: V) -> NativeElement {
    if let renderable = view as? PlatformRenderable {
        return renderable.createNativeElement()
    }
    if hasReactiveProperties(view) {
        return renderStatefulView(view)  // ViewHost wrapper
    }
    return renderView(view.body)  // recurse
}
```

## ViewHost Rebuild Strategy

Scheduling depends on the host. A narrow update can avoid a full rebuild.

| Platform | Coalescing mechanism |
|----------|---------------------|
| GTK4 | `g_idle_add` (next main loop iteration) |
| Win32 | `PostMessage` + custom message ID |
| Web | `requestAnimationFrame` |
| Android | The JNI event callback checks for pending work and can return a new JSON tree. |

## Window Scene Lifecycle

Core's `appScenes(in:)` lists the scenes an app's body is made of and says which of them open at launch: the first one, or every `Window` that is `.presented`. GTK4 and Win32 use it; Web has rules of its own (a page has one window).

The `Window` scene type provides single-instance windows opened via `OpenWindowAction` (an environment key). Each backend manages window lifecycle differently:

| Platform | Window Management |
|----------|-------------------|
| GTK4 | `GTK4WindowRegistry` — tracks live `GtkWindow*` pointers per scene ID. `open(id:)` refocuses existing windows or creates via factory. `destroy` signal clears pointers to prevent use-after-free. All Window scenes register factories at render time. |
| Win32 | `Win32WindowRegistry` — tracks `HWND` per scene ID. `open(id:)` calls `SetForegroundWindow` on existing handle or invokes factory. `WM_DESTROY` clears handle. Separate `windowSceneWndProc` with message forwarding (WM_HSCROLL, WM_VSCROLL, WM_NOTIFY). A [tray scene](../guides/desktop-integration.md) can keep the process alive after the main window closes. |
| Web and Android | No native secondary window registry. |

## App Bundle Resource Discovery

`AppBundle` provides platform-independent resource lookup for packaged apps:

| Mode | Discovery | Resources path |
|------|-----------|---------------|
| Production (.app bundle) | macOS: `Foundation.Bundle`; Linux: `/proc/self/exe` + `Info.json` walk-up; Windows: `GetModuleFileNameW` + `Info.json` walk-up | macOS: `Contents/Resources/`; Linux/Windows: `Resources/` |
| Development (`swift run`) | Walk up from executable, find `Package.swift` + `Resources/` | `<packageRoot>/Resources/` |

The `create-bundle` SPM plugin (`swift package create-bundle <product>`) automates packaging into `.build/bundles/<Product>.app` with platform-appropriate layout and generated metadata.

## Icon Resources

Icons / `Image(systemName:)` are resolved backend-specifically:

- macOS uses SF Symbols natively via SwiftUI.
- GTK4, Win32, Web and Android share [Material Symbols resources](icon-symbols.md). SwiftPM declares the resource target unconditionally. Each backend handles registration or asset loading in its own environment.

## macOS

On macOS, examples use real SwiftUI directly (`import SwiftUI` + `App.main()`). No SwiftOpenUI backend is needed — the framework compiles for testing but rendering uses Apple's native implementation.
