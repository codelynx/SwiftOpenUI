# State, identity and lifetime

[Documentation](../index.md) · [State API](../api/state.md)

A view value can be created many times during a single visible lifetime. The host associates stored state with the identity of the view that owns it. This lets a parent change its layout without resetting every child's edits.

## Try a reorder

Use the following view as the content of the [first app](../guides/getting-started.md#your-first-app).

```swift
struct Score: View {
    let player: String
    @State private var points = 0

    var body: some View {
        Button("\(player) • \(points)") { points += 1 }
    }
}

struct Scoreboard: View {
    @State private var players = ["Aki", "Bo"]

    var body: some View {
        VStack {
            Button("Reverse") { players.reverse() }
            ForEach(players, id: \.self) { player in
                Score(player: player)
            }
        }
    }
}
```

Tap Aki twice and reverse the order. The two points should follow Aki. The strings are unique and stable here. In an editable roster, use a permanent player ID because a name can change or repeat. Using array positions as IDs would attach the score to a position.

## What the host keeps

| Concern | Mechanism | Consequence |
|---|---|---|
| Identifying a child | [ViewPath and ViewPassRecorder](../../Sources/SwiftOpenUI/State/ViewIdentity.swift) record structure, element IDs and explicit identity | A changed `.id` starts a new identity. Duplicate identities make restoration ambiguous. |
| Values owned by a child | [ChildStateSlot](../../Sources/SwiftOpenUI/State/ChildState.swift) carries state across matching rebuilds | Use `@State` for local edits. Move data into a surviving ancestor if it must outlive removal. |
| Platform widget state | [RestorableStateStore](../../Sources/SwiftOpenUI/State/RestorableState.swift) holds values the renderer saves | Scroll offsets, disclosure expansion and selection depend on backend support. |
| Arrival and removal | [ViewAppearanceTracker](../../Sources/SwiftOpenUI/State/ViewAppearance.swift) compares recorded appearances | A parent rebuild alone should not repeat the child's startup work. |

A binding writes through to storage owned elsewhere. For an observable reference, `@Bindable` projects writable properties into bindings. Observation tracks reads made while building a view. A callback invoked later must run with the right [environment](deferred-callback-environment-binding.md).

## Effects and cancellation

Use `.onAppear` for work tied to presentation and `.onDisappear` for cleanup. `.task` starts on appearance and requests cancellation on disappearance. Long operations must cooperate with cancellation. A virtualized row may disappear as it scrolls away. Web content built outside a host pass can miss the disappearance callback. Keep essential persistence independent of that callback.

`.onChange` observes transitions between renders on GTK4, Win32 and Web. Android lacks this modifier's renderer. Put required validation in the model or the action that commits the change.

See [identity tests](../../Tests/SwiftOpenUITests/ViewIdentityTests.swift) and [Android child-state tests](../../Tests/BackendTests/AndroidTests/AndroidChildStateTests.swift) for examples of insertion, removal, collisions and task lifetime.
