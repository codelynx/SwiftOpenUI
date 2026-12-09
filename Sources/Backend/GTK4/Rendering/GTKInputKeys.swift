import CGTK
import CGTKBridge
import SwiftOpenUI

// MARK: - Input keys (#291)
//
// A focusable control rendered in a pass is keyed by the pass's lifecycle
// and its identity (`InputKey`). Across a full rebuild, the focus and each
// text input's selection go back to the widget with the same key, not to
// the input at the same depth-first index. A widget inside a control (an
// entry's text, a stepper's buttons) is found by the control's key plus its
// child-index path below the control. A control without a key (rendered
// outside a pass), or a key two new controls share, falls back to the
// index. See docs/proposals/focus-restore-by-identity.md.

/// The views whose widget is keyed when `gtkRenderView` renders them. The
/// `.searchable` field is keyed where its entry is made.
protocol GTKKeyedInput {}

extension TextField: GTKKeyedInput {}
extension SecureField: GTKKeyedInput {}
extension TextEditor: GTKKeyedInput {}
extension Slider: GTKKeyedInput {}
extension Stepper: GTKKeyedInput {}
extension Toggle: GTKKeyedInput {}
extension Picker: GTKKeyedInput {}
extension DatePicker: GTKKeyedInput {}
extension Button: GTKKeyedInput {}
extension Link: GTKKeyedInput {}
extension Menu: GTKKeyedInput {}

private final class GTKInputKeyBox {
    let key: InputKey
    init(_ key: InputKey) { self.key = key }
}

private let gtkInputKeyDataKey = "gtk-swift-input-key"

private func gobject(_ widget: UnsafeMutablePointer<GtkWidget>) -> UnsafeMutablePointer<GObject> {
    UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
}

/// Key `widget`, just made for a view of `type`, by the view's identity in
/// the current pass (recorded once, here). Outside a pass it gets no key.
func gtkKeyInput(_ widget: UnsafeMutablePointer<GtkWidget>, _ type: Any.Type) {
    guard let lifecycle = gtkCurrentPassLifecycle(),
          let identity = lifecycle.recorder.record(type) else { return }
    let box = Unmanaged.passRetained(GTKInputKeyBox(InputKey(owner: lifecycle, identity: identity)))
    g_object_set_data_full(gobject(widget), gtkInputKeyDataKey, box.toOpaque()) {
        Unmanaged<GTKInputKeyBox>.fromOpaque($0!).release()
    }
}

/// The key of `widget`, if it's a keyed control.
func gtkInputKey(of widget: UnsafeMutablePointer<GtkWidget>) -> InputKey? {
    guard let data = g_object_get_data(gobject(widget), gtkInputKeyDataKey) else { return nil }
    return Unmanaged<GTKInputKeyBox>.fromOpaque(data).takeUnretainedValue().key
}

/// Where a widget is: the keyed control it's in, and the child-index path
/// from the control's widget down to it (empty for the control itself).
struct GTKInputPlace {
    let key: InputKey
    let part: [Int]
}

/// The place of `widget`: its nearest keyed ancestor (or itself) inside
/// `container`. Nil when no control in `container` holds it.
func gtkInputPlace(of widget: UnsafeMutablePointer<GtkWidget>,
                   in container: UnsafeMutablePointer<GtkWidget>) -> GTKInputPlace? {
    var part: [Int] = []
    var current = widget
    while current != container {
        if let key = gtkInputKey(of: current) {
            return GTKInputPlace(key: key, part: part.reversed())
        }
        guard let parent = gtk_widget_get_parent(current) else { return nil }
        var index = 0
        var sibling = gtk_widget_get_first_child(parent)
        while let s = sibling, s != current {
            index += 1
            sibling = gtk_widget_get_next_sibling(s)
        }
        part.append(index)
        current = parent
    }
    return nil
}

/// What a place finds in a rebuilt tree.
enum GTKInputLookup {
    /// The widget at the place: in the one control with the key, down its
    /// path as far as the new control's children go.
    case found(UnsafeMutablePointer<GtkWidget>)
    /// No control has the key: its view is gone.
    case gone
    /// Two or more controls have the key (two views claimed one identity).
    case ambiguous
}

/// The keyed controls of a rebuilt tree, collected once for every lookup.
struct GTKKeyedWidgets {
    private var widgets: [(key: InputKey, widget: UnsafeMutablePointer<GtkWidget>)] = []

    init(in root: UnsafeMutablePointer<GtkWidget>) {
        func collect(_ widget: UnsafeMutablePointer<GtkWidget>) {
            if let key = gtkInputKey(of: widget) { widgets.append((key, widget)) }
            var child = gtk_widget_get_first_child(widget)
            while let c = child {
                collect(c)
                child = gtk_widget_get_next_sibling(c)
            }
        }
        collect(root)
    }

    func lookUp(_ place: GTKInputPlace) -> GTKInputLookup {
        let matches = widgets.filter { $0.key.matches(place.key) }
        guard matches.count == 1 else { return matches.isEmpty ? .gone : .ambiguous }
        var widget = matches[0].widget
        for index in place.part {
            var child = gtk_widget_get_first_child(widget)
            for _ in 0..<index { child = child.flatMap { gtk_widget_get_next_sibling($0) } }
            guard let next = child else { break }
            widget = next
        }
        return .found(widget)
    }
}
