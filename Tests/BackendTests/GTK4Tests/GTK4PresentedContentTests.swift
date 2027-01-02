import XCTest
import Foundation
import Observation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// What an open sheet, cover or popover shows follows its presenting view:
/// it used to keep the values it was opened with. Real mapped windows.
final class GTK4PresentedContentTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    override func setUpWithError() throws {
        try XCTSkipIf(gtk_is_initialized() == 0, "GTK could not initialize in this environment.")
        value = nil; open = nil; own = nil; shownBinding = nil; model = Model()
        log = []
    }

    /// Text built from the parent's value, in place.
    func testTextFollowsTheParent() { assertFollows(.text) }
    /// Views more or less: the content is rebuilt.
    func testRowsFollowTheParent() { assertFollows(.rows) }
    /// A view with state of its own is passed the value.
    func testStatefulContentFollowsTheParent() { assertFollows(.stateful) }
    /// Only the content reads the value, through a binding.
    func testBindingContentFollowsTheParent() { assertFollows(.binding) }
    func testEnvironmentFollowsTheParent() { assertFollows(.environment) }

    private func assertFollows(_ content: Content, line: UInt = #line) {
        for kind in Kind.allCases {
            let name = "\(kind), \(content)"
            open = nil
            let window = show(Parent(kind: kind, content: content))
            set(open, true)
            XCTAssertEqual(shown(), ["value 0"], name, line: line)
            let before = roots()
            for n in 1...3 {
                set(value, n)
                XCTAssertEqual(shown(), ["value \(n)"], name, line: line)
            }
            XCTAssertEqual(roots(), before, "\(name): reopened", line: line)
            XCTAssertEqual(open?.wrappedValue, true, name, line: line)
            set(open, false)
            XCTAssertEqual(shown(), [], "\(name): not closed", line: line)
            // Opened again with the value of now.
            set(value, 7)
            set(open, true)
            XCTAssertEqual(shown(), ["value 7"], name, line: line)
            close(window)
        }
    }

    /// A popover grows and shrinks with its content, from its own state or
    /// the parent's: GTK closed one whose content outgrew it.
    func testPopoverTakesItsContentsSize() {
        for mode in ["own", "rows", "same"] {
            open = nil; own = nil
            let window = show(Growing(mode: mode))
            set(open, true)
            let before = roots()
            for n in [1, 2, 6, 3, 0] {
                set(mode == "own" ? own : value, n)
                XCTAssertEqual(roots(), before, "\(mode), \(n): closed")
                XCTAssertEqual(open?.wrappedValue, true, "\(mode), \(n)")
                let label = before.first.flatMap { find($0) { text(of: $0) == "value" } }
                let content = label.flatMap { gtk_widget_get_ancestor($0, gtk_box_get_type()) }
                XCTAssertEqual(content.map { gtk_widget_get_height($0) }, content.map(natural), "\(mode), \(n)")
            }
            close(window)
        }
    }

    /// New values from the parent keep the content's own state, and its
    /// views don't appear again.
    func testContentKeepsItsState() {
        for kind in Kind.allCases {
            open = nil
            log = []
            let window = show(Parent(kind: kind, content: .counting))
            set(open, true)
            set(own, 5)
            XCTAssertEqual(shown(), ["value 0 own 5"], "\(kind)")
            set(value, 1)
            set(value, 2)
            XCTAssertEqual(shown(), ["value 2 own 5"], "\(kind)")
            XCTAssertEqual(log, ["appear"], "\(kind)")
            set(open, false)
            XCTAssertEqual(log.filter { !$0.hasPrefix("dismissed") }, ["appear", "disappear"], "\(kind)")
            set(open, true)
            XCTAssertEqual(shown(), ["value 2 own 0"], "\(kind): state kept after closing")
            close(window)
        }
    }

    /// A stateless view in the content reads an @Observable model.
    func testObservableReadInTheContent() {
        for kind in Kind.allCases {
            open = nil
            model.count = 0
            let window = show(Parent(kind: kind, content: .model))
            set(open, true)
            for n in 1...3 {
                model.count = n
                spin()
                XCTAssertEqual(shown(), ["value \(n)"], "\(kind)")
            }
            close(window)
        }
    }

    /// The parent hands over another model: the content follows that one.
    func testContentFollowsAnotherModel() {
        for kind in Kind.allCases {
            for content in [Content.models, .statefulModels] {
                for start in [0, 10] { // the same text as the first model's, or another
                    let name = "\(kind), \(content), \(start)"
                    open = nil
                    models = [Model(), Model()]
                    models[1].count = start
                    let window = show(Parent(kind: kind, content: content))
                    set(open, true)
                    set(value, 1)
                    XCTAssertEqual(shown(), ["value \(start)"], name)
                    for n in start + 1...start + 2 {
                        models[1].count = n
                        spin()
                        XCTAssertEqual(shown(), ["value \(n)"], name)
                    }
                    set(value, 0)
                    models[0].count = 5
                    spin()
                    XCTAssertEqual(shown(), ["value 5"], "\(name): back")
                    close(window)
                }
            }
        }
    }

    /// Without a presentation: a view switches models by its own state.
    func testAViewFollowsAnotherModel() {
        for content in [Content.models, .statefulModels, .bindableModels, .optionalModels, .observedOwner] {
            for start in [0, 10] {
                models = [Model(), Model()]
                models[1].count = start
                let window = show(Switching(content: content))
                set(value, 1)
                models[1].count = start + 1
                spin()
                XCTAssertNotNil(find(window) { text(of: $0) == "value \(start + 1)" }, "\(content), \(start)")
                close(window)
            }
        }
    }

    /// The same with an ObservableObject, which the view itself observes.
    func testAViewFollowsAnotherObservableObject() {
        for start in [0, 10] {
            objects = [Counter(), Counter()]
            objects[1].count = start
            let window = show(Switching(content: .objects))
            set(value, 1)
            objects[1].count = start + 1
            spin()
            XCTAssertNotNil(find(window) { text(of: $0) == "value \(start + 1)" }, "\(start)")
            close(window)
        }
    }

    /// Updates in place don't pile up observers on the model.
    func testUpdatesInPlaceEndTheirScopes() throws {
        models = [Model(), Model()]
        let window = show(Switching(content: .models))
        set(value, 1)
        let label = try XCTUnwrap(find(window) { text(of: $0) == "value 0" })
        g_object_ref(gpointer(label))
        let scopes = GTKObservationScope.liveScopes
        for n in 2...9 { set(value, n % 2) }
        XCTAssertEqual(GTKObservationScope.liveScopes, scopes)
        XCTAssertEqual(find(window) { text(of: $0) == "value 0" }, label, "not in place")
        g_object_unref(gpointer(label))
        close(window)
    }

    /// A model that a view beside makes itself is no reason to rebuild, which
    /// would end a slider's drag.
    func testAViewsOwnModelDoesNotRebuildItsParent() throws {
        for isSplit in [false, true] {
            let window = show(BesideAnOwner(isSplit: isSplit))
            let label = try XCTUnwrap(find(window) { text(of: $0) == "value 0" })
            g_object_ref(gpointer(label))
            for n in 1...3 {
                set(value, n)
                XCTAssertEqual(find(window) { text(of: $0) == "value \(n)" }, label, "not in place, \(isSplit)")
            }
            g_object_unref(gpointer(label))
            close(window)
        }
    }

    /// A button's label of only an icon, in a view that gets another model.
    func testAnIconLabelFollowsAnotherModel() {
        models = [Model(), Model()]
        let window = show(BadgeButton())
        func icon() -> String? {
            var found: String?
            _ = find(window) { found = text(of: $0); return found != nil }
            return found
        }
        let empty = icon()
        XCTAssertNotNil(empty)
        set(value, 1)
        models[1].count = 1
        spin()
        XCTAssertNotEqual(icon(), empty)
        close(window)
    }

    /// Covers and popovers are disabled with their presenting view, also when
    /// that changes while they are open.
    func testControlsFollowThePresentersEnabledState() {
        for kind in [Kind.cover, .popover] {
            open = nil
            let window = show(Disabling(kind: kind))
            set(open, true)
            func isSensitive() -> Int32? {
                roots().first.flatMap { find($0) { gtk_widget_has_css_class($0, "text-button") != 0 } }
                    .map { gtk_widget_is_sensitive($0) }
            }
            XCTAssertEqual(isSensitive(), 1, "\(kind)")
            let before = roots()
            for n in [1, 0, 1] {
                set(value, n)
                XCTAssertEqual(isSensitive(), n == 1 ? 0 : 1, "\(kind), \(n)")
            }
            XCTAssertEqual(roots(), before, "\(kind): reopened")
            close(window)
        }
    }

    /// `onDismiss` is the latest one, with the parent's new values.
    func testOnDismissIsTheLatest() {
        for kind in Kind.allCases where kind != .popover {
            open = nil
            log = []
            let window = show(Parent(kind: kind, content: .text))
            set(open, true)
            set(value, 4)
            for root in roots() { gtk_window_close(windowPointer(root)) }
            spin()
            XCTAssertEqual(log, ["dismissed at 4"], "\(kind)")
            XCTAssertEqual(open?.wrappedValue, false, "\(kind)")
            close(window)
        }
    }

    /// The content dismisses itself after an update.
    func testDismissAfterAnUpdate() {
        for kind in Kind.allCases where kind != .popover {
            open = nil
            log = []
            let window = show(Parent(kind: kind, content: .dismissing))
            set(open, true)
            set(value, 1)
            set(value, 2)
            XCTAssertEqual(shown(), ["value 2"], "\(kind)")
            dismissAction?()
            spin()
            XCTAssertEqual(open?.wrappedValue, false, "\(kind)")
            XCTAssertEqual(shown(), [], "\(kind)")
            XCTAssertEqual(log, ["dismissed at 2"], "\(kind)")
            close(window)
        }
    }

    /// The same popover stays when its presenting view is a container, whose
    /// box lets go of its children, the popover too.
    func testPopoverOfAContainerStays() throws {
        let window = show(FromStack())
        set(open, true)
        let popover = try XCTUnwrap(roots().first)
        g_object_ref(gpointer(popover))
        for n in 1...3 {
            set(value, n)
            XCTAssertEqual(roots(), [popover])
            XCTAssertEqual(shown(), ["value \(n)"])
        }
        set(open, false)
        XCTAssertEqual(roots(), [])
        g_object_unref(gpointer(popover))
        close(window)
    }

    /// A button in the content acts on the values it shows, also when they
    /// change nothing on screen.
    func testButtonActsOnTheNewValues() {
        for kind in Kind.allCases {
            open = nil
            log = []
            let window = show(Parent(kind: kind, content: .button))
            set(open, true)
            set(value, 3)
            let button = roots().first.flatMap { find($0) { gtk_widget_has_css_class($0, "text-button") != 0 } }
            button.map(click)
            spin()
            XCTAssertEqual(log, ["saved 3"], "\(kind)")
            close(window)
        }
    }

    /// Typing in the content changes the parent's state, which rebuilds the
    /// content: the field keeps its focus and cursor.
    func testTypingInTheContent() throws {
        for kind in Kind.allCases {
            open = nil
            let window = show(Parent(kind: kind, content: .field))
            set(open, true)
            func field() -> Widget? {
                roots().first.flatMap { find($0) { String(cString: g_type_name(gtk_swift_get_widget_type($0))) == "GtkText" } }
            }
            try XCTUnwrap(field().map { _ = gtk_widget_grab_focus($0) }, "\(kind)")
            for n in 1...3 {
                let entry = try XCTUnwrap(field(), "\(kind)")
                gtk_swift_editable_set_text(entry, String(repeating: "1", count: n))
                gtk_editable_set_position(OpaquePointer(entry), gint(n))
                spin()
                XCTAssertEqual(shown(), ["value \(String(repeating: "1", count: n))"], "\(kind)")
                XCTAssertTrue(field().map { gtk_widget_is_focus($0) != 0 } ?? false, "\(kind), \(n): focus lost")
                XCTAssertEqual(field().map { gtk_editable_get_position(OpaquePointer($0)) }, gint(n), "\(kind), \(n)")
            }
            close(window)
        }
    }

    /// New content that needs new widgets waits for a drag in it to end.
    func testADragInTheContentGoesOn() throws {
        for kind in Kind.allCases {
            open = nil
            let window = show(Parent(kind: kind, content: .rows))
            set(open, true)
            let label = try XCTUnwrap(roots().first.flatMap { find($0) { text(of: $0) == "value 0" } })
            g_object_ref(gpointer(label))
            let drag = NSObject()
            GTKViewHost.beginDrag(ObjectIdentifier(drag), widget: label)
            set(value, 2)
            XCTAssertNotNil(gtk_widget_get_root(label), "\(kind): the dragged widget went")
            GTKViewHost.endDrag(ObjectIdentifier(drag))
            spin()
            XCTAssertEqual(shown(), ["value 2"], "\(kind)")
            g_object_unref(gpointer(label))
            close(window)
        }
    }

    /// Presenting from a disabled view doesn't disable the sheet.
    func testSheetOfADisabledViewIsEnabled() {
        for kind in [Kind.sheet, .itemSheet] {
            open = nil
            let window = show(Parent(kind: kind, content: .button).disabled(true))
            set(open, true)
            set(value, 1)
            let button = roots().first.flatMap { find($0) { gtk_widget_has_css_class($0, "text-button") != 0 } }
            XCTAssertEqual(button.map { gtk_widget_is_sensitive($0) }, 1, "\(kind)")
            close(window)
        }
    }

    /// A sheet opened from a sheet's content by the parent's state, with no
    /// view with state of its own between them.
    func testParentOpensASheetInItsSheet() {
        for kind in Kind.allCases {
            open = nil
            let window = show(Parent(kind: kind, content: .nested))
            set(open, true)
            XCTAssertEqual(shown(), ["value 0"], "\(kind)")
            set(value, 1)
            XCTAssertEqual(shown().sorted(), ["value 1", "value inner 1"], "\(kind)")
            set(value, 2)
            XCTAssertEqual(shown().sorted(), ["value 2", "value inner 2"], "\(kind)")
            set(open, false)
            XCTAssertEqual(shown(), [], "\(kind)")
            close(window)
        }
    }

    /// The content fills the window as it did, so it isn't moved. The window
    /// without its title bar, which GTK draws inside it on Wayland.
    func testContentIsLaidOutInTheWholeWindow() throws {
        for kind in [Kind.sheet, .cover] {
            open = nil
            let window = show(Parent(kind: kind, content: .text))
            set(open, true)
            let label = roots().first.flatMap { find($0) { (text(of: $0) ?? "").hasPrefix("value") } }
            let area = try XCTUnwrap(roots().first.flatMap { gtk_window_get_child(windowPointer($0)) }, "\(kind)")
            XCTAssertEqual(label.map { gtk_widget_get_height($0) }, gtk_widget_get_height(area), "\(kind)")
            close(window)
        }
    }
}

