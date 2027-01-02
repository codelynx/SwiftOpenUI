import WinSDK
import CWin32
import CWin32Bridge
import SwiftOpenUI
import Foundation
#if canImport(Observation)
import Observation
#endif

/// Hosts a stateful view's Win32 HWND subtree. The container HWND
/// is stable across re-renders; only its children are replaced.
///
/// Uses PostMessage(WM_SWIFTUI_REBUILD) for coalesced scheduling
/// instead of GTK's g_idle_add.
/// What one presenting view has open: a sheet or a cover (#467).
protocol Win32Presentation: AnyObject {
    /// The presenting view went: close what it has open, from the message
    /// loop, without changing the app's `isPresented`.
    func presenterGone()
}

/// A host's view identities and lifecycle actions across its passes
/// (#173). It outlives the host when the host belongs to a parent's pass:
/// a parent's full rebuild destroys and recreates its stateful children's
/// hosts, and the new host takes over the old one's lifecycle, so its views
/// don't appear again.
final class Win32Lifecycle {
    /// Replaced when the views' appearance ends but their state stays
    /// (`endAppearance()`, a lazy row scrolled out of view), so the next
    /// pass sees every view as new.
    private(set) var recorder = ViewPassRecorder()
    let appearance = ViewAppearanceTracker()
    /// UI-only widget state kept across passes (#175).
    let restorable = RestorableStateStore()
    /// This view's own @State / @StateObject, carried across its parent's
    /// rebuilds (RFC #37). Used when this lifecycle belongs to a stateful
    /// child.
    let childState = ChildStateSlot()
    /// Lifecycles of the stateful children rendered in this host's passes.
    var children: [ViewIdentity: Win32Lifecycle] = [:]
    /// What the presenting views rendered in this host's passes have open,
    /// until the view goes: its sheet or cover then closes.
    var presentations: [ViewIdentity: Win32Presentation] = [:]
    /// For a lazy row (#287): its views have appeared and haven't
    /// disappeared, so a new lazy stack of the next generation builds it
    /// again rather than letting it disappear.
    var lazyRowAlive = false
    /// The rows of the lazy containers rendered in this host's passes, by
    /// the container's identity (#287).
    private var lazyContainers: [ViewIdentity: Win32LazyRows] = [:]

    /// The rows of the lazy container being rendered now, in this
    /// lifecycle's pass; nil outside it. The container records an identity
    /// of its own at its path, so its rows go when it disappears.
    func lazyRows() -> Win32LazyRows? {
        guard let identity = recorder.record(Win32LazyContainerMarker.self) else { return nil }
        if let existing = lazyContainers[identity] { return existing }
        let created = Win32LazyRows()
        lazyContainers[identity] = created
        return created
    }

    /// The lifecycle for a stateful child of `type` at the current path, or
    /// nil outside this host's pass.
    func child(_ type: Any.Type) -> Win32Lifecycle? {
        guard let identity = recorder.record(type) else { return nil }
        return lifecycle(for: identity)
    }

    private func lifecycle(for identity: ViewIdentity) -> Win32Lifecycle {
        if let existing = children[identity] { return existing }
        let created = Win32Lifecycle()
        children[identity] = created
        return created
    }

    /// The lifecycle for the stateful child `view` at the current path, with
    /// its state restored from the child this pass replaces (RFC #37); nil
    /// outside this host's pass. A second child claiming the same identity
    /// in one pass restores nothing.
    func adoptChild<V: View>(_ view: V) -> Win32Lifecycle? {
        guard let identity = recorder.record(V.self) else { return nil }
        let child = lifecycle(for: identity)
        if recorder.timesRecorded(identity) == 1 {
            child.childState.adopt(view)
        }
        return child
    }

    /// Finish a pass: this host's actions, plus every view of a stateful
    /// child that went away.
    func commit(_ result: ViewPassResult) -> ViewAppearanceActions {
        restorable.commit(result)
        // By what is present, not by what disappeared: a scrolled-out row's
        // recorder starts over (`endAppearance()`).
        for identity in Array(presentations.keys) where !result.present.contains(identity) {
            presentations.removeValue(forKey: identity)?.presenterGone()
        }
        // Two children claimed one identity: neither restores next time.
        for identity in result.collisions {
            children[identity]?.childState.reset()
        }
        var actions = appearance.commit(result)
        for identity in result.disappeared {
            if let gone = children.removeValue(forKey: identity) {
                actions.disappear += gone.teardown().disappear
            }
            if let gone = lazyContainers.removeValue(forKey: identity) {
                actions.disappear += gone.teardown().disappear
            }
        }
        return actions
    }

    /// Everything in this host and its stateful children disappears, but
    /// keeps its state: a lazy row scrolled out of view (#287). The next
    /// pass sees every view as new, so they appear again. State, restorable
    /// state and the children's lifecycles stay.
    func endAppearance() -> ViewAppearanceActions {
        var actions = appearance.teardown()
        recorder = ViewPassRecorder()
        for child in children.values {
            actions.disappear += child.endAppearance().disappear
        }
        for container in lazyContainers.values {
            actions.disappear += container.endAppearance().disappear
        }
        return actions
    }

    /// Everything in this host and its stateful children disappears.
    func teardown() -> ViewAppearanceActions {
        restorable.removeAll()
        presentations.values.forEach { $0.presenterGone() }
        presentations = [:]
        var actions = appearance.teardown()
        for child in children.values {
            actions.disappear += child.teardown().disappear
        }
        children = [:]
        for container in lazyContainers.values {
            actions.disappear += container.teardown().disappear
        }
        lazyContainers = [:]
        return actions
    }
}

// MARK: - Whose @Observable reads are whose (#449, #463)
//
// Swift's observation tracking merges a nested scope's reads into the scope
// around it, and has no way to suspend that. A child host built inside its
// parent's scope therefore subscribed every ancestor to the child's reads:
// each change rebuilt the whole window. GTK4 fixed this in #456; this is the
// same design.
//
// A host doesn't wrap its whole build in one scope. It opens a scope only
// around its own code: evaluating a body, a ForEach's content, a value an
// `.onChange` compares. Between those, with no scope open, it renders
// children in the usual order, so a child host's reads reach only the child.

