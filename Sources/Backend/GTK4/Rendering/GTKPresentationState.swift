import CGTK
import CGTKBridge
import SwiftOpenUI
import Foundation

// MARK: - Open presentations across rebuilds (#230)
//
// A presentation (sheet, sheet(item:), popover, fullScreenCover, alert,
// confirmationDialog) records that it is open, and its window, as data on
// an object. That object was its anchor widget: the host's container, or
// the view's own widget. A rebuild that recreates the anchor (a parent
// rebuild recreating a lazy row's widgets, or any rebuild for a popover,
// whose anchor is the view's own widget) made the rebuilt view open another
// presentation. The object is now kept by the presenting view's identity in
// the innermost pass, so the rebuilt view finds its presentation open.

/// What an open sheet, cover or popover shows. It has a host of its own, and
/// follows its presenting view: each rebuild of that view hands over the new
/// content, which updates the widgets as any host's rebuild does, keeping
/// the state of the views in it.
final class GTKPresentedContent {
    private(set) var view: any View
    /// `dismiss()` in the content; nil leaves the presenting view's.
    var dismiss: DismissAction?
    enum Place { case sheet, cover, popover }
    private let place: Place
    private var environment = EnvironmentValues()
    /// The color and font around, which the content inherits from its host.
    private let inheritedCSS = gtk_css_provider_new()!
    private weak var navigation: GTKNavigationContext?
    /// The host the presenting view is in.
    private weak var presenter: GTKViewHost?
    /// Held by its container.
    private weak var host: GTKViewHost?

    /// In the presenting view's render.
    init(_ view: any View, in place: Place) {
        self.view = view
        self.place = place
        takeSurroundings()
    }

    /// The presenting view was rebuilt, with this content.
    func update(_ view: any View) {
        self.view = view
        let previous = (environment.gtkForegroundColor, environment.gtkFontAround)
        let wasEnabled = environment.isEnabled
        takeSurroundings()
        guard let host else { return }
        host.join(presenter)
        let hasNewLook = previous != (environment.gtkForegroundColor, environment.gtkFontAround)
        if hasNewLook { setInheritedCSS() }
        host.contentReplaced(environment: contentEnvironment,
                             hasNewLook: hasNewLook || wasEnabled != environment.isEnabled)
    }

    private func takeSurroundings() {
        environment = getCurrentEnvironment()
        presenter = GTKViewHost.hostAround
        // On a disabled button, which what it opens isn't part of.
        if environment.gtkColorIsFaded { environment.gtkForegroundColor = environment.gtkForegroundColor?.gtkUnfaded }
        // The title of a button keeps its one line; what it opens doesn't.
        environment.gtkFontAround.settings.removeAll { $0 == .titleLine }
        if place == .sheet {
            // Not disabled, nor a page of a navigation stack, because the
            // presenting view is.
            environment.isEnabled = true
        } else {
            navigation = getCurrentNavigationContext()
        }
    }

    deinit { g_object_unref(gpointer(inheritedCSS)) }

    private func setInheritedCSS() {
        gtk_css_provider_load_from_string(inheritedCSS, "* { \(gtkInheritedCSS(in: environment)) }")
    }

    /// Close what is open inside, now: before what shows this content.
    func closePresentations() { host?.lifecycle.closePresentations() }

    private var contentEnvironment: EnvironmentValues {
        var result = environment.gtkShownElsewhere
        // It looks as if it were where it is opened (#694).
        result.gtkForegroundColor = environment.gtkForegroundColor
        result.gtkFontAround = environment.gtkFontAround
        if let dismiss { result.dismiss = dismiss }
        if place != .popover { result.gtkShortcutScope = shortcutScope }
        return result
    }

    /// This sheet's or cover's own scope for the shortcuts in it.
    var shortcutScope: Int { Int(bitPattern: Unmanaged.passUnretained(self).toOpaque()) }