// MARK: - Fixtures

private enum Kind: CaseIterable { case sheet, itemSheet, cover, popover }
private enum Content { case text, rows, stateful, binding, environment, counting, model, dismissing, button, field, nested, models, statefulModels,
    bindableModels, optionalModels, observedOwner, objects }

@Observable private final class Model { var count = 0 }
private final class Counter: SwiftOpenUI.ObservableObject { @SwiftOpenUI.Published var count = 0 }
private struct Item: Identifiable { let id = 1; var n = 0 }
private struct ValueKey: EnvironmentKey { static let defaultValue = -1 }
extension EnvironmentValues {
    fileprivate var testValue: Int { get { self[ValueKey.self] } set { self[ValueKey.self] = newValue } }
}

nonisolated(unsafe) private var value: Binding<Int>?
nonisolated(unsafe) private var open: Binding<Bool>?
nonisolated(unsafe) private var own: Binding<Int>?
nonisolated(unsafe) private var shownBinding: Binding<Int>?
nonisolated(unsafe) private var dismissAction: DismissAction?
nonisolated(unsafe) private var model = Model()
nonisolated(unsafe) private var models = [Model(), Model()]
nonisolated(unsafe) private var objects = [Counter(), Counter()]
nonisolated(unsafe) private var log: [String] = []

