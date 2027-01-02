# Desktop windows, menus and input

[Documentation](../index.md) · [Running examples](running-examples.md) · [Packaging](app-bundle-packaging.md)

## Launch and reopen windows

On GTK4 and Win32, the first scene opens at launch. If any `Window` uses `.defaultLaunchBehavior(.presented)`, only those marked windows open instead. If a leading `MenuBarExtra` or suppressed window would leave the app without a window, SwiftOpenUI opens the first `WindowGroup` without an ID, if one exists. See the [launch rules](../../Sources/SwiftOpenUI/App/SceneLaunch.swift).

Read `@Environment(\.openWindow) var openWindow` in a view. The scene declaration determines what happens when you call `openWindow(id:)` twice with the same ID.

| Scene | Second call |
|---|---|
| `Window("Settings", id: "settings")` | Brings the existing window forward, or reopens it if closed. |
| `WindowGroup("Draft", id: "draft")` | Opens another window with independent view state. |

Closing the initial window leaves other windows usable. The app quits when its last window closes unless an active tray item keeps it running. Web's default action does nothing.

## A tray menu

This SwiftOpenUI app declares a window and a menu. Use the desktop backend entry point from [Getting started](getting-started.md#your-first-app).

```swift
import SwiftOpenUI

struct MonitorApp: App {
    var body: some Scene {
        WindowGroup("Monitor") {
            Text("Monitoring")
        }
        MenuBarExtra("Monitor", systemImage: "star") {
            Button("Check status") { print("Checked") }
        }
        .menuBarExtraStyle(.menu)
    }
}
```

GTK4 publishes a StatusNotifierItem over D-Bus. Win32 uses a notification icon. `.window` presents window content instead of a pull-down menu. An `image:` initializer accepts a PNG. The `systemImage:` initializer uses the [symbol mapping](../architecture/icon-symbols.md).

Test launch with and without an available tray. If the tray is unavailable at launch or Windows rejects the icon, a fallback window displays the content and closing it quits the app. With an active tray on Windows, closing the main window can leave the app running. Plan a clear exit action for a persistent utility. Web and Android skip this scene.

## Route actions to the right window

| Task | Working example | Check |
|---|---|---|
| Add application commands | [Commands](../../Examples/Parity/Commands/main.swift) | Switch active windows and check which focused value supplies the action. |
| Register a shortcut | [Keyboard shortcuts](../../Examples/Parity/KeyboardShortcut/main.swift) | Press the key with a text field focused and a modal open. Test Escape and Return separately. |
| Receive files | [Drop destination](../../Examples/Parity/DropDestination/main.swift) | Drop multiple files. The current native API accepts URL payloads. |
| Expose controls to assistive technology | [Accessibility](../../Examples/Parity/Accessibility/main.swift) | Check the spoken label separately from the automation identifier. GTK identifier exposure depends on the GTK version. |

## Confirm destructive actions

GTK4, Win32 and Web use [DialogButtons](../../Sources/SwiftOpenUI/Modifiers/DialogButtons.swift). An empty button list gets OK. A nonempty confirmation dialog or an alert with a destructive action gains Cancel if needed. Escape invokes Cancel when present. Return does not select a destructive first action. Win32 makes Cancel the default when a native task dialog needs a default and the shared rules supply none.

GTK4 displays `TextField` and `SecureField` controls from an alert’s `actions` above the buttons. Win32, Web and Android omit them. Use a [form](forms.md) when input is required on every backend.

Android alerts render supplied buttons or an OK fallback. Dismissing from outside clears the binding. Keep destructive work in the explicit action. Check [presentation support](../architecture/swiftui-parity-matrix.md#modifiers) before relying on dismissal interception.
