# Forms, focus and validation

[Documentation](../index.md) · [Focus example](../../Examples/Parity/Focus/main.swift) · [State](../api/state.md)

A portable input screen needs a draft, a way to commit it and a clear indication of invalid data. Use `VStack` here because the Android renderer does not implement `Form`. In the [standalone app](standalone-app.md), replace the window content with `ProfileEditor()`.

```swift
import Foundation

struct ProfileEditor: View {
    @State private var name = ""
    @State private var saved = ""
    @FocusState private var editing: Bool

    private var cleaned: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func save() {
        guard !cleaned.isEmpty else {
            editing = true
            return
        }
        saved = cleaned
        editing = false
    }

    var body: some View {
        VStack(spacing: 12) {
            Text("Display name")
            TextField("Name", text: $name)
                .focused($editing)
                .onSubmit { save() }
            if cleaned.isEmpty {
                Text("Enter a name to enable Save.")
            }
            Button("Save") { save() }
                .disabled(cleaned.isEmpty)
            Text("Saved: \(saved)")
        }
        .padding()
    }
}
```

The button and Return use the same action. The guard protects every entry point. A disabled button alone would leave keyboard submission unchecked. The saved value changes only on a valid commit. Move it to a model for use outside this screen.

## Check the keyboard path

1. Type only spaces. Save should stay disabled. Return should leave the saved text unchanged.
2. Enter a name with surrounding spaces. Press Return on a supported single-line field. Check that the saved display trims the spaces.
3. Edit again and press Save. Verify the same result. Android needs this route because `.onSubmit` lacks a renderer.
4. With a selection in the field, trigger a parent rebuild. Check focus, selection and composed text separately. Repeat with an input method that uses marked text.

For multiple fields use an optional enum with `.focused($field, equals: .name)`. Assign another case to move focus, or `nil` to clear it. A multiline editor needs a visible commit action because Return can insert a newline. See [focus restoration](../proposals/focus-restore-by-identity.md) for backend details.
