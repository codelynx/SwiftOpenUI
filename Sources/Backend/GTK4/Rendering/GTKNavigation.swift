import CGTK
import CGTKBridge
import SwiftOpenUI
import Foundation

// MARK: - Helpers

/// Box for passing a widget pointer through a C callback.
private class WidgetRef {
    let widget: UnsafeMutablePointer<GtkWidget>
    init(_ widget: UnsafeMutablePointer<GtkWidget>) { self.widget = widget }
}

// MARK: - Navigation context (GTK-specific)

/// Entry in the navigation stack.
struct GTKNavigationEntry {
    let title: String
    let name: String
    let widget: UnsafeMutablePointer<GtkWidget>
    /// Held by the entry, as the bar has only those of the page shown; see
    /// `freeToolbarWidgets()`.
    var toolbarWidgets: [(widget: UnsafeMutablePointer<GtkWidget>, placement: ToolbarItemPlacement)] = []
    /// Pushed for an element of the bound path, so the path owns it.
    var fromPath = false
    /// Kept in the stack's memory (a closure link, or a value with no bound
    /// path), so the memory owns it (#193).
    var fromMemory = false

    /// The page is gone: let go of its toolbar items.
    func freeToolbarWidgets() {
        for item in toolbarWidgets { g_object_unref(gpointer(item.widget)) }
    }
}

/// What a NavigationStack rendered in a host's pass remembers across the
/// host's rebuilds (#184), kept in the host's `RestorableStateStore` under
/// the stack's identity. A rebuild recreates the GtkStack from the bound
/// path; with this, the new stack knows how many pages the old one showed,
/// and can slide from the old top page to the new one.
///
/// It also keeps the pages the bound path doesn't own (#193): pushed by a
/// closure NavigationLink, or by value with no bound path. The recreated
/// stack shows its root, the path's pages, then these. A push writes the
/// page here and asks the host for a full rebuild, so the page is first
/// built inside a pass, at its own path, and appears once (the #181
/// pattern). Back and pop-to-root work the same way.
final class GTKNavigationMemory {
    enum Page {
        /// A closure link's page. Its builder takes the stack that shows
        /// it: a recreated stack, not the one the link was in.
        case destination(make: (GTKNavigationContext) -> GTKResolvedDestination)
        case value(AnyHashable)
    }
    /// Each page, with the number of path pages below it when it was pushed.
    var pages: [(page: Page, pathDepth: Int)] = []
    /// The host whose pass rendered the stack.
    weak var host: GTKViewHost?

    /// Pages the stack showed, root included. Written through on every
    /// push and removal.
    var shownCount: Int?
    /// The outgoing top page, frozen just before a pop wrote the path
    /// (an immutable GdkPaintable, owned). The new stack slides away from it.
    private(set) var popSnapshot: OpaquePointer?

    func setPopSnapshot(_ paintable: OpaquePointer?) {
        if let old = popSnapshot { g_object_unref(gpointer(old)) }
        popSnapshot = paintable
    }

    /// Hand the snapshot over (the caller owns it now).
    func takePopSnapshot() -> OpaquePointer? {
        defer { popSnapshot = nil }
        return popSnapshot
    }

    deinit { if let popSnapshot { g_object_unref(gpointer(popSnapshot)) } }
}

/// An immutable image of `widget` as it is on screen now, or nil if it
/// isn't drawn. Owned by the caller.
private func gtkFreezeWidget(_ widget: UnsafeMutablePointer<GtkWidget>) -> OpaquePointer? {
    guard gtk_widget_get_mapped(widget) != 0,
          gtk_widget_get_width(widget) > 0, gtk_widget_get_height(widget) > 0,
          let live = gtk_widget_paintable_new(widget) else { return nil }
    defer { g_object_unref(gpointer(live)) }
    return gdk_paintable_get_current_image(live)
}

/// Manages the navigation stack state for GTK4.
/// Shared between NavigationStack and NavigationLink via thread-local capture at render time.
class GTKNavigationContext {
    let stack: OpaquePointer          // GtkStack
    let headerBar: OpaquePointer      // GtkHeaderBar
    let backButton: UnsafeMutablePointer<GtkWidget>
    var entries: [GTKNavigationEntry] = []
    var nameCounter = 0

    /// Registry for type-based navigation destinations.
    let destinationRegistry = GTKNavigationDestinationRegistry()

    /// Optional binding to a NavigationPath for programmatic navigation sync.
    var pathBinding: Binding<NavigationPath>?

    /// Guard against re-entrant sync between path and stack.
    private var isSyncing = false

    /// Set when the stack was rendered in a host's pass (#184).
    var memory: GTKNavigationMemory?
    /// Replaying the memory's pages into this new stack (#193).
    private var isReplaying = false

    /// The memory, if a live host will rebuild this stack from it.
    private var liveMemory: (memory: GTKNavigationMemory, host: GTKViewHost)? {
        guard !isReplaying, let memory, let host = memory.host, host.isAlive else { return nil }
        return (memory, host)
    }

    private var pathDepth: Int { entries.filter(\.fromPath).count }

    /// Push a page the path doesn't own (#193): through the memory and a
    /// full rebuild of its host when there is one; otherwise here, as before.
    func pushRemembered(_ page: GTKNavigationMemory.Page) {
        if let (memory, host) = liveMemory {
            memory.pages.append((page, pathDepth))
            host.scheduleFullRebuild()
            return
        }
        show(page)
    }

    /// Build `page` at its own path (the root is page 0) and show it here.
    private func show(_ page: GTKNavigationMemory.Page) {
        let index = entries.count
        switch page {
        case .destination(let make):
            let resolved = withViewPathComponent(.child(index)) { make(self) }
            push(title: resolved.title, toolbarItems: resolved.toolbarItems) { resolved.widget }
        case .value(let value):
            pushResolved(value)
        }
        if entries.count == index + 1, memory != nil {
            entries[index].fromMemory = true
        }
    }

