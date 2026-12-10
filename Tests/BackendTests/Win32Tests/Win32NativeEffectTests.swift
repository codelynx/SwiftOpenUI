import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUINativeEffectTest".utf16) + [0]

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
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

private func pump(_ ms: DWORD = 30) {
    let start = GetTickCount()
    var msg = MSG()
    repeat {
        while PeekMessageW(&msg, nil, 0, 0, UINT(PM_REMOVE)) { TranslateMessage(&msg); DispatchMessageW(&msg) }
        Sleep(1)
    } while GetTickCount() - start < ms
}

private func screenRect(_ hwnd: HWND) -> RECT {
    var r = RECT()
    GetWindowRect(hwnd, &r)
    return r
}

/// Point in screen coordinates as WM_NCHITTEST packs it.
private func packed(_ p: POINT) -> LPARAM {
    LPARAM((Int(p.y) << 16) | (Int(p.x) & 0xFFFF))
}

// `.scaleEffect` / `.rotationEffect` over native controls on Win32: the
// controls stay live in a nearly invisible lifted window and are drawn
// transformed from snapshots in its halo (Win32NativeEffect.swift).
final class Win32NativeEffectTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        _ = consumePendingAnimation()
        super.tearDown()
    }

    private func effect(of slot: HWND) throws -> (Win32LiftedLayer, Win32NativeEffect) {
        let layer = try XCTUnwrap(win32LiftedLayer(placeholder: slot), "lifted")
        return (layer, try XCTUnwrap(win32NativeEffect(layer.lifted), "a native effect"))
    }

    /// A scaled Button keeps its slot; it is drawn 1.5 times as large in a
    /// halo around the slot, and the drawing holds its title (the flat
    /// button prints through WM_PRINTCLIENT).
    func testAScaledButtonIsDrawnLargerFromASnapshot() throws {
        let slot = try XCTUnwrap(winRenderView(Button("Press") {}.frame(width: 80, height: 30).scaleEffect(1.5),
                                               in: testContext()))
        let (layer, effect) = try effect(of: slot)
        XCTAssertEqual(effect.target.scale, 1.5)
        let s = screenRect(slot), halo = screenRect(try XCTUnwrap(layer.halo?.hwnd))
        XCTAssertEqual(s.right - s.left, px(80, for: testWindow), "the slot keeps its size")
        XCTAssertGreaterThanOrEqual(halo.right - halo.left, (s.right - s.left) * 3 / 2, "room for the scaled drawing")
        let dark = effect.lastPushed.filter { $0 >> 24 > 200 && ($0 & 0xFF) < 90 }.count
        XCTAssertGreaterThan(dark, 10, "the title is drawn")
    }

    /// The point drawn at a screen position maps back through the scale and
    /// the turn; outside the drawing there is none.
    func testScreenPointsMapBackIntoTheSubtree() throws {
        let scaled = try XCTUnwrap(winRenderView(Toggle("On", isOn: .constant(true)).frame(width: 80, height: 20)
            .scaleEffect(2), in: testContext()))
        let (_, zoom) = try effect(of: scaled)
        let s = screenRect(scaled)
        let center = POINT(x: (s.left + s.right) / 2, y: (s.top + s.bottom) / 2)
        let w = s.right - s.left, h = s.bottom - s.top
        let p = try XCTUnwrap(zoom.subtreePoint(atScreen: POINT(x: center.x + 20, y: center.y)))
        XCTAssertEqual(Double(p.x), Double(w / 2 + 10), accuracy: 1, "half as far from the center")
        XCTAssertEqual(Double(p.y), Double(h / 2), accuracy: 1)
        XCTAssertNotNil(zoom.subtreePoint(atScreen: POINT(x: center.x + w - 2, y: center.y)), "drawn past the slot")
        XCTAssertNil(zoom.subtreePoint(atScreen: POINT(x: center.x + w + 4, y: center.y)), "past the drawing")

        let turned = try XCTUnwrap(winRenderView(Toggle("On", isOn: .constant(true)).frame(width: 80, height: 20)
            .rotationEffect(.degrees(90)), in: testContext()))
        let (_, turn) = try effect(of: turned)
        let t = screenRect(turned)
        let tc = POINT(x: (t.left + t.right) / 2, y: (t.top + t.bottom) / 2)
        // Turned clockwise: what is right of the center is drawn below it.
        let q = try XCTUnwrap(turn.subtreePoint(atScreen: POINT(x: tc.x, y: tc.y + 30)))
        XCTAssertEqual(Double(q.x), Double((t.right - t.left) / 2 + 30), accuracy: 1)
        XCTAssertNil(turn.subtreePoint(atScreen: POINT(x: tc.x + 30, y: tc.y)), "the turned drawing is narrow there")
    }

    /// The halo's hit test moves the real control so the point drawn under
    /// the cursor is under it; the control lets hits through where nothing
    /// of it is drawn.
    func testTheControlMovesUnderTheCursorAndHitsPassOutside() throws {
        let slot = try XCTUnwrap(winRenderView(Button("Press") {}.frame(width: 80, height: 30).scaleEffect(2),
                                               in: testContext()))
        let (layer, effect) = try effect(of: slot)
        let halo = try XCTUnwrap(layer.halo?.hwnd)
        let s = screenRect(slot)
        let cursor = POINT(x: s.right + 20, y: (s.top + s.bottom) / 2)  // past the slot, on the drawing
        let local = try XCTUnwrap(effect.subtreePoint(atScreen: cursor))
        XCTAssertEqual(SendMessageW(halo, UINT(WM_NCHITTEST), 0, packed(cursor)), LRESULT(HTTRANSPARENT))
        let moved = screenRect(layer.lifted)
        XCTAssertEqual(moved.left + local.x, cursor.x, "the drawn point is under the cursor")
        XCTAssertEqual(moved.top + local.y, cursor.y)
        let button = try XCTUnwrap(layer.content)
        XCTAssertNotEqual(SendMessageW(button, UINT(WM_NCHITTEST), 0, packed(cursor)), LRESULT(HTTRANSPARENT),
                          "the press lands on the button")
        let outside = POINT(x: s.right + 200, y: s.top - 100)
        XCTAssertEqual(SendMessageW(button, UINT(WM_NCHITTEST), 0, packed(outside)), LRESULT(HTTRANSPARENT),
                       "nothing drawn there")
    }

    /// Controls drawn with Direct2D through their own window render
    /// target answer WM_PRINTCLIENT, so a snapshot holds them, not a blank.
    func testDirect2DControlsShowInSnapshots() throws {
        enum Choice: Hashable { case a, b }
        let views: [(String, AnyView)] = [
            ("segmented picker", AnyView(Picker("", selection: .constant(Choice.b)) {
                Text("Alpha").tag(Choice.a); Text("Beta").tag(Choice.b)
            }.pickerStyle(.segmented))),
            ("dropdown picker", AnyView(Picker("", selection: .constant(Choice.b)) {
                Text("Alpha").tag(Choice.a); Text("Beta").tag(Choice.b)
            }.pickerStyle(.automatic))),
            ("slider", AnyView(Slider(value: .constant(0.4)))),
            ("button", AnyView(Button("Press") {})),
        ]
        for (name, view) in views {
            let slot = try XCTUnwrap(winRenderView(view.frame(width: 160, height: 30).scaleEffect(1.2),
                                                   in: testContext()), name)
            let (_, effect) = try effect(of: slot)
            let colors = Set(effect.lastPushed.filter { $0 >> 24 == 255 })
            XCTAssertGreaterThan(colors.count, 8, "\(name) is drawn in the snapshot")
        }
    }

    /// Direct2D controls under the nearly invisible layered window, in a
    /// window that isn't shown, paint once: validated with only
    /// ValidateRect they got WM_PAINT again without end.
    func testDirect2DControlsDontRepaintWithoutEndInAHiddenWindow() throws {
        _ = try XCTUnwrap(winRenderView(HStack {
            Slider(value: .constant(0.4)).frame(width: 100)
            Color.blue.frame(maxWidth: .infinity, maxHeight: 20)
        }.rotationEffect(.degrees(4)), in: testContext()))
        var paints = 0
        let start = GetTickCount()
        var msg = MSG()
        repeat {
            while paints < 1000, PeekMessageW(&msg, nil, 0, 0, UINT(PM_REMOVE)) {
                if msg.message == UINT(WM_PAINT) { paints += 1 }
                TranslateMessage(&msg)
                DispatchMessageW(&msg)
            }
            Sleep(1)
        } while GetTickCount() - start < 200 && paints < 1000
        XCTAssertLessThan(paints, 20, "painted once each, not without end")
    }

    /// Plain native content is left alone, and an unchanged identity
    /// transform isn't lifted.
    func testNoEffectNoLift() throws {
        let plain = try XCTUnwrap(winRenderView(Button("Press") {}.scaleEffect(1), in: testContext()))
        XCTAssertNil(win32LiftedLayer(placeholder: plain))
    }
}
