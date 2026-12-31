import JavaScriptKit
import SwiftOpenUI

/// A host's view identities and lifecycle actions across its passes
/// (#173). It outlives the host when the host belongs to a parent's pass:
/// a parent's full rebuild recreates its stateful children's hosts, and the
/// new host takes over the old one's lifecycle, so its views don't appear
/// again.
final class WebLifecycle {
    let recorder = ViewPassRecorder()
    let appearance = ViewAppearanceTracker()
    /// UI-only widget state by identity (#175): a DisclosureGroup's
    /// expansion, a ScrollView's offset.
    let restorable = RestorableStateStore()
    /// This view's own @State / @StateObject, carried across its parent's
    /// rebuilds (RFC #37). Used when this lifecycle belongs to a stateful
    /// child.
    let childState = ChildStateSlot()
    /// The size a GeometryReader's content was last built for. A parent's
    /// rebuild starts from it, so content shown only above some size keeps
    /// its identity and state. Nil until it's first measured.
    private(set) var geometrySize: GeometrySize?
    /// The sheets and covers presenting in the last build, by key, with
    /// their onDismiss. Kept here so a dismissal is seen when the parent's
    /// rebuild that closed the sheet also replaced this host.
    var presentedSheets: [AnyHashable: (() -> Void)?] = [:]
    /// Those of the build before the pass in progress.
    private var previousSheets: [AnyHashable: (() -> Void)?] = [:]
    /// Lifecycles of the stateful children rendered in this host's passes.
    var children: [ViewIdentity: WebLifecycle] = [:]

    private func lifecycle(for identity: ViewIdentity) -> WebLifecycle {
        if let existing = children[identity] { return existing }
        let created = WebLifecycle()
        children[identity] = created
        return created
    }

    /// The lifecycle for the stateful child `view` at the current path, with
    /// its state restored from the child this pass replaces (RFC #37); nil
    /// outside this host's pass. A second child claiming the same identity
    /// in one pass restores nothing.
    func adoptChild<V: View>(_ view: V) -> WebLifecycle? {
        guard let identity = recorder.record(V.self) else { return nil }
        let child = lifecycle(for: identity)
        if recorder.timesRecorded(identity) == 1 {
            child.childState.adopt(view)
        } else {
            child.forgetLastBuild()
        }
        return child
    }

    /// A GeometryReader's content is about to be built for `size`. The build
    /// before the first size, at zero, isn't one to compare with: an
    /// `.onChange` of the size mustn't fire for it.
    func measured(_ size: GeometrySize) {
        if geometrySize == nil { forgetLastBuild() }
        geometrySize = size
    }

    /// Compare with and restore nothing from the last build: it wasn't
    /// measured yet, or two views share this lifecycle and what it kept may
    /// be the other one's.
    private func forgetLastBuild() {
        restorable.removeAll()
        presentedSheets = [:]
        for child in children.values { child.forgetLastBuild() }
    }

    /// Run `action` with the old value if the `.onChange` view of type `V` at
    /// the current path had another value in this host's last build (#476).
    /// Kept by identity, so other hosts' rebuilds and views coming or going
    /// don't mix values up.
    func fireOnChange<V, Value: Equatable>(_ type: V.Type, _ value: Value,
                                           _ action: (Value, Value) -> Void) {
        guard let identity = recorder.record(type) else { return }
        // Two views claiming one identity can't be told apart: compare neither.
        let previous = recorder.timesRecorded(identity) == 1
            ? restorable.value(WebOnChangePrevious<Value>.self, for: identity) : nil
        restorable.set(WebOnChangePrevious(value: value), for: identity)
        if let previous, previous.value != value { action(previous.value, value) }
    }

    /// Start a pass: the sheets it presents register again.
    func beginPass() {
        previousSheets = presentedSheets
        presentedSheets = [:]
        recorder.beginPass()
    }

    /// Finish a pass: this host's actions, plus every view of a stateful
    /// child that went away. The onDismiss of the sheets that closed come
    /// first, an inner sheet's before the one it was in, as in SwiftUI.
    func commit(_ result: ViewPassResult) -> ViewAppearanceActions {
        var dismissed: [() -> Void] = []
        var actions = appearance.commit(result)
        restorable.commit(result)
        // Two children claimed one identity: neither restores next time.
        for identity in result.collisions {
            children[identity]?.childState.reset()
            children[identity]?.forgetLastBuild()
        }
        for identity in result.disappeared {
            if let gone = children.removeValue(forKey: identity) {
                dismissed += gone.endPresentations()
                actions.disappear += gone.teardown().disappear
            }
        }
        dismissed += webDismissedSheets(previous: previousSheets, current: presentedSheets)
        previousSheets = [:]
        actions.disappear = dismissed + actions.disappear
        return actions
    }

    /// The onDismiss of everything still presented here and in the stateful
    /// children, innermost first. Each is returned once.
    func endPresentations() -> [() -> Void] {
        let own = presentedSheets.values.compactMap { $0 }
        presentedSheets = [:]
        return children.values.flatMap { $0.endPresentations() } + own
    }

    /// Everything in this host and its stateful children disappears, and
    /// what they present closes.
    func teardown() -> ViewAppearanceActions {
        let dismissed = endPresentations()
        var actions = appearance.teardown()
        actions.disappear = dismissed + actions.disappear
        restorable.removeAll()
        for child in children.values {
            actions.disappear += child.teardown().disappear
        }
        children = [:]
        return actions
    }
}

/// The value an `.onChange` view had in the last build. Boxed, so a missing
/// one isn't taken for a nil value.
private struct WebOnChangePrevious<Value> { let value: Value }

/// Lifecycle actions waiting for the next frame, oldest pass first.
private var _webQueuedAppearance: [ViewAppearanceActions] = []
private var _webAppearanceFrameRequested = false
/// One closure for every frame request, so nothing is retained per pass
/// (a host's retained closures are released by its next rebuild, which
/// may run first).
private let _webAppearanceFrame = JSClosure { _ in
    _webAppearanceFrameRequested = false
    let queued = _webQueuedAppearance
    _webQueuedAppearance = []
    for actions in queued { actions.run() }
    return .undefined
}

