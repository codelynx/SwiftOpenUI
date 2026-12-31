import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// An open alert or confirmation dialog, or a sheet's question before it
/// closes, follows its presenting view: it used to keep the text and buttons
/// it was opened with. Real mapped windows.
final class GTK4DialogContentTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    override func setUpWithError() throws {
        try XCTSkipIf(gtk_is_initialized() == 0, "GTK could not initialize in this environment.")
        (spec, open, sheetOpen, tapped) = (nil, nil, nil, [])
    }

    /// Text and labels change in the same window and buttons, and a button
    /// runs the action of now.
    func testTextAndButtonsFollow() throws {
        for kind in Kind.allCases {
            let (window, dialog) = try opened(kind, Spec(title: "T0", message: "m0", buttons: ["Save 0", "Cancel"]))
            let buttons = buttons(in: dialog)
            for n in 1...3 {
                set(spec, Spec(title: "T\(n) <&>", message: "m\(n)", buttons: ["Save \(n)", "Cancel"], tag: n))
                XCTAssertEqual(dialogs(), [dialog], "\(kind): not the same window")
                XCTAssertEqual(texts(in: dialog), (kind == .alert ? [] : ["T\(n) <&>"]) + ["m\(n)", "Save \(n)", "Cancel"], "\(kind)")
                XCTAssertEqual(String(cString: gtk_window_get_title(windowPointer(dialog))), "T\(n) <&>", "\(kind)")
                XCTAssertEqual(self.buttons(in: dialog), buttons, "\(kind): new buttons")
            }
            tapped = []
            gtk_widget_activate(buttons[0])
            spin(0.4)
            XCTAssertEqual(tapped, ["Save 3 at 3"], "\(kind)")
            XCTAssertEqual(dialogs(), [], "\(kind) still open")
            XCTAssertEqual(open?.wrappedValue, false, "\(kind): isPresented not reset")
            // Presented again as it is now.
            set(open, true)
            XCTAssertEqual(dialogs().first.map(texts)?.suffix(2), ["Save 3", "Cancel"], "\(kind)")
            set(open, false)
            XCTAssertEqual(dialogs(), [], "\(kind) not closed from code")
            close(window)
        }
    }

    /// Buttons come, go and move, and become destructive or not. Shown as
    /// core's `DialogButtons` has them.
    func testButtonsComeAndGo() throws {
        for kind in Kind.allCases {
            let (window, dialog) = try opened(kind, Spec(buttons: ["Delete", "Cancel"]))
            for labels in [["Delete", "Archive", "Cancel"], ["Cancel", "Delete", "Archive"], ["Cancel"], ["!Wipe"], ["Wipe"]] {
                set(spec, Spec(buttons: labels))
                let buttons = buttons(in: dialog)
                let expected = DialogButtons(Spec(buttons: labels).actions, isConfirmationDialog: kind == .dialog).buttons
                XCTAssertEqual(buttons.map { texts(in: $0).joined() }, expected.map(\.label), "\(kind)")
                XCTAssertEqual(buttons.map { gtk_widget_has_css_class($0, "destructive-action") != 0 }, expected.map { $0.role == .destructive }, "\(kind) \(labels)")
                XCTAssertEqual(dialogs(), [dialog], "\(kind)")
            }
            set(spec, Spec(buttons: ["Save", "Cancel"], tag: 5))
            tapped = []
            gtk_widget_activate(try XCTUnwrap(self.buttons(in: dialog).first))
            spin(0.4)
            XCTAssertEqual(tapped, ["Save at 5"], "\(kind)")
            close(window)
        }
    }

    /// The focus stays on the button with the same label: Return mustn't
    /// become another action because the buttons moved.
    func testFocusStaysOnTheSameButton() throws {
        for kind in Kind.allCases {
            let (window, dialog) = try opened(kind, Spec(buttons: ["Delete", "Cancel"]))
            gtk_widget_grab_focus(buttons(in: dialog)[1])
            func focused() -> String? { gtk_window_get_focus(windowPointer(dialog)).map { texts(in: $0).joined() } }
            for labels in [["Cancel", "Delete"], ["Delete", "More", "Cancel"], ["Delete all", "More", "Cancel"]] {
                set(spec, Spec(buttons: labels))
                XCTAssertEqual(focused(), "Cancel", "\(kind) \(labels)")
            }
            // Its button is gone from an alert; a dialog always has a Cancel.
            set(spec, Spec(buttons: ["One", "Two"]))
            XCTAssertEqual(focused(), kind == .alert ? nil : "Cancel", "\(kind)")
            set(open, false)
            close(window)
        }
    }

    /// A message comes and goes, and the window takes the size it needs.
    func testMessageComesAndGoes() throws {
        for kind in Kind.allCases {
            let (window, dialog) = try opened(kind, Spec(message: "", buttons: ["OK"]))
            let small = gtk_widget_get_height(dialog)
            set(spec, Spec(message: String(repeating: "A long message. ", count: 30), buttons: ["OK"]))
            spin(0.3)
            let large = gtk_widget_get_height(dialog)
            XCTAssertGreaterThan(large, small + 40, "\(kind) didn't grow")
            set(spec, Spec(message: "", buttons: ["OK"]))
            spin(0.3)
            XCTAssertEqual(gtk_widget_get_height(dialog), small, "\(kind) didn't shrink")
            set(open, false)
            close(window)
        }
    }

    /// The window is made in an idle callback: with what is presented then.
    func testChangedBeforeTheWindowIsMade() throws {
        for kind in Kind.allCases {
            (spec, open) = (nil, nil)
            let root = widgetFromOpaque(gtkRenderView(Presenter(kind: kind, initial: Spec(message: "old", buttons: ["OK", "Cancel"]))))
            let window = gtk_window_new()!
            gtk_window_set_child(windowPointer(window), root)
            gtk_window_present(windowPointer(window))
            let host = try XCTUnwrap(GTKViewHost.owner(ofContainer: root))
            open?.wrappedValue = true
            host.rebuild()
            // Dismissed and presented again, then changed: one window.
            for shown in [false, true] { open?.wrappedValue = shown; host.rebuild() }
            spec?.wrappedValue = Spec(message: "new", buttons: ["OK", "Cancel"])
            host.rebuild()
            spin()
            XCTAssertEqual(dialogs().count, 1, "\(kind)")
            XCTAssertEqual(dialogs().first.map(texts)?.suffix(3), ["new", "OK", "Cancel"], "\(kind)")
            // And it goes on following.
            set(spec, Spec(message: "newer", buttons: ["OK", "Cancel"]))
            XCTAssertEqual(dialogs().first.map(texts)?.suffix(3), ["newer", "OK", "Cancel"], "\(kind)")
            set(open, false)
            close(window)
        }
    }

    /// A sheet's question follows the sheet's content, and still confirms.
    func testSheetsQuestionFollows() throws {
        let window = show(SheetPresenter())
        set(sheetOpen, true)
        let sheet = try XCTUnwrap(dialogs().first)
        gtk_window_close(windowPointer(sheet))
        spin()
        let question = try XCTUnwrap(dialogs().first { $0 != sheet }, "no question")
        XCTAssertEqual(texts(in: question), ["0 changes", "Discard 0", "Keep"])
        set(spec, Spec(title: "2 changes", buttons: ["Discard 2", "Keep"], tag: 2))
        XCTAssertEqual(dialogs().filter { $0 != sheet }, [question], "asked again")
        XCTAssertEqual(texts(in: question), ["2 changes", "Discard 2", "Keep"])
        // Withdrawn from code: the question goes, the sheet stays.
        set(open, false)
        XCTAssertEqual(dialogs(), [sheet])
        gtk_window_close(windowPointer(sheet))
        spin()
        let again = try XCTUnwrap(dialogs().first { $0 != sheet }, "not asked again")
        gtk_widget_activate(try XCTUnwrap(buttons(in: again).first))
        spin(0.4)
        XCTAssertEqual(tapped, ["Discard 2 at 2"])
        XCTAssertEqual(dialogs(), [], "the sheet didn't close")
        XCTAssertEqual(sheetOpen?.wrappedValue, false)
        XCTAssertEqual(open?.wrappedValue, false)
        close(window)
    }

    private func opened(_ kind: Kind, _ initial: Spec) throws -> (window: Widget, dialog: Widget) {
        (spec, open) = (nil, nil)
        let window = show(Presenter(kind: kind, initial: initial))
        set(open, true)
        return (window, try XCTUnwrap(dialogs().first, "\(kind) not presented"))
    }

    // MARK: - Helpers

    private typealias Widget = UnsafeMutablePointer<GtkWidget>

    private func show<V: View>(_ view: V) -> Widget {
        let window = gtk_window_new()!
        gtk_window_set_child(windowPointer(window), widgetFromOpaque(gtkRenderView(view)))
        gtk_window_present(windowPointer(window))
        spin()
        return window
    }

    private func close(_ window: Widget) {
        gtk_window_destroy(windowPointer(window))
        spin()
        XCTAssertEqual(dialogs(), [], "left open")
    }

    private func set<T>(_ binding: Binding<T>?, _ value: T) {
        XCTAssertNotNil(binding)
        binding?.wrappedValue = value
        spin()
    }

    private func spin(_ seconds: Double = 0.1) { settleWindows(atLeast: seconds) }

    /// The visible windows opened from another one.
    private func dialogs() -> [Widget] {
        var found: [Widget] = []
        let list = gtk_window_get_toplevels()
        for i in 0..<g_list_model_get_n_items(list) {
            guard let item = g_list_model_get_item(list, i) else { continue }
            let window = item.assumingMemoryBound(to: GtkWidget.self)
            if gtk_widget_get_visible(window) != 0, gtk_window_get_transient_for(windowPointer(window)) != nil { found.append(window) }
            g_object_unref(item)
        }
        return found
    }

    /// The labels shown in `widget`'s content (not its title bar).
    private func texts(in widget: Widget) -> [String] {
        var found: [String] = []
        walk(content(of: widget)) { w in
            if gtk_swift_is_label(w) != 0, let text = gtk_label_get_text(OpaquePointer(w)) { found.append(String(cString: text)) }
        }
        return found
    }

    private func buttons(in window: Widget) -> [Widget] {
        var found: [Widget] = []
        walk(content(of: window)) { w in
            if String(cString: g_type_name(gtk_swift_get_widget_type(w))) == "GtkButton" { found.append(w) }
        }
        return found
    }

    private func content(of widget: Widget) -> Widget {
        dialogs().contains(widget) ? gtk_window_get_child(windowPointer(widget)) ?? widget : widget
    }

    private func walk(_ widget: Widget, _ visit: (Widget) -> Void) {
        guard gtk_widget_get_visible(widget) != 0 else { return }
        visit(widget)
        var child = gtk_widget_get_first_child(widget)
        while let c = child { walk(c, visit); child = gtk_widget_get_next_sibling(c) }
    }
}

