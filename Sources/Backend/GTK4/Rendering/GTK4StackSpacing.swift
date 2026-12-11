import CGTK
import CGTKBridge
import SwiftOpenUI

// MARK: - Default stack spacing per pair of neighbors
//
// SwiftUI's default stack spacing depends on the two neighbors
// (`defaultStackSpacing`): text-like neighbors in a VStack touch, every
// other pair is 8. A VStack with default spacing decides each gap from its
// neighbors' edges, read from the widgets it holds at layout time, so a
// child that changes in place (a state host rebuilding its content, an
// `if` toggling) is followed. The edge rule is Win32's
// (`win32VerticalSpacingEdge`), applied to GTK's widgets:
//
// - Text and `Image(systemName:)`: text.
// - A VStack: the edge of its child at that edge (a Spacer there: other).
// - An HStack: text only if all its non-Spacer children are.
// - `.frame`, `.background`, `.border`, `.foregroundColor` and a state
//   host keep their content's edge. A color background, a border and a
//   foreground color are CSS on the content's own widget, so they keep it
//   by construction; a frame, a shape background and a state host wrap
//   their content and are marked as passing it through.
// - `.padding` and everything else: other.

private let gtkSwiftSpacingEdgeKey = "gtk-swift-spacing-edge"

/// What a widget is, for the default spacing beside it in a stack.
enum GTKSpacingEdgeRole: Int {
    /// Text, or a view that spaces like it (`Image(systemName:)`).
    case text = 1
    /// A wrapper that keeps its content's edge.
    case passthrough = 2
    /// A VStack's container.
    case vStack = 3
    /// An HStack's container.
    case hStack = 4
}

/// Record what `widget` is for default stack spacing. A modifier that
/// renders onto its content's own widget keeps the content's role:
/// `.passthrough` never replaces one.
func gtkMarkSpacingEdge(_ widget: UnsafeMutablePointer<GtkWidget>, _ role: GTKSpacingEdgeRole) {
    if role == .passthrough && gtkSpacingEdgeRole(widget) != nil { return }
    let gobject = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
    g_object_set_data(gobject, gtkSwiftSpacingEdgeKey, UnsafeMutableRawPointer(bitPattern: role.rawValue))
}

private func gtkSpacingEdgeRole(_ widget: UnsafeMutablePointer<GtkWidget>) -> GTKSpacingEdgeRole? {
    let gobject = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
    guard let raw = g_object_get_data(gobject, gtkSwiftSpacingEdgeKey) else { return nil }
    return GTKSpacingEdgeRole(rawValue: Int(bitPattern: raw))
}

private func gtkVisibleChildren(_ widget: UnsafeMutablePointer<GtkWidget>) -> [UnsafeMutablePointer<GtkWidget>] {
    var out: [UnsafeMutablePointer<GtkWidget>] = []
    var cur = gtk_widget_get_first_child(widget)
    while let child = cur {
        if gtk_widget_get_visible(child) != 0 { out.append(child) }
        cur = gtk_widget_get_next_sibling(child)
    }
    return out
}

/// What `widget` shows at its top (`top`) or bottom edge, for the default
/// spacing in a VStack.
func gtkVerticalSpacingEdge(_ widget: UnsafeMutablePointer<GtkWidget>, top: Bool,
                            depth: Int = 0) -> StackSpacingEdge {
    guard depth < 32, let role = gtkSpacingEdgeRole(widget) else { return .other }
    switch role {
    case .text:
        return .text
    case .passthrough:
        // A shape background holds the background beside the content;
        // the content decides, as on Win32.
        return gtkVisibleChildren(widget).contains {
            gtkVerticalSpacingEdge($0, top: top, depth: depth + 1) == .text
        } ? .text : .other
    case .vStack:
        let children = gtkVisibleChildren(widget)
        guard let edge = top ? children.first : children.last,
              gtkSpacerMinLength(edge) == nil else { return .other }
        return gtkVerticalSpacingEdge(edge, top: top, depth: depth + 1)
    case .hStack:
        // A row's top or bottom is text when everything in it is.
        let items = gtkVisibleChildren(widget).filter { gtkSpacerMinLength($0) == nil }
        guard !items.isEmpty else { return .other }
        return items.allSatisfy { gtkVerticalSpacingEdge($0, top: top, depth: depth + 1) == .text }
            ? .text : .other
    }
}

/// The default gap after each of a VStack's visible children but the last:
/// 0 beside a Spacer, else `defaultStackSpacing` for the pair.
func gtkDefaultVStackGaps(_ children: [UnsafeMutablePointer<GtkWidget>]) -> [Int] {
    guard children.count > 1 else { return [] }
    return (0..<(children.count - 1)).map { i in
        let above = children[i], below = children[i + 1]
        if gtkSpacerMinLength(above) != nil || gtkSpacerMinLength(below) != nil { return 0 }
        return defaultStackSpacing(between: gtkVerticalSpacingEdge(above, top: false),
                                   and: gtkVerticalSpacingEdge(below, top: true),
                                   axis: .vertical)
    }
}

/// A frame's clip window keeps its content's edge: the scrolled window and
/// the viewport between it and the content pass it through.
func gtkMarkClipWindowSpacingEdge(_ window: UnsafeMutablePointer<GtkWidget>,
                                  content: UnsafeMutablePointer<GtkWidget>) {
    gtkMarkSpacingEdge(window, .passthrough)
    var cur = gtk_widget_get_parent(content)
    while let widget = cur, widget != window {
        gtkMarkSpacingEdge(widget, .passthrough)
        cur = gtk_widget_get_parent(widget)
    }
}