/// Run a pass's lifecycle actions on the next animation frame: after the
/// new DOM is attached and the rebuild has restored scroll and focus.
func webRunAppearanceActionsNextFrame(_ actions: ViewAppearanceActions) {
    guard !actions.isEmpty else { return }
    _webQueuedAppearance.append(actions)
    guard !_webAppearanceFrameRequested else { return }
    _webAppearanceFrameRequested = true
    _ = JSObject.global.requestAnimationFrame!(_webAppearanceFrame)
}

/// Marks a host's container while a rebuild of it is scheduled, so code
/// inside it can tell from the DOM that it is about to be rebuilt.
let webRebuildScheduledAttribute = "data-rebuild-scheduled"

/// True when a rebuild is scheduled for a host whose container holds
/// `element` (or is it).
func webRebuildPending(around element: JSValue) -> Bool {
    guard element.closest.function != nil else { return false }
    return element.closest("[\(webRebuildScheduledAttribute)]").object != nil
}

/// Web-specific ViewHost that manages a stable DOM container element.
/// On state change, rebuilds the body and swaps children.
/// Supports narrow mutation path for text/color in-place updates.
public class WebViewHost: AnyViewHost, DependencyTrackingHost {
    public var lastReadSet: Set<ObjectIdentifier>? {
        // With what the hosts inside this one read: a child may read an
        // object only this view observes, through a @Binding.
        get { ownReadSet.map { own in ownedChildren.reduce(into: own) { $0.formUnion($1.lastReadSet ?? []) } } }
        set { ownReadSet = newValue }
    }
    private var ownReadSet: Set<ObjectIdentifier>?
    public var lastInputSnapshot: [StorageSnapshot]?
    let container: JSValue
    /// This host's view identities and lifecycle actions (#173).
    let lifecycle: WebLifecycle
    let buildBody: () -> JSValue
    /// Describes the body as a descriptor tree without creating DOM elements.
    var describeBody: (() -> WebDescriptorNode)?
    /// Retained descriptor state for narrow mutation path.
    var lastRetainedDescriptor: WebRetainedDescriptorNode?
    var retainedExecutor: WebRetainedExecutorNode?
    /// Retained JSClosure instances for event handlers and callbacks.
    /// Cleared at the start of each full rebuild.
    var retainedClosures: [JSClosure] = []
    /// What those closures use but hold weakly, kept as long as they are.
    var retainedObjects: [AnyObject] = []
    /// The stateful children's hosts built in this host's last pass. This
    /// host owns them: its next pass replaces them, and the old ones are
    /// released. Hosts built outside a pass (the app's root, content an
    /// event handler builds) are retained globally (`_webRetainedHosts`).
    private(set) var ownedChildren: [WebViewHost] = []
    /// For content that isn't a view of its own (a GeometryReader's): the
    /// host around it. The @State it reads belongs to that host, which is
    /// the one a change rebuilds, so its reads count as that host's too.
    fileprivate(set) weak var readsOwner: WebViewHost?
    /// Set once a parent's pass has replaced this host. A released host
    /// never rebuilds again; its closures may still run (an event on a
    /// detached element, a frame callback), and do nothing harmful.
    private(set) var isReleased = false
    /// Hosts alive now, for the leak check (`debugHostCounts`).
    private static var liveCount = 0
    /// Per-host slot table — isolates slot ownership so rebuilding
    /// one host does not invalidate slots for unrelated hosts.
    let slotTable = WebSlotTable()
    /// Dismiss tracking for sheets and full-screen covers: each one
    /// presenting registers its onDismiss under its key; one that presented
    /// in the last build and doesn't now is dismissed (`webDismissedSheets`).
    var currentSheetState: [AnyHashable: (() -> Void)?] {
        get { lifecycle.presentedSheets }
        set { lifecycle.presentedSheets = newValue }
    }
    var sheetCounter: Int = 0

    func nextSheetKey() -> Int {
        let key = sheetCounter
        sheetCounter += 1
        return key
    }

    /// The key a sheet or cover of type `V` registers under: its identity in
    /// this host's pass, so a view or sheet inserted before it doesn't move
    /// it (keyed by order, inserting a `.sheet` above a presented one fired
    /// its onDismiss while it stayed open). Outside a pass, its order.
    func sheetKey<V>(for type: V.Type) -> AnyHashable {
        webSheetKey(recorder: WebViewHost.currentBuilding === self ? lifecycle.recorder : nil,
                    type: type, fallback: nextSheetKey)
    }

    private var scheduled = false {
        didSet {
            guard scheduled != oldValue else { return }
            if scheduled {
                _ = container.setAttribute(webRebuildScheduledAttribute, "")
            } else {
                _ = container.removeAttribute(webRebuildScheduledAttribute)
            }
        }
    }
    private var interactiveUpdateDepth = 0
    private var rebuildDeferredDuringInteraction = false
    var capturedEnvironment: EnvironmentValues

    /// Animation from wrapping .animation() modifier — persistent across rebuilds.
    private var capturedAnimation: Animation?

    /// Animation from withAnimation() — one-shot, consumed during next rebuild.
    private var pendingAnimation: Animation?

    public convenience init(buildBody: @escaping () -> JSValue) {
        self.init(buildBody: buildBody, lifecycle: nil)
    }

    /// `lifecycle` is the parent pass's lifecycle for this view, so it
    /// survives the parent rebuilding this host; nil for a host of its own.
    /// Web never destroys a host of its own (they're retained for the
    /// page's life), so its views never get a final teardown.
    init(buildBody: @escaping () -> JSValue, lifecycle: WebLifecycle?) {
        self.lifecycle = lifecycle ?? WebLifecycle()
        self.buildBody = buildBody
        self.capturedEnvironment = getCurrentEnvironment()
        self.container = document.createElement("div")
        WebViewHost.liveCount += 1
        WebViewHost.nextHostID += 1
        hostID = WebViewHost.nextHostID
        _ = container.setAttribute(webHostAttribute, "\(hostID)")
        // In a stack, a host spaces as the view it shows.
        webSetSpacingRole(container, .content)
        WebViewHost.byID[hostID] = WeakWebViewHost(host: self)
    }

