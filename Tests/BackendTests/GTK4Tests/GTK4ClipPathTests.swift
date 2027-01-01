import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// `.clipShape` with a custom shape clips to the shape's outline, as in
/// SwiftUI (#706). By the pixels of real mapped windows.
final class GTK4ClipPathTests: XCTestCase {
    private typealias Widget = UnsafeMutablePointer<GtkWidget>
    private var windows: [UnsafeMutablePointer<GtkWindow>] = []

    override func setUpWithError() throws {
        try XCTSkipIf(gtk_is_initialized() == 0 && gtk_init_check() == 0, "GTK could not initialize in this environment.")
        try XCTSkipIf(gtk_get_minor_version() < 14, "needs GTK 4.14")
    }

    override func tearDown() {
        windows.forEach { gtk_window_destroy($0) }
        windows = []
        settleWindows(atLeast: 0.01)
    }

    // MARK: - Outlines

    /// A red view of 100 x 80, clipped.
    private func clipped(_ path: @escaping (CGRect) -> Path) throws -> Picture {
        try draw(Color.red.frame(width: 100, height: 80).clipShape(Custom(draw: path)))
    }

    func testACurve() throws {
        let picture = try clipped { _ in
            var path = Path()
            path.move(to: CGPoint(x: 0, y: 80))
            path.addCurve(to: CGPoint(x: 100, y: 80), control1: CGPoint(x: 0, y: -20), control2: CGPoint(x: 100, y: -20))
            return path
        }
        // Its top is at y = 5, in the middle.
        XCTAssertEqual(picture.shown([(50, 10), (50, 75), (10, 60), (90, 60)]), [true, true, true, true])
        XCTAssertEqual(picture.shown([(50, 2), (5, 10), (95, 10), (1, 40)]), [false, false, false, false])
    }

    func testTwoOverlappingSubpathsShowTheirUnion() throws {
        let picture = try clipped { _ in
            var path = Path(ellipseIn: CGRect(x: 0, y: 10, width: 60, height: 60))
            path.addEllipse(in: CGRect(x: 40, y: 10, width: 60, height: 60))
            return path
        }
        XCTAssertEqual(picture.shown([(10, 40), (50, 40), (90, 40)]), [true, true, true])
        XCTAssertEqual(picture.shown([(50, 15), (50, 65), (2, 12), (98, 68)]), [false, false, false, false])
    }

    func testARingHasAHole() throws {
        for clockwise in [false, true] {
            let picture = try clipped { _ in
                var path = Path()
                path.addArc(center: CGPoint(x: 50, y: 40), radius: 40, startAngle: 0, endAngle: 2 * .pi, clockwise: clockwise)
                path.closeSubpath()
                path.move(to: CGPoint(x: 70, y: 40))
                path.addArc(center: CGPoint(x: 50, y: 40), radius: 20, startAngle: 0, endAngle: -2 * .pi, clockwise: !clockwise)
                path.closeSubpath()
                return path
            }
            XCTAssertEqual(picture.shown([(50, 10), (20, 40), (80, 40), (50, 70)]), [true, true, true, true], "\(clockwise)")
            XCTAssertEqual(picture.shown([(50, 40), (60, 50), (15, 5), (98, 40)]), [false, false, false, false], "\(clockwise)")
        }
    }

    func testAnOpenPathCountsAsClosed() throws {
        let picture = try clipped { _ in
            var path = Path()
            path.move(to: CGPoint(x: 0, y: 0))
            path.addLine(to: CGPoint(x: 100, y: 0))
            path.addLine(to: CGPoint(x: 0, y: 80))
            return path
        }
        XCTAssertEqual(picture.shown([(5, 5), (40, 40), (5, 70)]), [true, true, true])
        XCTAssertEqual(picture.shown([(95, 20), (60, 40), (20, 75)]), [false, false, false])
    }

