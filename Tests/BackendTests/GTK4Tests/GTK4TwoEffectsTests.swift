import XCTest
import Foundation
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// Two visual effects of one kind on a view both apply, as in SwiftUI (#645).
/// A view with both must look like one drawn another way. Real mapped windows.
final class GTK4TwoEffectsTests: XCTestCase {
    private typealias Widget = UnsafeMutablePointer<GtkWidget>
    private var windows: [UnsafeMutablePointer<GtkWindow>] = []
    private var stalled = false

    override func setUpWithError() throws {
        try XCTSkipIf(gtk_is_initialized() == 0 && gtk_init_check() == 0, "GTK could not initialize in this environment.")
    }

    override func tearDown() {
        windows.reversed().forEach { gtk_window_destroy($0) }
        windows = []
        settleWindows(atLeast: 0.01)
    }

    /// A red 60 x 40 view.
    private static var base: some View { Text("text").frame(width: 60, height: 40).background(Color.red) }

    private func assertSame(_ view: some View, _ expected: some View, unlike others: [AnyView], _ name: String,
                            line: UInt = #line) throws {
        let picture = try look(view)
        XCTAssertEqual(picture, try look(expected), name, line: line)
        for (n, other) in others.enumerated() { XCTAssertNotEqual(picture, try look(other), "\(name): like other \(n)", line: line) }
    }

    func testOpacity() throws {
        let base = Self.base
        let others = [AnyView(base.opacity(0.5)), AnyView(base.opacity(0.6))]
        try assertSame(base.opacity(0.5).opacity(0.6), base.opacity(0.3), unlike: others, "directly")
        try assertSame(Group { base.opacity(0.5) }.opacity(0.6), base.opacity(0.3), unlike: others, "in a Group")
        try assertSame(base.opacity(0.5).opacity(1), base.opacity(0.5), unlike: [AnyView(base)], "1 outside")
        try assertSame(base.opacity(0).opacity(0.5), base.opacity(0), unlike: [AnyView(base)], "0 inside")
        try assertSame(base.hidden().opacity(0.5), base.hidden(), unlike: [AnyView(base)], "hidden")
    }

    func testTransforms() throws {
        let base = Self.base
        try assertSame(base.offset(x: 5).offset(x: 9), base.offset(x: 14), unlike: [AnyView(base.offset(x: 9))], "offsets")
        try assertSame(base.offset(x: 5).offset(y: 9), base.offset(x: 5, y: 9), unlike: [AnyView(base.offset(y: 9))], "x and y")
        try assertSame(base.offset(x: 5).offset(x: -5), base, unlike: [AnyView(base.offset(x: 5))], "back again")
        try assertSame(base.rotationEffect(20).rotationEffect(70), base.rotationEffect(90), unlike: [AnyView(base.rotationEffect(70))], "rotations")
        try assertSame(base.scaleEffect(2).scaleEffect(0.75), base.scaleEffect(1.5), unlike: [AnyView(base.scaleEffect(0.75))], "scales")
        try assertSame(base.scaleEffect(2).scaleEffect(0.5), base, unlike: [AnyView(base.scaleEffect(2))], "scaled back")
        try assertSame(base.offset(x: 5).opacity(0.5).offset(x: 9), base.offset(x: 14).opacity(0.5), unlike: [], "opacity between")
    }

    /// Each applies to the result of those further in, around the middle of the
    /// view's own place (#672).
    func testTransformOrder() throws {
        let base = Self.base
        try assertSame(base.offset(x: 5).scaleEffect(2).offset(x: 9), base.scaleEffect(2).offset(x: 19),
                       unlike: [AnyView(base.scaleEffect(2).offset(x: 14))], "a scale doubles an offset in it")
        try assertSame(base.offset(x: 20).rotationEffect(90), base.rotationEffect(90).offset(y: 20),
                       unlike: [AnyView(base.rotationEffect(90).offset(x: 20))], "a rotation turns an offset in it")
        try assertSame(base.offset(x: 20).rotationEffect(90).offset(x: 9).rotationEffect(-90), base.offset(x: 20, y: -9),
                       unlike: [AnyView(base.offset(x: 29))], "turned back")
        // Part of a pixel counts.
        try assertSame(base.offset(x: 0.5).scaleEffect(2).offset(x: 0.5).scaleEffect(2), base.scaleEffect(4).offset(x: 3),
                       unlike: [AnyView(base.scaleEffect(4))], "halves")
        // A scale of one direction, in and around a quarter turn.
        try assertSame(base.rotationEffect(90).scaleEffect(x: 2, y: 1), base.scaleEffect(x: 1, y: 2).rotationEffect(90),
                       unlike: [AnyView(base.scaleEffect(x: 2, y: 1).rotationEffect(90))], "a scale of the turned view")
        // As when each has a widget of its own.
        try assertSame(base.offset(x: 10, y: 5).scaleEffect(2).rotationEffect(90).offset(x: 9).scaleEffect(0.5),
                       VStack { VStack { VStack { VStack { base.offset(x: 10, y: 5) }.scaleEffect(2) }.rotationEffect(90) }.offset(x: 9) }.scaleEffect(0.5),
                       unlike: [], "a stack between each")
    }

