import XCTest
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// A `.lineLimit` around a button doesn't change its one-line title, and of
/// two limits on a text the inner one holds, as in SwiftUI (#638). Real
/// windows, 200 points wide.
final class GTK4LineLimitTests: XCTestCase {
    private typealias Widget = UnsafeMutablePointer<GtkWidget>
    private static let long = "The quick brown fox jumps over the lazy dog, then turns around and jumps back over it again, and again."
    private var windows: [UnsafeMutablePointer<GtkWindow>] = []
    private var stacks: [Widget] = []

    override func setUpWithError() throws {
        try XCTSkipUnless(gtk_is_initialized() != 0 || gtk_init_check() != 0, "GTK not available")
    }

    override func tearDown() {
        windows.reversed().forEach { gtk_window_destroy($0) }
        windows = []
        stacks.forEach { g_object_unref(gpointer($0)) }
        stacks = []
        settleWindows(atLeast: 0.01)
    }

    /// A control with a long title, by what can be set in its title.
    private typealias Control = (name: String, make: ((Text) -> AnyView) -> AnyView)
    private static let viewTitled: [Control] = [
        ("Button", { limit in AnyView(Button {} label: { HStack { Text("a"); limit(Text(long)) } }) }),
        ("NavigationLink", { limit in
            AnyView(NavigationLink(destination: { Text("page") }, label: { HStack { Text("a"); limit(Text(long)) } }))
        }),
    ]
    private static let stringTitled: [Control] = [
        ("Button with a string", { _ in AnyView(Button(long) {}) }),
        ("NavigationLink with a string", { _ in AnyView(NavigationLink(long) { Text("page") }) }),
    ]
    private static let asItIs: (Text) -> AnyView = { AnyView($0) }
    private static let drawn: [ButtonStyleType] = [.automatic, .bordered, .borderedProminent]
    private static let bare: [ButtonStyleType] = [.plain, .borderless]

    func testALimitAroundAButton() throws {
        for (name, make) in Self.viewTitled + Self.stringTitled {
            let button = make(Self.asItIs)
            for style in Self.drawn {
                for (place, view) in [
                    ("none", button), ("2 on it", AnyView(button.lineLimit(2))), ("nil on it", AnyView(button.lineLimit(nil))),
                    ("1 on it", AnyView(button.lineLimit(1))),
                    ("2 around", AnyView(VStack { button }.lineLimit(2))), ("nil around", AnyView(VStack { button }.lineLimit(nil)))] {
                    let window = show(NavigationStack { VStack { view }.buttonStyle(style) })
                    XCTAssertEqual(try lines(in: window), 1, "\(name), \(style), \(place)")
                    tearDown()
                }
            }
        }
    }

    func testALimitInTheTitle() throws {
        for (name, make) in Self.viewTitled {
            for style in Self.drawn + Self.bare {
                for around in [nil, 1, 5] as [Int?] {
                    let button = make { AnyView($0.lineLimit(2)) }
                    let window = show(NavigationStack {
                        VStack { if let around { button.lineLimit(around) } else { button } }.buttonStyle(style)
                    })
                    XCTAssertEqual(try lines(in: window), 2, "\(name), \(style), \(String(describing: around)) around")
                    tearDown()
                }
            }
        }
        let title = HStack { Text("a"); Text(Self.long) }.lineLimit(2)
        for style in Self.drawn {
            for button in [AnyView(Button {} label: { title }), AnyView(NavigationLink(destination: { Text("page") }, label: { title }))] {
                let window = show(NavigationStack { VStack { button }.lineLimit(4).buttonStyle(style) })
                XCTAssertEqual(try lines(in: window), 2, "on the HStack, \(style)")
                tearDown()
            }
        }
    }

