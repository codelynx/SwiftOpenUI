import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIBlurTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, blurTestProc, 107, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let blurTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private func className(of hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 64)
    guard GetClassNameW(hwnd, &buffer, Int32(buffer.count)) > 0 else { return "" }
    return String(decodingCString: buffer, as: UTF16.self)
}

private func classOf(_ hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 64)
    GetClassNameW(hwnd, &buffer, 64)
    return String(decodingCString: buffer, as: UTF16.self)
}

private func blurred(_ pixels: [UInt32], width: Int, height: Int, sigma: Float) -> [UInt32] {
    var copy = pixels
    copy.withUnsafeMutableBufferPointer { win32GaussianBlur($0, width: width, height: height, sigma: sigma) }
    return copy
}

private func red(_ p: UInt32) -> Int { Int((p >> 16) & 0xFF) }

// `.blur(radius:)` on Win32: content drawn with Direct2D is drawn on a
// surface that blurs its pixels; native controls are blurred from
// snapshots while they stay live (Win32NativeBlur.swift).
final class Win32BlurTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    func testBlurSpreadsAPointAndKeepsAFlatImage() {
        let width = 21, height = 21
        var spot = [UInt32](repeating: 0xFF000000, count: width * height)
        spot[10 * width + 10] = 0xFFFF0000  // one red pixel in the middle
        let result = blurred(spot, width: width, height: height, sigma: 2)
        XCTAssertLessThan(red(result[10 * width + 10]), 255, "the point is spread")
        XCTAssertGreaterThan(red(result[10 * width + 11]), 0, "to its neighbors")
        XCTAssertGreaterThanOrEqual(red(result[10 * width + 10]), red(result[10 * width + 13]), "falling off")
        XCTAssertEqual(red(result[0]), 0, "not to the far corner")
        XCTAssertTrue(result.allSatisfy { $0 >> 24 == 0xFF }, "alpha stays opaque")

