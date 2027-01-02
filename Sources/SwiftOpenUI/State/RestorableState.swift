/// UI-only widget state that survives a host's rebuilds, by view identity.
///
/// Steps 4–5 of `docs/proposals/rebuild-appearance-and-expansion.md` (#175),
/// the core of `docs/proposals/restorable-widget-state.md`.
///
/// Some state lives only in a widget, never in a `StateStorage`: whether a
/// `DisclosureGroup` without a binding is expanded, a scroll offset. A full
/// rebuild replaces the widget, so without help that state resets. The
/// store keeps it per view identity (`ViewIdentity`, #177):
///
/// - **Write-through.** When the user changes the state (expands a group,
///   scrolls), the widget writes it with `set(_:for:)` under the identity
///   it was rendered with. No walk of the outgoing widget tree is needed.
/// - **Restore at render.** A widget rendered in a pass reads its state with
///   `value(_:for:)` and starts from it.
/// - **Released with the view.** `commit(_:)` after each pass drops the
///   entries of views that disappeared, as SwiftUI drops a hidden view's
///   state, and of identities two views claimed (never restore into the
///   wrong widget). Pinned views keep theirs.
///
/// A host keeps one store next to its `ViewPassRecorder`, and hands it to
/// the host that replaces it, as with `ViewAppearanceTracker`.
/// Render thread only.
public final class RestorableStateStore {
    private var values: [ViewIdentity: Any] = [:]

    public init() {}

    /// The state stored for `identity`, if any and of type `T`.
    public func value<T>(_ type: T.Type, for identity: ViewIdentity?) -> T? {
        guard let identity else { return nil }
        return values[identity] as? T
    }

    /// Store (or, with nil, clear) the state for `identity`. With a nil
    /// identity (rendered outside a pass) nothing is stored.
    public func set<T>(_ value: T?, for identity: ViewIdentity?) {
        guard let identity else { return }
        values[identity] = value
    }

    /// After a pass: keep only the state of views still present, and
    /// drop any identity two views claimed.
    public func commit(_ result: ViewPassResult) {
        values = values.filter { result.present.contains($0.key) && !result.collisions.contains($0.key) }
    }

    /// The host is going away.
    public func removeAll() {
        values = [:]
    }

    /// How many identities have stored state.
    public var count: Int { values.count }
}

// MARK: - onChange

private struct OnChangePrevious<Value> { let value: Value }

extension RestorableStateStore {
    /// Run `action` with the old value if the `.onChange` view of type `V` at
    /// the current path had another value in the last pass of this store's host
    /// (#476). Kept by identity, so other hosts' rebuilds and views coming or
    /// going don't mix values up. Nothing is compared outside a pass.
    public func fireOnChange<V, Value: Equatable>(_ type: V.Type, _ value: Value, recorder: ViewPassRecorder,
                                                  _ action: (Value, Value) -> Void) {
        guard let identity = recorder.record(type) else { return }
        // Two views claiming one identity can't be told apart: compare neither.
        let previous = recorder.timesRecorded(identity) == 1
            ? self.value(OnChangePrevious<Value>.self, for: identity) : nil
        set(OnChangePrevious(value: value), for: identity)
        if let previous, previous.value != value { action(previous.value, value) }
    }
}