/// Which host the code running now reads for, and whether one of its scopes
/// is open. UI thread only.
struct Win32ObservationScope {
    fileprivate static var current: (owner: Win32ViewHost?, isOpen: Bool) = (nil, false)

    /// How many hosts' tracking scopes are open on the stack now. Swift adds
    /// whatever a nested scope reads to every scope around it, so a scope
    /// opened inside another doesn't read its build token: a child's next
    /// build would change it and so rebuild every host around it too.
    fileprivate static var openScopes = 0

    #if DEBUG
    /// Scopes opened and not ended, for the tests: each is an observer on
    /// every property it read. Swift calls `onChange` once, as a scope ends.
    static var liveScopes: Int { liveLock.withLock { live } }
    private static let liveLock = NSLock()
    nonisolated(unsafe) private static var live = 0
    fileprivate static func countLive(_ change: Int) { liveLock.withLock { live += change } }
    #endif

    /// Run `work`, whose own reads are `owner`'s, starting with no scope
    /// open; with no owner, nobody's.
    static func with<T>(owner: Win32ViewHost?, _ work: () -> T) -> T {
        let previous = current
        current = (owner, false)
        defer { current = previous }
        return work()
    }
}

#if canImport(Observation)
/// Ends observation scopes, which Swift only does when something they read
/// changes: each scope reads the token, and `endScopes` changes it.
private final class Win32BuildToken: Observable, @unchecked Sendable {
    private let registrar = ObservationRegistrar()
    private let lock = NSLock()
    /// The thread in `endScopes`, whose `onChange` calls mean no change. A
    /// real change on another thread meanwhile still counts.
    private var endingThread: Thread?
    private var value: Int { 0 }

    var isEndingScopes: Bool {
        lock.lock()
        defer { lock.unlock() }
        return endingThread === Thread.current
    }

    func track() { registrar.access(self, keyPath: \.value) }

    func endScopes() {
        setEndingThread(Thread.current)
        registrar.withMutation(of: self, keyPath: \.value) {}
        setEndingThread(nil)
    }

    private func setEndingThread(_ thread: Thread?) {
        lock.lock()
        endingThread = thread
        lock.unlock()
    }
}
#endif

/// Run `work`, a piece of the current host's own code, with its @Observable
/// reads tracked: a change to one rebuilds that host. Anything rendered
/// inside is tracked with it, child hosts included, so render children
/// outside.
func win32TrackOwnReads<T>(_ work: () -> T) -> T {
    guard let owner = Win32ObservationScope.current.owner, !Win32ObservationScope.current.isOpen else {
        return work()
    }
    Win32ObservationScope.current.isOpen = true
    defer { Win32ObservationScope.current.isOpen = false }
    return owner.withObservationRebuild(work)
}

/// A primitive that reads nothing @Observable while it renders itself,
/// outside `win32TrackOwnReads`: its child views render with no scope open,
/// so the child hosts among them keep their reads to themselves. A leaf
/// that only uses its stored values has it too, to save the scope.
///
/// A primitive without this is tracked as a whole. That's always safe, but
/// the parent then also rebuilds for the reads of child hosts inside it.
/// Before adding it, check `winCreateWidget` and every helper it calls:
/// wrap every binding read and every call to a closure from the app.
protocol WinRendersChildrenUntracked {}

/// A host, not kept alive.
struct Win32WeakHost {
    weak var host: Win32ViewHost?
}

public class Win32ViewHost: AnyViewHost, DependencyTrackingHost {
    /// Hosts whose body is being built, innermost last.
    private(set) static var rendering: [Win32ViewHost] = []

    /// The host whose body is being built, if any.
    static var current: Win32ViewHost? { rendering.last }

    let lifecycle: Win32Lifecycle

    /// True when the lifecycle belongs to the parent host's pass, which
    /// then decides when its views disappear.
    private let lifecycleOwnedByParent: Bool

    /// Phase 6: storages read during last body evaluation.
    public var lastReadSet: Set<ObjectIdentifier>?
    /// Phase 7: generation snapshots for input-equality short-circuiting.
    public var lastInputSnapshot: [StorageSnapshot]?

    /// The stable container HWND that persists across rebuilds.
    public let container: HWND

    /// Closure that builds the view body and returns the root child HWND.
    public let buildBody: (RenderContext) -> HWND?

    /// Closure that describes the current view body without creating HWNDs.
    public let describeBody: () -> Win32DescriptorNode

    /// The render context for creating child windows.
    private let context: RenderContext

    /// Captured environment at initial render time, restored during rebuilds.
    private var capturedEnvironment: EnvironmentValues?

    /// Objects read by body via `@Environment(Type.self)` during the
    /// last successful render. Re-pushed into the environment before
    /// each rebuild so body's lookups find the same objects even when
    /// the originating `.environment(object)` modifier lives below
    /// this ViewHost in the render tree (and therefore isn't
    /// guaranteed to re-run the push before body's next read). Filled
    /// by `endEnvironmentReadTracking()` after each buildBody.
    private var capturedInjectedObjects: [ObjectIdentifier: AnyObject] = [:]

    /// Animation captured at initial render time from a wrapping .animation()
    /// modifier. Restored during every rebuild so D2D surfaces see the
    /// animation context even though AnimatedView.winCreateWidget doesn't
    /// re-run (it's outside the host).
    private var capturedAnimation: Animation?

    /// Animation captured at scheduleRebuild time from withAnimation().
    /// Single-use: consumed during the next rebuild, then cleared.
    private var pendingAnimation: Animation?

    /// Set by `withObservationTracking`'s onChange callback. When true,
    /// the next rebuild was triggered by an @Observable mutation and
    /// MUST skip the narrow text/color path and the Phase 7 input-
    /// snapshot skip. Both paths return without re-running body under
    /// `withObservationTracking`, which would leave @Observable
    /// subscriptions dead after the first change. Mirrors GTK4's
    /// `observationDidFire` flag in `GTKViewHost.swift`.
    private var observationDidFire = false

    /// True when `buildBody` tracks the body's own reads piece by piece
    /// (`win32TrackOwnReads`), so child hosts build outside this host's
    /// scopes (#463). False for any other build closure, which is tracked
    /// as a whole, nested hosts included.
    var tracksOwnReads = false