    /// After the root and the path's pages: show the remembered pages that
    /// were pushed on top of this many path pages. A page pushed below a
    /// path page can't be put back in order, so it's dropped.
    func replayMemory() {
        guard let memory else { return }
        let depth = pathDepth
        memory.pages.removeAll { $0.pathDepth != depth }
        isReplaying = true
        for entry in memory.pages { show(entry.page) }
        isReplaying = false
    }

    private func recordShownCount() { memory?.shownCount = entries.count }

    /// Freeze the top page before a path write that a rebuild will replay
    /// without it, so the new stack can slide away from it (#184).
    private func freezeTopForPop() {
        guard let memory, let top = entries.last else { return }
        memory.setPopSnapshot(gtkFreezeWidget(top.widget))
    }

    /// Build a page of this stack, its root and toolbar items included. A page
    /// has only the environment around the whole stack, as in SwiftUI (#629):
    /// what is set on its link, on a container in the stack or around the
    /// `.navigationDestination` doesn't reach it.
    func buildPage<R>(_ body: () -> R) -> R {
        let previous = (getCurrentNavigationContext(), getCurrentEnvironment(), _gtkCurrentForegroundColor)
        setCurrentNavigationContext(self)
        setCurrentEnvironment(pageEnvironment)
        gtkSetCurrentForegroundColor(shapeColor)
        defer {
            setCurrentNavigationContext(previous.0)
            setCurrentEnvironment(previous.1)
            gtkSetCurrentForegroundColor(previous.2)
        }
        return body()
    }

    private var pageEnvironment: EnvironmentValues {
        var result = surrounding.gtkShownElsewhere
        // The color, font and text settings around the stack are those of its pages.
        result.gtkForegroundColor = surrounding.gtkForegroundColor
        result.gtkFontAround = surrounding.gtkFontAround
        result[NavigateKey.self] = NavigateAction(
            push: { [weak self] value in self?.pushValue(value) },
            pop: { [weak self] in self?.pop() },
            popToRoot: { [weak self] in self?.popToRoot() }
        )
        return result
    }

    /// Around the stack.
    private let surrounding = getCurrentEnvironment()
    private let shapeColor = _gtkCurrentForegroundColor

    /// Build a pushed page from its view.
    func buildDestination<V: View>(_ view: () -> V) -> GTKResolvedDestination {
        buildPage {
            let (view, title) = gtkTrackOwnReads {
                let view = view()
                return (view, gtkExtractTitle(from: view))
            }
            let (toolbarItems, isHidden) = gtkApplyToolbarConfiguration(
                items: gtkExtractToolbarItems(from: view),
                configuration: gtkExtractToolbarConfiguration(from: view))
            let page = gtkRenderRoot(view)
            gtkApplyTextSettingsAround(to: widgetFromOpaque(page))
            return GTKResolvedDestination(widget: page, title: title, toolbarItems: isHidden ? [] : toolbarItems)
        }
    }

    /// A page's toolbar item. Its links open pages in this stack.
    func buildToolbarItem(_ item: AnyToolbarItem) -> UnsafeMutablePointer<GtkWidget> {
        buildPage {
            widgetFromOpaque(gtkWithTextOnOneLine { gtkWithoutColorAround { gtkRenderAnyView(item.wrapped) } })
        }
    }

    init(stack: OpaquePointer, headerBar: OpaquePointer, backButton: UnsafeMutablePointer<GtkWidget>) {
        self.stack = stack
        self.headerBar = headerBar
        self.backButton = backButton
    }

    deinit { entries.forEach { $0.freeToolbarWidgets() } }

    /// Push a new view onto the navigation stack.
    func push(title: String, toolbarItems: [AnyToolbarItem] = [], content: @escaping () -> OpaquePointer) {
        let name = "nav-\(nameCounter)"
        nameCounter += 1

        // Remove current entry's toolbar widgets
        removeCurrentToolbarWidgets()

        let widget = widgetFromOpaque(content())
        gtk_stack_add_named(stack, widget, name)

        var entry = GTKNavigationEntry(title: title, name: name, widget: widget)

        // Install new toolbar items into header bar
        for item in toolbarItems {
            let itemWidget = buildToolbarItem(item)
            switch item.placement.barEdge {
            case .leading:
                gtk_header_bar_pack_start(headerBar, itemWidget)
            case .trailing:
                gtk_header_bar_pack_end(headerBar, itemWidget)
            }
            g_object_ref(gpointer(itemWidget))
            entry.toolbarWidgets.append((widget: itemWidget, placement: item.placement))
        }

        entries.append(entry)
        recordShownCount()

        // Slide left for push
        gtk_stack_set_transition_type(stack, GTK_STACK_TRANSITION_TYPE_SLIDE_LEFT)
        gtk_stack_set_visible_child_name(stack, name)
        updateHeaderBar()
    }

    /// Push a hashable value, resolving destination via the registry.
    func pushValue(_ value: AnyHashable) {
        // Resolving builds the page, so only check for a destination here.
        guard destinationRegistry.canResolve(value) else { return }
        if pathBinding == nil, liveMemory != nil {
            // No path owns it: the memory does (#193).
            pushRemembered(.value(value))
            return
        }
        if pathBinding != nil, !isSyncing {
            // With a bound path, append to it first. If that schedules a
            // rebuild of a host this stack is in, the rebuild recreates the
            // stack and replays the page inside its pass, so it appears once
            // (#181). Building it here as well made it appear, disappear with
            // the rebuild, and appear again.
            syncPathAfterPush(value)
            if rebuildPending { return }
            // Nothing rebuilds this stack (the path isn't host state): push
            // it here, as before. The path already has the value.
        }
        pushResolved(value)
    }

    /// Build the page for `value` and show it here.
    private func pushResolved(_ value: AnyHashable) {
        // Each page has its own path, so two pages of one type are two
        // views, not one. The root page is page 0.
        let page = entries.count
        guard let resolved = withViewPathComponent(.child(page), {
            destinationRegistry.resolve(value)
        }) else { return }

        // SwiftUI titles the page with the destination's .navigationTitle;
        // a destination without one shows the root page's title. The pushed
        // value is never used as the title (#155).
        let title = resolved.title.isEmpty ? (entries.first?.title ?? "") : resolved.title
        push(title: title, toolbarItems: resolved.toolbarItems) {
            resolved.widget
        }
        if isSyncing, entries.count == page + 1 {
            entries[page].fromPath = true
        }
    }

