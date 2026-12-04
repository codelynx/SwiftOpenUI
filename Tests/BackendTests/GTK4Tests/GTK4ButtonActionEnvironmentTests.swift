import XCTest
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge
import Observation

/// A Button's action runs in the environment the button was rendered in, on a
/// click, through its keyboard shortcut, and after the narrow path refreshed
/// the action in place; the ambient environment is restored afterwards.
/// (`GTKButtonBox` captures the environment at creation and installs it in
/// `perform()`, which both the click and the shortcut go through.)
final class GTK4ButtonActionEnvironmentTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    override func setUp() {
        super.setUp()
        EnvProbe.reset()
    }

    func testClickSeesRenderTimeEnvironmentAndRestoresAmbient() throws {
        let root = try render(SchemeReader().environment(\.colorScheme, .dark))
        defer { g_object_unref(gpointer(root)) }
        let ambient = withAmbientScheme(.light) {
            click(buttons(in: root)[0])
        }
        XCTAssertEqual(EnvProbe.scheme, .dark)
        XCTAssertEqual(ambient, .light, "ambient environment not restored after the action")
    }

    func testClickReadsObservableModelFromEnvironment() throws {
        let model = EnvCounter()
        let root = try render(CounterReader().environment(model))
        defer { g_object_unref(gpointer(root)) }
        click(buttons(in: root)[0])
        click(buttons(in: root)[0])
        XCTAssertEqual(model.count, 2)
    }

    func testKeyboardShortcutReadsObservableModelFromEnvironment() throws {
        let model = EnvCounter()
        let windowID = getCurrentEnvironment().windowID
        let root = try render(CounterReader(shortcut: true).environment(model))
        defer { g_object_unref(gpointer(root)) }
        let shortcut = KeyboardShortcut("j", modifiers: [.control, .option])
        let ambient = withAmbientScheme(.light) {
            XCTAssertTrue(KeyboardShortcutRegistry.shared.dispatch(shortcut, windowID: windowID))
        }
        XCTAssertEqual(model.count, 1)
        XCTAssertEqual(ambient, .light)
    }

    /// The narrow path replaces the action without recreating the button. The
    /// new action still sees the button's environment, and the new state.
    func testRefreshedActionKeepsEnvironment() throws {
        let model = EnvCounter()
        let root = try render(RefreshParent().environment(model))
        defer { g_object_unref(gpointer(root)) }
        let button = buttons(in: root)[0]
        g_object_ref(gpointer(button))
        defer { g_object_unref(gpointer(button)) }
        EnvProbe.binding?.wrappedValue = 5
        spin()
        XCTAssertEqual(buttons(in: root), [button], "the refresh recreated the button")
        let ambient = withAmbientScheme(.light) { click(button) }
        XCTAssertEqual(EnvProbe.tapped, 5)
        XCTAssertEqual(EnvProbe.scheme, .dark)
        XCTAssertEqual(model.count, 5)
        XCTAssertEqual(ambient, .light)
    }
}

// MARK: - Views

@Observable private final class EnvCounter { var count = 0 }

private enum EnvProbe {
    nonisolated(unsafe) static var scheme: ColorScheme?
    nonisolated(unsafe) static var tapped = -1
    nonisolated(unsafe) static var binding: Binding<Int>?
    static func reset() { scheme = nil; tapped = -1; binding = nil }
}

private struct SchemeReader: View {
    @Environment(\.colorScheme) var scheme
    var body: some View {
        Button("Scheme") { EnvProbe.scheme = scheme }
    }
}

private struct CounterReader: View {
    @Environment(EnvCounter.self) var counter
    var shortcut = false
    var body: some View {
        if shortcut {
            Button("Inc") { counter.count += 1 }
                .keyboardShortcut("j", modifiers: [.control, .option])
        } else {
            Button("Inc") { counter.count += 1 }
        }
    }
}

private struct RefreshParent: View {
    var body: some View { RefreshChild().environment(\.colorScheme, .dark) }
}

private struct RefreshChild: View {
    @SwiftOpenUI.State var n = 0
    @Environment(\.colorScheme) var scheme
    @Environment(EnvCounter.self) var counter
    var body: some View {
        if EnvProbe.binding == nil { EnvProbe.binding = $n }
        let v = n
        return Button("R\(v)") {
            EnvProbe.tapped = v
            EnvProbe.scheme = scheme
            counter.count += v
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

/// Run `body` with `scheme` as the ambient environment; return the ambient
/// scheme afterwards, then put the original environment back.
private func withAmbientScheme(_ scheme: ColorScheme, _ body: () -> Void) -> ColorScheme {
    let original = getCurrentEnvironment()
    var env = original
    env.colorScheme = scheme
    setCurrentEnvironment(env)
    body()
    let after = getCurrentEnvironment().colorScheme
    setCurrentEnvironment(original)
    return after
}

private func spin() {
    for _ in 0..<50 { _ = g_main_context_iteration(nil, 0) }
}

private func buttons(in root: Widget) -> [Widget] {
    var result: [Widget] = []
    func walk(_ w: Widget) {
        if String(cString: g_type_name(gtk_swift_get_widget_type(w))) == "GtkButton" { result.append(w) }
        var child = gtk_widget_get_first_child(w)
        while let c = child { walk(c); child = gtk_widget_get_next_sibling(c) }
    }
    walk(root)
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