    func testWithoutAnAreaNothingShows() throws {
        XCTAssertEqual(try clipped { Path($0) }.area, 8000, "a path that shows everything")
        XCTAssertEqual(try clipped { _ in Path() }.area, 0, "empty")
        XCTAssertEqual(try clipped { _ in
            var path = Path()
            path.move(to: CGPoint(x: 10, y: 10))
            path.addLine(to: CGPoint(x: 90, y: 70))
            return path
        }.area, 0, "a line")
        XCTAssertEqual(try clipped { _ in
            var path = Path()
            path.addLine(to: CGPoint(x: 90, y: 10))
            path.addLine(to: CGPoint(x: 90, y: 70))
            path.addLine(to: CGPoint(x: 10, y: 70))
            return path
        }.area, 0, "lines without a point to start from")
    }

    func testALineAfterAnEllipseStartsAtItsRightmostPoint() throws {
        let picture = try clipped { _ in
            var path = Path(ellipseIn: CGRect(x: 0, y: 30, width: 20, height: 20))
            path.addLine(to: CGPoint(x: 90, y: 5))
            path.addLine(to: CGPoint(x: 90, y: 75))
            return path
        }
        XCTAssertEqual(picture.shown([(10, 40), (30, 40), (85, 12), (85, 68)]), [true, true, true, true])
        XCTAssertEqual(picture.shown([(30, 30), (30, 50), (95, 40)]), [false, false, false])
    }

    func testAHugePathShowsEverything() throws {
        let huge = CGFloat.greatestFiniteMagnitude
        XCTAssertEqual(try clipped { _ in Path(CGRect(x: 0, y: 0, width: huge, height: huge)) }.area, 8000)
        // Without a GPU, GTK draws with Cairo.
        show(Color.red.frame(width: 100, height: 80).clipShape(Custom { _ in Path(CGRect(x: 0, y: 0, width: huge, height: huge)) }))
        XCTAssertEqual(try picture(withCairo: true).area, 8000, "with Cairo")
        XCTAssertEqual(try clipped { _ in Path(CGRect(x: 0, y: 20, width: huge, height: huge)) }.area, 6000)
    }

    /// The same path code: a view clipped to a shape looks like the shape.
    func testAClippedColorLooksLikeTheFilledShape() throws {
        let shape = Custom { rect in
            var path = Path()
            path.addArc(center: CGPoint(x: 30, y: 40), radius: 25, startAngle: 0.5, endAngle: 4, clockwise: false)
            path.addCurve(to: CGPoint(x: 95, y: 70), control1: CGPoint(x: 60, y: 0), control2: CGPoint(x: 90, y: 20))
            path.addEllipse(in: CGRect(x: 55, y: 5, width: 40, height: 20))
            return path
        }
        let clip = try draw(Color.red.frame(width: 100, height: 80).clipShape(shape))
        let fill = try draw(shape.fill(Color.red).frame(width: 100, height: 80))
        XCTAssertGreaterThan(fill.area, 2000)
        // GTK 4.14's older GL renderer squeezes a path by part of a pixel, which
        // shows at the edges. The others draw the same pixels.
        XCTAssertLessThan(clip.differences(from: fill), 200)
        XCTAssertEqual(Double(clip.area), Double(fill.area), accuracy: Double(fill.area) * 0.03)
    }

    /// The rules for a path are those of a fill and a stroke too.
    func testAStrokeFollowsTheSameRules() throws {
        let style = StrokeStyle(lineWidth: 4)
        let lines = Custom { _ in
            var path = Path()
            path.addLine(to: CGPoint(x: 90, y: 10))
            path.addLine(to: CGPoint(x: 90, y: 70))
            return path
        }
        XCTAssertEqual(try draw(lines.stroke(Color.red, style: style).frame(width: 100, height: 80)).area, 0)
        let ellipses = Custom { _ in
            var path = Path(ellipseIn: CGRect(x: 5, y: 25, width: 30, height: 30))
            path.addEllipse(in: CGRect(x: 65, y: 25, width: 30, height: 30))
            return path
        }
        let picture = try draw(ellipses.stroke(Color.red, style: style).frame(width: 100, height: 80))
        XCTAssertEqual(picture.shown([(34, 40), (65, 40), (20, 25), (80, 54)]), [true, true, true, true])
        XCTAssertEqual(picture.shown([(50, 40), (20, 40), (80, 40)]), [false, false, false], "a line between them")
    }

