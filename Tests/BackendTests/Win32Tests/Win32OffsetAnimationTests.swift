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

// `.offset` on Win32 animates a change made under an animation: the lifted
// window moves from the old offset to the new one; the slot stays put.
final class Win32OffsetAnimationTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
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
        GetWindowRect(try XCTUnwrap(layer.content), &d)
        XCTAssertGreaterThan(d.right - d.left, (s.right - s.left) * 7 / 5, "room for the scaled width")
    }

    func testWithoutAnAnimationItJumps() throws {
        let probe = Probe()
        _ = try XCTUnwrap(winRenderView(Sliding(probe: probe, animated: false), in: testContext()))
        try XCTUnwrap(probe.moved).wrappedValue = true
        pump()
        XCTAssertEqual(try drawnOffset(), px(60, for: testWindow))
    }
}