    /// A host this stack is in will rebuild, recreating the stack from the
    /// bound path.
    private var rebuildPending: Bool {
        GTKViewHost.containingHosts(of: widgetFromOpaque(stack)).contains { $0.isRebuildScheduled }
    }

    /// Pop the top view from the navigation stack.
    func pop() {
        guard entries.count > 1 else { return }
        // A remembered page goes by removing it from the memory; the
        // rebuild then shows one page fewer, sliding away from a frozen
        // image of this one (#193, #184).
        if entries.last?.fromMemory == true, let (memory, host) = liveMemory, !memory.pages.isEmpty {
            freezeTopForPop()
            memory.pages.removeLast()
            host.scheduleFullRebuild()
            return
        }
        // A page replayed from the bound path goes away by removing it from
        // the path; the rebuild then replays one page fewer (#181).
        if pathBinding != nil, !isSyncing, entries.last?.fromPath == true {
            freezeTopForPop()
            syncPathAfterPop()
            if rebuildPending { return }
            memory?.setPopSnapshot(nil)
            removeTop()
            return
        }
        removeTop()
        syncPathAfterPop()
    }

    /// Remove the top page here, without touching the path. The widget goes
    /// after the slide transition.
    private func removeTop() {
        removeCurrentToolbarWidgets()
        let removed = entries.removeLast()
        removed.freeToolbarWidgets()
        let previous = entries.last!
        recordShownCount()

        // Restore previous entry's toolbar widgets
        for item in previous.toolbarWidgets {
            switch item.placement.barEdge {
            case .leading:
                gtk_header_bar_pack_start(headerBar, item.widget)
            case .trailing:
                gtk_header_bar_pack_end(headerBar, item.widget)
            }
        }

        // Slide right for pop
        gtk_stack_set_transition_type(stack, GTK_STACK_TRANSITION_TYPE_SLIDE_RIGHT)
        gtk_stack_set_visible_child_name(stack, previous.name)

        // Defer widget removal until after the slide transition completes,
        // so GTK doesn't destroy a widget mid-animation.
        let stackOp = stack
        let widget = removed.widget
        g_object_ref(gpointer(widget))
        let duration = gtk_stack_get_transition_duration(stackOp)
        g_timeout_add(duration + 50, { userData -> gboolean in
            let w = Unmanaged<WidgetRef>.fromOpaque(userData!).takeRetainedValue()
            if gtk_swift_is_widget(w.widget) != 0,
               let parent = gtk_widget_get_parent(w.widget) {
                let parentOp = OpaquePointer(parent)
                gtk_stack_remove(parentOp, w.widget)
            }
            g_object_unref(gpointer(w.widget))
            return 0 // G_SOURCE_REMOVE
        }, Unmanaged.passRetained(WidgetRef(widget)).toOpaque())

        updateHeaderBar()
    }

    /// Pop to the root view.
    func popToRoot() {
        guard entries.count > 1 else { return }
        // Remembered pages: forget them all, and empty the path; the
        // rebuild shows only the root (#193).
        if let (memory, host) = liveMemory, !memory.pages.isEmpty {
            freezeTopForPop()
            memory.pages = []
            if let pathBinding, !isSyncing, !pathBinding.wrappedValue.isEmpty {
                isSyncing = true
                var path = pathBinding.wrappedValue
                while !path.isEmpty { path.removeLast() }
                pathBinding.wrappedValue = path
                isSyncing = false
            }
            host.scheduleFullRebuild()
            return
        }
        // Path-owned pages: empty the path in one write; the rebuild
        // replays none of them (#181). Outside a pass, pages pushed by a
        // closure live only in this stack and go with it.
        if let pathBinding, !isSyncing, entries.dropFirst().contains(where: { $0.fromPath }) {
            freezeTopForPop()
            isSyncing = true
            var path = pathBinding.wrappedValue
            while !path.isEmpty { path.removeLast() }
            pathBinding.wrappedValue = path
            isSyncing = false
            if rebuildPending { return }
            memory?.setPopSnapshot(nil)
            while entries.count > 1 { removeTop() }
            return
        }
        while entries.count > 1 {
            pop()
        }
    }

    // MARK: - Path binding sync

    /// Suppress path sync (used during initial path consumption).
    func beginSync() { isSyncing = true }
    func endSync() { isSyncing = false }

    /// After a UI-driven push, append the value to the bound path.
    private func syncPathAfterPush(_ value: AnyHashable) {
        guard let pathBinding = pathBinding, !isSyncing else { return }
        isSyncing = true
        var path = pathBinding.wrappedValue
        path.elements.append(value)
        pathBinding.wrappedValue = path
        isSyncing = false
    }

    /// After a UI-driven pop, remove the last element from the bound path.
    private func syncPathAfterPop() {
        guard let pathBinding = pathBinding, !isSyncing else { return }
        isSyncing = true
        var path = pathBinding.wrappedValue
        if !path.isEmpty {
            path.removeLast()
        }
        pathBinding.wrappedValue = path
        isSyncing = false
    }

    /// Remove current entry's toolbar widgets from the header bar.
    private func removeCurrentToolbarWidgets() {
        guard let current = entries.last else { return }
        for item in current.toolbarWidgets {
            gtk_header_bar_remove(headerBar, item.widget)
        }
    }

    private func updateHeaderBar() {
        let title = entries.last?.title ?? ""
        gtk_header_bar_set_title_widget(headerBar, gtk_label_new(title))
        gtk_widget_set_visible(backButton, entries.count > 1 ? 1 : 0)
    }
}

// MARK: - Destination registry

/// Result from resolving a navigation destination.
struct GTKResolvedDestination {
    let widget: OpaquePointer
    let title: String
    let toolbarItems: [AnyToolbarItem]
}

