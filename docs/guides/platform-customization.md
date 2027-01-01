# Customize a screen by platform

[Documentation](../index.md) · [Platform notes](../porting/platform-notes.md) · [Desktop integration](desktop-integration.md)

Keep state and actions in the shared screen. Put the parts that require a particular SDK in a smaller view. For example, a macOS app can offer a keyboard shortcut while every build keeps the same visible button.

In [PocketCounter](standalone-app.md), put this code below the imports and use `ShortcutScreen()` inside `WindowGroup`.

```swift
struct ShortcutScreen: View {
    @State private var count = 0

    var body: some View {
        VStack {
            Text("Count: \(count)")
            AddButton { count += 1 }
        }
        .padding()
    }
}

struct AddButton: View {
    let add: () -> Void

    var body: some View {
        #if os(macOS) && canImport(SwiftUI)
        Button("Add one") { add() }.keyboardShortcut("k", modifiers: .command)
        #else
        Button("Add one") { add() }
        #endif
    }
}
```

Click twice on each platform. On macOS, press ⌘K once as well. The count should advance once per action. When using this pattern in a renderer target compiled on macOS for tests, use the renderer's own build condition or omit the Apple branch. `canImport` tells you which modules are available to the compiler.

## Choose where to adapt

- **Appearance** — Prefer a shared symbol name and check its [mapping](../architecture/icon-symbols.md). Give important actions a text label when the glyph is unavailable.
- **Interaction** — Keep a visible action for keyboard shortcuts and submit handlers. For actions that behave differently, test both paths against the same state as in [Forms](forms.md).
- **App lifecycle** — Put window creation and backend imports in the entry point. Keep web resource paths and Android session registration out of the view.
- **Missing API** — Use conditional compilation around references that cannot compile on a target. A runtime `if` still type-checks both branches. Check the [limitations guide](limitations.md) before splitting a whole screen.
