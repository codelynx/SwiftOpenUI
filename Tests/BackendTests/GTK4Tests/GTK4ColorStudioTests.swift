import XCTest
import CGTK
import CGTKBridge
import Observation
@testable import SwiftOpenUI
@testable import BackendGTK4

private typealias Widget = UnsafeMutablePointer<GtkWidget>

/// What the Color Studio example needed: plain text fields, a Divider between
/// chips, a segmented picker in a narrow frame, Escape in one of several
/// fields, and GeometryReaders that come with a rebuild.
final class GTK4ColorStudioTests: XCTestCase {
    private var window: Widget!

    override func setUpWithError() throws {
        guard gtk_is_initialized() != 0 || gtk_init_check() != 0 else {
            throw XCTSkip("GTK could not initialize in this environment.")
        }
    }

    override func tearDown() {
        if let window { gtk_window_destroy(windowPointer(window)) }
        window = nil
        settleWindows(atLeast: 0)
        super.tearDown()
    }

    private func show(_ view: some View) {
        if let window { gtk_window_destroy(windowPointer(window)) }
        window = gtk_window_new()!
        var environment = getCurrentEnvironment()
        environment.windowID = Int(bitPattern: window)
        gtk_window_set_default_size(windowPointer(window), 400, 300)
        let previous = getCurrentEnvironment()
        setCurrentEnvironment(environment)
        gtk_window_set_child(windowPointer(window), widgetFromOpaque(gtkRenderView(view)))
        setCurrentEnvironment(previous)
        gtk_window_present(windowPointer(window))
        settleWindows(atLeast: 0.05)
    }

    private func all(_ type: String) -> [Widget] {
        func inside(_ widget: Widget) -> [Widget] {
            var found = [widget], child = gtk_widget_get_first_child(widget)
            while let c = child { found += inside(c); child = gtk_widget_get_next_sibling(c) }
            return found
        }
        return inside(window).filter { gtkTestWidgetTypeName($0) == type }
    }

    /// With its padding and border.
    private func size(_ widget: Widget) -> [Int] {
        var bounds = graphene_rect_t()
        _ = gtk_widget_compute_bounds(widget, widget, &bounds)
        return [Int(bounds.size.width), Int(bounds.size.height)]
    }

    // MARK: - Plain text fields

    func testAPlainFieldIsOnlyItsText() throws {
        show(VStack {
            TextField("", text: .constant("360°")).textFieldStyle(.plain).frame(width: 48, height: 22)
            Text("360°")
        }.font(.system(size: 13)).foregroundColor(Color(red: 1, green: 0, blue: 0)))
        let field = try XCTUnwrap(all("GtkEntry").first), label = try XCTUnwrap(all("GtkLabel").first)
        // As wide as its frame, and as high as the same text.
        XCTAssertEqual(size(field), [48, size(label)[1]])
        for widget in [field, try XCTUnwrap(all("GtkText").first)] {
            var color = GdkRGBA()
            gtk_widget_get_color(widget, &color)
            XCTAssertEqual([color.red, color.green, color.blue, color.alpha], [1, 0, 0, 1], "the color around it")
        }
        XCTAssertEqual(size(try XCTUnwrap(all("GtkText").first)), size(field), "no padding or border")
    }

    /// Its own color wins over the one around it.
    func testAPlainFieldsOwnColor() throws {
        show(TextField("", text: .constant("x")).textFieldStyle(.plain).foregroundColor(Color(red: 0, green: 0, blue: 1)))
        var color = GdkRGBA()
        gtk_widget_get_color(try XCTUnwrap(all("GtkText").first), &color)
        XCTAssertEqual([color.red, color.green, color.blue], [0, 0, 1])
    }

    func testAPlainFieldsIdealWidth() throws {
        show(HStack { TextField("", text: .constant("some text")).textFieldStyle(.plain).fixedSize() })
        XCTAssertGreaterThan(size(try XCTUnwrap(all("GtkEntry").first))[0], 40)
    }

    func testAnAutomaticFieldKeepsItsBox() throws {
        show(TextField("", text: .constant("x")).fixedSize())
        XCTAssertGreaterThanOrEqual(size(try XCTUnwrap(all("GtkEntry").first))[0], 150)
    }

    /// The inner alignment wins, also in a field that rebuilds itself.
    func testFieldsFollowTheTextAlignment() {
        show(VStack {
            TextField("", text: .constant("x"))
            SecureField("", text: .constant("x"))
            TextField("", text: .constant("x")).multilineTextAlignment(.trailing)
            StatefulField()
        }.multilineTextAlignment(.center))
        XCTAssertEqual(all("GtkEntry").map { gtk_editable_get_alignment(OpaquePointer($0)) }, [0.5, 1, 0.5])
        XCTAssertEqual(all("GtkPasswordEntry").map { gtk_editable_get_alignment(OpaquePointer($0)) }, [0.5])
    }

    // MARK: - Dividers