    /// The rect of a shape is at (0, 0), however wide the line is (#715).
    func testAStrokeIsWhereItsShapeIs() throws {
        var rects: Set<String> = []
        let shape = Custom { rect in
            rects.insert("\(rect.minX) \(rect.minY) \(rect.width) \(rect.height)")
            return Path(CGRect(x: 0, y: 0, width: rect.width, height: rect.height))
        }
        for width in [1.0, 4, 12] {
            let style = StrokeStyle(lineWidth: width)
            let custom = try draw(shape.stroke(Color.red, style: style).frame(width: 100, height: 80))
            let builtIn = try draw(Rectangle().stroke(Color.red, style: style).frame(width: 100, height: 80))
            XCTAssertTrue(custom.bytes == builtIn.bytes, "\(width)")
            XCTAssertTrue(builtIn.bytes.contains { $0 != 0 }, "\(width)")
            guard width > 1 else { continue }
            // Half of the line is outside the view.
            XCTAssertEqual(builtIn.box?.width, 100 + Int(width), "\(width)")
            XCTAssertEqual(builtIn.box?.height, 80 + Int(width), "\(width)")
            let half = Int(width) / 2
            XCTAssertEqual(builtIn.shown([(-half, 40), (half - 1, 40), (100 - half, 40), (99 + half, 40), (50, -half), (50, 79 + half)]),
                           [true, true, true, true, true, true], "\(width)")
            XCTAssertEqual(builtIn.shown([(-half - 1, 40), (half, 40), (99 - half, 40), (100 + half, 40), (50, -half - 1), (50, 80 + half)]),
                           [false, false, false, false, false, false], "\(width)")
        }
        XCTAssertEqual(rects, ["0.0 0.0 100.0 80.0"])
        // Inside the view, as before.
        let border = try draw(Rectangle().strokeBorder(Color.red, lineWidth: 4).frame(width: 100, height: 80))
        XCTAssertEqual(border.box?.width, 100)
        XCTAssertEqual(border.box?.height, 80)
        XCTAssertEqual(border.shown([(3, 40), (4, 40), (96, 40), (95, 40)]), [true, false, true, false])
    }

    // MARK: - Size

    /// Only the path clips, not the view's bounds as well.
    func testAPathLargerThanItsViewShowsWhatReachesPastIt() throws {
        let view = Color.blue.frame(width: 50, height: 50).overlay { Color.red.frame(width: 90, height: 90) }
        let grown = try draw(view.clipShape(Custom { Path($0.insetBy(dx: -10, dy: -10)) }))
        XCTAssertEqual(grown.box?.width, 70)
        XCTAssertEqual(grown.box?.height, 70)
        XCTAssertEqual(grown.area, 4900)
        XCTAssertEqual(try draw(view.clipShape(Rectangle())).area, 2500)
        let rounded = try draw(view.clipShape(Custom { Path($0.insetBy(dx: -10, dy: -10)) }).cornerRadius(20))
        XCTAssertEqual(rounded.box?.width, 50, "a corner radius clips to the view")
        XCTAssertLessThan(rounded.area, 2300)
    }

    func testThePathFollowsTheSize() throws {
        let triangle = Custom { rect in
            var path = Path()
            path.move(to: CGPoint(x: 0, y: 0))
            path.addLine(to: CGPoint(x: rect.width, y: 0))
            path.addLine(to: CGPoint(x: 0, y: rect.height))
            return path
        }
        show(Color.red.clipShape(triangle))
        let small = try picture()
        XCTAssertEqual(Double(small.area), Double(small.width * small.height) / 2, accuracy: 400)
        let box = try XCTUnwrap(find("SwiftOpenUIClipBox", in: try content()))

        gtk_window_set_default_size(try XCTUnwrap(windows.last), 500, 300)
        settleWindows(atLeast: 0.1)
        let large = try picture()
        XCTAssertGreaterThan(large.width, small.width)
        XCTAssertEqual(Double(large.area), Double(large.width * large.height) / 2, accuracy: 600)
        XCTAssertEqual(try XCTUnwrap(find("SwiftOpenUIClipBox", in: try content())), box, "the same widget")
    }