    deinit {
        WebViewHost.liveCount -= 1
        WebViewHost.byID[hostID] = nil
    }

    // MARK: - Containing hosts

    /// This host's key in `byID`, also on its container (`webHostAttribute`).
    let hostID: Int
    private static var nextHostID = 0
    /// Every live host by `hostID`, weakly.
    fileprivate static var byID: [Int: WeakWebViewHost] = [:]

    /// Adopt a host built in this host's pass.
    func own(_ child: WebViewHost) {
        ownedChildren.append(child)
    }

    /// This host was replaced: stop rebuilding, drop what it holds, and
    /// release the hosts it owns. Idempotent.
    func release() {
        guard !isReleased else { return }
        isReleased = true
        scheduled = false
        fullRebuildRequested = false
        rebuildDeferredDuringInteraction = false
        clear()
        observation.endScopes()
        releaseOwnedChildren()
    }

    /// Release the hosts the last pass built; a new pass builds their
    /// replacements.
    private func releaseOwnedChildren() {
        let old = ownedChildren
        ownedChildren = []
        for child in old { child.release() }
    }

    /// For the leak check: hosts retained by the page (globally or by an
    /// owner), and hosts alive at all (a released host lives on until the
    /// browser collects the closures that still reference it).
    @_spi(Debug) public static var debugHostCounts: (retained: Int, live: Int) {
        func count(_ host: WebViewHost) -> Int { 1 + host.ownedChildren.reduce(0) { $0 + count($1) } }
        return (_webRetainedHosts.reduce(0) { $0 + count($1) }, liveCount)
    }

    /// Capture the current animation context (from a wrapping .animation()).
    public func captureAnimation() {
        capturedAnimation = getCurrentAnimation()
    }

    public func scheduleRebuild() {
        guard !isReleased else { return }
        // Capture animation token now — by the time the RAF callback fires,
        // withAnimation() will have restored TLS to nil.
        if let anim = getCurrentAnimation() {
            pendingAnimation = anim
        }

        // Defer rebuild while interactive (e.g. slider drag, a composing
        // field). A composing field removed without a blur ends first.
        if interactiveUpdateDepth > 0 { webEndDetachedCompositions() }
        if interactiveUpdateDepth > 0 {
            rebuildDeferredDuringInteraction = true
            return
        }

        guard !scheduled else { return }
        scheduled = true

        // Use requestAnimationFrame for coalesced rebuilds
        let callback = webMakeClosure { [weak self] _ in
            self?.rebuild()
            return .undefined
        }
        _ = JSObject.global.requestAnimationFrame!(callback)
    }

    /// Set by `scheduleFullRebuild()`: the next rebuild builds the body even
    /// if no state it read changed.
    private var fullRebuildRequested = false

    /// Rebuild the whole body on the next frame, even if no state it read
    /// changed: for a change kept outside tracked state, such as a
    /// NavigationStack's remembered pages (#193).
    func scheduleFullRebuild() {
        guard !isReleased else { return }
        fullRebuildRequested = true
        scheduleRebuild()
    }

    /// Rebuild the whole body at once, before the frame is painted: for a
    /// GeometryReader's new size. During an interaction, after it instead.
    func rebuildNow() {
        guard !isReleased else { return }
        guard interactiveUpdateDepth == 0 else { return scheduleFullRebuild() }
        fullRebuildRequested = true
        rebuild()
    }

    /// Count reads made after this host's pass (by a GeometryReader's
    /// content) as this host's. An empty snapshot already means "rebuild on
    /// every change", so it stays empty.
    private func addReads(_ readSet: Set<ObjectIdentifier>, _ snapshots: [StorageSnapshot]) {
        ownReadSet?.formUnion(readSet)
        if let snapshot = lastInputSnapshot, !snapshot.isEmpty {
            lastInputSnapshot = webMergedSnapshots(snapshot, adding: snapshots)
        }
        readsOwner?.addReads(readSet, snapshots)
    }

    /// What the hosts inside this one read in their last builds.
    private var snapshotsInside: [[StorageSnapshot]] {
        ownedChildren.flatMap { [$0.lastInputSnapshot ?? []] + $0.snapshotsInside }
    }

    public func beginInteractiveUpdate() {
        interactiveUpdateDepth += 1
    }

    public func endInteractiveUpdate() {
        guard interactiveUpdateDepth > 0 else { return }
        interactiveUpdateDepth -= 1
        guard !isReleased, interactiveUpdateDepth == 0,
              rebuildDeferredDuringInteraction,
              !scheduled else { return }

        // Only capture animation when actually posting the deferred rebuild.
        if let anim = getCurrentAnimation() {
            pendingAnimation = anim
        }
        rebuildDeferredDuringInteraction = false
        scheduled = true

        let callback = webMakeClosure { [weak self] _ in
            self?.rebuild()
            return .undefined
        }
        _ = JSObject.global.requestAnimationFrame!(callback)
    }

    private var suppressFocusRestoreOnce = false

    public func suppressNextFocusRestore() {
        suppressFocusRestoreOnce = true
    }

    // MARK: - Pass (#173)

    /// Hosts whose body is being built, innermost last. Unlike
    /// `currentRebuilding`, which event handlers also set, this holds a
    /// host only while its body is built.
    private static var building: [WebViewHost] = []

    /// The host whose body is being built, if any.
    static var currentBuilding: WebViewHost? { building.last }

    /// Start a full body build as one pass: views rendered in it register
    /// their identity and lifecycle actions with this host.
    func beginPass() {
        WebViewHost.building.append(self)
        lifecycle.beginPass()
    }