    #if canImport(Observation)
    /// Read in every scope this host opens and changed by each new build,
    /// which ends the scopes of the build before it.
    private let buildToken = Win32BuildToken()
    /// Read instead of `buildToken` by the scope of a describe-only update
    /// (`tryTextColorMutationRebuild`), which leaves the last build's
    /// scopes alone, so each such update ends only the one before it (#472).
    private let describeToken = Win32BuildToken()
    /// The token the scopes opened now read.
    private var currentToken: Win32BuildToken { describing ? describeToken : buildToken }
    private var describing = false
    #endif

    /// Counts this host's builds. A scope remembers the build that opened
    /// it, and a change seen by a scope from an older build is ignored: a
    /// nested scope (see `Win32ObservationScope.openScopes`) isn't ended by
    /// the token. Guarded by `lock`.
    private var buildGeneration = 0

    private let lock = NSLock()
    private var scheduled = false
    private var isContainerAlive = true
    private var suppressFocusRestoreOnce = false
    /// Set by `scheduleFullRebuild()`: the next rebuild re-runs the body
    /// even though no tracked storage changed.
    private var fullRebuildRequested = false
    /// Set by `contentReplaced(environment:)`: the next rebuild re-runs the
    /// body, though no state it read changed. The narrow text/color path
    /// may still apply it.
    private var isContentReplaced = false
    private var interactiveUpdateDepth = 0
    private var rebuildDeferredDuringInteraction = false

    /// Current child HWND inside the container.
    private var currentChild: HWND?

    /// Whether the last build split a custom view into the views of its body
    /// (docs/proposals/multi-view-bodies.md). Such a view has no host or
    /// window of its own, and descriptors describe it whole, so this host
    /// skips the narrow path: a change rebuilds it fully.
    var containsSplitViews = false

    /// The current child's natural size, as built (before the container's
    /// size is applied to it). A full rebuild that changes it tells the
    /// layouts above the host (#71).
    var childNaturalSize: WinSize?

    /// Descriptor/executor bookkeeping for narrow text/color host integration.
    private(set) var retainedDescriptorRoot: Win32RetainedDescriptorNode?
    private(set) var retainedExecutorRoot: Win32RetainedExecutorNode?

    /// The root window to post rebuild messages to.
    private var rootWindow: HWND?

    public convenience init(context: RenderContext,
                            buildBody: @escaping (RenderContext) -> HWND?,
                            describeBody: @escaping () -> Win32DescriptorNode) {
        self.init(context: context, buildBody: buildBody, describeBody: describeBody, lifecycle: nil)
    }

    /// `lifecycle` is the parent pass's lifecycle for this view, so it
    /// survives the parent rebuilding this host; nil for a host of its own.
    init(context: RenderContext,
         buildBody: @escaping (RenderContext) -> HWND?,
         describeBody: @escaping () -> Win32DescriptorNode,
         lifecycle: Win32Lifecycle?) {
        self.lifecycle = lifecycle ?? Win32Lifecycle()
        self.lifecycleOwnedByParent = lifecycle != nil
        self.context = context
        self.buildBody = buildBody
        self.describeBody = describeBody

        Win32ViewHost.registerContainerClass(hInstance: context.hInstance)

        let containerHwnd = CreateWindowExW(
            0,
            Win32ViewHost.containerClassName,
            nil,
            DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
            0, 0, 0, 0,
            context.parent,
            nil,
            context.hInstance,
            nil
        )!

        self.container = containerHwnd
        markHostedNodeKind(containerHwnd, .hostContainer)

        let retained = Unmanaged.passRetained(self).toOpaque()
        win32_SetWindowLongPtrW(containerHwnd, GWLP_USERDATA, LONG_PTR(Int(bitPattern: retained)))

        self.rootWindow = findRootWindow(from: context.parent)
    }

    /// Add the initial child HWND to the container.
    /// Sizes the container to match the child's natural size.
    public func addChild(_ child: HWND) {
        currentChild = child
        SetParent(child, container)
        invalidateInheritedBackgrounds()
        syncExpandFlagsFromChild()

        var childRect = RECT()
        GetWindowRect(child, &childRect)
        let w = childRect.right - childRect.left
        let h = childRect.bottom - childRect.top
        childNaturalSize = WinSize(width: w, height: h)
        if w > 0 || h > 0 {
            SetWindowPos(container, nil, 0, 0, w, h, UINT(SWP_NOZORDER | SWP_NOMOVE))
        }
        layoutChild()
        captureRetainedDescriptorState()
    }