    func testThePathFollowsTheStateOfItsView() throws {
        show(Changing())
        XCTAssertEqual(try picture().box?.width, 20)
        try XCTUnwrap(width).wrappedValue = 70
        settleWindows(atLeast: 0.1)
        XCTAssertEqual(try picture().box?.width, 70)
    }

    func testTheShapeGoesWithItsWidget() throws {
        final class Token {}
        weak var token: Token?
        try ({
            let held = Token()
            token = held
            show(Color.red.clipShape(Custom { rect in withExtendedLifetime(held) { Path(rect) } }))
            XCTAssertGreaterThan(try picture().area, 0)
        })()
        XCTAssertNotNil(token)
        tearDown()
        XCTAssertNil(token)
    }

    /// A text in a frame too low for it shows the lines that fit.
    func testATextInItFitsAFrame() throws {
        let text = Text(String(repeating: "many words ", count: 30))
        var lines: [gint] = []
        for view in [AnyView(text.clipShape(Whole()).frame(width: 120, height: 40)),
                     AnyView(text.clipShape(Rectangle()).frame(width: 120, height: 40))] {
            show(view)
            lines.append(gtk_label_get_lines(OpaquePointer(try XCTUnwrap(find("GtkLabel", in: try content())))))
            tearDown()
        }
        XCTAssertEqual(lines[0], lines[1])
        XCTAssertGreaterThan(lines[0], 0)
    }

    /// As in a plain box, which it was before.
    func testItTakesTheSizeOfItsView() throws {
        let text = Text("Some words that wrap in a narrow place")
        for width in [60, 1000] {
            var sizes: [[gint]] = []
            for widget in [gtkRenderView(text.clipShape(Whole())), gtkRenderView(text.clipShape(Rectangle()))] {
                let widget = widgetFromOpaque(widget)
                g_object_ref_sink(gpointer(widget))
                defer { g_object_unref(gpointer(widget)) }
                var (a, b, c, d): (gint, gint, gint, gint) = (0, 0, 0, 0)
                gtk_swift_widget_measure(widget, GTK_ORIENTATION_HORIZONTAL, -1, &a, &b)
                gtk_swift_widget_measure(widget, GTK_ORIENTATION_VERTICAL, gint(width), &c, &d)
                sizes.append([a, b, c, d, gint(gtk_widget_get_request_mode(widget).rawValue)])
            }
            XCTAssertEqual(sizes[0], sizes[1], "\(width)")
            XCTAssertGreaterThan(sizes[0][3], 0)
        }
    }

    // MARK: - With other effects

    func testWithEffectsAroundAndInside() throws {
        let base = Color.red.frame(width: 100, height: 80)
        let left = Custom { Path(CGRect(x: 0, y: 0, width: $0.width / 2, height: $0.height)) }
        let top = Custom { Path(CGRect(x: 0, y: 0, width: $0.width, height: $0.height / 2)) }

        let both = try draw(base.clipShape(left).clipShape(top))
        XCTAssertEqual(both.area, 2000, "two clips")
        XCTAssertEqual(both.shown([(45, 35), (55, 35), (45, 45)]), [true, false, false])
        XCTAssertEqual(try draw(base.clipShape(left).clipShape(Circle())).shown([(40, 40), (60, 40), (12, 2)]),
                       [true, false, false], "a circle around")

        let turned = try draw(base.clipShape(left).rotationEffect(180))
        XCTAssertEqual(turned.area, 4000, "turned")
        XCTAssertEqual(turned.shown([(45, 40), (55, 40)]), [false, true])
        XCTAssertEqual(try draw(base.rotationEffect(90).clipShape(left)).box?.width, 40, "a turned view in it")

        let faded = try draw(base.clipShape(left).opacity(0.5))
        XCTAssertEqual(Int(faded.at(25, 40).a), 128, accuracy: 2)
        XCTAssertEqual(faded.at(75, 40).a, 0)
        XCTAssertEqual(Int(try draw(base.opacity(0.5).clipShape(left)).at(25, 40).a), 128, accuracy: 2)

        XCTAssertEqual(try draw(base.shadow(color: .black, radius: 4).clipShape(Whole())).area, 8000, "a shadow in it")
        let shadow = try draw(base.clipShape(left).shadow(color: .black, radius: 4))
        XCTAssertEqual(shadow.shown([(25, 40), (75, 40)]), [true, false], "a shadow around")
    }

