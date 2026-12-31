import CGTK
import CGTKBridge
import SwiftOpenUI

// MARK: - Stack space distribution (GtkCustomLayout)
//
// A GtkBox gives each child its natural size plus an equal share of the
// extra, and puts its spacing between every pair of children. SwiftUI does
// neither (#131): a Spacer keeps its `minLength` until the other flexible
// children have what they can take, and there's no spacing beside a Spacer.
// The fallback HStack installs this layout, and the VStack does when a Spacer
// or two or more flexible children are present. Each child's length along the
// stack's axis comes from core's `distributeStackSpace`, the widths of an
// HStack's texts from `gtkStackShares`. A VStack with default
// spacing always installs it: its gaps differ per pair of neighbors
// (`gtkDefaultVStackGaps`), which a GtkBox's one spacing can't express.

/// Data key for a Spacer's own `minLength`, stored as `minLength + 1` so that
/// 0 is distinct from "not set". Absent means `defaultSpacerMinLength`.
let gtkSwiftSpacerMinLengthKey = "gtk-swift-spacer-min-length"

/// Record a Spacer's `minLength` on its widget.
func gtkSetSpacerMinLength(_ widget: UnsafeMutablePointer<GtkWidget>, _ minLength: Int?) {
    let gobject = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
    let stored = minLength.map { UnsafeMutableRawPointer(bitPattern: max(0, $0) + 1) } ?? nil
    g_object_set_data(gobject, gtkSwiftSpacerMinLengthKey, stored)
}

/// The length a Spacer widget keeps in a stack, or nil if `widget` isn't one.
func gtkSpacerMinLength(_ widget: UnsafeMutablePointer<GtkWidget>) -> Int? {
    let gobject = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
    guard g_object_get_data(gobject, gtkSwiftSpacerMarker) != nil else { return nil }
    guard let raw = g_object_get_data(gobject, gtkSwiftSpacerMinLengthKey) else {
        return Int(defaultSpacerMinLength)
    }
    return Int(bitPattern: raw) - 1
}

/// Data key for a child's `.layoutPriority`, stored as the Double's bit
/// pattern (absent is 0, as 0.0's pattern is).
let gtkSwiftLayoutPriorityKey = "gtk-swift-layout-priority"

/// Record a view's `.layoutPriority` on its widget.
func gtkSetLayoutPriority(_ widget: UnsafeMutablePointer<GtkWidget>, _ priority: Double) {
    let gobject = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
    g_object_set_data(gobject, gtkSwiftLayoutPriorityKey,
                      UnsafeMutableRawPointer(bitPattern: UInt(priority.bitPattern)))
}

/// A widget's `.layoutPriority`, 0 when it has none. A wrapper without one
/// of its own takes its content's (#142), as SwiftUI's modifiers do.
func gtkLayoutPriority(_ widget: UnsafeMutablePointer<GtkWidget>) -> Double {
    let gobject = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
    if let raw = g_object_get_data(gobject, gtkSwiftLayoutPriorityKey) {
        return Double(bitPattern: UInt64(UInt(bitPattern: raw)))
    }
    guard gtkLayoutTraitsPassthrough(widget) != nil,
          let content = gtkLayoutTraitsContent(widget) else { return 0 }
    return gtkLayoutPriority(content)
}

// MARK: - Layout traits through wrappers (#142)
//
// A modifier that wraps its content in a widget of its own (padding, a
// frame, a shape background, an overlay, a custom view's host) hides the
// content's `.layoutPriority` and frame cap from the stack, which reads its
// own children. Such a wrapper is flagged, and the stack reads through it
// when it has no value of its own. Read at layout time rather than copied
// at creation, so a padding changed in place or a host that rebuilt its
// content is followed.

private let gtkSwiftLayoutTraitsPassthroughKey = "gtk-swift-layout-traits-passthrough"

/// What a wrapper passes through from its content.
enum GTKLayoutTraitsPassthrough: Int {
    /// The priority only: the wrapper sets its own size along both axes
    /// (a frame).
    case priority = 1
    /// The priority and the cap, plus whatever the wrapper adds around its
    /// content (padding).
    case priorityAndCap = 2
}