    func testADividerInAnHStackIsVertical() throws {
        let views: [(String, AnyView, Int)] = [
            ("bare", AnyView(Divider()), 60),
            ("frame", AnyView(Divider().frame(height: 21)), 21),
            ("frame and padding", AnyView(Divider().frame(height: 21).padding(.horizontal, 4)), 21),
            ("wide frame", AnyView(Divider().frame(width: 30)), 60),
            ("custom view", AnyView(Line()), 21),
            ("stateful view", AnyView(StatefulLine()), 21),
            ("background", AnyView(Divider().background(Color.gray)), 60),
        ]
        for (name, view, height) in views {
            show(HStack { Color.gray.frame(width: 40, height: 60); view; Color.gray.frame(width: 40, height: 60) }
                .frame(height: 60))
            let line = try XCTUnwrap(all("GtkSeparator").first)
            XCTAssertEqual(size(line), [1, height], name)
            XCTAssertEqual(gtk_orientable_get_orientation(OpaquePointer(line)), GTK_ORIENTATION_VERTICAL, name)
        }
    }

    /// A stack in the HStack has the say in it.
    func testADividerInAVStackInAnHStackIsHorizontal() {
        show(HStack {
            VStack { Divider().frame(width: 50) }
            ZStack { Divider().frame(width: 50) }
        })
        XCTAssertEqual(all("GtkSeparator").map(size), [[50, 1], [50, 1]])
    }

    // MARK: - Segmented picker

    func testASegmentedPickerFitsANarrowerFrame() throws {
        func picker() -> some View { Picker("", selection: .constant(0), options: ["HSB", "RGB"]).pickerStyle(.segmented).labelsHidden() }
        show(picker())
        let free = all("GtkToggleButton").map { size($0)[0] }
        show(HStack { Button("HSB") {}; Button("RGB") {} })
        // As wide as the theme's buttons where there is room.
        for (segment, button) in zip(free, all("GtkButton").map({ size($0)[0] })) { XCTAssertEqual(segment, button, accuracy: 1) }
        XCTAssertGreaterThan(free.reduce(0, +), 100)
        show(picker().frame(width: 100))
        XCTAssertEqual(all("GtkToggleButton").map { size($0)[0] }.reduce(0, +), 100)
        for label in all("GtkLabel") {
            XCTAssertEqual(gtk_label_get_ellipsize(OpaquePointer(label)), PANGO_ELLIPSIZE_NONE)
        }
    }

    // MARK: - Escape

    func testEscapeLeavesTheFocusedField() throws {
        var left: [String] = []
        func field(_ name: String) -> some View {
            TextField("", text: .constant(name)).onExitCommand { left.append(name) }
        }
        show(VStack {
            field("first")
            VStack { field("second"); TextField("", text: .constant("")) }.onExitCommand { left.append("around") }
            field("last")
            TextField("", text: .constant(""))
        })
        let fields = all("GtkText")
        for index in 0..<4 {
            gtk_widget_grab_focus(fields[index])
            XCTAssertTrue(gtkRunFocusedExitCommand(in: window))
        }
        XCTAssertEqual(left, ["first", "second", "around", "last"])
        // Elsewhere it's the window's shortcut.
        gtk_widget_grab_focus(fields[4])
        XCTAssertFalse(gtkRunFocusedExitCommand(in: window))
        XCTAssertTrue(KeyboardShortcutRegistry.shared.dispatch(.cancelAction, windowID: Int(bitPattern: window)))
        XCTAssertEqual(left.count, 5)
    }

    // MARK: - GeometryReader

    /// In a ScrollView it has no height of its own.
    func testAGeometryReaderWithoutSpace() {
        show(ScrollView { VStack { Color.gray.frame(height: 900); GeometryReader { _ in Text("inside") } } })
        XCTAssertTrue(all("GtkLabel").contains { String(cString: gtk_label_get_text(OpaquePointer($0))) == "inside" })
    }

    /// Rows that come with a rebuild have their own size from the start, not
    /// that of the window, which their content would keep.
    func testGeometryReadersThatComeWithARebuild() {
        sizes = []
        let model = Model()
        show(Rows(model: model))
        let first = Set(sizes)
        XCTAssertEqual(first.count, 1, "\(sizes)")
        XCTAssertEqual(sizes.first.map { $0[1] }, 24)
        sizes = []
        model.names = ["d", "e", "c"]
        settleWindows(atLeast: 0.1)
        XCTAssertEqual(Set(sizes), first, "\(sizes)")
    }
}

nonisolated(unsafe) private var sizes: [[Int]] = []

@Observable private final class Model { var names = ["a", "b", "c"] }

private struct Rows: View {
    let model: Model
    var body: some View {
        VStack {
            ForEach(model.names, id: \.self) { name in
                HStack {
                    Text("row").frame(width: 30)
                    GeometryReader { proxy in
                        let _ = sizes.append([Int(proxy.size.width), Int(proxy.size.height)])
                        ZStack { Color.gray.frame(width: proxy.size.width - 10, height: 10) }.frame(height: proxy.size.height)
                    }.frame(height: 24)
                }
            }
        }
    }
}

private struct Line: View {
    var body: some View { Divider().frame(height: 21) }
}

private struct StatefulLine: View {
    @SwiftOpenUI.State private var height = 21.0
    var body: some View { if height > 0 { Divider().frame(height: height) } }
}

private struct StatefulField: View {
    @SwiftOpenUI.State private var text = "x"
    var body: some View { TextField("", text: $text) }
}