        let flat = [UInt32](repeating: 0xFF336699, count: width * height)
        XCTAssertEqual(blurred(flat, width: width, height: height, sigma: 3), flat)
        XCTAssertEqual(blurred(spot, width: width, height: height, sigma: 0), spot, "radius 0 changes nothing")
    }

    func testBlurredTextIsABlurringSurfaceAndAControlIsSnapshotted() throws {
        let text = try XCTUnwrap(winRenderView(Text("Soft").blur(radius: 4), in: testContext()))
        XCTAssertEqual(classOf(try surface(of: text)), "SwiftUID2DSurface")
        let sharp = try XCTUnwrap(winRenderView(Text("Sharp").blur(radius: 0), in: testContext()))
        XCTAssertEqual(classOf(sharp), "Static", "radius 0 is plain text")
        let plain = try XCTUnwrap(winRenderView(Button("Press") {}, in: testContext()))
        let button = try XCTUnwrap(winRenderView(Button("Press") {}.blur(radius: 4), in: testContext()))
        let layer = try XCTUnwrap(win32LiftedLayer(placeholder: button), "a control is lifted")
        XCTAssertNotNil(win32NativeEffect(layer.lifted), "and blurred from snapshots")
        XCTAssertEqual(layer.content.map(classOf), classOf(plain), "the real control is kept")
    }

    func testBlurReachesAFixedFrame() throws {
        let color = try XCTUnwrap(winRenderView(Color.blue.frame(width: 80, height: 30).blur(radius: 4),
                                                in: testContext()))
        XCTAssertEqual(classOf(try surface(of: color)), "SwiftUID2DSurface")
        var r = RECT()
        GetWindowRect(color, &r)
        XCTAssertEqual(r.right - r.left, px(80, for: testWindow), "the slot is the frame's size")
        XCTAssertEqual(r.bottom - r.top, px(30, for: testWindow))
        let text = try XCTUnwrap(winRenderView(Text("Soft").frame(width: 120, height: 40).blur(radius: 2),
                                               in: testContext()))
        XCTAssertEqual(classOf(try surface(of: text)), "SwiftUID2DSurface")
        // A flexible frame isn't drawn in Direct2D: it is blurred from snapshots.
        let flexible = try XCTUnwrap(winRenderView(Color.blue.frame(maxWidth: .infinity).blur(radius: 4),
                                                   in: testContext()))
        let layer = try XCTUnwrap(win32LiftedLayer(placeholder: flexible))
        XCTAssertNotNil(win32NativeEffect(layer.lifted))
    }

    /// The blur draws into a see-through halo 3 radii past the slot on
    /// every side, without changing the slot; the lifted window shows
    /// nothing itself, and clicks on the halo go to what's beneath.
    func testSpreadsIntoASeeThroughHaloPastTheSlot() throws {
        let slot = try XCTUnwrap(winRenderView(Color.blue.frame(width: 80, height: 30).blur(radius: 4),
                                               in: testContext()))
        let layer = try XCTUnwrap(win32LiftedLayer(placeholder: slot))
        let halo = try XCTUnwrap(layer.halo?.hwnd, "a halo")
        let spread = px(12, for: testWindow)
        var slotRect = RECT(), drawn = RECT(), lifted = RECT()
        GetWindowRect(slot, &slotRect)
        GetWindowRect(halo, &drawn)
        GetWindowRect(layer.lifted, &lifted)
        XCTAssertEqual(drawn.left, slotRect.left - spread)
        XCTAssertEqual(drawn.top, slotRect.top - spread)
        XCTAssertEqual(drawn.right, slotRect.right + spread)
        XCTAssertEqual(drawn.bottom, slotRect.bottom + spread)
        XCTAssertEqual(lifted.left, slotRect.left, "the lifted window keeps the slot's size")
        XCTAssertEqual(lifted.right, slotRect.right)
        let region = CreateRectRgn(0, 0, 0, 0)
        defer { DeleteObject(region) }
        XCTAssertEqual(GetWindowRgn(layer.lifted, region), Int32(NULLREGION), "shows nothing itself")
        XCTAssertNotEqual(win32_GetWindowLongPtrW(halo, GWL_EXSTYLE) & LONG_PTR(WS_EX_LAYERED), 0, "see-through")
        XCTAssertEqual(SendMessageW(halo, UINT(WM_NCHITTEST), 0, 0), LRESULT(HTTRANSPARENT))
    }

    /// The surface pushes its blurred pixels to the halo again only when
    /// the radius it draws at changes, as on each tick of an animation.
    func testTheHaloFollowsAnAnimatedRadius() throws {
        let slot = try XCTUnwrap(winRenderView(Color.blue.frame(width: 40, height: 20).blur(radius: 4),
                                               in: testContext()))
        let state = try XCTUnwrap(win32D2DSurfaceState(try surface(of: slot)))
        XCTAssertEqual(state.haloSpread, 12)
        let pushes = win32HaloPushCount
        state.refreshHalo()
        XCTAssertEqual(win32HaloPushCount, pushes, "nothing changed: no push")
        state.current = D2DEffectValues(blur: 2)
        state.refreshHalo()
        XCTAssertEqual(win32HaloPushCount, pushes + 1, "a new radius is pushed")
    }

    /// A native control is blurred from snapshots: it stays in a lifted
    /// window at alpha 1 (hit-tested, so still usable), and its blurred
    /// snapshot is drawn in the halo 3 radii past the slot. A change to
    /// the control takes a new snapshot.
    func testANativeControlBlursFromSnapshotsAndStaysLive() throws {
        let slot = try XCTUnwrap(winRenderView(TextField("Name", text: .constant("Hello")).frame(width: 120).blur(radius: 2),
                                               in: testContext()))
        let layer = try XCTUnwrap(win32LiftedLayer(placeholder: slot), "lifted")
        let blur = try XCTUnwrap(win32NativeEffect(layer.lifted), "a native blur")
        let halo = try XCTUnwrap(layer.halo?.hwnd)
        var alpha: BYTE = 0, flags: DWORD = 0
        XCTAssertTrue(GetLayeredWindowAttributes(layer.lifted, nil, &alpha, &flags))
        XCTAssertEqual(alpha, 1, "nearly invisible but hit-tested")
        var slotRect = RECT(), drawn = RECT()
        GetWindowRect(slot, &slotRect)
        GetWindowRect(halo, &drawn)
        XCTAssertEqual(drawn.left, slotRect.left - px(6, for: testWindow))
        XCTAssertEqual(drawn.right, slotRect.right + px(6, for: testWindow))
        XCTAssertGreaterThan(blur.snapshots, 0, "drawn once")

        let edit = try XCTUnwrap(descendantEdit(of: layer.lifted), "the real field is there")
        let before = blur.snapshots
        SetWindowTextW(edit, Array("Changed".utf16) + [0])
        pumpBlur(100)
        XCTAssertGreaterThan(blur.snapshots, before, "a change takes a new snapshot")
        let settled = blur.snapshots
        pumpBlur(200)
        XCTAssertEqual(blur.snapshots, settled, "idle: no snapshots")
    }

    /// A changed radius under an animation blurs from the last one.
    func testANativeBlurAnimatesItsRadius() throws {
        let probe = NativeBlurProbe()
        _ = try XCTUnwrap(winRenderView(NativeBlurring(probe: probe), in: testContext()))
        withAnimation(.linear(duration: 0.3)) { try? XCTUnwrap(probe.on).wrappedValue = true }
        pumpBlur(60)
        let placeholder = try XCTUnwrap(liftPlaceholders(in: testWindow).first)
        let blur = try XCTUnwrap(win32LiftedLayer(placeholder: placeholder).flatMap { win32NativeEffect($0.lifted) })
        XCTAssertEqual(blur.target.blur, 4)
        XCTAssertLessThan(blur.current.blur, 4, "on its way")
        pumpBlur(400)
        XCTAssertEqual(blur.current.blur, 4, "arrived")
    }
}

