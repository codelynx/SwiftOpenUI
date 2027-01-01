import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// Two effects of one kind on a view both apply, as measured in SwiftUI
// (#655): opacities multiply, scales multiply, angles add, two blurs are
// one of radius √(a² + b²), both shadows and both borders are drawn, the
// inner background covers the outer, and two corner radii both clip.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUILayeredTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, layeredTestProc, 112, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let layeredTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

/// The window's layered alpha (0...255), or nil if it isn't layered.
private func layeredAlpha(_ hwnd: HWND) -> Int? {
    guard win32_GetWindowLongPtrW(hwnd, GWL_EXSTYLE) & LONG_PTR(WS_EX_LAYERED) != 0 else { return nil }
    var alpha: BYTE = 0, flags: DWORD = 0
    guard GetLayeredWindowAttributes(hwnd, nil, &alpha, &flags) else { return nil }
    return Int(alpha)
}



/// Every window under the test window, with the Direct2D surfaces' and the
/// native effects' values.
private func surfaces() -> [D2DSurfaceState] { descendants(of: testWindow).compactMap { win32D2DSurfaceState($0) } }
private func nativeEffects() -> [Win32NativeEffect] { descendants(of: testWindow).compactMap { win32NativeEffect($0) } }

private func regionContains(_ hwnd: HWND, _ x: Int32, _ y: Int32) -> Bool? {
    guard let rgn = CreateRectRgn(0, 0, 0, 0) else { return nil }
    defer { DeleteObject(rgn) }
    guard GetWindowRgn(hwnd, rgn) != 0 else { return nil }
    return PtInRegion(rgn, x, y)
}

private func size(_ h: HWND) -> (Int32, Int32) { var r = RECT(); GetWindowRect(h, &r); return (r.right - r.left, r.bottom - r.top) }