    /// Finish the pass once the body's DOM is built and attached; its
    /// actions run on the next frame.
    func endPass() {
        if WebViewHost.building.last === self { WebViewHost.building.removeLast() }
        let actions = lifecycle.commit(lifecycle.recorder.endPass())
        webRunAppearanceActionsNextFrame(actions)
    }

    /// Tracks what this host's own code reads from @Observable models (#463).
    private lazy var observation = WebObservationTracker { [weak self] in
        self?.observationDidFire = true
        self?.scheduleRebuild()
    }

    /// Set when a tracked @Observable property changed: the next rebuild
    /// builds the body even if no @State it read changed. Tracking is
    /// one-shot, so a skipped build would also leave the host deaf to
    /// further changes.
    private var observationDidFire = false

    /// Build the body with this host's own @Observable reads tracked.
    /// `buildBody` opens the scopes itself (`webTrackOwnReads`).
    func buildBodyWithTracking() -> JSValue {
        observation.build(buildBody)
    }

    /// Release old descriptor state and closures to free memory during new render.
    func clear() {
        lastRetainedDescriptor = nil
        retainedExecutor = nil
        retainedClosures.removeAll()
        retainedObjects.removeAll()
        slotTable.clear()
        // Removed: webClearFallbackClosures() — unsafe to clear root-level closures
    }

    func rebuild() {
        scheduled = false
        // Replaced by its parent's pass: its DOM is gone.
        guard !isReleased else { return }

        // --- Narrow mutation path: try text/color in-place update ---
        /*
        if let describeBody = describeBody,
           let oldRetained = lastRetainedDescriptor,
           let oldExecutor = retainedExecutor {

            let previousEnv = getCurrentEnvironment()
            setCurrentEnvironment(capturedEnvironment)
            let newDescriptor = describeBody()
            setCurrentEnvironment(previousEnv)

            let newIdentified = webIdentifyDescriptorTree(newDescriptor)
            let plan = webPlanDescriptorTree(old: oldRetained, new: newIdentified)

            if webCanApplyTextColorHostMutation(plan: plan) {
                let action = webExecuteDescriptorPlan(old: oldExecutor, plan: plan)

                // Set this host's slot table as current for validation + mutation
                _webCurrentSlotTable = slotTable
                defer { _webCurrentSlotTable = nil }

                // Verify all slots are still valid before mutating
                if webAllSlotsValid(action: action) {
                    let result = webApplyHookMutation(action: action)
                    if webHookMutationSucceeded(result) {
                        // Success — update retained state, skip full rebuild
                        lastRetainedDescriptor = webRetainDescriptorTree(newIdentified)
                        retainedExecutor = action.resultingNode
                        return
                    }
                }
            }
            // Fall through to full rebuild
        }
        */

        // Consume one-shot tokens before any early return,
        // so they cannot leak into a later unrelated rebuild.
        let rebuildAnim = pendingAnimation ?? capturedAnimation
        pendingAnimation = nil
        let suppressFocus = suppressFocusRestoreOnce
        suppressFocusRestoreOnce = false
        let forceFull = fullRebuildRequested || observationDidFire
        fullRebuildRequested = false
        observationDidFire = false

        // Phase 7: skip body evaluation if no storage read by this host or
        // the hosts inside it was mutated since, unless a full rebuild was
        // asked for or an @Observable property changed (the snapshots cover
        // only @State and the like).
        if !forceFull, webCanSkipRebuild(own: lastInputSnapshot, inside: snapshotsInside) {
            return
        }

        // Snapshot the effects to animate from: all of them under
        // withAnimation, and those an .animation(_:value:) marked last pass.
        var oldSnapshots: [WebAnimatableSnapshot] = []
        let hasMarkedEffects = !container.querySelector("[\(webAnimTransitionAttribute)]").isNull
        if rebuildAnim != nil || hasMarkedEffects {
            if let oldChild = container.firstChild.object {
                oldSnapshots = webCollectAnimatableSnapshots(from: JSValue.object(oldChild))
            }
        }

        // --- Focus: save before DOM teardown ---
        let focusSnapshot = webSaveFocusState(in: container)

        // Release old state before new render pass to free memory, and the
        // children's hosts the last pass built; this pass builds new ones.
        clear()
        releaseOwnedChildren()

        sheetCounter = 0

        // Remove old children
        container.innerHTML = ""

        // Restore animation context for this rebuild so subtree renderers
        // (OpacityView, etc.) see the active animation in TLS.
        let previousAnim = getCurrentAnimation()
        if let rebuildAnim {
            setCurrentAnimation(rebuildAnim)
        }

        WebViewHost.withHost(self) {
            let previousEnv = getCurrentEnvironment()
            setCurrentEnvironment(capturedEnvironment)
            // ID registry not cleared — global, overwrite + liveness handles stale entries
            beginDependencyTracking()
            beginPass()
            let element = buildBodyWithTracking()
            if let tracking = endDependencyTracking() {
                lastReadSet = tracking.readSet
                lastInputSnapshot = tracking.snapshots
                readsOwner?.addReads(tracking.readSet, tracking.snapshots)
            }
            setCurrentEnvironment(previousEnv)

            _ = container.appendChild(element)
            webAdoptFlexRoot(container, child: element)
            endPass()
        }
        // The new content may space differently from the old in the
        // stacks around this host.
        webRefreshDefaultSpacing(around: container)

        // --- Scroll: restore the offsets this pass's ScrollViews stored
        // (#175) once the new DOM is in place, before focus (which keeps
        // them, as the focused input was in view). A ScrollViewReader
        // scrollTo made while building runs a frame later, so it wins.
        webApplyScrollRestores()

        // Before focus: opening a modal moves focus into it.
        webShowModals()

        // --- Focus: restore input state after new DOM is in place ---
        // suppressFocus was consumed before Phase 7 early return (same
        // lifecycle as pendingAnimation) so it cannot leak.
        if let snapshot = focusSnapshot {
            webRestoreFocusState(snapshot, in: container, suppressFocus: suppressFocus)
        }

        setCurrentAnimation(previousAnim)

        // --- Animation: two-phase CSS transition ---
        if !oldSnapshots.isEmpty {
            if let newChild = container.firstChild.object {
                let newWrappers = webCollectAnimatableWrappers(from: JSValue.object(newChild))

                // STRICT GUARD: only animate when key sequences match exactly
                // AND all keys are unique (see webAnimationKeysMatch).
                if webAnimationKeysMatch(old: oldSnapshots.map { $0.key },
                                         new: newWrappers.map { $0.key }) {
                    // Phase 1: save new computed values, apply old values + transition.
                    // Only wrappers rendered under an animation animate.
                    var animated: [(element: JSValue, role: String)] = []
                    var savedNewValues: [(opacity: String, transform: String)] = []
                    for (i, wrapper) in newWrappers.enumerated() {
                        let el = wrapper.element
                        let old = oldSnapshots[i]
                        guard let transitionValue = el.getAttribute(webAnimTransitionAttribute).string
                        else { continue }
                        animated.append((el, wrapper.role))

                        // Read the new (renderer-set) computed values before overwriting
                        let computed = JSObject.global.getComputedStyle!(el)
                        let newOpacity = computed.opacity.string ?? "1"
                        let newTransform = computed.transform.string ?? "none"
                        savedNewValues.append((opacity: newOpacity, transform: newTransform))

                        // Apply old values with no transition and flush them,
                        // so the element starts from the old value; setting
                        // the transition in the same style pass would animate
                        // new → old instead.
                        _ = el.style.setProperty("transition", "none")
                        if let opacity = old.opacity {
                            _ = el.style.setProperty("opacity", opacity)
                        }
                        if let transform = old.transform {
                            _ = el.style.setProperty("transform", transform)
                        }
                        _ = JSObject.global.getComputedStyle!(el).opacity.string
                        _ = el.style.setProperty("transition", transitionValue)
                    }

                    // Phase 2: on next frame, apply saved new values explicitly.
                    // CSS transition interpolates from old → new.
                    let refs = animated
                    let saved = savedNewValues
                    let callback = webMakeClosure { _ in
                        for (i, (el, role)) in refs.enumerated() {
                            let newVals = saved[i]
                            if role == "opacity" {
                                _ = el.style.setProperty("opacity", newVals.opacity)
                            } else {
                                _ = el.style.setProperty("transform", newVals.transform)
                            }
                        }
                        return .undefined
                    }
                    _ = JSObject.global.requestAnimationFrame!(callback)
                }
            }
        }

        // Capture descriptor state for next rebuild's narrow mutation path
        /* Temporarily disabled to isolate OOM
        if let describeBody = describeBody {
            let previousEnvForDesc = getCurrentEnvironment()
            setCurrentEnvironment(capturedEnvironment)
            let descriptor = describeBody()
            setCurrentEnvironment(previousEnvForDesc)

            let identified = webIdentifyDescriptorTree(descriptor)
            lastRetainedDescriptor = webRetainDescriptorTree(identified)
            var executor = webMakeExecutorTree(from: identified)
            _webCurrentSlotTable = slotTable
            executor = webCaptureSupportedNativeSlots(
                from: container,
                descriptorRoot: identified,
                executorRoot: executor
            )
            _webCurrentSlotTable = nil
            retainedExecutor = executor
        }
        */
    }