    func testTransformOrderInARebuild() throws {
        let view = { (x: Double, scale: Double, angle: Double) in
            Self.base.offset(x: x).scaleEffect(scale).rotationEffect(angle).offset(x: 9)
        }
        let states = [(5.0, 2.0, 90.0), (20, 2, 90), (20, 1, 90), (20, 1, 0), (0, 2, 0), (5, 2, 90)]
        let expected = try states.map { try look(view($0.0, $0.1, $0.2)) }
        for n in 1..<states.count { XCTAssertNotEqual(expected[n], expected[n - 1], "\(n)") }
        show(Changing { view(states[$0].0, states[$0].1, states[$0].2) })
        for (n, expected) in expected.enumerated() {
            number?.wrappedValue = n
            settleWindows(atLeast: 0.05)
            XCTAssertEqual(try picture(), expected, "\(n)")
        }
    }

    func testShadows() throws {
        let base = Self.base
        let inner = Color.blue, outer = Color.green
        // Hard shadows on both sides, so each is a strip of its color.
        let picture = try look(base.shadow(color: inner, radius: 0, x: 10, y: 0).shadow(color: outer, radius: 0, x: -10, y: 0))
        XCTAssertGreaterThan(count(inner, in: picture), 300)
        XCTAssertGreaterThan(count(outer, in: picture), 300)
        XCTAssertGreaterThan(count(.red, in: picture), 1500)
        // The inner one is on top.
        let same = try look(base.shadow(color: inner, radius: 0, x: 10, y: 0).shadow(color: outer, radius: 0, x: 10, y: 0))
        XCTAssertEqual(count(outer, in: same), 0)
        XCTAssertGreaterThan(count(inner, in: same), 300)
    }

    func testBlurs() throws {
        let base = Self.base
        let both = try look(base.blur(radius: 3).blur(radius: 4))
        for other in [AnyView(base), AnyView(base.blur(radius: 3)), AnyView(base.blur(radius: 4))] {
            XCTAssertNotEqual(both, try look(other))
        }
        // Blurs of 3 and 4 make one of 5: 3² + 4² = 5².
        func difference(_ radius: Double) throws -> Int {
            zip(both, try look(base.blur(radius: radius))).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
        }
        XCTAssertLessThan(try difference(5), try difference(4) / 2)
        try assertSame(base.blur(radius: 3).blur(radius: 0), base.blur(radius: 3), unlike: [AnyView(base)], "0 outside")
    }

    func testBorders() throws {
        let base = Self.base
        let wide = base.border(.blue, width: 6), thin = base.border(.green, width: 2)
        let picture = try look(base.border(.blue, width: 6).border(.green, width: 2))
        // As large as the wide one alone, whose outer 2 are green: 72 x 52 in all.
        XCTAssertEqual(count(.green, in: picture), 72 * 52 - 68 * 48)
        XCTAssertEqual(count(.blue, in: picture), 68 * 48 - 60 * 40)
        XCTAssertEqual(count(.blue, in: try look(wide)), 72 * 52 - 60 * 40)
        try assertSame(base.border(.green, width: 2).border(.blue, width: 6), wide, unlike: [AnyView(thin)], "a wider one covers")
        try assertSame(base.border(.blue, width: 2).border(.green, width: 2), thin, unlike: [], "one as wide covers")
        try assertSame(base.border(.blue, width: 6).border(.green, width: 2).border(.blue, width: 8), base.border(.blue, width: 8),
                       unlike: [], "a third one covers both")
        let apart = try look(base.border(.blue, width: 2).padding(4).border(.green, width: 2))
        XCTAssertEqual(count(.blue, in: apart), 64 * 44 - 60 * 40)
        XCTAssertEqual(count(.green, in: apart), 76 * 56 - 72 * 52)
    }