/// The blurred surface: the content of the lifted layer whose placeholder
/// is in the slot.
private func surface(of placeholder: HWND) throws -> HWND {
    try XCTUnwrap(win32LiftedLayer(placeholder: placeholder)?.content, "not a lifted blur")
}

private final class NativeBlurProbe { var on: Binding<Bool>? }

private struct NativeBlurring: View {
    let probe: NativeBlurProbe
    @State var on = false
    var body: some View {
        let _ = { probe.on = $on }()
        Toggle("Soft", isOn: .constant(true)).blur(radius: on ? 4 : 1)
    }
}

private func pumpBlur(_ ms: DWORD) {
    let start = GetTickCount()
    var msg = MSG()
    repeat {
        while PeekMessageW(&msg, nil, 0, 0, UINT(PM_REMOVE)) { TranslateMessage(&msg); DispatchMessageW(&msg) }
        Sleep(1)
    } while GetTickCount() - start < ms
}

private func descendantEdit(of hwnd: HWND) -> HWND? {
    var child = GetWindow(hwnd, UINT(GW_CHILD))
    while let c = child {
        var name = [WCHAR](repeating: 0, count: 32)
        GetClassNameW(c, &name, 32)
        if String(decoding: name.prefix { $0 != 0 }, as: UTF16.self).lowercased() == "edit" { return c }
        if let found = descendantEdit(of: c) { return found }
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
    return nil
}

private func liftPlaceholders(in hwnd: HWND) -> [HWND] {
    var found: [HWND] = []
    var child = GetWindow(hwnd, UINT(GW_CHILD))
    while let c = child {
        var name = [WCHAR](repeating: 0, count: 64)
        GetClassNameW(c, &name, 64)
        if String(decoding: name.prefix { $0 != 0 }, as: UTF16.self) == "SwiftUILiftPlaceholder" { found.append(c) }
        found += liftPlaceholders(in: c)
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
    return found
}