/// Flag `wrapper` as passing its content's layout traits through.
func gtkMarkLayoutTraitsPassthrough(_ wrapper: UnsafeMutablePointer<GtkWidget>,
                                    _ kind: GTKLayoutTraitsPassthrough = .priorityAndCap) {
    let gobject = UnsafeMutableRawPointer(wrapper).assumingMemoryBound(to: GObject.self)
    g_object_set_data(gobject, gtkSwiftLayoutTraitsPassthroughKey,
                      UnsafeMutableRawPointer(bitPattern: kind.rawValue))
}

private func gtkLayoutTraitsPassthrough(_ widget: UnsafeMutablePointer<GtkWidget>) -> GTKLayoutTraitsPassthrough? {
    let gobject = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
    guard let raw = g_object_get_data(gobject, gtkSwiftLayoutTraitsPassthroughKey) else { return nil }
    return GTKLayoutTraitsPassthrough(rawValue: Int(bitPattern: raw))
}

/// The wrapped content: a GtkOverlay's main child, otherwise the first child.
private func gtkLayoutTraitsContent(_ widget: UnsafeMutablePointer<GtkWidget>) -> UnsafeMutablePointer<GtkWidget>? {
    if String(cString: g_type_name(gtk_swift_get_widget_type(widget))) == "GtkOverlay" {
        return gtk_overlay_get_child(OpaquePointer(widget))
    }
    return gtk_widget_get_first_child(widget)
}

/// The cap along the axis a flexible child grows to, if it has one: a capped
/// frame's own, or, through a wrapper, its content's plus what the wrapper
/// adds around it (its minimum less the content's, and the content's margins).
func gtkStackChildCap(_ widget: UnsafeMutablePointer<GtkWidget>, horizontal: Bool) -> Int? {
    if let cap = gtkFrameCap(widget, horizontal: horizontal) { return cap }
    guard gtkLayoutTraitsPassthrough(widget) == .priorityAndCap,
          let content = gtkLayoutTraitsContent(widget),
          let inner = gtkStackChildCap(content, horizontal: horizontal) else { return nil }
    let orientation = horizontal ? GTK_ORIENTATION_HORIZONTAL : GTK_ORIENTATION_VERTICAL
    var outerMin: gint = 0, innerMin: gint = 0
    gtk_widget_measure(widget, orientation, -1, &outerMin, nil, nil, nil)
    gtk_widget_measure(content, orientation, -1, &innerMin, nil, nil, nil)
    // A measure includes the content's own margins (how padding is applied),
    // which the content's cap doesn't.
    let margins = horizontal
        ? gtk_widget_get_margin_start(content) + gtk_widget_get_margin_end(content)
        : gtk_widget_get_margin_top(content) + gtk_widget_get_margin_bottom(content)
    return inner + max(0, Int(outerMin - innerMin + margins))
}

private final class StackSpaceContext {
    let horizontal: Bool
    /// Nil for a VStack's default spacing, decided per pair of neighbors
    /// (`gtkDefaultVStackGaps`).
    let spacing: Int?
    init(horizontal: Bool, spacing: Int?) {
        self.horizontal = horizontal
        self.spacing = spacing
    }
}

private let stackSpaceContextKey = "swiftopenui-stack-space-context"

private func stackSpaceContext(_ box: UnsafeMutablePointer<GtkWidget>) -> StackSpaceContext? {
    let gobject = UnsafeMutableRawPointer(box).assumingMemoryBound(to: GObject.self)
    guard let ptr = g_object_get_data(gobject, stackSpaceContextKey) else { return nil }
    return Unmanaged<StackSpaceContext>.fromOpaque(ptr).takeUnretainedValue()
}

/// Whether a stack with these children needs the SwiftUI split rather than a
/// plain GtkBox: it has a visible Spacer, a capped flexible frame, or two or
/// more visible flexible children. With one flexible child and no Spacer, GtkBox already gives it
/// all the extra and the fixed children their natural size.
func gtkStackNeedsSpaceDistribution(
    _ children: [UnsafeMutablePointer<GtkWidget>],
    horizontal: Bool
) -> Bool {
    var flexible = 0
    for widget in children where gtk_widget_get_visible(widget) != 0 {
        if gtkSpacerMinLength(widget) != nil { return true }
        if gtkStackChildExpands(widget, horizontal: horizontal) {
            // A capped child would be given more than its cap by a GtkBox.
            if gtkStackChildCap(widget, horizontal: horizontal) != nil { return true }
            flexible += 1
        }
    }
    return flexible >= 2
}