    func testBackgrounds() throws {
        let text = Text("text").frame(width: 60, height: 40)
        let red = text.background(Color.red), blue = text.background(Color.blue)
        try assertSame(red.background(Color.blue), red, unlike: [AnyView(blue)], "directly")
        try assertSame(Group { red }.background(Color.blue), red, unlike: [AnyView(blue)], "in a Group")
        try assertSame(red.bold().background(Color.blue), red.bold(), unlike: [], "with a weight between")
        try assertSame(text.background(Rectangle().fill(.red)).background(Color.blue), red, unlike: [AnyView(blue)], "a shape")
        try assertSame(red.background(Color.blue).cornerRadius(15), red.cornerRadius(15), unlike: [AnyView(red)], "then a radius")
        for (name, view) in [
            ("padding", AnyView(red.padding(5).background(Color.blue))),
            ("corner radius", AnyView(red.cornerRadius(15).background(Color.blue))),
            ("rounded shape", AnyView(text.background(RoundedRectangle(cornerRadius: 15).fill(.red)).background(Color.blue))),
            ("offset", AnyView(red.offset(x: 9).background(Color.blue))),
            ("scale", AnyView(red.scaleEffect(0.8).background(Color.blue))),
        ] {
            let picture = try look(view)
            XCTAssertGreaterThan(count(.red, in: picture), 900, name)
            XCTAssertGreaterThan(count(.blue, in: picture), 50, name)
        }
        // Half red over blue, without a box and in one.
        let half = Color(red: 1, green: 0, blue: 0, opacity: 0.5)
        for view in [AnyView(text.background(half).background(Color.blue)),
                     AnyView(text.background(Color.red).opacity(0.5).background(Color.blue))] {
            let picture = try look(view)
            XCTAssertEqual(count(.red, in: picture) + count(.blue, in: picture), 0)
            XCTAssertGreaterThan(count(Color(red: 0.5, green: 0, blue: 0.5), in: picture), 1500)
        }
    }

    func testCornerRadii() throws {
        let base = Self.base
        let (large, small) = (base.cornerRadius(20), base.cornerRadius(5))
        try assertSame(base.cornerRadius(20).cornerRadius(5), large, unlike: [AnyView(small)], "the small one outside")
        try assertSame(base.cornerRadius(5).cornerRadius(20), large, unlike: [AnyView(small)], "the large one outside")
        // The corners of a background further out.
        let picture = try look(base.cornerRadius(5).background(Color.blue).cornerRadius(20))
        XCTAssertEqual(count(.red, in: picture), count(.red, in: try look(large)))
        XCTAssertEqual(count(.blue, in: picture), 0)
    }

    /// The box for a second background is as large as the button in it.
    func testAButton() throws {
        let button = Button("text") {}.buttonStyle(.bordered)
        let plain = try look(button.background(Color.blue).cornerRadius(0))
        let both = try look(button.background(Color.green).cornerRadius(12).background(Color.blue))
        XCTAssertGreaterThan(count(.blue, in: both), 0)
        XCTAssertLessThan(count(.blue, in: both), 400)
        XCTAssertNotEqual(both, plain)
        try assertSame(button.opacity(0.5).opacity(0.6), button.opacity(0.3), unlike: [AnyView(button.opacity(0.6))], "opacity")
    }

    /// Each pair is the same with a stack between, as two widgets draw it.
    func testAStackBetween() throws {
        let base = Self.base
        // GTK rounds each opacity to 8 bits, so a shade can differ by a little.
        let one = try look(base.opacity(0.5).offset(x: 5).opacity(0.6).offset(x: 9))
        let two = try look(VStack { base.opacity(0.5).offset(x: 5) }.opacity(0.6).offset(x: 9))
        XCTAssertLessThanOrEqual(zip(one, two).map { abs(Int($0) - Int($1)) }.max() ?? 255, 3, "opacity and offset")
        try assertSame(base.cornerRadius(20).cornerRadius(5), VStack { base.cornerRadius(20) }.cornerRadius(5), unlike: [], "corner radius")
        try assertSame(base.background(Color.blue), VStack { base }.background(Color.blue), unlike: [], "background")
        try assertSame(base.cornerRadius(20).background(Color.blue), VStack { base.cornerRadius(20) }.background(Color.blue),
                       unlike: [], "background behind a radius")
    }

    /// Either one changes, or goes away.
    func testARebuild() throws {
        let base = Self.base
        let views: [(String, (Bool, Bool) -> AnyView)] = [
            ("opacity", { AnyView(base.opacity($0 ? 0.5 : 0.8).opacity($1 ? 0.6 : 0.9)) }),
            ("offset", { AnyView(base.offset(x: $0 ? 5 : 20).offset(x: $1 ? 9 : 0)) }),
            ("shadow", { AnyView(base.shadow(color: .blue, radius: 0, x: $0 ? 5 : 20).shadow(color: .green, radius: 0, x: $1 ? -9 : -20)) }),
            ("border", { AnyView(base.border(.blue, width: $0 ? 6 : 8).border(.green, width: $1 ? 2 : 4)) }),
            ("background", { AnyView(base.cornerRadius($0 ? 5 : 15).background($1 ? Color.blue : Color.green)) }),
            ("rotation", { AnyView(base.rotationEffect($0 ? 10 : 30).rotationEffect($1 ? 20 : 45)) }),
            ("scale", { AnyView(base.scaleEffect($0 ? 2 : 1).scaleEffect($1 ? 0.5 : 0.8)) }),
            ("blur", { AnyView(base.blur(radius: $0 ? 2 : 0).blur(radius: $1 ? 3 : 6)) }),
            ("one goes", { a, b in
                let inner = a ? AnyView(base.opacity(0.5)) : AnyView(base)
                return b ? AnyView(inner.opacity(0.6)) : inner
            }),
        ]
        for (name, view) in views {
            let states = [(true, true), (false, true), (true, true), (true, false), (false, false), (true, true)]
            let expected = try states.map { try look(view($0, $1)) }
            for n in 1..<states.count { XCTAssertNotEqual(expected[n], expected[n - 1], "\(name), \(n): a change to see") }
            show(Changing { view(states[$0].0, states[$0].1) })
            for (n, expected) in expected.enumerated() {
                number?.wrappedValue = n
                settleWindows(atLeast: 0.05)
                XCTAssertEqual(try picture(), expected, "\(name), \(n)")
            }
            tearDown()
        }
    }

