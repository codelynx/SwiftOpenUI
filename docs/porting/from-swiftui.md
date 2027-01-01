# Port a SwiftUI screen

[Documentation](../index.md) · [Platform notes](platform-notes.md)

Begin with a screen that accepts its data and exposes one action. A form field and a save button exercise binding, event dispatch, text layout and state restoration without depending on a particular navigation system.

## 1. Share the screen

Keep the SwiftUI import on Apple platforms. Use SwiftOpenUI in the other builds. Place this view in the same target as the [first app](../guides/getting-started.md#your-first-app) and replace `ContentView()` with `NameEditor()`.

```swift
#if canImport(SwiftUI)
import SwiftUI
#else
import SwiftOpenUI
#endif

struct NameEditor: View {
    @State private var draft = ""
    @State private var saved = ""

    var body: some View {
        VStack(spacing: 12) {
            TextField("Name", text: $draft)
            Button("Save") { saved = draft }
                .disabled(draft.isEmpty)
            Text("Saved name: \(saved)")
        }
        .padding()
    }
}
```

Use a visible Save action even if your Apple app normally relies on Return. Android supports the text field and button, while `.onSubmit` currently lacks a renderer there. If the saved name must outlive this view, pass in a binding from the owner. Persistence across launches needs separate storage.

## 2. Choose the entry point

| Build | How to host this screen |
|---|---|
| Apple SwiftUI | Keep your app's existing scene and use `NameEditor()` as its content. |
| Linux or Windows | Follow the [HelloWorld runner](../../Examples/Showcase/HelloWorld/main.swift). Import the matching backend and pass the app type to `run`. |
| Web | Follow the same runner's Web branch, then [build the product and serve it with Vite](../guides/web-setup.md). Check resource URLs in the browser. |
| Android | Use the [full renderer](../guides/android-setup.md#running-the-full-renderer-on-android). Add the view to the renderer target and follow the stateful `StateDemo` session in [JNIBridge](../../Sources/Backend/Android/Rendering/JNIBridge.swift). A desktop executable target alone does not register a session. |

## 3. Verify behavior on the destination

1. Enter a name. The Save button should enable without losing focus or resetting the caret.
2. Save, then edit the draft. The displayed saved name should remain unchanged until the next save.
3. Clear the draft and check that Save is disabled. Test a long name in a narrow window and inspect wrapping.
4. Navigate away and return. Decide which values should survive. See [identity and lifetime](../architecture/state-management.md).

For larger screens, check each unfamiliar name in the [tracker](../api/implementation-tracker/README.md), then its interactions in the [matrix](../architecture/swiftui-parity-matrix.md). Adapt unsupported behavior at the smallest boundary. For example, an Android screen that needs a scroll target can offer a filtered list until `scrollTo` is available. Use [explicit GridRow children](../api/layout.md) when the same source must compile under SwiftUI.

If a test imports both Combine and SwiftOpenUI, qualify ambiguous names such as `SwiftOpenUI.ObservableObject`. See the [namespace issue](../issues/observable-namespace-conflict.md).