private struct Parent: View {
    let kind: Kind
    let content: Content
    @SwiftOpenUI.State private var n = 0
    @SwiftOpenUI.State private var isOpen = false
    var body: some View {
        if open == nil { value = $n; open = $isOpen }
        return Presenting(kind: kind, content: content, open: $isOpen, value: $n)
            .environment(\.testValue, content == .environment ? n : -1)
    }
}

private struct Presenting: View {
    let kind: Kind
    let content: Content
    let open: Binding<Bool>
    let value: Binding<Int>

    @SwiftOpenUI.ViewBuilder
    var body: some View {
        // Not read here: only the content does.
        let n = content == .binding ? 0 : value.wrappedValue
        let dismissed = { log.append("dismissed at \(n)") }
        switch kind {
        case .sheet:
            Text("presenter").sheet(isPresented: open, onDismiss: dismissed) { Shown(content: content, n: n, value: value) }
        case .itemSheet:
            let item = Binding<Item?>(get: { open.wrappedValue ? Item(n: n) : nil }, set: { open.wrappedValue = $0 != nil })
            Text("presenter").sheet(item: item, onDismiss: dismissed) { Shown(content: content, n: $0.n, value: value) }
        case .cover:
            Text("presenter").fullScreenCover(isPresented: open, onDismiss: dismissed) { Shown(content: content, n: n, value: value) }
        case .popover:
            Text("presenter").popover(isPresented: open) { Shown(content: content, n: n, value: value) }
        }
    }
}