    // MARK: - Rebuild context

    private static var hostStack: [WebViewHost] = []

    public static var currentRebuilding: WebViewHost? {
        hostStack.last
    }

    public static func withHost<T>(_ host: WebViewHost, _ body: () -> T) -> T {
        hostStack.append(host)
        defer { hostStack.removeLast() }
        return body()
    }
}

/// Whether a host's rebuild would change nothing: neither what it read
/// (`own`; nil or empty can't prove that) nor what the hosts `inside` it read
/// has changed. A child reading this host's @State through a @Binding has no
/// other way to update, as only the declaring host is told of a change.
func webCanSkipRebuild(own: [StorageSnapshot]?, inside: [[StorageSnapshot]]) -> Bool {
    guard let own, inputsUnchanged(snapshot: own) else { return false }
    return inside.allSatisfy { $0.isEmpty || inputsUnchanged(snapshot: $0) }
}

/// `snapshots` with those of `added` for storages it doesn't have. For one it
/// has, the older entry stays: it's what the host last built with.
func webMergedSnapshots(_ snapshots: [StorageSnapshot],
                        adding added: [StorageSnapshot]) -> [StorageSnapshot] {
    let known = Set(snapshots.compactMap { $0.storage.map(ObjectIdentifier.init) })
    return snapshots + added.filter { snapshot in
        guard let storage = snapshot.storage else { return false }
        return !known.contains(ObjectIdentifier(storage))
    }
}

// MARK: - Sheet dismiss tracking

/// A sheet's key: its identity when rendered in a pass (`recorder`), else
/// `fallback()` (its order among the host's sheets).
func webSheetKey<V>(recorder: ViewPassRecorder?, type: V.Type,
                    fallback: () -> Int) -> AnyHashable {
    if let identity = recorder?.record(type) { return identity }
    return fallback()
}

/// The onDismiss of each sheet or cover presenting in `previous` and not in
/// `current`.
func webDismissedSheets(previous: [AnyHashable: (() -> Void)?],
                        current: [AnyHashable: (() -> Void)?]) -> [() -> Void] {
    previous.compactMap { key, callback in current[key] == nil ? callback : nil }
}

// MARK: - Animation helpers

/// Snapshot of an animatable wrapper's identity and computed style values.
struct WebAnimatableSnapshot {
    /// Composite key: role and DOM index path (e.g. "opacity@0.2.1") for
    /// pairing old↔new (see `webAnimatableKey`).
    let key: String
    let role: String
    /// Computed opacity string (e.g. "0.5") — only for role "opacity".
    let opacity: String?
    /// Computed transform string (e.g. "translate(10px, 20px)") — for offset/scale/rotation.
    let transform: String?
}