    /// Build the content, once.
    func makeWidget() -> UnsafeMutablePointer<GtkWidget> {
        let previous = getCurrentEnvironment()
        setCurrentEnvironment(contentEnvironment)
        defer { setCurrentEnvironment(previous) }
        let host = GTKViewHost(buildBody: { [self] in
            let previousForeground = _gtkCurrentForegroundColor
            let previousNavigation = getCurrentNavigationContext()
            gtkSetCurrentForegroundColor(getCurrentEnvironment().gtkForegroundColor) // shapes
            setCurrentNavigationContext(navigation)
            defer {
                gtkSetCurrentForegroundColor(previousForeground)
                setCurrentNavigationContext(previousNavigation)
            }
            let content = gtkRenderAnyView(view)
            gtkApplyTextSettingsAround(to: widgetFromOpaque(content))
            return content
        })
        host.tracksOwnReads = true
        host.describeBody = { [self] in gtkDescribeAnyView(view) }
        // The content fills the window or popover, as if it were its child.
        gtk_widget_set_layout_manager(host.container, gtk_bin_layout_new())
        host.join(presenter)
        self.host = host
        setInheritedCSS()
        gtk_swift_add_css_provider_to_widget(host.container, inheritedCSS, UInt32(GTK_STYLE_PROVIDER_PRIORITY_USER))
        let content = widgetFromOpaque(gtkBuildNewHost(host))
        guard place != .sheet else { return content }
        // With the bar of a navigation stack in it; a sheet's is its window's.
        let withBar = GTKContentBar.wrap(content)
        guard place == .popover else { return withBar }
        let box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
        gtk_widget_set_layout_manager(box, gtk_swift_popover_content_layout_new())
        gtk_box_append(boxPointer(box), withBar)
        return box
    }
}

/// Marks the window in which a sheet asks whether to close; its data is the
/// window's `GTKDialog`.
let gtkDismissalConfirmationKey = "swift-dismissal-confirmation"

/// The dialog in `window`, a sheet's question.
func gtkDialog(ofQuestion window: UnsafeMutablePointer<GtkWindow>) -> GTKDialog? {
    g_object_get_data(UnsafeMutableRawPointer(window).assumingMemoryBound(to: GObject.self), gtkDismissalConfirmationKey)
        .map { Unmanaged<GTKDialog>.fromOpaque($0).takeUnretainedValue() }
}

/// Destroy a sheet's window, first closing the question it may be asking
/// (`dismissalConfirmationDialog`), which has nothing left to confirm.
/// Closing it, not destroying it, resets its `shouldPresent`.
func gtkDestroySheetWindow(_ sheet: UnsafeMutablePointer<GtkWindow>) {
    gtkDismissalQuestions(of: sheet).forEach { gtkDialog(ofQuestion: $0)?.close() }
    gtk_window_destroy(sheet)
}

/// The windows in which `sheet` is asking whether to close.
func gtkDismissalQuestions(of sheet: UnsafeMutablePointer<GtkWindow>) -> [UnsafeMutablePointer<GtkWindow>] {
    var questions: [UnsafeMutablePointer<GtkWindow>] = []
    let toplevels = gtk_window_get_toplevels()
    for i in 0..<g_list_model_get_n_items(toplevels) {
        guard let item = g_list_model_get_item(toplevels, i) else { continue }
        let window = item.assumingMemoryBound(to: GtkWindow.self)
        if gtk_window_get_transient_for(window) == sheet,
           g_object_get_data(item.assumingMemoryBound(to: GObject.self), gtkDismissalConfirmationKey) != nil {
            questions.append(window)
        }
        g_object_unref(item)
    }
    return questions
}

/// The object a presentation keeps its open state on. Closures that clear
/// that state hold this, so it outlives the view.
final class GTKPresentationState {
    let object: UnsafeMutablePointer<GObject>
    /// A popover being moved to the rebuilt view's widget: its "closed"
    /// isn't the user's.
    var movingPopover = false
    /// The open popover, held while it has no widget: the one it was on
    /// went, and the rebuilt view's hasn't been rendered yet.
    fileprivate(set) var parkedPopover: UnsafeMutablePointer<GtkWidget>?
    /// The app's `onDismiss` for the open sheet or cover, and what sets the
    /// presenting view's binding when the presentation is closed: the ones
    /// of its last rebuild.
    var onDismiss: (() -> Void)?
    var resetBinding: (() -> Void)?
    /// What the open sheet, cover or popover shows; its widget holds it.
    weak var content: GTKPresentedContent?
    /// The widget of the presenting view, and what opens the sheet, alert or
    /// dialog while it waits for that view's tab or page to be shown.
    let presenterWidget = GTKWeakWidget()
    var waiting: (() -> Void)?
    /// The open alert or confirmation dialog; its window holds it.
    weak var dialog: GTKDialog?