    /// One of two is animated: on the way it is between the looks before and
    /// after, and the other one stays. At the end it looks as without.
    func testAnAnimation() throws {
        // They can be off in a test process or a headless session.
        let animations = setAnimationsEnabled(true)
        defer { if let animations { _ = setAnimationsEnabled(animations) } }
        let base = Self.base
        func check(_ name: String, _ view: @escaping (Int) -> some View,
                   _ last: GTKTransform?) throws {
            let end = try look(view(1))
            let (start, between) = try steadily {
                show(Changing { view($0) })
                // Until the window is still: then nothing draws a frame by itself.
                settleWindows(atLeast: 0.3)
                let start = try picture(), before = Date()
                withAnimation(.linear(duration: 0.6)) { number?.wrappedValue = 1 }
                settleWindows(atLeast: 0.25)
                let between = try picture()
                if Date().timeIntervalSince(before) > 0.45 { stalled = true }
                return (start, between)
            }
            if name.contains("offset") {
                let columns = try [start, between, end].map { try XCTUnwrap(redColumn(in: $0)) }
                XCTAssertTrue(min(columns[0], columns[2])...max(columns[0], columns[2]) ~= columns[1], "\(name): \(columns)")
            }
            XCTAssertNotEqual(between, start, "\(name): started")
            XCTAssertNotEqual(between, end, "\(name): not at the end yet")
            settleWindows(atLeast: 0.8)
            XCTAssertEqual(try picture(), end, "\(name): at the end")
            let widget = try XCTUnwrap(hostChild())
            XCTAssertEqual(gtkTransforms(of: widget).last, last, name)
            tearDown()
        }
        try check("outer offset", { base.offset(x: 20).offset(x: $0 == 0 ? 0 : 40) }, .offset(x: 60, y: 0))
        try check("inner offset", { base.offset(x: $0 == 0 ? 0 : 40).offset(x: 20) }, .offset(x: 60, y: 0))
        try check("offset to none", { base.offset(x: $0 == 0 ? 20 : -20).offset(x: 20) }, .offset(x: 0, y: 0))
        try check("offset from none", { base.offset(x: $0 == 0 ? -20 : 20).offset(x: 20) }, .offset(x: 40, y: 0))
        try check("offset alone, to none", { base.offset(x: $0 == 0 ? 40 : 0) }, .offset(x: 0, y: 0))
        try check("offset in a second background", { base.offset(x: $0 == 0 ? 0 : 40).background(Color.blue) }, .offset(x: 40, y: 0))
        try check("scale", { base.scaleEffect($0 == 0 ? 1 : 2).scaleEffect(0.75) }, .scale(x: 1.5, y: 1.5))
        // Around and in others. The one at the end is the outermost.
        try check("offset in a scale", { base.offset(x: $0 == 0 ? 0 : 20).scaleEffect(1.5).offset(x: 9) }, .offset(x: 9, y: 0))
        try check("offset around a scale", { base.offset(x: 5).scaleEffect(1.5).offset(x: $0 == 0 ? 0 : 40) }, .offset(x: 40, y: 0))
        try check("offset under a changing scale", { base.offset(x: 20).scaleEffect($0 == 0 ? 1 : 2).offset(x: 9) }, .offset(x: 9, y: 0))
        try check("rotation around another", { base.offset(x: 20).rotationEffect($0 == 0 ? 0 : 270).scaleEffect(1).offset(x: 9) }, .offset(x: 9, y: 0))
        try check("opacity", { base.opacity($0 == 0 ? 1 : 0.4).opacity(0.5) }, nil)
        try check("rotation", { base.rotationEffect($0 == 0 ? 0 : 50).rotationEffect(40) }, .rotation(degrees: 90))
    }

