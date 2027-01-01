# Sharing an observable model

[Documentation](../index.md) · [State API](../api/state.md) · [Identity and lifetime](../architecture/state-management.md)

A parent owns a draft. Two children need the same data. The editor writes a title and a preview reads it. Start with the [standalone app](standalone-app.md) and replace the window content with `DraftScreen()`. Add the Observation import alongside the existing platform imports.

```swift
import Observation

@Observable
final class Draft {
    var title = ""
}

struct DraftScreen: View {
    @State private var draft = Draft()

    var body: some View {
        VStack(spacing: 12) {
            DraftEditor()
            DraftPreview()
            Button("Clear") { draft.title = "" }
        }
        .environment(draft)
        .padding()
    }
}

struct DraftEditor: View {
    @Environment(Draft.self) private var draft

    var body: some View {
        @Bindable var editor = draft
        TextField("Title", text: $editor.title)
    }
}

struct DraftPreview: View {
    @Environment(Draft.self) private var draft

    var body: some View {
        Text(draft.title.isEmpty ? "Untitled" : draft.title)
    }
}
```

Type “Chapter 1”. The preview should update as the title changes. Press Clear. The field and preview should both return to their initial state.

## Which mechanism does what?

| Need | Choice | In this screen |
|---|---|---|
| Keep the same reference across parent rebuilds | `@State` | DraftScreen owns one Draft. |
| Track reads of model properties | `@Observable` | The preview reads title when building its text. |
| Pass an instance down the tree | `.environment(draft)` | Both children receive the same instance. |
| Look up the injected instance | `@Environment(Draft.self)` | Each child requests the matching type. |
| Supply a writable property to a control | `@Bindable` | The editor projects title as a binding. |

For a single field passed one level, a `@Binding` parameter is simpler. For an existing `ObservableObject` using `@Published`, keep its ownership with `@StateObject` and use `@ObservedObject` for a borrowed reference. Typed Observation and the older `.environmentObject` mechanism have different lookup APIs.

## If the preview stops updating

Check that the ancestor injects the model on every route, including sheets and test hosts. Verify that the editor and preview read the same instance and that neither child creates a new draft in `body`. If one child resets when rows move, check [stable IDs](../architecture/state-management.md#try-a-reorder). For a callback that sees different environment values, see [environment capture](../architecture/deferred-callback-environment-binding.md).