    /// Schedule a coalesced rebuild via PostMessage.
    /// True between `scheduleRebuild()` and the rebuild running.
    var isRebuildScheduled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return scheduled
    }

    /// Rebuild the body although no tracked state changed: a widget's own
    /// UI state, kept in `lifecycle.restorable`, changed and the body must
    /// render it (#175). Skips the unchanged-inputs check and the narrow
    /// text/color path.
    func scheduleFullRebuild() {
        lock.lock()
        fullRebuildRequested = true
        lock.unlock()
        scheduleRebuild()
    }

    /// The host whose view presents this host's content (an open sheet's,
    /// cover's or popover's), which this host joins (`presentedHosts`).
    weak var presenter: Win32ViewHost? {
        didSet { presenter?.join(self) }
    }

    /// The hosts of what this host's views present. A @State write rebuilds
    /// only the host that owns the state, and the content may read that
    /// state through a binding, which this host's own build may not even
    /// re-run (the narrow path): each rebuild asks them to rebuild too, and
    /// one whose inputs changed does.
    private var presentedHosts: [Win32WeakHost] = []

    private func join(_ host: Win32ViewHost) {
        guard host !== self else { return }
        presentedHosts.removeAll { $0.host == nil || $0.host === host }
        presentedHosts.append(Win32WeakHost(host: host))
    }

    /// Rebuild the hosts of what this host's views present whose inputs
    /// changed, if they read any.
    private func rebuildChangedPresentedHosts() {
        presentedHosts.removeAll { $0.host == nil }
        for host in presentedHosts.compactMap(\.host) {
            if let snapshot = host.lastInputSnapshot, !snapshot.isEmpty, !inputsUnchanged(snapshot: snapshot) {
                host.scheduleRebuild()
            }
        }
    }

    /// What the body shows was replaced from outside (an open sheet's
    /// content, by its presenting view's rebuild): rebuild with
    /// `environment`, though no state the body read changed. In place if
    /// that's enough, keeping the content's focus and edits.
    func contentReplaced(environment: EnvironmentValues) {
        capturedEnvironment = environment
        // The objects the last body read may have been replaced too; those
        // from outside the body are in `environment`.
        capturedInjectedObjects = [:]
        lock.lock()
        isContentReplaced = true
        lock.unlock()
        scheduleRebuild()
    }

    public func scheduleRebuild() {
        lock.lock()
        let currentAnim = getCurrentAnimation()
        guard isContainerAlive else {
            lock.unlock()
            return
        }
        // Scheduled even during an interaction: `rebuild()` applies what it
        // can in place and defers only a full rebuild.
        if let currentAnim {
            pendingAnimation = currentAnim
        }
        guard !scheduled else {
            lock.unlock()
            return
        }
        scheduled = true
        lock.unlock()

        if let root = rootWindow {
            let ptr = Unmanaged.passRetained(self).toOpaque()
            PostMessageW(root, WM_SWIFTUI_REBUILD, 0, LPARAM(Int(bitPattern: ptr)))
        }
    }

    /// While an interactive control owns pointer capture, rebuilds that the
    /// narrow path can apply in place still run (text beside a dragged
    /// slider keeps updating); a full rebuild, which would destroy the
    /// control, is deferred and posted once when the interaction ends.
    public func beginInteractiveUpdate() {
        lock.lock()
        defer { lock.unlock() }
        guard isContainerAlive else { return }
        interactiveUpdateDepth += 1
    }

    public func endInteractiveUpdate() {
        lock.lock()
        guard interactiveUpdateDepth > 0 else {
            lock.unlock()
            return
        }

        interactiveUpdateDepth -= 1
        guard interactiveUpdateDepth == 0,
              rebuildDeferredDuringInteraction,
              isContainerAlive,
              !scheduled else {
            lock.unlock()
            return
        }

        rebuildDeferredDuringInteraction = false
        scheduled = true
        let root = rootWindow
        lock.unlock()

        if let root = root {
            let ptr = Unmanaged.passRetained(self).toOpaque()
            PostMessageW(root, WM_SWIFTUI_REBUILD, 0, LPARAM(Int(bitPattern: ptr)))
        }
    }

    public func suppressNextFocusRestore() {
        lock.lock()
        suppressFocusRestoreOnce = true
        lock.unlock()
    }

    /// Build the body with observation tracking for @Observable support,
    /// as one pass (#173): views rendered in it register their lifecycle
    /// actions, which run once the new tree is in place. Every full build
    /// (initial and rebuild) comes through here; the narrow update doesn't.
    public func buildBodyWithTracking(_ context: RenderContext) -> HWND? {
        containsSplitViews = false
        Win32ViewHost.rendering.append(self)
        lifecycle.recorder.beginPass()
        let result = buildBodyObserved(context)
        let passResult = lifecycle.recorder.endPass()
        Win32ViewHost.rendering.removeLast()
        let actions = lifecycle.commit(passResult)
        // A build only to measure (a TabView's hidden page) runs nothing.
        if !actions.isEmpty, win32AppearanceSuppression == 0 {
            runOnMainThread(hwnd: rootWindow ?? container) { actions.run() }
        }
        return result
    }

    private func buildBodyObserved(_ context: RenderContext) -> HWND? {
        // Track `@Environment(Type.self)` reads so we can re-push the
        // same objects into env on rebuild even if the pushing
        // modifier lives below us in the render tree. Pairs with
        // `endEnvironmentReadTracking()` after body evaluates.
        beginEnvironmentReadTracking()

        lock.lock()
        buildGeneration += 1
        lock.unlock()
        #if canImport(Observation)
        // A change ends only the scopes that read it. End the others of the
        // last build too: they'd pile up on the model with every rebuild,
        // and rebuild this host for properties it no longer reads.
        buildToken.endScopes()
        describeToken.endScopes()
        #endif
        let result = tracksOwnReads
            ? Win32ObservationScope.with(owner: self) { buildBody(context) }
            : Win32ObservationScope.with(owner: self) { win32TrackOwnReads { buildBody(context) } }
        if let reads = endEnvironmentReadTracking() {
            capturedInjectedObjects = reads
        }
        return result
    }

    /// Render `render` outside this host's pass (a lazy row built on
    /// scroll, #287) while tracking what it reads as this host's
    /// dependencies, so state read only by those rows still rebuilds the
    /// host.
    func trackDeferredChildRender<R>(_ render: () -> R) -> R {
        beginDependencyTracking()
        // As in a pass: this host's own code in the row (its content
        // closure, unmarked primitives) opens this host's scopes, and a
        // child host in the row tracks itself (#472).
        let result: R? = Win32ObservationScope.with(owner: self) { render() }
        if let tracking = endDependencyTracking() {
            lastReadSet?.formUnion(tracking.readSet)
            if let snapshot = lastInputSnapshot, !snapshot.isEmpty {
                lastInputSnapshot = snapshot + tracking.snapshots
            }
        }
        return result!
    }

    /// Install the captured ancestor environment plus every injected
    /// object body read during its last render. Called at each
    /// rebuild entry point instead of `setCurrentEnvironment(captured)`
    /// alone, so descendant `@Environment(Type.self)` lookups survive
    /// even when the pushing modifier lives inside a parent's body.
    func installEffectiveEnvironment() {
        guard let captured = capturedEnvironment else { return }
        var env = captured
        for (typeID, object) in capturedInjectedObjects {
            env.setObjectByID(typeID, object)
        }
        setCurrentEnvironment(env)
    }

    /// Describe the body with observation tracking for @Observable support.
    /// Tracked as one piece: a child host describes as its inputs, without
    /// evaluating its body, so none of its reads land here.
    public func buildDescriptorWithTracking() -> Win32DescriptorNode {
        #if canImport(Observation)
        if #available(macOS 14.0, iOS 17.0, *) {
            describeToken.endScopes()
            describing = true
            defer { describing = false }
            return Win32ObservationScope.with(owner: self) { win32TrackOwnReads(describeBody) }
        }
        #endif
        return Win32ObservationScope.with(owner: self) { win32TrackOwnReads(describeBody) }
    }

    /// Run `work` with its @Observable reads tracked; a change to any of them
    /// schedules an observation-triggered rebuild of this host.
    fileprivate func withObservationRebuild<T>(_ work: () -> T) -> T {
        #if canImport(Observation)
        if #available(macOS 14.0, iOS 17.0, *) {
            let token = currentToken
            lock.lock()
            let generation = buildGeneration
            lock.unlock()
            #if DEBUG
            Win32ObservationScope.countLive(1)
            #endif
            return withObservationTracking {
                let nested = Win32ObservationScope.openScopes > 0
                Win32ObservationScope.openScopes += 1
                defer { Win32ObservationScope.openScopes -= 1 }
                if !nested { token.track() }
                return work()
            } onChange: { [weak self] in
                #if DEBUG
                Win32ObservationScope.countLive(-1)
                #endif
                guard let self, !token.isEndingScopes else { return }
                self.lock.lock()
                guard generation == self.buildGeneration else {
                    self.lock.unlock()
                    return
                }
                self.observationDidFire = true
                self.lock.unlock()
                self.scheduleRebuild()
            }
        }
        #endif
        return work()
    }

    /// Capture the current environment.
    public func captureEnvironment() {
        capturedEnvironment = getCurrentEnvironment()
    }

    /// Capture the current animation context (from a wrapping .animation()).
    public func captureAnimation() {
        capturedAnimation = getCurrentAnimation()
    }

    /// Perform the rebuild.
    public func rebuild() {
        invalidateInheritedBackgrounds()
        lock.lock()
        scheduled = false
        guard isContainerAlive else {
            lock.unlock()
            return
        }
        let shouldSuppressFocus = suppressFocusRestoreOnce
        suppressFocusRestoreOnce = false
        let fromObservation = observationDidFire
        observationDidFire = false
        let forceFull = fullRebuildRequested
        fullRebuildRequested = false
        let hasNewContent = isContentReplaced
        isContentReplaced = false
        lock.unlock()

        // Before anything may return: what its views present may read what
        // changed, though this host's body doesn't.
        rebuildChangedPresentedHosts()

        // Phase 7: skip rebuild entirely if no tracked inputs changed.
        // This avoids body evaluation, HWND destruction, and repainting
        // when the state change that triggered this rebuild didn't affect
        // any storage read during the last body evaluation.
        //
        // Skipped when withObservationTracking's onChange fired — that
        // callback only runs once, and re-subscribing requires running
        // body through buildBodyWithTracking again. inputsUnchanged only
        // tracks @State / @Published generations, so it can't detect
        // @Observable mutations and would wrongly report "unchanged"
        // here, leaving observation dead.
        if !fromObservation, !forceFull, !hasNewContent,
           let snapshot = lastInputSnapshot,
           inputsUnchanged(snapshot: snapshot) {
            return
        }

        SendMessageW(container, UINT(WM_SETREDRAW), 0, 0)

        let inputState = saveInputState(in: container)
        let outlineStates = saveOutlineTreeStates(in: container)

        let previousEnv = getCurrentEnvironment()
        defer { setCurrentEnvironment(previousEnv) }
        installEffectiveEnvironment()

        // Restore animation context for this rebuild.
        // Priority: withAnimation() pending token (one-shot from scheduleRebuild)
        // then .animation() wrapper (persistent from initial render).
        let previousAnim = getCurrentAnimation()
        let rebuildAnim = pendingAnimation ?? capturedAnimation
        pendingAnimation = nil
        if let rebuildAnim {
            setCurrentAnimation(rebuildAnim)
        }
        defer { setCurrentAnimation(previousAnim) }

        defer {
            restoreOutlineTreeStates(outlineStates, in: container)
            restoreEditStates(inputState.editStates, in: container)

            winSettlingFocus {
                winApplyHeldFocusLosses()
                if !shouldSuppressFocus {
                    restoreFocus(inputState.focus, in: container)
                }
            }
            win32PruneInputKeys()

            SendMessageW(container, UINT(WM_SETREDRAW), 1, 0)
            RedrawWindow(container, nil, nil,
                         UINT(RDW_ERASE | RDW_FRAME | RDW_INVALIDATE | RDW_ALLCHILDREN))
        }

        // Narrow mutation path: try text/color in-place update.
        // Skipped when withObservationTracking's onChange fired — the
        // narrow path returns without re-running body under
        // withObservationTracking, which would leave @Observable
        // subscriptions dead after the first change. Fall through to
        // the full rebuild so observation re-registers.
        if !fromObservation, !forceFull, !containsSplitViews, tryTextColorMutationRebuild() {
            return
        }

        // A full rebuild would destroy the control being dragged: defer it
        // to the end of the interaction. Keep the observation flag, so the
        // deferred rebuild re-runs body under observation tracking instead
        // of being skipped as "inputs unchanged".
        lock.lock()
        if interactiveUpdateDepth > 0 {
            rebuildDeferredDuringInteraction = true
            if fromObservation { observationDidFire = true }
            if forceFull { fullRebuildRequested = true }
            if hasNewContent { isContentReplaced = true }
            lock.unlock()
            return
        }
        lock.unlock()

        // Lazy stacks are set aside, not destroyed: the new render adopts
        // them with their built rows (#287 phase 3b).
        var parkedStacks: [HWND] = []
        if let oldChild = currentChild {
            parkedStacks = win32ParkLazyStacks(under: oldChild, hInstance: context.hInstance)
            // The old child may be a stack itself (the body is a lazy
            // stack): it's parked, not destroyed.
            if !parkedStacks.contains(oldChild) {
                winWithFocusLossesHeld { _ = DestroyWindow(oldChild) }
            }
            currentChild = nil
        }
        defer { win32DestroyUnadoptedLazyStacks(parkedStacks) }

        let childContext = RenderContext(parent: container, hInstance: context.hInstance)

        // Phase 6+7: track which storages are read during body evaluation
        resetOnChangeTracking()
        // ID registry not cleared — global, overwrite + liveness handles stale entries
        beginDependencyTracking()
        // Containers lay out once, from the top, when the tree is built.
        let newChild = win32HoldingLayout { buildBodyWithTracking(childContext) }
        defer { win32LayOutHeldContainers() }
        if let tracking = endDependencyTracking() {
            lastReadSet = tracking.readSet
            lastInputSnapshot = tracking.snapshots
        }

        if let newChild = newChild {
            currentChild = newChild
            // Rebuilt alone, inside a gesture of the view around it.
            win32InheritPointerSubclasses(into: newChild, from: container)
            let previousExpansion = Win32Expansion(of: container)
            syncExpandFlagsFromChild()
            let expansionChanged = Win32Expansion(of: container) != previousExpansion
            // Read the new child's natural size before anything is placed:
            // placing the container resizes the child to fill it, and that
            // stretched size isn't its natural one.
            let previousNatural = childNaturalSize
            let natural = windowSize(of: newChild)
            childNaturalSize = natural
            win32MeasuringOnce { layoutChild() }
            captureRetainedDescriptorState()
            // A container's flags are read by its parent as it lays out, but
            // a window keeps its root content's: tell the window when they
            // change, even if the natural size doesn't.
            if expansionChanged {
                winPropagateExpansionChange(of: container)
            }
            // The container keeps the size its parent gave it; if the new
            // content wants a different size, the parent must lay out again.
            if let previousNatural, previousNatural != natural {
                winPropagateNaturalSize(of: container, to: natural)
            }
        } else {
            retainedDescriptorRoot = nil
            retainedExecutorRoot = nil
        }
    }

    /// Whether `hwnd` is what this host shows (the host adds nothing around it).
    func wraps(_ hwnd: HWND) -> Bool { currentChild == hwnd }

    /// Takes the flags of what it shows again, after that changed in its own
    /// rebuild.
    func resyncExpandFlagsFromChild() { syncExpandFlagsFromChild() }

    /// Layout the current child to fill the container.
    /// Mirror the hosted child's expand flags onto the stable container.
    /// Parent stack layouts and the top-level window sizer read the
    /// container HWND (not the child inside it), so without this a host
    /// wrapping an expanding view (e.g. a root `.frame(maxWidth: .infinity)`)
    /// would report as intrinsically sized and never fill/stretch.
    ///
    /// Clear-then-set: the container is stable across rebuilds, so if a rebuild
    /// swaps in a child that no longer expands, the stale flag must be dropped —
    /// otherwise parents keep treating the subtree as flexible forever.
    private func syncExpandFlagsFromChild() {
        // Clear caps too, or a rebuild that swaps in an unbounded expander
        // would keep the old child's cap.
        clearExpandFlags(container)
        guard let child = currentChild else { return }
        // The host adds nothing around its child. Its current size is
        // whatever the parent assigned, so measuring "container - child"
        // would inflate the cap after a rebuild.
        propagateExpandFlags(from: child, to: container, extraWidth: 0, extraHeight: 0)
    }

    func layoutChild() {
        guard let child = currentChild else { return }
        var rect = RECT()
        GetClientRect(container, &rect)
        SetWindowPos(child, nil, 0, 0, rect.right - rect.left, rect.bottom - rect.top, UINT(SWP_NOZORDER))
    }

    private func captureRetainedDescriptorState() {
        guard let child = currentChild else {
            retainedDescriptorRoot = nil
            retainedExecutorRoot = nil
            return
        }

        // Descriptor capture can re-enter body after the initial child HWND
        // tree has already been created. Re-install the host's effective
        // environment so `@Environment(Type.self)` lookups see the same
        // injected objects that body read during `buildBodyWithTracking()`.
        let previousEnvForDesc = getCurrentEnvironment()
        installEffectiveEnvironment()
        let identified = winIdentifyDescriptorTree(describeBody())
        setCurrentEnvironment(previousEnvForDesc)
        retainedDescriptorRoot = winRetainDescriptorTree(identified)
        let executorRoot = winMakeExecutorTree(from: identified)
        retainedExecutorRoot = winCaptureSupportedNativeSlots(
            from: child,
            descriptorRoot: identified,
            executorRoot: executorRoot
        )
    }

    private func tryTextColorMutationRebuild() -> Bool {
        guard currentChild != nil,
              let retainedDescriptorRoot,
              let retainedExecutorRoot else {
            return false
        }

        let identified = winIdentifyDescriptorTree(buildDescriptorWithTracking())
        let plan = winPlanDescriptorTree(old: retainedDescriptorRoot, new: identified)
        guard winCanApplyTextColorHostMutation(plan: plan) else {
            return false
        }

        let action = winExecuteDescriptorPlan(old: retainedExecutorRoot, plan: plan)
        // Validate all target HWNDs are still alive before mutating
        guard winAllSlotsValid(action: action) else {
            return false
        }
        let hookResult = winApplyHookMutation(action: action)
        guard winHookMutationSucceeded(hookResult) else {
            return false
        }
        self.retainedDescriptorRoot = winRetainDescriptorTree(identified)
        self.retainedExecutorRoot = action.resultingNode
        return true
    }

    /// Called when the container is about to be destroyed.
    public func markDestroyed() {
        // A parent's pass decides when a parent-owned lifecycle's views
        // disappear (usually: a rebuild recreates this host and reuses it).
        // A host of its own is gone for good.
        if !lifecycleOwnedByParent {
            lifecycle.teardown().run()
        }
        lock.lock()
        isContainerAlive = false
        scheduled = false
        interactiveUpdateDepth = 0
        rebuildDeferredDuringInteraction = false
        lastReadSet = nil
        lastInputSnapshot = nil
        lock.unlock()
        #if canImport(Observation)
        // Its scopes would otherwise stay on what they read until it
        // changes: one more observer for each rebuild of its parent (#472).
        if #available(macOS 14.0, iOS 17.0, *) {
            buildToken.endScopes()
            describeToken.endScopes()
        }
        #endif
    }

    private static let containerClassName: UnsafePointer<WCHAR> = {
        "SwiftUIContainer".withCString(encodedAs: UTF16.self) { ptr in
            let len = wcslen(ptr) + 1
            let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
            buf.initialize(from: ptr, count: len)
            return UnsafePointer(buf)
        }
    }()

    private static var classRegistered = false
    private static let classLock = NSLock()

    private static func registerContainerClass(hInstance: HINSTANCE) {
        classLock.lock()
        defer { classLock.unlock() }
        guard !classRegistered else { return }
        classRegistered = true

        var wc = WNDCLASSEXW()
        wc.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
        wc.style = UINT(CS_HREDRAW | CS_VREDRAW)
        wc.lpfnWndProc = containerWndProc
        wc.hInstance = hInstance
        wc.hbrBackground = GetSysColorBrush(COLOR_WINDOW)
        wc.lpszClassName = containerClassName

        RegisterClassExW(&wc)
    }
}

