/// `onAppear` / `onDisappear` by view identity, across a host's passes.
///
/// Step 2 of `docs/proposals/rebuild-appearance-and-expansion.md` (#173).
/// A view appears when its identity is present after a pass and wasn't
/// after the previous one; it disappears when the reverse is true. Only a
/// full structural rebuild is a pass (`ViewPassRecorder`), so a narrow
/// in-place update never fires either action.
///
/// How a host uses it:
///
///     recorder.beginPass()
///     // while rendering an OnAppearView / OnDisappearView:
///     tracker.registerAppear(action, for: recorder.record(Self.self))
///     tracker.registerDisappear(action, for: recorder.record(Self.self))
///     let result = recorder.endPass()
///     let actions = tracker.commit(result)
///     // once the native tree is in place, through the backend's deferral:
///     actions.run()
///
/// When the host itself goes away, run `tracker.teardown()`'s actions.
/// Render thread only.

/// The lifecycle actions one pass produced, in the order to run them.
public struct ViewAppearanceActions {
    /// `onDisappear` of views that went away, with the action registered
    /// the last time each was rendered.
    public var disappear: [() -> Void] = []
    /// `onAppear` of views that are new in this pass.
    public var appear: [() -> Void] = []

    /// No actions.
    public init() {}

    public var isEmpty: Bool { disappear.isEmpty && appear.isEmpty }

    /// Run disappear actions, then appear actions.
    public func run() {
        for action in disappear { action() }
        for action in appear { action() }
    }
}

public final class ViewAppearanceTracker {
    /// Registered in the pass in progress.
    private var pendingAppear: [ViewIdentity: [() -> Void]] = [:]
    private var pendingDisappear: [ViewIdentity: [() -> Void]] = [:]
    /// `onDisappear` actions of the views present after the last pass.
    private var liveDisappear: [ViewIdentity: [() -> Void]] = [:]

    public init() {}

    /// Register a view's `onAppear` for this pass. `identity` is what the
    /// host's `ViewPassRecorder.record` returned; with nil (outside a
    /// pass) nothing is registered and the caller keeps its own behavior.
    /// Returns whether it was registered.
    @discardableResult
    public func registerAppear(_ action: @escaping () -> Void, for identity: ViewIdentity?) -> Bool {
        guard let identity else { return false }
        pendingAppear[identity, default: []].append(action)
        return true
    }

    /// Register a view's `onDisappear` for this pass. As `registerAppear`.
    @discardableResult
    public func registerDisappear(_ action: @escaping () -> Void, for identity: ViewIdentity?) -> Bool {
        guard let identity else { return false }
        pendingDisappear[identity, default: []].append(action)
        return true
    }

    /// Finish a pass: the actions to run for `result`, from
    /// `ViewPassRecorder.endPass()`.
    ///
    /// Views that share an identity (a collision) each get their own
    /// action: they appear and disappear together.
    public func commit(_ result: ViewPassResult) -> ViewAppearanceActions {
        var actions = ViewAppearanceActions()
        for identity in result.disappeared.sorted(by: Self.order) {
            actions.disappear += liveDisappear[identity] ?? []
        }
        for identity in result.appeared.sorted(by: Self.order) {
            actions.appear += pendingAppear[identity] ?? []
        }

        // Keep the newest onDisappear of each present view: the one from
        // this pass if it was rendered, else (pinned) the one it had.
        var live: [ViewIdentity: [() -> Void]] = [:]
        for identity in result.present {
            if let fresh = pendingDisappear[identity] {
                live[identity] = fresh
            } else if let kept = liveDisappear[identity], !result.appeared.contains(identity) {
                live[identity] = kept
            }
        }
        liveDisappear = live
        pendingAppear = [:]
        pendingDisappear = [:]
        return actions
    }

    /// Drop what this pass registered (the pass was cancelled).
    public func cancel() {
        pendingAppear = [:]
        pendingDisappear = [:]
    }

    /// The host is going away: every present view disappears.
    public func teardown() -> ViewAppearanceActions {
        var actions = ViewAppearanceActions()
        for identity in liveDisappear.keys.sorted(by: Self.order) {
            actions.disappear += liveDisappear[identity] ?? []
        }
        liveDisappear = [:]
        cancel()
        return actions
    }

    /// A stable order for one pass's actions: tree order by path (a parent
    /// before its descendants, siblings by position), not hash order.
    static func order(_ a: ViewIdentity, _ b: ViewIdentity) -> Bool {
        for (x, y) in zip(a.path.components, b.path.components) where x != y {
            switch (x, y) {
            case let (.child(i), .child(j)), let (.branch(i), .branch(j)):
                return i < j
            default:
                return x.description < y.description
            }
        }
        if a.path.components.count != b.path.components.count {
            return a.path.components.count < b.path.components.count
        }
        return a.description < b.description
    }
}