    /// Another view, with an offset or without one, is in its place at once.
    func testAnotherViewDoesNotMove() throws {
        // They can be off in a test process or a headless session.
        let animations = setAnimationsEnabled(true)
        defer { if let animations { _ = setAnimationsEnabled(animations) } }
        let base = AnyView(Self.base), moved = AnyView(Self.base.offset(x: 40)), scaled = AnyView(Self.base.offset(x: 0).scaleEffect(2))
        for (from, to) in [(base, moved), (moved, base), (moved, scaled), (scaled, moved)] {
            let end = try look(to)
            show(Changing { $0 == 0 ? from : to })
            withAnimation(.linear(duration: 0.6)) { number?.wrappedValue = 1 }
            settleWindows(atLeast: 0.2)
            XCTAssertEqual(try picture(), end)
            tearDown()
        }
    }

    /// A view has its box behind a second background for any blur between them.
    func testABlurThatComesInABox() throws {
        let view = { (radius: Double) in Self.base.blur(radius: radius).background(Color.blue).opacity(0.5) }
        show(Changing { view($0 == 0 ? 0 : 3) })
        XCTAssertEqual(gtkAnimatableWidgets(of: try XCTUnwrap(hostChild())).count, 2)
        withAnimation(.linear(duration: 0.3)) { number?.wrappedValue = 1 }
        settleWindows(atLeast: 0.5)
        XCTAssertEqual(try picture(), try look(view(3)))
    }

    /// Changes that come faster than frames are followed, as from a slider.
    /// Up to an opacity of 1: below it the "gl" renderer of GTK 4.14 draws a
    /// view that moved and faded up to a pixel off, from a texture it kept.
    func testManyAnimatedChanges() throws {
        let animations = setAnimationsEnabled(true)
        defer { if let animations { _ = setAnimationsEnabled(animations) } }
        for animation in [Animation.linear(duration: 0.1), .easeInOut(duration: 0.1), .easeIn(duration: 0.1)] {
            show(Changing { Self.base.opacity(0.4 + Double($0) / 100).offset(x: Double($0)) })
            settleWindows(atLeast: 0.3)
            var last = 0.4 - 0.01
            for n in 1...60 {
                withAnimation(animation) { number?.wrappedValue = n }
                while g_main_context_pending(nil) != 0 { g_main_context_iteration(nil, 0) }
                let widget = try XCTUnwrap(hostChild())
                // Behind by what the last changes take, but never stuck.
                let opacity = gtk_widget_get_opacity(widget)
                XCTAssertGreaterThanOrEqual(opacity, last)
                last = opacity
                XCTAssertEqual(gtkTransforms(of: widget), [.offset(x: Double(n), y: 0)])
                usleep(4000)
            }
            XCTAssertGreaterThan(last, 0.6)
            settleWindows(atLeast: 0.4)
            XCTAssertEqual(try picture(), try look(Self.base.offset(x: 60)))
            tearDown()
        }
    }

    // MARK: - Fades (#673)

