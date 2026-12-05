/// A stateful child view's state across its parent's rebuilds (RFC #37,
/// `docs/proposals/child-state-reconciliation.md`).
///
/// A parent's body creates a new child struct on every evaluation, and with
/// it new `@State` / `@StateObject` storages. A backend keeps one slot per
/// child identity (`ViewIdentity`, #177), next to the child's appearance
/// state, and calls `adopt(_:)` with each new child struct before installing
/// its state. The slot copies the previous storages' values into the new
/// ones (`@StateObject` takes over the same object; its factory doesn't
/// run), then keeps the new storages for the next rebuild.
///
/// The identity includes the child's type, so a type change never restores.
/// A slot is released with its identity: when the child disappears from a
/// pass, its slot goes with it, as SwiftUI drops a hidden view's state.
/// Render thread only.
public final class ChildStateSlot {
    private var storages: [AnyStateStorage] = []
    private var viewType: ObjectIdentifier?

    public init() {}

    /// Restore `view`'s new storages from the previous child's, then keep
    /// them. Returns whether anything was restored.
    @discardableResult
    public func adopt<V: View>(_ view: V) -> Bool {
        let current = stateStorages(of: view)
        var restored = false
        if viewType == ObjectIdentifier(V.self), storages.count == current.count {
            for (new, old) in zip(current, storages) where new !== old {
                new.restoreValue(from: old)
                restored = true
            }
        }
        storages = current
        viewType = ObjectIdentifier(V.self)
        return restored
    }

    /// Forget the kept storages: the next `adopt` starts fresh. Used when
    /// two children claimed this slot's identity in one pass.
    public func reset() {
        storages = []
        viewType = nil
    }
}

/// A view's state storages (`@State`, `@StateObject`, `@FocusState`, …),
/// in declaration order.
public func stateStorages<V>(of view: V) -> [AnyStateStorage] {
    Mirror(reflecting: view).children.compactMap { ($0.value as? AnyStateStorageProvider)?.anyStorage }
}