    func testInAScrollViewAndInALazyRow() throws {
        let half = Custom { Path(CGRect(x: 0, y: 0, width: 50, height: $0.height)) }
        let row = Color.red.frame(width: 100, height: 40).clipShape(half)
        for (name, view) in [
            ("ScrollView", AnyView(ScrollView { VStack(spacing: 0) { ForEach(0..<100, id: \.self) { _ in row } } })),
            ("LazyVStack", AnyView(ScrollView { LazyVStack(spacing: 0) { ForEach(0..<100, id: \.self) { _ in row } } })),
            ("List", AnyView(List { ForEach(0..<100, id: \.self) { _ in row } })),
        ] {
            show(view)
            for offset in [0.0, 1230] {
                let scrolled = try XCTUnwrap(find("GtkScrolledWindow", in: try content()), name)
                let adjustment = gtk_scrolled_window_get_vadjustment(OpaquePointer(scrolled))
                gtk_adjustment_set_value(adjustment, offset)
                settleWindows(atLeast: 0.1)
                let picture = try picture()
                XCTAssertEqual(picture.box?.width, 50, "\(name) at \(offset)")
                XCTAssertGreaterThan(picture.area, 50 * 100, "\(name) at \(offset)")
            }
            tearDown()
        }
    }

    // MARK: - Clicks

    /// What reaches past the view and is clipped away takes no clicks from
    /// what is there. Inside the view it still does.
    func testAViewCutOffAtItsBoundsIsNotHitOutside() throws {
        let view = Color.blue.frame(width: 50, height: 50).overlay { Button("wide") {}.frame(width: 90, height: 90).background(Color.red) }
        /// Cairo draws it a little outside its circle.
        func circle(_ rect: CGRect) -> Path {
            var path = Path()
            path.addArc(center: CGPoint(x: rect.midX, y: rect.midY), radius: rect.width / 2, startAngle: 0.5, endAngle: 0.5 + 2 * .pi, clockwise: false)
            return path
        }
        let shapes: [(String, (CGRect) -> Path, Bool)] = [
            ("its bounds", { Path($0) }, false), ("a circle", circle, false),
            ("larger", { Path($0.insetBy(dx: -30, dy: -30)) }, true),
        ]
        for (name, shape, isHit) in shapes {
            show(view.clipShape(Custom(draw: shape)))
            let box = try XCTUnwrap(find("SwiftOpenUIClipBox", in: try content()))
            XCTAssertEqual(gtk_widget_pick(box, 25, 25, GTK_PICK_DEFAULT) != nil, true)
            XCTAssertEqual(gtk_widget_pick(box, -15, 25, GTK_PICK_DEFAULT) != nil, isHit, name)
            tearDown()
        }
    }

    // MARK: - Helpers

    private func show(_ view: some View) {
        let window = UnsafeMutableRawPointer(gtk_window_new()!).assumingMemoryBound(to: GtkWindow.self)
        windows.append(window)
        gtk_window_set_default_size(window, 300, 200)
        setContent(gtkRootContentContainer(widgetFromOpaque(gtkRenderView(view))), of: UnsafeMutableRawPointer(window).assumingMemoryBound(to: GtkWidget.self))
        gtk_window_present(window)
        settleWindows(atLeast: 0.05)
    }

    private func draw(_ view: some View) throws -> Picture {
        show(view)
        defer { tearDown() }
        return try picture()
    }

    private func content() throws -> Widget { try XCTUnwrap(gtk_window_get_child(try XCTUnwrap(windows.last))) }

    private func find(_ type: String, in widget: Widget) -> Widget? {
        if String(cString: g_type_name(gtk_swift_get_widget_type(widget))) == type { return widget }
        var child = gtk_widget_get_first_child(widget)
        while let current = child {
            if let found = find(type, in: current) { return found }
            child = gtk_widget_get_next_sibling(current)
        }
        return nil
    }