/// Registry of type-to-view factories for path-based navigation.
class GTKNavigationDestinationRegistry {
    private var factories: [ObjectIdentifier: (AnyHashable) -> GTKResolvedDestination] = [:]

    func register<V: Hashable>(for type: V.Type, factory: @escaping (V) -> GTKResolvedDestination) {
        factories[ObjectIdentifier(type)] = { anyValue in
            factory(anyValue.base as! V)
        }
    }

    /// Whether `value` has a destination, without building it.
    func canResolve(_ value: AnyHashable) -> Bool {
        factories[ObjectIdentifier(type(of: value.base))] != nil
    }

    func resolve(_ value: AnyHashable) -> GTKResolvedDestination? {
        let typeId = ObjectIdentifier(type(of: value.base))
        return factories[typeId]?(value)
    }
}

// MARK: - Thread-local context for render-time access

#if canImport(Glibc) || canImport(Darwin)
private let _navContextKey: pthread_key_t = {
    var key = pthread_key_t()
    pthread_key_create(&key, nil)
    return key
}()

func setCurrentNavigationContext(_ context: GTKNavigationContext?) {
    if let context = context {
        let ptr = Unmanaged.passUnretained(context).toOpaque()
        pthread_setspecific(_navContextKey, ptr)
    } else {
        pthread_setspecific(_navContextKey, nil)
    }
}

func getCurrentNavigationContext() -> GTKNavigationContext? {
    guard let ptr = pthread_getspecific(_navContextKey) else { return nil }
    return Unmanaged<GTKNavigationContext>.fromOpaque(ptr).takeUnretainedValue()
}
#else
private var _currentNavContext: GTKNavigationContext?

func setCurrentNavigationContext(_ context: GTKNavigationContext?) {
    _currentNavContext = context
}

func getCurrentNavigationContext() -> GTKNavigationContext? {
    _currentNavContext
}
#endif

// MARK: - Title extraction

/// Extract navigation title from a view via NavigationTitled conformance.
/// Walks the view tree recursively so .navigationTitle() works regardless
/// of modifier ordering or nesting depth.
func gtkExtractTitle<V: View>(from view: V) -> String {
    return gtkExtractTitleAny(from: view)
}

private func gtkExtractTitleAny(from view: Any, depth: Int = 0) -> String {
    guard depth < 20 else { return "" }
    if let titled = view as? NavigationTitled {
        return titled.navigationTitle
    }
    let mirror = Mirror(reflecting: view)
    for child in mirror.children {
        if let titled = child.value as? NavigationTitled {
            return titled.navigationTitle
        }
    }
    for child in mirror.children {
        if child.value is any View {
            let result = gtkExtractTitleAny(from: child.value, depth: depth + 1)
            if !result.isEmpty { return result }
        }
    }
    // A custom view sets its title inside its body.
    if let view = view as? any View, let body = gtkCustomBody(of: view) {
        return gtkExtractTitleAny(from: body, depth: depth + 1)
    }
    return ""
}

/// The body of a custom (composite) view; nil for a primitive view.
private func gtkCustomBody<V: View>(of view: V) -> Any? {
    V.Body.self == Never.self ? nil : view.body
}

// MARK: - Toolbar extraction

/// Extract toolbar items from a view tree via ToolbarProvider protocol.
/// Walks Mirror children recursively (depth-limited) to find ToolbarProvider
/// regardless of modifier ordering.
/// Not those of a `NavigationStack` or split view there, which has its own
/// bar, if `withoutBars`.
func gtkExtractToolbarItems<V: View>(from view: V, withoutBars: Bool = false) -> [AnyToolbarItem] {
    return gtkExtractToolbarItemsAny(from: view, withoutBars: withoutBars)
}

private protocol GTKHasItsOwnBar {}
extension NavigationStack: GTKHasItsOwnBar {}
extension NavigationSplitView: GTKHasItsOwnBar {}

private func gtkExtractToolbarItemsAny(from view: Any, withoutBars: Bool, depth: Int = 0) -> [AnyToolbarItem] {
    guard depth < 20, !(withoutBars && view is GTKHasItsOwnBar) else { return [] }

    if let provider = view as? ToolbarProvider {
        return provider.toolbarItems
    }

    let mirror = Mirror(reflecting: view)
    for child in mirror.children {
        if let provider = child.value as? ToolbarProvider {
            return provider.toolbarItems
        }
    }

    for child in mirror.children {
        if child.value is any View {
            let result = gtkExtractToolbarItemsAny(from: child.value, withoutBars: withoutBars, depth: depth + 1)
            if !result.isEmpty { return result }
        }
    }

    return []
}

/// Extract toolbar configuration from a view tree via ToolbarConfigurationProvider.
func gtkExtractToolbarConfiguration<V: View>(from view: V) -> ToolbarConfiguration? {
    return gtkExtractToolbarConfigurationAny(from: view)
}

private func gtkExtractToolbarConfigurationAny(from view: Any, depth: Int = 0) -> ToolbarConfiguration? {
    guard depth < 20 else { return nil }

    if let provider = view as? ToolbarConfigurationProvider {
        return provider.toolbarConfiguration
    }

    let mirror = Mirror(reflecting: view)
    for child in mirror.children {
        if let provider = child.value as? ToolbarConfigurationProvider {
            return provider.toolbarConfiguration
        }
    }

    for child in mirror.children {
        if child.value is any View {
            if let result = gtkExtractToolbarConfigurationAny(from: child.value, depth: depth + 1) {
                return result
            }
        }
    }

    return nil
}

/// Filter toolbar items based on configuration (remove placements, respect visibility).
func gtkApplyToolbarConfiguration(
    items: [AnyToolbarItem],
    configuration: ToolbarConfiguration?
) -> (items: [AnyToolbarItem], hidden: Bool) {
    guard let config = configuration else { return (items, false) }

    // GTK only renders navigation-bar-style toolbar; only hide for matching targets
    let targetAppliesToGTK = config.visibilityTarget == nil
        || config.visibilityTarget == .automatic
        || config.visibilityTarget == .navigationBar
    let hidden = config.visibility == .hidden && targetAppliesToGTK
    let filtered = items.filter { !config.removedPlacements.contains($0.placement) }
    return (filtered, hidden)
}