/// The host whose container is exactly `hwnd`, if any.
func win32ViewHost(ofContainer hwnd: HWND) -> Win32ViewHost? {
    guard getWindowClassName(hwnd) == "SwiftUIContainer" else { return nil }
    let userData = win32_GetWindowLongPtrW(hwnd, GWLP_USERDATA)
    guard userData != 0 else { return nil }
    return Unmanaged<Win32ViewHost>.fromOpaque(
        UnsafeMutableRawPointer(bitPattern: Int(userData))!
    ).takeUnretainedValue()
}

/// Every host containing `hwnd`, innermost first, up to the root window.
func winContainingViewHosts(from hwnd: HWND) -> [Win32ViewHost] {
    var hosts: [Win32ViewHost] = []
    var current: HWND? = hwnd
    while let window = current {
        if let host = win32ViewHost(ofContainer: window) { hosts.append(host) }
        current = GetParent(window)
    }
    return hosts
}

func findContainingViewHost(from hwnd: HWND?) -> Win32ViewHost? {
    var current = hwnd
    while let window = current {
        if getWindowClassName(window) == "SwiftUIContainer" {
            let userData = win32_GetWindowLongPtrW(window, GWLP_USERDATA)
            if userData != 0 {
                return Unmanaged<Win32ViewHost>.fromOpaque(
                    UnsafeMutableRawPointer(bitPattern: Int(userData))!
                ).takeUnretainedValue()
            }
        }
        current = GetParent(window)
    }
    return nil
}