    private func picture(withCairo: Bool = false) throws -> Picture {
        let widget = try content()
        let width = Int(gtk_widget_get_width(widget)), height = Int(gtk_widget_get_height(widget))
        let paintable = try XCTUnwrap(gtk_widget_paintable_new(widget)), snapshot = try XCTUnwrap(gtk_snapshot_new())
        defer { g_object_unref(gpointer(paintable)) }
        gdk_paintable_snapshot(paintable, snapshot, Double(width), Double(height))
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        guard let node = gtk_snapshot_free_to_node(snapshot) else { return Picture(width: width, height: height, bytes: bytes) }
        defer { gsk_render_node_unref(node) }
        let cairo = withCairo ? gsk_cairo_renderer_new() : nil
        if let cairo { XCTAssertNotEqual(gsk_renderer_realize(cairo, nil, nil), 0) }
        defer { if let cairo { gsk_renderer_unrealize(cairo); g_object_unref(gpointer(cairo)) } }
        let renderer = try cairo ?? XCTUnwrap(gtk_native_get_renderer(try XCTUnwrap(gtk_widget_get_native(widget))))
        var area = graphene_rect_t()
        graphene_rect_init(&area, 0, 0, Float(width), Float(height))
        let texture = try XCTUnwrap(gsk_renderer_render_texture(renderer, node, &area))
        defer { g_object_unref(gpointer(texture)) }
        // BGRA, premultiplied.
        bytes.withUnsafeMutableBufferPointer { gdk_texture_download(texture, $0.baseAddress, gsize(width * 4)) }
        return Picture(width: width, height: height, bytes: bytes)
    }
}

/// What a window of 300 x 200 draws.
private struct Picture {
    let width: Int, height: Int
    let bytes: [UInt8]

    /// A pixel of a view of 100 x 80 in the middle.
    func at(_ x: Int, _ y: Int) -> (r: UInt8, a: UInt8) {
        let i = ((height - 80) / 2 + y) * width * 4 + ((width - 100) / 2 + x) * 4
        return (bytes[i + 2], bytes[i + 3])
    }

    /// Whether the red view shows at these points of it.
    func shown(_ points: [(Int, Int)]) -> [Bool] { points.map { at($0.0, $0.1).r > 200 } }

    private func isRed(_ i: Int) -> Bool { bytes[i + 2] > 200 && bytes[i + 1] < 40 && bytes[i] < 40 }

    /// How many pixels are red.
    var area: Int { stride(from: 0, to: bytes.count, by: 4).reduce(0) { $0 + (isRed($1) ? 1 : 0) } }

    /// The size of the smallest rectangle around the red pixels.
    var box: (width: Int, height: Int)? {
        let red = stride(from: 0, to: bytes.count, by: 4).filter(isRed).map { $0 / 4 }
        guard let top = red.first, let bottom = red.last else { return nil }
        let columns = red.map { $0 % width }
        return (columns.max()! - columns.min()! + 1, bottom / width - top / width + 1)
    }

    /// In how many pixels this is clearly more or less red.
    func differences(from other: Picture) -> Int {
        stride(from: 2, to: bytes.count, by: 4).filter { abs(Int(bytes[$0]) - Int(other.bytes[$0])) > 48 }.count
    }
}

private struct Custom: Shape {
    typealias Body = Never
    let draw: (CGRect) -> Path
    func path(in rect: CGRect) -> Path { draw(rect) }
    var body: Never { fatalError("drawn by its modifier") }
}

private struct Whole: Shape {
    typealias Body = Never
    func path(in rect: CGRect) -> Path { Path(rect) }
    var body: Never { fatalError("drawn by its modifier") }
}

nonisolated(unsafe) private var width: Binding<Double>?

private struct Changing: View {
    @State private var shown = 20.0
    var body: some View {
        let _ = width = $shown
        let shown = shown
        Color.red.frame(width: 100, height: 80)
            .clipShape(Custom { Path(CGRect(x: 0, y: 0, width: shown, height: $0.height)) })
    }
}
