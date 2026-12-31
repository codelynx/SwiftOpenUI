import SwiftOpenUI

/// A host's view identities across its passes (#173, RFC #37).
///
/// Android has one host per session, and every rebuild renders the whole
/// tree from it: nested stateful views get no host of their own (their
/// storages are wired to this one). So one recorder sees every view, at its
/// full path, and the stateful views' state is kept here by identity.
final class AndroidLifecycle {
    let recorder = ViewPassRecorder()
    let appearance = ViewAppearanceTracker()
    /// Each stateful view's @State / @StateObject, carried across rebuilds
    /// by identity (RFC #37).
    private(set) var childState: [ViewIdentity: ChildStateSlot] = [:]
    /// What a view without @State keeps by identity: the pages open in a
    /// NavigationStack without a path.
    let restorable = RestorableStateStore()

    /// Restore the stateful view `view` at the current path from the view
    /// it replaces, then keep its storages; nil outside this host's pass. A
    /// second view claiming the same identity in one pass restores nothing.
    @discardableResult
    func adoptChild<V: View>(_ view: V) -> ChildStateSlot? {
        guard let identity = recorder.record(V.self) else { return nil }
        let slot = childState[identity] ?? ChildStateSlot()
        childState[identity] = slot
        if recorder.timesRecorded(identity) == 1 {
            slot.adopt(view)
        }
        return slot
    }

    /// Finish a pass: the lifecycle actions to run, after dropping the state
    /// of views that went away.
    func commit(_ result: ViewPassResult) -> ViewAppearanceActions {
        restorable.commit(result)
        // Two views claimed one identity: neither restores next time.
        for identity in result.collisions {
            childState[identity]?.reset()
        }
        for identity in result.disappeared {
            childState[identity] = nil
        }
        return appearance.commit(result)
    }
}

/// Android ViewHost — holds the root view builder and re-renders to JSON on state change.
/// Session-scoped: survives Activity recreation. Owned by the global session, not by any Activity.
public class AndroidViewHost: AnyViewHost {
    let buildBody: () -> String
    var capturedEnvironment: EnvironmentValues
    /// This host's view identities, appearance and child state (#173, RFC #37).
    let lifecycle = AndroidLifecycle()

    /// After a state change triggers scheduleRebuild(), the new JSON is stored here.
    /// The JNI caller reads it after nativeOnButtonClick returns.
    public var pendingJSON: String?

    /// When true, the next rebuild should not restore focus from InputSnapshot.
    /// Set by setProgrammatic(nil) on @FocusState to actively clear focus.
    public var suppressFocusRestore: Bool = false

    public init(buildBody: @escaping () -> String) {
        self.buildBody = buildBody
        self.capturedEnvironment = getCurrentEnvironment()
    }

    /// Set to true when a state change occurs but rebuild hasn't happened yet.
    public var needsRebuild = false

    public func scheduleRebuild() {
        // Mark that state changed. The actual rebuild is deferred to the
        // JNI caller (nativeOnButtonClick/nativeOnTextInput) to avoid
        // stack overflow from deep JNI→Swift→rebuild→render call chains.
        needsRebuild = true
    }

    public func suppressNextFocusRestore() {
        suppressFocusRestore = true
    }

    func rebuild() {
        let prev = getCurrentEnvironment()
        setCurrentEnvironment(capturedEnvironment)
        androidShouldClearFocus = suppressFocusRestore
        pendingJSON = render()
        setCurrentEnvironment(prev)
        suppressFocusRestore = false
    }

    // MARK: - Pass

    /// The host whose body is being built, if any.
    private(set) static var currentBuilding: AndroidViewHost?

    /// How many times `render()` rebuilds in a row when the lifecycle
    /// actions keep changing state, before it returns.
    static let maxPassesPerRender = 8

    /// Render the body as one pass (views register their identity, state
    /// and lifecycle actions with this host), then run the pass's
    /// onAppear / onDisappear actions. An action that changes state renders
    /// again, so the returned tree shows it.
    func render() -> String {
        var json = renderPass()
        var passes = 1
        while needsRebuild, passes < AndroidViewHost.maxPassesPerRender {
            needsRebuild = false
            json = renderPass()
            passes += 1
        }
        return json
    }

    private func renderPass() -> String {
        let prevHost = androidCurrentHost
        let prevBuilding = AndroidViewHost.currentBuilding
        androidCurrentHost = self
        AndroidViewHost.currentBuilding = self
        androidBeginRenderPass()
        lifecycle.recorder.beginPass()
        let json = buildBody()
        let actions = lifecycle.commit(lifecycle.recorder.endPass())
        AndroidViewHost.currentBuilding = prevBuilding
        androidCurrentHost = prevHost
        actions.run()
        return json
    }
}
