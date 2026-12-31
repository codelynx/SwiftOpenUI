import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// A button inside `.buttonStyle(…)` must be kept, like any other button
/// (#58), when an unrelated `@State` beside it changes. Replacing it loses an
/// activation in progress: `gtk_widget_activate` emits "clicked" only after a
/// short press animation, so a ticking timer beside the button eats the click.
final class GTK4ButtonStyleRefreshTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    override func setUp() {
        super.setUp()
        Probe.reset()
    }

    func testPlainButtonIsKeptAcrossTicks() throws {
        try assertButtonIsKept(TickingButton(style: nil))
    }

    func testStyledButtonIsKeptAcrossTicks() throws {
        for style in [ButtonStyleType.automatic, .plain, .borderless, .bordered, .borderedProminent] {
            Probe.reset()
            try assertButtonIsKept(TickingButton(style: style), "\(style)")
        }
    }

    func testStyledButtonWithCustomLabelIsKeptAcrossTicks() throws {
        try assertButtonIsKept(TickingButton(style: .borderedProminent, customLabel: true))
    }

    /// `gtk_widget_activate` (Enter or Space on a focused button) emits
    /// "clicked" only after a short press animation, and only in a window.
    func testActivationSurvivesATick() throws {
        let window = UnsafeMutableRawPointer(gtk_window_new()!).assumingMemoryBound(to: GtkWindow.self)
        defer { gtk_window_destroy(window) }
        let root = try render(TickingButton(style: .borderedProminent, customLabel: true))
        defer { g_object_unref(gpointer(root)) }
        gtk_window_set_child(window, root)
        gtk_window_present(window)
        spin(seconds: 0.2)
        gtk_widget_activate(try XCTUnwrap(buttons(in: root).first))
        tick(1)
        spin(seconds: 0.5)
        XCTAssertEqual(Probe.tapped, 1, "the activation was lost when the button was rebuilt")
    }

    func testChangedStyleRebuildsTheButton() throws {
        let root = try render(SwitchingStyleButton())
        defer { g_object_unref(gpointer(root)) }
        let button = try XCTUnwrap(buttons(in: root).first)
        g_object_ref(gpointer(button))
        defer { g_object_unref(gpointer(button)) }
        tick(1)
        XCTAssertNotEqual(buttons(in: root), [button], "a new style must be applied")
        click(try XCTUnwrap(buttons(in: root).first))
        XCTAssertEqual(Probe.tapped, 1)
    }

    private func assertButtonIsKept<V: View>(_ view: V, _ message: String = "",
                                             line: UInt = #line) throws {
        let root = try render(view)
        defer { g_object_unref(gpointer(root)) }
        let button = try XCTUnwrap(buttons(in: root).first)
        g_object_ref(gpointer(button))
        defer { g_object_unref(gpointer(button)) }
        tick(1)
        XCTAssertEqual(labels(in: root).first, "Tick 1", message, line: line)
        XCTAssertEqual(buttons(in: root), [button], "the tick recreated the button \(message)", line: line)
        click(button)
        XCTAssertEqual(Probe.tapped, 1, message, line: line)
    }
}

// MARK: - Views

private enum Probe {
    nonisolated(unsafe) static var binding: Binding<Int>?
    nonisolated(unsafe) static var tapped = 0
    static func reset() { binding = nil; tapped = 0 }
    static func capture(_ b: Binding<Int>) { if binding == nil { binding = b } }
}

private struct TickingButton: View {
    let style: ButtonStyleType?
    var customLabel = false
    @SwiftOpenUI.State var ticks = 0

    var body: some View {
        Probe.capture($ticks)
        return VStack {
            Text("Tick \(ticks)")
            if let style {
                button.buttonStyle(style)
            } else {
                button
            }
        }
    }

    @SwiftOpenUI.ViewBuilder private var button: some View {
        if customLabel {
            Button(action: { Probe.tapped += 1 }) {
                Text("Next").frame(maxWidth: .infinity)
            }
        } else {
            Button("Next") { Probe.tapped += 1 }
        }
    }
}

private struct SwitchingStyleButton: View {
    @SwiftOpenUI.State var ticks = 0

    var body: some View {
        Probe.capture($ticks)
        return VStack {
            Text("Tick \(ticks)")
            Button("Next") { Probe.tapped += 1 }
                .buttonStyle(ticks == 0 ? .plain : .borderedProminent)
        }
    }
}

// MARK: - Helpers

private typealias Widget = UnsafeMutablePointer<GtkWidget>

private func render<V: View>(_ view: V) throws -> Widget {
    guard gtk_is_initialized() != 0 else {
        throw XCTSkip("GTK could not initialize in this environment.")
    }
    let widget = widgetFromOpaque(gtkRenderView(view))
    g_object_ref_sink(gpointer(widget))
    return widget
}

private func spin() {
    for _ in 0..<50 { _ = g_main_context_iteration(nil, 0) }
}

/// Runs the main loop for `seconds`, long enough for GTK's activate timeout.
private func spin(seconds: TimeInterval) {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        _ = g_main_context_iteration(nil, 0)
        usleep(5_000)
    }
}

private func tick(_ n: Int) {
    Probe.binding?.wrappedValue = n
    spin()
}

private func walk(_ widget: Widget, _ visit: (Widget) -> Void) {
    visit(widget)
    var child = gtk_widget_get_first_child(widget)
    while let c = child {
        walk(c, visit)
        child = gtk_widget_get_next_sibling(c)
    }
}

private func labels(in root: Widget) -> [String] {
    var result: [String] = []
    walk(root) {
        if gtk_swift_is_label($0) != 0, let text = gtk_label_get_text(OpaquePointer($0)) {
            result.append(String(cString: text))
        }
    }
    return result
}

private func buttons(in root: Widget) -> [Widget] {
    var result: [Widget] = []
    walk(root) {
        if String(cString: g_type_name(gtk_swift_get_widget_type($0))) == "GtkButton" { result.append($0) }
    }
    return result
}

private func click(_ button: Widget) {
    let type = gtk_button_get_type()
    var value = GValue()
    g_value_init(&value, type)
    g_value_set_object(&value, gpointer(button))
    g_signal_emitv(&value, g_signal_lookup("clicked", type), 0, nil)
    g_value_unset(&value)
}