private let containerWndProc: WNDPROC = { (hwnd, uMsg, wParam, lParam) in
    switch uMsg {
    case UINT(WM_SIZE):
        if win32DefersLayout(hwnd) { return 0 }
        if let host = findContainingViewHost(from: hwnd) {
            host.layoutChild()
        }
        return 0

    case UINT(WM_COMMAND):
        if lParam != 0, let childHwnd = HWND(bitPattern: Int(lParam)) {
            SendMessageW(childHwnd, uMsg, wParam, lParam)
        }
        let root = findRootWindow(from: hwnd!)
        return SendMessageW(root, uMsg, wParam, lParam)

    case UINT(WM_HSCROLL), UINT(WM_VSCROLL):
        if lParam != 0, let childHwnd = HWND(bitPattern: Int(lParam)) {
            return SendMessageW(childHwnd, uMsg, wParam, lParam)
        }
        return 0

    case UINT(WM_ERASEBKGND):
        return eraseWithInheritedBackground(hwnd: hwnd!, wParam: wParam)

    case UINT(WM_CTLCOLORSTATIC), UINT(WM_CTLCOLORBTN):
        if let parent = GetParent(hwnd!) {
            return SendMessageW(parent, uMsg, wParam, lParam)
        }
        let hdc = HDC(bitPattern: Int(bitPattern: UInt(wParam)))
        SetBkMode(hdc, TRANSPARENT)
        return LRESULT(Int(bitPattern: GetSysColorBrush(COLOR_WINDOW)))

    case UINT(WM_NCDESTROY):
        let userData = win32_GetWindowLongPtrW(hwnd!, GWLP_USERDATA)
        if userData != 0 {
            let host = Unmanaged<Win32ViewHost>.fromOpaque(
                UnsafeMutableRawPointer(bitPattern: Int(userData))!
            ).takeRetainedValue()
            host.markDestroyed()
            win32_SetWindowLongPtrW(hwnd!, GWLP_USERDATA, 0)
        }
        return DefWindowProcW(hwnd, uMsg, wParam, lParam)

    default:
        return DefWindowProcW(hwnd, uMsg, wParam, lParam)
    }
}