/// Wrapper reference with its identity key, for post-rebuild pairing.
struct WebAnimatableWrapper {
    /// Composite key (`webAnimatableKey`) — must match the snapshot key for pairing.
    let key: String
    let role: String
    let element: JSValue
}

/// An animatable wrapper's key: its role and its index path in the host's
/// DOM. Two effects never share a path, so same-role effects at the same
/// depth (one row's `.offset` and another's) pair with their own old value.
func webAnimatableKey(role: String, path: [Int]) -> String {
    "\(role)@" + path.map(String.init).joined(separator: ".")
}

/// Whether old and new wrappers pair one to one: the same keys in the same
/// order, none repeated. Otherwise the rebuild doesn't animate.
func webAnimationKeysMatch(old: [String], new: [String]) -> Bool {
    old == new && Set(old).count == old.count
}

/// Collect animatable snapshots from the old DOM subtree before teardown.
/// Only considers elements explicitly marked with `data-anim-role`.
func webCollectAnimatableSnapshots(from root: JSValue) -> [WebAnimatableSnapshot] {
    var result: [WebAnimatableSnapshot] = []
    webCollectAnimatableSnapshotsRecursive(root, path: [], into: &result)
    return result
}

private func webCollectAnimatableSnapshotsRecursive(
    _ node: JSValue, path: [Int], into result: inout [WebAnimatableSnapshot]
) {
    if let role = node.getAttribute.function.flatMap({ _ in node.getAttribute("data-anim-role").string }) {
        let computed = JSObject.global.getComputedStyle!(node)
        let snapshot = WebAnimatableSnapshot(
            key: webAnimatableKey(role: role, path: path),
            role: role,
            opacity: role == "opacity" ? computed.opacity.string : nil,
            transform: (role == "offset" || role == "scale" || role == "rotation")
                ? computed.transform.string : nil
        )
        result.append(snapshot)
    }
    guard let obj = node.object else { return }
    let childrenVal = obj.children
    let count = Int(childrenVal.length.number ?? 0)
    for i in 0..<count {
        webCollectAnimatableSnapshotsRecursive(childrenVal[i], path: path + [i], into: &result)
    }
}

/// Collect animatable wrapper references from the new DOM subtree after rebuild.
/// Only considers elements explicitly marked with `data-anim-role`.
func webCollectAnimatableWrappers(from root: JSValue) -> [WebAnimatableWrapper] {
    var result: [WebAnimatableWrapper] = []
    webCollectAnimatableWrappersRecursive(root, path: [], into: &result)
    return result
}

private func webCollectAnimatableWrappersRecursive(
    _ node: JSValue, path: [Int], into result: inout [WebAnimatableWrapper]
) {
    if let role = node.getAttribute.function.flatMap({ _ in node.getAttribute("data-anim-role").string }) {
        result.append(WebAnimatableWrapper(key: webAnimatableKey(role: role, path: path),
                                           role: role, element: node))
    }
    guard let obj = node.object else { return }
    let childrenVal = obj.children
    let count = Int(childrenVal.length.number ?? 0)
    for i in 0..<count {
        webCollectAnimatableWrappersRecursive(childrenVal[i], path: path + [i], into: &result)
    }
}

// MARK: - Scroll offset preservation (#175)

/// A ScrollView's offset, kept in its host's `RestorableStateStore` under
/// the ScrollView's identity. Its "scroll" event writes it through.
struct WebScrollOffset: Equatable {
    let x: Double
    let y: Double
}

/// The offset to store for a ScrollView scrolled to (x, y): nil at the
/// start, which needs no restore.
func webStoredScrollOffset(x: Double, y: Double) -> WebScrollOffset? {
    x == 0 && y == 0 ? nil : WebScrollOffset(x: x, y: y)
}

/// Whether restoring `wanted` must try again on the next frame: the
/// element isn't in the page yet, or its content isn't laid out and the
/// browser clamped the offset.
func webScrollRestoreNeedsRetry(connected: Bool, wanted: WebScrollOffset, actual: WebScrollOffset) -> Bool {
    !connected || abs(actual.x - wanted.x) > 1 || abs(actual.y - wanted.y) > 1
}

/// ScrollViews rendered in a pass with a stored offset, waiting for their
/// DOM to be in place. Each gets one more try on the next frame.
private var _webPendingScrollRestores: [(element: JSValue, offset: WebScrollOffset, isRetry: Bool)] = []
private var _webScrollRestoreFrameRequested = false
private let _webScrollRestoreFrame = JSClosure { _ in
    _webScrollRestoreFrameRequested = false
    webApplyScrollRestores()
    return .undefined
}

private func webRequestScrollRestoreFrame() {
    guard !_webScrollRestoreFrameRequested else { return }
    _webScrollRestoreFrameRequested = true
    _ = JSObject.global.requestAnimationFrame!(_webScrollRestoreFrame)
}

/// Restore `offset` into a ScrollView element built in this pass. A host's
/// rebuild applies it once its new DOM is attached; anything left (a pass
/// outside a rebuild, content not laid out) is applied on the next frame.
func webQueueScrollRestore(_ element: JSValue, _ offset: WebScrollOffset) {
    _webPendingScrollRestores.append((element, offset, false))
    webRequestScrollRestoreFrame()
}

/// Keep a scrolling element's offset across its host's rebuilds (#175):
/// restore the offset stored under `identity()`, and write the offset
/// through under `identity()` on every "scroll". `identity` is read each
/// time, so a container showing one of several pages (a TabView) keeps an
/// offset per page. Each element of a ScrollView, a List and a TabView's
/// content area goes through here.
func webKeepScrollOffset(_ element: JSValue, in store: RestorableStateStore,
                         identity: @escaping () -> ViewIdentity?) {
    if let offset = store.value(WebScrollOffset.self, for: identity()) {
        webQueueScrollRestore(element, offset)
    }
    let handler = webMakeClosure { _ in
        store.set(webStoredScrollOffset(x: element.scrollLeft.number ?? 0,
                                        y: element.scrollTop.number ?? 0), for: identity())
        return .undefined
    }
    _ = element.addEventListener("scroll", handler)
}