    /// The limit in the title changes, or goes away.
    func testALimitInTheTitleChanges() throws {
        for (name, make) in Self.viewTitled {
            let window = show(Changing { n in
                NavigationStack {
                    VStack { make { n == 0 ? AnyView($0) : AnyView($0.lineLimit(n)) } }.lineLimit(4).buttonStyle(.bordered)
                }
            })
            for (n, expected) in [(0, 1), (2, 2), (3, 3), (1, 1), (2, 2), (0, 1)] {
                step?.wrappedValue = n
                settleWindows(atLeast: 0.1)
                XCTAssertEqual(try lines(in: window), expected, "\(name) \(n)")
            }
            tearDown()
        }
    }

    /// A link's title wraps in a List's row, and takes the limit around it.
    func testALinkInAList() throws {
        for (name, make) in Self.viewTitled + Self.stringTitled where name.hasPrefix("NavigationLink") {
            for limit in [1, 2] {
                let window = show(NavigationStack { List { make(Self.asItIs).lineLimit(limit) } })
                XCTAssertEqual(try lines(in: window), limit, name)
                tearDown()
            }
        }
    }

    /// In a title bar a button's title is whole. A limit of 1 lets it be cut,
    /// any other changes nothing.
    func testTitleBars() throws {
        func label(_ limit: Int??) throws -> OpaquePointer {
            let button = Button(Self.long) {}
            let stack = widgetFromOpaque(gtkRenderView(NavigationStack {
                Text("page").toolbar { ToolbarItem { if let limit { button.lineLimit(limit) } else { button } } }
            }))
            g_object_ref_sink(gpointer(stack)); stacks.append(stack)
            let object = UnsafeMutableRawPointer(stack).assumingMemoryBound(to: GObject.self)
            let bar = try XCTUnwrap(g_object_get_data(object, "gtk-swift-window-titlebar"))
            return OpaquePointer(try XCTUnwrap(find("The", in: bar.assumingMemoryBound(to: GtkWidget.self))))
        }
        for (limit, ellipsize) in [(nil, PANGO_ELLIPSIZE_NONE), (.some(1), PANGO_ELLIPSIZE_END),
                                   (.some(2), PANGO_ELLIPSIZE_NONE), (.some(nil), PANGO_ELLIPSIZE_NONE)] as [(Int??, PangoEllipsizeMode)] {
            let title = try label(limit)
            XCTAssertEqual(gtk_label_get_wrap(title), 0, "\(String(describing: limit))")
            XCTAssertEqual(gtk_label_get_ellipsize(title), ellipsize, "\(String(describing: limit))")
        }
    }

    /// A title that wraps takes the limit around its button.
    func testBareButtons() throws {
        for (name, make) in Self.viewTitled + Self.stringTitled {
            let button = make(Self.asItIs)
            for style in Self.bare {
                for (limit, expected) in [(1, 1...1), (2, 2...2), (nil, 3...9)] as [(Int?, ClosedRange<Int>)] {
                    for view in [AnyView(button.lineLimit(limit)), AnyView(VStack { button }.lineLimit(limit))] {
                        let window = show(NavigationStack { VStack { view }.buttonStyle(style) })
                        let count = try lines(in: window)
                        XCTAssertTrue(expected.contains(count), "\(name), \(style), \(String(describing: limit)): \(count)")
                        tearDown()
                    }
                }
            }
        }
    }