// MARK: - Input state save/restore across rebuilds

struct FocusSnapshot {
    let className: String
    let classIndex: Int
    let selStart: Int
    let selEnd: Int
    let hasFocus: Bool
    /// For a button: its label text (`winButtonLabelText`), and which of the
    /// same-class controls with that label it is. Found by these first,
    /// since a control of the same class added or removed before it shifts
    /// `classIndex` (#81).
    var buttonLabel: String? = nil
    var buttonLabelIndex = 0
    /// The focused window itself. A full rebuild can keep it (a lazy row
    /// kept across the rebuild, #287): then the focus stays on it, whatever
    /// its index among the new controls.
    var window: HWND? = nil
    /// The focused text input's key (#291): the focus goes back to the
    /// control with the same key, or nowhere when its view is gone.
    var key: InputKey? = nil
}

struct EditControlSnapshot {
    let index: Int
    let selStart: Int
    let selEnd: Int
    /// The control itself: one the rebuild kept keeps its own selection.
    var window: HWND? = nil
    /// Its key (#291): the selection goes back to the control with the same
    /// key, not to the Edit at `index`.
    var key: InputKey? = nil
}

/// Whether `window`, from before a rebuild of `parent`, is still in it: the
/// rebuild kept it (a lazy row, #287).
private func winWasKept(_ window: HWND?, in parent: HWND) -> Bool {
    guard let window else { return false }
    return IsWindow(window) && IsChild(parent, window)
}

/// An Edit control's selection. Asked with two DWORD pointers: EM_GETSEL's
/// return value packs both positions in 16 bits each, so a position past
/// 65,535 wraps.
func win32EditSelection(_ edit: HWND) -> (start: Int, end: Int) {
    var start: DWORD = 0
    var end: DWORD = 0
    withUnsafeMutablePointer(to: &start) { startPtr in
        withUnsafeMutablePointer(to: &end) { endPtr in
            _ = SendMessageW(edit, UINT(EM_GETSEL), WPARAM(UInt(bitPattern: startPtr)),
                             LPARAM(Int(bitPattern: endPtr)))
        }
    }
    return (Int(start), Int(end))
}

