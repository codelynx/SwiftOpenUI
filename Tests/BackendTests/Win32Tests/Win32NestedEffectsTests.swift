import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// An effect around a stack also applies to what an effect inside it draws
// (#665): the layers inside are lifted into the outer one's lifted window,
// and its snapshot prints their halos. As in SwiftUI, where a scale of 1.5
// around a scale of 2 draws at 3.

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
        SetWindowSubclass(testWindow, layeredTestProc, 162, 0)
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

/// Dispatches messages for `timeoutMs`; fails the test on a message that
/// keeps posting itself (a paint or refresh loop) instead of spinning.
private func pump(timeoutMs: DWORD = 30) {
    let start = GetTickCount()
    var msg = MSG()
    repeat {
        var seen: [String: Int] = [:], n = 0
        while PeekMessageW(&msg, nil, 0, 0, UINT(PM_REMOVE)) {
            n += 1
            seen["\(msg.hwnd.map { className(of: $0) } ?? "nil") 0x\(String(msg.message, radix: 16))", default: 0] += 1
            if n == 20000 {
                // A message that posts itself again: fail, don't hang.
                XCTFail("messages without end: " + seen.sorted { $0.value > $1.value }.prefix(4)
                    .map { "\($0.key)=\($0.value)" }.joined(separator: ", "))
                return
            }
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





/// Pixels clearly red, also where a blur has softened them.
private func reddish(_ p: [UInt32]) -> Int {
    p.filter { $0 >> 24 > 40 && Int(($0 >> 16) & 0xFF) > Int(($0 >> 8) & 0xFF) + 40 }.count
}
private func bluish(_ p: [UInt32]) -> Int {
    p.filter { $0 >> 24 > 40 && Int($0 & 0xFF) > Int(($0 >> 8) & 0xFF) + 40 && Int($0 & 0xFF) > Int(($0 >> 16) & 0xFF) + 40 }.count
}

private func screenRect(_ h: HWND) -> RECT { var r = RECT(); GetWindowRect(h, &r); return r }
private func packed(_ p: POINT) -> LPARAM { LPARAM(Int(UInt16(bitPattern: Int16(p.x))) | Int(UInt16(bitPattern: Int16(p.y))) << 16) }

private final class NestedProbe { var inner: Binding<Double>?; var tick: Binding<Int>? }

private struct ChangingInner: View {
    let probe: NestedProbe
    @State var inner = 2.0
    @State var tick = 0
    var body: some View {
        let _ = { probe.inner = $inner; probe.tick = $tick }()
        let _ = tick
        VStack { Text("Hello").foregroundColor(.red).scaleEffect(inner) }.scaleEffect(1.5)
    }
}

private struct AnimatingInner: View {
    let probe: NestedProbe
    @State var inner = 1.0
    var body: some View {
        let _ = { probe.inner = $inner }()
        VStack {
            Text("Hello").foregroundColor(.red).scaleEffect(inner).animation(.linear(duration: 0.4), value: inner)
        }.scaleEffect(1.5)
    }
}

final class Win32NestedEffectsTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    private let text = Text("Hello").foregroundColor(.red)

    private func show(_ view: some View) throws {
        let root = try XCTUnwrap(winRenderView(VStack { view; Spacer() }, in: testContext()))
        SetWindowPos(root, nil, 0, 0, 400, 400, UINT(SWP_NOZORDER))
        for _ in 0..<5 { pump() }
    }

    private func clear() {
        while let child = GetWindow(testWindow, UINT(GW_CHILD)) { DestroyWindow(child) }
        pump()
    }

    /// The outermost effect: the one whose lifted window isn't inside
    /// another's.
    private func outerEffect() throws -> Win32NativeEffect {
        try XCTUnwrap(descendants(of: testWindow).compactMap { win32NativeEffect($0) }
            .first { win32NativeEffect(GetParent($0.lifted)!) == nil && className(of: GetParent($0.lifted)!) != "SwiftUILifted" },
            "the outer effect")
    }

    /// The box around the red the outer effect drew, in pixels.
    private func redBox() throws -> (width: Int, height: Int) {
        let outer = try outerEffect()
        let (pixels, width) = try XCTUnwrap(win32LiftedLayer(lifted: outer.lifted)?.halo?.lastPushed)
        var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
        for (i, p) in pixels.enumerated() where p >> 24 > 40 && Int((p >> 16) & 0xFF) > Int((p >> 8) & 0xFF) + 40 {
            let x = i % width, y = i / width
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        }
        return maxX < 0 ? (0, 0) : (maxX - minX + 1, maxY - minY + 1)
    }

    /// The red box for `nested` is the reference's (the sum on the
    /// stack), not the outer effect's alone.
    private func compareShape(_ nested: some View, _ reference: some View, _ outerOnly: some View, _ name: String) throws {
        try show(reference); let expected = try redBox(); clear()
        try show(outerOnly); let alone = try redBox(); clear()
        try show(nested); let got = try redBox(); clear()
        XCTAssertGreaterThan(abs(expected.height - alone.height) + abs(expected.width - alone.width), 8,
                             "\(name): the reference differs from the outer effect alone")
        XCTAssertEqual(Double(got.width), Double(expected.width), accuracy: 4, "\(name): width")
        XCTAssertEqual(Double(got.height), Double(expected.height), accuracy: 4, "\(name): height")
    }

    /// Red drawn by the outer effect for `nested`, against `reference`:
    /// the same text with the two effects' sum on the stack.
    private func compare(_ nested: some View, _ reference: some View, _ name: String) throws {
        try show(reference)
        let expected = reddish(try outerEffect().lastPushed)
        clear()
        try show(nested)
        let got = reddish(try outerEffect().lastPushed)
        clear()
        XCTAssertGreaterThan(expected, 50, "\(name): the reference draws the text")
        XCTAssertGreaterThan(Double(got), Double(expected) * 0.7, "\(name): the outer effect draws the inner one's text")
        XCTAssertLessThan(Double(got), Double(expected) * 1.5, name)
    }

    /// A scale around a stack with a scale inside draws at both: the
    /// inner drawing's overflow past the stack included.
    func testAScaleAroundAScale() throws {
        try compare(VStack { text.scaleEffect(2) }.scaleEffect(1.5), VStack { text }.scaleEffect(3), "scale")
    }

    /// The angles add: the drawing's box is that of the text turned 50°.
    func testARotationAroundARotation() throws {
        try compare(VStack { text.rotationEffect(.degrees(30)) }.rotationEffect(.degrees(20)),
                    VStack { text }.rotationEffect(.degrees(50)), "rotation")
        try compareShape(VStack { text.rotationEffect(.degrees(30)) }.rotationEffect(.degrees(20)),
                         VStack { text }.rotationEffect(.degrees(50)), VStack { text }.rotationEffect(.degrees(20)), "rotation")
    }

    /// Two blurs spread as one of √(4² + 2²) ≈ 4.5.
    func testABlurAroundABlur() throws {
        try compare(VStack { text.blur(radius: 4) }.blur(radius: 2), VStack { text }.blur(radius: 4.47), "blur")
        try compareShape(VStack { text.blur(radius: 4) }.blur(radius: 2),
                         VStack { text }.blur(radius: 4.47), VStack { text }.blur(radius: 2), "blur")
    }

    /// An offset inside, past the stack's slot: drawn, and the snapshot's
    /// margin holds no see-through pixel with color in it (which a
    /// layered window would add to what is beneath).
    func testAnOffsetInside() throws {
        try show(VStack { text.offset(x: 30) }.scaleEffect(1.5))
        let pixels = try outerEffect().lastPushed
        XCTAssertGreaterThan(reddish(pixels), 50, "the offset text")
        XCTAssertEqual(pixels.filter { $0 >> 24 == 0 && $0 != 0 }.count, 0, "see-through pixels are empty")
        let (_, width) = try XCTUnwrap(win32LiftedLayer(lifted: try outerEffect().lifted)?.halo?.lastPushed)
        let redColumns = Set(pixels.indices.filter { reddish([pixels[$0]]) == 1 }.map { $0 % width })
        XCTAssertGreaterThan(redColumns.max() ?? 0, width / 2 + 30, "drawn right of the slot, scaled")
    }

    /// The outer effect's halo and the rows of red it draws, in pixels.
    private func outerHalo() throws -> (reach: Double, pixels: [UInt32], width: Int, slot: RECT) {
        let outer = try outerEffect()
        let layer = try XCTUnwrap(win32LiftedLayer(lifted: outer.lifted))
        let halo = try XCTUnwrap(layer.halo)
        var slot = RECT()
        GetWindowRect(layer.placeholder, &slot)
        return (halo.reach, halo.lastPushed.pixels, halo.lastPushed.width, slot)
    }

    /// An effect around a scroll view with effects in its rows: the layers
    /// far below the viewport don't count, so the halo is only as much
    /// larger than the view as the blur needs (3 × 4 points).
    func testAScrollViewWithEffectsInItsRows() throws {
        try show(ScrollView { VStack { ForEach(0..<300) { Text("row \($0)").rotationEffect(.degrees(5)) } } }
            .frame(height: 300).blur(radius: 4))
        let halo = try outerHalo()
        XCTAssertLessThanOrEqual(halo.reach, 3 * 4 + 1, "the blur's reach, not the rows below")
        let slotHeight = Int(halo.slot.bottom - halo.slot.top)
        XCTAssertLessThan(halo.pixels.count / max(halo.width, 1), slotHeight + 2 * Int(px(14, for: testWindow)))
    }

    /// An inner effect scrolled partly out of the viewport isn't drawn
    /// outside it.
    func testAnInnerEffectPartlyScrolledOut() throws {
        try show(ScrollView {
            VStack(spacing: 0) {
                Color.clear.frame(height: 285)
                text.scaleEffect(2)
                Color.clear.frame(height: 300)
            }
        }.frame(width: 200, height: 300).blur(radius: 1))
        let halo = try outerHalo()
        let margin = (halo.width - Int(halo.slot.right - halo.slot.left)) / 2
        let rows = Set(halo.pixels.indices.filter { reddish([halo.pixels[$0]]) == 1 }.map { $0 / halo.width })
        XCTAssertFalse(rows.isEmpty, "the visible part is drawn")
        let bottom = margin + Int(halo.slot.bottom - halo.slot.top)
        XCTAssertLessThanOrEqual(rows.max() ?? 0, bottom + Int(px(3, for: testWindow)), "nothing past the viewport but the blur")
    }

    /// A hidden layer inside doesn't count and isn't drawn.
    func testAHiddenLayerInside() throws {
        try show(VStack { text.scaleEffect(2).offset(x: 300).hidden(); Text("b") }.blur(radius: 2))
        let halo = try outerHalo()
        XCTAssertLessThanOrEqual(halo.reach, 3 * 2 + 1, "the blur's reach, not the hidden offset")
        XCTAssertEqual(reddish(halo.pixels), 0, "the hidden text isn't drawn")
    }

    /// Where an outer scale below 1 draws nothing of a control inside, the
    /// press goes through, though the inner effect's window is there.
    func testAPressWhereTheOuterEffectDrawsNothing() throws {
        try show(VStack { Button("Press") {}.frame(width: 80, height: 30).blur(radius: 2) }.scaleEffect(0.5))
        let outer = try outerEffect()
        let inner = try XCTUnwrap(descendants(of: outer.lifted).compactMap { win32NativeEffect($0) }.first, "the inner effect")
        let button = try XCTUnwrap(win32LiftedLayer(lifted: inner.lifted)?.content, "the button")
        let slot = screenRect(try XCTUnwrap(win32LiftedLayer(lifted: outer.lifted)?.placeholder))
        let corner = POINT(x: slot.left + 2, y: slot.top + 2)
        let center = POINT(x: (slot.left + slot.right) / 2, y: (slot.top + slot.bottom) / 2)
        XCTAssertEqual(SendMessageW(button, UINT(WM_NCHITTEST), 0, packed(corner)), LRESULT(HTTRANSPARENT),
                       "nothing drawn at the slot's corner")
        XCTAssertNotEqual(SendMessageW(button, UINT(WM_NCHITTEST), 0, packed(center)), LRESULT(HTTRANSPARENT),
                          "drawn at the center")
    }

    /// The other views in the stack are scaled too, with the one that has
    /// its own effect.
    func testTheOtherViewsInTheStack() throws {
        try show(VStack { text.scaleEffect(2); Text("other").foregroundColor(.blue) }.scaleEffect(1.5))
        let pixels = try outerEffect().lastPushed
        XCTAssertGreaterThan(reddish(pixels), 50, "the inner effect's text")
        XCTAssertGreaterThan(bluish(pixels), 50, "the other text")
    }

    /// A native control with an effect inside: the outer drawing holds the
    /// inner one's, and a press on it lands on the control.
    func testANativeControlInside() throws {
        var pressed = 0
        try show(VStack { Button("Press") { pressed += 1 }.frame(width: 80, height: 30).scaleEffect(2) }.scaleEffect(1.5))
        let outer = try outerEffect()
        let inner = try XCTUnwrap(descendants(of: outer.lifted).compactMap { win32NativeEffect($0) }.first, "the inner effect")
        let dark = outer.lastPushed.filter { $0 >> 24 > 200 && ($0 & 0xFF) < 90 }.count
        XCTAssertGreaterThan(dark, 10, "the title is drawn")
        XCTAssertGreaterThan(outer.lastPushed.count, inner.lastPushed.count, "drawn larger than the inner drawing")

        // Right of the slot's center, inside the stack's slot: what is drawn
        // there is 3 times as far from the button's center as in the button.
        // (Past the stack's slot, the inner drawing's overflow draws but
        // takes no press: the inner layers are clipped to the outer one.)
        let slot = screenRect(try XCTUnwrap(win32LiftedLayer(lifted: outer.lifted)?.placeholder))
        let cursor = POINT(x: (slot.left + slot.right) / 2 + 30, y: (slot.top + slot.bottom) / 2)
        let outerHalo = try XCTUnwrap(win32LiftedLayer(lifted: outer.lifted)?.halo?.hwnd)
        let innerHalo = try XCTUnwrap(win32LiftedLayer(lifted: inner.lifted)?.halo?.hwnd)
        XCTAssertEqual(SendMessageW(outerHalo, UINT(WM_NCHITTEST), 0, packed(cursor)), LRESULT(HTTRANSPARENT))
        XCTAssertEqual(SendMessageW(innerHalo, UINT(WM_NCHITTEST), 0, packed(cursor)), LRESULT(HTTRANSPARENT))
        let button = try XCTUnwrap(win32LiftedLayer(lifted: inner.lifted)?.content, "the button")
        let b = screenRect(button)
        XCTAssertTrue(cursor.x >= b.left && cursor.x < b.right && cursor.y >= b.top && cursor.y < b.bottom,
                      "the button is under the cursor")
        // 10 px right of the button's center, in its own pixels: 30 / 3.
        XCTAssertEqual(Double(cursor.x - (b.left + b.right) / 2), 10, accuracy: 2)
        XCTAssertNotEqual(SendMessageW(button, UINT(WM_NCHITTEST), 0, packed(cursor)), LRESULT(HTTRANSPARENT),
                          "the press lands on the button")
    }

    /// When the inner effect changes or goes away, the outer drawing
    /// follows.
    func testTheInnerEffectChanges() throws {
        let probe = NestedProbe()
        let root = try XCTUnwrap(winRenderView(VStack { ChangingInner(probe: probe); Spacer() }, in: testContext()))
        SetWindowPos(root, nil, 0, 0, 400, 400, UINT(SWP_NOZORDER))
        for _ in 0..<5 { pump() }
        let atTwo = reddish(try outerEffect().lastPushed)
        try XCTUnwrap(probe.inner).wrappedValue = 1
        for _ in 0..<5 { pump() }
        // A pass more, and the inner layer (kept for a change from 2) is gone.
        try XCTUnwrap(probe.tick).wrappedValue = 1
        for _ in 0..<5 { pump() }
        let outer = try outerEffect()
        XCTAssertFalse(descendants(of: outer.lifted).contains { win32LiftedLayer(lifted: $0) != nil },
                       "no layer inside the outer one")
        let atOne = reddish(outer.lastPushed)
        XCTAssertGreaterThan(atOne, 50, "the plain text, scaled by the outer effect")
        XCTAssertLessThan(Double(atOne), Double(atTwo) * 0.6, "smaller without the inner scale")
        try XCTUnwrap(probe.inner).wrappedValue = 2
        for _ in 0..<5 { pump() }
        XCTAssertEqual(Double(reddish(try outerEffect().lastPushed)), Double(atTwo), accuracy: Double(atTwo) * 0.1, "back at 2")
    }

    /// An inner scale that animates: the outer drawing follows it frame
    /// by frame.
    func testTheInnerEffectAnimates() throws {
        let probe = NestedProbe()
        let root = try XCTUnwrap(winRenderView(VStack { AnimatingInner(probe: probe); Spacer() }, in: testContext()))
        SetWindowPos(root, nil, 0, 0, 400, 400, UINT(SWP_NOZORDER))
        for _ in 0..<5 { pump() }
        let before = reddish(try outerEffect().lastPushed)
        try XCTUnwrap(probe.inner).wrappedValue = 2
        pump(timeoutMs: 200)
        let midway = reddish(try outerEffect().lastPushed)
        pump(timeoutMs: 500)
        let after = reddish(try outerEffect().lastPushed)
        XCTAssertGreaterThan(Double(after), Double(before) * 1.8, "arrived at 2")
        XCTAssertGreaterThan(midway, before + (after - before) / 10, "on its way")
        XCTAssertLessThan(midway, after - (after - before) / 10, "not there yet")
    }
}