/// Keep the offset of `element`, rendered for a view of type `V`, under
/// that view's identity. Inside a host's pass only: a view that went away
/// (hidden, then shown) starts at the top. Outside a pass (content an
/// event handler builds) nothing is kept; no host rebuild rebuilds such
/// content in place.
func webKeepScrollOffset<V>(_ element: JSValue, of type: V.Type) {
    guard let lifecycle = WebViewHost.currentBuilding?.lifecycle,
          let identity = lifecycle.recorder.record(type) else { return }
    webKeepScrollOffset(element, in: lifecycle.restorable) { identity }
}

/// Apply the queued restores; keep the ones to retry on the next frame.
func webApplyScrollRestores() {
    let pending = _webPendingScrollRestores
    _webPendingScrollRestores = []
    for entry in pending {
        let connected = entry.element.isConnected.boolean == true
        if connected {
            entry.element.scrollLeft = .number(entry.offset.x)
            entry.element.scrollTop = .number(entry.offset.y)
        }
        let actual = WebScrollOffset(x: entry.element.scrollLeft.number ?? 0,
                                     y: entry.element.scrollTop.number ?? 0)
        if !entry.isRetry,
           webScrollRestoreNeedsRetry(connected: connected, wanted: entry.offset, actual: actual) {
            _webPendingScrollRestores.append((entry.element, entry.offset, true))
        }
    }
    if !_webPendingScrollRestores.isEmpty { webRequestScrollRestoreFrame() }
}

// MARK: - Focus state preservation

/// Snapshot of the focused element's identity and selection state.
struct WebFocusSnapshot {
    let tag: String              // "input" or "textarea"
    let inputType: String        // "text", "password", "range", etc.
    let typeIndex: Int           // Nth element of this tag+type
    let typeCount: Int           // Total count of this tag+type (bail guard)
    let selectionStart: Int?     // Only for text-selectable types
    let selectionEnd: Int?
    let selectionDirection: String?
}

/// Input types that support selectionStart/selectionEnd/setSelectionRange.
private let textSelectableTypes: Set<String> = ["text", "password", "search", "textarea"]

/// Save the focused element's identity and selection state before DOM teardown.
/// Returns nil if no element inside the container is focused.
func webSaveFocusState(in container: JSValue) -> WebFocusSnapshot? {
    guard let docObj = document.object else { return nil }
    let activeElement = docObj.activeElement
    guard let activeObj = activeElement.object else { return nil }

    // Check the focused element is inside our container
    guard container.contains.function != nil else { return nil }
    let contains = container.contains(activeElement)
    guard contains.boolean == true else { return nil }

    // A composing field isn't touched: its own hosts wait for it, and
    // setting its selection would cancel the composition.
    guard !webIsComposing(activeElement) else { return nil }

    // Read tag and type
    let tag = (activeObj.tagName.string ?? "").lowercased()
    guard tag == "input" || tag == "textarea" else { return nil }

    let inputType: String
    if tag == "textarea" {
        inputType = "textarea"
    } else {
        inputType = (activeObj.type.string ?? "text").lowercased()
    }

    // Count elements of this tag+type and find the index of the active one
    let allMatching = webCollectElementsByTagAndType(in: container, tag: tag, inputType: inputType)
    var typeIndex = -1
    for (i, el) in allMatching.enumerated() {
        if activeElement == el {
            typeIndex = i
            break
        }
    }
    guard typeIndex >= 0 else { return nil }

    // Read selection if text-selectable
    var selStart: Int? = nil
    var selEnd: Int? = nil
    var selDir: String? = nil
    if textSelectableTypes.contains(inputType) {
        selStart = activeObj.selectionStart.number.map { Int($0) }
        selEnd = activeObj.selectionEnd.number.map { Int($0) }
        selDir = activeObj.selectionDirection.string
    }

    return WebFocusSnapshot(
        tag: tag,
        inputType: inputType,
        typeIndex: typeIndex,
        typeCount: allMatching.count,
        selectionStart: selStart,
        selectionEnd: selEnd,
        selectionDirection: selDir
    )
}

/// Restore focus and selection state after DOM rebuild.
/// Bails silently if the element cannot be matched confidently.
///
/// When `suppressFocus` is true, focus() is skipped but selection is still
/// restored if the target is a text-selectable type. This matches Win32
/// behavior where edit cursors survive even when focus restore is suppressed.
///
/// **Known limitation:** The count-based bail guard detects insertions and
/// removals but does NOT detect same-type reorders. If two `input[type="text"]`
/// peers swap positions while the count stays the same, the restore may
/// target the wrong control. This is a structural identity limitation
/// shared with the animation pairing scheme.
func webRestoreFocusState(_ snapshot: WebFocusSnapshot, in container: JSValue, suppressFocus: Bool = false) {
    let newMatching = webCollectElementsByTagAndType(
        in: container, tag: snapshot.tag, inputType: snapshot.inputType)

    // Bail guard: if count changed, structure shifted — can't match safely
    guard newMatching.count == snapshot.typeCount else { return }
    guard snapshot.typeIndex < newMatching.count else { return }

    let target = newMatching[snapshot.typeIndex]

    // Restore focus unless suppressed — silently skip if focus() is not available
    if !suppressFocus, target.focus.function != nil {
        _ = target.focus()
    }

    // Restore selection for text-selectable types even when focus is suppressed.
    // On Web, setSelectionRange() works on the element regardless of focus state.
    if textSelectableTypes.contains(snapshot.inputType),
       let start = snapshot.selectionStart,
       let end = snapshot.selectionEnd,
       target.setSelectionRange.function != nil {
        let dir = snapshot.selectionDirection ?? "none"
        _ = target.setSelectionRange(start, end, dir)
    }
}