    /// The opacity shown, over `seconds`, with the time of its frame since
    /// `start`: a slow machine draws fewer frames, but the right ones.
    private func opacities(for seconds: Double, since start: gint64 = g_get_monotonic_time()) throws -> [(time: Double, opacity: Double)] {
        var out: [(Double, Double)] = []
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            let before = Date()
            settleWindows(atLeast: 0.01)
            if Date().timeIntervalSince(before) > 0.1 { stalled = true }
            let widget = try XCTUnwrap(hostChild())
            let frame = gdk_frame_clock_get_frame_time(gtk_widget_get_frame_clock(widget))
            out.append((Double(frame - start) / 1_000_000, gtk_widget_get_opacity(widget)))
        }
        return out
    }

    /// `sample`, again if the machine stood still meanwhile: too little of an
    /// animation is seen then.
    private func steadily<T>(_ sample: () throws -> T) rethrows -> T {
        for _ in 0..<5 {
            stalled = false
            let result = try sample()
            if !stalled { return result }
            tearDown()
        }
        return try sample()
    }

    private func change(to n: Int, _ animation: Animation?) {
        if let animation { withAnimation(animation) { number?.wrappedValue = n } } else { number?.wrappedValue = n }
    }

    /// From the old value to the new one, in the time and curve of the animation.
    func testAFade() throws {
        let animations = setAnimationsEnabled(true)
        defer { if let animations { _ = setAnimationsEnabled(animations) } }
        for (name, animation) in [("linear", Animation.linear(duration: 0.8)), ("ease in", .easeIn(duration: 0.8)), ("ease out", .easeOut(duration: 0.8))] {
            for (from, to) in [(1.0, 0.2), (0.2, 0.9)] {
                let shown = try steadily {
                    show(Changing { Self.base.opacity($0 == 0 ? from : to) })
                    settleWindows(atLeast: 0.3)
                    change(to: 1, animation)
                    return try opacities(for: 1)
                }
                for (time, opacity) in shown {
                    // The fade starts at the rebuild, a little later.
                    let values = [time - 0.1, time].map { from + (to - from) * gtkCurveValue(animation.curve, at: min(max($0 / 0.8, 0), 1)) }
                    XCTAssertTrue(values.min()! - 0.02...values.max()! + 0.02 ~= opacity, "\(name) \(from) to \(to): \(opacity) at \(time), not \(values)")
                }
                XCTAssertGreaterThan(Set(shown.map(\.opacity)).count, 3)
                XCTAssertEqual(try XCTUnwrap(shown.last).opacity, to, accuracy: 0.01)
                tearDown()
            }
        }
    }

    /// The CSS curves of the transforms, at points that are known.
    func testCurves() {
        for curve in [Animation.Curve.linear, .easeIn, .easeOut, .easeInOut, .spring] {
            XCTAssertEqual(gtkCurveValue(curve, at: 0), 0, accuracy: 0.001)
            XCTAssertEqual(gtkCurveValue(curve, at: 1), 1, accuracy: 0.001)
        }
        XCTAssertEqual(gtkCurveValue(.easeInOut, at: 0.5), 0.5, accuracy: 0.001)
        XCTAssertEqual(gtkCurveValue(.easeIn, at: 0.5), 0.3154, accuracy: 0.001)
        XCTAssertEqual(gtkCurveValue(.easeOut, at: 0.5), 0.6846, accuracy: 0.001)
    }

    func testWithoutAnAnimationItJumps() throws {
        let animations = setAnimationsEnabled(true)
        defer { if let animations { _ = setAnimationsEnabled(animations) } }
        show(Changing { Self.base.opacity([1, 0.2, 0.9][$0]) })
        change(to: 1, nil)
        for (_, opacity) in try opacities(for: 0.2) { XCTAssertEqual(opacity, 0.2, accuracy: 0.01) }
        // Also in the middle of a fade.
        change(to: 0, .linear(duration: 1))
        settleWindows(atLeast: 0.3)
        change(to: 2, nil)
        for (_, opacity) in try opacities(for: 0.2) { XCTAssertEqual(opacity, 0.9, accuracy: 0.01) }
        // And with animations turned off.
        _ = setAnimationsEnabled(false)
        change(to: 1, .linear(duration: 1))
        for (_, opacity) in try opacities(for: 0.2) { XCTAssertEqual(opacity, 0.2, accuracy: 0.01) }
    }

    /// An offset that changes too moves in the same time.
    func testAFadeWithAnOffset() throws {
        let animations = setAnimationsEnabled(true)
        defer { if let animations { _ = setAnimationsEnabled(animations) } }
        show(Changing { Self.base.opacity($0 == 0 ? 1 : 0.2).offset(x: $0 == 0 ? 0 : 80) })
        settleWindows(atLeast: 0.3)
        func x() throws -> Double {
            var origin = graphene_point_t(x: 0, y: 0), place = graphene_point_t()
            _ = gtk_widget_compute_point(try XCTUnwrap(hostChild()), widgetPointer(try XCTUnwrap(windows.last)), &origin, &place)
            return Double(place.x)
        }
        let left = try x()
        change(to: 1, .linear(duration: 0.8))
        var together = 0
        for _ in 0..<12 {
            let (_, opacity) = try XCTUnwrap(opacities(for: 0.03).last)
            let faded = (1 - opacity) / 0.8, moved = (try x() - left) / 80
            if 0.05...0.95 ~= faded, 0.05...0.95 ~= moved { together += 1 }
            XCTAssertEqual(faded, moved, accuracy: 0.2)
        }
        XCTAssertGreaterThan(together, 2)
        settleWindows(atLeast: 0.8)
        XCTAssertEqual(try x(), left + 80, accuracy: 0.01)
        XCTAssertEqual(gtk_widget_get_opacity(try XCTUnwrap(hostChild())), 0.2, accuracy: 0.01)
    }

    /// Whatever the duration, and with a curve that goes past the end.
    func testUnusualFades() throws {
        let animations = setAnimationsEnabled(true)
        defer { if let animations { _ = setAnimationsEnabled(animations) } }
        for (duration, ends) in [(0, true), (-1, true), (.nan, true), (.infinity, false), (1e300, false)] as [(Double, Bool)] {
            show(Changing { Self.base.opacity($0 == 0 ? 1 : 0.2).offset(x: 0) })
            change(to: 1, .linear(duration: duration))
            settleWindows(atLeast: 0.15)
            XCTAssertEqual(gtk_widget_get_opacity(try XCTUnwrap(hostChild())),
                           ends ? 0.2 : 1, accuracy: 0.01, "\(duration)")
            tearDown()
        }
        show(Changing { Self.base.opacity($0 == 0 ? 0.2 : 1).offset(x: 0) })
        change(to: 1, Animation(curve: .spring, duration: 0.3))
        for (_, opacity) in try opacities(for: 0.2) { XCTAssertTrue(0.2 - 0.01...1 ~= opacity) }
        settleWindows(atLeast: 0.3)
        XCTAssertEqual(try picture(), try look(Self.base))
    }

    /// A new change goes from what the older one shows at each moment, as
    /// measured in SwiftUI (#673).
    func testChangesInTheMiddleOfAFade() {
        func check(_ name: String, from old: Double, _ changes: [(at: Double, to: Double, Animation)],
                   _ expected: [(time: Double, opacity: Double?)], accuracy: Double = 0.01, line: UInt = #line) {
            for (time, opacity) in expected {
                var fades = GTKFades(), last = old
                // Shown at every change too, as in a rebuild.
                for (at, target, animation) in changes where at <= time {
                    _ = fades.opacity(at: gint64(at * 1_000_000))
                    fades.add(from: last, to: target, start: gint64(at * 1_000_000), animation: animation)
                    last = target
                }
                let shown = fades.opacity(at: gint64(time * 1_000_000))
                XCTAssertEqual(shown == nil, opacity == nil, "\(name) at \(time)", line: line)
                XCTAssertEqual(shown ?? 0, opacity ?? 0, accuracy: accuracy, "\(name) at \(time)", line: line)
            }
        }
        let linear = Animation.linear(duration: 0.8), ease = Animation.easeInOut(duration: 0.8)
        check("there and back", from: 1, [(0, 0, linear), (0.4, 1, linear)],
              [(0.2, 0.75), (0.4, 0.5), (0.5, 0.45), (0.6, 0.44), (0.78, 0.49), (0.9, 0.62), (1.2, nil)])
        check("there and back, eased", from: 1, [(0, 0, ease), (0.4, 1, ease)], [(0.6, 0.24), (1.2, nil)])
        // When the short one ends, the long one under it no longer counts.
        check("a short one in a long one", from: 0.5, [(0, 0, .linear(duration: 5)), (0.05, 0.5, .linear(duration: 0.1))],
              [(0.05, 0.495), (0.16, nil), (1, nil)])
        // The third applies to the result of the first two.
        check("three", from: 1, [(0, 0, linear), (0.4, 1, linear), (0.6, 0, linear)], [(0.6, 0.4375), (0.7, 0.3965), (1.4, nil)],
              accuracy: 0.0001)
        // A change after the end starts from there.
        check("one after another", from: 1, [(0, 0, linear), (1, 1, linear)], [(0.9, nil), (1.4, 0.5)])
    }

    func testAChangeInTheMiddleOfAFade() throws {
        let animations = setAnimationsEnabled(true)
        defer { if let animations { _ = setAnimationsEnabled(animations) } }
        let (down, back) = try steadily {
            show(Changing { Self.base.opacity($0 == 0 ? 1 : 0).offset(x: Double($0) * 20) })
            settleWindows(atLeast: 0.3)
            change(to: 1, .linear(duration: 0.8))
            let down = try opacities(for: 0.4).map(\.opacity)
            change(to: 0, .linear(duration: 0.8))
            return (down, try opacities(for: 1).map(\.opacity))
        }
        XCTAssertEqual(down, down.sorted(by: >))
        let middle = try XCTUnwrap(down.last)
        XCTAssertTrue(0.05...0.95 ~= middle, "\(middle)")
        XCTAssertEqual(try XCTUnwrap(back.first), middle, accuracy: 0.1)
        // It goes on down a little first, as the older one runs on.
        let turn = try XCTUnwrap(back.firstIndex(of: try XCTUnwrap(back.min())))
        XCTAssertEqual(Array(back[...turn]), back[...turn].sorted(by: >))
        XCTAssertEqual(Array(back[turn...]), back[turn...].sorted())
        XCTAssertEqual(try picture(), try look(Self.base.opacity(1).offset(x: 0)))
    }

    /// A rebuild for another reason doesn't end a fade, or start it again.
    func testARebuildInTheMiddleOfAFade() throws {
        let animations = setAnimationsEnabled(true)
        defer { if let animations { _ = setAnimationsEnabled(animations) } }
        show(Changing { n in Self.base.opacity(n == 0 ? 1 : 0.2).border(.blue, width: n) })
        settleWindows(atLeast: 0.3)
        let start = g_get_monotonic_time()
        change(to: 1, .linear(duration: 0.8))
        var shown = try opacities(for: 0.3, since: start)
        change(to: 2, nil)
        shown += try opacities(for: 0.2, since: start)
        change(to: 3, .linear(duration: 5))
        shown += try opacities(for: 0.5, since: start)
        for (time, opacity) in shown {
            let values = [time - 0.1, time].map { 1 - 0.8 * min(max($0 / 0.8, 0), 1) }
            XCTAssertTrue(values[1] - 0.02...values[0] + 0.02 ~= opacity, "\(opacity) at \(time), not \(values)")
        }
        XCTAssertEqual(try XCTUnwrap(shown.last).opacity, 0.2, accuracy: 0.01)
    }

    // MARK: - Helpers

    private func show(_ view: some View) {
        let window = UnsafeMutableRawPointer(gtk_window_new()!).assumingMemoryBound(to: GtkWindow.self)
        windows.append(window)
        gtk_window_set_default_size(window, 300, 200)
        setContent(gtkRootContentContainer(widgetFromOpaque(gtkRenderView(view))), of: widgetPointer(window))
        gtk_window_present(window)
        settleWindows(atLeast: 0.05)
    }

    private func look(_ view: some View) throws -> [UInt8] {
        show(Changing { _ in view })
        defer { tearDown() }
        return try picture()
    }

    private func picture() throws -> [UInt8] {
        try pixels(try XCTUnwrap(gtk_window_get_child(try XCTUnwrap(windows.last)))).bytes
    }

    /// The widget the host's body made: the first one down with an effect set.
    private func hostChild() -> Widget? {
        func find(_ widget: Widget) -> Widget? {
            if gtk_widget_get_opacity(widget) < 1 || !gtkTransforms(of: widget).isEmpty { return widget }
            var child = gtk_widget_get_first_child(widget)
            while let current = child {
                if let found = find(current) { return found }
                child = gtk_widget_get_next_sibling(current)
            }
            return nil
        }
        return windows.last.flatMap { gtk_window_get_child($0) }.flatMap { find($0) }
    }

    /// The leftmost column with red in it.
    private func redColumn(in picture: [UInt8]) throws -> Int? {
        let width = try pixels(try XCTUnwrap(gtk_window_get_child(try XCTUnwrap(windows.last)))).width
        return stride(from: 0, to: picture.count, by: 4)
            .filter { picture[$0 + 2] > 250 && picture[$0] < 5 && picture[$0 + 1] < 5 }.map { $0 / 4 % width }.min()
    }

    /// The pixels in `color`, give or take rounding.
    private func count(_ color: Color, in picture: [UInt8]) -> Int {
        let wanted = [color.blue, color.green, color.red].map { Int($0 * 255) }
        return stride(from: 0, to: picture.count, by: 4).reduce(0) { sum, i in
            sum + ((0..<3).allSatisfy { abs(Int(picture[i + $0]) - wanted[$0]) <= 3 } ? 1 : 0)
        }
    }

    /// What `widget` draws, as red, green, blue and alpha, premultiplied; with
    /// `margin` points around it.
    private func pixels(_ widget: Widget, margin: Int = 0) throws -> (width: Int, height: Int, bytes: [UInt8]) {
        let width = Int(gtk_widget_get_width(widget)) + 2 * margin, height = Int(gtk_widget_get_height(widget)) + 2 * margin
        let paintable = try XCTUnwrap(gtk_widget_paintable_new(widget)), snapshot = try XCTUnwrap(gtk_snapshot_new())
        defer { g_object_unref(gpointer(paintable)) }
        gdk_paintable_snapshot(paintable, snapshot, Double(width - 2 * margin), Double(height - 2 * margin))
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        guard let node = gtk_snapshot_free_to_node(snapshot) else { return (width, height, bytes) }
        defer { gsk_render_node_unref(node) }
        let renderer = try XCTUnwrap(gtk_native_get_renderer(try XCTUnwrap(gtk_widget_get_native(widget))))
        var area = graphene_rect_t()
        graphene_rect_init(&area, Float(-margin), Float(-margin), Float(width), Float(height))
        let texture = try XCTUnwrap(gsk_renderer_render_texture(renderer, node, &area))
        defer { g_object_unref(gpointer(texture)) }
        // BGRA, premultiplied.
        bytes.withUnsafeMutableBufferPointer { gdk_texture_download(texture, $0.baseAddress, gsize(width * 4)) }
        return (width, height, bytes)
    }
}

nonisolated(unsafe) private var number: Binding<Int>?

private struct Changing<Content: View>: View {
    @State private var n = 0
    @ViewBuilder let content: (Int) -> Content
    var body: some View {
        let _ = number = $n
        content(n)
    }
}

/// Set gtk-enable-animations; returns the previous value, or nil without GTK.
private func setAnimationsEnabled(_ enabled: Bool) -> Bool? {
    guard gtk_is_initialized() != 0, let settings = gtk_settings_get_default() else { return nil }
    let object = UnsafeMutableRawPointer(settings).assumingMemoryBound(to: GObject.self)
    var value = GValue()
    g_value_init(&value, GType(5 << 2)) // G_TYPE_BOOLEAN
    defer { g_value_unset(&value) }
    g_object_get_property(object, "gtk-enable-animations", &value)
    let previous = g_value_get_boolean(&value) != 0
    g_value_set_boolean(&value, enabled ? 1 : 0)
    g_object_set_property(object, "gtk-enable-animations", &value)
    return previous
}