// MARK: - GTK rendering extensions

extension NavigationStack: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        // Inside a host's pass, the stack remembers across rebuilds how many
        // pages it showed (#184). Outside a pass there is nothing to compare.
        var memory: GTKNavigationMemory?
        if let host = GTKViewHost.getCurrentRebuilding(),
           let identity = host.lifecycle.recorder.record(Self.self) {
            let store = host.lifecycle.restorable
            let kept = store.value(GTKNavigationMemory.self, for: identity) ?? GTKNavigationMemory()
            store.set(kept, for: identity)
            kept.host = host
            memory = kept
        }
        let previousCount = memory?.shownCount

        // Create header bar
        let headerBar = gtk_header_bar_new()!
        let headerBarOp = OpaquePointer(headerBar)

        // Create back button (hidden initially)
        let backButton = gtk_button_new_with_label("Back")!
        gtk_widget_set_visible(backButton, 0)
        gtk_header_bar_pack_start(headerBarOp, backButton)

        // Create stack for content
        let stack = gtk_stack_new()!
        let stackOp = OpaquePointer(stack)
        gtkFollowShownPage(stack)
        gtk_stack_set_transition_duration(stackOp, 200)
        gtk_widget_set_vexpand(stack, 1)
        gtk_widget_set_hexpand(stack, 1)

        // Create context
        let context = GTKNavigationContext(stack: stackOp, headerBar: headerBarOp, backButton: backButton)
        if let pathBinding = pathBinding {
            context.pathBinding = pathBinding
        }

        // Attach context to stack widget for lifetime management
        let retained = Unmanaged.passRetained(context).toOpaque()
        let gobject = UnsafeMutableRawPointer(stack).assumingMemoryBound(to: GObject.self)
        g_object_set_data_full(gobject, "nav-context", retained, { userData in
            Unmanaged<GTKNavigationContext>.fromOpaque(userData!).release()
        })

        // Connect back button
        let backBox = Unmanaged.passRetained(ClosureBox { [weak context] in
            context?.pop()
        }).toOpaque()
        g_signal_connect_data(
            gpointer(backButton),
            "clicked",
            unsafeBitCast({ (_: gpointer?, userData: gpointer?) in
                let box = Unmanaged<ClosureBox>.fromOpaque(userData!).takeUnretainedValue()
                box.closure()
            } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self),
            backBox,
            { (userData: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                Unmanaged<ClosureBox>.fromOpaque(userData!).release()
            },
            GConnectFlags(rawValue: 0)
        )

        let (title, rootWidget) = context.buildPage {
            // Reads what the title's own body reads: the header shows it.
            (gtkTrackOwnReads { gtkExtractTitle(from: content) },
             // The root page is page 0; pages pushed for the path are 1, 2, …
             widgetFromOpaque(withViewPathComponent(.child(0)) { gtkRenderView(content) }))
        }

        // Extract and install root toolbar items
        let (rawToolbarItems, toolbarConfig) = gtkTrackOwnReads {
            (gtkExtractToolbarItems(from: content), gtkExtractToolbarConfiguration(from: content))
        }
        let (toolbarItems, toolbarHidden) = gtkApplyToolbarConfiguration(items: rawToolbarItems, configuration: toolbarConfig)
        var rootEntry = GTKNavigationEntry(title: title, name: "nav-root", widget: rootWidget)
        if !toolbarHidden {
        for item in toolbarItems {
            let itemWidget = context.buildToolbarItem(item)
            switch item.placement.barEdge {
            case .leading:
                gtk_header_bar_pack_start(headerBarOp, itemWidget)
            case .trailing:
                gtk_header_bar_pack_end(headerBarOp, itemWidget)
            }
            g_object_ref(gpointer(itemWidget))
            rootEntry.toolbarWidgets.append((widget: itemWidget, placement: item.placement))
        }
        } // end if !toolbarHidden

        // Add root as first stack entry
        gtk_stack_add_named(stackOp, rootWidget, "nav-root")
        gtk_stack_set_visible_child_name(stackOp, "nav-root")
        context.entries.append(rootEntry)

        // Set initial title
        gtk_header_bar_set_title_widget(headerBarOp, gtk_label_new(title))

        // Consume any initial path elements (suppress sync — these are already in the binding)
        if let pathBinding = pathBinding {
            let path = gtkTrackOwnReads { pathBinding.wrappedValue }
            if !path.isEmpty {
                context.beginSync()
                for element in path.elements {
                    context.pushValue(element)
                }
                context.endSync()
            }
        }

        // From here on, pushes and pops write the count through.
        context.memory = memory

        // Then the pages the path doesn't own (#193).
        if let memory, !memory.pages.isEmpty { context.replayMemory() }

        if let memory {
            let snapshot = memory.takePopSnapshot()
            memory.shownCount = context.entries.count
            gtkAnimateReplayedStack(
                context: context,
                previousCount: previousCount,
                popSnapshot: snapshot)
        }

        // Expose the header bar to Window via widget data, which owns it: a
        // bar that no window takes goes with the stack.
        g_object_ref_sink(gpointer(headerBar))
        let stackObject = UnsafeMutableRawPointer(stack).assumingMemoryBound(to: GObject.self)
        g_object_set_data_full(stackObject, "gtk-swift-window-titlebar", headerBar, { userData in
            g_object_unref(userData)
        })

        return opaqueFromWidget(stack)
    }
}