private struct Shown: View {
    let content: Content
    let n: Int
    let value: Binding<Int>

    @SwiftOpenUI.ViewBuilder
    var body: some View {
        switch content {
        case .text: Text("value \(n)")
        case .rows: VStack { ForEach(0..<n) { Text("row \($0)") }; Text("value \(n)") }
        case .stateful: Stateful(n: n)
        case .binding: Text("value \(value.wrappedValue)")
        case .environment: FromEnvironment()
        case .counting: Counting(n: n)
        case .model: Text("value \(model.count)")
        case .models: Text("value \(models[n].count)")
        case .statefulModels: StatefulModel(model: models[n])
        case .bindableModels: BindableModel(model: models[n])
        case .optionalModels: OptionalModel(model: models[n])
        case .observedOwner: ObservedOwner(counter: objects[0], n: n)
        case .objects: ObservedCounter(counter: objects[n])
        case .dismissing: Dismissing(n: n)
        case .button: Button("Save") { log.append("saved \(n)") }
        case .field:
            VStack {
                TextField("field", text: Binding(get: { "\(n)" }, set: { value.wrappedValue = Int($0) ?? 0 }))
                Text("value \(n)")
            }
        case .nested:
            Text("value \(n)").sheet(isPresented: Binding(get: { n > 0 }, set: { _ in })) { Text("value inner \(n)") }
        }
    }
}