/// Replace `box`'s GtkBox layout with the SwiftUI stack split. A nil
/// `spacing` is a VStack's default: a gap per pair of neighbors.
func gtkInstallStackSpaceLayout(
    _ box: UnsafeMutablePointer<GtkWidget>,
    horizontal: Bool,
    spacing: Int?
) {
    let ctx = StackSpaceContext(horizontal: horizontal, spacing: spacing)
    let ptr = Unmanaged.passRetained(ctx).toOpaque()
    let gobject = UnsafeMutableRawPointer(box).assumingMemoryBound(to: GObject.self)
    g_object_set_data_full(gobject, stackSpaceContextKey, ptr) { userData in
        Unmanaged<StackSpaceContext>.fromOpaque(userData!).release()
    }
    let manager = gtk_swift_custom_layout_new(
        stackSpaceRequestModeCallback,
        stackSpaceMeasureCallback,
        stackSpaceAllocateCallback
    )!
    gtk_swift_widget_set_layout_manager(box, manager)
}

/// A child that isn't a Spacer or a Divider and expands along the axis.
private func gtkStackChildExpands(_ widget: UnsafeMutablePointer<GtkWidget>, horizontal: Bool) -> Bool {
    let gobject = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
    if g_object_get_data(gobject, gtkSwiftSpacerMarker) != nil
        || g_object_get_data(gobject, gtkSwiftDividerMarker) != nil {
        return false
    }
    return (horizontal ? gtk_widget_get_hexpand(widget) : gtk_widget_get_vexpand(widget)) != 0
}

private func gtkStackVisibleChildren(
    _ box: UnsafeMutablePointer<GtkWidget>
) -> [UnsafeMutablePointer<GtkWidget>] {
    var out: [UnsafeMutablePointer<GtkWidget>] = []
    var cur = gtk_widget_get_first_child(box)
    while let child = cur {
        if gtk_widget_get_visible(child) != 0 { out.append(child) }
        cur = gtk_widget_get_next_sibling(child)
    }
    return out
}

/// The spacing after each child but the last: `spacing`, or 0 when either
/// neighbor is a Spacer (SwiftUI adds none beside a Spacer).
func gtkStackGaps(isSpacer: [Bool], spacing: Int) -> [Int] {
    guard isSpacer.count > 1 else { return [] }
    return (0..<(isSpacer.count - 1)).map { i in
        isSpacer[i] || isSpacer[i + 1] ? 0 : spacing
    }
}

/// The gaps between these measured children: `spacing` beside every pair
/// but a Spacer's, or with no `spacing`, the default per pair.
private func gtkStackGaps(_ measures: [StackChildMeasure], spacing: Int?) -> [Int] {
    guard let spacing else { return gtkDefaultVStackGaps(measures.map(\.child)) }
    return gtkStackGaps(isSpacer: measures.map(\.isSpacer), spacing: spacing)
}

struct StackAssignment {
    let child: UnsafeMutablePointer<GtkWidget>
    /// Start along the stack's axis, before any right-to-left flip.
    let offset: Int
    let length: Int
}

/// One child along the stack's axis, measured.
private struct StackChildMeasure {
    let child: UnsafeMutablePointer<GtkWidget>
    let kind: StackFlexChild
    let min: Int
    let natural: Int
    var isSpacer: Bool { if case .spacer = kind { return true } else { return false } }
}

/// Measure each visible child along the axis. `crossSize` is the size the
/// children are measured for on the other axis (-1 for none), as a GtkBox
/// measures them.
private func gtkStackMeasureChildren(
    _ box: UnsafeMutablePointer<GtkWidget>,
    horizontal: Bool,
    crossSize: Int
) -> [StackChildMeasure] {
    let orientation = horizontal ? GTK_ORIENTATION_HORIZONTAL : GTK_ORIENTATION_VERTICAL
    return gtkStackVisibleChildren(box).map { child in
        if let minLength = gtkSpacerMinLength(child) {
            return StackChildMeasure(child: child, kind: .spacer(minLength: Double(minLength)),
                                     min: minLength, natural: minLength)
        }
        var mn: gint = 0, nt: gint = 0
        gtk_widget_measure(child, orientation, gint(crossSize), &mn, &nt, nil, nil)
        // A GTK widget can't be allocated below its minimum, so that's the
        // flexible child's own minimum here.
        let kind: StackFlexChild = gtkStackChildExpands(child, horizontal: horizontal)
            ? .flexible(min: Double(mn),
                        max: gtkStackChildCap(child, horizontal: horizontal).map(Double.init),
                        priority: gtkLayoutPriority(child))
            : .fixed(Double(nt))
        return StackChildMeasure(child: child, kind: kind, min: Int(mn), natural: Int(nt))
    }
}