// MARK: - Fixtures

private enum Kind: CaseIterable { case alert, dialog }

private struct Spec {
    var title = "Title"
    var message = "message"
    /// "!" marks a destructive one.
    var buttons: [String]
    var tag = 0

    var actions: [AlertButton] {
        buttons.map { label in
            let name = label.replacingOccurrences(of: "!", with: ""), tag = tag
            return AlertButton(name, role: label.hasPrefix("!") ? .destructive : name == "Keep" || name == "Cancel" ? .cancel : .default) {
                tapped.append("\(name) at \(tag)")
            }
        }
    }
}

nonisolated(unsafe) private var spec: Binding<Spec>?
nonisolated(unsafe) private var open: Binding<Bool>?
nonisolated(unsafe) private var sheetOpen: Binding<Bool>?
nonisolated(unsafe) private var tapped: [String] = []

private struct Presenter: View {
    let kind: Kind
    @SwiftOpenUI.State private var current: Spec
    @SwiftOpenUI.State private var isOpen = false

    init(kind: Kind, initial: Spec) {
        self.kind = kind
        _current = SwiftOpenUI.State(wrappedValue: initial)
    }

    @SwiftOpenUI.ViewBuilder
    var body: some View {
        let _ = { if open == nil { (spec, open) = ($current, $isOpen) } }()
        switch kind {
        case .alert:
            Text("presenter").alert(current.title, isPresented: $isOpen, actions: current.actions, message: current.message)
        case .dialog:
            Text("presenter").confirmationDialog(current.title, isPresented: $isOpen, titleVisibility: .visible,
                                                 actions: current.actions, message: current.message)
        }
    }
}

private struct SheetPresenter: View {
    @SwiftOpenUI.State private var current = Spec(title: "0 changes", buttons: ["Discard 0", "Keep"])
    @SwiftOpenUI.State private var isOpen = false
    @SwiftOpenUI.State private var asking = false

    var body: some View {
        if sheetOpen == nil { (spec, sheetOpen, open) = ($current, $isOpen, $asking) }
        return Text("presenter").sheet(isPresented: $isOpen) {
            Text("sheet").dismissalConfirmationDialog(
                current.title, shouldPresent: $asking, actions: current.actions)
        }
    }
}