extension NavigationLink: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let button: UnsafeMutablePointer<GtkWidget>
        // As a Button's title, but it wraps in a List's row too.
        let environment = getCurrentEnvironment()
        let wraps = environment.buttonStyle.gtkIsBare || environment.gtkIsInListRow
        if label.isEmpty {
            button = gtk_button_new()!
            let childWidget = widgetFromOpaque(gtkRenderingTitle(wraps: wraps) { gtkRenderButtonLabel(labelView) })
            let btnPtr = UnsafeMutableRawPointer(button).assumingMemoryBound(to: GtkButton.self)
            gtk_button_set_child(btnPtr, childWidget)
            if environment.buttonStyle == .plain
                || (environment.gtkIsInListRow && environment.buttonStyle != .borderless)
            {
                applyCSSToWidget(button, properties: """
                    border: none;
                    outline: none;
                    padding: 0;
                    min-height: 0;
                    min-width: 0;
                    """)
            }
        } else {
            button = gtkButton(titled: label, wraps: wraps)
        }
        if !wraps { GTKTextSetting.titleLine.apply(to: button) }
        gtkApplyButtonStyle(environment.buttonStyle, to: button)
        if !environment.buttonStyle.gtkIsBare { gtkApplyControlSize(to: button) }
        gtkApplyEnabledState(to: button)

        gtkColorTitle(of: button)

        guard let context = getCurrentNavigationContext() else {
            // Not inside a NavigationStack — render as plain button
            return opaqueFromWidget(button)
        }

        let destTitle = self.title

        // Value-based NavigationLink — push value via registry
        if let value = pushValue {
            let box = Unmanaged.passRetained(ClosureBox { [weak context] in
                context?.pushValue(value)
            }).toOpaque()

            g_signal_connect_data(
                gpointer(button),
                "clicked",
                unsafeBitCast({ (_: gpointer?, userData: gpointer?) in
                    let box = Unmanaged<ClosureBox>.fromOpaque(userData!).takeUnretainedValue()
                    box.closure()
                } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self),
                box,
                { (userData: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                    Unmanaged<ClosureBox>.fromOpaque(userData!).release()
                },
                GConnectFlags(rawValue: 0)
            )

            return opaqueFromWidget(button)
        }

        // Destination-based NavigationLink
        let dest = self.destination

        // The page's builder takes the stack that shows it: the stack
        // remembers the page, and a rebuild that recreates the stack builds
        // it again for the new one (#193).
        let make: (GTKNavigationContext) -> GTKResolvedDestination = { stack in
            let page = stack.buildDestination(dest)
            guard page.title.isEmpty else { return page }
            return GTKResolvedDestination(widget: page.widget, title: destTitle, toolbarItems: page.toolbarItems)
        }

        // Weak: the context keeps its toolbar's links.
        let box = Unmanaged.passRetained(ClosureBox { [weak context] in
            context?.pushRemembered(.destination(make: make))
        }).toOpaque()

        g_signal_connect_data(
            gpointer(button),
            "clicked",
            unsafeBitCast({ (_: gpointer?, userData: gpointer?) in
                let box = Unmanaged<ClosureBox>.fromOpaque(userData!).takeUnretainedValue()
                box.closure()
            } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self),
            box,
            { (userData: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                Unmanaged<ClosureBox>.fromOpaque(userData!).release()
            },
            GConnectFlags(rawValue: 0)
        )

        return opaqueFromWidget(button)
    }
}

extension NavigationDestinationModifier: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        // Register the destination factory on the current context
        if let context = getCurrentNavigationContext() {
            let destinationBuilder = destination
            // Unowned: the context keeps the registry, and so this closure.
            context.destinationRegistry.register(for: dataType) { [unowned context] value in
                context.buildDestination { destinationBuilder(value) }
            }
        }

        // Render the wrapped content
        return gtkRenderView(content)
    }
}

extension TitledView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        gtkRenderView(content)
    }
}

// MARK: - NavigationSplitView GTK extension

/// Extract column width provider from a view tree, walking through modifier
/// wrappers recursively so modifier ordering doesn't matter.
private func gtkExtractColumnWidthProvider<V: View>(from view: V) -> NavigationSplitViewColumnWidthProvider? {
    return gtkExtractColumnWidthProviderAny(from: view)
}

private func gtkExtractColumnWidthProviderAny(from view: Any, depth: Int = 0) -> NavigationSplitViewColumnWidthProvider? {
    guard depth < 20 else { return nil }
    if let provider = view as? NavigationSplitViewColumnWidthProvider {
        return provider
    }
    let mirror = Mirror(reflecting: view)
    for child in mirror.children {
        if let provider = child.value as? NavigationSplitViewColumnWidthProvider {
            return provider
        }
    }
    for child in mirror.children {
        if child.value is any View {
            if let result = gtkExtractColumnWidthProviderAny(from: child.value, depth: depth + 1) {
                return result
            }
        }
    }
    return nil
}

/// Extract column ideal width from a view with .navigationSplitViewColumnWidth applied.
private func gtkExtractColumnWidth<V: View>(from view: V) -> Double? {
    gtkExtractColumnWidthProvider(from: view)?.columnIdealWidth
}

private let gtkSplitViewKey = "swiftopenui-split-view"

/// The detail column, if `widget` is a split view.
func gtkDetail(ofSplitView widget: UnsafeMutablePointer<GtkWidget>) -> UnsafeMutablePointer<GtkWidget>? {
    let object = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
    guard g_object_get_data(object, gtkSplitViewKey) != nil else { return nil }
    return gtk_paned_get_end_child(OpaquePointer(widget))
}

/// Install the toolbar items of a split view's detail column. A stack or split
/// view in it has a bar with its own items (#641); those around it go there too.
/// Without one they get a GtkHeaderBar, attached to the split view via
/// "gtk-swift-window-titlebar" for Window pickup.
private func gtkInstallToolbar<V: View>(
    from view: V, in detail: UnsafeMutablePointer<GtkWidget>, on widget: UnsafeMutablePointer<GtkWidget>
) {
    let gobject = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
    g_object_set_data(gobject, gtkSplitViewKey, gpointer(widget))

    let rawItems = gtkExtractToolbarItems(from: view, withoutBars: true)
    let config = gtkExtractToolbarConfiguration(from: view)
    let (toolbarItems, hidden) = gtkApplyToolbarConfiguration(items: rawItems, configuration: config)
    guard !hidden, !toolbarItems.isEmpty else { return }

    let innerBar = findTitlebar(in: detail)
    let headerBar = innerBar ?? gtk_header_bar_new()!
    let headerBarOp = OpaquePointer(headerBar)
    if innerBar == nil { gtk_header_bar_set_title_widget(headerBarOp, gtk_label_new("")) }
    for item in toolbarItems {
        let itemWidget = widgetFromOpaque(gtkWithTextOnOneLine { gtkWithoutColorAround { gtkRenderAnyView(item.wrapped) } })
        switch item.placement.barEdge {
        case .leading:
            gtk_header_bar_pack_start(headerBarOp, itemWidget)
        case .trailing:
            gtk_header_bar_pack_end(headerBarOp, itemWidget)
        }
    }

    guard innerBar == nil else { return }
    g_object_ref_sink(gpointer(headerBar))
    g_object_set_data_full(gobject, "gtk-swift-window-titlebar", headerBar,
        { userData in g_object_unref(userData) })
}