/// What a child of a row can take of its width.
struct GTKStackShare {
    let min: Int
    /// The width it likes: more is no use to it. Nil for no limit.
    let max: Int?
    let priority: Double
}

/// Split `available` between a row's children as SwiftUI does: highest
/// priority first, keeping the others' minimums, and among equals the least
/// flexible first, each offered an equal part of what is left. So a short text
/// stays on one line and long ones share the rest.
func gtkStackShares(_ available: Int, _ children: [GTKStackShare]) -> [Int] {
    // Given just what it asks for, a row gives each what it likes: an equal
    // part could be too little for the longest.
    let natural = children.compactMap(\.max)
    if natural.count == children.count, natural.reduce(0, +) <= available { return natural }
    var lengths = children.map(\.min)
    var left = available - lengths.reduce(0, +)
    guard left > 0 else { return lengths }
    for priority in Set(children.map(\.priority)).sorted(by: >) {
        func flexibility(_ index: Int) -> Int { children[index].max.map { $0 - children[index].min } ?? .max }
        let group = children.indices.filter { children[$0].priority == priority }
            .sorted { (flexibility($0), $0) < (flexibility($1), $1) }
        for (position, index) in group.enumerated() {
            // What is left includes this one's minimum and the next ones'.
            let budget = left + group[position...].reduce(0) { $0 + children[$1].min }
            let share = budget / (group.count - position)
            let extra = min(left, max(0, min(share, children[index].max ?? share) - children[index].min))
            lengths[index] += extra
            left -= extra
        }
    }
    return lengths
}

/// A row's children with the widths of its texts, and others that can be
/// narrower than they like, decided; nil if every child fits as it is.
private func gtkRowShares(_ measures: [StackChildMeasure], available: Int) -> [StackFlexChild]? {
    guard measures.contains(where: { if case .fixed = $0.kind { return $0.min < $0.natural } else { return false } })
    else { return nil }
    let spacers = measures.reduce(0) { $0 + ($1.isSpacer ? $1.min : 0) }
    let sharing = measures.filter { !$0.isSpacer }
    var lengths = gtkStackShares(available - spacers, sharing.map {
        var most: Int? = $0.natural
        if case .flexible(_, let cap, _) = $0.kind { most = cap.map { Int($0) } }
        return GTKStackShare(min: $0.min, max: most.map { [min = $0.min] in Swift.max($0, min) },
                             priority: gtkLayoutPriority($0.child))
    })[...]
    return measures.map {
        if $0.isSpacer { return $0.kind }
        let length = lengths.removeFirst()
        if case .fixed = $0.kind { return .fixed(Double(length)) }
        return $0.kind
    }
}

/// Each visible child's offset and length along the axis, for a stack of
/// length `total`. Shared by allocation and height-for-width measuring.
func gtkStackAssignLengths(
    box: UnsafeMutablePointer<GtkWidget>,
    horizontal: Bool,
    total: Int,
    crossSize: Int = -1,
    spacing: Int?
) -> [StackAssignment] {
    let measures = gtkStackMeasureChildren(box, horizontal: horizontal, crossSize: crossSize)
    guard !measures.isEmpty else { return [] }
    let gaps = gtkStackGaps(measures, spacing: spacing)
    let available = Double(total - gaps.reduce(0, +))
    let shares = horizontal ? gtkRowShares(measures, available: Int(available)) : nil
    var sizes = distributeStackSpace(available, children: shares ?? measures.map(\.kind))

    // When even the minimums don't fit, the rule leaves fixed children at
    // their natural size and the stack overflows. A GTK widget can shrink to
    // its own minimum, so shrink fixed children toward theirs in proportion,
    // as a GtkBox does.
    let overflow = sizes.reduce(0, +) - available
    if overflow > 0 {
        let fixed = measures.indices.filter {
            if case .fixed = measures[$0].kind { return true } else { return false }
        }
        let room = fixed.reduce(0.0) { $0 + Double(measures[$1].natural - measures[$1].min) }
        if room > 0 {
            let shrink = min(overflow, room)
            for i in fixed {
                sizes[i] -= shrink * Double(measures[i].natural - measures[i].min) / room
            }
        }
    }

    // Round each edge rather than each length, so the rounding doesn't add up.
    var out: [StackAssignment] = []
    var edge = 0.0
    for (i, size) in sizes.enumerated() {
        let start = Int(edge.rounded())
        edge += size
        let end = Int(edge.rounded())
        out.append(StackAssignment(child: measures[i].child, offset: start,
                                   length: max(measures[i].min, end - start)))
        if i < gaps.count { edge += Double(gaps[i]) }
    }
    return out
}