final class Win32TwoEffectsTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    @discardableResult
    private func show(_ view: some View) throws -> HWND {
        let root = try XCTUnwrap(winRenderView(VStack { view; Spacer() }, in: testContext()))
        SetWindowPos(root, nil, 0, 0, 300, 300, UINT(SWP_NOZORDER))
        pump()
        return root
    }

    private func clear() {
        while let child = GetWindow(testWindow, UINT(GW_CHILD)) { DestroyWindow(child) }
        pump()
    }

    private let text = Text("Hello").foregroundColor(.red)

    /// Opacities multiply, on one view and with a VStack between (each
    /// layered window at half, one inside the other).
    func testTwoOpacities() throws {
        try show(text.opacity(0.5).opacity(0.5))
        XCTAssertEqual(surfaces().first?.target.opacity, 0.25)
        clear()
        try show(VStack { Button("Go") {} .opacity(0.5) }.opacity(0.5))
        let alphas = descendants(of: testWindow).compactMap { layeredAlpha($0) }
        XCTAssertEqual(alphas.sorted(), [128, 128], "two layered windows, one inside the other")
    }

    /// On one view scales multiply and angles add.
    func testTwoScalesAndTwoAngles() throws {
        try show(text.scaleEffect(2).scaleEffect(1.5))
        XCTAssertEqual(surfaces().first?.target.scale, 3)
        clear()
        try show(text.rotationEffect(.degrees(10)).rotationEffect(.degrees(20)))
        XCTAssertEqual(surfaces().first?.target.angle, 30)
    }

    /// Two blurs are one of radius √(a² + b²), drawn once: an outer one
    /// drawn from a snapshot of the inner one's layer showed nothing of it.
    func testTwoBlurs() throws {
        for (name, view) in [("one view", AnyView(text.blur(radius: 3).blur(radius: 4))),
                             ("native", AnyView(Button("Go") {}.blur(radius: 3).blur(radius: 4)))] {
            try show(view)
            let blurs = surfaces().map(\.target.blur) + nativeEffects().map(\.target.blur)
            XCTAssertEqual(blurs, [5], name)
            clear()
        }
    }

    /// Both shadows are drawn: two halos.
    func testTwoShadows() throws {
        try show(text.shadow(radius: 2).shadow(radius: 4))
        let halos = descendants(of: testWindow).compactMap { win32LiftedLayer(placeholder: $0) }.filter { $0.halo != nil }
        XCTAssertEqual(halos.count, 2)
    }

    /// Two borders: the outer is laid out around the inner, each its own
    /// container that draws its border (layout only: no pixels are read).
    func testTwoBordersAreNested() throws {
        let one = size(try show(Color.red.frame(width: 40, height: 40).border(Color.blue, width: 2)).firstChild)
        clear()
        let two = size(try show(Color.red.frame(width: 40, height: 40).border(Color.blue, width: 2).border(Color.green, width: 4)).firstChild)
        let four = px(4, for: testWindow)
        XCTAssertEqual(two.0, one.0 + 2 * four)
        XCTAssertEqual(two.1, one.1 + 2 * four)
    }

    /// Two backgrounds: the inner's container is as large as the outer's,
    /// and drawn over it; with padding between, the outer is larger (layout
    /// only: no pixels are read).
    func testTwoBackgroundsAreNested() throws {
        let inner = size(try show(Color.clear.frame(width: 40, height: 40).background(Color.red)).firstChild)
        clear()
        let both = size(try show(Color.clear.frame(width: 40, height: 40).background(Color.red).background(Color.blue)).firstChild)
        XCTAssertEqual(both.0, inner.0)
        XCTAssertEqual(both.1, inner.1)
        clear()
        let padded = size(try show(Color.clear.frame(width: 40, height: 40).background(Color.red).padding(5).background(Color.blue)).firstChild)
        XCTAssertEqual(padded.0, inner.0 + 2 * px(5, for: testWindow))
    }

    /// .cornerRadius(20).cornerRadius(5): both clip, so it looks like the
    /// 20, on one view and with a VStack between.
    func testTwoCornerRadii() throws {
        let c = Color.red.frame(width: 40, height: 40).background(Color.blue)
        for (name, view) in [("one view", AnyView(c.cornerRadius(20).cornerRadius(5))),
                             ("VStack between", AnyView(VStack { c.cornerRadius(20) }.cornerRadius(5)))] {
            try show(view)
            // Inside the 5's corner, outside the 20's, at any scale.
            let p = px(3, for: testWindow)
            let clipped = descendants(of: testWindow).filter { regionContains($0, p, p) != nil }
            XCTAssertFalse(clipped.isEmpty, name)
            XCTAssertTrue(clipped.contains { regionContains($0, p, p) == false }, "\(name): the 20 doesn't clip")
            XCTAssertTrue(clipped.allSatisfy { regionContains($0, 20, 20) == true }, "\(name): the middle is clipped")
            clear()
        }
    }

    /// With a view between, an effect over another one's lifted layer sees
    /// nothing of it (its snapshot holds none of the content): only the
    /// inner one is drawn. Not part of #655; recorded so a fix shows.
    func testAnEffectOverAnotherLayerIsOnlyPartlyDrawn() throws {
        try show(VStack { text.scaleEffect(2) }.scaleEffect(1.5))
        let outer = try XCTUnwrap(nativeEffects().first, "the outer scale")
        XCTAssertFalse(outer.lastPushed.isEmpty, "no snapshot was drawn")
        let red = outer.lastPushed.filter { $0 >> 24 > 200 && ($0 >> 16) & 0xFF > 200 && ($0 >> 8) & 0xFF < 80 }.count
        XCTAssertEqual(red, 0, "the outer scale now draws the inner content: update #655's report and this test")
    }
}

private extension HWND {
    /// The view's window in `show`'s VStack.
    var firstChild: HWND { GetWindow(self, UINT(GW_CHILD)) ?? self }
}