/// Apply visibility state to NavigationSplitView columns.
private func gtkApplyVisibility(
    _ visibility: NavigationSplitViewVisibility,
    sidebar: UnsafeMutablePointer<GtkWidget>,
    content: UnsafeMutablePointer<GtkWidget>?,
    paned: UnsafeMutablePointer<GtkWidget>
) {
    switch visibility {
    case .automatic, .all:
        gtk_widget_set_visible(sidebar, 1)
        if let content = content { gtk_widget_set_visible(content, 1) }
    case .doubleColumn:
        gtk_widget_set_visible(sidebar, 1)
        if let content = content { gtk_widget_set_visible(content, 0) }
    case .detailOnly:
        gtk_widget_set_visible(sidebar, 0)
        if let content = content { gtk_widget_set_visible(content, 0) }
        gtk_swift_paned_set_position(paned, 0)
    }
}

extension NavigationSplitView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        if hasContentColumn {
            return gtkCreateThreeColumnWidget()
        } else {
            return gtkCreateTwoColumnWidget()
        }
    }

    private func gtkCreateTwoColumnWidget() -> OpaquePointer {
        let paned = gtk_paned_new(GTK_ORIENTATION_HORIZONTAL)!

        let sidebarW = gtkExtractColumnWidth(from: sidebar) ?? Double(sidebarWidth)

        let sidebarWidget = widgetFromOpaque(withViewPathComponent(.child(0)) { gtkRenderView(sidebar) })
        let detailWidget = widgetFromOpaque(withViewPathComponent(.child(2)) { gtkRenderView(detail) })

        // Apply min width from column width modifier (walks modifier chain)
        if let provider = gtkExtractColumnWidthProvider(from: sidebar),
           let minW = provider.columnMinWidth {
            gtk_widget_set_size_request(sidebarWidget, gint(minW), -1)
        }

        gtkInstallToolbar(from: detail, in: detailWidget, on: paned)

        gtk_swift_paned_set_start_child(paned, sidebarWidget)
        gtk_swift_paned_set_end_child(paned, detailWidget)
        gtk_swift_paned_set_position(paned, gint(sidebarW))
        gtk_swift_paned_set_shrink_start_child(paned, 0)
        gtk_swift_paned_set_shrink_end_child(paned, 0)

        gtk_widget_set_hexpand(paned, 1)
        gtk_widget_set_vexpand(paned, 1)

        if let visibility = columnVisibility {
            gtkApplyVisibility(gtkTrackOwnReads { visibility.wrappedValue },
                               sidebar: sidebarWidget, content: nil, paned: paned)
        }

        return opaqueFromWidget(paned)
    }

    private func gtkCreateThreeColumnWidget() -> OpaquePointer {
        // Outer paned: [innerPaned | detail]
        let outerPaned = gtk_paned_new(GTK_ORIENTATION_HORIZONTAL)!
        // Inner paned: [sidebar | content]
        let innerPaned = gtk_paned_new(GTK_ORIENTATION_HORIZONTAL)!

        let sidebarWidget = widgetFromOpaque(withViewPathComponent(.child(0)) { gtkRenderView(sidebar) })
        let contentWidget = widgetFromOpaque(withViewPathComponent(.child(1)) { gtkRenderView(content) })
        let detailWidget = widgetFromOpaque(withViewPathComponent(.child(2)) { gtkRenderView(detail) })

        let sidebarW = gtkExtractColumnWidth(from: sidebar) ?? Double(sidebarWidth)
        let contentW = gtkExtractColumnWidth(from: content) ?? 250.0

        // Apply min widths from column width modifiers (walks modifier chain)
        if let provider = gtkExtractColumnWidthProvider(from: sidebar),
           let minW = provider.columnMinWidth {
            gtk_widget_set_size_request(sidebarWidget, gint(minW), -1)
        }
        if let provider = gtkExtractColumnWidthProvider(from: content),
           let minW = provider.columnMinWidth {
            gtk_widget_set_size_request(contentWidget, gint(minW), -1)
        }

        // Inner paned: sidebar + content
        gtk_swift_paned_set_start_child(innerPaned, sidebarWidget)
        gtk_swift_paned_set_end_child(innerPaned, contentWidget)
        gtk_swift_paned_set_position(innerPaned, gint(sidebarW))
        gtk_swift_paned_set_shrink_start_child(innerPaned, 0)
        gtk_swift_paned_set_shrink_end_child(innerPaned, 0)

        // Outer paned: inner + detail
        gtk_swift_paned_set_start_child(outerPaned, innerPaned)
        gtk_swift_paned_set_end_child(outerPaned, detailWidget)
        gtk_swift_paned_set_position(outerPaned, gint(sidebarW + contentW))
        gtk_swift_paned_set_shrink_start_child(outerPaned, 0)
        gtk_swift_paned_set_shrink_end_child(outerPaned, 0)

        gtkInstallToolbar(from: detail, in: detailWidget, on: outerPaned)

        gtk_widget_set_hexpand(outerPaned, 1)
        gtk_widget_set_vexpand(outerPaned, 1)
        gtk_widget_set_hexpand(innerPaned, 1)
        gtk_widget_set_vexpand(innerPaned, 1)

        if let visibility = columnVisibility {
            gtkApplyVisibility(gtkTrackOwnReads { visibility.wrappedValue },
                               sidebar: sidebarWidget, content: contentWidget,
                               paned: outerPaned)
        }

        return opaqueFromWidget(outerPaned)
    }
}