private struct StatefulModel: View {
    let model: Model
    @SwiftOpenUI.State private var unused = 0
    var body: some View { Text("value \(model.count)") }
}

private struct BindableModel: View {
    @SwiftOpenUI.Bindable var model: Model
    @SwiftOpenUI.State private var unused = 0
    var body: some View { Text("value \(model.count)") }
}

private struct OptionalModel: View {
    let model: Model?
    @SwiftOpenUI.State private var unused = 0
    var body: some View { Text("value \(model?.count ?? -1)") }
}

private struct ObservedCounter: View {
    @ObservedObject var counter: Counter
    var body: some View { Text("value \(counter.count)") }
}

private struct ModelOwner: View {
    @SwiftOpenUI.State private var model = Model()
    var body: some View { BindableModel(model: model).padding(1) }
}

/// Two views side by side in a stack around it.
private struct SplitOwner: View {
    @SwiftOpenUI.State private var model = Model()
    var body: some View {
        BindableModel(model: model)
        Text("x")
    }
}

/// Has a host for its model, but no state.
private struct PanelOfSplit: View {
    let model: Model
    var body: some View { VStack { SplitOwner() } }
}

/// The model it passes on is from outside, as its own object.
private struct ObservedOwner: View {
    @ObservedObject var counter: Counter
    let n: Int
    var body: some View { BindableModel(model: models[n]) }
}

private struct BesideAnOwner: View {
    let isSplit: Bool
    @SwiftOpenUI.State private var n = 0
    var body: some View {
        value = $n
        return VStack {
            Text("value \(n)")
            if isSplit { PanelOfSplit(model: model) } else { ModelOwner().padding(2) }
        }
    }
}

private struct Badge: View {
    let model: Model
    var body: some View { Image(systemName: model.count > 0 ? "star" : "heart") }
}

private struct BadgeButton: View {
    @SwiftOpenUI.State private var n = 0
    var body: some View {
        value = $n
        return Button { } label: { Badge(model: models[n]) }
    }
}

private struct Switching: View {
    let content: Content
    @SwiftOpenUI.State private var n = 0
    var body: some View {
        value = $n
        return Shown(content: content, n: n, value: $n)
    }
}

private struct Disabling: View {
    let kind: Kind
    @SwiftOpenUI.State private var n = 0
    @SwiftOpenUI.State private var isOpen = false
    var body: some View {
        if open == nil { value = $n; open = $isOpen }
        return Presenting(kind: kind, content: .button, open: $isOpen, value: .constant(0)).disabled(n == 1)
    }
}

private struct Stateful: View {
    let n: Int
    @SwiftOpenUI.State private var unused = 0
    var body: some View { Text("value \(n)") }
}

private struct FromEnvironment: View {
    @SwiftOpenUI.Environment(\.testValue) private var testValue
    var body: some View { Text("value \(testValue)") }
}

private struct Counting: View {
    let n: Int
    @SwiftOpenUI.State private var count = 0
    var body: some View {
        Text("value \(n) own \(count)")
            // The view shown, not a copy that is only described.
            .onAppear { log.append("appear"); own = $count }
            .onDisappear { log.append("disappear") }
    }
}