struct InputStateSnapshot {
    let focus: FocusSnapshot
    let editStates: [EditControlSnapshot]
}

func saveInputState(in container: HWND) -> InputStateSnapshot {
    let focus: FocusSnapshot
    // A focused selectable Text isn't an input; nothing gets the focus back.
    if let focused = GetFocus(), IsChild(container, focused), !win32IsSelectableText(focused) {
        let className = getWindowClassName(focused)
        let classIndex = findClassIndex(hwnd: focused, in: container, className: className)

        var selStart: Int = 0
        var selEnd: Int = 0
        if className == "Edit" {
            (selStart, selEnd) = win32EditSelection(focused)
        }
        var snapshot = FocusSnapshot(className: className, classIndex: classIndex,
                                     selStart: selStart, selEnd: selEnd, hasFocus: true)
        snapshot.window = focused
        snapshot.key = win32InputKey(of: focused)
        if let label = winButtonLabelText(focused) {
            snapshot.buttonLabel = label
            snapshot.buttonLabelIndex = controlsLabelled(label, className: className, in: container)
                .firstIndex(of: focused) ?? 0
        }
        focus = snapshot
    } else {
        focus = FocusSnapshot(className: "", classIndex: 0, selStart: 0, selEnd: 0, hasFocus: false)
    }

    var editControls: [HWND] = []
    collectControlsByClass(parent: container, className: "Edit", into: &editControls)

    var editStates: [EditControlSnapshot] = []
    for (i, edit) in editControls.enumerated() {
        let (selStart, selEnd) = win32EditSelection(edit)
        editStates.append(EditControlSnapshot(index: i, selStart: selStart, selEnd: selEnd,
                                              window: edit, key: win32InputKey(of: edit)))
    }

    return InputStateSnapshot(focus: focus, editStates: editStates)
}

func restoreEditStates(_ editStates: [EditControlSnapshot], in parent: HWND) {
    var editControls: [HWND] = []
    collectControlsByClass(parent: parent, className: "Edit", into: &editControls)
    // Controls the rebuild kept keep their own selection, and no other
    // control's (their indices may have shifted).
    let kept = Set(editStates.compactMap { winWasKept($0.window, in: parent) ? $0.window : nil })

    for editState in editStates {
        guard !kept.contains(where: { $0 == editState.window }) else { continue }
        let edit: HWND
        // By key (#291): the Edit of the same view, or none when it's gone.
        if let key = editState.key, case let (found, ambiguous) = win32Input(keyed: key, under: parent),
           !ambiguous {
            guard let found else { continue }
            edit = found
        } else {
            guard editState.index < editControls.count else { continue }
            edit = editControls[editState.index]
        }
        if kept.contains(edit) { continue }
        // A composing Edit was kept across the rebuild (#249); moving its
        // selection could commit or cancel the composition.
        if winIsComposing(edit) { continue }
        SendMessageW(edit, UINT(EM_SETSEL),
                     WPARAM(editState.selStart), LPARAM(editState.selEnd))
    }
}

func restoreFocus(_ snapshot: FocusSnapshot, in parent: HWND) {
    guard snapshot.hasFocus else { return }
    // Kept by the rebuild: it keeps the focus (and its selection).
    if winWasKept(snapshot.window, in: parent), let window = snapshot.window {
        if GetFocus() != window { SetFocus(window) }
        return
    }
    // By key (#291): the input of the same view gets the focus and its
    // selection. When its view is gone, nothing does, as in SwiftUI. Two
    // new inputs with the key (a collision) fall back to the index.
    if let key = snapshot.key, case let (found, ambiguous) = win32Input(keyed: key, under: parent),
       !ambiguous {
        guard let target = found else { return }
        SetFocus(target)
        if snapshot.className == "Edit", !winIsComposing(target) {
            SendMessageW(target, UINT(EM_SETSEL),
                         WPARAM(snapshot.selStart), LPARAM(snapshot.selEnd))
        }
        return
    }
    if let label = snapshot.buttonLabel {
        let labelled = controlsLabelled(label, className: snapshot.className, in: parent)
        if snapshot.buttonLabelIndex < labelled.count {
            SetFocus(labelled[snapshot.buttonLabelIndex])
            return
        }
    }
    if let target = findNthControlByClass(className: snapshot.className,
                                          index: snapshot.classIndex, in: parent) {
        SetFocus(target)
        if snapshot.className == "Edit", !winIsComposing(target) {
            SendMessageW(target, UINT(EM_SETSEL),
                         WPARAM(snapshot.selStart), LPARAM(snapshot.selEnd))
        }
    }
}

/// The buttons of `className` under `parent` whose label text is `label`.
private func controlsLabelled(_ label: String, className: String, in parent: HWND) -> [HWND] {
    var controls: [HWND] = []
    collectControlsByClass(parent: parent, className: className, into: &controls)
    return controls.filter { winButtonLabelText($0) == label }
}

private func getWindowClassName(_ hwnd: HWND) -> String {
    let buffer = UnsafeMutablePointer<WCHAR>.allocate(capacity: 256)
    defer { buffer.deallocate() }
    let length = GetClassNameW(hwnd, buffer, 256)
    guard length > 0 else { return "" }
    return String(decodingCString: buffer, as: UTF16.self)
}

private func findClassIndex(hwnd target: HWND, in parent: HWND, className: String) -> Int {
    var controls: [HWND] = []
    collectControlsByClass(parent: parent, className: className, into: &controls)
    return controls.firstIndex(of: target) ?? 0
}

private func findNthControlByClass(className: String, index: Int, in parent: HWND) -> HWND? {
    var controls: [HWND] = []
    collectControlsByClass(parent: parent, className: className, into: &controls)
    guard index < controls.count else { return nil }
    return controls[index]
}

private func collectControlsByClass(parent: HWND, className: String, into result: inout [HWND]) {
    var child = GetWindow(parent, UINT(GW_CHILD))
    while let c = child {
        // A selectable Text is an Edit too, but not an input: it has no
        // input state, and counting it would shift the inputs' indices.
        if getWindowClassName(c) == className, !win32IsSelectableText(c) {
            result.append(c)
        }
        collectControlsByClass(parent: c, className: className, into: &result)
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
}