private let stackSpaceRequestModeCallback: @convention(c) (
    UnsafeMutablePointer<GtkWidget>?
) -> GtkSizeRequestMode = { _ in GTK_SIZE_REQUEST_HEIGHT_FOR_WIDTH }

private let stackSpaceMeasureCallback: @convention(c) (
    UnsafeMutablePointer<GtkWidget>?, GtkOrientation, gint,
    UnsafeMutablePointer<gint>?, UnsafeMutablePointer<gint>?,
    UnsafeMutablePointer<gint>?, UnsafeMutablePointer<gint>?
) -> Void = { widget, orientation, forSize, minOut, natOut, minBase, natBase in
    minBase?.pointee = -1
    natBase?.pointee = -1
    guard let box = widget, let ctx = stackSpaceContext(box) else { return }
    let alongAxis = (orientation == GTK_ORIENTATION_HORIZONTAL) == ctx.horizontal

    if alongAxis {
        // Sum along the axis. A Spacer counts its minLength; the gaps leave
        // out the spacing beside a Spacer.
        let measures = gtkStackMeasureChildren(box, horizontal: ctx.horizontal,
                                               crossSize: Int(forSize))
        let gaps = gtkStackGaps(measures, spacing: ctx.spacing).reduce(0, +)
        minOut?.pointee = gint(measures.reduce(0) { $0 + $1.min } + gaps)
        natOut?.pointee = gint(measures.reduce(0) { $0 + $1.natural } + gaps)
        return
    }

    // Across the axis: the largest child. An HStack is height-for-width, so
    // with a known width each child's height is measured at its own width.
    var maxMin = 0, maxNat = 0
    let crossOrientation = ctx.horizontal ? GTK_ORIENTATION_VERTICAL : GTK_ORIENTATION_HORIZONTAL
    if ctx.horizontal && forSize >= 0 {
        for a in gtkStackAssignLengths(box: box, horizontal: true, total: Int(forSize),
                                       spacing: ctx.spacing) {
            var mn: gint = 0, nt: gint = 0
            gtk_widget_measure(a.child, crossOrientation, gint(a.length), &mn, &nt, nil, nil)
            maxMin = max(maxMin, Int(mn)); maxNat = max(maxNat, Int(nt))
        }
    } else {
        for child in gtkStackVisibleChildren(box) {
            var mn: gint = 0, nt: gint = 0
            gtk_widget_measure(child, crossOrientation, -1, &mn, &nt, nil, nil)
            maxMin = max(maxMin, Int(mn)); maxNat = max(maxNat, Int(nt))
        }
    }
    minOut?.pointee = gint(maxMin)
    natOut?.pointee = gint(maxNat)
}

/// Allocate each child its length along the axis and the stack's full size
/// across it; the child's own halign/valign (set by the stack from its
/// alignment) places it within that, as in a GtkBox.
private let stackSpaceAllocateCallback: @convention(c) (
    UnsafeMutablePointer<GtkWidget>?, gint, gint, gint
) -> Void = { widget, width, height, _ in
    guard let box = widget, let ctx = stackSpaceContext(box) else { return }
    let W = Int(width), H = Int(height)
    if ctx.horizontal {
        let rtl = gtk_widget_get_direction(box) == GTK_TEXT_DIR_RTL
        for a in gtkStackAssignLengths(box: box, horizontal: true, total: W, spacing: ctx.spacing) {
            let x = rtl ? W - a.offset - a.length : a.offset
            gtk_swift_allocate_child(a.child, gint(x), 0, gint(a.length), gint(H), -1)
        }
    } else {
        for a in gtkStackAssignLengths(box: box, horizontal: false, total: H, crossSize: W,
                                       spacing: ctx.spacing) {
            gtk_swift_allocate_child(a.child, 0, gint(a.offset), gint(W), gint(a.length), -1)
        }
    }
}