private struct Dismissing: View {
    let n: Int
    @SwiftOpenUI.Environment(\.dismiss) private var dismiss
    var body: some View {
        dismissAction = dismiss
        return Text("value \(n)")
    }
}

// MARK: - Helpers

/// Emit the button's "clicked" signal now (activate waits for a timeout).
private func click(_ button: Widget) {
    let type = gtk_button_get_type()
    var value = GValue()
    g_value_init(&value, type)
    g_value_set_object(&value, gpointer(button))
    g_signal_emitv(&value, g_signal_lookup("clicked", type), 0, nil)
    g_value_unset(&value)
}

private func natural(_ widget: Widget) -> Int32 {
    var height: Int32 = 0
    gtk_widget_measure(widget, GTK_ORIENTATION_VERTICAL, -1, nil, &height, nil, nil)
    return height
}

private typealias Widget = UnsafeMutablePointer<GtkWidget>

nonisolated(unsafe) private var mainWindow: Widget?

private func show<V: View>(_ view: V) -> Widget {
    let window = gtk_window_new()!
    mainWindow = window
    gtk_window_set_default_size(windowPointer(window), 300, 300)
    gtk_window_set_child(windowPointer(window), widgetFromOpaque(gtkRenderView(view)))
    gtk_window_present(windowPointer(window))
    spin()
    return window
}

private func close(_ window: Widget) {
    gtk_window_destroy(windowPointer(window))
    spin()
    roots().forEach { gtk_window_destroy(windowPointer($0)) }
}

private func set<T>(_ binding: Binding<T>?, _ newValue: T) {
    guard let binding else { return XCTFail("no binding") }
    binding.wrappedValue = newValue
    spin()
}

private func spin() {
    settleWindows(atLeast: 0.08)
}

private func find(_ widget: Widget, _ match: (Widget) -> Bool) -> Widget? {
    if match(widget) { return widget }
    var child = gtk_widget_get_first_child(widget)
    while let c = child {
        if let found = find(c, match) { return found }
        child = gtk_widget_get_next_sibling(c)
    }
    return nil
}

private func text(of widget: Widget) -> String? {
    guard gtk_swift_is_label(widget) != 0 else { return nil }
    return gtk_label_get_text(OpaquePointer(widget)).map { String(cString: $0) }
}

private func isPopover(_ widget: Widget) -> Bool {
    String(cString: g_type_name(gtk_swift_get_widget_type(widget))) == "GtkPopover"
}

/// The open presentations: other windows, and visible popovers.
private func roots() -> [Widget] {
    let list = gtk_window_get_toplevels()!
    return (0..<g_list_model_get_n_items(list)).compactMap { i -> Widget? in
        guard let raw = g_list_model_get_item(list, i) else { return nil }
        defer { g_object_unref(raw) }
        let window = raw.assumingMemoryBound(to: GtkWidget.self)
        return window == mainWindow ? find(window) { isPopover($0) && gtk_widget_get_visible($0) != 0 } : window
    }
}

/// The "value …" texts in the open presentations.
private func shown() -> [String] {
    var found: [String] = []
    for root in roots() {
        _ = find(root) { widget in
            if let text = text(of: widget), text.hasPrefix("value") { found.append(text) }
            return false
        }
    }
    return found
}

private struct Growing: View {
    let mode: String
    @SwiftOpenUI.State private var n = 0
    @SwiftOpenUI.State private var isOpen = false
    var body: some View {
        value = $n
        open = $isOpen
        let n = n
        return Text("presenter").popover(isPresented: $isOpen) {
            switch mode {
            case "own": OwnRows()
            case "rows": VStack { ForEach(0..<n) { Text("row \($0)") }; Text("value") }
            default: VStack { Text("size").font(.system(size: 10 + Double(n) * 4)); Text("value") }
            }
        }
    }
}

private struct FromStack: View {
    @SwiftOpenUI.State private var n = 0
    @SwiftOpenUI.State private var isOpen = false
    var body: some View {
        value = $n
        open = $isOpen
        return VStack { Text("a \(n)"); Text("b") }.popover(isPresented: $isOpen) { Text("value \(n)") }
    }
}

/// Rows by its own state.
private struct OwnRows: View {
    @SwiftOpenUI.State private var k = 0
    var body: some View {
        VStack { ForEach(0..<k) { Text("row \($0)") }; Text("value") }.onAppear { own = $k }
    }
}