    func testTheInnerLimitHolds() throws {
        let text = Text(Self.long)
        for (name, view, expected) in [
            ("1 in 3", AnyView(VStack { text.lineLimit(1) }.lineLimit(3)), 1...1),
            ("3 in 1", AnyView(VStack { text.lineLimit(3) }.lineLimit(1)), 3...3),
            ("2 in nil", AnyView(VStack { text.lineLimit(2) }.lineLimit(nil)), 2...2),
            ("nil in 1", AnyView(VStack { text.lineLimit(nil) }.lineLimit(1)), 4...9),
            ("1 in 3, directly", AnyView(text.lineLimit(1).lineLimit(3)), 1...1),
            ("2 in 1 in 3", AnyView(VStack { VStack { text.lineLimit(2) }.lineLimit(1) }.lineLimit(3)), 2...2),
            ("2 in a frame in 3", AnyView(text.lineLimit(2).frame(width: 150, height: 200).lineLimit(3)), 2...2),
            ("3 in a low frame", AnyView(text.lineLimit(3).frame(width: 150, height: 40).lineLimit(5)), 2...2),
            ("truncated 1 in 3", AnyView(VStack { text.lineLimit(1).truncationMode(.middle) }.lineLimit(3)), 1...1),
        ] as [(String, AnyView, ClosedRange<Int>)] {
            let count = try lines(in: show(view))
            XCTAssertTrue(expected.contains(count), "\(name): \(count)")
            tearDown()
        }
        // A limit reaches the texts beside one that has its own.
        let window = show(VStack { text.lineLimit(1); Text("The second " + Self.long) }.lineLimit(2))
        XCTAssertEqual(try lines(in: window), 1)
        XCTAssertEqual(try lines(in: window, "The second"), 2)
    }

    /// The limit and the style change while the view is shown.
    func testARebuild() throws {
        for (name, make) in Self.viewTitled + Self.stringTitled {
            let button = make(Self.asItIs)
            let window = show(Changing { n in
                NavigationStack {
                    VStack { button }.lineLimit([2, 3, 2, 1, nil, 2][n]).buttonStyle(n == 2 || n == 3 ? .plain : .bordered)
                }
            })
            for (n, expected) in [(0, 1), (1, 1), (2, 2), (3, 1), (4, 1), (5, 1), (2, 2), (0, 1)] {
                step?.wrappedValue = n
                settleWindows(atLeast: 0.1)
                XCTAssertEqual(try lines(in: window), expected, "\(name) \(n)")
            }
            tearDown()
        }
    }

    // MARK: - Helpers

    private func show(_ view: some View) -> UnsafeMutablePointer<GtkWindow> {
        let window = UnsafeMutableRawPointer(gtk_window_new()!).assumingMemoryBound(to: GtkWindow.self)
        windows.append(window)
        gtk_window_set_child(window, gtkRootContentContainer(widgetFromOpaque(gtkRenderView(view))))
        gtk_window_set_default_size(window, 200, 400)
        gtk_window_present(window)
        settleWindows(atLeast: 0.05)
        return window
    }

    /// The first label with a text that starts with `start`.
    private func find(_ start: String, in widget: Widget) -> Widget? {
        if gtk_swift_is_label(widget) != 0 {
            return String(cString: gtk_label_get_text(OpaquePointer(widget))).hasPrefix(start) ? widget : nil
        }
        var child = gtk_widget_get_first_child(widget)
        while let current = child {
            if let found = find(start, in: current) { return found }
            child = gtk_widget_get_next_sibling(current)
        }
        return nil
    }

    /// The number of lines of the first text that starts with `start`. It
    /// must fit in the window, and have room for its lines.
    private func lines(in window: UnsafeMutablePointer<GtkWindow>, _ start: String = "The", line: UInt = #line) throws -> Int {
        let root = try XCTUnwrap(gtk_window_get_child(window))
        let label = try XCTUnwrap(find(start, in: root), line: line)
        let layout = try XCTUnwrap(gtk_label_get_layout(OpaquePointer(label)))
        var height: gint = 0
        pango_layout_get_pixel_size(layout, nil, &height)
        XCTAssertGreaterThanOrEqual(gtk_widget_get_height(label), height, "cut off", line: line)
        XCTAssertLessThanOrEqual(gtk_widget_get_width(root), 200, "wider than the window", line: line)
        return Int(pango_layout_get_line_count(layout))
    }
}

nonisolated(unsafe) private var step: Binding<Int>?

private struct Changing<Content: View>: View {
    @State private var n = 0
    @ViewBuilder let content: (Int) -> Content
    var body: some View {
        let _ = (step = $n)
        content(n)
    }
}