    /// Keep `window`, now open, under `key`, until it is dismissed or
    /// destroyed: one destroyed by something else mustn't be used again, as
    /// another window can get its address.
    func setWindow(_ window: UnsafeMutableRawPointer, key: String) {
        g_object_set_data(object, key, window)
        let box = Unmanaged.passRetained(ClosureBox { [weak self] in
            guard let self, g_object_get_data(self.object, key) == window else { return }
            g_object_set_data(self.object, key, nil)
        }).toOpaque()
        g_signal_connect_data(
            window, "destroy",
            unsafeBitCast({ (_: gpointer?, userData: gpointer?) in
                Unmanaged<ClosureBox>.fromOpaque(userData!).takeUnretainedValue().closure()
            } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self),
            box,
            { (userData: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                Unmanaged<ClosureBox>.fromOpaque(userData!).release()
            },
            GConnectFlags(rawValue: 0))
    }

    /// The presenting view went: close what it has open, from the main loop
    /// (a pass or a widget's destruction may be in progress). The app's
    /// `isPresented` isn't changed, so a view that comes back presents
    /// again. An open popover isn't closed here: it goes with its widget.
    func presenterGone() {
        let keys = ["swift-sheet-active", "swift-alert-active", "swift-dialog-active", "swift-fullscreen-window"]
        guard keys.contains(where: { g_object_get_data(object, $0) != nil }) else { return }
        g_idle_add({ userData -> gboolean in
            Unmanaged<GTKPresentationState>.fromOpaque(userData!).takeRetainedValue().closeWindows()
            return 0 // G_SOURCE_REMOVE
        }, Unmanaged.passRetained(self).toOpaque())
    }

    /// Close what is open, now, but first what is open inside it: the inner
    /// sheet's `onDismiss` runs before the outer one's, as in SwiftUI.
    func closeWindows() {
        content?.closePresentations()
        // Not open any more: a window not made yet isn't made.
        waiting = nil
        for key in ["swift-sheet-active", "swift-alert-active", "swift-dialog-active"] {
            g_object_set_data(object, key, nil)
        }
        // Closed by the user or the app meanwhile: no window here.
        for key in ["swift-sheet-window", "swift-fullscreen-window", "swift-alert-window", "swift-dialog-window"] {
            guard let window = g_object_get_data(object, key) else { continue }
            g_object_set_data(object, key, nil)
            gtkDestroySheetWindow(window.assumingMemoryBound(to: GtkWindow.self))
            if key == "swift-sheet-window" || key == "swift-fullscreen-window" { onDismiss?() }
        }
        onDismiss = nil
    }

    /// Take `popover` off its widget, which is going, and hold it.
    fileprivate func park(_ popover: UnsafeMutablePointer<GtkWidget>) {
        movingPopover = true
        g_object_ref(gpointer(popover))
        if gtk_widget_get_parent(popover) != nil { gtk_widget_unparent(popover) }
        movingPopover = false
        parkedPopover = popover
    }

    /// Drop a held popover (dismissed while it had no widget).
    func dropParkedPopover() {
        guard let popover = parkedPopover else { return }
        parkedPopover = nil
        g_object_unref(gpointer(popover))
    }

    /// A new object, kept by identity.
    fileprivate init() {
        object = g_object_new_with_properties(g_object_get_type(), 0, nil, nil)!
    }

    /// `widget`'s own: outside a pass, as before.
    fileprivate init(widget: UnsafeMutablePointer<GtkWidget>) {
        object = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
        g_object_ref(gpointer(object))
    }

    deinit {
        dropParkedPopover()
        g_object_unref(gpointer(object))
    }
}

/// The presentation state of the view of type `type` rendered now: kept by
/// its identity in the innermost pass, so it survives rebuilds; outside a
/// pass, `anchor`'s own.
func gtkPresentationState(_ type: Any.Type, anchor: UnsafeMutablePointer<GtkWidget>) -> GTKPresentationState {
    guard let lifecycle = gtkCurrentPassLifecycle(),
          let identity = lifecycle.recorder.record(type) else {
        return GTKPresentationState(widget: anchor)
    }
    let state = lifecycle.presentations[identity] ?? GTKPresentationState()
    lifecycle.presentations[identity] = state
    // Where to find it from the anchor (not owned): for inspection.
    g_object_set_data(UnsafeMutableRawPointer(anchor).assumingMemoryBound(to: GObject.self),
                      gtkPresentationStateKey, gpointer(state.object))
    return state
}

/// The anchor's data key for the object its presentation state is on.
let gtkPresentationStateKey = "swift-presentation-state"

/// Put `popover` on `anchor`, a view's widget. A widget doesn't let go of
/// a popover when it goes (GTK warns, and the popover keeps a freed
/// parent), so the popover leaves it then: kept, while it is the open
/// popover, for the rebuilt view's widget; else destroyed. Always destroyed
/// without a `state`: a context menu.
func gtkAttachPopover(_ popover: UnsafeMutablePointer<GtkWidget>, to anchor: UnsafeMutablePointer<GtkWidget>,
                      state: GTKPresentationState? = nil) {
    gtk_widget_set_parent(popover, anchor)
    let box = Unmanaged.passRetained(GTKPopoverOnAnchor(popover: popover, anchor: anchor, state: state)).toOpaque()
    g_signal_connect_data(
        gpointer(anchor), "destroy",
        unsafeBitCast({ (_: gpointer?, ud: gpointer?) in
            Unmanaged<GTKPopoverOnAnchor>.fromOpaque(ud!).takeUnretainedValue().anchorDestroyed()
        } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self),
        box,
        { (data: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
            Unmanaged<GTKPopoverOnAnchor>.fromOpaque(data!).release()
        },
        GConnectFlags(rawValue: 0))
}

/// A popover on a widget, until the widget goes. Holds the popover.
private final class GTKPopoverOnAnchor {
    let popover: UnsafeMutablePointer<GtkWidget>
    let anchor: UnsafeMutablePointer<GtkWidget>
    let state: GTKPresentationState?

    init(popover: UnsafeMutablePointer<GtkWidget>, anchor: UnsafeMutablePointer<GtkWidget>,
         state: GTKPresentationState?) {
        self.popover = popover
        self.anchor = anchor
        self.state = state
        g_object_ref(gpointer(popover))
    }

    deinit { g_object_unref(gpointer(popover)) }

    func anchorDestroyed() {
        // Moved to another widget since: not this one's to let go. With no
        // parent it wasn't: a box lets go of its children, the popover too,
        // before this runs.
        let parent = gtk_widget_get_parent(popover)
        guard parent == anchor || parent == nil, state?.parkedPopover != popover else { return }
        if let state, g_object_get_data(state.object, "swift-popover-widget") == UnsafeMutableRawPointer(popover) {
            state.park(popover)
        } else if parent != nil {
            gtk_widget_unparent(popover)
        }
    }
}

/// Show `popover`, with the focus on its first control, as GTK does. In a
/// window without a focus widget GTK doesn't look for that control itself: if
/// there is none, GTK 4.14 to 4.22 pass the missing focus widget to
/// `gtk_widget_is_ancestor` (`gtk_popover_focus` in gtkpopover.c), which prints
/// a critical (#607). Fixed in GTK's main branch: then this can be
/// `gtk_swift_popover_popup` alone.
func gtkPopupPopover(_ popover: UnsafeMutablePointer<GtkWidget>) {
    let gtkPopover = UnsafeMutableRawPointer(popover).assumingMemoryBound(to: GtkPopover.self)
    guard let root = gtk_widget_get_root(popover), gtk_root_get_focus(root) == nil,
          gtk_popover_get_autohide(gtkPopover) != 0, gtk_widget_get_visible(popover) == 0,
          gtk_widget_get_focus_child(popover) == nil,
          let contents = gtk_widget_get_first_child(popover) else { return gtk_swift_popover_popup(popover) }
    // GTK leaves the focus alone in a popover with a focus child.
    gtk_widget_set_focus_child(popover, contents)
    gtk_swift_popover_popup(popover)
    if let focus = gtk_root_get_focus(root), gtk_widget_is_ancestor(focus, popover) != 0 { return }
    gtk_widget_set_focus_child(popover, nil)
    if gtk_widget_get_mapped(popover) != 0 { gtk_widget_child_focus(contents, GTK_DIR_TAB_FORWARD) }
}

/// Move the open popover to `anchor`, the rebuilt view's widget, and show
/// it there.
func gtkMovePopover(_ popover: UnsafeMutablePointer<GtkWidget>, to anchor: UnsafeMutablePointer<GtkWidget>,
                    state: GTKPresentationState) {
    if state.parkedPopover == popover {
        state.parkedPopover = nil
        gtkAttachPopover(popover, to: anchor, state: state)
        g_object_unref(gpointer(popover))
    } else {
        state.movingPopover = true
        g_object_ref(gpointer(popover))
        gtk_widget_unparent(popover)
        gtkAttachPopover(popover, to: anchor, state: state)
        g_object_unref(gpointer(popover))
        state.movingPopover = false
    }
    gtkPopupWhenShown(popover, anchor: anchor, state: state)
}

/// Pop `popover` up once `anchor` is on screen, from the main loop: popping
/// up a popover whose widget isn't in a window crashes in GTK, and one
/// popped up while its widget maps closes again at once.
func gtkPopupWhenShown(_ popover: UnsafeMutablePointer<GtkWidget>, anchor: UnsafeMutablePointer<GtkWidget>,
                       state: GTKPresentationState) {
    let waiter = GTKPopupOnMap(popover: popover, state: state)
    if gtk_widget_get_mapped(anchor) != 0 {
        waiter.popupOnIdle()
        return
    }
    let box = Unmanaged.passRetained(waiter).toOpaque()
    waiter.handler = g_signal_connect_data(
        gpointer(anchor), "map",
        unsafeBitCast({ (anchor: gpointer?, userData: gpointer?) in
            let waiter = Unmanaged<GTKPopupOnMap>.fromOpaque(userData!).takeUnretainedValue()
            g_signal_handler_disconnect(anchor, waiter.handler)
            waiter.popupOnIdle()
        } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self),
        box,
        { (userData: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
            Unmanaged<GTKPopupOnMap>.fromOpaque(userData!).release()
        },
        GConnectFlags(rawValue: 0))
}

private final class GTKPopupOnMap {
    let popover: UnsafeMutablePointer<GtkWidget>
    let state: GTKPresentationState
    var handler: gulong = 0

    init(popover: UnsafeMutablePointer<GtkWidget>, state: GTKPresentationState) {
        self.popover = popover
        self.state = state
        g_object_ref(gpointer(popover))
    }

    deinit { g_object_unref(gpointer(popover)) }

    func popupOnIdle() {
        let box = Unmanaged.passRetained(self).toOpaque()
        g_idle_add({ userData -> gboolean in
            Unmanaged<GTKPopupOnMap>.fromOpaque(userData!).takeRetainedValue().popup()
            return 0 // G_SOURCE_REMOVE
        }, box)
    }

    private func popup() {
        // Still the open popover (not dismissed or replaced meanwhile), and
        // its widget still on screen: show it.
        guard g_object_get_data(state.object, "swift-popover-widget") == UnsafeMutableRawPointer(popover),
              let parent = gtk_widget_get_parent(popover), gtk_widget_get_mapped(parent) != 0 else { return }
        GTKPopoverDismissal.of(popover)?.update()
        gtkPopupPopover(popover)
        GTKPopoverDismissal.of(popover)?.focusContent()
        // At the size of its content now, if that changed while it was hidden.
        gtk_widget_queue_resize(popover)
        gtk_popover_present(UnsafeMutableRawPointer(popover).assumingMemoryBound(to: GtkPopover.self))
    }
}