extension NavigationSplitViewColumnWidthView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let widget = widgetFromOpaque(gtkRenderView(content))
        if let minW = columnMinWidth {
            gtk_widget_set_size_request(widget, gint(minW), -1)
        }
        return opaqueFromWidget(widget)
    }
}

// MARK: - Animating a replayed stack (#184)

/// A host rebuild recreated the stack from the bound path. When the page
/// count changed since the stack it replaces, show what that stack showed,
/// then slide to the new top page once the new stack is on screen:
/// - more pages (a push): show the previous top page, slide left;
/// - fewer (a pop), with a frozen image of the outgoing page: show the
///   image, slide right, then drop it.
/// Otherwise (first render, same count, a pop without an image) the stack
/// just shows its top page, as before.
private func gtkAnimateReplayedStack(
    context: GTKNavigationContext,
    previousCount: Int?,
    popSnapshot: OpaquePointer?
) {
    defer { if let popSnapshot { g_object_unref(gpointer(popSnapshot)) } }
    guard let previousCount, let top = context.entries.last else { return }
    let count = context.entries.count
    let stack = context.stack

    let start: UnsafeMutablePointer<GtkWidget>
    let transition: GtkStackTransitionType
    var placeholder: UnsafeMutablePointer<GtkWidget>?
    if count > previousCount, previousCount >= 1 {
        start = context.entries[previousCount - 1].widget
        transition = GTK_STACK_TRANSITION_TYPE_SLIDE_LEFT
    } else if count < previousCount, let popSnapshot {
        let picture = gtk_picture_new_for_paintable(popSnapshot)!
        gtk_picture_set_content_fit(OpaquePointer(picture), GTK_CONTENT_FIT_FILL)
        gtk_picture_set_can_shrink(OpaquePointer(picture), 1)
        gtk_stack_add_named(stack, picture, "nav-outgoing")
        placeholder = picture
        start = picture
        transition = GTK_STACK_TRANSITION_TYPE_SLIDE_RIGHT
    } else {
        return
    }

    gtk_stack_set_transition_type(stack, GTK_STACK_TRANSITION_TYPE_NONE)
    gtk_stack_set_visible_child(stack, start)
    GTKNavigationSlide(
        stack: stack, to: top.widget, transition: transition, placeholder: placeholder
    ).startWhenShown()
}

/// Switches a new stack to its top page with a slide, once it has been on
/// screen for a frame (GtkStack only animates between pages it has drawn).
/// A fallback timeout switches anyway, so the stack never stays on the
/// wrong page. Holds the widgets until it is done.
private final class GTKNavigationSlide {
    let stack: OpaquePointer
    let target: UnsafeMutablePointer<GtkWidget>
    let transition: GtkStackTransitionType
    let placeholder: UnsafeMutablePointer<GtkWidget>?
    private var done = false
    private var framesSeen = 0

    init(stack: OpaquePointer, to target: UnsafeMutablePointer<GtkWidget>,
         transition: GtkStackTransitionType, placeholder: UnsafeMutablePointer<GtkWidget>?) {
        self.stack = stack
        self.target = target
        self.transition = transition
        self.placeholder = placeholder
        g_object_ref(gpointer(stack))
        g_object_ref(gpointer(target))
        if let placeholder { g_object_ref(gpointer(placeholder)) }
    }

    deinit {
        g_object_unref(gpointer(stack))
        g_object_unref(gpointer(target))
        if let placeholder { g_object_unref(gpointer(placeholder)) }
    }

    private var stackWidget: UnsafeMutablePointer<GtkWidget> {
        UnsafeMutableRawPointer(stack).assumingMemoryBound(to: GtkWidget.self)
    }

    func startWhenShown() {
        let me = Unmanaged.passRetained(self).toOpaque()
        // Wait for frames once the stack is mapped.
        _ = gtk_widget_add_tick_callback(stackWidget, { widget, _, userData -> gboolean in
            let slide = Unmanaged<GTKNavigationSlide>.fromOpaque(userData!).takeUnretainedValue()
            guard gtk_widget_get_mapped(widget) != 0 else { return 1 }
            slide.framesSeen += 1
            // One full frame drawn with the starting page, then switch.
            guard slide.framesSeen >= 2 else { return 1 }
            slide.switchNow()
            return 0 // G_SOURCE_REMOVE
        }, me, { userData in
            Unmanaged<GTKNavigationSlide>.fromOpaque(userData!).release()
        })
        // Fallback: no frame clock (never shown, or no display).
        let fallback = Unmanaged.passRetained(self).toOpaque()
        g_timeout_add(500, { userData -> gboolean in
            Unmanaged<GTKNavigationSlide>.fromOpaque(userData!).takeRetainedValue().switchNow()
            return 0
        }, fallback)
    }

    private func switchNow() {
        guard !done else { return }
        done = true
        // The page may be gone if the stack was replaced meanwhile.
        guard gtk_widget_get_parent(target) == stackWidget else { return }
        gtk_stack_set_transition_type(stack, transition)
        gtk_stack_set_visible_child(stack, target)
        guard let placeholder else { return }
        // Drop the frozen image after the slide.
        g_object_ref(gpointer(placeholder))
        let duration = gtk_stack_get_transition_duration(stack)
        g_timeout_add(duration + 50, { userData -> gboolean in
            let w = Unmanaged<WidgetRef>.fromOpaque(userData!).takeRetainedValue()
            if gtk_swift_is_widget(w.widget) != 0, let parent = gtk_widget_get_parent(w.widget) {
                gtk_stack_remove(OpaquePointer(parent), w.widget)
            }
            g_object_unref(gpointer(w.widget))
            return 0
        }, Unmanaged.passRetained(WidgetRef(placeholder)).toOpaque())
    }
}
