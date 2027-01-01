import CGTK
import CGTKBridge
import SwiftOpenUI
import SwiftOpenUISymbols
import Foundation

/// Marker string for Spacer widgets.
let gtkSwiftSpacerMarker = "gtk-swift-spacer"
/// Marker string for Divider widgets.
let gtkSwiftDividerMarker = "gtk-swift-divider"
/// Marker string for backend-only layout helpers that should not be
/// considered rendered SwiftOpenUI content by snapshot capture.
let gtkSwiftLayoutHelperMarker = "gtk-swift-layout-helper"
/// Marker for a widget painting a solid `.background(Color)` as its own CSS
/// `background-color`. The fill has no widget of its own, so snapshot capture
/// uses this to record it as a color leaf covering the widget.
let gtkSwiftSolidBackgroundMarker = "gtk-swift-solid-background"

private func gtkMarkLayoutHelper(_ widget: UnsafeMutablePointer<GtkWidget>) {
    let gobject = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
    g_object_set_data(gobject, gtkSwiftLayoutHelperMarker, UnsafeMutableRawPointer(bitPattern: 1))
    // Alignment spacers are pure layout — never pointer targets (SwiftUI
    // parity: empty regions don't hit-test). See gtkMarkLayoutTransparent.
    gtk_widget_set_can_target(widget, 0)
}

/// A VStack's uniform spacing, or nil for the default, which is decided
/// per pair of neighbors (`gtkDefaultVStackGaps`).
private func gtkVStackSpacing(_ spacing: Int) -> Int? {
    spacing == stackDefaultSpacing ? nil : resolveStackSpacing(spacing)
}

/// Convert a Double pixel dimension into an integer GTK size. GTK widgets
/// use integer pixels, so plain `gint(x)` truncates — a 0.5pt divider
/// collapses to 0 and becomes invisible. Round positive sub-pixel values
/// up so that hairline dividers and similar sub-pixel shapes are at least
/// one device pixel tall. Larger positive values keep their integer part
/// so existing whole-pixel layouts are unchanged.
@inline(__always)
private func gtkPixelSize(_ value: Double) -> gint {
    if value > 0 && value < 1 { return 1 }
    return gint(value)
}

// MARK: - GTK rendering protocol

/// Protocol that views implement (via extensions) to provide GTK widget creation.
/// Backend code extends each SwiftOpenUI view type to conform.
public protocol GTKRenderable {
    func gtkCreateWidget() -> OpaquePointer
}

/// Protocol for views that provide multiple GTK child widgets.
public protocol GTKMultiChildRenderable {
    func gtkRenderChildren() -> [OpaquePointer]
}

/// Append children to a container box while keeping the box transparent to
/// layout: propagate the children's expand flags to the box (and let expanding
/// children fill their axis). Without this, content that asked to fill (e.g.
/// `.frame(maxWidth: .infinity)` rows inside a Group/ForEach/tuple) is trapped
/// in a hexpand=0 wrapper, and an enclosing `.center`-aligned frame centers
/// the whole narrow block at natural size instead of letting it span the
/// window (the centered issue-list bug). See GTK4GroupFillTests /
/// GTK4ForEachFillTests.
func gtkAppendChildrenPropagatingExpand(
    to box: UnsafeMutablePointer<GtkWidget>,
    widgets: [UnsafeMutablePointer<GtkWidget>]
) {
    var needsHExpand = false
    var needsVExpand = false
    for widget in widgets {
        if gtk_widget_get_hexpand(widget) != 0 {
            needsHExpand = true
            gtk_widget_set_halign(widget, GTK_ALIGN_FILL)
        }
        if gtk_widget_get_vexpand(widget) != 0 { needsVExpand = true }
        gtk_box_append(boxPointer(box), widget)
    }
    if needsHExpand { gtk_widget_set_hexpand(box, 1) }
    if needsVExpand { gtk_widget_set_vexpand(box, 1) }
}

// MARK: - Rendering dispatch

/// Render any SwiftOpenUI View into a GTK widget pointer.
public func gtkRenderView<V: View>(_ view: V) -> OpaquePointer {
    // A modifier over list content (`ForEach { … }.border()`) is its
    // modified elements, laid out as a bare list is, not one modifier
    // around the list (#5). Before the GTKRenderable check: the modifier
    // views render themselves. Not a custom modifier: its body runs once,
    // with the list as its content.
    if view is any _DistributableModifierView, V.Body.self == Never.self,
       let elements = gtkLayoutElements(of: view) {
        return gtkVerticalBox(gtkRenderElements(elements))
    }

    // Primitive views with known GTK rendering
    if let renderable = view as? GTKRenderable {
        let widget = view is GTKRendersChildrenUntracked
            ? renderable.gtkCreateWidget()
            : gtkTrackOwnReads { renderable.gtkCreateWidget() }
        // A focusable control is keyed by its identity, for focus and
        // selection restore across rebuilds (#291).
        if view is GTKKeyedInput {
            gtkKeyInput(widgetFromOpaque(widget), V.self)
        }
        return widget
    }

    // MultiChildView (TupleView4-12, Group, ForEach, etc.) — render children
    // into a vertical box.  This must come before the reactive/body checks
    // because these types have Body = Never.
    if view is MultiChildView {
        return gtkRenderChildrenInVerticalBox(view)
    }

    // Composite view with reactive state — wrap in GTKViewHost
    if hasReactiveProperties(view) {
        return gtkRenderStatefulView(view)
    }

    // Stateless composite view — recurse through body
    return gtkRenderView(gtkTrackOwnReads { view.body })
}

/// List content on its own (not as a container's child): its children in
/// a vertical box.
private func gtkRenderChildrenInVerticalBox<V: View>(_ view: V) -> OpaquePointer {
    gtkVerticalBox(gtkRenderChildren(view))
}

private func gtkVerticalBox(_ children: [OpaquePointer]) -> OpaquePointer {
    let box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
    // Its elements one above another, touching: a VStack's edges.
    gtkMarkSpacingEdge(box, .vStack)
    gtkAppendChildrenPropagatingExpand(
        to: box,
        widgets: children.map(widgetFromOpaque)
    )
    return opaqueFromWidget(box)
}

/// Render children from a view.
public func gtkRenderChildren<V: View>(_ view: V) -> [OpaquePointer] {
    if let multi = view as? GTKMultiChildRenderable {
        return gtkTrackOwnReads { multi.gtkRenderChildren() }
    }
    // List content contributes its views, however its lists are nested, a
    // modifier over it its modified ones (#5), a GridRow outside a Grid its
    // cells (#261), a custom view the views in its body, if several.
    // A real container (a stack, a Form) is one child, laid out by itself:
    // `VStack { HStack { a; b } }` puts a and b side by side (#311).
    if let elements = gtkLayoutElements(of: view) {
        return gtkRenderElements(elements)
    }
    return [gtkRenderView(view)]
}

/// `elements`, with each one that is a list replaced by its views, as
/// `layoutElements(of:)` splits it.
private func gtkSplittingLists(
    _ elements: [(path: ViewPath, view: any View)], bodies: @escaping ViewBodyEvaluator
) -> [(path: ViewPath, view: any View)] {
    elements.flatMap { element in
        withViewPath(element.path) { layoutElements(of: element.view, bodies: bodies) }?
            .map { (element.path + $0.path, $0.view) } ?? [element]
    }
}

/// The descriptors of a stack's children, matching the widgets
/// gtkRenderChildren makes: list content as its views, a modifier over it
/// as its modified ones (#5), a loose GridRow as its cells (#261), anything
/// else, a real container included, as one child (#311).
private func gtkDescribeStackChildren(_ content: any View) -> [GTK4DescriptorNode] {
    guard let elements = gtkDescribedElements(of: content) else {
        return [gtkDescribeAnyView(content)]
    }
    return gtkDescribeElements(elements)
}

/// A multi-child view's children's descriptors, lists among them split and
/// a loose GridRow as its cells, as gtkRenderChildren renders them (#261),
/// each with the path it renders at (#330).
func gtkDescribeChildren(of view: any View) -> [GTK4DescriptorNode] {
    gtkDescribeElements(gtkTrackOwnReads { gtkSplittingLists(identifiedChildren(of: view), bodies: GTKDescribing.body) })
}

/// Render an existential (any View).
public func gtkRenderAnyView(_ view: any View) -> OpaquePointer {
    func render<V: View>(_ v: V) -> OpaquePointer { gtkRenderView(v) }
    return render(view)
}

// MARK: - Deferred callback environment binding

/// Capture the current environment at registration time and restore it around
/// a deferred callback that may read `@Environment(...)`.  See
/// `docs/architecture/deferred-callback-environment-binding.md`.
func bindActionToCurrentEnvironment(_ action: @escaping () -> Void) -> () -> Void {
    let capturedEnvironment = getCurrentEnvironment()
    return {
        let previousEnvironment = getCurrentEnvironment()
        setCurrentEnvironment(capturedEnvironment)
        defer { setCurrentEnvironment(previousEnvironment) }
        action()
    }
}

func bindActionToCurrentEnvironment<T>(_ action: @escaping (T) -> Void) -> (T) -> Void {
    let capturedEnvironment = getCurrentEnvironment()
    return { value in
        let previousEnvironment = getCurrentEnvironment()
        setCurrentEnvironment(capturedEnvironment)
        defer { setCurrentEnvironment(previousEnvironment) }
        action(value)
    }
}

// MARK: - View GTK extensions

/// Let a Text's label take more lines when its text doesn't fit in one, as in
/// SwiftUI. Its natural width stays that of the text in one line.
private func gtkWrap(_ label: UnsafeMutablePointer<GtkWidget>) {
    let label = OpaquePointer(label)
    gtk_label_set_wrap(label, 1)
    gtk_label_set_wrap_mode(label, PANGO_WRAP_WORD_CHAR)
    gtk_label_set_natural_wrap_mode(label, GTK_NATURAL_WRAP_NONE)
}

/// How a Text's label takes its lines where `environment` holds.
private func gtkSetTextLines(of label: UnsafeMutablePointer<GtkWidget>, _ environment: EnvironmentValues) {
    if !environment.gtkTextStaysOnOneLine {
        gtkWrap(label)
    } else if environment.gtkTextIsShortened {
        gtk_label_set_ellipsize(OpaquePointer(label), PANGO_ELLIPSIZE_END)
        gtkLayOutShortenedText(label)
    }
}

private struct GTKTextStaysOnOneLineKey: EnvironmentKey {
    static let defaultValue = false
}

private struct GTKTextIsShortenedKey: EnvironmentKey {
    static let defaultValue = false
}

private struct GTKIsInListRowKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Whether a Text keeps its whole text on one line: in a title bar, and in
    /// a button drawn as one, which would become a tall column when narrow.
    var gtkTextStaysOnOneLine: Bool {
        get { self[GTKTextStaysOnOneLineKey.self] }
        set { self[GTKTextStaysOnOneLineKey.self] = newValue }
    }

    /// Whether that line is shortened, with "…", where the whole doesn't fit:
    /// in a button drawn as one.
    var gtkTextIsShortened: Bool {
        get { self[GTKTextIsShortenedKey.self] }
        set { self[GTKTextIsShortenedKey.self] = newValue }
    }

    /// In a row of a `List`, where a NavigationLink's title wraps.
    var gtkIsInListRow: Bool {
        get { self[GTKIsInListRowKey.self] }
        set { self[GTKIsInListRowKey.self] = newValue }
    }

    /// For content shown elsewhere than the view that opens it: a page, a
    /// sheet, a window. It isn't scrolled by the List or ScrollView that view
    /// is in (#558), nor in its List's row, its toolbar or its button. A
    /// color set around that view doesn't reach its texts.
    var gtkShownElsewhere: EnvironmentValues {
        var result = self
        (result.gtkScrollAxes, result.gtkListIsScrollViewsContent) = ([], false)
        result.gtkTextStaysOnOneLine = false
        result.gtkIsInListRow = false
        (result.gtkForegroundColor, result.gtkBorderlessLabelIsEnabled) = (nil, nil)
        (result.gtkFadesColors, result.gtkColorIsFaded) = (false, false)
        return result
    }
}

/// Render the title of a Button or NavigationLink: as any Text, or on one
/// line, with "…" if it doesn't fit. In a title bar it is whole.
func gtkRenderingTitle<R>(wraps: Bool, _ body: () -> R) -> R {
    let whole = getCurrentEnvironment().gtkTextStaysOnOneLine
    return gtkWithTextOnOneLine(!wraps || whole, shortened: !whole, body)
}

/// A button with this title.
func gtkButton(titled title: String, wraps: Bool) -> UnsafeMutablePointer<GtkWidget> {
    let button = gtk_button_new_with_label(title)!
    let label = gtk_button_get_child(UnsafeMutableRawPointer(button).assumingMemoryBound(to: GtkButton.self))!
    gtkRenderingTitle(wraps: wraps) { gtkSetTextLines(of: label, getCurrentEnvironment()) }
    return button
}

/// Render `body` with its Texts on one line each, or not; shortened where
/// that doesn't fit, or not.
func gtkWithTextOnOneLine<R>(_ oneLine: Bool = true, shortened: Bool = false, _ body: () -> R) -> R {
    let previous = getCurrentEnvironment()
    var environment = previous
    environment.gtkTextStaysOnOneLine = oneLine
    environment.gtkTextIsShortened = shortened
    setCurrentEnvironment(environment)
    defer { setCurrentEnvironment(previous) }
    return body()
}

extension Text: GTKRendersChildrenUntracked, GTKRenderable, GTKDescribable {
    public func gtkCreateWidget() -> OpaquePointer {
        let label = gtk_label_new(content)!
        gtk_swift_label_set_xalign(label, 0)
        gtk_swift_label_set_yalign(label, 0.5)
        gtkSetTextLines(of: label, getCurrentEnvironment())
        // SwiftUI Text wraps to intrinsic size — prevent GTK expansion.
        gtk_widget_set_hexpand(label, 0)
        gtk_widget_set_vexpand(label, 0)
        gtkMarkHostedNodeKind(label, kind: .text)
        gtkMarkSpacingEdge(label, .text)
        return opaqueFromWidget(label)
    }

    public func gtkDescribeNode() -> GTK4DescriptorNode {
        GTK4DescriptorNode(kind: .text, typeName: "Text",
                           props: .text(GTK4TextDescriptor(content: content)))
    }
}

extension EmptyView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        opaqueFromWidget(gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!)
    }
}

extension Spacer: GTKRendersChildrenUntracked, GTKRenderable, GTKDescribable {
    public func gtkDescribeNode() -> GTK4DescriptorNode {
        // minLength is in the props so a change to it isn't reused in place.
        GTK4DescriptorNode(kind: .spacer, typeName: "Spacer",
                           props: minLength.map { .spacer(GTK4SpacerDescriptor(minLength: $0)) } ?? .none)
    }

    public func gtkCreateWidget() -> OpaquePointer {
        // An empty box measures 0 x 0, so the stack alone decides its length.
        let spacer = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)!
        let gobject = UnsafeMutableRawPointer(spacer).assumingMemoryBound(to: GObject.self)
        g_object_set_data(gobject, gtkSwiftSpacerMarker, UnsafeMutableRawPointer(bitPattern: 1))
        gtkSetSpacerMinLength(spacer, minLength)
        return opaqueFromWidget(spacer)
    }
}

extension Divider: GTKRendersChildrenUntracked, GTKRenderable, GTKDescribable {
    public func gtkDescribeNode() -> GTK4DescriptorNode {
        GTK4DescriptorNode(kind: .divider, typeName: "Divider")
    }

    public func gtkCreateWidget() -> OpaquePointer {
        let sep = gtk_separator_new(GTK_ORIENTATION_HORIZONTAL)!
        gtk_widget_set_hexpand(sep, 1)
        let gobject = UnsafeMutableRawPointer(sep).assumingMemoryBound(to: GObject.self)
        g_object_set_data(gobject, gtkSwiftDividerMarker, UnsafeMutableRawPointer(bitPattern: 1))
        return opaqueFromWidget(sep)
    }
}

extension TextField: GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let entry = gtk_entry_new()!
        gtk_widget_set_hexpand(entry, 1)
        let entryPtr = UnsafeMutableRawPointer(entry).assumingMemoryBound(to: GtkEntry.self)
        let bufferPtr = gtk_entry_get_buffer(entryPtr)
        gtk_entry_buffer_set_text(bufferPtr, text.wrappedValue, -1)
        if !title.isEmpty {
            gtk_entry_set_placeholder_text(entryPtr, title)
        }

        // Wire text changes back through Binding<String>.
        // Listen on the GtkEntryBuffer's "notify::text" signal so we catch
        // all changes (typing, paste, programmatic).
        let binding = text
        let box = Unmanaged.passRetained(StringClosureBox { newText in
            // Avoid feedback loop: only set if value actually changed
            if binding.wrappedValue != newText {
                binding.wrappedValue = newText
            }
        }).toOpaque()

        g_signal_connect_data(
            gpointer(bufferPtr),
            "notify::text",
            unsafeBitCast({ (buffer: gpointer?, _: gpointer?, userData: gpointer?) in
                let box = Unmanaged<StringClosureBox>.fromOpaque(userData!).takeUnretainedValue()
                let bufPtr = UnsafeMutableRawPointer(buffer!).assumingMemoryBound(to: GtkEntryBuffer.self)
                let cStr = gtk_entry_buffer_get_text(bufPtr)!
                let text = String(cString: cStr)
                box.closure(text)
            } as @convention(c) (gpointer?, gpointer?, gpointer?) -> Void, to: GCallback.self),
            box,
            { (userData: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                Unmanaged<StringClosureBox>.fromOpaque(userData!).release()
            },
            GConnectFlags(rawValue: 0)
        )

        // Apply text field style from environment
        let textFieldStyleType = getCurrentEnvironment().textFieldStyle
        switch textFieldStyleType {
        case .plain:
            applyCSSToWidget(entry, properties: "border: none; outline: none; box-shadow: none;")
        case .automatic, .roundedBorder:
            break // default GTK entry styling
        }

        // Wire onSubmit: GtkEntry fires "activate" on Enter key
        if let submitAction = getCurrentEnvironment().submitAction {
            let submitBox = Unmanaged.passRetained(ClosureBox {
                submitAction()
            }).toOpaque()
            g_signal_connect_data(
                gpointer(entry), "activate",
                unsafeBitCast({ (_: gpointer?, userData: gpointer?) in
                    guard let userData else { return }
                    Unmanaged<ClosureBox>.fromOpaque(userData).takeUnretainedValue().closure()
                } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self),
                submitBox,
                { (data: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                    guard let data else { return }
                    Unmanaged<ClosureBox>.fromOpaque(data).release()
                },
                GConnectFlags(rawValue: 0)
            )
        }

        gtkInstallIMECompositionGuard(on: entry)
        gtkApplyEnabledState(to: entry)
        return opaqueFromWidget(entry)
    }
}

extension FocusedView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let widget = widgetFromOpaque(gtkRenderView(content))
        gtk_widget_set_focusable(widget, 1)

        let state = focusState
        let controller = gtk_event_controller_focus_new()!

        // Focus-in: set @FocusState to true; the view shows it (#276)
        let enterBox = Unmanaged.passRetained(ClosureBox {
            if !state.wrappedValue { gtkApplyFocusEvent(state.storage, true) }
        }).toOpaque()
        g_signal_connect_data(
            gpointer(controller), "enter",
            unsafeBitCast({ (_: gpointer?, ud: gpointer?) in
                Unmanaged<ClosureBox>.fromOpaque(ud!).takeUnretainedValue().closure()
            } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self),
            enterBox,
            { (ud: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                Unmanaged<ClosureBox>.fromOpaque(ud!).release()
            }, GConnectFlags(rawValue: 0))

        // Focus-out: set @FocusState to false, held while a rebuild
        // removes the widget (#276)
        let leaveBox = Unmanaged.passRetained(ClosureBox {
            gtkFocusLoss {
                if state.wrappedValue { gtkApplyFocusEvent(state.storage, false) }
            }
        }).toOpaque()
        g_signal_connect_data(
            gpointer(controller), "leave",
            unsafeBitCast({ (_: gpointer?, ud: gpointer?) in
                Unmanaged<ClosureBox>.fromOpaque(ud!).takeUnretainedValue().closure()
            } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self),
            leaveBox,
            { (ud: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                Unmanaged<ClosureBox>.fromOpaque(ud!).release()
            }, GConnectFlags(rawValue: 0))

        // Focus set from code moves GTK focus: true grabs it; false clears it
        // if this field holds it. Keyed by widget, so a rebuild doesn't pile
        // up handlers. No g_object_ref: the callback goes with the widget.
        gtkAddFocusCallback(state.storage, for: widget) { newValue in
            guard gtk_swift_is_widget(widget) != 0 else { return }
            if newValue == true {
                gtk_swift_grab_focus(widget)
            } else if gtkWidgetContainsFocus(widget) {
                gtk_swift_clear_focus(widget)
            }
        }

        gtk_widget_add_controller(widget, controller)
        gtkTrackPointerPresses(for: widget)
        return opaqueFromWidget(widget)
    }
}

extension FocusedEqualsView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let widget = widgetFromOpaque(gtkRenderView(content))
        gtk_widget_set_focusable(widget, 1)

        let state = focusState
        let matchValue = value
        let controller = gtk_event_controller_focus_new()!

        // Focus-in: set @FocusState to this value; the view shows it (#276)
        let enterBox = Unmanaged.passRetained(ClosureBox {
            gtkApplyFocusEvent(state.storage, matchValue)
        }).toOpaque()
        g_signal_connect_data(
            gpointer(controller), "enter",
            unsafeBitCast({ (_: gpointer?, ud: gpointer?) in
                Unmanaged<ClosureBox>.fromOpaque(ud!).takeUnretainedValue().closure()
            } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self),
            enterBox,
            { (ud: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                Unmanaged<ClosureBox>.fromOpaque(ud!).release()
            }, GConnectFlags(rawValue: 0))

        // Focus-out: clear @FocusState to nil if still this value, held
        // while a rebuild removes the widget (#276)
        let leaveBox = Unmanaged.passRetained(ClosureBox {
            gtkFocusLoss {
                if state.storage.value == matchValue { gtkApplyFocusEvent(state.storage, nil) }
            }
        }).toOpaque()
        g_signal_connect_data(
            gpointer(controller), "leave",
            unsafeBitCast({ (_: gpointer?, ud: gpointer?) in
                Unmanaged<ClosureBox>.fromOpaque(ud!).takeUnretainedValue().closure()
            } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self),
            leaveBox,
            { (ud: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                Unmanaged<ClosureBox>.fromOpaque(ud!).release()
            }, GConnectFlags(rawValue: 0))

        // Focus set from code moves GTK focus: this field's value grabs it;
        // nil clears it if this field holds it. A @FocusState<Field?> set to
        // nil arrives as .some(nil), so flatten before checking. Keyed by
        // widget, so every field answers and a rebuild doesn't pile up
        // handlers. No g_object_ref: the callback goes with the widget.
        gtkAddFocusCallback(state.storage, for: widget) { newValue in
            guard gtk_swift_is_widget(widget) != 0 else { return }
            if newValue == matchValue {
                gtk_swift_grab_focus(widget)
            } else if newValue.flatMap({ $0 }) == nil, gtkWidgetContainsFocus(widget) {
                gtk_swift_clear_focus(widget)
            }
        }

        gtk_widget_add_controller(widget, controller)
        gtkTrackPointerPresses(for: widget)
        return opaqueFromWidget(widget)
    }
}

extension Color: GTKRendersChildrenUntracked, GTKRenderable, GTKDescribable {
    public func gtkCreateWidget() -> OpaquePointer {
        let box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
        gtk_widget_set_hexpand(box, 1)
        gtk_widget_set_vexpand(box, 1)
        let css = String(format: "background-color: rgba(%d, %d, %d, %.3f);",
                         Int(red * 255), Int(green * 255), Int(blue * 255), alpha)
        applyCSSToWidget(box, properties: css)
        gtkMarkHostedNodeKind(box, kind: .color)
        return opaqueFromWidget(box)
    }

    public func gtkDescribeNode() -> GTK4DescriptorNode {
        GTK4DescriptorNode(kind: .color, typeName: "Color",
                           props: .color(gtkColorDescriptor(self)))
    }
}

/// A button's current action. The narrow path replaces the action and title
/// without recreating the widget; the environment stays the one the button was
/// created in, because describing a view doesn't install its environment.
/// Buttons are looked up by a never-reused id, so one that has been destroyed
/// is never touched. Main thread only.
final class GTKButtonBox {
    /// Slot of a button that a nested stateful host owns and refreshes itself.
    static let foreignSlotID = -1
    private static var registry: [Int: GTKButtonBox] = [:]
    private static var nextID = 1
    private static let idKey = "gtk-swift-button-id"

    let id: Int
    var action: () -> Void
    private let environment = getCurrentEnvironment()
    private let button: UnsafeMutablePointer<GtkWidget>

    init(button: UnsafeMutablePointer<GtkWidget>, action: @escaping () -> Void) {
        id = GTKButtonBox.nextID
        GTKButtonBox.nextID += 1
        self.button = button
        self.action = action
        GTKButtonBox.registry[id] = self
        let gobject = UnsafeMutableRawPointer(button).assumingMemoryBound(to: GObject.self)
        g_object_set_data(gobject, GTKButtonBox.idKey, UnsafeMutableRawPointer(bitPattern: id))
    }

    static func live(_ id: Int) -> GTKButtonBox? { registry[id] }

    static func id(of widget: UnsafeMutablePointer<GtkWidget>) -> Int? {
        let gobject = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
        return g_object_get_data(gobject, idKey).map { Int(bitPattern: $0) }
    }

    func widgetDestroyed() { GTKButtonBox.registry[id] = nil }

    func perform() {
        let previous = getCurrentEnvironment()
        setCurrentEnvironment(environment)
        defer { setCurrentEnvironment(previous) }
        action()
    }

    func setTitle(_ title: String) {
        let pointer = UnsafeMutableRawPointer(button).assumingMemoryBound(to: GtkButton.self)
        if gtk_button_get_label(pointer).map({ String(cString: $0) }) != title {
            gtk_button_set_label(pointer, title)
        }
    }
}

extension Button: GTKRendersChildrenUntracked, GTKRenderable, GTKDescribable {
    public func gtkDescribeNode() -> GTK4DescriptorNode {
        // The title and action are refreshed in place (GTKButtonBox), so a
        // Button never forces a full rebuild of the Text or Canvas beside it.
        let title = (label as? Text)?.content
        var children: [GTK4DescriptorNode] = []
        var omittedLabel: [String] = []
        var skipsLabelWidgets = title != nil
        var labelHostedKinds: [GTK4HostedNodeKind] = []
        var labelHasHost = false
        if title == nil {
            // A label that isn't completely described can't be updated in
            // place. Its structure and described values are compared instead:
            // a change rebuilds the button, and an unchanged label is kept with
            // its action refreshed. Parts described only by structure (an icon)
            // stay as they are. Its canvas payloads are dropped with it, as they
            // must match descriptors.
            // A view in the label with a host of its own is described from a
            // copy, which is good enough only during a drag, as for such a
            // view beside the button.
            let (described, payloads) = gtkDescribeCapturingCanvasPayloads { gtkDescribeView(label) }
            let hostTypes = gtkHostTypes(in: described)
            labelHasHost = !hostTypes.isEmpty && !gtkHostedKinds(of: described).isEmpty
            if described.isComplete {
                children = [described]
            } else if labelHasHost {
                children = [described]
                omittedLabel = hostTypes.map { "host \($0)" }
                payloads.forEach(gtkCollectCanvasPayload)
            } else {
                omittedLabel = gtkStructure(of: described)
                skipsLabelWidgets = gtkLabelIsComparedByValue(described)
                labelHostedKinds = gtkHostedKinds(of: described)
            }
        }
        var node = GTK4DescriptorNode(
            kind: .button, typeName: "Button",
            props: .button(GTK4ButtonDescriptor(
                title: title, omittedLabel: omittedLabel,
                skipsLabelWidgets: skipsLabelWidgets, labelHostedKinds: labelHostedKinds,
                action: action)),
            children: children)
        node.isEnoughOnlyDuringDrag = labelHasHost
        return node
    }

    public func gtkCreateWidget() -> OpaquePointer {
        let button: UnsafeMutablePointer<GtkWidget>

        // Track whether the custom label wants to fill its width so the button
        // can honor it. A SwiftUI `Button { X.frame(maxWidth:.infinity) }` fills
        // width; without propagating the label's horizontal expand flag, the
        // button stays shrink-to-fit and a parent VStack can't tell the row
        // wants full width — it then falls back to fixed/centered placement.
        var childWantsHExpand = false

        // A plain or borderless button's title wraps, as any Text. Another's stays on one
        // line, with "…" if it doesn't fit; in a title bar it is whole.
        let buttonStyleType = getCurrentEnvironment().buttonStyle
        let wraps = buttonStyleType.gtkIsBare

        if let textLabel = label as? Text {
            // Simple text label — use native label button
            button = gtkButton(titled: textLabel.content, wraps: wraps)
        } else {
            // Custom label view — render it and set as button child
            button = gtk_button_new()!
            let childWidget = widgetFromOpaque(gtkRenderingTitle(wraps: wraps) { gtkRenderButtonLabel(label) })
            childWantsHExpand = gtk_widget_get_hexpand(childWidget) != 0
            let btnPtr = UnsafeMutableRawPointer(button).assumingMemoryBound(to: GtkButton.self)
            gtk_button_set_child(btnPtr, childWidget)
            // Remove GTK default button border/padding so custom-styled
            // labels (with .background/.frame) render cleanly. A borderless
            // one keeps the outline, which shows the focus.
            if buttonStyleType != .borderless {
                applyCSSToWidget(button, properties: """
                    border: none;
                    outline: none;
                    padding: 0;
                    min-height: 0;
                    min-width: 0;
                    """)
            }
        }

        gtkKeepTitleLines(of: button, wraps: wraps)

        gtk_widget_set_hexpand(button, childWantsHExpand ? 1 : 0)
        gtk_widget_set_halign(button, childWantsHExpand ? GTK_ALIGN_FILL : GTK_ALIGN_START)

        gtkApplyButtonStyle(buttonStyleType, to: button)

        let buttonBox = GTKButtonBox(button: button, action: action)
        gtkMarkHostedNodeKind(button, kind: .button)
        g_signal_connect_data(
            gpointer(button),
            "clicked",
            unsafeBitCast({ (_: gpointer?, userData: gpointer?) in
                Unmanaged<GTKButtonBox>.fromOpaque(userData!).takeUnretainedValue().perform()
            } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self),
            Unmanaged.passRetained(buttonBox).toOpaque(),
            { (userData: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                let box = Unmanaged<GTKButtonBox>.fromOpaque(userData!).takeRetainedValue()
                box.widgetDestroyed()
            },
            GConnectFlags(rawValue: 0)
        )
        // Register keyboard shortcut if present in environment
        if let ks = getCurrentEnvironment().keyboardShortcut {
            let windowID = getCurrentEnvironment().gtkShortcutScope
            let actionClosure = { buttonBox.perform() }
            let regID = KeyboardShortcutRegistry.shared.register(ks, windowID: windowID, action: actionClosure)

            // Unregister by registration ID when the button widget is destroyed
            let destroyBox = Unmanaged.passRetained(ClosureBox {
                KeyboardShortcutRegistry.shared.unregister(id: regID)
            }).toOpaque()
            g_signal_connect_data(
                gpointer(button), "destroy",
                unsafeBitCast({ (_: gpointer?, userData: gpointer?) in
                    guard let userData else { return }
                    Unmanaged<ClosureBox>.fromOpaque(userData).takeUnretainedValue().closure()
                } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self),
                destroyBox,
                { (data: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                    if let data { Unmanaged<ClosureBox>.fromOpaque(data).release() }
                },
                GConnectFlags(rawValue: 0)
            )
        }

        gtkColorTitle(of: button)
        gtkApplyEnabledState(to: button)
        return opaqueFromWidget(button)
    }
}

/// The look of a Button or NavigationLink in `style`.
func gtkApplyButtonStyle(_ style: ButtonStyleType, to button: UnsafeMutablePointer<GtkWidget>) {
    switch style {
    case .borderless:
        gtkMakeBorderless(button)
    case .plain:
        applyCSSToWidget(button, properties: """
            border: none; background: none; box-shadow: none; padding: 0;
            min-height: 0; min-width: 0;
            """)
    case .borderedProminent:
        // Concrete macOS-like accent blue with explicit overrides of
        // GTK's default button gradient and inset shadow, both of which
        // stack on top of `background-color` and render it invisible
        // otherwise. App-configurable tint via a future `.tint()`
        // modifier; theme-aware tint via `@theme_selected_bg_color` /
        // `@accent_bg_color` is a future refinement — a previous attempt
        // at a CSS cascade `background-color: X; background-color: Y;`
        // made the button vanish (GTK CSS doesn't skip undefined-named-
        // color declarations gracefully), so that's parked.
        //
        // Disabled state: use a faded translucent blue with muted text
        // so .disabled() has a visual signal. Without this override, our
        // base rules apply even when the button is insensitive, so a
        // .borderedProminent + .disabled() button looks identical to the
        // enabled version (only click handling differs).
        applyCSSToWidget(
            button,
            properties: """
                background-color: #3584e4;
                background-image: none;
                color: white;
                border: none;
                border-radius: 6px;
                padding: 6px 12px;
                box-shadow: none;
                text-shadow: none;
                min-height: 0;
                """,
            disabledProperties: """
                background-color: rgba(53, 132, 228, 0.4);
                color: rgba(255, 255, 255, 0.7);
                """
        )
    case .bordered:
        applyCSSToWidget(button, properties: """
            border: 1px solid @borders; border-radius: 6px;
            padding: 6px 12px;
            """)
    case .automatic:
        break // default GTK button styling
    }
}

// MARK: - keyboardShortcut GTK extension

extension KeyboardShortcutView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let prev = getCurrentEnvironment()
        var env = prev
        env.keyboardShortcut = shortcut
        setCurrentEnvironment(env)
        defer { setCurrentEnvironment(prev) }
        return gtkRenderView(content)
    }
}

// MARK: - focusedValue GTK extension

extension FocusedValueView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let windowID = getCurrentEnvironment().windowID
        let providerID = FocusedValuesStore.shared.register(
            windowID: windowID, key: keyType, value: value
        )

        let widget = gtkRenderView(content)

        // Unregister provider when the widget is destroyed
        let destroyBox = Unmanaged.passRetained(ClosureBox {
            FocusedValuesStore.shared.unregister(id: providerID)
        }).toOpaque()
        let widgetPtr = widgetFromOpaque(widget)
        g_signal_connect_data(
            gpointer(widgetPtr), "destroy",
            unsafeBitCast({ (_: gpointer?, userData: gpointer?) in
                guard let userData else { return }
                Unmanaged<ClosureBox>.fromOpaque(userData).takeUnretainedValue().closure()
            } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self),
            destroyBox,
            { (data: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                if let data { Unmanaged<ClosureBox>.fromOpaque(data).release() }
            },
            GConnectFlags(rawValue: 0)
        )

        return widget
    }
}

// MARK: - dropDestination GTK extension

/// State for GTK4 drop target signal handlers.
private class GTKDropState {
    let action: ([URL], CGPoint) -> Bool
    let isTargeted: ((Bool) -> Void)?
    weak var host: GTKViewHost?
    var isHovering = false
    var pendingLeaveSource: guint = 0
    init(action: @escaping ([URL], CGPoint) -> Bool, isTargeted: ((Bool) -> Void)?) {
        self.action = action
        self.isTargeted = isTargeted
    }

    func beginHoverIfNeeded() {
        cancelPendingLeave()
        guard !isHovering else { return }
        isHovering = true
        host?.beginInteractiveUpdate()
        isTargeted?(true)
    }

    func endHoverIfNeeded() {
        cancelPendingLeave()
        guard isHovering else { return }
        isHovering = false
        isTargeted?(false)
        host?.endInteractiveUpdate()
    }

    func scheduleLeave() {
        cancelPendingLeave()
        let statePtr = Unmanaged.passRetained(self).toOpaque()
        pendingLeaveSource = g_timeout_add(50, { userData -> gboolean in
            guard let userData else { return 0 }
            let state = Unmanaged<GTKDropState>.fromOpaque(userData).takeRetainedValue()
            state.pendingLeaveSource = 0
            state.endHoverIfNeeded()
            return 0
        }, statePtr)
    }

    func cancelPendingLeave() {
        if pendingLeaveSource != 0 {
            g_source_remove(pendingLeaveSource)
            pendingLeaveSource = 0
        }
    }
}

/// Keep the controller's widget alive until the next main-loop turn.
/// Drop handlers often mutate Swift state, which can synchronously rebuild
/// and destroy the target widget before GTK finishes its internal drag-state
/// cleanup for the current signal dispatch.
private func gtkPinDropTargetWidgetUntilIdle(_ target: OpaquePointer?) {
    guard let target,
          let widget = gtk_swift_event_controller_get_widget(gpointer(target)) else { return }
    let raw = UnsafeMutableRawPointer(widget)
    g_object_ref(raw)
    g_idle_add({ userData -> gboolean in
        if let userData { g_object_unref(userData) }
        return 0  // G_SOURCE_REMOVE
    }, raw)
}

extension DropDestinationView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let widget = gtkRenderView(content)
        let widgetPtr = widgetFromOpaque(widget)

        // Create GtkDropTarget for file list drops
        let dropTarget = gtk_swift_drop_target_new_for_file_list()!

        let state = GTKDropState(action: action, isTargeted: isTargeted)
        state.host = GTKViewHost.getCurrentRebuilding()
        let stateUD = Unmanaged.passRetained(state).toOpaque()

        // "enter" signal → isTargeted(true), return GDK_ACTION_COPY
        g_signal_connect_data(
            gpointer(dropTarget), "enter",
            unsafeBitCast({ (_target: OpaquePointer?, _x: Double, _y: Double, userData: gpointer?) -> Int32 in
                guard let userData else { return 0 }
                let state = Unmanaged<GTKDropState>.fromOpaque(userData).takeUnretainedValue()
                state.beginHoverIfNeeded()
                gtkPinDropTargetWidgetUntilIdle(_target)
                return 1  // GDK_ACTION_COPY
            } as @convention(c) (OpaquePointer?, Double, Double, gpointer?) -> Int32, to: GCallback.self),
            stateUD, nil,
            GConnectFlags(rawValue: 0)
        )

        // "leave" signal → isTargeted(false)
        g_signal_connect_data(
            gpointer(dropTarget), "leave",
            unsafeBitCast({ (_target: OpaquePointer?, userData: gpointer?) in
                guard let userData else { return }
                let state = Unmanaged<GTKDropState>.fromOpaque(userData).takeUnretainedValue()
                state.scheduleLeave()
                gtkPinDropTargetWidgetUntilIdle(_target)
            } as @convention(c) (OpaquePointer?, gpointer?) -> Void, to: GCallback.self),
            stateUD, nil,
            GConnectFlags(rawValue: 0)
        )

        // "drop" signal → extract file paths, call action
        g_signal_connect_data(
            gpointer(dropTarget), "drop",
            unsafeBitCast({ (_target: OpaquePointer?, value: UnsafePointer<GValue>?, x: Double, y: Double, userData: gpointer?) -> gboolean in
                guard let userData, let value else { return 0 }
                let state = Unmanaged<GTKDropState>.fromOpaque(userData).takeUnretainedValue()
                state.cancelPendingLeave()

                // Keep the widget alive through GTK's post-drop cleanup.
                gtkPinDropTargetWidgetUntilIdle(_target)

                // Extract file list from the GValue
                let fileList = gtk_swift_file_list_get_gslist(value)
                let count = gtk_swift_gslist_length(fileList)

                var urls: [URL] = []
                for i in 0..<count {
                    if let gfile = gtk_swift_gslist_nth_data(fileList, i) {
                        if let pathPtr = gtk_swift_gfile_get_path(gfile) {
                            let path = String(cString: pathPtr)
                            urls.append(URL(fileURLWithPath: path))
                            g_free(gpointer(mutating: pathPtr))
                        }
                    }
                }

                let location = CGPoint(x: x, y: y)
                let accepted = state.action(urls, location)

                // End hover after the user action has run. If GTK already
                // sent "leave", this is a no-op.
                state.endHoverIfNeeded()

                return accepted ? 1 : 0
            } as @convention(c) (OpaquePointer?, UnsafePointer<GValue>?, Double, Double, gpointer?) -> gboolean, to: GCallback.self),
            stateUD, nil,
            GConnectFlags(rawValue: 0)
        )

        // Tie GTKDropState's lifetime to the GtkDropTarget GObject, NOT to
        // the child widget's destroy signal. When `isTargeted` mutates
        // @State, SwiftOpenUI rebuilds the view and replaces the drop
        // target mid-drag — if state were released only at child-widget
        // destroy, a still-queued "drop" signal on the old controller
        // would fire with a dangling stateUD and crash in state.action().
        // With g_object_set_data_full on the drop target itself, state is
        // released exactly when the controller that references it is
        // finalized, which is after GTK has stopped dispatching signals
        // to it. Bypass the widget-destroy race entirely.
        let dropTargetGObject = UnsafeMutableRawPointer(dropTarget)
            .assumingMemoryBound(to: GObject.self)
        g_object_set_data_full(dropTargetGObject, "gtk-swift-drop-state", stateUD) { ud in
            guard let ud else { return }
            let state = Unmanaged<GTKDropState>.fromOpaque(ud).takeUnretainedValue()
            state.cancelPendingLeave()
            state.endHoverIfNeeded()
            Unmanaged<GTKDropState>.fromOpaque(ud).release()
        }

        // Attach drop target to widget. GtkDropTarget IS-A GtkEventController,
        // so gtk_widget_add_controller accepts it directly; dropTarget is
        // already OpaquePointer from gtk_swift_drop_target_new_for_file_list().
        gtk_widget_add_controller(widgetPtr, dropTarget)
        // A drop destination is a pointer target — keep it visible to the
        // frame wrappers' interactive-subtree scan (see gtkMarkInteractive).
        gtkMarkInteractive(widgetPtr)

        return widget
    }
}

// MARK: - Container GTK extensions

extension VStack: GTKRendersChildrenUntracked, GTKRenderable, GTKDescribable {
    public func gtkDescribeNode() -> GTK4DescriptorNode {
        let childDescs = gtkDescribeStackChildren(content)
        return GTK4DescriptorNode(
            kind: .vStack, typeName: "VStack",
            props: .vStack(GTK4VStackDescriptor(
                // The default records as the default (its gaps depend on
                // the children, which the descriptor already compares).
                spacing: gtkVStackSpacing(spacing) ?? stackDefaultSpacing,
                alignment: gtkHorizontalAlignmentDescriptor(alignment))),
            children: childDescs)
    }

    public func gtkCreateWidget() -> OpaquePointer {
        let effectiveSpacing = gtkVStackSpacing(spacing)
        let children = gtkRenderChildren(content).map(widgetFromOpaque)
        // A VStack of ordinary, non-overlapping vertical children is naturally a
        // GtkBox. The former GtkFixed-based "shared" path placed children at the
        // layout engine's computed coordinates, but GtkFixed measures to *contain*
        // its children and reports that as a non-negotiable MINIMUM — so a single
        // wide child (e.g. a long wrapped label) pinned the whole stack, and the
        // window, to that natural width and never renegotiated (Bug 2). A GtkBox
        // reports each child's own negotiable minimum, letting wrappable content
        // shrink into its allocation — matching SwiftLinuxUI and SwiftUI proposal
        // semantics. See GTK4VStackWidthTests.
        //
        // Trade-off (recorded per review): GTK4 VStack realization no longer
        // consults the shared `computeVStackLayout` engine — GtkBox does the
        // vertical stacking natively, with child `halign` carrying the alignment.
        // The engine remains the source of truth for the Win32 and Android
        // backends and the core layout tests; only GTK4's concrete container
        // changed. LayoutParityTests is the arbiter that this stays correct.
        return gtkRenderFallbackVStack(children, spacing: effectiveSpacing, alignment: alignment)
    }
}

private func gtkRenderFallbackVStack(
    _ children: [UnsafeMutablePointer<GtkWidget>],
    spacing: Int?,
    alignment: HorizontalAlignment
) -> OpaquePointer {
    let box = gtk_box_new(GTK_ORIENTATION_VERTICAL, gint(spacing ?? 0))!
    gtkMarkSpacingEdge(box, .vStack)
    var needsHExpand = false
    var needsVExpand = false

    let gtkAlign: GtkAlign
    switch alignment {
    case .leading:  gtkAlign = GTK_ALIGN_START
    case .center:   gtkAlign = GTK_ALIGN_CENTER
    case .trailing: gtkAlign = GTK_ALIGN_END
    }

    for widget in children {
        let gobject = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
        if g_object_get_data(gobject, gtkSwiftSpacerMarker) != nil {
            gtk_widget_set_hexpand(widget, 0)
            gtk_widget_set_vexpand(widget, 1)
        }
        if gtk_widget_get_hexpand(widget) != 0 {
            needsHExpand = true
            gtk_widget_set_halign(widget, GTK_ALIGN_FILL)
        } else {
            gtk_widget_set_halign(widget, gtkAlign)
        }
        if gtk_widget_get_vexpand(widget) != 0 { needsVExpand = true }
        gtk_box_append(boxPointer(box), widget)
    }
    if needsHExpand { gtk_widget_set_hexpand(box, 1) }
    if needsVExpand { gtk_widget_set_vexpand(box, 1) }
    // SwiftUI's split (#131), as in the HStack. A GtkBox has one spacing,
    // so default spacing, a gap per pair of neighbors, always takes the
    // stack layout; it reads the neighbors at layout time, so children
    // that change in place are followed.
    if spacing == nil || gtkStackNeedsSpaceDistribution(children, horizontal: false) {
        gtkInstallStackSpaceLayout(box, horizontal: false, spacing: spacing)
    }
    return opaqueFromWidget(box)
}

extension HStack: GTKRendersChildrenUntracked, GTKRenderable, GTKDescribable {
    public func gtkDescribeNode() -> GTK4DescriptorNode {
        let childDescs = gtkDescribeStackChildren(content)
        return GTK4DescriptorNode(
            kind: .hStack, typeName: "HStack",
            props: .hStack(GTK4HStackDescriptor(
                spacing: resolveStackSpacing(spacing),
                alignment: gtkVerticalAlignmentDescriptor(alignment))),
            children: childDescs)
    }

    public func gtkCreateWidget() -> OpaquePointer {
        let effectiveSpacing = resolveStackSpacing(spacing)
        let children = gtkRenderChildren(content).map(widgetFromOpaque)
        if gtkCanUseSharedHStackLayout(children) {
            return gtkRenderSharedHStack(children, spacing: effectiveSpacing, alignment: alignment)
        }

        return gtkRenderFallbackHStack(children, spacing: effectiveSpacing, alignment: alignment)
    }
}

private func gtkCanUseSharedHStackLayout(_ children: [UnsafeMutablePointer<GtkWidget>]) -> Bool {
    for widget in children {
        let gobject = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
        if g_object_get_data(gobject, gtkSwiftSpacerMarker) != nil {
            return false
        }
        if gtk_widget_get_hexpand(widget) != 0 || gtk_widget_get_vexpand(widget) != 0 {
            return false
        }
    }
    return true
}

private func gtkRenderSharedHStack(
    _ children: [UnsafeMutablePointer<GtkWidget>],
    spacing: Int,
    alignment: VerticalAlignment
) -> OpaquePointer {
    for widget in children {
        gtk_widget_set_halign(widget, GTK_ALIGN_START)
        gtk_widget_set_valign(widget, GTK_ALIGN_START)
    }
    let wrapper = gtkComputedLayoutContainer(children, childWidths: { children, width in
        let gaps = max(0, children.count - 1) * spacing
        return gtkStackShares(width - gaps, children.map {
            GTKStackShare(min: $0.min, max: $0.natural, priority: gtkLayoutPriority($0.widget))
        })
    }) { sizes in
        let layout = computeHStackLayout(
            childSizes: sizes, spacing: Double(spacing), alignment: alignment)
        return (layout.containerSize, layout.childPlacements)
    }
    gtkMarkSpacingEdge(wrapper, .hStack)
    return opaqueFromWidget(wrapper)
}

private func gtkRenderFallbackHStack(
    _ children: [UnsafeMutablePointer<GtkWidget>],
    spacing: Int,
    alignment: VerticalAlignment
) -> OpaquePointer {
    let box = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, gint(spacing))!
    gtkMarkSpacingEdge(box, .hStack)
    var needsHExpand = false
    var needsVExpand = false
    let gtkAlign: GtkAlign
    switch alignment {
    case .top:    gtkAlign = GTK_ALIGN_START
    case .center: gtkAlign = GTK_ALIGN_CENTER
    case .bottom: gtkAlign = GTK_ALIGN_END
    }

    for widget in children {
        let gobject = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
        if g_object_get_data(gobject, gtkSwiftSpacerMarker) != nil {
            // Expands, so the stack does; its length comes from the stack
            // space layout installed below.
            gtk_widget_set_hexpand(widget, 1)
            gtk_widget_set_vexpand(widget, 0)
        }
        if g_object_get_data(gobject, gtkSwiftDividerMarker) != nil {
            gtk_swift_orientable_set_orientation(widget, GTK_ORIENTATION_VERTICAL)
            gtk_widget_set_hexpand(widget, 0)
            gtk_widget_set_vexpand(widget, 1)
        }
        if gtk_widget_get_hexpand(widget) != 0 { needsHExpand = true }
        if gtk_widget_get_vexpand(widget) != 0 {
            needsVExpand = true
            gtk_widget_set_valign(widget, GTK_ALIGN_FILL)
        } else {
            gtk_widget_set_valign(widget, gtkAlign)
        }
        gtk_box_append(boxPointer(box), widget)
    }
    if needsHExpand { gtk_widget_set_hexpand(box, 1) }
    if needsVExpand { gtk_widget_set_vexpand(box, 1) }

    // SwiftUI's split (#131): a Spacer keeps its minLength until the other
    // flexible children are served, and there's no spacing beside it. Texts
    // and flexible children share a row that is too narrow for them.
    gtkInstallStackSpaceLayout(box, horizontal: true, spacing: spacing)

    return opaqueFromWidget(box)
}

extension ZStack: GTKRendersChildrenUntracked, GTKRenderable, GTKDescribable {
    public func gtkDescribeNode() -> GTK4DescriptorNode {
        let childDescs = gtkDescribeStackChildren(content)
        return GTK4DescriptorNode(
            kind: .zStack, typeName: "ZStack",
            props: .zStack(GTK4ZStackDescriptor(
                alignment: gtkAlignmentDescriptor(alignment))),
            children: childDescs)
    }

    public func gtkCreateWidget() -> OpaquePointer {
        let children = gtkRenderChildren(content).map(widgetFromOpaque)
        if gtkCanUseSharedZStackLayout(children) {
            return gtkRenderSharedZStack(children, alignment: alignment)
        }

        return gtkRenderFallbackZStack(children, alignment: alignment)
    }
}

private func gtkCanUseSharedZStackLayout(_ children: [UnsafeMutablePointer<GtkWidget>]) -> Bool {
    for widget in children {
        let gobject = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
        if g_object_get_data(gobject, gtkSwiftSpacerMarker) != nil {
            return false
        }
        if gtk_widget_get_hexpand(widget) != 0 || gtk_widget_get_vexpand(widget) != 0 {
            return false
        }
    }
    return true
}

private func gtkRenderSharedZStack(
    _ children: [UnsafeMutablePointer<GtkWidget>],
    alignment: Alignment
) -> OpaquePointer {
    for widget in children {
        gtk_widget_set_halign(widget, GTK_ALIGN_START)
        gtk_widget_set_valign(widget, GTK_ALIGN_START)
    }
    let wrapper = gtkComputedLayoutContainer(children) { sizes in
        let layout = computeZStackLayout(childSizes: sizes, alignment: alignment)
        return (layout.containerSize, layout.childPlacements)
    }
    return opaqueFromWidget(wrapper)
}

private func gtkRenderFallbackZStack(
    _ children: [UnsafeMutablePointer<GtkWidget>],
    alignment: Alignment
) -> OpaquePointer {
    let overlay = gtk_overlay_new()!
    let (hAlign, vAlign) = gtkAlignFromAlignment(alignment)
    var first = true
    for widget in children {
        if first {
            gtk_overlay_set_child(OpaquePointer(overlay), widget)
            // Propagate first child's expand to the overlay
            if gtk_widget_get_hexpand(widget) != 0 {
                gtk_widget_set_hexpand(overlay, 1)
            }
            if gtk_widget_get_vexpand(widget) != 0 {
                gtk_widget_set_vexpand(overlay, 1)
            }
            first = false
        } else {
            // Align non-expanding overlays according to the ZStack alignment.
            if gtk_widget_get_hexpand(widget) == 0 {
                gtk_widget_set_halign(widget, hAlign)
            }
            if gtk_widget_get_vexpand(widget) == 0 {
                gtk_widget_set_valign(widget, vAlign)
            }
            gtk_overlay_add_overlay(OpaquePointer(overlay), widget)
        }
    }
    return opaqueFromWidget(overlay)
}

extension Group: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        // Transparent to layout — see gtkAppendChildrenPropagatingExpand.
        let box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
        gtkMarkSpacingEdge(box, .vStack)
        gtkAppendChildrenPropagatingExpand(
            to: box,
            widgets: gtkRenderChildren(content).map(widgetFromOpaque)
        )
        return opaqueFromWidget(box)
    }
}

extension ForEach: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        // On its own (in a container its rows are the container's): its rows
        // in a box transparent to layout. See GTK4ForEachFillTests.
        gtkRenderChildrenInVerticalBox(self)
    }
}

extension AnyView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        gtkRenderAnyView(wrapped)
    }
}

extension _ConditionalView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        switch self {
        case .trueContent(let view):
            return withViewPathComponent(.branch(0)) { gtkRenderView(view) }
        case .falseContent(let view):
            return withViewPathComponent(.branch(1)) { gtkRenderView(view) }
        }
    }
}

extension Optional: GTKRendersChildrenUntracked, GTKRenderable where Wrapped: View {
    public func gtkCreateWidget() -> OpaquePointer {
        switch self {
        case .some(let view):
            return withViewPathComponent(.branch(0)) { gtkRenderView(view) }
        case .none: return opaqueFromWidget(gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!)
        }
    }
}

// MARK: - Modifier GTK extensions

extension PaddedView: GTKRendersChildrenUntracked, GTKRenderable, GTKDescribable {
    public func gtkDescribeNode() -> GTK4DescriptorNode {
        GTK4DescriptorNode(
            kind: .padding, typeName: "PaddedView",
            props: .padding(GTK4PaddingDescriptor(
                top: top, bottom: bottom, leading: leading, trailing: trailing)),
            children: [gtkDescribeView(content)])
    }

    public func gtkCreateWidget() -> OpaquePointer {
        let child = widgetFromOpaque(gtkRenderView(content))
        let wrapper = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
        // Use GTK widget margins (not CSS padding) for the spacing. CSS
        // padding-X in GTK4 interacts poorly with hexpand-distributed
        // GtkBox allocations: children that inherit expand through a
        // CSS-padded wrapper end up shrunk by the padding amount during
        // natural-size distribution, producing an unfilled gap in HStacks
        // like the LayoutStress dashboard cards. Margins on the inner
        // child are respected by measurement and don't hit that path.
        gtk_widget_set_margin_top(child, gint(top))
        gtk_widget_set_margin_bottom(child, gint(bottom))
        gtk_widget_set_margin_start(child, gint(leading))
        gtk_widget_set_margin_end(child, gint(trailing))
        if gtk_widget_get_hexpand(child) != 0 { gtk_widget_set_hexpand(wrapper, 1) }
        if gtk_widget_get_vexpand(child) != 0 { gtk_widget_set_vexpand(wrapper, 1) }
        gtkMarkHostedNodeKind(wrapper, kind: .padding)
        gtkMarkLayoutTraitsPassthrough(wrapper)
        gtk_box_append(boxPointer(wrapper), child)
        return opaqueFromWidget(wrapper)
    }
}


/// GObject data marker: this widget carries a SwiftOpenUI-attached gesture
/// controller and must stay reachable by picking. Set by the gesture
/// modifiers via `gtkMarkInteractive`; consulted by the frame wrappers'
/// interactive-subtree scan. (Raw controller COUNTS are useless as a
/// signal — even a plain GtkLabel ships one internal controller.)
let gtkSwiftInteractiveMarker = "gtk-swift-interactive"

/// Mark a widget as an input target: pickable, and visible to the
/// interactive-subtree scan of enclosing layout wrappers.
func gtkMarkInteractive(_ widget: UnsafeMutablePointer<GtkWidget>) {
    gtk_widget_set_can_target(widget, 1)
    let gobject = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
    g_object_set_data(gobject, gtkSwiftInteractiveMarker, UnsafeMutableRawPointer(bitPattern: 1))
}

/// True if the subtree rooted at `widget` contains anything that receives
/// input: a focusable widget (Button, Entry, Scale, Switch, …), a widget
/// our gesture modifiers marked interactive, or a scrolled window (its
/// scroll/zoom controllers are not focusable but very much interactive).
private func gtkSubtreeContainsInteractive(_ widget: UnsafeMutablePointer<GtkWidget>) -> Bool {
    if gtk_widget_get_focusable(widget) != 0 { return true }
    let gobject = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
    if g_object_get_data(gobject, gtkSwiftInteractiveMarker) != nil { return true }
    if String(cString: g_type_name(gtk_swift_get_widget_type(widget))) == "GtkScrolledWindow" {
        return true
    }
    var child = gtk_widget_get_first_child(widget)
    while let c = child {
        if gtkSubtreeContainsInteractive(c) { return true }
        child = gtk_widget_get_next_sibling(c)
    }
    return false
}

/// Mark a pure-layout container (frame wrapper / alignment spacer) as
/// hit-transparent. SwiftUI parity: a frame's empty region does not hit-test
/// (the classic `.contentShape(Rectangle())` gotcha) — but a GtkBox targets
/// pointer events across its whole allocation by default, so a
/// `.frame(maxWidth:.infinity)` overlay layer swallows clicks/scrolls/gestures
/// meant for widgets beneath it (e.g. a paging chevron layered over a scroll
/// view blocked the scroll view's zoom/pan controllers entirely).
///
/// IMPORTANT: `can_target = false` prunes the ENTIRE subtree from GTK
/// picking, children included (empirically verified with gtk_widget_pick —
/// a Button inside a pruned box is pointer-dead). So the wrapper is only
/// made transparent when its subtree contains nothing interactive.
/// Documented deviation when it does: the wrapper's whole allocation then
/// hit-tests like a plain GtkBox (a superset of SwiftUI semantics, same
/// class of deviation as the gesture-modifier re-enable in TapGestureView).
/// Exact SwiftUI semantics (self-transparent, children pickable) needs a
/// custom widget class overriding GtkWidget.contains() — tracked follow-up.
///
/// `content` is passed explicitly because both call sites mark the wrapper
/// BEFORE appending the child, so scanning the wrapper itself would always
/// see an empty box (the bug the pick-based tests exist to catch).
private func gtkMarkLayoutTransparent(
    _ widget: UnsafeMutablePointer<GtkWidget>,
    content: UnsafeMutablePointer<GtkWidget>
) {
    if gtkSubtreeContainsInteractive(content) { return }
    gtk_widget_set_can_target(widget, 0)
}

extension FrameView: GTKRendersChildrenUntracked, GTKRenderable, GTKDescribable {
    public func gtkDescribeNode() -> GTK4DescriptorNode {
        GTK4DescriptorNode(
            kind: .frame, typeName: "FrameView",
            props: .frame(GTK4FrameDescriptor(
                width: width, height: height,
                minWidth: minWidth, minHeight: minHeight,
                maxWidth: maxWidth, maxHeight: maxHeight,
                alignment: gtkAlignmentDescriptor(alignment))),
            children: [gtkDescribeView(content)])
    }

    public func gtkCreateWidget() -> OpaquePointer {
        let child = widgetFromOpaque(gtkRenderView(content))
        gtkFitText(of: child, to: height ?? maxHeight)
        let widget = gtkFrameWidget(around: child)
        // A frame sets its own size, so only the content's priority passes
        // through it to a stack (#142).
        if widgetFromOpaque(widget) != child {
            gtkMarkLayoutTraitsPassthrough(widgetFromOpaque(widget), .priority)
            // And the content's edge, for default stack spacing.
            gtkMarkSpacingEdge(widgetFromOpaque(widget), .passthrough)
        }
        return widget
    }

    private func gtkFrameWidget(around child: UnsafeMutablePointer<GtkWidget>) -> OpaquePointer {
        let childExpH = gtk_widget_get_hexpand(child) != 0
        let childExpV = gtk_widget_get_vexpand(child) != 0

        // Detect when the frame constrains one axis but the child wants to
        // expand on the unconstrained axis.  The general-case wrapper places
        // its child by the frame's own size, so it can't pass on extra space
        // the parent allocates.  Use a plain GtkBox wrapper
        // in these cases so GTK's expand/fill system handles the flexible axis.
        let heightFree = height == nil && minHeight == nil && maxHeight == nil
        let widthFree  = width == nil && minWidth == nil && (maxWidth == nil || maxWidth == .infinity)
        let widthMayGrowWithParent = width == nil
            && (
                (maxWidth != nil && maxWidth == .infinity)
                || (maxWidth == nil && childExpH)
            )
        let heightMayGrowWithParent = height == nil
            && (
                (maxHeight != nil && maxHeight == .infinity)
                || (maxHeight == nil && childExpV)
            )

        // A finite maxWidth/maxHeight around expanding content, with nothing
        // else set: flexible up to the cap, as in SwiftUI (#131).
        let capsWidth = width == nil && minWidth == nil && childExpH
            && maxWidth.map { $0.isFinite } == true
        let capsHeight = height == nil && minHeight == nil && childExpV
            && maxHeight.map { $0.isFinite } == true
        let widthUnset = width == nil && minWidth == nil && maxWidth == nil
        let heightUnset = height == nil && minHeight == nil && maxHeight == nil
        if (capsWidth || capsHeight) && (capsWidth || widthUnset) && (capsHeight || heightUnset) {
            return opaqueFromWidget(gtkCappedFlexibleFrame(
                child: child,
                maxWidth: capsWidth ? maxWidth.map { Int(gtkPixelSize($0)) } : nil,
                maxHeight: capsHeight ? maxHeight.map { Int(gtkPixelSize($0)) } : nil,
                alignment: alignment))
        }

        if widthMayGrowWithParent || heightMayGrowWithParent {
            return gtkFrameParentFlexibleAxes(
                child: child,
                childExpH: childExpH,
                childExpV: childExpV
            )
        }

        if !widthFree && heightFree && childExpV {
            // Width-constrained, height-flexible, child expands vertically.
            // Example: Color.blue.frame(width: 120) inside an HStack.
            return gtkFrameFlexibleAxis(child: child, childExpH: childExpH,
                                        constrainedWidth: true)
        }
        if widthFree && !heightFree && childExpH {
            // Height-constrained, width-flexible, child expands horizontally.
            return gtkFrameFlexibleAxis(child: child, childExpH: childExpH,
                                        constrainedWidth: false)
        }

        // General case: place the child by the frame's alignment. A child
        // larger than the frame keeps at least its minimum size in a slot of
        // the frame's size, and is clipped; whether it is, is decided on
        // every allocation (see gtkScheduleFrameSlotChange).
        // Expanding children should fill the slot; non-expanding ones
        // are positioned by the frame's placement. The slot fills the size it
        // is allocated, which is the placement's.
        gtk_widget_set_halign(child, childExpH ? GTK_ALIGN_FILL : GTK_ALIGN_START)
        gtk_widget_set_valign(child, childExpV ? GTK_ALIGN_FILL : GTK_ALIGN_START)
        let place: ([ViewSize]) -> GTKComputedPlacement = { [width, height, minWidth, minHeight,
                                                             maxWidth, maxHeight, alignment] sizes in
            let layout = computeFrameLayout(
                childNaturalSize: sizes[0],
                width: width, height: height,
                minWidth: minWidth, minHeight: minHeight,
                maxWidth: maxWidth, maxHeight: maxHeight,
                alignment: alignment,
                expandsToFillWidth: childExpH, expandsToFillHeight: childExpV)
            return (layout.containerSize, [layout.childPlacement])
        }
        // The width the frame offers its content, when it is itself given
        // `offered`; text takes more lines in a narrower frame.
        let contentWidths: ([GTKComputedChild], Int) -> [Int] = { [width, minWidth, maxWidth] children, offered in
            var limit = width.map { Int(gtkPixelSize($0)) } ?? offered
            if width == nil, let maxWidth, maxWidth.isFinite { limit = min(limit, Int(gtkPixelSize(maxWidth))) }
            if width == nil, let minWidth { limit = max(limit, Int(gtkPixelSize(minWidth))) }
            return children.map { max($0.min, min($0.natural, limit)) }
        }
        let naturalSize = gtkComputedChildSizes(
            [GTKComputedChild(child)], width: nil, childWidths: contentWidths, limitsNaturalWidth: true)
        let initial = place(naturalSize)
        let clipSize = [gtkPixelSize(initial.placements[0].size.width),
                        gtkPixelSize(initial.placements[0].size.height)]
        let clips = zip(clipSize, [gtkPixelSize(naturalSize[0].width),
                                   gtkPixelSize(naturalSize[0].height)]).contains { $0 < $1 }
        let slot: UnsafeMutablePointer<GtkWidget>
        if clips {
            slot = gtk_swift_clip_window_new(child, clipSize[0], clipSize[1])
            gtkMarkClipWindowSpacingEdge(slot, content: child)
        } else {
            slot = gtkFrameSlot()
            gtk_box_append(boxPointer(slot), child)
        }
        let wrapper = gtkComputedLayoutContainer(
            [slot], pixelSize: gtkPixelSize, frameContent: child,
            clipSize: clips ? clipSize : nil, childWidths: contentWidths, place: place)
        if clips {
            gtk_widget_set_overflow(wrapper, GTK_OVERFLOW_HIDDEN)
        }

        if width != nil {
            gtk_widget_set_hexpand(wrapper, 0)
        }
        if height != nil {
            gtk_widget_set_vexpand(wrapper, 0)
        }
        if let xw = maxWidth, xw == .infinity {
            gtk_widget_set_hexpand(wrapper, 1)
        }
        if let xh = maxHeight, xh == .infinity {
            gtk_widget_set_vexpand(wrapper, 1)
        }
        // Propagate child expand flags to wrapper when the frame doesn't
        // constrain that axis.  Without this, a Spacer inside an HStack
        // inside .frame(height:) loses its horizontal expansion.
        if width == nil && maxWidth == nil && gtk_widget_get_hexpand(child) != 0 {
            gtk_widget_set_hexpand(wrapper, 1)
        }
        if height == nil && maxHeight == nil && gtk_widget_get_vexpand(child) != 0 {
            gtk_widget_set_vexpand(wrapper, 1)
        }
        return opaqueFromWidget(wrapper)
    }

    /// Build a frame wrapper for cases where the parent may later allocate
    /// extra space on one or both axes (`maxWidth/maxHeight == .infinity`),
    /// but the child itself does not expand on that axis. The general-case
    /// wrapper places its child by the frame's own size, so it cannot
    /// realign the child when the wrapper grows. A GtkBox-based wrapper keeps the
    /// child aligned inside the live parent allocation.
    private func gtkFrameParentFlexibleAxes(
        child: UnsafeMutablePointer<GtkWidget>,
        childExpH: Bool,
        childExpV: Bool
    ) -> OpaquePointer {
        let child = gtkLimitingWidth(of: child, to: width ?? maxWidth)
        let wrapper = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
        gtkMarkLayoutTransparent(wrapper, content: child)

        let widthMayGrowWithParent = width == nil
            && (
                (maxWidth != nil && maxWidth == .infinity)
                || (maxWidth == nil && childExpH)
            )
        let heightMayGrowWithParent = height == nil
            && (
                (maxHeight != nil && maxHeight == .infinity)
                || (maxHeight == nil && childExpV)
            )

        // Only the size the frame itself sets is requested: its layout for
        // an empty child. The box measures the child, and a request that
        // included it would keep the child's old size after it changes (#62).
        let frameOnly = computeFrameLayout(
            childNaturalSize: ViewSize(width: 0, height: 0),
            width: width, height: height,
            minWidth: minWidth, minHeight: minHeight,
            maxWidth: maxWidth, maxHeight: maxHeight,
            alignment: alignment,
            expandsToFillWidth: false, expandsToFillHeight: false
        ).containerSize
        let requestWidth = widthMayGrowWithParent || frameOnly.width <= 0
            ? -1 : gtkPixelSize(frameOnly.width)
        let requestHeight = heightMayGrowWithParent || frameOnly.height <= 0
            ? -1 : gtkPixelSize(frameOnly.height)
        gtk_widget_set_size_request(wrapper, requestWidth, requestHeight)
        if widthMayGrowWithParent {
            gtk_widget_set_hexpand(wrapper, 1)
        } else {
            // Prevent flexible children such as Color from making an
            // explicitly width-constrained frame participate as flexible
            // space in a parent HStack.
            gtk_widget_set_hexpand(wrapper, 0)
        }
        if heightMayGrowWithParent {
            gtk_widget_set_vexpand(wrapper, 1)
        } else {
            // Explicit 0: alignment spacers inside the wrapper have
            // vexpand=1 for internal vertical centering. Without an
            // explicit value, GTK auto-computes vexpand from children
            // and inherits the spacers' expansion — leaking vexpand
            // to the parent container.
            gtk_widget_set_vexpand(wrapper, 0)
        }

        // A `.lineLimit(1)` (ellipsizing) label wrapped in
        // `.frame(maxWidth: .infinity)` should fill its allocation and
        // ellipsize within it — SwiftUI semantics. By default a bare
        // GtkLabel has hexpand=0, so it neither fills nor ellipsizes: it
        // sits at its full natural width. Inside a width-limited zone that
        // overflows/clips, and inside a `maxWidth:.infinity` HStack it
        // inflates that zone's natural width, so two sibling zones (each
        // `.frame(maxWidth:.infinity)`) end up unequal. Treat such a label
        // as horizontally-filling so it fills and ellipsizes instead.
        let childFillsWidthAsLabel = widthMayGrowWithParent
            && gtk_swift_is_label(child) != 0
            && gtk_label_get_ellipsize(OpaquePointer(child)) != PANGO_ELLIPSIZE_NONE

        let horizontalAlign: GtkAlign
        if childExpH || childFillsWidthAsLabel {
            horizontalAlign = GTK_ALIGN_FILL
            gtk_widget_set_hexpand(child, 1)
            if childFillsWidthAsLabel {
                // The label now spans the whole frame, so the frame's
                // alignment has to move into the label's own xalign —
                // otherwise Text's default xalign 0 left-aligns it where
                // SwiftUI would place the single line per `alignment`
                // (`.center` by default).
                let xalign: Float
                switch alignment {
                case .topLeading, .leading, .bottomLeading:
                    xalign = 0
                case .top, .center, .bottom:
                    xalign = 0.5
                case .topTrailing, .trailing, .bottomTrailing:
                    xalign = 1
                }
                gtk_swift_label_set_xalign(child, xalign)
            }
        } else {
            switch alignment {
            case .topLeading, .leading, .bottomLeading:
                horizontalAlign = GTK_ALIGN_START
            case .top, .center, .bottom:
                horizontalAlign = GTK_ALIGN_CENTER
            case .topTrailing, .trailing, .bottomTrailing:
                horizontalAlign = GTK_ALIGN_END
            }
        }
        gtk_widget_set_halign(child, horizontalAlign)

        if childExpV {
            gtk_widget_set_valign(child, GTK_ALIGN_FILL)
            gtk_widget_set_vexpand(child, 1)
            gtk_box_append(boxPointer(wrapper), child)
            return opaqueFromWidget(wrapper)
        }

        if heightMayGrowWithParent {
            switch alignment {
            case .topLeading, .top, .topTrailing:
                gtk_box_append(boxPointer(wrapper), child)
            case .leading, .center, .trailing:
                let topSpacer = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
                let bottomSpacer = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
                gtkMarkLayoutHelper(topSpacer)
                gtkMarkLayoutHelper(bottomSpacer)
                gtk_widget_set_vexpand(topSpacer, 1)
                gtk_widget_set_vexpand(bottomSpacer, 1)
                gtk_box_append(boxPointer(wrapper), topSpacer)
                gtk_box_append(boxPointer(wrapper), child)
                gtk_box_append(boxPointer(wrapper), bottomSpacer)
            case .bottomLeading, .bottom, .bottomTrailing:
                let topSpacer = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
                gtkMarkLayoutHelper(topSpacer)
                gtk_widget_set_vexpand(topSpacer, 1)
                gtk_box_append(boxPointer(wrapper), topSpacer)
                gtk_box_append(boxPointer(wrapper), child)
            }
        } else {
            // Height is fixed (minHeight / height pinned the wrapper at
            // `layout.containerSize.height`), but the child's natural
            // height may be smaller. GtkBox packs children from the
            // start of its packing axis and doesn't honor `valign` on
            // children along that axis, so just appending leaves the
            // child visually top-aligned even if the wrapper has
            // plenty of extra height. Insert vexpand spacers to split
            // the extra space according to the frame's alignment
            // intent — matching SwiftUI's default of centering when
            // the frame is larger than content.
            switch alignment {
            case .topLeading, .top, .topTrailing:
                gtk_box_append(boxPointer(wrapper), child)
            case .leading, .center, .trailing:
                let topSpacer = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
                let bottomSpacer = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
                gtkMarkLayoutHelper(topSpacer)
                gtkMarkLayoutHelper(bottomSpacer)
                gtk_widget_set_vexpand(topSpacer, 1)
                gtk_widget_set_vexpand(bottomSpacer, 1)
                gtk_box_append(boxPointer(wrapper), topSpacer)
                gtk_box_append(boxPointer(wrapper), child)
                gtk_box_append(boxPointer(wrapper), bottomSpacer)
            case .bottomLeading, .bottom, .bottomTrailing:
                let topSpacer = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
                gtkMarkLayoutHelper(topSpacer)
                gtk_widget_set_vexpand(topSpacer, 1)
                gtk_box_append(boxPointer(wrapper), topSpacer)
                gtk_box_append(boxPointer(wrapper), child)
            }
        }

        return opaqueFromWidget(wrapper)
    }

    /// Build a frame wrapper using GtkBox instead of the general-case wrapper,
    /// for frames that constrain one axis while the child expands on the
    /// other. That wrapper doesn't pass on the parent's allocation, so we let GTK's
    /// expand/fill system handle the flexible axis naturally.
    private func gtkFrameFlexibleAxis(
        child: UnsafeMutablePointer<GtkWidget>,
        childExpH: Bool,
        constrainedWidth: Bool
    ) -> OpaquePointer {
        let child = constrainedWidth ? gtkLimitingWidth(of: child, to: width ?? maxWidth) : child
        let naturalSize = gtkMeasureWidgetNaturalSize(child)
        let layout = computeFrameLayout(
            childNaturalSize: naturalSize,
            width: width,
            height: height,
            minWidth: minWidth,
            minHeight: minHeight,
            maxWidth: maxWidth,
            maxHeight: maxHeight,
            alignment: alignment,
            expandsToFillWidth: childExpH,
            expandsToFillHeight: gtk_widget_get_vexpand(child) != 0
        )

        // Use GtkBox as wrapper — child fills the flexible axis via expand.
        let orientation = constrainedWidth ? GTK_ORIENTATION_VERTICAL : GTK_ORIENTATION_HORIZONTAL
        let wrapper = gtk_box_new(orientation, 0)!
        gtkMarkLayoutTransparent(wrapper, content: child)

        if constrainedWidth {
            // Width constrained, height flexible
            // No more than the frame's own: under a maxWidth text can be narrower.
            gtk_widget_set_size_request(wrapper, (width ?? minWidth).map { gtkPixelSize($0) } ?? -1, -1)
            let hexp: gint = (maxWidth != nil && maxWidth == .infinity) ? 1 : 0
            gtk_widget_set_hexpand(wrapper, hexp)
            gtk_widget_set_vexpand(wrapper, 1)
        } else {
            // Height constrained, width flexible
            gtk_widget_set_size_request(wrapper, -1, gtkPixelSize(layout.containerSize.height))
            let vexp: gint = (maxHeight != nil && maxHeight == .infinity) ? 1 : 0
            gtk_widget_set_hexpand(wrapper, 1)
            gtk_widget_set_vexpand(wrapper, vexp)
        }

        gtk_widget_set_halign(child, GTK_ALIGN_FILL)
        gtk_widget_set_valign(child, GTK_ALIGN_FILL)
        gtk_box_append(boxPointer(wrapper), child)

        return opaqueFromWidget(wrapper)
    }
}

// MARK: - Computed layout container
//
// HStack, ZStack and frames place their children with the shared layout
// functions. The placement is recomputed whenever GTK measures or allocates
// the container, so it follows a child whose size changes in place (#62).
// It reproduces GtkFixed, which these containers used before: fractional
// origins. A child gets the size it is placed with: its natural size, or in a
// container narrower than that, the width `childWidths` gives it and the height
// it needs for it.

typealias GTKComputedPlacement = (container: ViewSize, placements: [LayoutPlacement])

/// A child of a computed layout container, and how wide it can be.
struct GTKComputedChild {
    let widget: UnsafeMutablePointer<GtkWidget>
    let min: Int
    let natural: Int

    init(_ widget: UnsafeMutablePointer<GtkWidget>) {
        var minimum: gint = 0, natural: gint = 0
        gtk_widget_measure(widget, GTK_ORIENTATION_HORIZONTAL, -1, &minimum, &natural, nil, nil)
        self.widget = widget
        self.min = Int(minimum)
        self.natural = Int(max(minimum, natural))
    }

    /// The widget's height when it is `width` wide.
    func height(forWidth width: Int) -> Int {
        var minimum: gint = 0, height: gint = 0
        // Not -1 for its natural width: a GtkGrid gives the height for its
        // least width then, with every text in it a column of letters.
        gtk_widget_measure(widget, GTK_ORIENTATION_VERTICAL, gint(width), &minimum, &height, nil, nil)
        return Int(max(minimum, height))
    }
}

/// The sizes of `children` in a container `width` wide, or as wide as it
/// likes. `limitsNaturalWidth` when the container (a frame) limits their
/// width even then.
private func gtkComputedChildSizes(
    _ children: [GTKComputedChild], width: Int?,
    childWidths: ([GTKComputedChild], Int) -> [Int],
    limitsNaturalWidth: Bool
) -> [ViewSize] {
    let widths = width == nil && !limitsNaturalWidth
        ? children.map(\.natural) : childWidths(children, width ?? Int(gint.max))
    return zip(children, widths).map {
        ViewSize(width: Double($1), height: Double($0.height(forWidth: $1)))
    }
}

/// Each child's width where they are all offered the container's (a ZStack).
private func gtkOfferedWidths(_ children: [GTKComputedChild], _ width: Int) -> [Int] {
    children.map { max($0.min, min($0.natural, width)) }
}

private final class GTKComputedLayoutContext {
    let place: ([ViewSize]) -> GTKComputedPlacement
    /// The children's widths in a container of a width.
    let childWidths: ([GTKComputedChild], Int) -> [Int]
    let pixelSize: (Double) -> gint
    /// A frame's content. The frame's one child is a slot holding it, which
    /// is allocated at least at its placement's size, not only at its
    /// minimum. Content larger than the placement is clipped.
    let frameContent: UnsafeMutablePointer<GtkWidget>?
    /// The size a frame's slot clips its content to; nil while it doesn't.
    var clipSize: [gint]?
    var slotChangePending = false
    init(place: @escaping ([ViewSize]) -> GTKComputedPlacement,
         childWidths: @escaping ([GTKComputedChild], Int) -> [Int],
         pixelSize: @escaping (Double) -> gint,
         frameContent: UnsafeMutablePointer<GtkWidget>?,
         clipSize: [gint]?) {
        self.place = place
        self.childWidths = childWidths
        self.pixelSize = pixelSize
        self.frameContent = frameContent
        self.clipSize = clipSize
    }

    /// The clip size a frame needs for `sizes` and `result`; nil if none.
    func neededClipSize(_ sizes: [ViewSize], _ result: GTKComputedPlacement) -> [gint]? {
        guard let size = sizes.first, let placement = result.placements.first else { return nil }
        let placed = [pixelSize(placement.size.width), pixelSize(placement.size.height)]
        let natural = [pixelSize(size.width), pixelSize(size.height)]
        return zip(placed, natural).contains { $0 < $1 } ? placed : nil
    }
}

private let gtkComputedLayoutContextKey = "swiftopenui-computed-layout"

/// A container for `children` laid out by `place`, which gets each child's
/// size, in order: its natural size where it fits, else the width
/// `childWidths` gives it and the height it needs for that. A `wrapper` passed
/// in already has the children.
private func gtkComputedLayoutContainer(
    _ children: [UnsafeMutablePointer<GtkWidget>],
    in wrapper: UnsafeMutablePointer<GtkWidget>? = nil,
    pixelSize: @escaping (Double) -> gint = { gint($0) },
    frameContent: UnsafeMutablePointer<GtkWidget>? = nil,
    clipSize: [gint]? = nil,
    childWidths: @escaping ([GTKComputedChild], Int) -> [Int] = gtkOfferedWidths,
    place: @escaping ([ViewSize]) -> GTKComputedPlacement
) -> UnsafeMutablePointer<GtkWidget> {
    let wrapper = wrapper ?? {
        let box = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)!
        for child in children { gtk_box_append(boxPointer(box), child) }
        return box
    }()
    let context = GTKComputedLayoutContext(
        place: place, childWidths: childWidths, pixelSize: pixelSize,
        frameContent: frameContent, clipSize: clipSize)
    let gobject = UnsafeMutableRawPointer(wrapper).assumingMemoryBound(to: GObject.self)
    g_object_set_data_full(gobject, gtkComputedLayoutContextKey,
                           Unmanaged.passRetained(context).toOpaque()) { data in
        Unmanaged<GTKComputedLayoutContext>.fromOpaque(data!).release()
    }
    let manager = gtk_swift_custom_layout_new(
        gtkChildrensRequestMode, gtkComputedLayoutMeasure, gtkComputedLayoutAllocate)!
    gtk_swift_widget_set_layout_manager(wrapper, manager)
    return wrapper
}

/// The height depends on the width if a child's does (text that wraps).
let gtkChildrensRequestMode: @convention(c) (
    UnsafeMutablePointer<GtkWidget>?
) -> GtkSizeRequestMode = { widget in
    var child = widget.flatMap(gtk_widget_get_first_child)
    while let current = child {
        if gtk_widget_should_layout(current) != 0,
           gtk_widget_get_request_mode(current) != GTK_SIZE_REQUEST_CONSTANT_SIZE {
            return GTK_SIZE_REQUEST_HEIGHT_FOR_WIDTH
        }
        child = gtk_widget_get_next_sibling(current)
    }
    return GTK_SIZE_REQUEST_CONSTANT_SIZE
}

/// A frame's slot: it can be allocated any size, and gives its child at least
/// the child's minimum size.
private func gtkFrameSlot() -> UnsafeMutablePointer<GtkWidget> {
    let slot = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
    let manager = gtk_swift_custom_layout_new(
        gtkChildrensRequestMode, gtkFrameSlotMeasure, gtkFrameSlotAllocate)!
    gtk_swift_widget_set_layout_manager(slot, manager)
    gtkMarkSpacingEdge(slot, .passthrough)
    return slot
}

private let gtkFrameSlotMeasure: @convention(c) (
    UnsafeMutablePointer<GtkWidget>?, GtkOrientation, gint,
    UnsafeMutablePointer<gint>?, UnsafeMutablePointer<gint>?,
    UnsafeMutablePointer<gint>?, UnsafeMutablePointer<gint>?
) -> Void = { widget, orientation, forSize, minimum, natural, minimumBaseline, naturalBaseline in
    minimumBaseline?.pointee = -1
    naturalBaseline?.pointee = -1
    minimum?.pointee = 0
    natural?.pointee = 0
    guard let child = widget.flatMap(gtk_widget_get_first_child) else { return }
    var childMinimum: gint = 0, childNatural: gint = 0
    if orientation == GTK_ORIENTATION_VERTICAL, forSize >= 0 {
        natural?.pointee = gint(GTKComputedChild(child).height(forWidth: Int(gtkWidth(of: child, in: forSize))))
        return
    }
    gtk_widget_measure(child, orientation, -1, &childMinimum, &childNatural, nil, nil)
    natural?.pointee = max(childMinimum, childNatural)
}

/// `width`, or the least width `widget` can have if that is more.
private func gtkWidth(of widget: UnsafeMutablePointer<GtkWidget>, in width: gint) -> gint {
    var minimum: gint = 0
    gtk_widget_measure(widget, GTK_ORIENTATION_HORIZONTAL, -1, &minimum, nil, nil, nil)
    return max(width, minimum)
}

private let gtkFrameSlotAllocate: @convention(c) (
    UnsafeMutablePointer<GtkWidget>?, gint, gint, gint
) -> Void = { widget, width, height, _ in
    guard let child = widget.flatMap(gtk_widget_get_first_child) else { return }
    let childWidth = gtkWidth(of: child, in: width)
    var minimumHeight: gint = 0
    gtk_widget_measure(child, GTK_ORIENTATION_VERTICAL, childWidth, &minimumHeight, nil, nil, nil)
    gtk_swift_allocate_child(child, 0, 0, childWidth, max(height, minimumHeight), -1)
}

private func gtkComputedLayoutContext(_ widget: UnsafeMutablePointer<GtkWidget>) -> GTKComputedLayoutContext? {
    let gobject = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
    return g_object_get_data(gobject, gtkComputedLayoutContextKey)
        .map { Unmanaged<GTKComputedLayoutContext>.fromOpaque($0).takeUnretainedValue() }
}

private func gtkComputedLayoutChildren(
    _ widget: UnsafeMutablePointer<GtkWidget>
) -> [UnsafeMutablePointer<GtkWidget>] {
    var children: [UnsafeMutablePointer<GtkWidget>] = []
    var child = gtk_widget_get_first_child(widget)
    while let current = child {
        // As GtkFixed and GtkBox do: hidden children and popovers (a context
        // menu's, attached to the container) aren't laid out.
        if gtk_widget_should_layout(current) != 0 { children.append(current) }
        child = gtk_widget_get_next_sibling(current)
    }
    return children
}

/// The layout of `widget`'s children when it is `width` wide, or as wide as
/// it likes.
private func gtkComputedLayout(
    _ widget: UnsafeMutablePointer<GtkWidget>, width: Int?
) -> (context: GTKComputedLayoutContext, children: [UnsafeMutablePointer<GtkWidget>],
      sizes: [ViewSize], result: GTKComputedPlacement)? {
    guard let context = gtkComputedLayoutContext(widget) else { return nil }
    let children = gtkComputedLayoutChildren(widget)
    // A frame is laid out from its content, not from the slot, whose own size
    // is the clip size while it clips.
    let sizes = gtkComputedChildSizes(
        (context.frameContent.map { [$0] } ?? children).map(GTKComputedChild.init), width: width,
        childWidths: context.childWidths, limitsNaturalWidth: context.frameContent != nil)
    return (context, children, sizes, context.place(sizes))
}

private let gtkComputedLayoutMeasure: @convention(c) (
    UnsafeMutablePointer<GtkWidget>?, GtkOrientation, gint,
    UnsafeMutablePointer<gint>?, UnsafeMutablePointer<gint>?,
    UnsafeMutablePointer<gint>?, UnsafeMutablePointer<gint>?
) -> Void = { widget, orientation, forSize, minimum, natural, minimumBaseline, naturalBaseline in
    minimumBaseline?.pointee = -1
    naturalBaseline?.pointee = -1
    guard let widget else { return }
    if orientation == GTK_ORIENTATION_HORIZONTAL {
        // From each child's least width, up to where all have the width they like.
        guard let context = gtkComputedLayoutContext(widget) else { return }
        let children = (context.frameContent.map { [$0] } ?? gtkComputedLayoutChildren(widget)).map(GTKComputedChild.init)
        func width(_ widths: [Int]) -> gint {
            context.pixelSize(context.place(widths.map { ViewSize(width: Double($0), height: 0) }).container.width)
        }
        let naturalWidth = width(context.frameContent == nil
            ? children.map(\.natural) : context.childWidths(children, Int(gint.max)))
        natural?.pointee = naturalWidth
        minimum?.pointee = min(naturalWidth, width(children.map(\.min)))
        return
    }
    guard let (context, _, _, result) = gtkComputedLayout(widget, width: forSize < 0 ? nil : Int(forSize)) else { return }
    let size = context.pixelSize(result.container.height)
    minimum?.pointee = size
    natural?.pointee = size
}

private let gtkComputedLayoutAllocate: @convention(c) (
    UnsafeMutablePointer<GtkWidget>?, gint, gint, gint
) -> Void = { widget, width, _, _ in
    guard let widget, let (context, children, sizes, result) = gtkComputedLayout(widget, width: Int(width)) else { return }
    if context.frameContent != nil {
        let clipSize = context.neededClipSize(sizes, result)
        let overflow = clipSize != nil ? GTK_OVERFLOW_HIDDEN : GTK_OVERFLOW_VISIBLE
        if gtk_widget_get_overflow(widget) != overflow { gtk_widget_set_overflow(widget, overflow) }
        if clipSize != context.clipSize { gtkScheduleFrameSlotChange(widget, context) }
    }
    for (child, placement) in zip(children, result.placements) {
        gtk_swift_allocate_child_at(child, placement.origin.x, placement.origin.y,
                                    context.pixelSize(placement.size.width),
                                    context.pixelSize(placement.size.height))
    }
}

/// A frame's slot is a scrolled window while it clips, so keyboard focus
/// moving to a clipped control scrolls it into view, and a plain slot
/// otherwise, which doesn't clip drawing past it (a stroke, an offset).
/// Widgets can't be moved during allocation, so the change waits for idle;
/// the wrapper's clipping already changed.
private func gtkScheduleFrameSlotChange(
    _ wrapper: UnsafeMutablePointer<GtkWidget>,
    _ context: GTKComputedLayoutContext
) {
    guard !context.slotChangePending else { return }
    context.slotChangePending = true
    g_object_ref(gpointer(wrapper))
    g_idle_add({ data -> gboolean in
        guard let data else { return 0 }
        let wrapper = data.assumingMemoryBound(to: GtkWidget.self)
        gtkChangeFrameSlot(wrapper)
        g_object_unref(data)
        return 0  // G_SOURCE_REMOVE
    }, UnsafeMutableRawPointer(wrapper))
}

private func gtkChangeFrameSlot(_ wrapper: UnsafeMutablePointer<GtkWidget>) {
    guard let (context, children, sizes, result) = gtkComputedLayout(
              wrapper, width: Int(gtk_widget_get_width(wrapper))),
          let content = context.frameContent,
          let oldSlot = children.first else { return }
    context.slotChangePending = false
    let clipSize = context.neededClipSize(sizes, result)
    guard clipSize != context.clipSize else { return }
    if let clipSize, context.clipSize != nil {
        // Still clipping, at another size: resize the scrolled window in
        // place, which keeps its scroll position and its content.
        gtk_swift_scrolled_window_configure_clip(oldSlot, clipSize[0], clipSize[1])
        context.clipSize = clipSize
        gtk_widget_queue_resize(wrapper)
        return
    }
    let focus = gtk_swift_root_focus(wrapper)
    let focusInContent = focus.map { $0 == content || gtk_widget_is_ancestor($0, content) != 0 } ?? false
    g_object_ref(gpointer(content))
    gtk_swift_detach_child(content)
    // The new slot takes the old one's place among the wrapper's children,
    // which can include a popover.
    let previous = gtk_widget_get_prev_sibling(oldSlot)
    gtk_box_remove(boxPointer(wrapper), oldSlot)
    let slot: UnsafeMutablePointer<GtkWidget>
    if let clipSize {
        slot = gtk_swift_clip_window_new(content, clipSize[0], clipSize[1])
        gtkMarkClipWindowSpacingEdge(slot, content: content)
    } else {
        slot = gtkFrameSlot()
        gtk_box_append(boxPointer(slot), content)
    }
    gtk_box_insert_child_after(boxPointer(wrapper), slot, previous)
    g_object_unref(gpointer(content))
    context.clipSize = clipSize
    gtk_widget_queue_resize(wrapper)
    if focusInContent, let focus { _ = gtk_widget_grab_focus(focus) }
    // A viewport scrolls to a control focused inside it, but only once it
    // has been laid out: reveal whatever has focus then.
    if clipSize != nil { gtk_swift_clip_window_reveal_focus(slot) }
}

private func gtkMeasureWidgetNaturalSize(_ widget: UnsafeMutablePointer<GtkWidget>) -> ViewSize {
    var widthMin: Int32 = 0
    var widthNat: Int32 = 0
    var heightMin: Int32 = 0
    var heightNat: Int32 = 0
    gtk_swift_widget_measure(widget, GTK_ORIENTATION_HORIZONTAL, -1, &widthMin, &widthNat)
    gtk_swift_widget_measure(widget, GTK_ORIENTATION_VERTICAL, -1, &heightMin, &heightNat)
    let width = max(widthMin, widthNat)
    let height = max(heightMin, heightNat)
    return ViewSize(width: Double(width), height: Double(height))
}

extension ForegroundColorView: GTKRendersChildrenUntracked, GTKRenderable, GTKDescribable {
    public func gtkDescribeNode() -> GTK4DescriptorNode {
        GTK4DescriptorNode(
            kind: .foregroundColor, typeName: "ForegroundColorView",
            props: .foregroundColor(gtkColorDescriptor(color)),
            children: [gtkDescribeView(content)])
    }

    public func gtkCreateWidget() -> OpaquePointer {
        let prev = _gtkCurrentForegroundColor
        let environment = getCurrentEnvironment()
        let color = environment.gtkFadesColors ? self.color.gtkFaded : self.color
        gtkSetCurrentForegroundColor(color)
        var colored = environment
        colored.gtkForegroundColor = color
        colored.gtkColorIsFaded = environment.gtkFadesColors
        setCurrentEnvironment(colored)
        let widget = widgetFromOpaque(gtkRenderView(content))
        setCurrentEnvironment(environment)
        gtkSetCurrentForegroundColor(prev)
        // The inner of two colors on one widget wins.
        if gtk_widget_has_css_class(widget, gtkHasColorClass) == 0 {
            applyCSSToWidget(widget, properties: "color: \(color.hex);")
            gtk_widget_add_css_class(widget, gtkHasColorClass)
        }
        if environment.gtkFadesColors { gtkMarkIconsAsFaded(in: widget) }
        return opaqueFromWidget(widget)
    }
}

extension BackgroundView: GTKRendersChildrenUntracked, GTKRenderable, GTKDescribable {
    public func gtkDescribeNode() -> GTK4DescriptorNode {
        if let color = background as? Color {
            return GTK4DescriptorNode(
                kind: .background, typeName: "BackgroundView",
                props: .background(gtkColorDescriptor(color)),
                children: [gtkDescribeView(content)])
        }

        if gtkCanRenderNativeBackground(background) {
            return GTK4DescriptorNode(
                kind: .background, typeName: "BackgroundView",
                props: .backgroundLayout(GTK4BackgroundLayoutDescriptor(
                    alignment: gtkAlignmentDescriptor(alignment))),
                children: [
                    gtkDescribeView(content),
                    gtkDescribeView(background),
                ])
        }

        return gtkDescribeView(ZStack(alignment: alignment) {
            self.background
            content
        })
    }

    public func gtkCreateWidget() -> OpaquePointer {
        if let color = background as? Color {
            let widget = widgetFromOpaque(gtkRenderView(content))
            applyCSSToWidget(widget, properties: "background-color: \(color.hex);")
            // A color change takes the full rebuild (`.backgroundColor` isn't
            // a narrow intent), so this marker is never left stale.
            if color.alpha > 0 {
                let gobject = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
                g_object_set_data(gobject, gtkSwiftSolidBackgroundMarker, UnsafeMutableRawPointer(bitPattern: 1))
            }
            return opaqueFromWidget(widget)
        }

        // A background keeps its content's edge for default stack spacing.
        let wrapper: OpaquePointer
        if gtkCanRenderNativeBackground(background) {
            wrapper = gtkRenderBackground(content: content, background: background, alignment: alignment)
        } else {
            wrapper = gtkRenderView(ZStack(alignment: alignment) {
                self.background
                content
            })
        }
        gtkMarkSpacingEdge(widgetFromOpaque(wrapper), .passthrough)
        return wrapper
    }
}

private func gtkCanRenderNativeBackground<Background: View>(_ background: Background) -> Bool {
    background is FilledShape<RoundedRectangle>
        || background is FilledShape<Rectangle>
        || background is FilledShape<Capsule>
}

private func gtkRenderBackground<Content: View, Background: View>(
    content: Content,
    background: Background,
    alignment: Alignment
) -> OpaquePointer {
    let contentWidget = widgetFromOpaque(gtkRenderView(content))

    if let rounded = background as? FilledShape<RoundedRectangle> {
        return gtkRenderFilledShapeBackground(
            contentWidget: contentWidget,
            color: rounded.color,
            cornerRadius: rounded.shape.cornerRadius
        )
    }

    if let rectangle = background as? FilledShape<Rectangle> {
        return gtkRenderFilledShapeBackground(
            contentWidget: contentWidget,
            color: rectangle.color,
            cornerRadius: 0
        )
    }

    if let capsule = background as? FilledShape<Capsule> {
        return gtkRenderFilledShapeBackground(
            contentWidget: contentWidget,
            color: capsule.color,
            cornerRadius: 9999
        )
    }

    return gtkRenderView(ZStack(alignment: alignment) {
        background
        content
    })
}

private func gtkRenderFilledShapeBackground(
    contentWidget: UnsafeMutablePointer<GtkWidget>,
    color: Color,
    cornerRadius: Double
) -> OpaquePointer {
    let wrapper = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
    if gtk_widget_get_hexpand(contentWidget) != 0 { gtk_widget_set_hexpand(wrapper, 1) }
    if gtk_widget_get_vexpand(contentWidget) != 0 { gtk_widget_set_vexpand(wrapper, 1) }

    let css: String
    if cornerRadius > 0 {
        css = String(
            format: "background-color: rgba(%d, %d, %d, %.3f); border-radius: %.1fpx;",
            Int(color.red * 255),
            Int(color.green * 255),
            Int(color.blue * 255),
            color.alpha,
            cornerRadius
        )
    } else {
        css = String(
            format: "background-color: rgba(%d, %d, %d, %.3f);",
            Int(color.red * 255),
            Int(color.green * 255),
            Int(color.blue * 255),
            color.alpha
        )
    }
    applyCSSToWidget(wrapper, properties: css)
    gtkMarkLayoutTraitsPassthrough(wrapper)
    gtk_box_append(boxPointer(wrapper), contentWidget)
    return opaqueFromWidget(wrapper)
}

extension FontModifiedView: GTKRendersChildrenUntracked, GTKRenderable, GTKDescribable {
    public func gtkDescribeNode() -> GTK4DescriptorNode {
        GTK4DescriptorNode(
            kind: .font, typeName: "FontModifiedView",
            props: .font(GTK4FontDescriptor(font: font)),
            children: [gtkDescribeView(content)])
    }

    public func gtkCreateWidget() -> OpaquePointer {
        let widget = widgetFromOpaque(gtkRenderView(content))
        applyCSSToWidget(widget, properties: gtkFontCSS(font))
        // Symbols take their size from the font too (#422). Their markup
        // fixes the size, which CSS can't override, so size them here.
        gtkSizeSymbols(in: widget, fontSize: gtkFontPixelSize(font))
        return opaqueFromWidget(widget)
    }
}

/// A font's size in px. `.headline` is body size, as in SwiftUI.
func gtkFontPixelSize(_ font: Font) -> Double {
    switch font {
    case .largeTitle:  return 28
    case .title:       return 24
    case .title2:      return 20
    case .title3:      return 18
    case .headline:    return gtkBodyFontSize
    case .subheadline: return 12
    case .body:        return gtkBodyFontSize
    case .callout:     return 12
    case .footnote:    return 10
    case .caption:     return 12
    case .caption2:    return 10
    case .custom(let size, _, _): return size
    }
}

/// `.font(.body)`'s size, the size a symbol with no font is drawn for.
let gtkBodyFontSize: Double = 14

/// CSS for `.font(_:)`. A font changed in place takes a full rebuild
/// (`.fontStyle` isn't a narrow intent), so this is the only mapping.
///
/// As in SwiftUI, every text style is regular weight except `.headline`,
/// which is semibold (bold here, as before), so only `.headline` sets a
/// weight, and no size (the text keeps the size around it). Leaving the
/// weight out elsewhere keeps a `.bold()` or `.fontWeight(_:)` on the same
/// text; a `.custom` font sets only its size.
func gtkFontCSS(_ font: Font) -> String {
    if case .headline = font { return "font-weight: bold;" }
    return "font-size: \(Int(gtkFontPixelSize(font)))px;"
}

extension BorderView: GTKRendersChildrenUntracked, GTKRenderable, GTKDescribable {
    public func gtkDescribeNode() -> GTK4DescriptorNode {
        GTK4DescriptorNode(
            kind: .border, typeName: "BorderView",
            props: .border(GTK4BorderDescriptor(
                color: gtkColorDescriptor(color), width: width)),
            children: [gtkDescribeView(content)])
    }

    public func gtkCreateWidget() -> OpaquePointer {
        let widget = widgetFromOpaque(gtkRenderView(content))
        applyCSSToWidget(widget, properties: "border: \(width)px solid \(color.hex);")
        return opaqueFromWidget(widget)
    }
}

// MARK: - Text Formatting GTK extensions

/// Collect all GtkLabel descendants in a widget subtree via DFS.
/// Text modifiers apply to every label in the subtree, not just the first,
/// so that container-level modifiers like VStack { ... }.lineLimit(1) work.
private func findAllGtkLabels(in widget: UnsafeMutablePointer<GtkWidget>) -> [UnsafeMutablePointer<GtkWidget>] {
    var result: [UnsafeMutablePointer<GtkWidget>] = []
    collectGtkLabels(in: widget, into: &result)
    return result
}

private func collectGtkLabels(in widget: UnsafeMutablePointer<GtkWidget>, into result: inout [UnsafeMutablePointer<GtkWidget>]) {
    guard gtk_swift_is_widget(widget) != 0 else { return }
    let typeName = String(cString: g_type_name(gtk_swift_get_widget_type(widget)))
    if typeName == "GtkLabel" {
        result.append(widget)
        return // GtkLabel has no label children
    }
    var child = gtk_widget_get_first_child(widget)
    while let c = child {
        collectGtkLabels(in: c, into: &result)
        child = gtk_widget_get_next_sibling(c)
    }
}

private let gtkLineLimitKey = "swiftopenui-line-limit"

/// What a label's lines are settled by, so that a `.lineLimit` further out
/// leaves them alone.
private enum GTKLineLimitMark: Int {
    /// The title of a button, on one line: a limit of 1 may still cut it.
    case title = 1
    /// A `.lineLimit`.
    case limit

    static func of(_ label: UnsafeMutablePointer<GtkWidget>) -> Self? {
        let object = UnsafeMutableRawPointer(label).assumingMemoryBound(to: GObject.self)
        return g_object_get_data(object, gtkLineLimitKey).flatMap { Self(rawValue: Int(bitPattern: $0)) }
    }

    func set(on label: UnsafeMutablePointer<GtkWidget>) {
        let object = UnsafeMutableRawPointer(label).assumingMemoryBound(to: GObject.self)
        g_object_set_data(object, gtkLineLimitKey, gpointer(bitPattern: rawValue))
    }
}

/// Keep the title of a Button or NavigationLink on its one line, unless it
/// `wraps`: only a `.lineLimit` in the title gives it more (#638).
func gtkKeepTitleLines(of button: UnsafeMutablePointer<GtkWidget>, wraps: Bool) {
    guard !wraps else { return }
    for label in findAllGtkLabels(in: button) where GTKLineLimitMark.of(label) == nil {
        GTKLineLimitMark.title.set(on: label)
    }
}

extension LineLimitView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let widget = widgetFromOpaque(gtkRenderView(content))
        for label in findAllGtkLabels(in: widget) {
            // The inner of two limits on a text holds.
            let mark = GTKLineLimitMark.of(label)
            guard mark == nil || (mark == .title && lineLimit == 1) else { continue }
            GTKLineLimitMark.limit.set(on: label)
            let labelOp = OpaquePointer(label)
            if let limit = lineLimit {
                if limit == 1 {
                    gtk_label_set_wrap(labelOp, 0)
                    gtk_label_set_lines(labelOp, 1)
                    // Default tail truncation for single-line, but don't
                    // overwrite an explicit truncation mode already set.
                    if gtk_label_get_ellipsize(labelOp) == PANGO_ELLIPSIZE_NONE {
                        gtk_label_set_ellipsize(labelOp, PANGO_ELLIPSIZE_END)
                    }
                    // Leave hexpand/halign alone. SwiftUI semantics for
                    // Text(...).lineLimit(1) is "draw at natural size;
                    // ellipsize only if the parent allocates less than
                    // natural." The label must not grab horizontal space
                    // — a trailing `Text(value).lineLimit(1)` inside a
                    // Spacer-packed HStack (e.g. a settings row) must
                    // stay at natural width and let the Spacer fill the
                    // gap so the value ends up right-aligned.
                    //
                    // `max-width-chars = -1` keeps the natural request
                    // at the full text width so short text displays in
                    // full; ellipsize kicks in only when the allocation
                    // is smaller than natural.
                    gtk_label_set_width_chars(labelOp, -1)
                    gtk_label_set_max_width_chars(labelOp, -1)
                } else {
                    gtk_label_set_wrap(labelOp, 1)
                    gtk_label_set_wrap_mode(labelOp, PANGO_WRAP_WORD_CHAR)
                    gtk_label_set_lines(labelOp, gint(limit))
                    // Default tail truncation for multi-line overflow, but
                    // don't overwrite an explicit truncation mode already set.
                    if gtk_label_get_ellipsize(labelOp) == PANGO_ELLIPSIZE_NONE {
                        gtk_label_set_ellipsize(labelOp, PANGO_ELLIPSIZE_END)
                    }
                }
            } else {
                // nil = unlimited wrapping — reset any prior line/ellipsis constraints
                gtk_label_set_wrap(labelOp, 1)
                gtk_label_set_wrap_mode(labelOp, PANGO_WRAP_WORD_CHAR)
                gtk_label_set_lines(labelOp, -1)
                gtk_label_set_ellipsize(labelOp, PANGO_ELLIPSIZE_NONE)
            }
        }
        return opaqueFromWidget(widget)
    }
}

extension TruncationModeView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let widget = widgetFromOpaque(gtkRenderView(content))
        for label in findAllGtkLabels(in: widget) {
            let labelOp = OpaquePointer(label)
            switch mode {
            case .head:   gtk_label_set_ellipsize(labelOp, PANGO_ELLIPSIZE_START)
            case .tail:   gtk_label_set_ellipsize(labelOp, PANGO_ELLIPSIZE_END)
            case .middle: gtk_label_set_ellipsize(labelOp, PANGO_ELLIPSIZE_MIDDLE)
            }
            // It says where the "…" goes, not that there is only one line.
            if gtk_label_get_wrap(labelOp) != 0, gtk_label_get_lines(labelOp) < 0 {
                gtk_label_set_lines(labelOp, gtkAnyNumberOfLines)
            }
        }
        return opaqueFromWidget(widget)
    }
}

extension LineSpacingView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let widget = widgetFromOpaque(gtkRenderView(content))
        let lineHeight = String(format: "%.1f", spacing)
        for label in findAllGtkLabels(in: widget) {
            applyCSSToWidget(label, properties: "line-height: calc(1em + \(lineHeight)px);")
        }
        return opaqueFromWidget(widget)
    }
}

extension MultilineTextAlignmentView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let widget = widgetFromOpaque(gtkRenderView(content))
        for label in findAllGtkLabels(in: widget) {
            let labelOp = OpaquePointer(label)
            switch alignment {
            case .leading:
                gtk_label_set_justify(labelOp, GTK_JUSTIFY_LEFT)
                gtk_swift_label_set_xalign(label, 0)
            case .center:
                gtk_label_set_justify(labelOp, GTK_JUSTIFY_CENTER)
                gtk_swift_label_set_xalign(label, 0.5)
            case .trailing:
                gtk_label_set_justify(labelOp, GTK_JUSTIFY_RIGHT)
                gtk_swift_label_set_xalign(label, 1.0)
            }
        }
        return opaqueFromWidget(widget)
    }
}

// MARK: - fullScreenCover GTK extension

extension FullScreenCoverView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let widget = widgetFromOpaque(withViewPathComponent(.child(0)) { gtkRenderView(content) })

        // Use the host container as a stable anchor that survives rebuilds,
        // same pattern as SheetView. Falls back to the rendered widget if
        // not inside a rebuilding host.
        let anchor: UnsafeMutablePointer<GtkWidget>
        if let host = GTKViewHost.getCurrentRebuilding() {
            anchor = host.container
        } else {
            anchor = widget
        }
        // Whether it is open is kept by this view's identity, not on the
        // anchor, which a rebuild can recreate (#230).
        let presentation = gtkPresentationState(Self.self, anchor: anchor)
        let gobject = presentation.object

        if gtkTrackOwnReads({ isPresented.wrappedValue }) {
            presentation.resetBinding = { [isPresented] in isPresented.wrappedValue = false }
            presentation.onDismiss = onDismiss
            // Open already: it shows this view's content from now on.
            guard g_object_get_data(gobject, "swift-fullscreen-window") == nil else {
                presentation.content?.update(coverContent)
                return opaqueFromWidget(widget)
            }

            let window = gtk_window_new()!
            gtk_swift_window_set_modal(window, 1)

            // Set transient parent to the actual GtkWindow root
            if let rootWidget = gtk_widget_get_root(anchor) {
                let rootAsWidget = UnsafeMutableRawPointer(rootWidget)
                    .assumingMemoryBound(to: GtkWidget.self)
                gtk_swift_window_set_transient_for(window, rootAsWidget)
            }

            let shown = GTKPresentedContent(coverContent, in: .cover)
            shown.dismiss = DismissAction { [weak presentation] in presentation?.resetBinding?() }
            presentation.content = shown
            let coverWidget = shown.makeWidget()

            gtk_swift_window_set_child(window, coverWidget)
            gtk_swift_window_fullscreen(window)

            // Store the window on the anchor for programmatic dismissal
            presentation.setWindow(window, key: "swift-fullscreen-window")
            gtkClosePopoversBeforeParent(of: windowPointer(window))

            // Escape doesn't close a cover, as in SwiftUI; its content can.
            gtkAttachPresentedWindowKeys(to: window, scope: shown.shortcutScope, onEscape: nil)

            // Handle close-request (closed by the window manager)
            let closeBox = Unmanaged.passRetained(ClosureBox {
                presentation.resetBinding?()
                g_object_set_data(presentation.object, "swift-fullscreen-window", nil)
                presentation.content?.closePresentations()
                presentation.onDismiss?()
            }).toOpaque()
            g_signal_connect_data(
                gpointer(window), "close-request",
                unsafeBitCast({ (window: gpointer?, ud: gpointer?) -> gboolean in
                    guard let ud = ud else { return 0 }
                    if gtkInteractiveDismissDisabled(in: gtk_window_get_child(window!.assumingMemoryBound(to: GtkWindow.self))) {
                        return 1
                    }
                    Unmanaged<ClosureBox>.fromOpaque(ud).takeUnretainedValue().closure()
                    return 0
                } as @convention(c) (gpointer?, gpointer?) -> gboolean,
                to: GCallback.self),
                closeBox,
                { (data: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                    guard let data = data else { return }
                    Unmanaged<ClosureBox>.fromOpaque(data).release()
                },
                GConnectFlags(rawValue: 0)
            )

            gtk_widget_set_visible(window, 1)
        } else {
            // Programmatic dismissal: destroy the fullscreen window
            if let raw = g_object_get_data(gobject, "swift-fullscreen-window") {
                let window = raw.assumingMemoryBound(to: GtkWidget.self)
                presentation.content?.closePresentations()
                gtk_swift_window_destroy(window)
                g_object_set_data(gobject, "swift-fullscreen-window", nil)
                onDismiss?()
            }
        }

        return opaqueFromWidget(widget)
    }
}

// MARK: - onSubmit GTK extension

extension OnSubmitView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        var env = getCurrentEnvironment()
        env.submitAction = SubmitAction(handler: action)
        let prev = getCurrentEnvironment()
        setCurrentEnvironment(env)
        defer { setCurrentEnvironment(prev) }
        return gtkRenderView(content)
    }
}

// MARK: - Tag GTK extension

extension TagView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        setCurrentTagValue(tagValue)
        defer { clearCurrentTagValue() }
        return gtkRenderView(content)
    }
}

// MARK: - Aspect ratio GTK extension

extension AspectRatioView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let widget = widgetFromOpaque(gtkRenderView(content))
        var css = ""
        if let ratio {
            css += "aspect-ratio: \(ratio);"
        }
        switch contentMode {
        case .fit:
            css += " object-fit: contain;"
        case .fill:
            css += " object-fit: cover; overflow: hidden;"
        }
        if !css.isEmpty {
            applyCSSToWidget(widget, properties: css)
        }
        return opaqueFromWidget(widget)
    }
}

// MARK: - Gradient GTK extensions

private func gtkGradientStopsCSS(_ stops: [Gradient.Stop]) -> String {
    stops.map { stop in
        let c = stop.color
        let r = Int(c.red * 255)
        let g = Int(c.green * 255)
        let b = Int(c.blue * 255)
        let a = c.alpha
        return "rgba(\(r), \(g), \(b), \(a)) \(Int(stop.location * 100))%"
    }.joined(separator: ", ")
}

extension LinearGradient: GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let div = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
        gtk_widget_set_hexpand(div, 1)
        gtk_widget_set_vexpand(div, 1)
        applyCSSToWidget(div, properties: "background: \(gtkLinearGradientCSS(self)); min-height: 20px;")
        return opaqueFromWidget(div)
    }
}

/// The CSS `linear-gradient(…)` value for a LinearGradient — a real CSS angle +
/// stops. GTK/CSS `linear-gradient()` takes an angle (or `to <side>`), NOT the
/// `from X% Y% to X% Y%` point syntax the old code emitted, which GTK rejects and
/// silently drops (nothing renders). Factored out so a test can assert the string
/// parses as valid GTK CSS.
func gtkLinearGradientCSS(_ g: LinearGradient) -> String {
    let angle = gtkLinearGradientAngle(from: g.startPoint, to: g.endPoint)
    return "linear-gradient(\(angle)deg, \(gtkGradientStopsCSS(g.gradient.stops)))"
}

/// CSS `linear-gradient` angle (degrees; 0 = up, increasing clockwise) for a
/// start→end direction expressed in UnitPoint space (x right, y **down**). CSS
/// gradient angles are clockwise from "to top", so the direction `(dx, dy)` maps
/// to `atan2(dx, -dy)`. Examples: leading→trailing = 90 (to right),
/// topLeading→bottomTrailing = 135, top→bottom = 180.
func gtkLinearGradientAngle(from start: UnitPoint, to end: UnitPoint) -> Int {
    let dx = end.x - start.x
    let dy = end.y - start.y
    var degrees = (atan2(dx, -dy) * 180 / Double.pi).rounded()
    if degrees < 0 { degrees += 360 }
    return Int(degrees)
}

/// The CSS `radial-gradient(…)` value for a RadialGradient. Factored out so a
/// test can assert it parses as valid GTK CSS (same class of guard as linear).
func gtkRadialGradientCSS(_ g: RadialGradient) -> String {
    let cx = Int(g.center.x * 100)
    let cy = Int(g.center.y * 100)
    return "radial-gradient(circle at \(cx)% \(cy)%, \(gtkGradientStopsCSS(g.gradient.stops)))"
}

extension RadialGradient: GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let div = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
        gtk_widget_set_hexpand(div, 1)
        gtk_widget_set_vexpand(div, 1)
        applyCSSToWidget(div, properties: "background: \(gtkRadialGradientCSS(self)); min-height: 20px;")
        return opaqueFromWidget(div)
    }
}

// MARK: - Text decoration GTK extensions

private let gtkSwiftOriginalLabelTextKey = "gtk-swift-original-label-text"

private final class WidgetStringBox {
    let value: String
    init(_ value: String) { self.value = value }
}

private func storeOriginalLabelTextIfNeeded(_ label: UnsafeMutablePointer<GtkWidget>) {
    let gobject = UnsafeMutableRawPointer(label).assumingMemoryBound(to: GObject.self)
    guard g_object_get_data(gobject, gtkSwiftOriginalLabelTextKey) == nil else { return }
    let current = String(cString: gtk_label_get_text(OpaquePointer(label)))
    let retained = Unmanaged.passRetained(WidgetStringBox(current)).toOpaque()
    g_object_set_data_full(gobject, gtkSwiftOriginalLabelTextKey, retained) { userData in
        Unmanaged<WidgetStringBox>.fromOpaque(userData!).release()
    }
}

private func originalLabelText(_ label: UnsafeMutablePointer<GtkWidget>) -> String? {
    let gobject = UnsafeMutableRawPointer(label).assumingMemoryBound(to: GObject.self)
    guard let raw = g_object_get_data(gobject, gtkSwiftOriginalLabelTextKey) else { return nil }
    return Unmanaged<WidgetStringBox>.fromOpaque(raw).takeUnretainedValue().value
}

extension BoldView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let widget = widgetFromOpaque(gtkRenderView(content))
        applyCSSToWidget(widget, properties: "font-weight: bold;")
        return opaqueFromWidget(widget)
    }
}

extension ItalicView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let widget = widgetFromOpaque(gtkRenderView(content))
        applyCSSToWidget(widget, properties: "font-style: italic;")
        return opaqueFromWidget(widget)
    }
}

extension FontWeightView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let widget = widgetFromOpaque(gtkRenderView(content))
        let css: String
        switch weight {
        case .ultraLight: css = "font-weight: 100;"
        case .thin:       css = "font-weight: 200;"
        case .light:      css = "font-weight: 300;"
        case .regular:    css = "font-weight: 400;"
        case .medium:     css = "font-weight: 500;"
        case .semibold:   css = "font-weight: 600;"
        case .bold:       css = "font-weight: 700;"
        case .heavy:      css = "font-weight: 800;"
        case .black:      css = "font-weight: 900;"
        }
        applyCSSToWidget(widget, properties: css)
        return opaqueFromWidget(widget)
    }
}

extension UnderlineView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let widget = widgetFromOpaque(gtkRenderView(content))
        // GTK4 CSS does not support text-decoration. Use Pango attributes.
        for label in findAllGtkLabels(in: widget) {
            gtk_swift_label_set_underline(label, isActive ? 1 : 0)
        }
        return opaqueFromWidget(widget)
    }
}

extension StrikethroughView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let widget = widgetFromOpaque(gtkRenderView(content))
        // GTK4 CSS does not support text-decoration. Use Pango attributes.
        for label in findAllGtkLabels(in: widget) {
            gtk_swift_label_set_strikethrough(label, isActive ? 1 : 0)
        }
        return opaqueFromWidget(widget)
    }
}

extension TextCaseView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let widget = widgetFromOpaque(gtkRenderView(content))
        // GTK4 CSS does not support text-transform. Transform label text directly.
        // Skip markup labels — transforming markup source would break entities
        // like &amp; → &AMP; and potentially corrupt tag syntax.
        for label in findAllGtkLabels(in: widget) {
            guard gtk_swift_label_get_use_markup(label) == 0 else { continue }
            storeOriginalLabelTextIfNeeded(label)
            let base = originalLabelText(label)
                ?? String(cString: gtk_label_get_text(OpaquePointer(label)))
            switch textCase {
            case .uppercase?:
                gtk_swift_label_set_text(label, base.uppercased())
            case .lowercase?:
                gtk_swift_label_set_text(label, base.lowercased())
            case nil:
                gtk_swift_label_set_text(label, base)
            }
        }
        return opaqueFromWidget(widget)
    }
}

// MARK: - ScrollViewReader + ID GTK extensions

extension IdView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let widget = widgetFromOpaque(withViewPathComponent(.explicit(AnyHashable(id))) {
            gtkRenderView(content)
        })
        gtkMarkScrollTarget(widget, id: AnyHashable(id))
        return opaqueFromWidget(widget)
    }
}

extension ScrollViewReader: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        var proxy = ScrollViewProxy()
        let lifecycle = gtkCurrentPassLifecycle()
        let identity = lifecycle?.recorder.record(Self.self)
        // Not when two readers claim one identity: each has its own content.
        let isOnlyOne = identity.map { lifecycle?.recorder.timesRecorded($0) == 1 } ?? false
        let kept = isOnlyOne ? lifecycle?.restorable.value(GTKReaderContent.self, for: identity) : nil
        let content = kept ?? GTKReaderContent()
        lifecycle?.restorable.set(content, for: identity)
        proxy.scrollToAction = { id, _ in content.scroll(to: id) }
        let widget = gtkRenderView(gtkTrackOwnReads { self.content(proxy) })
        content.set(widgetFromOpaque(widget))
        return widget
    }
}

// MARK: - Popover GTK extension

extension PopoverView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let anchor = widgetFromOpaque(withViewPathComponent(.child(0)) { gtkRenderView(content) })
        // The open popover is kept by this view's identity, not on the
        // anchor: every rebuild recreates the anchor, and the popover goes
        // with it (#230).
        let presentation = gtkPresentationState(Self.self, anchor: anchor)
        let gobject = presentation.object

        if gtkTrackOwnReads({ isPresented.wrappedValue }) {
            presentation.resetBinding = { [isPresented] in isPresented.wrappedValue = false }
            if let raw = g_object_get_data(gobject, "swift-popover-widget") {
                // Already open: move it to this view's widget, and show this
                // view's content from now on.
                presentation.content?.update(popoverContent)
                let popover = raw.assumingMemoryBound(to: GtkWidget.self)
                if gtk_widget_get_parent(popover) != anchor {
                    gtkMovePopover(popover, to: anchor, state: presentation)
                }
                return opaqueFromWidget(anchor)
            }

            let popover = gtk_popover_new()!
            let shown = GTKPresentedContent(popoverContent, in: .popover)
            presentation.content = shown
            gtk_swift_popover_set_child(popover, shown.makeWidget())
            gtkAttachPopover(popover, to: anchor, state: presentation)
            GTKPopoverDismissal.attach(to: popover, state: presentation,
                                       shortcutScope: getCurrentEnvironment().gtkShortcutScope)

            // Store the popover widget so a rebuild with isPresented=false
            // can find and dismiss it programmatically.
            g_object_set_data(gobject, "swift-popover-widget",
                              UnsafeMutableRawPointer(popover))

            // Dismiss on close: update binding and clear stored popover. Not
            // while it is moved to a rebuilt view's widget. The popover's
            // handlers hold the state weakly: the state holds the popover
            // while it is parked, and a presenting view that went drops the
            // state, which then frees the popover (#236). With the state
            // gone, there is nothing to clear and no view to update.
            let dismissBox = Unmanaged.passRetained(ClosureBox { [weak presentation] in
                guard let presentation, !presentation.movingPopover else { return }
                g_object_set_data(presentation.object, "swift-popover-widget", nil)
                presentation.resetBinding?()
            }).toOpaque()
            g_signal_connect_data(
                gpointer(popover), "closed",
                unsafeBitCast({ (_: gpointer?, ud: gpointer?) in
                    guard let ud = ud else { return }
                    Unmanaged<ClosureBox>.fromOpaque(ud).takeUnretainedValue().closure()
                } as @convention(c) (gpointer?, gpointer?) -> Void,
                to: GCallback.self),
                dismissBox,
                { (data: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                    guard let data = data else { return }
                    Unmanaged<ClosureBox>.fromOpaque(data).release()
                },
                GConnectFlags(rawValue: 0)
            )
            // Gone (its widget destroyed without closing it): not open any
            // more, so the stored pointer isn't used again.
            let destroyBox = Unmanaged.passRetained(ClosureBox { [weak presentation, popover] in
                guard let presentation else { return }
                if g_object_get_data(presentation.object, "swift-popover-widget") == UnsafeMutableRawPointer(popover) {
                    g_object_set_data(presentation.object, "swift-popover-widget", nil)
                }
            }).toOpaque()
            g_signal_connect_data(
                gpointer(popover), "destroy",
                unsafeBitCast({ (_: gpointer?, ud: gpointer?) in
                    Unmanaged<ClosureBox>.fromOpaque(ud!).takeUnretainedValue().closure()
                } as @convention(c) (gpointer?, gpointer?) -> Void,
                to: GCallback.self),
                destroyBox,
                { (data: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                    Unmanaged<ClosureBox>.fromOpaque(data!).release()
                },
                GConnectFlags(rawValue: 0)
            )

            gtkPopupWhenShown(popover, anchor: anchor, state: presentation)
        } else {
            // Programmatic dismissal: if a popover was previously shown,
            // close it when the binding becomes false.
            if let raw = g_object_get_data(gobject, "swift-popover-widget") {
                let popover = raw.assumingMemoryBound(to: GtkWidget.self)
                g_object_set_data(gobject, "swift-popover-widget", nil)
                if presentation.parkedPopover == popover {
                    presentation.dropParkedPopover()
                } else {
                    gtk_swift_popover_popdown(popover)
                }
            }
        }

        return opaqueFromWidget(anchor)
    }
}

// MARK: - Layout modifier GTK extensions

extension PositionView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let child = widgetFromOpaque(gtkRenderView(content))
        // SwiftUI .position() centers the view at (x, y), offering it the
        // whole width.
        let fixed = gtk_fixed_new()!
        gtk_swift_fixed_put(fixed, child, 0, 0)
        gtk_widget_set_halign(child, GTK_ALIGN_START)
        gtk_widget_set_valign(child, GTK_ALIGN_START)
        _ = gtkComputedLayoutContainer([child], in: fixed) { [x, y] sizes in
            let size = sizes[0]
            let origin = ViewPoint(x: x - size.width / 2, y: y - size.height / 2)
            return (ViewSize(width: max(0, origin.x + size.width), height: max(0, origin.y + size.height)),
                    [LayoutPlacement(origin: origin, size: size)])
        }
        return opaqueFromWidget(fixed)
    }
}

extension LayoutPriorityView: GTKRendersChildrenUntracked, GTKRenderable, GTKDescribable {
    public func gtkDescribeNode() -> GTK4DescriptorNode {
        // Described, so the content's own updates can still take the narrow
        // path; a changed priority plans an .update, which the narrow-path
        // gate refuses, so the full rebuild records the new value.
        GTK4DescriptorNode(
            kind: .widgetProperty, typeName: "LayoutPriorityView",
            props: .widgetProperty(GTK4WidgetPropertyDescriptor(value: .layoutPriority(priority))),
            children: [gtkDescribeView(content)])
    }

    public func gtkCreateWidget() -> OpaquePointer {
        // Recorded on the content's widget for the stack's split (#131).
        let widget = widgetFromOpaque(gtkRenderView(content))
        gtkSetLayoutPriority(widget, priority)
        return opaqueFromWidget(widget)
    }
}

extension FixedSizeView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let widget = widgetFromOpaque(gtkRenderView(content))
        // Lock the widget to its natural size so containers cannot shrink it.
        // Measure horizontal first, then measure vertical with the resolved
        // width so wrapping content gets the correct height.
        var reqW: gint = -1
        var reqH: gint = -1
        if horizontal {
            gtk_widget_measure(widget, GTK_ORIENTATION_HORIZONTAL, -1, nil, &reqW, nil, nil)
        }
        if vertical {
            // Measure height with the horizontal natural size (or -1 if not
            // fixed horizontally) so wrapping text gets the right height.
            let forWidth: gint = horizontal ? reqW : -1
            gtk_widget_measure(widget, GTK_ORIENTATION_VERTICAL, forWidth, nil, &reqH, nil, nil)
        }
        if reqW >= 0 || reqH >= 0 {
            gtk_widget_set_size_request(widget, reqW, reqH)
        }
        return opaqueFromWidget(widget)
    }
}

// MARK: - contextMenu GTK extension

extension ContextMenuView: GTKRendersChildrenUntracked, GTKRenderable, GTKDescribable {
    public func gtkDescribeNode() -> GTK4DescriptorNode {
        // Without the menu's items: it can't be opened during a drag.
        var node = GTK4DescriptorNode(kind: .composite, typeName: "ContextMenuView",
                                      children: [gtkDescribeView(content)])
        node.isEnoughOnlyDuringDrag = true
        return node
    }

    public func gtkCreateWidget() -> OpaquePointer {
        let widget = widgetFromOpaque(gtkRenderView(content))

        // Build GMenu model + action group reusing the existing Menu pattern
        let actionGroup = g_simple_action_group_new()!
        let menuModel = gtk_swift_menu_new()!
        let actionBox = MenuActionBox()
        var actionIndex = 0

        gtkBuildMenuModel(elements: menuElements, menu: menuModel,
                          actionGroup: actionGroup, actionBox: actionBox,
                          actionIndex: &actionIndex)

        // Create popover menu from the model
        let popover = gtk_swift_popover_menu_new_from_model(menuModel)!
        gtkAttachPopover(popover, to: widget)

        // Attach action group to the content widget so menu items can resolve actions
        gtk_swift_widget_insert_action_group(widget, "menu", gpointer(actionGroup))

        // Attach actionBox for lifetime management
        let retained = Unmanaged.passRetained(actionBox).toOpaque()
        let gobject = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
        g_object_set_data_full(gobject, "gtk-swift-context-actions", retained,
            { userData in Unmanaged<MenuActionBox>.fromOpaque(userData!).release() })

        // Right-click gesture (button 3) to show the popover at click position
        let gesture = gtk_gesture_click_new()!
        gtk_swift_gesture_single_set_button(gesture, 3)
        let popoverBox = Unmanaged.passRetained(DoubleDoubleClosureBox { x, y in
            gtk_swift_popover_set_pointing_to(popover, Int32(x), Int32(y), 1, 1)
            gtk_swift_popover_popup(popover)
        }).toOpaque()
        g_signal_connect_data(
            gpointer(gesture), "pressed",
            unsafeBitCast({ (_: gpointer?, _: gint, x: Double, y: Double, ud: gpointer?) in
                guard let ud = ud else { return }
                Unmanaged<DoubleDoubleClosureBox>.fromOpaque(ud).takeUnretainedValue().closure(x, y)
            } as @convention(c) (gpointer?, gint, Double, Double, gpointer?) -> Void,
            to: GCallback.self),
            popoverBox,
            { (data: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                guard let data = data else { return }
                Unmanaged<DoubleDoubleClosureBox>.fromOpaque(data).release()
            },
            GConnectFlags(rawValue: 0)
        )
        gtk_swift_add_gesture(widget, gesture)
        // The right-click affordance is a pointer target — keep it visible
        // to the frame wrappers' interactive-subtree scan.
        gtkMarkInteractive(widget)

        return opaqueFromWidget(widget)
    }
}

// MARK: - onChange GTK extension

/// The value an `.onChange` view had in the last build. Boxed, so a missing
/// one isn't taken for a nil value.
private struct GTKOnChangePrevious<V> { let value: V }

/// Run `action` with the old value if `value` changed since this view's last
/// build. The old value is kept by the view's identity in its host's pass,
/// so other hosts' rebuilds and views coming or going don't mix it up.
/// Outside a pass, core's order-keyed values are used.
private func gtkFireOnChange<V: Equatable>(_ type: Any.Type, _ value: V, _ action: (V, V) -> Void) {
    guard let lifecycle = gtkCurrentPassLifecycle(), let identity = lifecycle.recorder.record(type) else {
        return gtkTrackOwnReads { _ = onChangeCheckAndFireTwoArg(value: value, action: action) }
    }
    // Two views claiming one identity can't be told apart: compare neither.
    let previous = lifecycle.recorder.timesRecorded(identity) == 1
        ? lifecycle.restorable.value(GTKOnChangePrevious<V>.self, for: identity) : nil
    lifecycle.restorable.set(GTKOnChangePrevious(value: value), for: identity)
    gtkTrackOwnReads {
        if let previous, previous.value != value { action(previous.value, value) }
    }
}

extension OnChangeView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        gtkFireOnChange(Self.self, value) { _, new in action(new) }
        return gtkRenderView(content)
    }
}

extension OnChangeTwoArgView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        gtkFireOnChange(Self.self, value, action)
        return gtkRenderView(content)
    }
}

// MARK: - Appearance modifier GTK extensions

extension HiddenView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let inner = widgetFromOpaque(gtkRenderView(content))
        // Wrap in a GtkBox so that the hidden opacity lives on a separate
        // widget from any .opacity() modifier applied to the content.
        // This prevents .hidden().opacity(0.5) from making the view visible.
        let wrapper = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
        gtk_box_append(boxPointer(wrapper), inner)
        // Preserve layout space (unlike gtk_widget_set_visible(0) which
        // collapses layout). Opacity on the wrapper is independent of
        // any opacity on the content widget.
        gtk_widget_set_opacity(wrapper, 0)
        // Block all interaction: pointer, keyboard focus, and sensitivity
        gtk_widget_set_can_target(wrapper, 0)
        gtk_widget_set_can_focus(wrapper, 0)
        gtk_widget_set_sensitive(wrapper, 0)
        // Propagate expand flags from content
        gtk_widget_set_hexpand(wrapper, gtk_widget_get_hexpand(inner))
        gtk_widget_set_vexpand(wrapper, gtk_widget_get_vexpand(inner))
        return opaqueFromWidget(wrapper)
    }
}

extension BlurView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let widget = widgetFromOpaque(gtkRenderView(content))
        if radius > 0 {
            applyCSSToWidget(widget, properties: "filter: blur(\(radius)px);")
        }
        return opaqueFromWidget(widget)
    }
}

// MARK: - Style modifier GTK extensions

extension ButtonStyleModifier: GTKRendersChildrenUntracked, GTKRenderable, GTKDescribable {
    /// Described like `.accessibilityIdentifier`, so a button inside is kept
    /// and refreshed in place while the style is unchanged: an opaque leaf
    /// rebuilt it on every update, which lost a press or activation in
    /// progress. A changed style plans an update, and the full rebuild
    /// applies it. The content is described in the style's environment.
    public func gtkDescribeNode() -> GTK4DescriptorNode {
        let previous = getCurrentEnvironment()
        var env = previous
        env.buttonStyle = style
        setCurrentEnvironment(env)
        defer { setCurrentEnvironment(previous) }
        return GTK4DescriptorNode(
            kind: .widgetProperty, typeName: "ButtonStyleModifier",
            props: .widgetProperty(GTK4WidgetPropertyDescriptor(value: .buttonStyle(style))),
            children: [gtkDescribeView(content)])
    }

    public func gtkCreateWidget() -> OpaquePointer {
        var env = getCurrentEnvironment()
        env.buttonStyle = style
        let prev = getCurrentEnvironment()
        setCurrentEnvironment(env)
        let widget = gtkRenderView(content)
        setCurrentEnvironment(prev)
        return widget
    }
}

extension ToggleStyleModifier: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        var env = getCurrentEnvironment()
        env.toggleStyle = style
        let prev = getCurrentEnvironment()
        setCurrentEnvironment(env)
        let widget = gtkRenderView(content)
        setCurrentEnvironment(prev)
        return widget
    }
}

extension TextFieldStyleModifier: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        var env = getCurrentEnvironment()
        env.textFieldStyle = style
        let prev = getCurrentEnvironment()
        setCurrentEnvironment(env)
        let widget = gtkRenderView(content)
        setCurrentEnvironment(prev)
        return widget
    }
}

// MARK: - Gesture GTK extensions

/// The widget a gesture on `content` goes on.
/// A disabled control hears no events, but a gesture around it does: it gets
/// a box of its own.
private func gtkGestureTarget(_ content: OpaquePointer) -> UnsafeMutablePointer<GtkWidget> {
    var target = widgetFromOpaque(content)
    if getCurrentEnvironment().isEnabled, gtk_widget_get_sensitive(target) == 0 {
        let control = target
        target = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
        gtk_widget_set_hexpand(target, gtk_widget_get_hexpand(control))
        gtk_widget_set_vexpand(target, gtk_widget_get_vexpand(control))
        gtk_widget_set_halign(target, gtk_widget_get_halign(control))
        gtk_widget_set_valign(target, gtk_widget_get_valign(control))
        gtkMarkLayoutTraitsPassthrough(target)
        gtk_box_append(boxPointer(target), control)
    }
    // The rendered content may be a hit-transparent layout wrapper
    // (gtkMarkLayoutTransparent); an attached gesture needs its widget
    // to be a pointer target again (approximates SwiftUI .contentShape).
    gtkMarkInteractive(target)
    return target
}

/// Box for tap gesture that carries the required tap count.
private class TapClosureBox {
    let requiredCount: Int
    let action: () -> Void
    init(count: Int, action: @escaping () -> Void) {
        self.requiredCount = count
        self.action = action
    }
}

extension TapGestureView: GTKRendersChildrenUntracked, GTKRenderable, GTKDescribable {
    public func gtkDescribeNode() -> GTK4DescriptorNode {
        // Transparent wrapper: describe content so sibling Canvas nodes
        // participate in the narrow mutation path. This preserves gesture
        // widgets across state-driven redraws.
        let childDescriptor = gtkDescribeView(content)
        return GTK4DescriptorNode(
            kind: .composite,
            typeName: "TapGestureView",
            children: [childDescriptor]
        )
    }

    public func gtkCreateWidget() -> OpaquePointer {
        let widget = gtkGestureTarget(gtkRenderView(content))
        // A gesture inside `.disabled(true)` doesn't run.
        guard getCurrentEnvironment().isEnabled else { return opaqueFromWidget(widget) }
        let gesture = gtk_gesture_click_new()!

        let boundAction = bindActionToCurrentEnvironment(action)
        let box = Unmanaged.passRetained(TapClosureBox(count: count, action: boundAction)).toOpaque()
        g_signal_connect_data(
            gpointer(gesture),
            "pressed",
            unsafeBitCast({ (_: gpointer?, nPress: gint, _: gdouble, _: gdouble, userData: gpointer?) in
                let box = Unmanaged<TapClosureBox>.fromOpaque(userData!).takeUnretainedValue()
                if Int(nPress) == box.requiredCount {
                    box.action()
                }
            } as @convention(c) (gpointer?, gint, gdouble, gdouble, gpointer?) -> Void, to: GCallback.self),
            box,
            { (userData: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                Unmanaged<TapClosureBox>.fromOpaque(userData!).release()
            },
            GConnectFlags(rawValue: 0)
        )

        gtk_swift_add_gesture(widget, gesture)
        return opaqueFromWidget(widget)
    }
}

extension LongPressGestureView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let widget = gtkGestureTarget(gtkRenderView(content))
        guard getCurrentEnvironment().isEnabled else { return opaqueFromWidget(widget) }  // see TapGestureView
        let gesture = gtk_gesture_long_press_new()!

        let boundAction = bindActionToCurrentEnvironment(action)
        // GTK's own delay is 0.5 s, times a factor from 0.5 to 2.
        let factor = minimumDuration / 0.5
        guard (0.5...2).contains(factor) else {
            GTKLongPressTimer(seconds: minimumDuration, action: boundAction).attach(to: gesture)
            gtk_swift_add_gesture(widget, gesture)
            return opaqueFromWidget(widget)
        }
        g_object_set_double(gpointer(gesture), "delay-factor", factor)

        let box = Unmanaged.passRetained(ClosureBox(boundAction)).toOpaque()
        g_signal_connect_data(
            gpointer(gesture),
            "pressed",
            unsafeBitCast({ (_: gpointer?, _: gdouble, _: gdouble, userData: gpointer?) in
                let box = Unmanaged<ClosureBox>.fromOpaque(userData!).takeUnretainedValue()
                box.closure()
            } as @convention(c) (gpointer?, gdouble, gdouble, gpointer?) -> Void, to: GCallback.self),
            box,
            { (userData: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                Unmanaged<ClosureBox>.fromOpaque(userData!).release()
            },
            GConnectFlags(rawValue: 0)
        )

        gtk_swift_add_gesture(widget, gesture)
        return opaqueFromWidget(widget)
    }
}

/// Times a long press that GTK can't: shorter than 0.25 s or longer than 1 s.
/// As in GTK's, letting go or moving too far ends it.
private final class GTKLongPressTimer {
    private let milliseconds: guint
    private let action: () -> Void
    private var source: guint = 0
    /// Where the press began.
    private var origin = (x: 0.0, y: 0.0)

    init(seconds: Double, action: @escaping () -> Void) {
        milliseconds = guint((min(max(seconds, 0), 1_000_000) * 1000).rounded())
        self.action = action
    }

    deinit { stop() }

    /// The gesture's handlers hold the timer.
    func attach(to gesture: OpaquePointer) {
        typealias Handler = @convention(c) (gpointer?, gpointer?, gpointer?) -> Void
        let begin: Handler = { gesture, sequence, timer in
            Unmanaged<GTKLongPressTimer>.fromOpaque(timer!).takeUnretainedValue()
                .start(at: GTKLongPressTimer.point(of: gesture, sequence))
        }
        let update: Handler = { gesture, sequence, timer in
            Unmanaged<GTKLongPressTimer>.fromOpaque(timer!).takeUnretainedValue()
                .moved(to: GTKLongPressTimer.point(of: gesture, sequence),
                       in: gtk_event_controller_get_widget(OpaquePointer(gesture!)))
        }
        let end: Handler = { _, _, timer in
            Unmanaged<GTKLongPressTimer>.fromOpaque(timer!).takeUnretainedValue().stop()
        }
        for (signal, handler) in [("begin", begin), ("update", update), ("end", end), ("cancel", end)] {
            g_signal_connect_data(gpointer(gesture), signal, unsafeBitCast(handler, to: GCallback.self),
                                  Unmanaged.passRetained(self).toOpaque(),
                                  { timer, _ in Unmanaged<GTKLongPressTimer>.fromOpaque(timer!).release() },
                                  GConnectFlags(rawValue: 0))
        }
    }

    private static func point(of gesture: gpointer?, _ sequence: gpointer?) -> (x: Double, y: Double) {
        var x = 0.0, y = 0.0
        gtk_gesture_get_point(OpaquePointer(gesture!), sequence.map { OpaquePointer($0) }, &x, &y)
        return (x, y)
    }

    private func moved(to point: (x: Double, y: Double), in widget: UnsafeMutablePointer<GtkWidget>?) {
        if gtk_drag_check_threshold(widget, gint(origin.x), gint(origin.y), gint(point.x), gint(point.y)) != 0 { stop() }
    }

    private func start(at point: (x: Double, y: Double)) {
        stop()
        origin = point
        source = g_timeout_add(milliseconds, { timer in
            let timer = Unmanaged<GTKLongPressTimer>.fromOpaque(timer!).takeUnretainedValue()
            timer.source = 0
            timer.action()
            return 0 // G_SOURCE_REMOVE
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    private func stop() {
        if source != 0 { g_source_remove(source) }
        source = 0
    }
}

/// Tell the view hosts when `gesture` starts and stops dragging.
/// "end" and "cancel" both stop it, and so does the gesture's destruction, so
/// a drag whose widget goes away mid-sequence can't stay registered.
private func gtkTrackDrag(_ gesture: OpaquePointer, state: GTKDragState) {
    typealias Handler = @convention(c) (gpointer?, gpointer?, gpointer?) -> Void
    let begin: Handler = { gesture, _, _ in
        guard let gesture, let id = gtkDragID(gesture),
              let widget = gtk_event_controller_get_widget(OpaquePointer(gesture)) else { return }
        GTKViewHost.beginDrag(id, widget: widget)
    }
    let end: Handler = { gesture, _, _ in
        guard let gesture, let id = gtkDragID(gesture) else { return }
        GTKViewHost.endDrag(id)
    }
    let gobject = UnsafeMutableRawPointer(gesture).assumingMemoryBound(to: GObject.self)
    g_object_set_data_full(gobject, gtkSwiftDragStateKey, Unmanaged.passRetained(state).toOpaque()) { raw in
        let state = Unmanaged<GTKDragState>.fromOpaque(raw!).takeRetainedValue()
        GTKViewHost.endDrag(ObjectIdentifier(state))
    }
    for (signal, handler) in [("begin", begin), ("end", end), ("cancel", end)] {
        g_signal_connect_data(gpointer(gesture), signal,
                              unsafeBitCast(handler, to: GCallback.self),
                              nil, nil, GConnectFlags(rawValue: 0))
    }
}

private let gtkSwiftDragStateKey = "gtk-swift-drag-state"

private func gtkDragID(_ gesture: gpointer) -> ObjectIdentifier? {
    g_object_get_data(gesture.assumingMemoryBound(to: GObject.self), gtkSwiftDragStateKey)
        .map { ObjectIdentifier(Unmanaged<GTKDragState>.fromOpaque($0).takeUnretainedValue()) }
}

/// Mutable state for tracking drag start location across GTK signal callbacks.
private class GTKDragState {
    var startX: Double = 0
    var startY: Double = 0
    var dragStarted = false
}

extension DragGestureView: GTKRendersChildrenUntracked, GTKRenderable, GTKDescribable {
    public func gtkDescribeNode() -> GTK4DescriptorNode {
        // Transparent wrapper: describe content so Canvas (and other
        // describable children) participate in the narrow mutation path.
        // This preserves the gesture widget across state-driven redraws.
        let childDescriptor = gtkDescribeView(content)
        return GTK4DescriptorNode(
            kind: .composite,
            typeName: "DragGestureView",
            children: [childDescriptor]
        )
    }

    public func gtkCreateWidget() -> OpaquePointer {
        let widget = gtkGestureTarget(gtkRenderView(content))
        guard getCurrentEnvironment().isEnabled else { return opaqueFromWidget(widget) }  // see TapGestureView
        let gesture = gtk_gesture_drag_new()!

        let dragState = GTKDragState()
        gtkTrackDrag(gesture, state: dragState)

        if let onChanged = onChanged {
            let boundOnChanged = bindActionToCurrentEnvironment(onChanged)
            let state = dragState
            let minimumDistance = self.minimumDistance
            let box = Unmanaged.passRetained(DoubleDoubleClosureBox { offsetX, offsetY in
                if !state.dragStarted {
                    let distance = hypot(offsetX, offsetY)
                    guard distance >= minimumDistance else { return }
                    state.dragStarted = true
                }
                let value = DragGestureValue(
                    startLocation: (x: state.startX, y: state.startY),
                    location: (x: state.startX + offsetX, y: state.startY + offsetY),
                    translation: (width: offsetX, height: offsetY)
                )
                boundOnChanged(value)
            }).toOpaque()

            // drag-begin: record start position
            let beginBox = Unmanaged.passRetained(DoubleDoubleClosureBox { x, y in
                state.startX = x
                state.startY = y
                state.dragStarted = false
            }).toOpaque()
            g_signal_connect_data(
                gpointer(gesture),
                "drag-begin",
                unsafeBitCast({ (_: gpointer?, x: gdouble, y: gdouble, userData: gpointer?) in
                    Unmanaged<DoubleDoubleClosureBox>.fromOpaque(userData!).takeUnretainedValue().closure(x, y)
                } as @convention(c) (gpointer?, gdouble, gdouble, gpointer?) -> Void, to: GCallback.self),
                beginBox,
                { (userData: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                    Unmanaged<DoubleDoubleClosureBox>.fromOpaque(userData!).release()
                },
                GConnectFlags(rawValue: 0)
            )

            // drag-update: fire onChanged
            g_signal_connect_data(
                gpointer(gesture),
                "drag-update",
                unsafeBitCast({ (_: gpointer?, offsetX: gdouble, offsetY: gdouble, userData: gpointer?) in
                    Unmanaged<DoubleDoubleClosureBox>.fromOpaque(userData!).takeUnretainedValue().closure(offsetX, offsetY)
                } as @convention(c) (gpointer?, gdouble, gdouble, gpointer?) -> Void, to: GCallback.self),
                box,
                { (userData: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                    Unmanaged<DoubleDoubleClosureBox>.fromOpaque(userData!).release()
                },
                GConnectFlags(rawValue: 0)
            )
        }

        if let onEnded = onEnded {
            let boundOnEnded = bindActionToCurrentEnvironment(onEnded)
            let state = dragState
            let minimumDistance = self.minimumDistance
            // If no onChanged handler registered drag-begin, we need to capture start here too.
            if self.onChanged == nil {
                let beginBox = Unmanaged.passRetained(DoubleDoubleClosureBox { x, y in
                    state.startX = x
                    state.startY = y
                    state.dragStarted = false
                }).toOpaque()
                g_signal_connect_data(
                    gpointer(gesture),
                    "drag-begin",
                    unsafeBitCast({ (_: gpointer?, x: gdouble, y: gdouble, userData: gpointer?) in
                        Unmanaged<DoubleDoubleClosureBox>.fromOpaque(userData!).takeUnretainedValue().closure(x, y)
                    } as @convention(c) (gpointer?, gdouble, gdouble, gpointer?) -> Void, to: GCallback.self),
                    beginBox,
                    { (userData: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                        Unmanaged<DoubleDoubleClosureBox>.fromOpaque(userData!).release()
                    },
                    GConnectFlags(rawValue: 0)
                )
            }

            let endBox = Unmanaged.passRetained(DoubleDoubleClosureBox { offsetX, offsetY in
                if !state.dragStarted {
                    let distance = hypot(offsetX, offsetY)
                    guard distance >= minimumDistance else { return }
                    state.dragStarted = true
                }
                let value = DragGestureValue(
                    startLocation: (x: state.startX, y: state.startY),
                    location: (x: state.startX + offsetX, y: state.startY + offsetY),
                    translation: (width: offsetX, height: offsetY)
                )
                boundOnEnded(value)
            }).toOpaque()
            g_signal_connect_data(
                gpointer(gesture),
                "drag-end",
                unsafeBitCast({ (_: gpointer?, offsetX: gdouble, offsetY: gdouble, userData: gpointer?) in
                    Unmanaged<DoubleDoubleClosureBox>.fromOpaque(userData!).takeUnretainedValue().closure(offsetX, offsetY)
                } as @convention(c) (gpointer?, gdouble, gdouble, gpointer?) -> Void, to: GCallback.self),
                endBox,
                { (userData: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                    Unmanaged<DoubleDoubleClosureBox>.fromOpaque(userData!).release()
                },
                GConnectFlags(rawValue: 0)
            )
        }

        gtk_swift_add_gesture(widget, gesture)
        return opaqueFromWidget(widget)
    }
}

// MARK: - Animation & Transform GTK extensions

/// GObject data keys for storing animatable state on widgets.
private let gtkSwiftOffsetXKey = "gtk-swift-offset-x"
private let gtkSwiftOffsetYKey = "gtk-swift-offset-y"
private let gtkSwiftScaleXKey = "gtk-swift-scale-x"
private let gtkSwiftScaleYKey = "gtk-swift-scale-y"
private let gtkSwiftRotationKey = "gtk-swift-rotation"

/// Box for storing a Double in GObject data without losing 0.0 as nil.
private final class WidgetDoubleBox {
    let value: Double
    init(_ value: Double) { self.value = value }
}

/// Store a Double value on a widget via GObject data (bit-pattern encoded).
private func setWidgetDouble(_ widget: UnsafeMutablePointer<GtkWidget>, key: String, value: Double) {
    let gobject = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
    let retained = Unmanaged.passRetained(WidgetDoubleBox(value)).toOpaque()
    g_object_set_data_full(gobject, key, retained) { userData in
        Unmanaged<WidgetDoubleBox>.fromOpaque(userData!).release()
    }
}

/// Read a Double value from a widget via GObject data.
func getWidgetDouble(_ widget: UnsafeMutablePointer<GtkWidget>, key: String) -> Double? {
    let gobject = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
    guard let raw = g_object_get_data(gobject, key) else { return nil }
    return Unmanaged<WidgetDoubleBox>.fromOpaque(raw).takeUnretainedValue().value
}

/// Build a combined CSS transform string from offset, scale, and rotation values.
/// Order: translate → rotate → scale (matches CSS transform application order).
func buildTransformCSS(offsetX: Double, offsetY: Double, scaleX: Double, scaleY: Double, rotation: Double = 0) -> String {
    var parts: [String] = []
    if offsetX != 0 || offsetY != 0 {
        parts.append("translate(\(Int(offsetX))px, \(Int(offsetY))px)")
    }
    if rotation != 0 {
        parts.append("rotate(\(rotation)deg)")
    }
    if scaleX != 1 || scaleY != 1 {
        parts.append("scale(\(scaleX), \(scaleY))")
    }
    guard !parts.isEmpty else { return "" }
    return "transform: \(parts.joined(separator: " "));"
}

extension OpacityView: GTKRendersChildrenUntracked, GTKRenderable, GTKDescribable {
    public func gtkDescribeNode() -> GTK4DescriptorNode {
        GTK4DescriptorNode(
            kind: .opacity, typeName: "OpacityView",
            props: .opacity(GTK4OpacityDescriptor(opacity: opacity)),
            children: [gtkDescribeView(content)])
    }

    public func gtkCreateWidget() -> OpaquePointer {
        let widget = widgetFromOpaque(gtkRenderView(content))
        gtk_widget_set_opacity(widget, opacity)
        return opaqueFromWidget(widget)
    }
}

extension OffsetView: GTKRendersChildrenUntracked, GTKRenderable, GTKDescribable {
    public func gtkDescribeNode() -> GTK4DescriptorNode {
        GTK4DescriptorNode(
            kind: .offset, typeName: "OffsetView",
            props: .offset(GTK4OffsetDescriptor(x: x, y: y)),
            children: [gtkDescribeView(content)])
    }

    public func gtkCreateWidget() -> OpaquePointer {
        let widget = widgetFromOpaque(gtkRenderView(content))
        setWidgetDouble(widget, key: gtkSwiftOffsetXKey, value: x)
        setWidgetDouble(widget, key: gtkSwiftOffsetYKey, value: y)
        if x != 0 || y != 0 {
            let scaleX = getWidgetDouble(widget, key: gtkSwiftScaleXKey) ?? 1
            let scaleY = getWidgetDouble(widget, key: gtkSwiftScaleYKey) ?? 1
            let rotation = getWidgetDouble(widget, key: gtkSwiftRotationKey) ?? 0
            applyCSSToWidget(widget, properties: buildTransformCSS(offsetX: x, offsetY: y, scaleX: scaleX, scaleY: scaleY, rotation: rotation))
        }
        return opaqueFromWidget(widget)
    }
}

extension ScaleEffectView: GTKRendersChildrenUntracked, GTKRenderable, GTKDescribable {
    public func gtkDescribeNode() -> GTK4DescriptorNode {
        GTK4DescriptorNode(
            kind: .scale, typeName: "ScaleEffectView",
            props: .scale(GTK4ScaleDescriptor(scaleX: scaleX, scaleY: scaleY)),
            children: [gtkDescribeView(content)])
    }

    public func gtkCreateWidget() -> OpaquePointer {
        let widget = widgetFromOpaque(gtkRenderView(content))
        setWidgetDouble(widget, key: gtkSwiftScaleXKey, value: scaleX)
        setWidgetDouble(widget, key: gtkSwiftScaleYKey, value: scaleY)
        if scaleX != 1 || scaleY != 1 {
            let offsetX = getWidgetDouble(widget, key: gtkSwiftOffsetXKey) ?? 0
            let offsetY = getWidgetDouble(widget, key: gtkSwiftOffsetYKey) ?? 0
            let rotation = getWidgetDouble(widget, key: gtkSwiftRotationKey) ?? 0
            applyCSSToWidget(widget, properties: buildTransformCSS(offsetX: offsetX, offsetY: offsetY, scaleX: scaleX, scaleY: scaleY, rotation: rotation))
        }
        return opaqueFromWidget(widget)
    }
}

extension AnimatedView: GTKRendersChildrenUntracked, GTKRenderable, GTKDescribable {
    public func gtkDescribeNode() -> GTK4DescriptorNode {
        let props: GTK4DescriptorProps
        if let anim = animation {
            props = .animated(GTK4AnimatedDescriptor(
                curve: String(describing: anim.curve),
                duration: anim.duration))
        } else {
            props = .none
        }
        return GTK4DescriptorNode(
            kind: .animated, typeName: "AnimatedView",
            props: props,
            children: [gtkDescribeView(content)])
    }

    public func gtkCreateWidget() -> OpaquePointer {
        let widget = widgetFromOpaque(gtkRenderView(content))
        if let animation = animation ?? getCurrentAnimation() {
            let timing: String
            switch animation.curve {
            case .linear:    timing = "linear"
            case .easeIn:    timing = "ease-in"
            case .easeOut:   timing = "ease-out"
            case .easeInOut: timing = "ease-in-out"
            case .spring:    timing = "cubic-bezier(0.5, 1.8, 0.3, 0.8)"
            }
            let duration = String(format: "%.2f", animation.duration)
            applyCSSToWidget(widget, properties: "transition: all \(duration)s \(timing);")
        }
        return opaqueFromWidget(widget)
    }
}

// MARK: - OnAppear / OnDisappear GTK extensions

/// An `onAppear` that a host's pass decided to run (#173): it runs once the
/// view's widget is on screen, so a view rendered into a page that isn't
/// shown yet (an unselected tab) waits until it is. Holds the widget until
/// then.
private final class GTKAppearWhenMapped {
    let widget: UnsafeMutablePointer<GtkWidget>
    let action: () -> Void
    /// In a lazy row: once the row's appearance ends, this doesn't run
    /// (#219).
    let epoch: GTKAppearanceEpoch?
    /// In a lazy row: the view, for the row's record of what appeared.
    private let key: GTKRowViewKey?
    private var fired = false

    init(widget: UnsafeMutablePointer<GtkWidget>, action: @escaping () -> Void,
         epoch: GTKAppearanceEpoch?, key: GTKRowViewKey?) {
        self.widget = widget
        self.action = action
        self.epoch = epoch
        self.key = key
        g_object_ref(gpointer(widget))
    }

    deinit { g_object_unref(gpointer(widget)) }

    func run() {
        // In a lazy row: when the row's record says the view appeared, the
        // same record its `onDisappear` goes by (#285).
        if let epoch, let key {
            epoch.whenAppeared(key) { [self] in fire() }
            return
        }
        if gtk_widget_get_mapped(widget) != 0 {
            fire()
            return
        }
        // Replaced before it was ever shown: nothing appears.
        guard gtk_widget_get_parent(widget) != nil else { return }
        let box = Unmanaged.passRetained(self).toOpaque()
        g_signal_connect_data(
            gpointer(widget),
            "map",
            unsafeBitCast({ (_: gpointer?, userData: gpointer?) in
                Unmanaged<GTKAppearWhenMapped>.fromOpaque(userData!).takeUnretainedValue().fire()
            } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self),
            box,
            { (userData: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                Unmanaged<GTKAppearWhenMapped>.fromOpaque(userData!).release()
            },
            GConnectFlags(rawValue: 0)
        )
    }

    private func fire() {
        guard !fired, epoch?.ended != true else { return }
        fired = true
        action()
    }
}

extension OnAppearView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let widget = widgetFromOpaque(gtkRenderView(content))

        // Inside a host's pass, fire only when this view's identity is new
        // (#173); the host runs it once the pass's widgets are in place. In
        // a lazy row's pass, the row runs it once the row is shown (#218).
        if let lifecycle = gtkCurrentPassLifecycle() {
            let identity = lifecycle.recorder.record(Self.self)
            let key = gtkWatchRowView(widget, in: lifecycle, identity: identity)
            let appear = GTKAppearWhenMapped(widget: widget, action: bindActionToCurrentEnvironment(action),
                                             epoch: lifecycle.rowAppearance?.epoch, key: key)
            if lifecycle.appearance.registerAppear(appear.run, for: identity) {
                return opaqueFromWidget(widget)
            }
        }

        // Outside a pass (a lazy row bound later, say): the previous
        // behavior. During a rebuild, the ViewHost container is already mapped.
        // Skip attaching the signal since the appear already happened.
        let isRebuild: Bool
        if let host = GTKViewHost.getCurrentRebuilding() {
            isRebuild = gtk_widget_get_mapped(host.container) != 0
        } else {
            isRebuild = false
        }

        if !isRebuild {
            let boundAction = bindActionToCurrentEnvironment(action)
            let box = Unmanaged.passRetained(ClosureBox(boundAction)).toOpaque()
            g_signal_connect_data(
                gpointer(widget),
                "map",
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
        }

        return opaqueFromWidget(widget)
    }
}

/// In a lazy row: record `widget` as the newest of its view (by
/// `identity`'s path in `lifecycle`), and, when it is mapped, that the view
/// appeared in the row's current stretch. Returns the view's key; nil
/// outside a lazy row.
private func gtkWatchRowView(_ widget: UnsafeMutablePointer<GtkWidget>, in lifecycle: GTKLifecycle,
                             identity: ViewIdentity?) -> GTKRowViewKey? {
    guard let row = lifecycle.rowAppearance, let identity else { return nil }
    let key = GTKRowViewKey(lifecycle: ObjectIdentifier(lifecycle), path: identity.path)
    row.epoch.rendered(key, as: widget)
    let watch = Unmanaged.passRetained(GTKRowViewWatch(row: row, key: key)).toOpaque()
    g_signal_connect_data(
        gpointer(widget), "map",
        unsafeBitCast({ (w: gpointer?, userData: gpointer?) in
            guard let w else { return }
            let watch = Unmanaged<GTKRowViewWatch>.fromOpaque(userData!).takeUnretainedValue()
            watch.row?.epoch.mapped(UnsafeMutableRawPointer(w).assumingMemoryBound(to: GtkWidget.self),
                                    of: watch.key)
        } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self),
        watch,
        { (userData: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
            Unmanaged<GTKRowViewWatch>.fromOpaque(userData!).release()
        },
        GConnectFlags(rawValue: 0))
    return key
}

private final class GTKRowViewWatch {
    weak var row: GTKRowAppearance?
    let key: GTKRowViewKey
    init(row: GTKRowAppearance, key: GTKRowViewKey) {
        self.row = row
        self.key = key
    }
}

/// Holds the disappear callback and a reference to the host container
/// for distinguishing rebuild unmaps from real disappears.
private class DisappearBox {
    let action: () -> Void
    let hostContainer: UnsafeMutablePointer<GtkWidget>?
    init(action: @escaping () -> Void, hostContainer: UnsafeMutablePointer<GtkWidget>?) {
        self.action = action
        self.hostContainer = hostContainer
    }
}

extension OnDisappearView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let widget = widgetFromOpaque(gtkRenderView(content))

        // Inside a host's pass, fire when this view's identity goes away or
        // its host does (#173), not when a rebuild unmaps the widget. In a
        // lazy row's pass, also when the row is hidden (#218).
        if let lifecycle = gtkCurrentPassLifecycle() {
            let identity = lifecycle.recorder.record(Self.self)
            var disappear = bindActionToCurrentEnvironment(action)
            // In a lazy row: only if the row's record says the view
            // appeared in this stretch, the record its `onAppear` goes by.
            // A view never on screen (the row scrolled out before its
            // widget was mapped, or on a tab not selected) didn't appear,
            // so it doesn't disappear (#285).
            if let key = gtkWatchRowView(widget, in: lifecycle, identity: identity),
               let epoch = lifecycle.rowAppearance?.epoch {
                let action = disappear
                disappear = { if epoch.hasAppeared(key) { action() } }
            }
            if lifecycle.appearance.registerDisappear(disappear, for: identity) {
                return opaqueFromWidget(widget)
            }
        }

        // Outside a pass: the previous behavior, on unmap.

        let hostContainer: UnsafeMutablePointer<GtkWidget>?
        if let host = GTKViewHost.getCurrentRebuilding() {
            hostContainer = host.container
        } else {
            hostContainer = nil
        }

        let boundAction = bindActionToCurrentEnvironment(action)
        let box = Unmanaged.passRetained(
            DisappearBox(action: boundAction, hostContainer: hostContainer)
        ).toOpaque()
        g_signal_connect_data(
            gpointer(widget),
            "unmap",
            unsafeBitCast({ (_: gpointer?, userData: gpointer?) in
                let box = Unmanaged<DisappearBox>.fromOpaque(userData!).takeUnretainedValue()
                // If the host container is still mapped, this is a rebuild — suppress.
                if let container = box.hostContainer,
                   gtk_widget_get_mapped(container) != 0 {
                    return
                }
                box.action()
            } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self),
            box,
            { (userData: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                Unmanaged<DisappearBox>.fromOpaque(userData!).release()
            },
            GConnectFlags(rawValue: 0)
        )

        return opaqueFromWidget(widget)
    }
}

// MARK: - Sheet GTK extension

/// The question of a rendered `dismissalConfirmationDialog`, on its widget:
/// with the binding of the view on screen, wherever in the sheet it is.
private final class GTKDismissalQuestion {
    let configuration: DismissalConfirmationConfiguration
    init(_ configuration: DismissalConfirmationConfiguration) { self.configuration = configuration }

    private static let key = "swift-dismissal-question"

    func attach(to widget: UnsafeMutablePointer<GtkWidget>) {
        g_object_set_data_full(UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self), Self.key,
                               Unmanaged.passRetained(self).toOpaque()) {
            Unmanaged<GTKDismissalQuestion>.fromOpaque($0!).release()
        }
    }

    /// The first one in `widget`.
    static func find(in widget: UnsafeMutablePointer<GtkWidget>) -> GTKDismissalQuestion? {
        gtkFirstData(key, in: widget).map { Unmanaged<GTKDismissalQuestion>.fromOpaque($0).takeUnretainedValue() }
    }
}

/// Keeps a window's memory alive; the window itself may be destroyed.
private final class GTKWindowReference {
    let window: UnsafeMutablePointer<GtkWindow>
    init(_ window: UnsafeMutablePointer<GtkWindow>) {
        self.window = window
        g_object_ref(gpointer(window))
    }
    deinit { g_object_unref(gpointer(window)) }
}

/// Present a confirmation dialog directly on top of a sheet window.
private func gtkPresentConfirmationDialog(
    config: DismissalConfirmationConfiguration,
    transientFor sheetWin: UnsafeMutablePointer<GtkWindow>,
    onActualDismiss: @escaping () -> Void
) {
    let sheet = GTKWindowReference(sheetWin)
    let dialog = GTKDialog(.confirmation, .init(config), answered: { button in
        // Any button but cancel confirms: the sheet closes too.
        guard button.role != .cancel else { return }
        // Destroyed, not closed: closing asks for confirmation again.
        // `onActualDismiss` only resets the state (#460). Does nothing if
        // the app has dismissed the sheet already.
        gtk_window_destroy(sheet.window)
        onActualDismiss()
    })
    let window = dialog.makeWindow(transientFor: sheetWin)
    // Its window holds the dialog. The sheet can close without an answer:
    // see gtkDestroySheetWindow.
    g_object_set_data(UnsafeMutableRawPointer(window).assumingMemoryBound(to: GObject.self),
                      gtkDismissalConfirmationKey, Unmanaged.passUnretained(dialog).toOpaque())
    GTKDialog.present(window)
}

/// One presentation of a sheet, from the view that asks for it to the end of
/// its window.
final class SheetInfo {
    let anchor: UnsafeMutablePointer<GtkWidget>
    /// Where the sheet's open state is kept (#230).
    let presentation: GTKPresentationState
    let content: GTKPresentedContent

    init(anchor: UnsafeMutablePointer<GtkWidget>, presentation: GTKPresentationState, content: GTKPresentedContent) {
        self.anchor = anchor
        self.presentation = presentation
        self.content = content
    }

    /// Whether this is still the presentation to make a window for. The
    /// window is made in an idle callback; by then the sheet may have been
    /// dismissed, or presented again with a callback of its own.
    var isCurrent: Bool {
        g_object_get_data(presentation.object, "swift-sheet-active") == Unmanaged.passUnretained(self).toOpaque()
    }

    /// Its page isn't shown any more: close the window, but it is still
    /// wanted, so open it again with the page.
    func closeUntilShown() {
        guard isCurrent, let window = g_object_get_data(presentation.object, "swift-sheet-window") else { return }
        presentation.openOnceShown { self.makeWindow(over: $0) }
        g_object_set_data(presentation.object, "swift-sheet-window", nil)
        content.closePresentations()
        gtkDestroySheetWindow(window.assumingMemoryBound(to: GtkWindow.self))
        presentation.onDismiss?()
    }

    func makeWindow(over root: UnsafeMutablePointer<GtkWindow>) {
        guard isCurrent else { return }
        gtkMakeSheetWindow(self, over: root)
    }

    /// The sheet's window is closing: reset the binding and tell the app.
    /// Once: also called for a sheet dismissed already.
    func dismissed() {
        guard isCurrent else { return }
        for key in ["swift-sheet-active", "swift-sheet-window"] {
            g_object_set_data(presentation.object, key, nil)
        }
        presentation.resetBinding?()
        content.closePresentations()
        presentation.onDismiss?()
    }

    /// `dismiss()` in the sheet: closes its window as its close button does,
    /// asking first if the content wants that. The app can keep the action
    /// and call it after the sheet went, or while another is open: it then
    /// does nothing.
    func dismiss() {
        guard isCurrent else { return }
        let window = g_object_get_data(presentation.object, "swift-sheet-window")
        if let window, askBeforeClosing(window.assumingMemoryBound(to: GtkWindow.self)) { return }
        dismissed()
        if let window { gtk_window_destroy(window.assumingMemoryBound(to: GtkWindow.self)) }
    }

    /// Show the content's `dismissalConfirmationDialog`, as it is now;
    /// false if it has none.
    func askBeforeClosing(_ window: UnsafeMutablePointer<GtkWindow>) -> Bool {
        guard let content = gtk_window_get_child(window),
              let config = GTKDismissalQuestion.find(in: content)?.configuration else { return false }
        config.isPresented.wrappedValue = true
        gtkPresentConfirmationDialog(config: config, transientFor: window, onActualDismiss: { [weak self] in
            self?.dismissed()
        })
        return true
    }
}

/// Open a sheet showing `view`. Its window is made in an idle callback, once
/// the anchor is in one.
private func gtkPresentSheet(
    _ view: any View, anchor: UnsafeMutablePointer<GtkWidget>, presentation: GTKPresentationState
) {
    g_object_ref(gpointer(anchor))
    let content = GTKPresentedContent(view, in: .sheet)
    let sheet = SheetInfo(anchor: anchor, presentation: presentation, content: content)
    // The window's close handler holds the sheet.
    content.dismiss = DismissAction { [weak sheet] in sheet?.dismiss() }
    presentation.content = content
    let info = Unmanaged.passRetained(sheet).toOpaque()
    // Open, and by which presentation: see SheetInfo.isCurrent.
    g_object_set_data(presentation.object, "swift-sheet-active", info)

    g_idle_add({ userData -> gboolean in
        let info = Unmanaged<SheetInfo>.fromOpaque(userData!).takeRetainedValue()
        defer { g_object_unref(gpointer(info.anchor)) }
        guard info.isCurrent else { return 0 }
        if !info.presentation.openWhenShown(from: info.anchor, { info.makeWindow(over: $0) }) {
            info.dismissed()
        }
        return 0
    }, info)
}

private func gtkMakeSheetWindow(_ info: SheetInfo, over root: UnsafeMutablePointer<GtkWindow>) {
    let dialog = gtk_window_new()!
    let dialogWin = windowPointer(dialog)
    gtk_window_set_modal(dialogWin, 1)
    gtk_window_set_title(dialogWin, "")
    gtk_window_set_default_size(dialogWin, 400, 300)
    gtk_window_set_transient_for(dialogWin, root)
    let content = info.content.makeWidget()
    gtk_window_set_child(dialogWin, content)
    // A NavigationStack's header bar, with its title and toolbar, as a main
    // window has it. A rebuild of the content replaces it later (GTKViewHost).
    if let titlebar = findTitlebar(in: content) {
        gtk_window_set_titlebar(dialogWin, titlebar)
    }
    // Dismissed by its own content while that was rendered.
    guard info.isCurrent else {
        gtk_window_destroy(dialogWin)
        return
    }
    info.presentation.setWindow(dialogWin, key: "swift-sheet-window")
    gtkClosePopoversBeforeParent(of: dialogWin)

    g_signal_connect_data(
        gpointer(dialog),
        "close-request",
        unsafeBitCast({ (window: gpointer?, userData: gpointer?) -> gboolean in
            let info = Unmanaged<SheetInfo>.fromOpaque(userData!).takeUnretainedValue()
            // The user's close button or Escape: the app's ways don't close
            // the window through here.
            if gtkInteractiveDismissDisabled(in: gtk_window_get_child(window!.assumingMemoryBound(to: GtkWindow.self))) {
                return 1
            }
            // Asked: the window stays open until there is an answer.
            if info.askBeforeClosing(window!.assumingMemoryBound(to: GtkWindow.self)) { return 1 }
            info.dismissed()
            return 0
        } as @convention(c) (gpointer?, gpointer?) -> gboolean, to: GCallback.self),
        Unmanaged.passRetained(info).toOpaque(),
        { (userData: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
            Unmanaged<SheetInfo>.fromOpaque(userData!).release()
        },
        GConnectFlags(rawValue: 0)
    )

    // Escape closes it as its close button does.
    gtkAttachPresentedWindowKeys(to: dialog, scope: info.content.shortcutScope,
                                 onEscape: { gtk_window_close(dialogWin) })
    gtk_window_present(dialogWin)
}

extension SheetModifierView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let widget = widgetFromOpaque(gtkRenderView(content))

        let anchor: UnsafeMutablePointer<GtkWidget>
        if let host = GTKViewHost.getCurrentRebuilding() {
            anchor = host.container
        } else {
            anchor = widget
        }
        // Whether it is open is kept by this view's identity, not on the
        // anchor, which a rebuild can recreate (#230).
        let presentation = gtkPresentationState(Self.self, anchor: anchor)
        presentation.rendered(widget)
        let gobject = presentation.object

        if !gtkTrackOwnReads({ isPresented.wrappedValue }) {
            presentation.waiting = nil
            // Dismiss active sheet if binding turned false. Also one whose
            // window doesn't exist yet: its idle callback then makes none.
            g_object_set_data(gobject, "swift-sheet-active", nil)
            if let dialogPtr = g_object_get_data(gobject, "swift-sheet-window") {
                let dialog = dialogPtr.assumingMemoryBound(to: GtkWindow.self)
                g_object_set_data(gobject, "swift-sheet-window", nil)
                presentation.content?.closePresentations()
                gtkDestroySheetWindow(dialog)
                onDismiss?()
            }
            return opaqueFromWidget(widget)
        }

        presentation.resetBinding = { [isPresented] in isPresented.wrappedValue = false }
        presentation.onDismiss = onDismiss
        // Open already: it shows this view's content from now on.
        guard g_object_get_data(gobject, "swift-sheet-active") == nil else {
            presentation.content?.update(sheetContent)
            return opaqueFromWidget(widget)
        }
        gtkPresentSheet(sheetContent, anchor: anchor, presentation: presentation)
        return opaqueFromWidget(widget)
    }
}

extension ItemSheetModifierView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let widget = widgetFromOpaque(gtkRenderView(content))

        let anchor: UnsafeMutablePointer<GtkWidget>
        if let host = GTKViewHost.getCurrentRebuilding() {
            anchor = host.container
        } else {
            anchor = widget
        }
        // Whether it is open is kept by this view's identity, not on the
        // anchor, which a rebuild can recreate (#230).
        let presentation = gtkPresentationState(Self.self, anchor: anchor)
        presentation.rendered(widget)
        let gobject = presentation.object

        guard let currentItem = gtkTrackOwnReads({ item.wrappedValue }) else {
            presentation.waiting = nil
            // Dismiss active sheet if item became nil. Also one whose
            // window doesn't exist yet: its idle callback then makes none.
            g_object_set_data(gobject, "swift-sheet-active", nil)
            if let dialogPtr = g_object_get_data(gobject, "swift-sheet-window") {
                let dialog = dialogPtr.assumingMemoryBound(to: GtkWindow.self)
                g_object_set_data(gobject, "swift-sheet-window", nil)
                presentation.content?.closePresentations()
                gtkDestroySheetWindow(dialog)
                onDismiss?()
            }
            return opaqueFromWidget(widget)
        }

        let itemContent = gtkTrackOwnReads { sheetContent(currentItem) }
        presentation.resetBinding = { [item] in item.wrappedValue = nil }
        presentation.onDismiss = onDismiss
        // Open already: it shows this item from now on. Also another item: in
        // SwiftUI on macOS (27.3.1) the sheet stays, its content keeps its
        // state, and `onDismiss` doesn't run.
        guard g_object_get_data(gobject, "swift-sheet-active") == nil else {
            presentation.content?.update(itemContent)
            return opaqueFromWidget(widget)
        }
        gtkPresentSheet(itemContent, anchor: anchor, presentation: presentation)
        return opaqueFromWidget(widget)
    }
}

// MARK: - Alert GTK extension

extension AlertModifierView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let widget = widgetFromOpaque(gtkRenderView(content))

        let anchor: UnsafeMutablePointer<GtkWidget>
        if let host = GTKViewHost.getCurrentRebuilding() {
            anchor = host.container
        } else {
            anchor = widget
        }
        // Whether it is open is kept by this view's identity, not on the
        // anchor, which a rebuild can recreate (#230).
        let presentation = gtkPresentationState(Self.self, anchor: anchor)
        presentation.rendered(widget)
        guard gtkTrackOwnReads({ isPresented.wrappedValue }) else {
            gtkDismissDialog(key: "swift-alert", presentation: presentation)
            return opaqueFromWidget(widget)
        }
        gtkPresentDialog(.alert, .init(title: title, message: message, buttons: buttons, isPresented: isPresented),
                         key: "swift-alert", anchor: anchor, presentation: presentation)
        return opaqueFromWidget(widget)
    }
}

// MARK: - Link GTK extension

extension Link: GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let button = gtk_link_button_new_with_label(destination, title)!
        return opaqueFromWidget(button)
    }
}

// MARK: - SecureField GTK extension

extension SecureField: GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let entry = gtk_password_entry_new()!
        gtk_swift_password_entry_set_show_peek_icon(entry, 1)

        let current = text.wrappedValue
        if !current.isEmpty {
            gtk_editable_set_text(OpaquePointer(entry), current)
        }

        if !placeholder.isEmpty {
            if let delegate = gtk_editable_get_delegate(OpaquePointer(entry)) {
                let textWidget = UnsafeMutableRawPointer(delegate).assumingMemoryBound(to: GtkText.self)
                gtk_text_set_placeholder_text(textWidget, placeholder)
            }
        }

        let binding = text
        let box = Unmanaged.passRetained(StringClosureBox { newText in
            if newText != binding.wrappedValue {
                binding.wrappedValue = newText
            }
        }).toOpaque()
        g_signal_connect_data(
            gpointer(entry),
            "changed",
            unsafeBitCast({ (editable: gpointer?, userData: gpointer?) in
                let box = Unmanaged<StringClosureBox>.fromOpaque(userData!).takeUnretainedValue()
                let cStr = gtk_editable_get_text(OpaquePointer(editable))!
                box.closure(String(cString: cStr))
            } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self),
            box,
            { (userData: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                Unmanaged<StringClosureBox>.fromOpaque(userData!).release()
            },
            GConnectFlags(rawValue: 0)
        )

        // Wire onSubmit action from environment (same as TextField)
        if let submitAction = getCurrentEnvironment().submitAction {
            let submitBox = Unmanaged.passRetained(ClosureBox {
                submitAction()
            }).toOpaque()
            g_signal_connect_data(
                gpointer(entry), "activate",
                unsafeBitCast({ (_: gpointer?, userData: gpointer?) in
                    guard let userData else { return }
                    Unmanaged<ClosureBox>.fromOpaque(userData).takeUnretainedValue().closure()
                } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self),
                submitBox,
                { (data: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                    guard let data else { return }
                    Unmanaged<ClosureBox>.fromOpaque(data).release()
                },
                GConnectFlags(rawValue: 0)
            )
        }

        gtkInstallIMECompositionGuard(on: entry)
        gtkApplyEnabledState(to: entry)
        return opaqueFromWidget(entry)
    }
}

// MARK: - TextEditor GTK extension

extension TextEditor: GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let textView = gtk_text_view_new()!
        let textViewPtr = UnsafeMutableRawPointer(textView).assumingMemoryBound(to: GtkTextView.self)
        gtk_text_view_set_wrap_mode(textViewPtr, GTK_WRAP_WORD_CHAR)

        let current = text.wrappedValue
        if !current.isEmpty {
            let buffer = gtk_text_view_get_buffer(textViewPtr)
            gtk_text_buffer_set_text(buffer, current, gint(current.utf8.count))
        }

        let binding = text
        let buffer = gtk_text_view_get_buffer(textViewPtr)!
        let box = Unmanaged.passRetained(StringClosureBox { newText in
            if newText != binding.wrappedValue {
                binding.wrappedValue = newText
            }
        }).toOpaque()
        g_signal_connect_data(
            gpointer(buffer),
            "changed",
            unsafeBitCast({ (bufferPtr: gpointer?, userData: gpointer?) in
                let box = Unmanaged<StringClosureBox>.fromOpaque(userData!).takeUnretainedValue()
                let buf = UnsafeMutableRawPointer(bufferPtr!).assumingMemoryBound(to: GtkTextBuffer.self)
                var start = GtkTextIter()
                var end = GtkTextIter()
                gtk_text_buffer_get_bounds(buf, &start, &end)
                let cStr = gtk_text_buffer_get_text(buf, &start, &end, 0)!
                let result = String(cString: cStr)
                g_free(gpointer(mutating: cStr))
                box.closure(result)
            } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self),
            box,
            { (userData: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                Unmanaged<StringClosureBox>.fromOpaque(userData!).release()
            },
            GConnectFlags(rawValue: 0)
        )

        let scrolled = gtk_scrolled_window_new()!
        gtk_scrolled_window_set_policy(OpaquePointer(scrolled), GTK_POLICY_AUTOMATIC, GTK_POLICY_AUTOMATIC)
        gtk_scrolled_window_set_child(OpaquePointer(scrolled), textView)
        gtk_widget_set_vexpand(scrolled, 1)
        gtk_widget_set_hexpand(scrolled, 1)

        gtkInstallIMECompositionGuard(on: textView)
        gtkApplyEnabledState(to: textView)
        return opaqueFromWidget(scrolled)
    }
}

// MARK: - ProgressView GTK extension

extension ProgressView: GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let bar = gtk_progress_bar_new()!
        if let value = value {
            gtk_progress_bar_set_fraction(OpaquePointer(bar), max(0, min(1, value / total)))
        }
        // TODO: indeterminate mode (pulse) when value is nil
        gtk_widget_set_hexpand(bar, 1)
        guard let title else { return opaqueFromWidget(bar) }
        // Titled form (ProgressView("Loading…")): label above the indicator,
        // centered — matching SwiftUI's default layout.
        let box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 6)!
        let label = gtk_label_new(title)!
        gtk_widget_set_halign(label, GTK_ALIGN_CENTER)
        gtk_box_append(boxPointer(box), label)
        gtk_box_append(boxPointer(box), bar)
        return opaqueFromWidget(box)
    }
}

// MARK: - Stepper GTK extension

extension Stepper: GTKRenderable {
    /// SwiftUI's `Stepper(_:value:in:step:)`: the label and a −/+ pair, with
    /// no value readout (RFC `docs/proposals/stepper-value-display.md`,
    /// option C). The pair is two buttons in a `linked` box, GNOME's usual
    /// −/+ control. The button that can't move the value is insensitive.
    public func gtkCreateWidget() -> OpaquePointer {
        let pair = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)!
        gtk_widget_add_css_class(pair, "linked")
        let minus = gtk_button_new_from_icon_name("list-remove-symbolic")!
        let plus = gtk_button_new_from_icon_name("list-add-symbolic")!
        gtk_box_append(boxPointer(pair), minus)
        gtk_box_append(boxPointer(pair), plus)

        let binding = value
        let stepVal = step
        let lo = range.lowerBound
        let hi = range.upperBound
        // `.disabled` makes the whole row insensitive (gtkApplyEnabledState
        // below); a child set sensitive here stays insensitive under it.
        let updateEnabled = {
            let v = binding.wrappedValue
            gtk_widget_set_sensitive(minus, v > lo ? 1 : 0)
            gtk_widget_set_sensitive(plus, v < hi ? 1 : 0)
        }
        updateEnabled()

        func connectClicked(_ button: UnsafeMutablePointer<GtkWidget>, _ action: @escaping () -> Void) {
            let box = Unmanaged.passRetained(ClosureBox(action)).toOpaque()
            g_signal_connect_data(
                gpointer(button),
                "clicked",
                unsafeBitCast({ (_: gpointer?, userData: gpointer?) in
                    Unmanaged<ClosureBox>.fromOpaque(userData!).takeUnretainedValue().closure()
                } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self),
                box,
                { (userData: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                    Unmanaged<ClosureBox>.fromOpaque(userData!).release()
                },
                GConnectFlags(rawValue: 0)
            )
        }
        connectClicked(minus) {
            let newVal = max(binding.wrappedValue - stepVal, lo)
            if newVal != binding.wrappedValue { binding.wrappedValue = newVal }
            updateEnabled()
        }
        connectClicked(plus) {
            let newVal = min(binding.wrappedValue + stepVal, hi)
            if newVal != binding.wrappedValue { binding.wrappedValue = newVal }
            updateEnabled()
        }

        let row: UnsafeMutablePointer<GtkWidget>
        if label.isEmpty {
            row = pair
        } else {
            row = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 8)!
            gtk_box_append(boxPointer(row), gtk_label_new(label)!)
            gtk_box_append(boxPointer(row), pair)
        }
        gtkApplyEnabledState(to: row)
        return opaqueFromWidget(row)
    }
}

// MARK: - Label GTK extension

extension Label: GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let box = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6)!

        if let iconName = systemImage {
            let img = gtk_image_new_from_icon_name(iconName)!
            gtk_box_append(boxPointer(box), img)
        } else if let path = imagePath {
            let img = gtk_image_new_from_file(path)!
            gtk_box_append(boxPointer(box), img)
        }

        let lbl = gtk_label_new(title)!
        gtk_box_append(boxPointer(box), lbl)

        return opaqueFromWidget(box)
    }
}

// MARK: - Corner Radius GTK extension

extension CornerRadiusView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let widget = widgetFromOpaque(gtkRenderView(content))
        applyCSSToWidget(widget, properties: "border-radius: \(Int(radius))px;")
        return opaqueFromWidget(widget)
    }
}

// MARK: - Labels hidden modifier (no-op pass-through)

extension LabelsHiddenView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        // Push `labelsHidden = true` into the env for the content
        // subtree. Picker's renderer (and any future label-bearing
        // control) consults this flag and omits its inline label
        // prefix. Restored on exit so siblings aren't affected.
        var env = getCurrentEnvironment()
        env.labelsHidden = true
        let prev = getCurrentEnvironment()
        setCurrentEnvironment(env)
        let widget = gtkRenderView(content)
        setCurrentEnvironment(prev)
        return widget
    }
}

// MARK: - Help / tooltip modifier

extension HelpView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let widget = widgetFromOpaque(gtkRenderView(content))
        // GTK interprets a non-NULL tooltip string (including empty) as
        // "show a tooltip on hover"; passing NULL clears it. Forward
        // whatever the caller provided — empty strings still register
        // so callers can intentionally clear a prior help value.
        gtk_widget_set_tooltip_text(widget, text)
        return opaqueFromWidget(widget)
    }
}

// MARK: - Clip Shape GTK extensions

extension ClippedView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let inner = widgetFromOpaque(gtkRenderView(content))
        let wrapper = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
        gtk_box_append(boxPointer(wrapper), inner)
        gtk_widget_set_overflow(wrapper, GTK_OVERFLOW_HIDDEN)
        gtk_widget_set_hexpand(wrapper, gtk_widget_get_hexpand(inner))
        gtk_widget_set_vexpand(wrapper, gtk_widget_get_vexpand(inner))
        return opaqueFromWidget(wrapper)
    }
}

extension ClipShapeView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let inner = widgetFromOpaque(gtkRenderView(content))
        let wrapper = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
        gtk_box_append(boxPointer(wrapper), inner)
        gtk_widget_set_overflow(wrapper, GTK_OVERFLOW_HIDDEN)
        gtk_widget_set_hexpand(wrapper, gtk_widget_get_hexpand(inner))
        gtk_widget_set_vexpand(wrapper, gtk_widget_get_vexpand(inner))

        // Map shape type to CSS border-radius for clipping.
        let css: String
        if shape is Circle || shape is Ellipse {
            css = "border-radius: 50%;"
        } else if let rr = shape as? RoundedRectangle {
            css = "border-radius: \(Int(rr.cornerRadius))px;"
        } else if shape is Capsule {
            // Capsule = fully rounded ends (half the shorter dimension).
            // Use a large fixed value; GTK clamps to half the box size.
            css = "border-radius: 9999px;"
        } else {
            // Rectangle or unknown — rect clip only, no border-radius needed
            css = ""
        }
        if !css.isEmpty {
            applyCSSToWidget(wrapper, properties: css)
        }
        return opaqueFromWidget(wrapper)
    }
}

// MARK: - Shadow GTK extension

extension ShadowView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let widget = widgetFromOpaque(gtkRenderView(content))
        applyCSSToWidget(widget, properties: gtkShadowCSS(color: color, radius: radius, x: x, y: y))
        return opaqueFromWidget(widget)
    }
}

/// CSS for `.shadow(color:radius:x:y:)`.
///
/// SwiftUI's `radius` is about the blur's standard deviation (σ), while a
/// CSS blur length is 2σ (GSK blurs with σ = blur / 2), so the blur is
/// `2 × radius`.
///
/// As in SwiftUI, the shadow takes no layout space (#395): there is no
/// margin, so the view keeps its size and its neighbors stay put. GTK draws
/// a `box-shadow` past the widget's allocation, over its neighbors, unless
/// an ancestor clips: `.clipped()`, `.clipShape()`, a `.frame` smaller than
/// its content, a scroll viewport or the window edge, which clip in SwiftUI
/// too.
func gtkShadowCSS(color: Color, radius: Double, x: Double, y: Double) -> String {
    let r = Int(color.red * 255)
    let g = Int(color.green * 255)
    let b = Int(color.blue * 255)
    let a = String(format: "%.2f", color.alpha)
    let blur = Int((2 * max(radius, 0)).rounded())
    return "box-shadow: \(Int(x))px \(Int(y))px \(blur)px rgba(\(r),\(g),\(b),\(a));"
}

// MARK: - Rotation GTK extension

extension RotationView: GTKRendersChildrenUntracked, GTKRenderable, GTKDescribable {
    public func gtkDescribeNode() -> GTK4DescriptorNode {
        GTK4DescriptorNode(
            kind: .rotation, typeName: "RotationView",
            props: .rotation(GTK4RotationDescriptor(angle: angle)),
            children: [gtkDescribeView(content)])
    }

    public func gtkCreateWidget() -> OpaquePointer {
        let widget = widgetFromOpaque(gtkRenderView(content))
        setWidgetDouble(widget, key: gtkSwiftRotationKey, value: angle)
        let offsetX = getWidgetDouble(widget, key: gtkSwiftOffsetXKey) ?? 0
        let offsetY = getWidgetDouble(widget, key: gtkSwiftOffsetYKey) ?? 0
        let scaleX = getWidgetDouble(widget, key: gtkSwiftScaleXKey) ?? 1
        let scaleY = getWidgetDouble(widget, key: gtkSwiftScaleYKey) ?? 1
        applyCSSToWidget(widget, properties: buildTransformCSS(offsetX: offsetX, offsetY: offsetY, scaleX: scaleX, scaleY: scaleY, rotation: angle))
        return opaqueFromWidget(widget)
    }
}

// MARK: - Overlay GTK extension

extension OverlayView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let container = gtk_overlay_new()!

        let baseWidget = widgetFromOpaque(withViewPathComponent(.child(0)) { gtkRenderView(content) })
        gtk_overlay_set_child(OpaquePointer(container), baseWidget)

        if gtk_widget_get_hexpand(baseWidget) != 0 {
            gtk_widget_set_hexpand(container, 1)
        }
        if gtk_widget_get_vexpand(baseWidget) != 0 {
            gtk_widget_set_vexpand(container, 1)
        }

        let overlayWidget = widgetFromOpaque(withViewPathComponent(.child(1)) { gtkRenderView(overlay) })
        let (hAlign, vAlign) = gtkAlignFromAlignment(alignment)
        // Respect the overlay widget's own expansion intent. A Shape (or any
        // view with hexpand/vexpand set via .frame(maxWidth: .infinity)) wants
        // to fill its container — overwriting halign to CENTER would shrink
        // it to its natural size (0x0 for GtkDrawingArea) and make it vanish.
        // Only apply the requested alignment on the axes where the widget
        // isn't asking to expand. This matches SwiftUI's "overlay fills when
        // its content fills" semantics; explicit alignment still governs
        // non-filling overlays like Text or Image.
        let overlayWantsHExpand = gtk_widget_get_hexpand(overlayWidget) != 0
        let overlayWantsVExpand = gtk_widget_get_vexpand(overlayWidget) != 0
        gtk_widget_set_halign(overlayWidget, overlayWantsHExpand ? GTK_ALIGN_FILL : hAlign)
        gtk_widget_set_valign(overlayWidget, overlayWantsVExpand ? GTK_ALIGN_FILL : vAlign)
        gtk_overlay_add_overlay(OpaquePointer(container), overlayWidget)
        gtkMarkLayoutTraitsPassthrough(container)

        return opaqueFromWidget(container)
    }
}

/// Convert SwiftOpenUI Alignment to GTK align pair.
private func gtkAlignFromAlignment(_ alignment: Alignment) -> (GtkAlign, GtkAlign) {
    let h: GtkAlign
    let v: GtkAlign
    switch alignment {
    case .topLeading:     h = GTK_ALIGN_START;  v = GTK_ALIGN_START
    case .top:            h = GTK_ALIGN_CENTER; v = GTK_ALIGN_START
    case .topTrailing:    h = GTK_ALIGN_END;    v = GTK_ALIGN_START
    case .leading:        h = GTK_ALIGN_START;  v = GTK_ALIGN_CENTER
    case .center:         h = GTK_ALIGN_CENTER; v = GTK_ALIGN_CENTER
    case .trailing:       h = GTK_ALIGN_END;    v = GTK_ALIGN_CENTER
    case .bottomLeading:  h = GTK_ALIGN_START;  v = GTK_ALIGN_END
    case .bottom:         h = GTK_ALIGN_CENTER; v = GTK_ALIGN_END
    case .bottomTrailing: h = GTK_ALIGN_END;    v = GTK_ALIGN_END
    }
    return (h, v)
}

// MARK: - Toggle GTK extension

extension Toggle: GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let toggleStyleType = getCurrentEnvironment().toggleStyle

        if toggleStyleType == .switch {
            return gtkCreateSwitchWidget()
        }
        // .automatic and .checkbox use GtkCheckButton
        return gtkCreateCheckButtonWidget()
    }

    private func gtkCreateCheckButtonWidget() -> OpaquePointer {
        let check = label.isEmpty
            ? gtk_check_button_new()!
            : gtk_check_button_new_with_label(label)!
        let checkPtr = checkButtonPointer(check)

        gtk_check_button_set_active(checkPtr, isOn.wrappedValue ? 1 : 0)

        let binding = isOn
        let box = Unmanaged.passRetained(BoolClosureBox { newValue in
            if newValue != binding.wrappedValue {
                binding.wrappedValue = newValue
            }
        }).toOpaque()
        g_signal_connect_data(
            gpointer(check),
            "toggled",
            unsafeBitCast({ (widget: gpointer?, userData: gpointer?) in
                let box = Unmanaged<BoolClosureBox>.fromOpaque(userData!).takeUnretainedValue()
                let ptr = UnsafeMutableRawPointer(widget!).assumingMemoryBound(to: GtkCheckButton.self)
                let active = gtk_check_button_get_active(ptr) != 0
                box.closure(active)
            } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self),
            box,
            { (userData: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                Unmanaged<BoolClosureBox>.fromOpaque(userData!).release()
            },
            GConnectFlags(rawValue: 0)
        )

        gtkApplyEnabledState(to: check)
        return opaqueFromWidget(check)
    }

    private func gtkCreateSwitchWidget() -> OpaquePointer {
        let sw = gtk_swift_switch_new()!
        gtk_swift_switch_set_active(sw, isOn.wrappedValue ? 1 : 0)

        let binding = isOn
        let box = Unmanaged.passRetained(BoolClosureBox { newValue in
            if newValue != binding.wrappedValue {
                binding.wrappedValue = newValue
            }
        }).toOpaque()
        g_signal_connect_data(
            gpointer(sw),
            "notify::active",
            unsafeBitCast({ (widget: gpointer?, _: gpointer?, userData: gpointer?) in
                let box = Unmanaged<BoolClosureBox>.fromOpaque(userData!).takeUnretainedValue()
                let w = UnsafeMutableRawPointer(widget!).assumingMemoryBound(to: GtkWidget.self)
                let active = gtk_swift_switch_get_active(w) != 0
                box.closure(active)
            } as @convention(c) (gpointer?, gpointer?, gpointer?) -> Void, to: GCallback.self),
            box,
            { (userData: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                Unmanaged<BoolClosureBox>.fromOpaque(userData!).release()
            },
            GConnectFlags(rawValue: 0)
        )

        if label.isEmpty {
            gtkApplyEnabledState(to: sw)
            return opaqueFromWidget(sw)
        }

        // Wrap switch + label in a horizontal box.
        // Add a click gesture on the box so clicking the label toggles the switch.
        let hbox = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 8)!
        let lbl = gtk_label_new(label)!
        gtk_box_append(boxPointer(hbox), lbl)
        gtk_box_append(boxPointer(hbox), sw)

        // Add click gesture on the label (not the box) so clicking the label
        // toggles the switch. Attaching to the box would double-toggle when
        // the click lands directly on the GtkSwitch.
        let gesture = gtk_gesture_click_new()!
        let toggleBox = Unmanaged.passRetained(ClosureBox {
            let active = gtk_swift_switch_get_active(sw) != 0
            gtk_swift_switch_set_active(sw, active ? 0 : 1)
        }).toOpaque()
        g_signal_connect_data(
            gpointer(gesture),
            "released",
            unsafeBitCast({ (_: gpointer?, _: gint, _: Double, _: Double, userData: gpointer?) in
                guard let userData = userData else { return }
                Unmanaged<ClosureBox>.fromOpaque(userData).takeUnretainedValue().closure()
            } as @convention(c) (gpointer?, gint, Double, Double, gpointer?) -> Void, to: GCallback.self),
            toggleBox,
            { (userData: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                Unmanaged<ClosureBox>.fromOpaque(userData!).release()
            },
            GConnectFlags(rawValue: 0)
        )
        gtk_swift_add_gesture(lbl, gesture)
        // The click-to-toggle label is a pointer target (the sibling switch
        // is focusable, but mark the label too — uniform rule: every
        // framework pointer-gesture attach site marks its widget).
        gtkMarkInteractive(lbl)

        // Apply enabled state to the whole wrapper so label dims too
        gtkApplyEnabledState(to: hbox)
        return opaqueFromWidget(hbox)
    }
}

// MARK: - Slider GTK extension

/// Debounced slider state. Accumulates value changes and commits after
/// a short delay so dragging doesn't trigger constant rebuilds.
/// Also manages interactive update deferral: suppresses host rebuilds
/// during pointer drag, commits one rebuild on pointer release.
private class SliderState {
    let closure: (Double) -> Void
    weak var host: GTKViewHost?
    var pendingValue: Double = 0
    var timerSource: guint = 0
    var dragging = false

    init(closure: @escaping (Double) -> Void) {
        self.closure = closure
    }

    func scheduleCommit(_ value: Double) {
        pendingValue = value
        if timerSource != 0 {
            g_source_remove(timerSource)
            timerSource = 0
        }
        let ptr = Unmanaged.passRetained(self).toOpaque()
        timerSource = g_timeout_add_full(
            G_PRIORITY_DEFAULT_IDLE,
            150,
            { userData -> gboolean in
                let state = Unmanaged<SliderState>.fromOpaque(userData!).takeUnretainedValue()
                state.timerSource = 0
                state.closure(state.pendingValue)
                return 0 // G_SOURCE_REMOVE
            },
            ptr,
            { userData in
                Unmanaged<SliderState>.fromOpaque(userData!).release()
            }
        )
    }
}

extension Slider: GTKRenderable, GTKDescribable {
    public func gtkDescribeNode() -> GTK4DescriptorNode {
        GTK4DescriptorNode(
            kind: .slider, typeName: "Slider",
            props: .slider(GTK4SliderDescriptor(
                value: value.wrappedValue, range: range, step: step)))
    }

    public func gtkCreateWidget() -> OpaquePointer {
        let scale = gtk_scale_new_with_range(
            GTK_ORIENTATION_HORIZONTAL,
            range.lowerBound,
            range.upperBound,
            step
        )!

        gtk_widget_set_hexpand(scale, 1)
        gtk_range_set_value(rangePointer(scale), value.wrappedValue)
        gtkMarkHostedNodeKind(scale, kind: .slider)

        let binding = value
        let stepVal = step
        let state = SliderState { newValue in
            if abs(newValue - binding.wrappedValue) > stepVal * 0.01 {
                binding.wrappedValue = newValue
            }
        }
        state.host = GTKViewHost.getCurrentRebuilding()
        let statePtr = Unmanaged.passRetained(state).toOpaque()

        // Value-changed: debounced binding update
        g_signal_connect_data(
            gpointer(scale),
            "value-changed",
            unsafeBitCast({ (widget: gpointer?, userData: gpointer?) in
                let state = Unmanaged<SliderState>.fromOpaque(userData!).takeUnretainedValue()
                let rng = UnsafeMutableRawPointer(widget!).assumingMemoryBound(to: GtkRange.self)
                state.scheduleCommit(gtk_range_get_value(rng))
            } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self),
            statePtr,
            { (userData: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                Unmanaged<SliderState>.fromOpaque(userData!).release()
            },
            GConnectFlags(rawValue: 0)
        )

        // Note: interactive deferral (beginInteractiveUpdate/endInteractiveUpdate)
        // removed — GtkGestureClick's "released" doesn't fire when the slider
        // drag starts (GTK cancels the click gesture). This left
        // interactiveUpdateDepth stuck > 0, blocking all future rebuilds.
        // The debounced commit (150ms) already prevents constant rebuilds.

        gtkApplyEnabledState(to: scale)
        return opaqueFromWidget(scale)
    }
}

// MARK: - ScrollView GTK extension

extension ScrollView: GTKRendersChildrenUntracked, GTKRenderable, GTKDescribable {
    public func gtkDescribeNode() -> GTK4DescriptorNode {
        // Transparent wrapper: describe content so child Canvas nodes
        // participate in the narrow mutation path.
        let childDescriptor = gtkDescribeView(content)
        return GTK4DescriptorNode(
            kind: .composite,
            typeName: "ScrollView",
            children: [childDescriptor]
        )
    }

    public func gtkCreateWidget() -> OpaquePointer {
        let scrolled = gtk_scrolled_window_new()!
        let scrolledOp = OpaquePointer(scrolled)

        let hPolicy: GtkPolicyType = axes.contains(.horizontal) ? GTK_POLICY_AUTOMATIC : GTK_POLICY_NEVER
        let vPolicy: GtkPolicyType = axes.contains(.vertical) ? GTK_POLICY_AUTOMATIC : GTK_POLICY_NEVER
        gtk_scrolled_window_set_policy(scrolledOp, hPolicy, vPolicy)

        // Prevent GTK from allocating the child's full natural size
        // in the scroll direction — otherwise scrolling never activates.
        // On the other axis it likes to be as large as its content.
        gtk_scrolled_window_set_propagate_natural_width(scrolledOp, axes.contains(.horizontal) ? 0 : 1)
        gtk_scrolled_window_set_propagate_natural_height(scrolledOp, axes.contains(.vertical) ? 0 : 1)

        // A lazy list along a scroll axis is what this scrolls.
        let lazyAxis = (content as? GTKLazyScrollContent)?.gtkLazyAxis
        let scrollsList = lazyAxis.map { axes.contains($0) } ?? false
        let child = widgetFromOpaque(gtkScrolled(along: axes, listIsContent: scrollsList) { gtkRenderView(content) })
        // Read the content's expand flags before clearing them on the
        // scroll axes below: they decide the cross-axis sizing.
        let childHExpand = gtk_widget_get_hexpand(child) != 0
        let childVExpand = gtk_widget_get_vexpand(child) != 0
        // Along a scroll axis, content shorter than the viewport sits at
        // the start (top / leading), as in SwiftUI. GTK's default FILL
        // would let GtkViewport stretch it over the whole viewport, and a
        // stretched GtkLabel then centers its text (#107). The cross axis
        // keeps its alignment.
        // A list the ScrollView scrolls itself starts at the start anyway.
        if axes.contains(.vertical) {
            gtk_widget_set_vexpand(child, 0)
            if !scrollsList { gtk_widget_set_valign(child, GTK_ALIGN_START) }
        }
        if axes.contains(.horizontal) {
            gtk_widget_set_hexpand(child, 0)
            if !scrollsList { gtk_widget_set_halign(child, GTK_ALIGN_START) }
        }
        gtk_scrolled_window_set_child(scrolledOp, child)
        if scrollsList {
            gtkKeepListAtItsOffset(child, lazyAxis == .horizontal ? GTK_ORIENTATION_HORIZONTAL : GTK_ORIENTATION_VERTICAL)
        }
        // Scrolled sideways, text stays on one line, however wide.
        if axes.contains(.horizontal), let viewport = gtk_scrolled_window_get_child(scrolledOp) {
            gtk_scrollable_set_hscroll_policy(OpaquePointer(viewport), GTK_SCROLL_NATURAL)
        }
        // Keep the offset across a parent rebuild (#216).
        gtkKeepScrollPosition(scrolled)

        // SwiftUI: a ScrollView is flexible only along its scroll axes. On
        // the other axis it sizes like its content, so it expands there
        // only if the content does. E.g. a vertical ScrollView of a short
        // Text in an HStack hugs the text instead of splitting the row.
        let expandsH = axes.contains(.horizontal) || childHExpand
        let expandsV = axes.contains(.vertical) || childVExpand
        gtk_widget_set_hexpand(scrolled, expandsH ? 1 : 0)
        gtk_widget_set_vexpand(scrolled, expandsV ? 1 : 0)

        return opaqueFromWidget(scrolled)
    }
}

// MARK: - Image GTK extension

extension Image: GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        switch source {
        case .systemName(let sfName):
            // M-Symbols-3: route Image(systemName:) through the curated
            // SF→Material compatibility map. Mapped names render the
            // corresponding Material glyph (uniform across all GTK4
            // themes/distros); unmapped names render the "missing icon"
            // placeholder glyph so the gap is visible rather than silent.
            //
            // This replaces the previous `gtk_image_new_from_icon_name`
            // path. Any app that was passing a freedesktop-style icon
            // name (e.g. "folder-new-symbolic") — not SwiftUI-canonical —
            // will now see the placeholder; it should switch to a real
            // SF name or use `Image(material:)` for direct Material
            // names.
            let materialName = SFSymbolCompatibility.materialName(for: sfName)
                ?? SFSymbolCompatibility.missingSymbolPlaceholderName
            #if DEBUG
            if SFSymbolCompatibility.materialName(for: sfName) == nil {
                FileHandle.standardError.write(Data(
                    "[SwiftOpenUI] Image(systemName: \"\(sfName)\") has no Material mapping; rendering placeholder\n".utf8
                ))
            }
            #endif
            // An SF `.fill` name draws in the filled family (M-Symbols-3b);
            // the missing-symbol placeholder stays outlined.
            let mapped = SFSymbolCompatibility.materialName(for: sfName) != nil
            let symbol = gtkRenderMaterialSymbolLabel(
                materialName, scale: scale,
                filled: mapped && SFSymbolCompatibility.isFilled(sfName))
            // SwiftUI spaces a symbol like text in a stack.
            gtkMarkSpacingEdge(symbol, .text)
            return opaqueFromWidget(symbol)

        case .filePath(let path):
            // Use GtkPicture (GTK4's scalable image widget) rather than
            // GtkImage (fixed-size icon widget).  GtkPicture honors its
            // parent's allocation and scales the loaded pixbuf accordingly,
            // which matches SwiftUI's `.resizable()` semantics.
            let picture = gtk_swift_picture_new_for_filename(path)!
            if isResizable {
                // Stretch to fill the surrounding frame.  GTK_CONTENT_FIT_FILL
                // disables aspect-ratio preservation to match SwiftUI.
                gtk_swift_picture_set_content_fit(picture, GTK_CONTENT_FIT_FILL)
                gtk_swift_picture_set_can_shrink(picture, 1)
                gtk_widget_set_hexpand(picture, 1)
                gtk_widget_set_vexpand(picture, 1)
                gtk_widget_set_halign(picture, GTK_ALIGN_FILL)
                gtk_widget_set_valign(picture, GTK_ALIGN_FILL)
            } else {
                // Natural size: GtkPicture reports the pixbuf's intrinsic
                // dimensions as its natural size.  Surrounding frames
                // position but do not scale the image.
                gtk_swift_picture_set_content_fit(picture, GTK_CONTENT_FIT_CONTAIN)
                gtk_swift_picture_set_can_shrink(picture, 0)
            }
            return opaqueFromWidget(picture)

        case .materialSymbol(let name):
            return opaqueFromWidget(gtkRenderMaterialSymbolLabel(name, scale: scale))

        case .decoded(let pixels, let width, let height, let format):
            // In-memory pixels -> GdkTexture -> GtkPicture (same widget/scaling
            // semantics as .filePath). g_bytes_new inside the shim copies, so the
            // buffer need only be valid for this call.
            //
            // Validate before touching the buffer: a short buffer, non-positive
            // dimensions, or a size that would overflow the C int stride/width would
            // otherwise produce an inconsistent texture or read out of bounds.
            // Invalid input renders an empty box rather than crashing.
            let bytesPerRow = width &* 4
            let required = width &* height &* 4
            guard width > 0, height > 0, width <= (1 << 15), height <= (1 << 15),
                  pixels.count >= required else {
                #if DEBUG
                FileHandle.standardError.write(Data(
                    "[SwiftOpenUI] Image(decoded:): invalid buffer (\(pixels.count) bytes for \(width)x\(height), need \(required)); rendering empty\n".utf8))
                #endif
                return opaqueFromWidget(gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!)
            }
            let gdkFormat: GdkMemoryFormat
            switch format {
            case .rgba8: gdkFormat = GDK_MEMORY_R8G8B8A8
            case .bgra8: gdkFormat = GDK_MEMORY_B8G8R8A8
            case .rgba8Premultiplied: gdkFormat = GDK_MEMORY_R8G8B8A8_PREMULTIPLIED
            case .bgra8Premultiplied: gdkFormat = GDK_MEMORY_B8G8R8A8_PREMULTIPLIED
            }
            let stride = Int32(bytesPerRow)
            let picture: UnsafeMutablePointer<GtkWidget> = pixels.withUnsafeBytes { raw in
                gtk_swift_picture_new_for_pixels(
                    raw.bindMemory(to: UInt8.self).baseAddress,
                    gsize(raw.count),
                    Int32(width), Int32(height), stride,
                    gdkFormat
                )
            }
            if isResizable {
                gtk_swift_picture_set_content_fit(picture, GTK_CONTENT_FIT_FILL)
                gtk_swift_picture_set_can_shrink(picture, 1)
                gtk_widget_set_hexpand(picture, 1)
                gtk_widget_set_vexpand(picture, 1)
                gtk_widget_set_halign(picture, GTK_ALIGN_FILL)
                gtk_widget_set_valign(picture, GTK_ALIGN_FILL)
            } else {
                gtk_swift_picture_set_content_fit(picture, GTK_CONTENT_FIT_CONTAIN)
                gtk_swift_picture_set_can_shrink(picture, 0)
            }
            return opaqueFromWidget(picture)
        }
    }
}

/// Render a Material Symbols glyph as a GtkLabel via Pango markup.
/// Shared helper used by both `.materialSymbol` and `.systemName` (the
/// latter via the SF→Material compatibility map). Both Material Symbols
/// Rounded families, outlined and filled, are registered process-locally at
/// backend startup by `gtkRegisterBundledIconFonts()`; OpenType ligatures
/// in the font substitute the literal name ("search", "folder_open", ...)
/// into the icon glyph during text shaping.
///
/// The symbol is sized for body text; an enclosing `.font()` resizes it
/// (`gtkSizeSymbols`).
private func gtkRenderMaterialSymbolLabel(
    _ name: String,
    scale: ImageScale,
    filled: Bool = false
) -> UnsafeMutablePointer<GtkWidget> {
    let label = gtk_label_new(nil)!
    gtk_swift_label_set_markup(label, gtkMaterialSymbolMarkup(name, filled: filled))
    // The symbol is an em square (`gtkSymbolBox`) holding the label.
    let box = gtkSymbolBox(holding: label)
    setWidgetDouble(box, key: gtkSymbolScaleRatioKey,
                    value: Double(scale.pointSize) / Double(ImageScale.medium.pointSize))
    gtkSizeSymbol(box, fontSize: gtkBodyFontSize)
    return box
}

/// The Pango markup for a Material Symbols glyph: its name, in the filled
/// family for an SF `.fill` name (`SFSymbolCompatibility.isFilled`), else
/// the outlined one. The markup fixes the family, so a `.font()` around
/// the symbol (CSS on the label) doesn't change it: a resized filled symbol
/// stays filled. The size is a label attribute (`gtkSizeSymbol`).
func gtkMaterialSymbolMarkup(_ name: String, filled: Bool) -> String {
    let familyName = gtkEscapeMarkup(MaterialSymbolsResources.familyName(filled: filled))
    let escapedName = gtkEscapeMarkup(name)
    return """
        <span font_family="\(familyName)">\(escapedName)</span>
        """
}

/// A symbol label's `.imageScale` relative to `.medium`. Set on every
/// symbol label, so it also marks one.
private let gtkSymbolScaleRatioKey = "swiftopenui-symbol-scale-ratio"
/// Set once a `.font()` has sized a symbol: the innermost font wins.
private let gtkSymbolFontSizedKey = "swiftopenui-symbol-font-sized"

/// A Material Symbol's em for text of a given size: a symbol under
/// `.font(.body)` is the same as one with no font (`ImageScale.medium`'s
/// size at body size), as on Win32 (`win32SymbolEmPerFontSize`).
let gtkSymbolEmPerFontSize = Double(ImageScale.medium.pointSize) / gtkBodyFontSize

/// Size a symbol for text of `fontSize` px: its em is that size ×
/// `gtkSymbolEmPerFontSize` × its image-scale ratio. `symbol` is the
/// symbol's box (`gtkSymbolBox`), which is that em square.
private func gtkSizeSymbol(_ symbol: UnsafeMutablePointer<GtkWidget>, fontSize: Double) {
    let ratio = getWidgetDouble(symbol, key: gtkSymbolScaleRatioKey) ?? 1
    let em = fontSize * gtkSymbolEmPerFontSize * ratio
    setWidgetDouble(symbol, key: gtkSymbolEmKey, value: em)
    if let label = gtk_widget_get_first_child(symbol) {
        gtk_swift_label_set_absolute_size(label, em)
    }
    gtk_widget_queue_resize(symbol)
}

/// A symbol's em in px, on its box.
private let gtkSymbolEmKey = "swiftopenui-symbol-em"

/// The box of a symbol: one em square (rounded up to whole px), as on Web
/// (#426), not the label's text line, which is about 1.2 em tall. The
/// label sits at its natural size with its glyph's ink centred in the box;
/// a glyph larger than the box isn't clipped.
private func gtkSymbolBox(holding label: UnsafeMutablePointer<GtkWidget>) -> UnsafeMutablePointer<GtkWidget> {
    let box = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)!
    gtk_box_append(boxPointer(box), label)
    let manager = gtk_swift_custom_layout_new(
        symbolBoxRequestModeCallback, symbolBoxMeasureCallback, symbolBoxAllocateCallback)!
    gtk_swift_widget_set_layout_manager(box, manager)
    return box
}

private let symbolBoxRequestModeCallback: @convention(c) (
    UnsafeMutablePointer<GtkWidget>?
) -> GtkSizeRequestMode = { _ in GTK_SIZE_REQUEST_CONSTANT_SIZE }

private let symbolBoxMeasureCallback: @convention(c) (
    UnsafeMutablePointer<GtkWidget>?, GtkOrientation, gint,
    UnsafeMutablePointer<gint>?, UnsafeMutablePointer<gint>?,
    UnsafeMutablePointer<gint>?, UnsafeMutablePointer<gint>?
) -> Void = { widget, _, _, minOut, natOut, minBase, natBase in
    minBase?.pointee = -1
    natBase?.pointee = -1
    guard let box = widget else { return }
    let size = gint((getWidgetDouble(box, key: gtkSymbolEmKey) ?? 0).rounded(.up))
    minOut?.pointee = size
    natOut?.pointee = size
}

private let symbolBoxAllocateCallback: @convention(c) (
    UnsafeMutablePointer<GtkWidget>?, gint, gint, gint
) -> Void = { widget, width, height, _ in
    guard let box = widget, let label = gtk_widget_get_first_child(box) else { return }
    var w: gint = 0, h: gint = 0
    gtk_widget_measure(label, GTK_ORIENTATION_HORIZONTAL, -1, nil, &w, nil, nil)
    gtk_widget_measure(label, GTK_ORIENTATION_VERTICAL, -1, nil, &h, nil, nil)
    // At its natural size the label draws its layout at its origin, so the
    // ink's centre in the label is the layout's ink centre.
    var ink = PangoRectangle()
    pango_layout_get_extents(gtk_label_get_layout(OpaquePointer(label)), &ink, nil)
    let scale = Double(PANGO_SCALE)
    let inkCenterX = (Double(ink.x) + Double(ink.width) / 2) / scale
    let inkCenterY = (Double(ink.y) + Double(ink.height) / 2) / scale
    let x = ink.width > 0 ? (Double(width) / 2 - inkCenterX).rounded() : Double(width - w) / 2
    let y = ink.height > 0 ? (Double(height) / 2 - inkCenterY).rounded() : Double(height - h) / 2
    gtk_swift_allocate_child(label, gint(x), gint(y), w, h, -1)
}

/// Size the symbols in `widget`'s subtree for a `.font()` of `fontSize`
/// px, except those an inner `.font()` already sized.
private func gtkSizeSymbols(in widget: UnsafeMutablePointer<GtkWidget>, fontSize: Double) {
    let gobject = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
    if getWidgetDouble(widget, key: gtkSymbolScaleRatioKey) != nil {
        guard g_object_get_data(gobject, gtkSymbolFontSizedKey) == nil else { return }
        gtkSizeSymbol(widget, fontSize: fontSize)
        g_object_set_data(gobject, gtkSymbolFontSizedKey, UnsafeMutableRawPointer(bitPattern: 1))
        return
    }
    var child = gtk_widget_get_first_child(widget)
    while let c = child {
        gtkSizeSymbols(in: c, fontSize: fontSize)
        child = gtk_widget_get_next_sibling(c)
    }
}

/// Minimal Pango-markup-safe escape. Pango's markup parser treats these
/// characters specially; escape the four that show up in user-supplied icon
/// names or family strings. Not a general-purpose XML escape; sufficient
/// for internal use where the inputs are known to be icon tokens like
/// "folder_open".
private func gtkEscapeMarkup(_ s: String) -> String {
    var out = ""
    out.reserveCapacity(s.count)
    for ch in s {
        switch ch {
        case "&": out += "&amp;"
        case "<": out += "&lt;"
        case ">": out += "&gt;"
        case "\"": out += "&quot;"
        default: out.append(ch)
        }
    }
    return out
}

// MARK: - List GTK extension

/// Track which GdkDisplays have had list CSS installed.
private var listCSSDisplays: Set<ObjectIdentifier> = []

private func ensureListCSS(_ widget: UnsafeMutablePointer<GtkWidget>) {
    let display = gtk_widget_get_display(widget)!
    let displayId = ObjectIdentifier(display as AnyObject)
    guard !listCSSDisplays.contains(displayId) else { return }
    listCSSDisplays.insert(displayId)

    let provider = gtk_css_provider_new()!
    let css = """
        .swiftopenui-list { background: @view_bg_color; border-radius: 10px; padding: 0; }
        .swiftopenui-list row { border-bottom: 1px solid alpha(currentColor, 0.18); padding: 8px 16px; }
        .swiftopenui-list row:last-child { border-bottom: none; }
        """
    gtk_css_provider_load_from_string(provider, css)
    gtk_swift_add_css_provider_to_display(
        display,
        provider,
        UInt32(GTK_STYLE_PROVIDER_PRIORITY_USER)
    )
    g_object_unref(gpointer(provider))
}

/// Content that renders itself as a complete, self-scrolling, greedy
/// widget — e.g. `OutlineGroup`'s virtualized `GtkListView` tree. When
/// such a view is the sole content of a `List`, the List must NOT wrap
/// it in its own `GtkListBox` + `GtkScrolledWindow`: a `GtkListBox`
/// sizes each row to natural height and never hands a single child the
/// full area, so the self-scrolling widget would be trapped at one
/// row's height. Instead the List yields its whole area to the widget
/// (which is exactly SwiftUI's `List { OutlineGroup(...) }` semantics —
/// the outline rows *are* the list's rows).
protocol GTKSelfScrollingContent {
    func gtkSelfScrollingWidget() -> OpaquePointer
}

/// Lists with more rows than this are virtualized. Below it, `List` keeps
/// the eager GtkListBox it has always used, so small lists look and behave
/// exactly as before. Rows of a virtualized list are rebuilt when they
/// scroll back into view; `@State` inside a row is kept by the row's
/// identity (#192).
let gtkLazyListRowThreshold = 200

/// One `List` row, not built yet: its path below the list (as the eager
/// list renders it) and its builder.
struct GTKListRow {
    let path: ViewPath
    /// The row's view: not built until the row is.
    let view: () -> any View
    var build: () -> OpaquePointer {
        let view = self.view
        return { gtkRenderAnyView(gtkTrackOwnReads(view)) }
    }
}

/// Content that can hand `List` one builder per row without building them.
protocol GTKListRowSource {
    func gtkListRowBuilders() -> [GTKListRow]
}

extension ForEach: GTKListRowSource {
    func gtkListRowBuilders() -> [GTKListRow] {
        let content = self.content
        let id = self.id
        func path(_ item: Data) -> ViewPath { ViewPath([.element(AnyHashable(item[keyPath: id]))]) }
        // Every element has the same type, so the first tells whether they
        // are lists (two views, an `if`, a custom view with several views in
        // its body), without evaluating a body. Then how many rows each makes
        // depends on its value: build the views now, though no widget yet.
        // An `AnyView` may be a list in any element.
        if let first = gtkTrackOwnReads({ data.first.map(content) }), gtkIsList(first) || gtkIsErased(first) {
            return data.flatMap { item in gtkListRows(of: gtkTrackOwnReads { content(item) }, at: path(item)) }
        }
        return data.map { item in GTKListRow(path: path(item)) { content(item) } }
    }
}

/// An `if`: its content's rows, under the branch's path. Its own source, as
/// `as?` would find a `ForEach` through the Optional, and leave out the
/// branch; `identifiedChildren` would build every row's view.
extension Optional: GTKListRowSource where Wrapped: View {
    func gtkListRowBuilders() -> [GTKListRow] {
        map { gtkListRows(of: $0, at: ViewPath([.branch(0)])) } ?? []
    }
}

extension _ConditionalView: GTKListRowSource {
    func gtkListRowBuilders() -> [GTKListRow] {
        switch self {
        case .trueContent(let view): return gtkListRows(of: view, at: ViewPath([.branch(0)]))
        case .falseContent(let view): return gtkListRows(of: view, at: ViewPath([.branch(1)]))
        }
    }
}

/// The rows of the view at `path` below the current one.
private func gtkListRows<V: View>(of view: V, at path: ViewPath) -> [GTKListRow] {
    withViewPath(path) { gtkListRowBuilders(view) }.map { GTKListRow(path: path + $0.path, view: $0.view) }
}

/// One builder per `List` row, without building any widget, or any row view
/// except where the number of rows depends on it. Transparent containers
/// (tuples, `Group`, conditionals, `ForEach`) are flattened into their rows,
/// as in SwiftUI, and so is a custom view with several views in its body;
/// anything else is one row.
/// This evaluates the bodies of the views it splits, so call it once per
/// render, at the content's path, and build the rows it returns.
func gtkListRowBuilders<V: View>(_ view: V) -> [GTKListRow] {
    if let source = view as? GTKListRowSource {
        return source.gtkListRowBuilders()
    }
    // A GridRow outside a Grid acts like a Group (#261).
    if isGridRow(view) || (view is any TransparentMultiChildView && view is any MultiChildView) {
        return identifiedChildren(of: view).flatMap { child in
            func rows<C: View>(_ c: C) -> [GTKListRow] { gtkListRows(of: c, at: child.path) }
            return rows(child.view)
        }
    }
    func builders<C: View>(_ c: C) -> [GTKListRow] { gtkListRowBuilders(c) }
    if view is EmptyView { return [] }
    if let wrapper = view as? GTKWrapperView { return builders(wrapper.gtkWrappedView) }
    // Before modifiers: a custom one is a custom view, whose body runs once.
    // Not a style with a body for backends that don't draw it.
    if V.Body.self != Never.self, !(view is any _DistributableStyleView) {
        guard gtkIsList(view), let body = gtkTrackOwnReads({ gtkBody(of: view) }) else {
            return [GTKListRow(path: .root) { view }]
        }
        return builders(body)
    }
    if let style = view as? any _DistributableStyleView {
        return builders(style._styledContent).map { row in
            let element = row.view
            return GTKListRow(path: row.path) { style._styled(element()) }
        }
    }
    // A modifier over list content: one modified row per element, at the
    // element's path, each still built only when shown (#5). Over a single
    // view this gives the view itself, as one row.
    if let modifier = view as? any _DistributableModifierView {
        return builders(modifier._distributableContent).map { row in
            let element = row.view
            return GTKListRow(path: row.path) { modifier._applied(to: element()) }
        }
    }
    return [GTKListRow(path: .root) { view }]
}

/// The path of each lazy stack or grid item below its container, as an
/// eager container would give it: the item's id when it is `Identifiable`,
/// the item itself when it is `Hashable` (as `ForEach(data, id: \.self)`),
/// else its index.
func gtkLazyRowPaths<Data>(_ items: [Data]) -> [ViewPath] {
    items.enumerated().map { index, item in
        func id<T: Identifiable>(_ value: T) -> AnyHashable { AnyHashable(value.id) }
        if let identifiable = item as? any Identifiable {
            return ViewPath([.element(id(identifiable))])
        }
        if let hashable = item as? AnyHashable {
            return ViewPath([.element(hashable)])
        }
        return ViewPath([.child(index)])
    }
}

extension List: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let around = getCurrentEnvironment()
        var environment = around
        environment.gtkIsInListRow = true
        setCurrentEnvironment(environment)
        defer { setCurrentEnvironment(around) }

        // If the list's content is itself a self-scrolling widget (a
        // virtualized OutlineGroup tree), render it directly as the
        // list's body rather than nesting it in a one-row-tall listbox.
        if let selfScrolling = content as? GTKSelfScrollingContent {
            return selfScrolling.gtkSelfScrollingWidget()
        }

        // Past a few hundred rows, building every row up front freezes the
        // main loop (issue #47). Hand the rows to a GtkListView, which only
        // builds the ones on screen.
        let rows = gtkListRowBuilders(content)
        if rows.count > gtkLazyListRowThreshold {
            return gtkCreateLazyListWidget(
                context: LazyListContext(rows: rows),
                orientation: GTK_ORIENTATION_VERTICAL,
                style: .list
            )
        }

        let listBox = gtk_list_box_new()!
        let listBoxOp = OpaquePointer(listBox)
        gtk_widget_set_hexpand(listBox, 1)
        gtk_list_box_set_selection_mode(listBoxOp, GTK_SELECTION_NONE)

        ensureListCSS(listBox)
        gtk_widget_add_css_class(listBox, "swiftopenui-list")

        // Content that makes its own widgets has a row for each.
        let children = content is GTKMultiChildRenderable
            ? gtkScrolled(along: .vertical) { gtkRenderChildren(content) }
            : gtkScrolled(along: .vertical) { rows.map { row in gtkRenderElement(at: row.path) { row.build() } } }
        for child in children {
            let widget = widgetFromOpaque(child)
            gtk_widget_set_hexpand(widget, 1)
            gtk_widget_set_halign(widget, GTK_ALIGN_FILL)
            let row = gtk_list_box_row_new()!
            gtk_list_box_row_set_child(
                UnsafeMutableRawPointer(row).assumingMemoryBound(to: GtkListBoxRow.self),
                widget
            )
            gtk_list_box_append(listBoxOp, row)
        }

        // Wrap in scrolled window
        let scrolled = gtk_scrolled_window_new()!
        let scrolledOp = OpaquePointer(scrolled)
        gtk_scrolled_window_set_policy(scrolledOp, GTK_POLICY_AUTOMATIC, GTK_POLICY_AUTOMATIC)
        gtk_scrolled_window_set_propagate_natural_width(scrolledOp, 1)
        // Mirror ScrollView: don't let the child listbox's full natural
        // height dictate the scroll's natural size. Otherwise a List
        // inside a VStack reports "I need N×row-height" as natural, and
        // the VStack's allocation pass leaves too little slack — trailing
        // siblings (status bars, footers) swallow the remainder.
        gtk_scrolled_window_set_propagate_natural_height(scrolledOp, 0)
        gtk_scrolled_window_set_child(scrolledOp, listBox)
        gtk_widget_set_vexpand(scrolled, 1)
        gtk_widget_set_hexpand(scrolled, 1)
        // Keep the offset across a parent rebuild (#216).
        gtkKeepScrollPosition(scrolled)

        return opaqueFromWidget(scrolled)
    }
}

extension EnvironmentObjectModifierView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        var env = getCurrentEnvironment()
        env.setObject(object)
        let prev = getCurrentEnvironment()
        setCurrentEnvironment(env)
        let widget = gtkRenderView(content)
        setCurrentEnvironment(prev)
        return widget
    }
}

extension EnvironmentObservableModifierView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        var env = getCurrentEnvironment()
        env.setObject(object)
        let prev = getCurrentEnvironment()
        setCurrentEnvironment(env)
        let widget = gtkRenderView(content)
        setCurrentEnvironment(prev)
        return widget
    }
}

extension EnvironmentModifierView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        var env = getCurrentEnvironment()
        env[keyPath: keyPath] = value
        let prev = getCurrentEnvironment()
        setCurrentEnvironment(env)
        let widget = gtkRenderView(content)
        setCurrentEnvironment(prev)
        return widget
    }
}

extension DisabledView: GTKRendersChildrenUntracked, GTKRenderable, GTKDescribable {
    public func gtkDescribeNode() -> GTK4DescriptorNode {
        // Describe the content in the environment it is rendered in.
        let previous = getCurrentEnvironment()
        var env = previous
        env.isEnabled = env.isEnabled && !isDisabled
        setCurrentEnvironment(env)
        defer { setCurrentEnvironment(previous) }
        return GTK4DescriptorNode(
            kind: .disabled, typeName: "DisabledView",
            props: .disabled(GTK4DisabledDescriptor(isDisabled: isDisabled)),
            children: [gtkDescribeView(content)])
    }

    public func gtkCreateWidget() -> OpaquePointer {
        var env = getCurrentEnvironment()
        // Ancestor composition: parent disabled(true) cannot be undone by child disabled(false)
        let effectiveIsEnabled = env.isEnabled && !isDisabled
        env.isEnabled = effectiveIsEnabled
        let prev = getCurrentEnvironment()
        setCurrentEnvironment(env)
        let widget = gtkRenderView(content)
        setCurrentEnvironment(prev)
        return widget
    }
}

/// Apply GTK sensitivity from the current environment's isEnabled state.
func gtkApplyEnabledState(to widget: UnsafeMutablePointer<GtkWidget>) {
    let env = getCurrentEnvironment()
    if !env.isEnabled {
        gtk_widget_set_sensitive(widget, 0)
    }
}

extension _ViewModifierContent: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        gtkRenderAnyView(wrapped.wrapped)
    }
}

// MARK: - TupleView GTK extensions

extension TupleView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
        gtkMarkSpacingEdge(box, .vStack)
        for (path, child) in gtkTrackOwnReads({ gtkSplittingLists(identifiedChildren(of: self), bodies: gtkBody) }) {
            let widget = gtkRenderElement(at: path) { gtkRenderAnyView(child) }
            gtk_box_append(boxPointer(box), widgetFromOpaque(widget))
        }
        return opaqueFromWidget(box)
    }
}

// MARK: - TabView GTK extension

// Note: `Tab<Content>` intentionally has no `GTKRenderable` conformance.
// `TabBuilder` wraps every `Tab` into `AnyTab` at construction time, so
// `TabView` iterates `[AnyTab]` and renders each `tab.wrapped` directly.
// This matches the Win32 backend, which also does not render bare `Tab`.

extension TabView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let stack = gtk_stack_new()!
        gtk_swift_stack_set_transition_type(stack, GTK_STACK_TRANSITION_TYPE_SLIDE_LEFT_RIGHT)
        gtkFollowShownPage(stack)

        // The selected tab, without a selection binding: kept by identity in
        // the pass, so a rebuild that recreates the TabView shows the tab the
        // user picked (#223). `initialTab` applies when nothing is kept: on
        // first show, or with a new identity.
        var keptSelection: (store: RestorableStateStore, identity: ViewIdentity)?
        if let lifecycle = gtkCurrentPassLifecycle(),
           let identity = lifecycle.recorder.record(Self.self) {
            keptSelection = (lifecycle.restorable, identity)
        }

        var usedIds = Set<String>()
        var orderedIds: [String] = []
        for (index, tab) in tabs.enumerated() {
            var id = tab.id
            if usedIds.contains(id) {
                var suffix = 2
                while usedIds.contains("\(id)-\(suffix)") { suffix += 1 }
                id = "\(id)-\(suffix)"
            }
            usedIds.insert(id)
            orderedIds.append(id)
            // Each tab at its own path, so tabs of one type are distinct
            // views with their own state (RFC #37).
            let childWidget = widgetFromOpaque(withViewPathComponent(.child(index)) {
                gtkRenderAnyView(tab.wrapped)
            })
            gtk_swift_stack_add_titled(stack, childWidget, id, tab.title)
        }

        // Shown: the kept tab if in range, else initialTab if in range, else
        // the first.
        var shownTab = 0
        if let initialTab, orderedIds.indices.contains(initialTab) { shownTab = initialTab }
        if let (store, identity) = keptSelection,
           let kept = store.value(Int.self, for: identity), orderedIds.indices.contains(kept) {
            shownTab = kept
        }
        if orderedIds.indices.contains(shownTab) {
            gtk_swift_stack_set_visible_child_name(stack, orderedIds[shownTab])
        }
        if let (store, identity) = keptSelection {
            GTKTabSelectionKeeper(stack: stack, names: orderedIds, store: store, identity: identity).install()
        }

        let switcher = gtk_stack_switcher_new()!
        gtk_swift_stack_switcher_set_stack(switcher, stack)

        let vbox = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
        gtk_box_append(boxPointer(vbox), switcher)
        gtk_box_append(boxPointer(vbox), stack)
        gtk_widget_set_vexpand(stack, 1)

        return opaqueFromWidget(vbox)
    }
}

/// Writes a TabView's selected tab through to its kept index as the user
/// switches tabs. Owned by the stack.
private final class GTKTabSelectionKeeper {
    let stack: UnsafeMutablePointer<GtkWidget>
    let names: [String]
    let store: RestorableStateStore
    let identity: ViewIdentity

    init(stack: UnsafeMutablePointer<GtkWidget>, names: [String],
         store: RestorableStateStore, identity: ViewIdentity) {
        self.stack = stack
        self.names = names
        self.store = store
        self.identity = identity
    }

    func install() {
        let gobject = UnsafeMutableRawPointer(stack).assumingMemoryBound(to: GObject.self)
        g_object_set_data_full(gobject, "gtk-swift-tab-selection-keeper", Unmanaged.passRetained(self).toOpaque()) {
            Unmanaged<GTKTabSelectionKeeper>.fromOpaque($0!).release()
        }
        let onChange: @convention(c) (gpointer?, gpointer?, gpointer?) -> Void = { _, _, userData in
            Unmanaged<GTKTabSelectionKeeper>.fromOpaque(userData!).takeUnretainedValue().visibleChildChanged()
        }
        g_signal_connect_data(gpointer(stack), "notify::visible-child-name",
                              unsafeBitCast(onChange, to: GCallback.self),
                              Unmanaged.passUnretained(self).toOpaque(), nil, GConnectFlags(rawValue: 0))
    }

    private func visibleChildChanged() {
        // A stack being taken down (unmapped) changes its visible child as
        // its pages go; that isn't the user's pick.
        guard gtk_widget_get_mapped(stack) != 0,
              let name = gtk_stack_get_visible_child_name(OpaquePointer(stack)),
              let index = names.firstIndex(of: String(cString: name)) else { return }
        store.set(index, for: identity)
    }
}

// MARK: - Grid GTK extension

extension Grid: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        // Rendered once, whichever layout they get: a second rendering would
        // claim the same identities, and the cells would lose their state.
        let rows = useExplicitRows ? gtkCollectGridRows(content) : []
        let children = useExplicitRows ? [] : gtkRenderChildren(content).map(widgetFromOpaque)
        if useExplicitRows {
            if gtkCanUseSharedExplicitGridLayout(rows) {
                return gtkRenderSharedExplicitGrid(
                    rows,
                    hSpacing: hSpacing,
                    vSpacing: vSpacing
                )
            }
        } else {
            if gtkCanUseSharedGridLayout(children) {
                return gtkRenderSharedAutoGrid(
                    children,
                    columns: columns,
                    hSpacing: hSpacing,
                    vSpacing: vSpacing
                )
            }
        }

        let grid = gtk_grid_new()!
        gtk_swift_grid_set_row_spacing(grid, guint(vSpacing))
        gtk_swift_grid_set_column_spacing(grid, guint(hSpacing))
        // Not homogeneous: each column is as wide as its widest cell, as the
        // shared paths lay it out (computeExplicitGridLayout, as in SwiftUI
        // since #250; computeGridLayout for auto-wrap).

        if useExplicitRows {
            gtkLayoutExplicitRows(rows, grid: grid)
            gtk_widget_set_hexpand(grid, 1)
        } else {
            for (index, child) in children.enumerated() {
                let row = index / columns
                let col = index % columns
                gtk_swift_grid_attach(grid, child, gint(col), gint(row), 1, 1)
            }
        }

        return opaqueFromWidget(grid)
    }

    private func gtkLayoutExplicitRows(_ rows: [[GTKGridCell]], grid: UnsafeMutablePointer<GtkWidget>) {
        var row = 0
        for rowContent in rows {
            var col = 0
            for cell in rowContent {
                let widget = widgetFromOpaque(cell.widget)
                // Only a cell that expands itself (a Spacer, a
                // `.frame(maxWidth: .infinity)`) widens its column: GtkGrid
                // shares free width among expanding columns, so forcing
                // every cell to expand would widen them all alike.
                gtk_widget_set_vexpand(widget, 1)
                gtk_widget_set_halign(widget, GTK_ALIGN_FILL)
                gtk_widget_set_valign(widget, GTK_ALIGN_FILL)
                gtk_swift_grid_attach(grid, widget, gint(col), gint(row), gint(cell.columnSpan), 1)
                col += cell.columnSpan
            }
            row += 1
        }
    }
}

private func gtkCanUseSharedGridLayout(_ children: [UnsafeMutablePointer<GtkWidget>]) -> Bool {
    for widget in children {
        let gobject = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
        if g_object_get_data(gobject, gtkSwiftSpacerMarker) != nil {
            return false
        }
        if gtk_widget_get_hexpand(widget) != 0 || gtk_widget_get_vexpand(widget) != 0 {
            return false
        }
    }
    return true
}

/// The cells' widths in a grid `width` wide: the widths they like if the grid
/// fits, else at most as wide as makes it fit, the same for every column.
/// `gridWidth` gives the grid's width for its cells'.
private func gtkGridCellWidths(
    _ cells: [GTKComputedChild], spans: [Int]? = nil, hSpacing: Int, width: Int,
    gridWidth: ([Int]) -> Double
) -> [Int] {
    func widths(_ column: Int) -> [Int] {
        cells.enumerated().map { index, cell in
            let span = max(1, spans?[index] ?? 1)
            return max(cell.min, min(cell.natural, column * span + hSpacing * (span - 1)))
        }
    }
    let natural = cells.map(\.natural)
    if gridWidth(natural) <= Double(width) { return natural }
    var fits = 0, tooWide = natural.max() ?? 0
    while fits + 1 < tooWide {
        let middle = (fits + tooWide) / 2
        if gridWidth(widths(middle)) <= Double(width) { fits = middle } else { tooWide = middle }
    }
    return widths(fits)
}

private func gtkRenderSharedAutoGrid(
    _ children: [UnsafeMutablePointer<GtkWidget>],
    columns: Int,
    hSpacing: Int,
    vSpacing: Int
) -> OpaquePointer {
    let wrapper = gtk_swift_fixed_new()!
    for widget in children {
        gtk_widget_set_halign(widget, GTK_ALIGN_START)
        gtk_widget_set_valign(widget, GTK_ALIGN_START)
        gtk_swift_fixed_put(wrapper, widget, 0, 0)
    }
    func layout(_ sizes: [ViewSize]) -> GTKComputedPlacement {
        let layout = computeGridLayout(
            childSizes: sizes, columns: columns,
            hSpacing: Double(hSpacing), vSpacing: Double(vSpacing))
        return (layout.containerSize, layout.childPlacements)
    }
    return opaqueFromWidget(gtkComputedLayoutContainer(children, in: wrapper, childWidths: { cells, width in
        gtkGridCellWidths(cells, hSpacing: hSpacing, width: width) { widths in
            layout(widths.map { ViewSize(width: Double($0), height: 0) }).container.width
        }
    }, place: layout))
}

private func gtkCanUseSharedExplicitGridLayout(_ rows: [[GTKGridCell]]) -> Bool {
    for row in rows {
        for cell in row {
            let widget = widgetFromOpaque(cell.widget)
            let gobject = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
            if g_object_get_data(gobject, gtkSwiftSpacerMarker) != nil {
                return false
            }
            if gtk_widget_get_hexpand(widget) != 0 || gtk_widget_get_vexpand(widget) != 0 {
                return false
            }
        }
    }
    return true
}

private func gtkRenderSharedExplicitGrid(
    _ rows: [[GTKGridCell]],
    hSpacing: Int,
    vSpacing: Int
) -> OpaquePointer {
    let wrapper = gtk_swift_fixed_new()!
    let cells = rows.flatMap { $0 }
    let widgets = cells.map { widgetFromOpaque($0.widget) }
    // Each cell fills its columns and its row.
    for widget in widgets {
        gtk_widget_set_halign(widget, GTK_ALIGN_FILL)
        gtk_widget_set_valign(widget, GTK_ALIGN_FILL)
        gtk_swift_fixed_put(wrapper, widget, 0, 0)
    }
    let spans = cells.map(\.columnSpan)
    let rowSpans = rows.map { $0.map(\.columnSpan) }
    func layout(_ sizes: [ViewSize]) -> GTKComputedPlacement {
        var index = 0
        let layout = computeExplicitGridLayout(
            rows: rowSpans.map { row in
                row.map { span in
                    defer { index += 1 }
                    return (size: sizes[index], columnSpan: span)
                }
            },
            hSpacing: Double(hSpacing), vSpacing: Double(vSpacing))
        return (layout.containerSize, layout.childPlacements)
    }
    return opaqueFromWidget(gtkComputedLayoutContainer(widgets, in: wrapper, childWidths: { cells, width in
        gtkGridCellWidths(cells, spans: spans, hSpacing: hSpacing, width: width) { widths in
            layout(widths.map { ViewSize(width: Double($0), height: 0) }).container.width
        }
    }, place: layout))
}

/// Grid cell info for layout.
private struct GTKGridCell {
    let widget: OpaquePointer
    let columnSpan: Int
}

/// A Grid's rows, each with its path: list content's elements, lists among
/// them split too (a `ForEach` with two rows per element), else the content
/// itself. A GridRow stays whole, its children are its cells; any other
/// view, even a stack with children of its own, is one row (#261).
private func gtkGridRows(of content: any View) -> [(path: ViewPath, view: any View)] {
    gtkLayoutElements(of: content, keepingRows: true) ?? [(ViewPath([.child(0)]), content)]
}

/// Walk the content view tree and extract GridRow children with their cell spans.
private func gtkCollectGridRows<V: View>(_ view: V) -> [[GTKGridCell]] {
    let topLevel = gtkGridRows(of: view)
    var rows: [[GTKGridCell]] = []

    // Each row and cell at its element's path, so its state follows it when
    // others are inserted, removed or reordered (RFC #37).
    // A child that isn't a GridRow (a Divider between rows, say) is one
    // cell spanning every column, as in SwiftUI. The column count comes
    // from the GridRows alone, so a full-width row doesn't change it.
    var fullWidthRows: [Int] = []
    var columnCount = 0
    for (rowPath, child) in topLevel {
        withViewPath(rowPath) {
            if let rowCells = gtkExtractRowCells(child) {
                columnCount = max(columnCount, rowCells.reduce(0) { $0 + $1.columnSpan })
                rows.append(rowCells)
            } else {
                func render<C: View>(_ c: C) -> OpaquePointer { gtkRenderView(c) }
                fullWidthRows.append(rows.count)
                rows.append([GTKGridCell(widget: render(child), columnSpan: 1)])
            }
        }
        // A row of a `ForEach`: its first cell.
        if let cell = rows.last?.first { gtkMarkScrollTarget(widgetFromOpaque(cell.widget), path: rowPath) }
    }
    columnCount = max(columnCount, 1)
    for row in fullWidthRows {
        rows[row][0] = GTKGridCell(widget: rows[row][0].widget, columnSpan: columnCount)
    }

    if rows.isEmpty {
        rows.append([GTKGridCell(widget: gtkRenderView(EmptyView()), columnSpan: 1)])
    }

    return rows
}


/// The cells of a GridRow; nil for any other view.
private func gtkExtractRowCells(_ view: any View) -> [GTKGridCell]? {
    gtkTrackOwnReads { gridRowCells(of: view, bodies: gtkBody) }?.map { path, child in
        let cell = withViewPath(path) { gtkMakeCell(from: child) }
        gtkMarkScrollTarget(widgetFromOpaque(cell.widget), path: path)
        return cell
    }
}

/// Create a GTKGridCell from a view, checking for GridCellSpanProvider.
private func gtkMakeCell(from view: any View) -> GTKGridCell {
    let span = gtkFindColumnSpan(in: view)
    return GTKGridCell(widget: gtkRenderAnyView(view), columnSpan: span)
}

/// Recursively walk through modifier wrappers to find a GridCellSpanProvider.
private func gtkFindColumnSpan(in view: Any) -> Int {
    if let spanProvider = view as? GridCellSpanProvider {
        return spanProvider.gridColumnSpan
    }
    let mirror = Mirror(reflecting: view)
    for child in mirror.children {
        if child.label == "content" {
            let innerSpan = gtkFindColumnSpan(in: child.value)
            if innerSpan > 1 { return innerSpan }
        }
    }
    return 1
}

extension GridRow: GTKRendersChildrenUntracked, GTKRenderable {
    /// Outside a Grid, a GridRow acts like a Group, as in SwiftUI (#261):
    /// rendered on its own, its cells in a vertical box, as a bare Group's
    /// are. In a stack, gtkRenderChildren puts its cells in the stack
    /// instead. A Grid reads its rows' cells itself and never renders a
    /// GridRow.
    public func gtkCreateWidget() -> OpaquePointer {
        gtkRenderChildrenInVerticalBox(self)
    }
}

extension GridCellSpanView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        gtkRenderView(content)
    }
}

// MARK: - DisclosureGroup GTK extension

/// Closure box for expander state change.
private class ExpandedClosureBox {
    let closure: (Bool) -> Void
    init(_ closure: @escaping (Bool) -> Void) { self.closure = closure }
}

extension DisclosureGroup: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let expander: UnsafeMutablePointer<GtkWidget>
        if let labelView = labelView {
            // Custom label view — create expander without title and set
            // a custom label widget instead.
            expander = gtk_swift_expander_new("")!
            let labelWidget = widgetFromOpaque(withViewPathComponent(.child(0)) { gtkRenderView(labelView) })
            gtk_swift_expander_set_label_widget(expander, labelWidget)
        } else {
            expander = gtk_swift_expander_new(title)!
        }

        // Expansion. With a binding, the app owns it. Without one, the group
        // keeps its own (#175): stored by identity in the host's pass, so a
        // rebuild keeps it. GtkExpander toggles itself and already holds its
        // child, so a toggle only writes the new value through; no rebuild.
        // Outside a pass (no identity) it stays as built.
        var expanded = isExpanded
        var writeThrough: ((Bool) -> Void)?
        if onExpandedChange == nil,
           let lifecycle = gtkCurrentPassLifecycle(),
           let identity = lifecycle.recorder.record(Self.self) {
            let store = lifecycle.restorable
            expanded = store.value(Bool.self, for: identity) ?? isExpanded
            writeThrough = { store.set($0, for: identity) }
        }
        gtk_swift_expander_set_expanded(expander, expanded ? 1 : 0)

        let childWidget = widgetFromOpaque(withViewPathComponent(.child(1)) { gtkRenderView(content) })
        gtk_widget_set_margin_start(childWidget, 16)
        gtk_swift_expander_set_child(expander, childWidget)

        if let onChange = onExpandedChange.map(bindActionToCurrentEnvironment) ?? writeThrough {
            let boundOnChange = onChange
            let box = Unmanaged.passRetained(ExpandedClosureBox(boundOnChange)).toOpaque()
            g_signal_connect_data(
                gpointer(expander),
                "notify::expanded",
                unsafeBitCast({ (expanderPtr: gpointer?, _: gpointer?, userData: gpointer?) in
                    guard let expanderPtr = expanderPtr, let userData = userData else { return }
                    let widget = UnsafeMutableRawPointer(expanderPtr).assumingMemoryBound(to: GtkWidget.self)
                    let box = Unmanaged<ExpandedClosureBox>.fromOpaque(userData).takeUnretainedValue()
                    let expanded = gtk_swift_expander_get_expanded(widget) != 0
                    box.closure(expanded)
                } as @convention(c) (gpointer?, gpointer?, gpointer?) -> Void, to: GCallback.self),
                box,
                { (userData: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                    Unmanaged<ExpandedClosureBox>.fromOpaque(userData!).release()
                },
                GConnectFlags(rawValue: 0)
            )
        }

        return opaqueFromWidget(expander)
    }
}

// MARK: - Form GTK extension

extension Form: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 12)!
        let boxPtr = boxPointer(box)

        for child in gtkRenderChildren(content) {
            gtk_box_append(boxPtr, widgetFromOpaque(child))
        }

        gtk_widget_set_hexpand(box, 1)
        gtk_widget_set_vexpand(box, 1)
        applyCSSToWidget(box, properties: "padding: 16px;")

        return opaqueFromWidget(box)
    }
}

// MARK: - MonospacedDigitView GTK extension

extension MonospacedDigitView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        // Tabular figures via Pango font features.
        let widget = widgetFromOpaque(gtkRenderView(content))
        applyCSSToWidget(widget, properties: "font-feature-settings: \"tnum\";")
        return opaqueFromWidget(widget)
    }
}

// MARK: - TextSelectionView GTK extension

extension TextSelectionView: GTKRendersChildrenUntracked, GTKRenderable, GTKDescribable {
    public func gtkDescribeNode() -> GTK4DescriptorNode {
        // Represent the selectability in the descriptor tree so a *changed*
        // value is no longer silently reused: it plans an .update, which is
        // rejected by the narrow-path gate and re-applied by full rebuild
        // (create path). See gtk4-passthrough-modifier-reconcile-safety.
        GTK4DescriptorNode(
            kind: .widgetProperty, typeName: "TextSelectionView",
            props: .widgetProperty(GTK4WidgetPropertyDescriptor(
                value: .textSelectable(selectability == .enabled))),
            children: [gtkDescribeView(content)])
    }

    public func gtkCreateWidget() -> OpaquePointer {
        // `.textSelection(_:)` → gtk_label_set_selectable on every GtkLabel
        // in the wrapped content, mirroring how LineLimitView/
        // TruncationModeView reach labels. Walking the subtree (rather than
        // touching only the top widget) keeps this robust when a Text's
        // modifiers render to a container, and matches SwiftUI's
        // subtree-propagating semantics.
        let widget = widgetFromOpaque(gtkRenderView(content))
        let selectable: gboolean = selectability == .enabled ? 1 : 0
        for label in findAllGtkLabels(in: widget) {
            gtk_swift_label_set_selectable(label, selectable)
        }
        return opaqueFromWidget(widget)
    }
}

// MARK: - accessibilityLabel GTK extension

extension AccessibilityLabelView: GTKRendersChildrenUntracked, GTKRenderable, GTKDescribable {
    public func gtkDescribeNode() -> GTK4DescriptorNode {
        // Represent the label in the descriptor tree so a *changed* label is
        // no longer silently reused: it plans an .update, which is rejected
        // by the narrow-path gate and re-applied by full rebuild (create
        // path). See gtk4-passthrough-modifier-reconcile-safety.
        GTK4DescriptorNode(
            kind: .widgetProperty, typeName: "AccessibilityLabelView",
            props: .widgetProperty(GTK4WidgetPropertyDescriptor(
                value: .accessibilityLabel(label))),
            children: [gtkDescribeView(content)])
    }

    public func gtkCreateWidget() -> OpaquePointer {
        // Attach the label to the content's accessibility element so a
        // screen reader announces it instead of the raw contents (e.g. an
        // icon's symbol name).
        let widget = widgetFromOpaque(gtkRenderView(content))
        gtk_swift_accessible_set_label(widget, label)
        return opaqueFromWidget(widget)
    }
}

// MARK: - accessibilityIdentifier GTK extension

extension AccessibilityIdentifierView: GTKRendersChildrenUntracked, GTKRenderable, GTKDescribable {
    /// As `.accessibilityLabel`: in the descriptor tree, so a changed
    /// identifier plans an update and the full rebuild sets the new one.
    public func gtkDescribeNode() -> GTK4DescriptorNode {
        GTK4DescriptorNode(
            kind: .widgetProperty, typeName: "AccessibilityIdentifierView",
            props: .widgetProperty(GTK4WidgetPropertyDescriptor(
                value: .accessibilityIdentifier(identifier))),
            children: [gtkDescribeView(content)])
    }

    /// The identifier becomes the content widget's accessible ID, which
    /// UI-test tools find it by (AT-SPI `AccessibleId` on GTK 4.22+). It has
    /// no visual effect. Like Win32's AutomationId, it goes on the content's
    /// outermost widget, so an outer identifier replaces an inner one on
    /// the same widget.
    public func gtkCreateWidget() -> OpaquePointer {
        let widget = widgetFromOpaque(gtkRenderView(content))
        gtk_swift_accessible_set_identifier(widget, identifier)
        return opaqueFromWidget(widget)
    }
}

/// `widget`'s identifier from `.accessibilityIdentifier`, or nil.
func gtkAccessibilityIdentifier(of widget: UnsafeMutablePointer<GtkWidget>) -> String? {
    gtk_swift_accessible_get_identifier(widget).map { String(cString: $0) }
}

// MARK: - onExitCommand GTK extension

extension OnExitCommandView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        // `.onExitCommand` = an Escape handler. Register it as a
        // modifier-less Escape shortcut in the window-scoped registry; the
        // window's key controller (gtkAttachKeyboardShortcutController)
        // already dispatches Escape to it. Unregister on widget destroy,
        // mirroring FocusedValueView's lifecycle.
        let windowID = getCurrentEnvironment().gtkShortcutScope
        let boundAction = bindActionToCurrentEnvironment(action)
        let regID = KeyboardShortcutRegistry.shared.register(
            KeyboardShortcut(.escape, modifiers: []),
            windowID: windowID,
            action: boundAction
        )

        let widget = gtkRenderView(content)

        let destroyBox = Unmanaged.passRetained(ClosureBox {
            KeyboardShortcutRegistry.shared.unregister(id: regID)
        }).toOpaque()
        let widgetPtr = widgetFromOpaque(widget)
        g_signal_connect_data(
            gpointer(widgetPtr), "destroy",
            unsafeBitCast({ (_: gpointer?, userData: gpointer?) in
                guard let userData else { return }
                Unmanaged<ClosureBox>.fromOpaque(userData).takeUnretainedValue().closure()
            } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self),
            destroyBox,
            { (data: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                if let data { Unmanaged<ClosureBox>.fromOpaque(data).release() }
            },
            GConnectFlags(rawValue: 0)
        )

        return widget
    }
}

// MARK: - Section GTK extension

extension Section: GTKRendersChildrenUntracked, GTKRenderable {
    /// [Header (a view, or bold text)] [Content] [Footer (a view, or small
    /// dimmed text)] [Separator]. Header, content and footer are rendered
    /// at their own child paths (0, 1, 2), as Win32's section stack does,
    /// so a stateful view in the header or footer doesn't share its
    /// identity with one in the content.
    public func gtkCreateWidget() -> OpaquePointer {
        let box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 4)!
        let boxPtr = boxPointer(box)

        if let headerView {
            // View-typed header (Section { } header: { }) takes precedence.
            let headerWidget = widgetFromOpaque(withViewPathComponent(.child(0)) {
                gtkRenderAnyView(headerView)
            })
            gtk_box_append(boxPtr, headerWidget)
        } else if let header = header {
            let label = gtk_label_new(nil)!
            let escaped = header
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
            gtk_swift_label_set_markup(label, "<b>\(escaped)</b>")
            gtk_widget_set_halign(label, GTK_ALIGN_START)
            gtk_box_append(boxPtr, label)
        }

        let contentWidget = widgetFromOpaque(withViewPathComponent(.child(1)) {
            gtkRenderView(content)
        })
        gtk_box_append(boxPtr, contentWidget)

        if let footerView {
            // View-typed footer (Section { } footer: { }) takes precedence.
            let footerWidget = widgetFromOpaque(withViewPathComponent(.child(2)) {
                gtkRenderAnyView(footerView)
            })
            gtk_widget_set_halign(footerWidget, GTK_ALIGN_START)
            gtk_box_append(boxPtr, footerWidget)
        } else if let footer = footer {
            let label = gtk_label_new(footer)!
            gtk_widget_set_halign(label, GTK_ALIGN_START)
            applyCSSToWidget(label, properties: "font-size: 11px; opacity: 0.6;")
            gtk_box_append(boxPtr, label)
        }

        let sep = gtk_separator_new(GTK_ORIENTATION_HORIZONTAL)!
        gtk_box_append(boxPtr, sep)

        return opaqueFromWidget(box)
    }
}

// MARK: - LazyVStack / LazyHStack GTK extensions

/// The render-time state a lazily realized row needs, captured when the
/// lazy container itself is rendered.
///
/// Virtualized containers build a row when it scrolls into view, long after
/// the body pass that created the container has returned. By then the
/// environment, foreground color and navigation context are whatever the
/// main loop happens to hold, and no host is tracking reads. Without this, a
/// lazily built row loses `.environmentObject` / `.environment` values set
/// above the container, a `NavigationLink` row has no stack to push onto,
/// and state read only by rows never rebuilds the container.
final class GTKDeferredRenderContext {
    private let environment: EnvironmentValues
    private let foregroundColor: Color?
    private weak var navigationContext: GTKNavigationContext?
    private weak var host: GTKViewHost?
    /// The container's rows, kept in the parent's lifecycle (#192); nil
    /// when the container isn't rendered in a pass.
    private let rows: GTKLazyRows?

    /// `rowPaths` is every row's path below the container, by row index. The
    /// container's rows scroll along `axis`.
    init(rowPaths: [ViewPath], scrolledAlong axis: Axis) {
        var environment = getCurrentEnvironment()
        environment.gtkScrollAxes.formUnion(axis)
        // That is the container, not a lazy list in one of its rows (#558).
        environment.gtkListIsScrollViewsContent = false
        self.environment = environment
        foregroundColor = _gtkCurrentForegroundColor
        navigationContext = getCurrentNavigationContext()
        host = GTKViewHost.getCurrentRebuilding()
        rows = gtkCurrentLazyRows()
        if let rows {
            gtkRunAppearanceActionsOnIdle(rows.beginGeneration(rows: rowPaths))
        }
    }

    /// Build row `index`, whose path below the container is `path`. Its
    /// stateful views keep their state across the parent's rebuilds (#192).
    func render(row index: Int, at path: ViewPath,
                _ makeRow: @escaping () -> OpaquePointer) -> UnsafeMutablePointer<GtkWidget> {
        guard let lifecycle = rows?.row(at: path, index: index) else { return render(makeRow) }
        let widget = render { gtkBuildLazyRow(lifecycle, makeRow) }
        // A row shown again without being bound again renders again in
        // place, so its views appear (#218).
        lifecycle.rowAppearance?.rendered(widget) { [weak self] in
            self?.render(row: index, at: path, makeRow)
        }
        gtkWatchLazyRowWidget(widget, row: lifecycle)
        return widget
    }

    private func render(_ makeRow: () -> OpaquePointer) -> UnsafeMutablePointer<GtkWidget> {
        let previousEnvironment = getCurrentEnvironment()
        let previousForeground = _gtkCurrentForegroundColor
        let previousNavigation = getCurrentNavigationContext()
        setCurrentEnvironment(environment)
        gtkSetCurrentForegroundColor(foregroundColor)
        setCurrentNavigationContext(navigationContext)
        defer {
            setCurrentEnvironment(previousEnvironment)
            gtkSetCurrentForegroundColor(previousForeground)
            setCurrentNavigationContext(previousNavigation)
        }
        let row = host.map { $0.trackDeferredChildRender(makeRow) } ?? makeRow()
        return widgetFromOpaque(row)
    }
}

/// How a lazy stack lays out its rows (#296): the space between rows,
/// and where a row narrower than the stack goes across it.
struct GTKLazyStackLayout {
    /// The space between rows, in points. Not before the first row.
    let spacing: Int
    /// A row's alignment across the stack, unless it expands across it.
    let crossAlign: GtkAlign
    /// True for a LazyHStack: rows run left to right.
    let horizontal: Bool

    /// A virtualized List's rows: no spacing, full width.
    static let none = GTKLazyStackLayout(spacing: 0, crossAlign: GTK_ALIGN_FILL, horizontal: false)

    init(spacing: Int, crossAlign: GtkAlign, horizontal: Bool) {
        self.spacing = spacing
        self.crossAlign = crossAlign
        self.horizontal = horizontal
    }

    init(_ alignment: HorizontalAlignment, spacing: Int) {
        let align: GtkAlign
        switch alignment {
        case .leading: align = GTK_ALIGN_START
        case .center: align = GTK_ALIGN_CENTER
        case .trailing: align = GTK_ALIGN_END
        }
        self.init(spacing: resolveStackSpacing(spacing), crossAlign: align, horizontal: false)
    }

    init(_ alignment: VerticalAlignment, spacing: Int) {
        let align: GtkAlign
        switch alignment {
        case .top: align = GTK_ALIGN_START
        case .center: align = GTK_ALIGN_CENTER
        case .bottom: align = GTK_ALIGN_END
        }
        self.init(spacing: resolveStackSpacing(spacing), crossAlign: align, horizontal: true)
    }

    /// Place `row` across the stack: a row that expands across it fills
    /// it, any other goes where the alignment says.
    func place(_ row: UnsafeMutablePointer<GtkWidget>) {
        if horizontal {
            gtk_widget_set_valign(row, gtk_widget_get_vexpand(row) != 0 ? GTK_ALIGN_FILL : crossAlign)
        } else {
            gtk_widget_set_halign(row, gtk_widget_get_hexpand(row) != 0 ? GTK_ALIGN_FILL : crossAlign)
        }
    }

    /// Lay out row `index`'s cell: it runs along the stack, so it gives
    /// its row the stack's full breadth to be placed in, and the spacing
    /// goes before it unless it's the first row. The list measures the
    /// margin with the cell, so the content size and scrolling include it.
    func layOut(_ cell: UnsafeMutablePointer<GtkWidget>, index: Int) {
        gtk_swift_orientable_set_orientation(
            cell, horizontal ? GTK_ORIENTATION_HORIZONTAL : GTK_ORIENTATION_VERTICAL)
        let gap = gint(index > 0 ? spacing : 0)
        if horizontal {
            gtk_widget_set_margin_start(cell, gap)
        } else {
            gtk_widget_set_margin_top(cell, gap)
        }
    }
}

/// Context holding item count and render closure for factory callbacks.
private class LazyListContext {
    let itemCount: Int
    let renderItem: (Int) -> UnsafeMutablePointer<GtkWidget>
    let layout: GTKLazyStackLayout
    /// What `scrollTo` finds each row by.
    let scrollIDs: [[AnyHashable]]

    init(items: GTKLazyItems, layout: GTKLazyStackLayout) {
        let renderContext = GTKDeferredRenderContext(
            rowPaths: items.paths, scrolledAlong: layout.horizontal ? .horizontal : .vertical)
        self.itemCount = items.paths.count
        self.scrollIDs = items.scrollIDs
        self.layout = layout
        // A row rendered again in place (#218) comes through here too.
        self.renderItem = { index in
            let row = renderContext.render(row: index, at: items.paths[index]) { items.render(index) }
            layout.place(row)
            return row
        }
    }

    init(rows: [GTKListRow]) {
        let paths = rows.map(\.path)
        let renderContext = GTKDeferredRenderContext(rowPaths: paths, scrolledAlong: .vertical)
        self.itemCount = rows.count
        self.scrollIDs = paths.map { $0.components.compactMap { if case .element(let id) = $0 { id } else { nil } } }
        self.layout = .none
        self.renderItem = { index in renderContext.render(row: index, at: paths[index], rows[index].build) }
    }
}

/// How a lazy list looks: transparent (LazyVStack / LazyHStack), or styled
/// like the eager `List` (rounded view background, row separators).
private enum LazyListStyle {
    case transparent
    case list
}

/// Create a GtkListView-based lazy list widget.
private func gtkCreateLazyListWidget<Data, Content: View>(
    items: [Data],
    contentBuilder: @escaping (Data) -> Content,
    orientation: GtkOrientation,
    layout: GTKLazyStackLayout
) -> OpaquePointer {
    gtkCreateLazyListWidget(
        context: LazyListContext(items: GTKLazyItems(items, contentBuilder), layout: layout),
        orientation: orientation,
        style: .transparent
    )
}

private func gtkCreateLazyListWidget(
    context: LazyListContext,
    orientation: GtkOrientation,
    style: LazyListStyle
) -> OpaquePointer {
    let stringList = gtk_swift_string_list_new()!
    for i in 0..<context.itemCount {
        gtk_swift_string_list_append(stringList, "\(i)")
    }

    let noSelection = gtk_swift_no_selection_new(stringList)
    let factory = gtk_swift_signal_list_item_factory_new()!

    let contextPtr = Unmanaged.passRetained(context).toOpaque()
    g_object_set_data_full(
        factory.assumingMemoryBound(to: GObject.self),
        "gtk-swift-lazy-context",
        contextPtr,
        { userData in Unmanaged<LazyListContext>.fromOpaque(userData!).release() }
    )

    g_signal_connect_data(factory, "setup",
        unsafeBitCast(lazyListSetupCallback, to: GCallback.self),
        nil, nil, GConnectFlags(rawValue: 0))
    g_signal_connect_data(factory, "bind",
        unsafeBitCast(lazyListBindCallback, to: GCallback.self),
        nil, nil, GConnectFlags(rawValue: 0))
    g_signal_connect_data(factory, "unbind",
        unsafeBitCast(lazyListUnbindCallback, to: GCallback.self),
        nil, nil, GConnectFlags(rawValue: 0))

    let listView = gtk_swift_list_view_new(noSelection, factory)!
    gtk_swift_orientable_set_orientation(listView, orientation)
    // A row is as wide as it likes, its text on one line.
    if orientation == GTK_ORIENTATION_HORIZONTAL {
        gtk_scrollable_set_hscroll_policy(OpaquePointer(listView), GTK_SCROLL_NATURAL)
    }
    GTKLazyScrollTarget.mark(listView, ids: context.scrollIDs) {
        gtk_list_view_scroll_to(OpaquePointer($0), guint($1), GTK_LIST_SCROLL_NONE, nil)
    }

    if style == .transparent {
        // Transparent background so parent shows through
        applyCSSToWidget(listView, properties: "background-color: transparent;")
        let rowCSS = "listview.gtk-swift-lazy-transparent row { background-color: transparent; }"
        let rowProvider = gtk_css_provider_new()!
        gtk_css_provider_load_from_string(rowProvider, rowCSS)
        gtk_swift_add_css_provider_to_display(
            gtk_widget_get_display(listView),
            rowProvider,
            UInt32(GTK_STYLE_PROVIDER_PRIORITY_USER)
        )
        g_object_unref(gpointer(rowProvider))
        gtk_widget_add_css_class(listView, "gtk-swift-lazy-transparent")
        // In a ScrollView it doesn't scroll by itself.
        if let widget = gtkLazyListInScrollView(listView, orientation) { return opaqueFromWidget(widget) }
    }

    let scrolled = gtk_scrolled_window_new()!
    gtk_scrolled_window_set_policy(OpaquePointer(scrolled),
        GTK_POLICY_AUTOMATIC, GTK_POLICY_AUTOMATIC)
    gtk_scrolled_window_set_child(OpaquePointer(scrolled), listView)
    gtkKeepListAtItsOffset(listView, orientation)
    gtk_widget_set_vexpand(scrolled, 1)
    gtk_widget_set_hexpand(scrolled, 1)

    switch style {
    case .transparent:
        applyCSSToWidget(scrolled, properties: "background-color: transparent;")
    case .list:
        // Same look as the eager GtkListBox List; `.swiftopenui-list row`
        // matches GtkListView's row nodes too.
        ensureListCSS(listView)
        gtk_widget_add_css_class(listView, "swiftopenui-list")
        // Same sizing as the eager List's scrolled window.
        gtk_scrolled_window_set_propagate_natural_width(OpaquePointer(scrolled), 1)
        gtk_scrolled_window_set_propagate_natural_height(OpaquePointer(scrolled), 0)
    }
    // Keep the offset across a parent rebuild (#216).
    gtkKeepScrollPosition(scrolled)

    return opaqueFromWidget(scrolled)
}

// Factory callbacks for lazy lists

private let lazyListSetupCallback: @convention(c) (
    gpointer?, gpointer?, gpointer?
) -> Void = { factory, listItem, userData in
    guard let listItem = listItem else { return }
    let box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
    gtk_widget_set_hexpand(box, 1)
    gtk_swift_list_item_set_child(listItem, box)
}

private let lazyListBindCallback: @convention(c) (
    gpointer?, gpointer?, gpointer?
) -> Void = { factoryPtr, listItem, userData in
    guard let factoryPtr = factoryPtr, let listItem = listItem else { return }

    guard let gobject = gtk_swift_list_item_get_item(listItem) else { return }
    guard let cStr = gtk_swift_string_object_get_string(gobject) else { return }
    guard let index = Int(String(cString: cStr)) else {
        lazyListClearChild(listItem)
        return
    }

    guard let contextPtr = g_object_get_data(
        factoryPtr.assumingMemoryBound(to: GObject.self),
        "gtk-swift-lazy-context"
    ) else { return }
    let context = Unmanaged<LazyListContext>.fromOpaque(contextPtr).takeUnretainedValue()

    guard index >= 0 && index < context.itemCount else {
        lazyListClearChild(listItem)
        return
    }

    guard let box = gtk_swift_list_item_get_child(listItem) else { return }
    while let child = gtk_widget_get_first_child(box) {
        gtk_box_remove(boxPointer(box), child)
    }
    context.layout.layOut(box, index: index)
    gtk_box_append(boxPointer(box), context.renderItem(index))
}

private let lazyListUnbindCallback: @convention(c) (
    gpointer?, gpointer?, gpointer?
) -> Void = { factory, listItem, userData in
    guard let listItem = listItem else { return }
    lazyListClearChild(listItem)
}

private func lazyListClearChild(_ listItem: gpointer) {
    guard let box = gtk_swift_list_item_get_child(listItem) else { return }
    while let child = gtk_widget_get_first_child(box) {
        gtk_box_remove(boxPointer(box), child)
    }
}

extension LazyVStack: GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        gtkCreateLazyListWidget(items: items, contentBuilder: contentBuilder,
                                orientation: GTK_ORIENTATION_VERTICAL,
                                layout: GTKLazyStackLayout(alignment, spacing: spacing))
    }
}

extension LazyHStack: GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        gtkCreateLazyListWidget(items: items, contentBuilder: contentBuilder,
                                orientation: GTK_ORIENTATION_HORIZONTAL,
                                layout: GTKLazyStackLayout(alignment, spacing: spacing))
    }
}

// MARK: - OutlineGroup lazy tree (GtkTreeListModel + GtkTreeExpander)
//
// `OutlineGroup` renders as nested `DisclosureGroup`s through its Swift
// `body` on backends without a native tree widget. On GTK4 we instead
// back it with `GtkTreeListModel` + `GtkTreeExpander` + `GtkListView`,
// the idiomatic lazy tree: only rows scrolled into view — and only the
// children of rows the user has actually expanded — are ever realized.
// This is what lets a many-thousand-node diff render without the eager
// O(total) `GtkExpander` explosion that froze the UI.

/// Holds the flattened tree structure and the row-render closure shared
/// by the tree factory + create-model callbacks. Building it walks the
/// whole tree once (cheap: plain Swift references, no widgets), but the
/// widget realization it drives stays lazy.
private final class LazyTreeContext {
    /// Positional keys ("0", "1", …) of the root-level nodes.
    let rootKeys: [String]
    /// key → child keys, present only for nodes that have children.
    private let childKeysByKey: [String: [String]]
    /// key → freshly-rendered row widget (built lazily, on bind).
    private let renderRow: (String) -> UnsafeMutablePointer<GtkWidget>
    /// key → the node's ancestor-ID path (root → node, via the id key
    /// path): its identity across rebuilds, unlike the positional key.
    private let idPathByKey: [String: [AnyHashable]]
    /// Which nodes are expanded, kept in the host's restorable store when
    /// the OutlineGroup was rendered in a pass (#175); nil otherwise.
    var expansion: GTKTreeExpansion?

    init<Coll: RandomAccessCollection, ID: Hashable, Row: View>(
        items: [Coll.Element],
        idKeyPath: KeyPath<Coll.Element, ID>,
        childrenKeyPath: KeyPath<Coll.Element, Coll?>,
        rowContent: @escaping (Coll.Element) -> Row
    ) {
        var nodesByKey: [String: Coll.Element] = [:]
        var childKeys: [String: [String]] = [:]
        var idPaths: [String: [AnyHashable]] = [:]
        var counter = 0

        // Positional (not id-based) keying: each node — root or
        // descendant — gets a unique, stable "N" key in a depth-first
        // walk. Keying positionally means two nodes that happen to
        // share an ID in different subtrees can never collide.
        func assign(_ element: Coll.Element, parentPath: [AnyHashable]) -> String {
            let key = String(counter)
            counter += 1
            nodesByKey[key] = element
            let path = parentPath + [AnyHashable(element[keyPath: idKeyPath])]
            idPaths[key] = path
            if let kids = element[keyPath: childrenKeyPath], !kids.isEmpty {
                childKeys[key] = kids.map { assign($0, parentPath: path) }
            }
            return key
        }
        self.rootKeys = items.map { assign($0, parentPath: []) }
        self.childKeysByKey = childKeys
        self.idPathByKey = idPaths
        // A node is identified by its ids from the root, so its row state
        // follows the node (#192).
        func rowPath(_ ids: [AnyHashable]) -> ViewPath { ViewPath(ids.map { .element($0) }) }
        let renderContext = GTKDeferredRenderContext(rowPaths: idPaths.values.map(rowPath), scrolledAlong: .vertical)
        self.renderRow = { key in
            guard let element = nodesByKey[key], let ids = idPaths[key], let index = Int(key) else {
                return widgetFromOpaque(
                    opaqueFromWidget(gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!))
            }
            return renderContext.render(row: index, at: rowPath(ids)) { gtkRenderView(gtkTrackOwnReads { rowContent(element) }) }
        }
    }

    func childKeys(of key: String) -> [String]? { childKeysByKey[key] }
    func render(_ key: String) -> UnsafeMutablePointer<GtkWidget> { renderRow(key) }
    func idPath(of key: String) -> [AnyHashable]? { idPathByKey[key] }

    /// A row was expanded or collapsed: write it through. Collapsing a row
    /// drops its descendants' expansion too, as GtkTreeListModel does.
    func expansionChanged(key: String, expanded: Bool) {
        guard let expansion, let path = idPath(of: key) else { return }
        if expanded {
            expansion.expanded.insert(path)
        } else {
            expansion.expanded = expansion.expanded.filter { !$0.starts(with: path) }
        }
        expansion.write()
    }
}

/// An OutlineGroup's expanded nodes, by ancestor-ID path, written through
/// to its host's `RestorableStateStore` (#175).
final class GTKTreeExpansion {
    var expanded: Set<[AnyHashable]>
    private let store: RestorableStateStore
    private let identity: ViewIdentity

    init(store: RestorableStateStore, identity: ViewIdentity) {
        self.store = store
        self.identity = identity
        self.expanded = store.value(Set<[AnyHashable]>.self, for: identity) ?? []
    }

    func write() { store.set(expanded, for: identity) }
}

/// The positional key of a GtkTreeListRow's item.
private func treeRowKey(_ row: gpointer) -> String? {
    guard let stringObject = gtk_swift_tree_list_row_get_item(row) else { return nil }
    defer { g_object_unref(stringObject) }
    guard let cStr = gtk_swift_string_object_get_string(stringObject) else { return nil }
    return String(cString: cStr)
}

/// Re-expand the stored nodes, top down: expanding a row inserts its
/// children right after it, so one scan reaches every level. Nodes that no
/// longer exist (or whose parent isn't expanded) are dropped.
private func treeRestoreExpansion(_ treeModel: gpointer, context: LazyTreeContext) {
    guard let expansion = context.expansion, !expansion.expanded.isEmpty else { return }
    let model = OpaquePointer(treeModel)
    var restored = Set<[AnyHashable]>()
    var position: UInt32 = 0
    while position < g_list_model_get_n_items(model) {
        if let row = g_list_model_get_item(model, position) {
            if let key = treeRowKey(row), let path = context.idPath(of: key),
               expansion.expanded.contains(path) {
                gtk_tree_list_row_set_expanded(OpaquePointer(row), 1)
                if gtk_tree_list_row_get_expanded(OpaquePointer(row)) != 0 {
                    restored.insert(path)
                }
            }
            g_object_unref(row)
        }
        position += 1
    }
    if restored != expansion.expanded {
        expansion.expanded = restored
        expansion.write()
    }
}

/// Write a row's expansion through when the user toggles it. Connected once
/// per row, when it is bound: only a bound (visible) row can be toggled.
private func treeTrackExpansion(_ row: gpointer, context: LazyTreeContext) {
    guard context.expansion != nil else { return }
    let object = row.assumingMemoryBound(to: GObject.self)
    guard g_object_get_data(object, "gtk-swift-expansion-tracked") == nil else { return }
    g_object_set_data(object, "gtk-swift-expansion-tracked", row)
    g_signal_connect_data(
        row,
        "notify::expanded",
        unsafeBitCast({ (row: gpointer?, _: gpointer?, userData: gpointer?) in
            guard let row, let userData, let key = treeRowKey(row) else { return }
            let context = Unmanaged<LazyTreeContext>.fromOpaque(userData).takeUnretainedValue()
            context.expansionChanged(
                key: key, expanded: gtk_tree_list_row_get_expanded(OpaquePointer(row)) != 0)
        } as @convention(c) (gpointer?, gpointer?, gpointer?) -> Void, to: GCallback.self),
        Unmanaged.passRetained(context).toOpaque(),
        { (userData: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
            Unmanaged<LazyTreeContext>.fromOpaque(userData!).release()
        },
        GConnectFlags(rawValue: 0)
    )
}

/// Builds a `GtkStringList` of the given positional keys. Used for both
/// the root model and, lazily, each expanded row's child model.
private func gtkTreeKeyListModel(_ keys: [String]) -> gpointer {
    let list = gtk_swift_string_list_new()!
    for key in keys {
        gtk_swift_string_list_append(list, key)
    }
    return list
}

/// GtkTreeListModel create-model callback. Invoked lazily — once per
/// row, the first time it is expanded — with the row's *item* (a
/// GtkStringObject holding the positional key). Returns a child
/// `GListModel` (transfer full) or NULL for a leaf, which is how the
/// expander decides a row is not expandable.
// Returns OpaquePointer? to match GTK's imported GtkTreeListModelCreateModelFunc
// (whose GListModel* return imports as OpaquePointer?). The child model
// pointer is a plain data-pointer conversion — not a function-pointer cast.
private let treeCreateModelCallback: @convention(c) (
    gpointer?, gpointer?
) -> OpaquePointer? = { item, userData in
    guard let item = item, let userData = userData,
          let cStr = gtk_swift_string_object_get_string(item) else { return nil }
    let key = String(cString: cStr)
    let context = Unmanaged<LazyTreeContext>.fromOpaque(userData).takeUnretainedValue()
    guard let childKeys = context.childKeys(of: key), !childKeys.isEmpty else {
        return nil
    }
    return OpaquePointer(gtkTreeKeyListModel(childKeys))
}

private let treeSetupCallback: @convention(c) (
    gpointer?, gpointer?, gpointer?
) -> Void = { _, listItem, _ in
    guard let listItem = listItem else { return }
    let expander = gtk_swift_tree_expander_new()!
    let box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
    gtk_widget_set_hexpand(box, 1)
    gtk_swift_tree_expander_set_child(expander, box)
    gtk_swift_list_item_set_child(listItem, expander)
}

private let treeBindCallback: @convention(c) (
    gpointer?, gpointer?, gpointer?
) -> Void = { factoryPtr, listItem, _ in
    guard let factoryPtr = factoryPtr, let listItem = listItem,
          let expander = gtk_swift_list_item_get_child(listItem) else { return }

    // With passthrough=FALSE the list item's object is a GtkTreeListRow;
    // binding it to the expander wires up the disclosure triangle and
    // per-depth indentation, and drives lazy expansion.
    guard let treeRow = gtk_swift_list_item_get_item(listItem) else {
        treeClearExpanderChild(expander); return
    }
    gtk_swift_tree_expander_set_list_row(expander, treeRow)

    // gtk_tree_list_row_get_item is transfer-full: it hands back a new
    // ref we must release, else every bind/rebind (e.g. every scroll)
    // leaks a GtkStringObject.
    guard let stringObject = gtk_swift_tree_list_row_get_item(treeRow) else {
        treeClearExpanderChild(expander); return
    }
    defer { g_object_unref(stringObject) }
    guard let cStr = gtk_swift_string_object_get_string(stringObject) else {
        treeClearExpanderChild(expander); return
    }
    let key = String(cString: cStr)

    guard let contextPtr = g_object_get_data(
        factoryPtr.assumingMemoryBound(to: GObject.self),
        "gtk-swift-lazy-tree-context"
    ) else { return }
    let context = Unmanaged<LazyTreeContext>.fromOpaque(contextPtr).takeUnretainedValue()
    treeTrackExpansion(treeRow, context: context)

    guard let box = gtk_swift_tree_expander_get_child(expander) else { return }
    while let child = gtk_widget_get_first_child(box) {
        gtk_box_remove(boxPointer(box), child)
    }
    gtk_box_append(boxPointer(box), context.render(key))
}

private let treeUnbindCallback: @convention(c) (
    gpointer?, gpointer?, gpointer?
) -> Void = { _, listItem, _ in
    guard let listItem = listItem,
          let expander = gtk_swift_list_item_get_child(listItem) else { return }
    gtk_swift_tree_expander_set_list_row(expander, nil)
    treeClearExpanderChild(expander)
}

private func treeClearExpanderChild(_ expander: UnsafeMutablePointer<GtkWidget>) {
    guard let box = gtk_swift_tree_expander_get_child(expander) else { return }
    while let child = gtk_widget_get_first_child(box) {
        gtk_box_remove(boxPointer(box), child)
    }
}

/// Releases a retained `LazyTreeContext`. Used as a GDestroyNotify for
/// both the tree model's create-func data and the factory's bind data.
private let lazyTreeContextRelease: @convention(c) (gpointer?) -> Void = { userData in
    guard let userData = userData else { return }
    Unmanaged<LazyTreeContext>.fromOpaque(userData).release()
}

/// Creates the GtkListView-backed lazy tree widget for an OutlineGroup.
private func gtkCreateLazyTreeWidget(_ context: LazyTreeContext) -> OpaquePointer {
    let rootModel = gtkTreeKeyListModel(context.rootKeys)

    // Two independent retains, each with its own destroy notify: one owned
    // by the tree model (create-func data) and one by the factory (bind
    // data). This avoids relying on the unspecified factory-vs-model
    // teardown order inside GtkListView — each owner releases its own ref.
    let modelContextPtr = Unmanaged.passRetained(context).toOpaque()
    let treeModel = gtk_swift_tree_list_model_new(
        rootModel,
        treeCreateModelCallback,
        modelContextPtr,
        lazyTreeContextRelease
    )!

    treeRestoreExpansion(treeModel, context: context)

    let noSelection = gtk_swift_no_selection_new(treeModel)
    let factory = gtk_swift_signal_list_item_factory_new()!

    let factoryContextPtr = Unmanaged.passRetained(context).toOpaque()
    g_object_set_data_full(
        factory.assumingMemoryBound(to: GObject.self),
        "gtk-swift-lazy-tree-context",
        factoryContextPtr,
        lazyTreeContextRelease
    )

    g_signal_connect_data(factory, "setup",
        unsafeBitCast(treeSetupCallback, to: GCallback.self),
        nil, nil, GConnectFlags(rawValue: 0))
    g_signal_connect_data(factory, "bind",
        unsafeBitCast(treeBindCallback, to: GCallback.self),
        nil, nil, GConnectFlags(rawValue: 0))
    g_signal_connect_data(factory, "unbind",
        unsafeBitCast(treeUnbindCallback, to: GCallback.self),
        nil, nil, GConnectFlags(rawValue: 0))

    let listView = gtk_swift_list_view_new(noSelection, factory)!

    // Transparent background so the parent shows through (matches lazy list).
    applyCSSToWidget(listView, properties: "background-color: transparent;")
    let rowCSS = "listview.gtk-swift-lazy-transparent row { background-color: transparent; }"
    let rowProvider = gtk_css_provider_new()!
    gtk_css_provider_load_from_string(rowProvider, rowCSS)
    gtk_swift_add_css_provider_to_display(
        gtk_widget_get_display(listView),
        rowProvider,
        UInt32(GTK_STYLE_PROVIDER_PRIORITY_USER)
    )
    g_object_unref(gpointer(rowProvider))
    gtk_widget_add_css_class(listView, "gtk-swift-lazy-transparent")

    let scrolled = gtk_scrolled_window_new()!
    gtk_scrolled_window_set_policy(OpaquePointer(scrolled),
        GTK_POLICY_AUTOMATIC, GTK_POLICY_AUTOMATIC)
    gtk_scrolled_window_set_child(OpaquePointer(scrolled), listView)
    gtkKeepListAtItsOffset(listView, GTK_ORIENTATION_VERTICAL)
    gtk_widget_set_vexpand(scrolled, 1)
    gtk_widget_set_hexpand(scrolled, 1)
    applyCSSToWidget(scrolled, properties: "background-color: transparent;")
    // Keep the offset across a parent rebuild (#216).
    gtkKeepScrollPosition(scrolled)

    return opaqueFromWidget(scrolled)
}

extension OutlineGroup: GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let context = LazyTreeContext(
            items: items,
            idKeyPath: idKeyPath,
            childrenKeyPath: childrenKeyPath,
            rowContent: rowContent
        )
        // Inside a host's pass, the expanded nodes survive its rebuilds
        // (#175), keyed by ancestor-ID path, never by position.
        if let lifecycle = gtkCurrentPassLifecycle(),
           let identity = lifecycle.recorder.record(Self.self) {
            context.expansion = GTKTreeExpansion(store: lifecycle.restorable, identity: identity)
        }
        return gtkCreateLazyTreeWidget(context)
    }
}

extension OutlineGroup: GTKSelfScrollingContent {
    func gtkSelfScrollingWidget() -> OpaquePointer { gtkCreateWidget() }
}

// MARK: - LazyVGrid / LazyHGrid GTK extensions

/// Context for lazy grid factory callbacks.
private class LazyGridContext {
    let itemCount: Int
    let renderItem: (Int) -> UnsafeMutablePointer<GtkWidget>
    let layout: GTKLazyGridLayout

    init(items: GTKLazyItems, layout: GTKLazyGridLayout) {
        let renderContext = GTKDeferredRenderContext(
            rowPaths: items.paths, scrolledAlong: layout.horizontal ? .horizontal : .vertical)
        self.itemCount = items.paths.count
        self.layout = layout
        self.renderItem = { index in
            renderContext.render(row: index, at: items.paths[index]) { items.render(index) }
        }
    }
}

/// Create a GtkGridView-based lazy grid widget.
private func gtkCreateLazyGridWidget<Data, Content: View>(
    items: [Data],
    contentBuilder: @escaping (Data) -> Content,
    gridItems: [GridItem],
    alignment gridPosition: Int,
    spacing: Int,
    orientation: GtkOrientation
) -> OpaquePointer {
    let items = GTKLazyItems(items, contentBuilder)
    let stringList = gtk_swift_string_list_new()!
    for i in items.paths.indices {
        gtk_swift_string_list_append(stringList, "\(i)")
    }

    let noSelection = gtk_swift_no_selection_new(stringList)
    let factory = gtk_swift_signal_list_item_factory_new()!

    let configuration = computeLazyGridConfiguration(gridItems: gridItems)
    // GridItem sizes, spacing and alignment (#296): see GTKLazyGridLayout.
    let layout = GTKLazyGridLayout(gridItems: gridItems, gridPosition: gridPosition, spacing: spacing,
                                   horizontal: orientation == GTK_ORIENTATION_HORIZONTAL)
    let context = LazyGridContext(items: items, layout: layout)
    let contextPtr = Unmanaged.passRetained(context).toOpaque()
    g_object_set_data_full(
        factory.assumingMemoryBound(to: GObject.self),
        "gtk-swift-lazy-grid-context",
        contextPtr,
        { userData in Unmanaged<LazyGridContext>.fromOpaque(userData!).release() }
    )

    g_signal_connect_data(factory, "setup",
        unsafeBitCast(lazyGridSetupCallback, to: GCallback.self),
        nil, nil, GConnectFlags(rawValue: 0))
    g_signal_connect_data(factory, "bind",
        unsafeBitCast(lazyGridBindCallback, to: GCallback.self),
        nil, nil, GConnectFlags(rawValue: 0))
    g_signal_connect_data(factory, "unbind",
        unsafeBitCast(lazyGridUnbindCallback, to: GCallback.self),
        nil, nil, GConnectFlags(rawValue: 0))

    let gridView = gtk_swift_grid_view_new(noSelection, factory)!
    gtk_swift_orientable_set_orientation(gridView, orientation)
    if orientation == GTK_ORIENTATION_HORIZONTAL {
        gtk_scrollable_set_hscroll_policy(OpaquePointer(gridView), GTK_SCROLL_NATURAL)
    }
    GTKLazyScrollTarget.mark(gridView, ids: items.scrollIDs) {
        gtk_grid_view_scroll_to(OpaquePointer($0), guint($1), GTK_LIST_SCROLL_NONE, nil)
    }

    gtk_swift_grid_view_set_min_columns(gridView, guint(configuration.minColumns))
    gtk_swift_grid_view_set_max_columns(gridView, guint(configuration.maxColumns))

    gtk_widget_set_vexpand(gridView, 1)
    gtk_widget_set_hexpand(gridView, 1)
    gtk_widget_add_css_class(gridView, gtkLazyGridCSSClass)
    gtkEnsureLazyGridCSS(gridView)
    applyCSSToWidget(gridView, properties: layout.css)
    // Fixed columns: the grid is as wide as they are, placed by its
    // alignment (rows of a LazyHGrid: as high, placed the same way).
    if layout.allFixed {
        let align = [GTK_ALIGN_START, GTK_ALIGN_CENTER, GTK_ALIGN_END][gridPosition]
        if orientation == GTK_ORIENTATION_HORIZONTAL {
            gtk_widget_set_valign(gridView, align)
        } else {
            gtk_widget_set_halign(gridView, align)
        }
    }

    return opaqueFromWidget(gtkLazyListInScrollView(gridView, orientation) ?? gridView)
}

// Factory callbacks for lazy grids

private let lazyGridSetupCallback: @convention(c) (
    gpointer?, gpointer?, gpointer?
) -> Void = { factoryPtr, listItem, userData in
    guard let listItem = listItem else { return }
    // The cell's layout manager (set at bind) places the view; the
    // adaptive minimum is part of it.
    let box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
    gtk_widget_set_hexpand(box, 1)
    gtk_swift_list_item_set_child(listItem, box)
}

private let lazyGridBindCallback: @convention(c) (
    gpointer?, gpointer?, gpointer?
) -> Void = { factoryPtr, listItem, userData in
    guard let factoryPtr = factoryPtr, let listItem = listItem else { return }

    guard let gobject = gtk_swift_list_item_get_item(listItem) else { return }
    guard let cStr = gtk_swift_string_object_get_string(gobject) else { return }
    guard let index = Int(String(cString: cStr)) else {
        lazyGridClearChild(listItem)
        return
    }

    guard let contextPtr = g_object_get_data(
        factoryPtr.assumingMemoryBound(to: GObject.self),
        "gtk-swift-lazy-grid-context"
    ) else { return }
    let context = Unmanaged<LazyGridContext>.fromOpaque(contextPtr).takeUnretainedValue()

    guard index >= 0 && index < context.itemCount else {
        lazyGridClearChild(listItem)
        return
    }

    guard let box = gtk_swift_list_item_get_child(listItem) else { return }
    while let child = gtk_widget_get_first_child(box) {
        gtk_box_remove(boxPointer(box), child)
    }
    gtkSetLazyGridCell(box, context.layout.cell(at: index))
    gtk_box_append(boxPointer(box), context.renderItem(index))
}

private let lazyGridUnbindCallback: @convention(c) (
    gpointer?, gpointer?, gpointer?
) -> Void = { factory, listItem, userData in
    guard let listItem = listItem else { return }
    lazyGridClearChild(listItem)
}

private func lazyGridClearChild(_ listItem: gpointer) {
    guard let box = gtk_swift_list_item_get_child(listItem) else { return }
    while let child = gtk_widget_get_first_child(box) {
        gtk_box_remove(boxPointer(box), child)
    }
}

extension LazyVGrid: GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let position: Int
        switch alignment {
        case .leading: position = 0
        case .center: position = 1
        case .trailing: position = 2
        }
        return gtkCreateLazyGridWidget(items: items, contentBuilder: contentBuilder,
                                       gridItems: gridItems, alignment: position, spacing: spacing,
                                       orientation: GTK_ORIENTATION_VERTICAL)
    }
}

extension LazyHGrid: GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let position: Int
        switch alignment {
        case .top: position = 0
        case .center: position = 1
        case .bottom: position = 2
        }
        return gtkCreateLazyGridWidget(items: items, contentBuilder: contentBuilder,
                                       gridItems: gridItems, alignment: position, spacing: spacing,
                                       orientation: GTK_ORIENTATION_HORIZONTAL)
    }
}

// MARK: - Picker GTK extension

/// Closure box for segmented picker toggle events.
private class SegmentClosureBox {
    let index: Int
    let closure: (Int) -> Void
    init(index: Int, closure: @escaping (Int) -> Void) {
        self.index = index
        self.closure = closure
    }
}

extension Picker: GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let widget: OpaquePointer
        switch style {
        case .segmented, .palette:
            widget = gtkCreateSegmentedWidget()
        default:
            widget = gtkCreateDropdownWidget()
        }
        gtkApplyEnabledState(to: widgetFromOpaque(widget))
        return widget
    }

    /// True iff the caller wrapped us in `.labelsHidden()`. The
    /// env flag is set by `LabelsHiddenView`'s GTK renderer; when on,
    /// both the dropdown and segmented variants omit the label prefix
    /// they'd otherwise inline before the control.
    private var effectiveLabel: String {
        getCurrentEnvironment().labelsHidden ? "" : label
    }

    private func gtkCreateDropdownWidget() -> OpaquePointer {
        let cStrings: [UnsafeMutablePointer<CChar>?] = options.map { strdup($0) } + [nil]

        let dropdown = cStrings.withUnsafeBufferPointer { buf -> UnsafeMutablePointer<GtkWidget> in
            buf.baseAddress!.withMemoryRebound(to: UnsafePointer<CChar>?.self, capacity: buf.count) { ptr in
                gtk_drop_down_new_from_strings(ptr)!
            }
        }

        for cStr in cStrings { cStr.map { free($0) } }

        let dropdownOp = OpaquePointer(dropdown)
        let clampedSelection = max(0, min(selected, options.count - 1))
        if !options.isEmpty {
            gtk_drop_down_set_selected(dropdownOp, guint(clampedSelection))
        }

        if let onChanged = onChanged {
            let box = Unmanaged.passRetained(IntClosureBox(onChanged)).toOpaque()
            g_signal_connect_data(
                gpointer(dropdown),
                "notify::selected",
                unsafeBitCast({ (widget: gpointer?, _: gpointer?, userData: gpointer?) in
                    let box = Unmanaged<IntClosureBox>.fromOpaque(userData!).takeUnretainedValue()
                    let sel = Int(gtk_drop_down_get_selected(OpaquePointer(widget!)))
                    box.closure(sel)
                } as @convention(c) (gpointer?, gpointer?, gpointer?) -> Void, to: GCallback.self),
                box,
                { (userData: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                    Unmanaged<IntClosureBox>.fromOpaque(userData!).release()
                },
                GConnectFlags(rawValue: 0)
            )
        }

        let displayedLabel = effectiveLabel
        if !displayedLabel.isEmpty {
            let hbox = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 8)!
            let labelWidget = gtk_label_new(displayedLabel)!
            gtk_box_append(boxPointer(hbox), labelWidget)
            gtk_box_append(boxPointer(hbox), dropdown)
            return opaqueFromWidget(hbox)
        }

        return opaqueFromWidget(dropdown)
    }

    private func gtkCreateSegmentedWidget() -> OpaquePointer {
        let hbox = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)!
        gtk_widget_add_css_class(hbox, "linked")

        var firstButton: UnsafeMutablePointer<GtkWidget>?
        let clampedSelection = options.isEmpty ? 0 : max(0, min(selected, options.count - 1))
        var buttons: [UnsafeMutablePointer<GtkWidget>] = []

        for option in options {
            let button = gtk_toggle_button_new_with_label(option)!

            if let first = firstButton {
                gtk_swift_toggle_button_set_group(button, first)
            } else {
                firstButton = button
            }

            buttons.append(button)
            gtk_box_append(boxPointer(hbox), button)
        }

        if buttons.indices.contains(clampedSelection) {
            gtk_swift_toggle_button_set_active(buttons[clampedSelection], 1)
        }

        for (index, button) in buttons.enumerated() {
            if let onChanged = onChanged {
                let box = Unmanaged.passRetained(
                    SegmentClosureBox(index: index, closure: onChanged)
                ).toOpaque()
                g_signal_connect_data(
                    gpointer(button),
                    "toggled",
                    unsafeBitCast({ (buttonPtr: gpointer?, userData: gpointer?) in
                        guard let buttonPtr = buttonPtr, let userData = userData else { return }
                        let widget = UnsafeMutableRawPointer(buttonPtr)
                            .assumingMemoryBound(to: GtkWidget.self)
                        let box = Unmanaged<SegmentClosureBox>.fromOpaque(userData).takeUnretainedValue()
                        if gtk_swift_toggle_button_get_active(widget) != 0 {
                            box.closure(box.index)
                        }
                    } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self),
                    box,
                    { (userData: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                        Unmanaged<SegmentClosureBox>.fromOpaque(userData!).release()
                    },
                    GConnectFlags(rawValue: 0)
                )
            }
        }

        let displayedLabel = effectiveLabel
        if !displayedLabel.isEmpty {
            let outer = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 8)!
            let labelWidget = gtk_label_new(displayedLabel)!
            gtk_box_append(boxPointer(outer), labelWidget)
            gtk_box_append(boxPointer(outer), hbox)
            return opaqueFromWidget(outer)
        }

        return opaqueFromWidget(hbox)
    }
}

// MARK: - DatePicker GTK extension

private class DatePickerBox {
    let calendar: UnsafeMutablePointer<GtkWidget>
    let binding: Binding<SwiftOpenUI.DateComponents>?
    let onChange: ((SwiftOpenUI.DateComponents) -> Void)?

    init(calendar: UnsafeMutablePointer<GtkWidget>,
         binding: Binding<SwiftOpenUI.DateComponents>?,
         onChange: ((SwiftOpenUI.DateComponents) -> Void)?) {
        self.calendar = calendar
        self.binding = binding
        self.onChange = onChange
    }
}

extension DatePicker: GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 4)!
        let boxPtr = boxPointer(box)

        if !title.isEmpty {
            let label = gtk_label_new(title)!
            gtk_widget_set_halign(label, GTK_ALIGN_START)
            gtk_box_append(boxPtr, label)
        }

        let calendar = gtk_calendar_new()!
        gtk_box_append(boxPtr, calendar)

        if let sel = selection {
            let dc = sel.wrappedValue
            gtk_swift_calendar_select_ymd(calendar, gint(dc.year), gint(dc.month), gint(dc.day))
        }

        let callbackBox = Unmanaged.passRetained(DatePickerBox(
            calendar: calendar, binding: selection, onChange: onChange
        )).toOpaque()

        g_signal_connect_data(
            gpointer(calendar),
            "day-selected",
            unsafeBitCast({ (_: gpointer?, userData: gpointer?) in
                let box = Unmanaged<DatePickerBox>.fromOpaque(userData!).takeUnretainedValue()
                var y: gint = 0, m: gint = 0, d: gint = 0
                gtk_swift_calendar_get_ymd(box.calendar, &y, &m, &d)
                let dc = SwiftOpenUI.DateComponents(year: Int(y), month: Int(m), day: Int(d))
                if let binding = box.binding, dc != binding.wrappedValue {
                    binding.wrappedValue = dc
                }
                box.onChange?(dc)
            } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self),
            callbackBox,
            { (userData: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                Unmanaged<DatePickerBox>.fromOpaque(userData!).release()
            },
            GConnectFlags(rawValue: 0)
        )

        gtkApplyEnabledState(to: box)
        return opaqueFromWidget(box)
    }
}

// MARK: - GeometryReader GTK extension

/// A GeometryReader's box and its content, which has a host of its own: it
/// is built once the size is known, and again for each new one.
private class GeometryReaderContext {
    /// Retained by its container, which is in the box.
    weak var host: GTKViewHost?
    var renderScheduled = false
    var idleRetryCount = 0
    /// The size the content is built for; nil before the first build.
    private(set) var size: GeometrySize?

    /// `size`: the one a rebuilt GeometryReader's content had.
    init(size: GeometrySize?) { self.size = size }

    /// Build the content for a size, unless it's built for it already.
    func render(width: Double, height: Double) {
        guard let host, size.map({ $0.width != width || $0.height != height }) ?? true else { return }
        size = GeometrySize(width: width, height: height)
        host.lifecycle.geometrySize = size
        host.rebuildNow()
    }
}

/// A context and host for the content of `view`, at the current path. Its
/// views keep their state and appearance across new sizes and the parent's
/// rebuilds.
private func gtkMakeGeometryHost<Content: View>(
    for view: GeometryReader<Content>
) -> (GeometryReaderContext, GTKViewHost) {
    let lifecycle = gtkCurrentPassLifecycle()?.adoptChild(view) ?? GTKLifecycle()
    let foreground = _gtkCurrentForegroundColor
    let context = GeometryReaderContext(size: lifecycle.geometrySize)
    let content = {
        gtkTrackOwnReads { view.content(GeometryProxy(size: context.size ?? GeometrySize(width: 0, height: 0))) }
    }
    let host = GTKViewHost(buildBody: { [weak navigation = getCurrentNavigationContext()] in
        // What the views around the GeometryReader set, as for a lazy row.
        let previousForeground = _gtkCurrentForegroundColor
        let previousNavigation = getCurrentNavigationContext()
        gtkSetCurrentForegroundColor(foreground)
        setCurrentNavigationContext(navigation)
        defer {
            gtkSetCurrentForegroundColor(previousForeground)
            setCurrentNavigationContext(previousNavigation)
        }
        return gtkRenderView(content())
    }, lifecycle: lifecycle)
    host.tracksOwnReads = true
    host.describeBody = { gtkDescribeView(content()) }
    host.joinHostAround()
    context.host = host
    return (context, host)
}

private let geometryMapCallback: @convention(c) (
    gpointer?, gpointer?
) -> Void = { widgetPtr, _ in
    guard let widgetPtr = widgetPtr else { return }
    let widget = UnsafeMutableRawPointer(widgetPtr).assumingMemoryBound(to: GtkWidget.self)
    let gobject = UnsafeMutableRawPointer(widgetPtr).assumingMemoryBound(to: GObject.self)
    guard let contextPtr = g_object_get_data(gobject, "gtk-swift-geometry-context") else { return }
    let context = Unmanaged<GeometryReaderContext>.fromOpaque(contextPtr).takeUnretainedValue()
    // Shown again: the tick callback follows the size from here.
    guard !context.renderScheduled, context.size == nil else { return }

    // Walk ancestors to find one with valid dimensions
    var ancestor = gtk_widget_get_parent(widget)
    while let a = ancestor {
        let aw = Double(gtk_widget_get_width(a))
        let ah = Double(gtk_widget_get_height(a))
        if aw > 1, ah > 1 {
            context.render(width: aw, height: ah)
            return
        }
        ancestor = gtk_widget_get_parent(a)
    }

    // Defer to idle handler
    context.renderScheduled = true
    context.idleRetryCount = 0
    g_object_ref(gpointer(widgetPtr))
    g_idle_add({ userData -> gboolean in
        guard let userData = userData else { return 0 }
        let widget = UnsafeMutableRawPointer(userData).assumingMemoryBound(to: GtkWidget.self)
        guard gtk_swift_is_widget(widget) != 0 else {
            g_object_unref(userData)
            return 0
        }

        let gobject = UnsafeMutableRawPointer(userData).assumingMemoryBound(to: GObject.self)
        guard let contextPtr = g_object_get_data(gobject, "gtk-swift-geometry-context") else {
            g_object_unref(userData)
            return 0
        }
        let context = Unmanaged<GeometryReaderContext>.fromOpaque(contextPtr).takeUnretainedValue()

        let width = Double(gtk_widget_get_width(widget))
        let height = Double(gtk_widget_get_height(widget))

        if width <= 1 || height <= 1 {
            context.idleRetryCount += 1
            if context.idleRetryCount <= 10 {
                return 1 // retry
            }
            context.renderScheduled = false
            g_object_unref(userData)
            return 0
        }

        context.renderScheduled = false
        context.render(width: width, height: height)
        g_object_unref(userData)
        return 0
    }, widgetPtr)
}

/// Tick callback: checks if the widget's allocated size changed since the last
/// render and re-renders content if so.  The tick callback fires once per frame
/// (~60 Hz) but only re-renders on actual size changes, so the cost is just two
/// integer reads per frame.  The callback is removed when the widget is unmapped.
private let geometryTickCallback: GtkTickCallback = { widget, _, userData in
    guard let widget = widget else { return 0 }
    let gobject = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
    guard let contextPtr = g_object_get_data(gobject, "gtk-swift-geometry-context") else {
        return 0 // G_SOURCE_REMOVE
    }
    let context = Unmanaged<GeometryReaderContext>.fromOpaque(contextPtr).takeUnretainedValue()

    let w = Double(gtk_widget_get_width(widget))
    let h = Double(gtk_widget_get_height(widget))
    if w > 1, h > 1 { context.render(width: w, height: h) }
    return 1 // G_SOURCE_CONTINUE
}

extension GeometryReader: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
        gtk_widget_set_hexpand(box, 1)
        gtk_widget_set_vexpand(box, 1)

        let (context, host) = gtkMakeGeometryHost(for: self)
        gtk_box_append(boxPointer(box), host.container)
        let contextPtr = Unmanaged.passRetained(context).toOpaque()
        let gobject = UnsafeMutableRawPointer(box).assumingMemoryBound(to: GObject.self)
        g_object_set_data_full(gobject, "gtk-swift-geometry-context", contextPtr,
            { userData in Unmanaged<GeometryReaderContext>.fromOpaque(userData!).release() })

        // Rebuilt with its parent: the size is known.
        if context.size != nil { _ = gtkBuildNewHost(host) }

        // Initial render on first display
        g_signal_connect_data(
            gpointer(box), "map",
            unsafeBitCast(geometryMapCallback, to: GCallback.self),
            nil, nil, GConnectFlags(rawValue: 0))

        // Track size changes via tick callback (fires per frame, re-renders
        // only when allocated size actually changes).  The tick callback is
        // automatically paused when the widget is unmapped.
        _ = gtk_widget_add_tick_callback(
            box,
            geometryTickCallback,
            nil, nil
        )

        return opaqueFromWidget(box)
    }
}

// MARK: - Searchable GTK extension

private class SearchSuggestionActionBox {
    let completion: String
    let textBinding: Binding<String>
    let entry: UnsafeMutablePointer<GtkWidget>

    init(completion: String, textBinding: Binding<String>, entry: UnsafeMutablePointer<GtkWidget>) {
        self.completion = completion
        self.textBinding = textBinding
        self.entry = entry
    }
}

private class SearchScopeActionBox {
    let scopeID: String
    let button: UnsafeMutablePointer<GtkWidget>
    let selectScope: (String) -> Void

    init(scopeID: String, button: UnsafeMutablePointer<GtkWidget>, selectScope: @escaping (String) -> Void) {
        self.scopeID = scopeID
        self.button = button
        self.selectScope = selectScope
    }
}

private class SearchBox {
    let entry: UnsafeMutablePointer<GtkWidget>
    let binding: Binding<String>
    let isPresented: Binding<Bool>?

    init(entry: UnsafeMutablePointer<GtkWidget>, binding: Binding<String>, isPresented: Binding<Bool>? = nil) {
        self.entry = entry
        self.binding = binding
        self.isPresented = isPresented
    }
}

extension SearchableView: GTKRendersChildrenUntracked, GTKRenderable, GTKDescribable {
    public func gtkDescribeNode() -> GTK4DescriptorNode {
        let (query, presented) = gtkTrackOwnReads { (text.wrappedValue, isPresented?.wrappedValue) }
        return GTK4DescriptorNode(
            kind: .searchable, typeName: "SearchableView",
            props: .searchable(GTK4SearchableDescriptor(
                text: query,
                prompt: prompt,
                placement: placement,
                isPresented: presented,
                tokens: tokens,
                tokenMode: tokenMode,
                suggestions: suggestions,
                suggestionMode: suggestionMode,
                scopes: scopes,
                scopeMode: scopeMode,
                selectedScopeID: selectedScopeID)),
            children: [gtkDescribeView(content)])
    }

    public func gtkCreateWidget() -> OpaquePointer {
        let box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
        let boxPtr = boxPointer(box)

        let entry = gtk_swift_search_entry_new()!
        gtkKeyInput(entry, Self.self)
        if !prompt.isEmpty {
            g_object_set_property_string(entry, "placeholder-text", prompt)
        }
        gtk_box_append(boxPtr, entry)
        gtkInstallIMECompositionGuard(on: entry)

        let (query, presented) = gtkTrackOwnReads { (text.wrappedValue, isPresented?.wrappedValue) }
        if !query.isEmpty {
            gtk_swift_editable_set_text(entry, query)
        }

        // Honor isPresented: hide entire search UI surface when false
        let isDismissed = presented == false
        if isDismissed {
            gtk_widget_set_visible(entry, 0)
        }

        let binding = text
        let presentedBinding = isPresented
        let callbackBox = Unmanaged.passRetained(
            SearchBox(entry: entry, binding: binding, isPresented: presentedBinding)
        ).toOpaque()

        g_signal_connect_data(
            gpointer(entry),
            "search-changed",
            unsafeBitCast({ (_: gpointer?, userData: gpointer?) in
                let box = Unmanaged<SearchBox>.fromOpaque(userData!).takeUnretainedValue()
                let cStr = gtk_swift_editable_get_text(box.entry)
                let newValue = cStr.map { String(cString: $0) } ?? ""
                if newValue != box.binding.wrappedValue {
                    box.binding.wrappedValue = newValue
                }
            } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self),
            callbackBox,
            { (userData: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                Unmanaged<SearchBox>.fromOpaque(userData!).release()
            },
            GConnectFlags(rawValue: 0)
        )

        // Render token labels between search entry and content
        if !tokens.isEmpty {
            let tokenRow = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 4)!
            gtk_widget_set_margin_start(tokenRow, 4)
            gtk_widget_set_margin_end(tokenRow, 4)
            gtk_widget_set_margin_top(tokenRow, 2)
            gtk_widget_set_margin_bottom(tokenRow, 2)
            for token in tokens {
                let label = gtk_label_new(token.label)!
                gtk_widget_add_css_class(label, "dim-label")
                gtk_box_append(boxPointer(tokenRow), label)
            }
            if isDismissed { gtk_widget_set_visible(tokenRow, 0) }
            gtk_box_append(boxPtr, tokenRow)
        }

        // Render suggestion rows as clickable buttons
        if !suggestions.isEmpty {
            let suggestionBox = gtk_box_new(GTK_ORIENTATION_VERTICAL, 2)!
            gtk_widget_set_margin_start(suggestionBox, 4)
            gtk_widget_set_margin_end(suggestionBox, 4)
            for suggestion in suggestions {
                let btn = gtk_button_new_with_label(suggestion.label)!
                gtk_widget_set_halign(btn, GTK_ALIGN_START)
                let completionText = suggestion.completion ?? suggestion.label
                let textBinding = text
                let searchEntry = entry
                let actionBox = Unmanaged.passRetained(
                    SearchSuggestionActionBox(completion: completionText, textBinding: textBinding, entry: searchEntry)
                ).toOpaque()
                g_signal_connect_data(
                    gpointer(btn),
                    "clicked",
                    unsafeBitCast({ (_: gpointer?, userData: gpointer?) in
                        let box = Unmanaged<SearchSuggestionActionBox>.fromOpaque(userData!).takeUnretainedValue()
                        box.textBinding.wrappedValue = box.completion
                        gtk_swift_editable_set_text(box.entry, box.completion)
                    } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self),
                    actionBox,
                    { (userData: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                        Unmanaged<SearchSuggestionActionBox>.fromOpaque(userData!).release()
                    },
                    GConnectFlags(rawValue: 0)
                )
                gtk_box_append(boxPointer(suggestionBox), btn)
            }
            if isDismissed { gtk_widget_set_visible(suggestionBox, 0) }
            gtk_box_append(boxPtr, suggestionBox)
        }

        // Render scope row as horizontal toggle buttons
        if !scopes.isEmpty {
            let scopeRow = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 4)!
            gtk_widget_set_margin_start(scopeRow, 4)
            gtk_widget_set_margin_end(scopeRow, 4)
            gtk_widget_set_margin_top(scopeRow, 2)
            gtk_widget_set_margin_bottom(scopeRow, 2)
            let scopeSelector: (String) -> Void = { [self] id in self.selectScope(id: id) }
            var firstScopeBtn: UnsafeMutablePointer<GtkWidget>? = nil
            for scope in scopes {
                let btn = gtk_toggle_button_new_with_label(scope.label)!
                // Group all scope buttons so only one can be active
                if let group = firstScopeBtn {
                    gtk_swift_toggle_button_set_group(btn, group)
                } else {
                    firstScopeBtn = btn
                }
                if selectedScopeID == scope.id {
                    gtk_swift_toggle_button_set_active(btn, 1)
                }
                let actionBox = Unmanaged.passRetained(
                    SearchScopeActionBox(scopeID: scope.id, button: btn, selectScope: scopeSelector)
                ).toOpaque()
                g_signal_connect_data(
                    gpointer(btn),
                    "toggled",
                    unsafeBitCast({ (_: gpointer?, userData: gpointer?) in
                        let box = Unmanaged<SearchScopeActionBox>.fromOpaque(userData!).takeUnretainedValue()
                        // Only write back when toggling on, not off
                        guard gtk_swift_toggle_button_get_active(box.button) != 0 else { return }
                        box.selectScope(box.scopeID)
                    } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self),
                    actionBox,
                    { (userData: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                        Unmanaged<SearchScopeActionBox>.fromOpaque(userData!).release()
                    },
                    GConnectFlags(rawValue: 0)
                )
                gtk_box_append(boxPointer(scopeRow), btn)
            }
            if isDismissed { gtk_widget_set_visible(scopeRow, 0) }
            gtk_box_append(boxPtr, scopeRow)
        }

        let contentWidget = widgetFromOpaque(gtkRenderView(content))
        gtk_widget_set_vexpand(contentWidget, 1)
        gtk_box_append(boxPtr, contentWidget)

        return opaqueFromWidget(box)
    }
}

// MARK: - Menu GTK extension

/// Holds menu action closures for lifetime management.
private class MenuActionBox {
    var actions: [ClosureBox] = []
}

extension Menu: GTKRendersChildrenUntracked, GTKRenderable, GTKDescribable {
    public func gtkDescribeNode() -> GTK4DescriptorNode {
        // In the order of the widgets: the button's label, then its popover.
        var node = GTK4DescriptorNode(kind: .composite, typeName: "Menu",
                                      children: [withViewPathComponent(.child(0)) { gtkDescribeView(label) },
                                                 withViewPathComponent(.child(1)) { gtkDescribeView(content) }])
        node.isEnoughOnlyDuringDrag = true
        return node
    }

    public func gtkCreateWidget() -> OpaquePointer {
        let button = gtk_menu_button_new()!

        // View-shaped trigger: the rendered `label` becomes the button's
        // child (SwiftUI's `Menu { } label: { <view> }`).
        let labelWidget = widgetFromOpaque(withViewPathComponent(.child(0)) { gtkRenderView(label) })
        gtk_swift_menu_button_set_child(button, labelWidget)

        // .menuStyle(.borderlessButton) → drop the frame/chrome.
        if getCurrentEnvironment().menuStyle == .borderlessButton {
            gtk_swift_menu_button_set_has_frame(button, 0)
        }

        // View-shaped items in a custom popover. Items are ordinary views
        // (Buttons), so their actions + env capture already work via the
        // normal Button render path.
        let popover = gtk_popover_new()!
        let contentWidget = widgetFromOpaque(withViewPathComponent(.child(1)) {
            gtkWithoutColorAround { gtkRenderView(content) }
        })
        gtk_swift_popover_set_child(popover, contentWidget)
        gtk_swift_menu_button_set_popover(button, popover)

        // A custom (non-model) popover doesn't auto-close on item tap, so
        // dismiss after each item button fires. Act-then-dismiss is safe:
        // `@State` lives in the view model, not the widget, so hiding the
        // popover can't drop the mutation (the button's own `clicked`
        // handler is connected first, so it runs before this popdown).
        gtkConnectButtonsToPopdown(in: contentWidget, popover: popover)

        return opaqueFromWidget(button)
    }
}

/// Connects every descendant `GtkButton` of a menu popover's content to
/// pop the popover down after it fires (menu-item dismissal).
private func gtkConnectButtonsToPopdown(in widget: UnsafeMutablePointer<GtkWidget>,
                                         popover: UnsafeMutablePointer<GtkWidget>) {
    var buttons: [UnsafeMutablePointer<GtkWidget>] = []
    collectGtkButtons(in: widget, into: &buttons)
    for btn in buttons {
        let box = Unmanaged.passRetained(ClosureBox {
            // Liveness guard: an item tap can change state and trigger a
            // synchronous rebuild that disposes this menu and frees its
            // popover before this act-then-dismiss handler runs. Skip the
            // popdown if the popover is no longer a live widget. (The shim
            // also GTK_IS_POPOVER-guards as belt-and-suspenders.)
            if gtk_swift_is_widget(popover) != 0 {
                gtk_swift_popover_popdown(popover)
            }
        }).toOpaque()
        g_signal_connect_data(
            gpointer(btn), "clicked",
            unsafeBitCast({ (_: gpointer?, ud: gpointer?) in
                guard let ud else { return }
                Unmanaged<ClosureBox>.fromOpaque(ud).takeUnretainedValue().closure()
            } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self),
            box,
            { (data: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                if let data { Unmanaged<ClosureBox>.fromOpaque(data).release() }
            },
            GConnectFlags(rawValue: 0))
    }
}

private func collectGtkButtons(in widget: UnsafeMutablePointer<GtkWidget>,
                                into result: inout [UnsafeMutablePointer<GtkWidget>]) {
    guard gtk_swift_is_widget(widget) != 0 else { return }
    let typeName = String(cString: g_type_name(gtk_swift_get_widget_type(widget)))
    if typeName == "GtkButton" {
        result.append(widget)
        return
    }
    var child = gtk_widget_get_first_child(widget)
    while let c = child {
        collectGtkButtons(in: c, into: &result)
        child = gtk_widget_get_next_sibling(c)
    }
}

private func gtkBuildMenuModel(elements: [MenuElement], menu: gpointer,
                                actionGroup: UnsafeMutablePointer<GSimpleActionGroup>,
                                actionBox: MenuActionBox,
                                actionIndex: inout Int) {
    // Split elements by dividers into sections for visual separation.
    var sections: [[MenuElement]] = [[]]
    for element in elements {
        if case .divider = element {
            sections.append([])
        } else {
            sections[sections.count - 1].append(element)
        }
    }

    if sections.count <= 1 {
        // No dividers — add items directly
        for element in elements {
            gtkAddMenuElement(element, to: menu, actionGroup: actionGroup,
                              actionBox: actionBox, actionIndex: &actionIndex)
        }
    } else {
        // Multiple sections — wrap each group in a GMenu section
        for section in sections where !section.isEmpty {
            let sectionMenu = gtk_swift_menu_new()!
            for element in section {
                gtkAddMenuElement(element, to: sectionMenu, actionGroup: actionGroup,
                                  actionBox: actionBox, actionIndex: &actionIndex)
            }
            gtk_swift_menu_append_section(menu, nil, sectionMenu)
        }
    }
}

private func gtkAddMenuElement(_ element: MenuElement, to menu: gpointer,
                                actionGroup: UnsafeMutablePointer<GSimpleActionGroup>,
                                actionBox: MenuActionBox,
                                actionIndex: inout Int) {
    switch element {
    case .item(let label, let action):
        let actionName = "action\(actionIndex)"
        actionIndex += 1

        let gAction = g_simple_action_new(actionName, nil)!

        let box = ClosureBox(bindActionToCurrentEnvironment(action))
        actionBox.actions.append(box)
        let boxPtr = Unmanaged.passUnretained(box).toOpaque()

        g_signal_connect_data(
            gpointer(gAction),
            "activate",
            unsafeBitCast({ (_: gpointer?, _: gpointer?, userData: gpointer?) in
                let box = Unmanaged<ClosureBox>.fromOpaque(userData!).takeUnretainedValue()
                box.closure()
            } as @convention(c) (gpointer?, gpointer?, gpointer?) -> Void, to: GCallback.self),
            boxPtr, nil,
            GConnectFlags(rawValue: 0)
        )

        gtk_swift_action_map_add_action(gpointer(actionGroup), gpointer(gAction))
        gtk_swift_menu_append(menu, label, "menu.\(actionName)")

    case .submenu(let label, let children):
        let submenu = gtk_swift_menu_new()!
        gtkBuildMenuModel(elements: children, menu: submenu,
                          actionGroup: actionGroup, actionBox: actionBox,
                          actionIndex: &actionIndex)
        gtk_swift_menu_append_submenu(menu, label, submenu)

    case .divider:
        break // handled at section level
    }
}

// MARK: - Toolbar GTK extension

extension ToolbarItem: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        gtkRenderView(content)
    }
}

extension ToolbarView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        // Render the content; toolbar items are extracted by NavigationStack
        // via the ToolbarProvider protocol during header bar construction.
        gtkRenderView(content)
    }
}

extension ToolbarConfigurationView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        gtkRenderView(content)
    }
}

// MARK: - ConfirmationDialog GTK extension

extension ConfirmationDialogView: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let widget = widgetFromOpaque(gtkRenderView(content))
        if let configuration = dismissalConfirmationConfiguration {
            GTKDismissalQuestion(configuration).attach(to: widget)
        }

        let anchor: UnsafeMutablePointer<GtkWidget>
        if let host = GTKViewHost.getCurrentRebuilding() {
            anchor = host.container
        } else {
            anchor = widget
        }
        // Whether it is open is kept by this view's identity, not on the
        // anchor, which a rebuild can recreate (#230).
        let presentation = gtkPresentationState(Self.self, anchor: anchor)
        presentation.rendered(widget)
        // The sheet this is in asks the question itself, as it was closed.
        let questions = !participatesInDismissalInterception ? [] : gtk_widget_get_root(anchor).map {
            gtkDismissalQuestions(of: UnsafeMutableRawPointer($0).assumingMemoryBound(to: GtkWindow.self))
        } ?? []
        guard gtkTrackOwnReads({ isPresented.wrappedValue }) else {
            gtkDismissDialog(key: "swift-dialog", presentation: presentation)
            questions.forEach { gtk_window_destroy($0) }
            return opaqueFromWidget(widget)
        }
        let content = GTKDialog.Content(title: title, showsTitle: titleVisibility != .hidden,
                                        message: message, buttons: buttons, isPresented: isPresented)
        guard questions.isEmpty else {
            for question in questions { gtkDialog(ofQuestion: question)?.update(content) }
            return opaqueFromWidget(widget)
        }
        gtkPresentDialog(.confirmation, content, key: "swift-dialog", anchor: anchor, presentation: presentation)
        return opaqueFromWidget(widget)
    }
}

// MARK: - Canvas GTK extension

/// Wraps draw closure for C callback bridging.
class DrawClosureBox {
    var closure: (DrawingContext, Int, Int) -> Void
    init(_ closure: @escaping (DrawingContext, Int, Int) -> Void) {
        self.closure = closure
    }
}

class SizedDrawClosureBox {
    var closure: (DrawingContext, Int, Int) -> Void
    var sizedClosure: ((DrawingContext, CGSize) -> Void)?
    init(_ closure: @escaping (DrawingContext, Int, Int) -> Void,
         sized: ((DrawingContext, CGSize) -> Void)? = nil) {
        self.closure = closure
        self.sizedClosure = sized
    }
}

extension DrawingContext {
    // MARK: - Color
    public func setColor(r: Double, g: Double, b: Double) {
        gtk_swift_cairo_set_source_rgb(cr, r, g, b)
    }
    public func setColor(r: Double, g: Double, b: Double, a: Double) {
        gtk_swift_cairo_set_source_rgba(cr, r, g, b, a)
    }

    // MARK: - Line style
    public func setLineWidth(_ width: Double) {
        gtk_swift_cairo_set_line_width(cr, width)
    }
    public func setLineCap(_ cap: LineCap) {
        let v: cairo_line_cap_t
        switch cap {
        case .butt:   v = CAIRO_LINE_CAP_BUTT
        case .round:  v = CAIRO_LINE_CAP_ROUND
        case .square: v = CAIRO_LINE_CAP_SQUARE
        }
        gtk_swift_cairo_set_line_cap(cr, v)
    }
    public func setLineJoin(_ join: LineJoin) {
        let v: cairo_line_join_t
        switch join {
        case .miter: v = CAIRO_LINE_JOIN_MITER
        case .round: v = CAIRO_LINE_JOIN_ROUND
        case .bevel: v = CAIRO_LINE_JOIN_BEVEL
        }
        gtk_swift_cairo_set_line_join(cr, v)
    }

    // MARK: - Path operations
    public func moveTo(x: Double, y: Double) {
        gtk_swift_cairo_move_to(cr, x, y)
    }
    public func lineTo(x: Double, y: Double) {
        gtk_swift_cairo_line_to(cr, x, y)
    }
    public func rectangle(x: Double, y: Double, width: Double, height: Double) {
        gtk_swift_cairo_rectangle(cr, x, y, width, height)
    }
    public func arc(centerX: Double, centerY: Double, radius: Double,
                    startAngle: Double = 0, endAngle: Double = .pi * 2) {
        gtk_swift_cairo_arc(cr, centerX, centerY, radius, startAngle, endAngle)
    }

    // MARK: - Drawing
    public func stroke() { gtk_swift_cairo_stroke(cr) }
    public func fill() { gtk_swift_cairo_fill(cr) }
    public func paint() { gtk_swift_cairo_paint(cr) }

    // MARK: - State
    public func save() { gtk_swift_cairo_save(cr) }
    public func restore() { gtk_swift_cairo_restore(cr) }
    public func scale(x: Double, y: Double) { gtk_swift_cairo_scale(cr, x, y) }

    // MARK: - Surface painting
    public func setSourceSurface(_ surface: OpaquePointer, x: Double = 0, y: Double = 0) {
        gtk_swift_cairo_set_source_surface(cr, surface, x, y)
    }

    // MARK: - Path-based drawing

    /// Stroke a Path with the given shading and style.
    public func stroke(_ path: Path, with shading: Shading, style: StrokeStyle = StrokeStyle()) {
        let (r, g, b, a) = shading.colorComponents
        gtk_swift_cairo_set_source_rgba(cr, r, g, b, a)
        gtk_swift_cairo_set_line_width(cr, Double(style.lineWidth))

        let cairoCap: cairo_line_cap_t
        switch style.lineCap {
        case .butt:   cairoCap = CAIRO_LINE_CAP_BUTT
        case .round:  cairoCap = CAIRO_LINE_CAP_ROUND
        case .square: cairoCap = CAIRO_LINE_CAP_SQUARE
        }
        gtk_swift_cairo_set_line_cap(cr, cairoCap)

        let cairoJoin: cairo_line_join_t
        switch style.lineJoin {
        case .miter: cairoJoin = CAIRO_LINE_JOIN_MITER
        case .bevel: cairoJoin = CAIRO_LINE_JOIN_BEVEL
        case .round: cairoJoin = CAIRO_LINE_JOIN_ROUND
        }
        gtk_swift_cairo_set_line_join(cr, cairoJoin)

        // Apply dash pattern if specified. Empty = solid; a non-empty array
        // draws alternating on/off segments (e.g. [8, 4] = 8pt dash, 4pt gap).
        if style.dash.isEmpty {
            gtk_swift_cairo_set_dash(cr, nil, 0, 0)
        } else {
            let dashes = style.dash.map { Double($0) }
            dashes.withUnsafeBufferPointer { buf in
                gtk_swift_cairo_set_dash(cr, buf.baseAddress, Int32(buf.count), Double(style.dashPhase))
            }
        }

        applyPathElements(path)
        gtk_swift_cairo_stroke(cr)
    }

    /// Fill a Path with the given shading.
    public func fill(_ path: Path, with shading: Shading) {
        let (r, g, b, a) = shading.colorComponents
        gtk_swift_cairo_set_source_rgba(cr, r, g, b, a)
        applyPathElements(path)
        gtk_swift_cairo_fill(cr)
    }

    /// Walk path elements and emit corresponding Cairo calls.
    private func applyPathElements(_ path: Path) {
        gtk_swift_cairo_new_path(cr)
        for element in path.elements {
            switch element {
            case .moveTo(let pt):
                gtk_swift_cairo_move_to(cr, Double(pt.x), Double(pt.y))
            case .lineTo(let pt):
                gtk_swift_cairo_line_to(cr, Double(pt.x), Double(pt.y))
            case .curve(let end, let c1, let c2):
                gtk_swift_cairo_curve_to(cr,
                    Double(c1.x), Double(c1.y),
                    Double(c2.x), Double(c2.y),
                    Double(end.x), Double(end.y))
            case .arc(let center, let radius, let startAngle, let endAngle, let clockwise):
                // SwiftUI clockwise = visually CW in y-down = cairo_arc_negative
                if clockwise {
                    gtk_swift_cairo_arc_negative(cr,
                        Double(center.x), Double(center.y), Double(radius),
                        Double(startAngle), Double(endAngle))
                } else {
                    gtk_swift_cairo_arc(cr,
                        Double(center.x), Double(center.y), Double(radius),
                        Double(startAngle), Double(endAngle))
                }
            case .ellipse(let center, let rx, let ry):
                guard rx > 0 && ry > 0 else { continue }
                gtk_swift_cairo_save(cr)
                gtk_swift_cairo_scale(cr, 1.0, Double(ry / rx))
                gtk_swift_cairo_arc(cr,
                    Double(center.x), Double(center.y) * Double(rx / ry), Double(rx),
                    0, 2 * .pi)
                gtk_swift_cairo_restore(cr)
            case .closeSubpath:
                gtk_swift_cairo_close_path(cr)
            }
        }
    }
}

extension Canvas: GTKRenderable, GTKDescribable {
    public func gtkDescribeNode() -> GTK4DescriptorNode {
        gtkCollectCanvasPayload(GTK4CanvasPayload(
            width: width,
            height: height,
            drawHandler: drawHandler,
            sizedDrawHandler: sizedDrawHandler
        ))
        return GTK4DescriptorNode(
            kind: .canvas,
            typeName: "Canvas",
            props: .canvas(GTK4CanvasDescriptor(width: width, height: height))
        )
    }

    public func gtkCreateWidget() -> OpaquePointer {
        let area = gtk_drawing_area_new()!

        if width > 0 {
            gtk_swift_drawing_area_set_content_width(area, gint(width))
        }
        if height > 0 {
            gtk_swift_drawing_area_set_content_height(area, gint(height))
        }

        // When no explicit size is set, expand to fill available space
        // (matches SwiftUI Canvas which fills its proposed size).
        if width <= 0 {
            gtk_widget_set_hexpand(area, 1)
        }
        if height <= 0 {
            gtk_widget_set_vexpand(area, 1)
        }

        let box = Unmanaged.passRetained(
            SizedDrawClosureBox(drawHandler, sized: sizedDrawHandler)
        ).toOpaque()
        let gobject = UnsafeMutableRawPointer(area).assumingMemoryBound(to: GObject.self)
        g_object_set_data(gobject, "gtk-swift-canvas-draw-box", box)
        gtkMarkHostedNodeKind(area, kind: .canvas)

        gtk_swift_drawing_area_set_draw_func(
            area,
            { (widget: UnsafeMutablePointer<GtkWidget>?,
               cr: OpaquePointer?,
               w: gint, h: gint,
               userData: gpointer?) in
                guard let cr = cr, let userData = userData else { return }
                let box = Unmanaged<SizedDrawClosureBox>.fromOpaque(userData).takeUnretainedValue()
                let context = DrawingContext(cr: cr)
                if let sizedHandler = box.sizedClosure {
                    sizedHandler(context, CGSize(width: CGFloat(w), height: CGFloat(h)))
                } else {
                    box.closure(context, Int(w), Int(h))
                }
            },
            box,
            { (userData: gpointer?) in
                guard let userData = userData else { return }
                Unmanaged<SizedDrawClosureBox>.fromOpaque(userData).release()
            }
        )

        return opaqueFromWidget(area)
    }
}

// MARK: - Foreground color propagation for Cairo rendering
//
// ForegroundColorView applies CSS color: to widgets, but GtkDrawingArea
// Cairo callbacks can't read CSS properties. Track the current foreground
// color in a render-time thread-local so bare shapes can read it.

var _gtkCurrentForegroundColor: Color?

func gtkGetCurrentForegroundColor() -> Color {
    _gtkCurrentForegroundColor ?? Color(red: 0.0, green: 0.0, blue: 0.0, opacity: 1.0)
}

func gtkSetCurrentForegroundColor(_ color: Color?) {
    _gtkCurrentForegroundColor = color
}

// MARK: - Shape view rendering

/// Closure box for shape draw callbacks. Holds the path generator and
/// fill/stroke configuration so the Cairo callback can render the shape.
private class ShapeDrawBox {
    enum Mode {
        case fill(r: Double, g: Double, b: Double, a: Double)
        case stroke(r: Double, g: Double, b: Double, a: Double, style: StrokeStyle)
        /// Filled with the text color where it is.
        case textColor
    }
    let pathGenerator: (CGRect) -> Path
    let mode: Mode
    /// Device-independent pixels the drawing area extends past the shape's
    /// frame on every side (see `gtkWrapShapeWithOutset`). The path is
    /// generated in the frame's rect, inset by this much from the area.
    let outset: Int

    init(pathGenerator: @escaping (CGRect) -> Path, mode: Mode, outset: Int = 0) {
        self.pathGenerator = pathGenerator
        self.mode = mode
        self.outset = outset
    }
}

/// Create a GtkDrawingArea that renders a shape via Cairo.
private func gtkCreateShapeWidget(box: ShapeDrawBox) -> OpaquePointer {
    let area = gtk_drawing_area_new()!
    gtk_widget_set_hexpand(area, 1)
    gtk_widget_set_vexpand(area, 1)

    // A stroked shape's interior is hit-transparent in SwiftUI — only the
    // stroke line is a solid hit region — so a `.strokeBorder` used as an
    // `.overlay` must let pointer events reach the content beneath it. A
    // GtkDrawingArea targets its whole allocation by default, which would
    // otherwise swallow those clicks (e.g. a bordered TextField becomes
    // unfocusable and untypeable). Drawing areas have no children, so
    // pruning them from picking is safe; fill shapes keep default
    // targeting because a filled overlay IS a solid hit region in SwiftUI.
    // A gesture modifier on the shape re-enables targeting (same path as
    // TapGestureView), so intentionally-tappable strokes still work.
    if case .stroke = box.mode {
        gtk_widget_set_can_target(area, 0)
    }

    let retained = Unmanaged.passRetained(box).toOpaque()

    gtk_swift_drawing_area_set_draw_func(
        area,
        { (widget: UnsafeMutablePointer<GtkWidget>?,
           cr: OpaquePointer?,
           w: gint, h: gint,
           userData: gpointer?) in
            guard let cr = cr, let userData = userData else { return }
            let box = Unmanaged<ShapeDrawBox>.fromOpaque(userData).takeUnretainedValue()
            let o = CGFloat(box.outset)
            let rect = CGRect(x: o, y: o, width: CGFloat(w) - 2 * o, height: CGFloat(h) - 2 * o)
            let path = box.pathGenerator(rect)
            let context = DrawingContext(cr: cr)

            switch box.mode {
            case .fill(let r, let g, let b, let a):
                context.fill(path, with: .color(Color(red: r, green: g, blue: b, opacity: a)))
            case .textColor:
                if let widget { context.fill(path, with: .color(gtkTextColor(at: widget))) }
            case .stroke(let r, let g, let b, let a, let style):
                context.stroke(path, with: .color(Color(red: r, green: g, blue: b, opacity: a)), style: style)
            }
        },
        retained,
        { (userData: gpointer?) in
            guard let userData = userData else { return }
            Unmanaged<ShapeDrawBox>.fromOpaque(userData).release()
        }
    )

    if box.outset > 0 {
        return gtkWrapShapeWithOutset(area, outset: box.outset)
    }
    return opaqueFromWidget(area)
}

// MARK: Stroke outset
//
// `.stroke()` centers the line on the shape's outline, so half of it lies
// outside the frame. SwiftUI draws that half; a GtkDrawingArea can only
// draw inside its own allocation. The area is therefore wrapped in a
// widget that reports the area's own size to layout but allocates it
// `outset` px larger on every side. GtkSwift layout containers don't clip
// (`gtk_swift_fixed_new`), so the overhang is drawn.

private let gtkSwiftShapeOutsetKey = "swiftopenui-shape-outset"

/// Px a stroke can reach past the outline: half the line width, times √2
/// for a miter or square cap at a right angle, plus 1px of antialiasing.
/// Sharper custom-path angles can still lose the tip of a miter.
private func gtkStrokeOutset(_ style: StrokeStyle) -> Int {
    Int((style.lineWidth / 2 * 2.0.squareRoot()).rounded(.up)) + 1
}

private func gtkWrapShapeWithOutset(
    _ area: UnsafeMutablePointer<GtkWidget>,
    outset: Int
) -> OpaquePointer {
    let wrapper = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
    gtk_box_append(boxPointer(wrapper), area)
    setWidgetDouble(wrapper, key: gtkSwiftShapeOutsetKey, value: Double(outset))
    gtk_widget_set_overflow(wrapper, GTK_OVERFLOW_VISIBLE)
    gtk_widget_set_hexpand(wrapper, gtk_widget_get_hexpand(area))
    gtk_widget_set_vexpand(wrapper, gtk_widget_get_vexpand(area))
    // Same hit rule as the bare area: a stroke is not a pointer target
    // unless a gesture modifier marks the returned widget interactive.
    gtk_widget_set_can_target(wrapper, gtk_widget_get_can_target(area))
    let manager = gtk_swift_custom_layout_new(
        shapeOutsetRequestModeCallback,
        shapeOutsetMeasureCallback,
        shapeOutsetAllocateCallback
    )!
    gtk_swift_widget_set_layout_manager(wrapper, manager)
    return opaqueFromWidget(wrapper)
}

private let shapeOutsetRequestModeCallback: @convention(c) (
    UnsafeMutablePointer<GtkWidget>?
) -> GtkSizeRequestMode = { _ in GTK_SIZE_REQUEST_CONSTANT_SIZE }

private let shapeOutsetMeasureCallback: @convention(c) (
    UnsafeMutablePointer<GtkWidget>?, GtkOrientation, gint,
    UnsafeMutablePointer<gint>?, UnsafeMutablePointer<gint>?,
    UnsafeMutablePointer<gint>?, UnsafeMutablePointer<gint>?
) -> Void = { widget, orientation, forSize, minOut, natOut, minBase, natBase in
    minBase?.pointee = -1
    natBase?.pointee = -1
    var mn: gint = 0, nt: gint = 0
    if let wrapper = widget, let area = gtk_widget_get_first_child(wrapper) {
        gtk_swift_widget_measure(area, orientation, forSize, &mn, &nt)
    }
    minOut?.pointee = mn
    natOut?.pointee = nt
}

private let shapeOutsetAllocateCallback: @convention(c) (
    UnsafeMutablePointer<GtkWidget>?, gint, gint, gint
) -> Void = { widget, width, height, _ in
    guard let wrapper = widget, let area = gtk_widget_get_first_child(wrapper) else { return }
    let o = Int32(getWidgetDouble(wrapper, key: gtkSwiftShapeOutsetKey) ?? 0)
    gtk_swift_allocate_child(area, -o, -o, width + 2 * o, height + 2 * o, -1)
}

/// Render a bare shape (no .fill() or .stroke()) filled with the current
/// foreground color (default black); in a borderless button's label with its
/// text color, dimmed or set.
private func gtkRenderBareShape<S: Shape>(_ shape: S) -> OpaquePointer {
    let fg = gtkGetCurrentForegroundColor()
    let isInLabel = getCurrentEnvironment().gtkBorderlessLabelIsEnabled != nil
    let box = ShapeDrawBox(
        pathGenerator: { rect in shape.path(in: rect) },
        mode: isInLabel ? .textColor : .fill(r: fg.red, g: fg.green, b: fg.blue, a: fg.alpha))
    return gtkCreateShapeWidget(box: box)
}

extension Circle: GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer { gtkRenderBareShape(self) }
}

extension Rectangle: GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer { gtkRenderBareShape(self) }
}

extension RoundedRectangle: GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer { gtkRenderBareShape(self) }
}

extension Capsule: GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer { gtkRenderBareShape(self) }
}

extension Ellipse: GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer { gtkRenderBareShape(self) }
}

extension FilledShape: GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let box = ShapeDrawBox(
            pathGenerator: { rect in self.shape.path(in: rect) },
            mode: .fill(r: color.red, g: color.green, b: color.blue, a: color.alpha))
        return gtkCreateShapeWidget(box: box)
    }
}

extension StrokedShape: GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let mode = ShapeDrawBox.Mode.stroke(
            r: color.red, g: color.green, b: color.blue, a: color.alpha, style: style)
        let box: ShapeDrawBox
        if isBorder {
            // strokeBorder: inset the outline so the whole line is inside.
            let inset = style.lineWidth / 2
            box = ShapeDrawBox(
                pathGenerator: { rect in self.shape.path(in: rect.insetBy(dx: inset, dy: inset)) },
                mode: mode)
        } else {
            box = ShapeDrawBox(
                pathGenerator: { rect in self.shape.path(in: rect) },
                mode: mode, outset: gtkStrokeOutset(style))
        }
        return gtkCreateShapeWidget(box: box)
    }
}

// MARK: - Stateful view rendering

private func gtkRenderStatefulView<V: View>(_ view: V) -> OpaquePointer {
    // Inside a parent's pass, take over this view's lifecycle from the host
    // the parent's last pass built, so a parent rebuild doesn't make this
    // view's contents appear again (#173), and restore this view's @State /
    // @StateObject from the view it replaces, by identity (RFC #37). This
    // keeps e.g. TaskModifierView's run-once state, so `.task` doesn't re-fire
    // on every parent rebuild. A parent host is current only during its
    // pass; a lazy row has a pass of its own (#192), the innermost while
    // it builds.
    let lifecycle = gtkCurrentPassLifecycle()?.adoptChild(view)
    let host = GTKViewHost(buildBody: gtkWithStackAndColorAround {
        gtkRenderView(gtkTrackOwnReads { view.body })
    }, lifecycle: lifecycle)
    host.tracksOwnReads = true
    host.describeBody = {
        gtkDescribeView(gtkTrackOwnReads { view.body })
    }
    host.holdsState = gtkViewHoldsState(view)

    installState(view, host: host)
    host.joinHostAround()
    return gtkBuildNewHost(host)
}

/// Build a new host's content for the first time and return its container.
func gtkBuildNewHost(_ host: GTKViewHost) -> OpaquePointer {
    let previousHost = GTKViewHost.getCurrentRebuilding()
    GTKViewHost.setCurrentRebuilding(host)
    beginDependencyTracking()
    let widget = host.buildBodyWithTracking()
    if let tracking = endDependencyTracking() {
        host.lastReadSet = tracking.readSet
        host.lastInputSnapshot = tracking.snapshots
    }
    GTKViewHost.setCurrentRebuilding(previousHost)

    let child = widgetFromOpaque(widget)
    // A state host keeps its content's edge for default stack spacing,
    // read at layout time, so a rebuilt content is followed.
    gtkMarkSpacingEdge(host.container, .passthrough)
    let childHexpand = gtk_widget_get_hexpand(child) != 0
    let childVexpand = gtk_widget_get_vexpand(child) != 0
    gtk_widget_set_hexpand(host.container, childHexpand ? 1 : 0)
    gtk_widget_set_vexpand(host.container, childVexpand ? 1 : 0)
    if childHexpand {
        gtk_widget_set_halign(child, GTK_ALIGN_FILL)
    }
    if childVexpand {
        gtk_widget_set_valign(child, GTK_ALIGN_FILL)
    }
    gtk_box_append(boxPointer(host.container), child)

    // Capture initial descriptor state so the narrow mutation path is
    // available from the very first @State change.  Without this, the
    // first rebuild always takes the full-teardown path, which destroys
    // gesture recognisers attached to child widgets (e.g. Canvas + onDrag).
    if let describeBody = host.describeBody {
        let previousEnvForDesc = getCurrentEnvironment()
        setCurrentEnvironment(host.capturedEnvironment)
        // Not the parent's reads either (#449).
        let described = GTKObservationScope.with(owner: nil) { gtkDescribeCapturingCanvasPayloads(describeBody) }
        setCurrentEnvironment(previousEnvForDesc)

        let identified = gtkIdentifyDescriptorTree(described.descriptor)
        let canvasPayloads = gtkCanvasPayloadsByIdentity(
            descriptorRoot: identified,
            payloads: described.canvasPayloads
        )
        host.lastRetainedDescriptor = gtkRetainDescriptorTree(identified)
        var executor = gtkMakeExecutorTree(
            from: identified,
            canvasPayloadsByIdentity: canvasPayloads
        )
        executor = gtkCaptureSupportedNativeSlots(
            from: child,
            descriptorRoot: identified,
            executorRoot: executor
        )
        host.retainedExecutor = executor
    }

    return opaqueFromWidget(host.container)
}

// MARK: - Safe Area GTK extensions

extension IgnoresSafeAreaView: GTKRendersChildrenUntracked, GTKRenderable, GTKDescribable {
    public func gtkDescribeNode() -> GTK4DescriptorNode {
        GTK4DescriptorNode(
            kind: .composite, typeName: "IgnoresSafeAreaView",
            children: [gtkDescribeView(content)])
    }

    public func gtkCreateWidget() -> OpaquePointer {
        // Passthrough in Batch 1 — GTK has no native safe-area reservation yet
        gtkRenderView(content)
    }
}

extension SafeAreaInsetView: GTKRendersChildrenUntracked, GTKRenderable, GTKDescribable {
    public func gtkDescribeNode() -> GTK4DescriptorNode {
        let insetFirst = edge == .top || edge == .leading
        // In the order of the children: canvases are matched by it.
        func describedContent() -> GTK4DescriptorNode { withViewPathComponent(.child(0)) { gtkDescribeView(content) } }
        func describedInset() -> GTK4DescriptorNode { withViewPathComponent(.child(1)) { gtkDescribeView(inset) } }
        let children = insetFirst ? [describedInset(), describedContent()] : [describedContent(), describedInset()]
        return GTK4DescriptorNode(
            kind: .safeAreaInset, typeName: "SafeAreaInsetView",
            props: .safeAreaInset(GTK4SafeAreaInsetDescriptor(
                edge: edge, alignment: alignment, spacing: spacing)),
            children: children)
    }

    public func gtkCreateWidget() -> OpaquePointer {
        let isVertical: Bool
        let insetFirst: Bool

        switch edge {
        case .top:
            isVertical = true
            insetFirst = true
        case .bottom:
            isVertical = true
            insetFirst = false
        case .leading:
            isVertical = false
            insetFirst = true
        case .trailing:
            isVertical = false
            insetFirst = false
        }

        let orientation = isVertical ? GTK_ORIENTATION_VERTICAL : GTK_ORIENTATION_HORIZONTAL
        let box = gtk_box_new(orientation, gint(spacing))!

        let contentWidget = widgetFromOpaque(withViewPathComponent(.child(0)) { gtkRenderView(content) })
        let insetWidget = widgetFromOpaque(withViewPathComponent(.child(1)) { gtkRenderView(inset) })

        // Cross-axis alignment for the inset content
        let crossAlign: GtkAlign
        switch alignment {
        case .horizontal(let hAlign):
            switch hAlign {
            case .leading:  crossAlign = GTK_ALIGN_START
            case .center:   crossAlign = GTK_ALIGN_CENTER
            case .trailing: crossAlign = GTK_ALIGN_END
            }
        case .vertical(let vAlign):
            switch vAlign {
            case .top:    crossAlign = GTK_ALIGN_START
            case .center: crossAlign = GTK_ALIGN_CENTER
            case .bottom: crossAlign = GTK_ALIGN_END
            }
        }

        if isVertical {
            gtk_widget_set_halign(insetWidget, crossAlign)
        } else {
            gtk_widget_set_valign(insetWidget, crossAlign)
        }

        if insetFirst {
            gtk_box_append(boxPointer(box), insetWidget)
            gtk_box_append(boxPointer(box), contentWidget)
        } else {
            gtk_box_append(boxPointer(box), contentWidget)
            gtk_box_append(boxPointer(box), insetWidget)
        }

        // Preserve expand flags from content — do not manufacture expansion
        if gtk_widget_get_hexpand(contentWidget) != 0 { gtk_widget_set_hexpand(box, 1) }
        if gtk_widget_get_vexpand(contentWidget) != 0 { gtk_widget_set_vexpand(box, 1) }

        return opaqueFromWidget(box)
    }
}

/// Synthetic safe-area padding default when length is nil (Batch A).
private let gtkSyntheticSafeAreaPadding = 16

/// Resolve per-edge safe-area padding. Negative lengths clamp to 0.
private func gtkResolveSafeAreaPadding(edges: Edge.Set, length: Int?) -> (top: Int, bottom: Int, leading: Int, trailing: Int) {
    let resolved = max(0, length ?? gtkSyntheticSafeAreaPadding)
    return (
        top: edges.contains(.top) ? resolved : 0,
        bottom: edges.contains(.bottom) ? resolved : 0,
        leading: edges.contains(.leading) ? resolved : 0,
        trailing: edges.contains(.trailing) ? resolved : 0
    )
}

extension SafeAreaPaddingView: GTKRendersChildrenUntracked, GTKRenderable, GTKDescribable {
    public func gtkDescribeNode() -> GTK4DescriptorNode {
        let p = gtkResolveSafeAreaPadding(edges: edges, length: length)
        return GTK4DescriptorNode(
            kind: .safeAreaPadding, typeName: "SafeAreaPaddingView",
            props: .safeAreaPadding(GTK4SafeAreaPaddingDescriptor(
                top: p.top, bottom: p.bottom, leading: p.leading, trailing: p.trailing)),
            children: [gtkDescribeView(content)])
    }

    public func gtkCreateWidget() -> OpaquePointer {
        let p = gtkResolveSafeAreaPadding(edges: edges, length: length)

        let child = widgetFromOpaque(gtkRenderView(content))
        let wrapper = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
        applyCSSToWidget(wrapper, properties: """
            padding-top: \(p.top)px;
            padding-bottom: \(p.bottom)px;
            padding-left: \(p.leading)px;
            padding-right: \(p.trailing)px;
            """)
        if gtk_widget_get_hexpand(child) != 0 { gtk_widget_set_hexpand(wrapper, 1) }
        if gtk_widget_get_vexpand(child) != 0 { gtk_widget_set_vexpand(wrapper, 1) }
        gtk_box_append(boxPointer(wrapper), child)
        return opaqueFromWidget(wrapper)
    }
}

// MARK: - ViewThatFits GTK extension

/// Set on a ViewThatFits' stack until it has picked its view: it shows the
/// first until then.
let gtkViewThatFitsIsUndecided = "gtk-swift-view-that-fits-is-undecided"

private class GTKViewThatFitsContext {
    let stack: UnsafeMutablePointer<GtkWidget>
    let childWidgets: [UnsafeMutablePointer<GtkWidget>]
    let childCount: Int
    private var currentIndex: Int = 0
    private var lastWidth: Int = -1
    private var lastHeight: Int = -1

    init(stack: UnsafeMutablePointer<GtkWidget>,
         childWidgets: [UnsafeMutablePointer<GtkWidget>],
         childCount: Int) {
        self.stack = stack
        self.childWidgets = childWidgets
        self.childCount = childCount
    }

    /// Called each frame via tick callback. Re-evaluates only when size changes.
    func tickCheck() {
        guard childCount > 0 else { return }
        let w = Int(gtk_widget_get_width(stack))
        let h = Int(gtk_widget_get_height(stack))
        guard w > 0 && h > 0 else { return }
        guard w != lastWidth || h != lastHeight else { return }
        lastWidth = w
        lastHeight = h
        selectBestFit(allocWidth: w, allocHeight: h)
        g_object_set_data(UnsafeMutableRawPointer(stack).assumingMemoryBound(to: GObject.self), gtkViewThatFitsIsUndecided, nil)
    }

    private func selectBestFit(allocWidth: Int, allocHeight: Int) {
        var bestIndex = childCount - 1 // fallback to last
        for i in 0..<childCount {
            let child = childWidgets[i]
            var naturalWidth: gint = 0
            var naturalHeight: gint = 0
            gtk_widget_measure(child, GTK_ORIENTATION_HORIZONTAL, -1,
                               nil, &naturalWidth, nil, nil)
            gtk_widget_measure(child, GTK_ORIENTATION_VERTICAL, gint(allocWidth),
                               nil, &naturalHeight, nil, nil)

            if Int(naturalWidth) <= allocWidth && Int(naturalHeight) <= allocHeight {
                bestIndex = i
                break
            }
        }

        if bestIndex != currentIndex {
            currentIndex = bestIndex
            gtk_stack_set_visible_child_name(
                OpaquePointer(stack), "vtf-\(bestIndex)")
        }
    }
}

/// Tick callback for ViewThatFits — re-evaluates child selection on size changes.
private func gtkViewThatFitsTickCallback(
    _ widget: UnsafeMutablePointer<GtkWidget>?,
    _ frameClock: OpaquePointer?,
    _ userData: gpointer?
) -> gboolean {
    guard let userData = userData else { return 1 }
    let ctx = Unmanaged<GTKViewThatFitsContext>.fromOpaque(userData).takeUnretainedValue()
    ctx.tickCheck()
    return 1 // keep running
}

extension ViewThatFits: GTKRendersChildrenUntracked, GTKRenderable {
    public func gtkCreateWidget() -> OpaquePointer {
        let stack = gtk_stack_new()!
        let stackOp = OpaquePointer(stack)
        gtk_stack_set_transition_type(stackOp, GTK_STACK_TRANSITION_TYPE_NONE)

        var childWidgets: [UnsafeMutablePointer<GtkWidget>] = []
        for (i, child) in children.enumerated() {
            // Each candidate at its own path, so same-type candidates don't
            // share an identity (RFC #37).
            let widget = widgetFromOpaque(withViewPathComponent(.child(i)) { gtkRenderAnyView(child) })
            gtk_stack_add_named(stackOp, widget, "vtf-\(i)")
            childWidgets.append(widget)
        }

        if !children.isEmpty {
            gtk_stack_set_visible_child_name(stackOp, "vtf-0")
            g_object_set_data(UnsafeMutableRawPointer(stack).assumingMemoryBound(to: GObject.self),
                              gtkViewThatFitsIsUndecided, UnsafeMutableRawPointer(bitPattern: 1))
        }

        let context = GTKViewThatFitsContext(
            stack: stack,
            childWidgets: childWidgets,
            childCount: children.count
        )

        // Tick callback re-evaluates which child fits on each frame when size changes.
        // Automatically paused when the widget is unmapped.
        let contextPtr = Unmanaged.passRetained(context).toOpaque()
        _ = gtk_widget_add_tick_callback(
            stack,
            gtkViewThatFitsTickCallback,
            contextPtr,
            { userData in Unmanaged<GTKViewThatFitsContext>.fromOpaque(userData!).release() }
        )

        return opaqueFromWidget(stack)
    }
}
