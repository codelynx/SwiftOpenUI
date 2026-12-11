import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIOffsetAnimTest".utf16) + [0]

private func testContext() -> RenderContext {
    if testWindow == nil {
        testHInstance = GetModuleHandleW(nil)!
        var wc = WNDCLASSEXW()
        wc.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
        wc.lpfnWndProc = DefWindowProcW
        wc.hInstance = testHInstance
        testClassName.withUnsafeBufferPointer { ptr in
            wc.lpszClassName = ptr.baseAddress!
            RegisterClassExW(&wc)
        }
        testWindow = testClassName.withUnsafeBufferPointer { ptr in
            CreateWindowExW(0, ptr.baseAddress!, nil, DWORD(WS_OVERLAPPEDWINDOW),
                            0, 0, 600, 400, nil, nil, testHInstance, nil)
        }
        SetWindowSubclass(testWindow, offsetAnimTestProc, 111, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let offsetAnimTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
    if uMsg == WM_SWIFTUI_REBUILD {
        let ptr = UnsafeMutableRawPointer(bitPattern: Int(lParam))!
        Unmanaged<Win32ViewHost>.fromOpaque(ptr).takeRetainedValue().rebuild()
        return 0
    }
    if uMsg == WM_SWIFTUI_INVOKE {
        dispatchInvoke(lParam: lParam)
        return 0
    }
    return DefSubclassProc(hwnd, uMsg, wParam, lParam)
}

private func pump(timeoutMs: DWORD = 30) {
    let start = GetTickCount()
    var msg = MSG()
    repeat {
        while PeekMessageW(&msg, nil, 0, 0, UINT(PM_REMOVE)) {
            TranslateMessage(&msg)
            DispatchMessageW(&msg)
        }
        Sleep(1)
    } while (GetTickCount() - start) < timeoutMs
}

private func descendants(of hwnd: HWND) -> [HWND] {
    var result: [HWND] = []
    var child = GetWindow(hwnd, UINT(GW_CHILD))
    while let c = child {
        result.append(c)
        result += descendants(of: c)
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
    return result
}

private func className(of hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 64)
    guard GetClassNameW(hwnd, &buffer, Int32(buffer.count)) > 0 else { return "" }
    return String(decodingCString: buffer, as: UTF16.self)
}

/// How far the offset content is drawn right of its slot, in pixels.
private func drawnOffset() throws -> Int32 {
    let placeholder = try XCTUnwrap(descendants(of: testWindow).first { className(of: $0) == "SwiftUILiftPlaceholder" })
    let layer = try XCTUnwrap(win32LiftedLayer(placeholder: placeholder))
    var slot = RECT(), drawn = RECT()
    GetWindowRect(placeholder, &slot)
    GetWindowRect(layer.lifted, &drawn)
    return drawn.left - slot.left
}

private final class Probe { var moved: Binding<Bool>? }

private struct Sliding: View {
    let probe: Probe
    let animated: Bool
    @State var moved = false
    var body: some View {
        let _ = { probe.moved = $moved }()
        if animated {
            Text("Slide").offset(x: moved ? 60 : 0, y: 0).animation(.linear(duration: 0.4), value: moved)
        } else {
            Text("Slide").offset(x: moved ? 60 : 0, y: 0)
        }
    }
}

private final class FadeProbe {
    var faded: Binding<Bool>?
    var other: Binding<Int>?
}

private struct Fading: View {
    let probe: FadeProbe
    @State var faded = false
    @State var other = 0
    var body: some View {
        let _ = { probe.faded = $faded; probe.other = $other }()
        VStack {
            Text("Fade").opacity(faded ? 0.2 : 1).animation(.linear(duration: 0.4), value: faded)
            Text("count \(other)")
        }
    }
}

private func fadeSurface() throws -> D2DSurfaceState {
    let surface = try XCTUnwrap(descendants(of: testWindow).first { className(of: $0) == "SwiftUID2DSurface" })
    return try XCTUnwrap(win32D2DSurfaceState(surface))
}

private final class ChainProbe { var on: Binding<Bool>? }

/// ParityAnimation's withAnimation row: an opacity inside a scale.
private struct Chained: View {
    let probe: ChainProbe
    @State var on = false
    var body: some View {
        let _ = { probe.on = $on }()
        Text("Animated").opacity(on ? 0.3 : 1).scaleEffect(on ? 0.8 : 1)
    }
}

private final class TurnProbe { var on: Binding<Bool>? }

/// ParityAnimation-style rows whose rotation or blur radius changes.
private struct Turning: View {
    let probe: TurnProbe
    @State var on = false
    var body: some View {
        let _ = { probe.on = $on }()
        VStack {
            Text("Turn").rotationEffect(.degrees(on ? 90 : 0))
            Text("Soft").blur(radius: on ? 4 : 0)
        }
    }
}

private func surfaces() -> [D2DSurfaceState] {
    descendants(of: testWindow).filter { className(of: $0) == "SwiftUID2DSurface" }.compactMap(win32D2DSurfaceState)
}

private final class NestedProbe { var on: Binding<Bool>? }

/// ParityAnimation's withAnimation row as it is: an offset over a scale
/// over an opacity, so a lifted layer moves with another lifted from inside it.
private struct Nested: View {
    let probe: NestedProbe
    @State var on = false
    var body: some View {
        let _ = { probe.on = $on }()
        Text("Animated").opacity(on ? 0.3 : 1).scaleEffect(on ? 0.8 : 1).offset(x: on ? 30 : 0, y: 0)
    }
}

/// Moves of a window that also changed its place among its siblings.
private var raisingMoves = 0
private let watchRaisesProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
    if uMsg == UINT(WM_WINDOWPOSCHANGING), let pos = UnsafePointer<WINDOWPOS>(bitPattern: Int(lParam)),
       pos.pointee.flags & UINT(SWP_NOMOVE) == 0, pos.pointee.flags & UINT(SWP_NOZORDER) == 0 {
        raisingMoves += 1
    }
    return DefSubclassProc(hwnd, uMsg, wParam, lParam)
}

// `.offset` on Win32 animates a change made under an animation: the lifted
// window moves from the old offset to the new one; the slot stays put.
final class Win32OffsetAnimationTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        // A withAnimation token no surface took mustn't animate the next test.
        _ = consumePendingAnimation()
        super.tearDown()
    }

    func testAnimationModifierSlidesTheContent() throws {
        let probe = Probe()
        _ = try XCTUnwrap(winRenderView(Sliding(probe: probe, animated: true), in: testContext()))
        XCTAssertEqual(try drawnOffset(), 0)
        try XCTUnwrap(probe.moved).wrappedValue = true
        pump(timeoutMs: 120)
        let midway = try drawnOffset()
        XCTAssertGreaterThan(midway, 0, "on its way")
        XCTAssertLessThan(midway, px(60, for: testWindow), "not there yet")
        pump(timeoutMs: 500)
        XCTAssertEqual(try drawnOffset(), px(60, for: testWindow), "arrived")
    }

    func testWithAnimationSlidesTheContent() throws {
        let probe = Probe()
        _ = try XCTUnwrap(winRenderView(Sliding(probe: probe, animated: false), in: testContext()))
        let binding = try XCTUnwrap(probe.moved)
        withAnimation(.linear(duration: 0.4)) { binding.wrappedValue = true }
        pump(timeoutMs: 120)
        let midway = try drawnOffset()
        XCTAssertGreaterThan(midway, 0)
        XCTAssertLessThan(midway, px(60, for: testWindow))
        pump(timeoutMs: 500)
        XCTAssertEqual(try drawnOffset(), px(60, for: testWindow))
    }

    /// A Direct2D effect animates from the value it had in the last pass,
    /// and only when that changed: an unrelated rebuild doesn't replay it.
    func testOpacityAnimatesFromItsLastValueOnlyWhenItChanges() throws {
        let probe = FadeProbe()
        _ = try XCTUnwrap(winRenderView(Fading(probe: probe), in: testContext()))
        XCTAssertEqual(try fadeSurface().currentOpacity, 1, "appears without animating")
        try XCTUnwrap(probe.other).wrappedValue = 1
        pump()
        XCTAssertEqual(try fadeSurface().currentOpacity, 1, "an unrelated change doesn't re-fade it")
        try XCTUnwrap(probe.faded).wrappedValue = true
        pump()
        let fading = try fadeSurface()
        XCTAssertEqual(fading.startOpacity, 1, "from the last value")
        XCTAssertEqual(fading.targetOpacity, 0.2, accuracy: 0.001)
        XCTAssertGreaterThan(fading.currentOpacity, 0.2, "on its way")
        fading.startAnimation()  // what its first paint does; the test window isn't shown
        pump(timeoutMs: 600)
        XCTAssertEqual(try fadeSurface().currentOpacity, 0.2, accuracy: 0.001, "arrived")
    }

    /// `.opacity` and `.scaleEffect` stacked on each other fold into one
    /// surface that animates both, not just the outer one.
    func testAStackedOpacityAndScaleAnimateTogether() throws {
        let probe = ChainProbe()
        _ = try XCTUnwrap(winRenderView(Chained(probe: probe), in: testContext()))
        let binding = try XCTUnwrap(probe.on)
        withAnimation(.linear(duration: 0.4)) { binding.wrappedValue = true }
        pump()
        let surfaces = descendants(of: testWindow).filter { className(of: $0) == "SwiftUID2DSurface" }
        XCTAssertEqual(surfaces.count, 1, "one surface for the chain")
        let state = try XCTUnwrap(surfaces.first.flatMap(win32D2DSurfaceState))
        XCTAssertEqual(state.startOpacity, 1)
        XCTAssertEqual(state.targetOpacity, 0.3, accuracy: 0.001, "the inner opacity animates")
        XCTAssertEqual(state.startScale, 1)
        XCTAssertEqual(state.targetScale, 0.8, accuracy: 0.001)
    }

    /// A scale under an opacity still draws past its slot.
    func testAScaleInsideAnOpacityIsNotClipped() throws {
        let slot = try XCTUnwrap(winRenderView(Text("Big").scaleEffect(1.5).opacity(0.5), in: testContext()))
        let layer = try XCTUnwrap(win32LiftedLayer(placeholder: slot), "lifted for the scale")
        let state = try XCTUnwrap(layer.content.flatMap(win32D2DSurfaceState))
        XCTAssertEqual(state.targetOpacity, 0.5, accuracy: 0.001)
        XCTAssertEqual(state.targetScale, 1.5, accuracy: 0.001)
        var s = RECT(), d = RECT()
        GetWindowRect(slot, &s)
        // What draws: the see-through halo with layered child windows.
        GetWindowRect(try layer.halo.map(\.hwnd) ?? XCTUnwrap(layer.content), &d)
        XCTAssertGreaterThan(d.right - d.left, (s.right - s.left) * 7 / 5, "room for the scaled width")
    }

    /// A rotation animates from the angle it had in the last pass, with
    /// room for the content's diagonal on the way; a blur radius animates
    /// too, in both directions.
    func testRotationAndBlurAnimateFromTheirLastValues() throws {
        let probe = TurnProbe()
        _ = try XCTUnwrap(winRenderView(Turning(probe: probe), in: testContext()))
        XCTAssertTrue(surfaces().isEmpty, "no turn and no blur: plain text")
        let binding = try XCTUnwrap(probe.on)
        withAnimation(.linear(duration: 0.4)) { binding.wrappedValue = true }
        pump()
        let turning = try XCTUnwrap(surfaces().first { $0.target.angle != 0 })
        XCTAssertEqual(turning.start.angle, 0, "from the last angle")
        XCTAssertEqual(turning.target.angle, 90)
        XCTAssertLessThan(turning.current.angle, 90, "not turned all the way yet")
        let blurring = try XCTUnwrap(surfaces().first { $0.target.blur != 0 })
        XCTAssertEqual(blurring.start.blur, 0)
        XCTAssertEqual(blurring.target.blur, 4)

        // Room for the diagonal: wider and taller than the text's slot.
        let placeholder = try XCTUnwrap(descendants(of: testWindow).first {
            className(of: $0) == "SwiftUILiftPlaceholder" && win32LiftedLayer(placeholder: $0)
                .flatMap { $0.content }.flatMap(win32D2DSurfaceState)?.target.angle == 90
        })
        let layer = try XCTUnwrap(win32LiftedLayer(placeholder: placeholder))
        var slot = RECT(), drawn = RECT()
        GetWindowRect(placeholder, &slot)
        GetWindowRect(layer.halo?.hwnd ?? layer.lifted, &drawn)
        let diagonal = Double((slot.right - slot.left) * (slot.right - slot.left)
                              + (slot.bottom - slot.top) * (slot.bottom - slot.top)).squareRoot()
        XCTAssertGreaterThanOrEqual(Double(drawn.right - drawn.left), diagonal - 2)
        XCTAssertGreaterThanOrEqual(Double(drawn.bottom - drawn.top), diagonal - 2)

        turning.startAnimation()  // what their first paint does; the test window isn't shown
        blurring.startAnimation()
        pump(timeoutMs: 200)
        XCTAssertGreaterThan(turning.current.angle, 0, "on its way")
        XCTAssertLessThan(turning.current.angle, 90)
        pump(timeoutMs: 500)
        XCTAssertEqual(turning.current.angle, 90, "arrived")
        XCTAssertEqual(blurring.current.blur, 4)

        withAnimation(.linear(duration: 0.4)) { binding.wrappedValue = false }
        pump()
        let sharpening = try XCTUnwrap(surfaces().first { $0.start.blur == 4 }, "a blur going to 0 still draws")
        XCTAssertEqual(sharpening.target.blur, 0)
        let unturning = try XCTUnwrap(surfaces().first { $0.start.angle == 90 }, "turns back")
        XCTAssertEqual(unturning.target.angle, 0)
    }

    /// Without an animation a changed angle or radius is drawn at once.
    func testRotationWithoutAnAnimationJumps() throws {
        let probe = TurnProbe()
        _ = try XCTUnwrap(winRenderView(Turning(probe: probe), in: testContext()))
        try XCTUnwrap(probe.on).wrappedValue = true
        pump()
        let turned = try XCTUnwrap(surfaces().first { $0.target.angle != 0 })
        XCTAssertEqual(turned.current.angle, 90)
        XCTAssertEqual(turned.animationProgress, 1, "nothing to animate")
    }

    /// A rotation folds with an opacity inside it into one surface.
    func testARotationFoldsWithAnOpacity() throws {
        _ = try XCTUnwrap(winRenderView(Text("Both").opacity(0.5).rotationEffect(.degrees(30)), in: testContext()))
        XCTAssertEqual(surfaces().count, 1, "one surface for the chain")
        let state = try XCTUnwrap(surfaces().first)
        XCTAssertEqual(state.target.angle, 30)
        XCTAssertEqual(state.target.opacity, 0.5, accuracy: 0.001)
    }

    /// An animated offset moves its lifted window without raising it over
    /// a layer lifted from inside it (the scaled, faded content): for a
    /// moment that covers the content, and a frame shows without it.
    func testAnAnimatedOffsetStaysBelowTheLayerLiftedFromInsideIt() throws {
        let probe = NestedProbe()
        _ = try XCTUnwrap(winRenderView(Nested(probe: probe), in: testContext()))
        let binding = try XCTUnwrap(probe.on)
        withAnimation(.linear(duration: 0.3)) { binding.wrappedValue = true }
        pump()
        let lifted = descendants(of: testWindow).filter { className(of: $0) == "SwiftUILifted" }
        XCTAssertEqual(lifted.count, 2, "the offset's layer and the scale's")
        let outer = try XCTUnwrap(lifted.first { win32LiftedLayer(lifted: $0)?.geometry.outset == 0
            && win32LiftedLayer(lifted: $0).flatMap { $0.content }.map(className(of:)) == "SwiftUILiftPlaceholder" })
        let inner = try XCTUnwrap(lifted.first { $0 != outer })
        raisingMoves = 0
        SetWindowSubclass(outer, watchRaisesProc, 0x5741, 0)
        defer { RemoveWindowSubclass(outer, watchRaisesProc, 0x5741) }
        pump(timeoutMs: 400)
        XCTAssertEqual(raisingMoves, 0, "the animation moves it in place")
        var above = GetWindow(outer, UINT(GW_HWNDPREV))
        var innerIsAbove = false
        while let w = above { if w == inner { innerIsAbove = true }; above = GetWindow(w, UINT(GW_HWNDPREV)) }
        XCTAssertTrue(innerIsAbove, "the content's layer stays on top")
    }

    /// A fade and scale start with the offset beside them in one
    /// withAnimation, at the rebuild, not at their first paint after it:
    /// the hidden test window never paints, and they still run.
    func testAFadeStartsWithTheOffsetBesideIt() throws {
        let probe = NestedProbe()
        _ = try XCTUnwrap(winRenderView(Nested(probe: probe), in: testContext()))
        let binding = try XCTUnwrap(probe.on)
        withAnimation(.linear(duration: 0.4)) { binding.wrappedValue = true }
        pump(timeoutMs: 150)
        let surface = try XCTUnwrap(descendants(of: testWindow).first { className(of: $0) == "SwiftUID2DSurface" })
        let state = try XCTUnwrap(win32D2DSurfaceState(surface))
        XCTAssertNotEqual(state.animationStartTime, 0, "the clock started without a paint")
        XCTAssertLessThan(state.current.opacity, 0.95, "fading already")
        XCTAssertGreaterThan(state.current.opacity, 0.3, "not there yet")
        XCTAssertLessThan(state.current.scale, 0.99, "and shrinking")
        let placeholder = try XCTUnwrap(descendants(of: testWindow).first {
            className(of: $0) == "SwiftUILiftPlaceholder" && win32LiftedLayer(placeholder: $0)?.geometry.outset == 0
                && win32LiftedLayer(placeholder: $0).flatMap { $0.content }.map(className(of:)) == "SwiftUILiftPlaceholder" })
        let dx = try XCTUnwrap(win32LiftedLayer(placeholder: placeholder)).geometry.dx
        XCTAssertGreaterThan(dx, 3, "moving")
        XCTAssertLessThan(dx, 27)
        pump(timeoutMs: 400)
        XCTAssertEqual(state.current.opacity, 0.3, accuracy: 0.001, "arrived")
    }

    func testWithoutAnAnimationItJumps() throws {
        let probe = Probe()
        _ = try XCTUnwrap(winRenderView(Sliding(probe: probe, animated: false), in: testContext()))
        try XCTUnwrap(probe.moved).wrappedValue = true
        pump()
        XCTAssertEqual(try drawnOffset(), px(60, for: testWindow))
    }
}