/// Collect all elements matching a given tag and input type within a container.
/// For textarea, inputType is "textarea". DFS order.
private func webCollectElementsByTagAndType(
    in container: JSValue, tag: String, inputType: String
) -> [JSValue] {
    // Use querySelectorAll for efficient DOM traversal
    let selector: String
    if tag == "textarea" {
        selector = "textarea"
    } else {
        selector = "input[type=\"\(inputType)\"]"
    }
    let nodeList = container.querySelectorAll(selector)
    guard let count = nodeList.length.number.map({ Int($0) }) else { return [] }

    var result: [JSValue] = []
    for i in 0..<count {
        result.append(nodeList[i])
    }
    return result
}

// MARK: - Containing hosts

/// Marks a host's container with its `hostID`.
let webHostAttribute = "data-swiftopenui-host"

fileprivate struct WeakWebViewHost {
    weak var host: WebViewHost?
}

/// The live hosts whose containers hold `element`, innermost first: every
/// host whose rebuild would replace it.
func webContainingViewHosts(of element: JSValue) -> [WebViewHost] {
    var hosts: [WebViewHost] = []
    var node = element
    while node.object != nil, node.closest.function != nil,
          let container = node.closest("[\(webHostAttribute)]").object {
        if let id = container.getAttribute!(webHostAttribute).string.flatMap({ Int($0) }),
           let host = WebViewHost.byID[id]?.host, !host.isReleased {
            hosts.append(host)
        }
        node = container.parentElement
    }
    return hosts
}

// MARK: - Stateful view rendering

/// Render a stateful composite view wrapped in a WebViewHost.
public func webRenderStatefulView<V: View>(_ view: V) -> JSValue {
    let mutableView = view

    // Install mutation hooks on first use
    webInstallMutationHooks()

    // Inside a parent's pass, take over this view's lifecycle from the
    // host the parent's last pass built, so a parent rebuild doesn't make
    // this view's contents appear again (#173), and restore this view's
    // @State / @StateObject from the view it replaces, by identity (RFC #37).
    // Before installState, which wires the restored storages to the new host.
    let parent = WebViewHost.currentBuilding
    let lifecycle = parent?.lifecycle.adoptChild(view)
    let host = WebViewHost(buildBody: {
        webRenderView(webTrackOwnReads { mutableView.body })
    }, lifecycle: lifecycle)
    host.describeBody = {
        webDescribeView(mutableView.body)
    }
    installState(mutableView, host: host)
    return webBuildHost(host, parent: parent)
}

/// Render a window's content in a host, also when it has no state itself: a
/// stateful view whose body's views join a stack here updates that host.
func webRenderRoot<V: View>(_ content: V) -> JSValue {
    if !(content is WebRenderable), hasReactiveProperties(content) { return webRenderStatefulView(content) }
    webInstallMutationHooks()
    return webBuildHost(WebViewHost(buildBody: { webRenderView(content) }), parent: nil)
}

/// A host for `content`, whose size a GeometryReader finds out only after
/// layout. `view` is the GeometryReader, for its identity in the parent's
/// pass. Rebuilding this host for a new size releases the content's old
/// child hosts and keeps their state, as any host's rebuild does.
func webMakeGeometryHost<V: View>(
    for view: V, content: @escaping (GeometrySize) -> JSValue
) -> WebViewHost {
    webInstallMutationHooks()
    let parent = WebViewHost.currentBuilding
    let lifecycle = parent?.lifecycle.adoptChild(view) ?? WebLifecycle()
    let host = WebViewHost(buildBody: {
        content(lifecycle.geometrySize ?? GeometrySize(width: 0, height: 0))
    }, lifecycle: lifecycle)
    host.readsOwner = parent
    _ = webBuildHost(host, parent: parent)
    return host
}

/// Build a new host's content for the first time and return its container.
private func webBuildHost(_ host: WebViewHost, parent: WebViewHost?) -> JSValue {
    host.captureAnimation()

    // Retain the host so it survives beyond this function (scheduleRebuild's
    // frame callback holds it weakly). Built in a parent's pass, the parent
    // owns it and releases it when its next pass replaces it. Otherwise
    // (the app's root, content an event handler builds) it's retained for
    // the page's life.
    if let parent {
        parent.own(host)
    } else {
        _webRetainedHosts.append(host)
    }

    // Initial render — set currentRebuilding so child views (e.g. Slider)
    // can find their containing host for interactive update hooks.
    return WebViewHost.withHost(host) {
        let previousEnv = getCurrentEnvironment()
        host.capturedEnvironment = previousEnv
        // ID registry not cleared — global, overwrite + liveness handles stale entries
        beginDependencyTracking()
        host.beginPass()
        let element = host.buildBodyWithTracking()
        if let tracking = endDependencyTracking() {
            host.lastReadSet = tracking.readSet
            host.lastInputSnapshot = tracking.snapshots
            if host.readsOwner != nil {
                // The parent's pass is still recording its reads.
                for snapshot in tracking.snapshots {
                    if let storage = snapshot.storage { recordDependencyRead(storage) }
                }
            }
        }
        _ = host.container.appendChild(element)
        webAdoptFlexRoot(host.container, child: element)
        host.endPass()

        // Capture initial descriptor state for narrow mutation path
        /* Temporarily disabled to isolate OOM
        let descriptor = webDescribeView(mutableView.body)
        let identified = webIdentifyDescriptorTree(descriptor)
        host.lastRetainedDescriptor = webRetainDescriptorTree(identified)
        var executor = webMakeExecutorTree(from: identified)
        _webCurrentSlotTable = host.slotTable
        executor = webCaptureSupportedNativeSlots(
            from: host.container,
            descriptorRoot: identified,
            executorRoot: executor
        )
        _webCurrentSlotTable = nil
        host.retainedExecutor = executor
        */

        return host.container
    }
}
