import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUILiftedLayerTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, liftedLayerTestProc, 109, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let liftedLayerTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private func windowText(of hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 256)
    GetWindowTextW(hwnd, &buffer, Int32(buffer.count))
    return String(decodingCString: buffer, as: UTF16.self)
}

private func descendants(of parent: HWND) -> [HWND] {
    var result: [HWND] = []
    var child = GetWindow(parent, UINT(GW_CHILD))
    while let c = child {
        result.append(c)
        result.append(contentsOf: descendants(of: c))
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
    return result
}

/// A window's rectangle in `root`'s client coordinates.
private func rect(of hwnd: HWND, in root: HWND) -> RECT {
    var r = RECT()
    GetWindowRect(hwnd, &r)
    var origin = POINT(x: r.left, y: r.top)
    ScreenToClient(root, &origin)
    return RECT(left: origin.x, top: origin.y, right: origin.x + r.right - r.left, bottom: origin.y + r.bottom - r.top)
}

private func isShown(_ hwnd: HWND) -> Bool {
    win32_GetWindowLongPtrW(hwnd, GWL_STYLE) & LONG_PTR(WS_VISIBLE) != 0
}

/// Lifts its content with `geometry`; stands in for the modifiers that
/// will use lifted layers.
private struct Lifted<Content: View>: View, WinRenderable {
    let geometry: Win32LiftGeometry
    let content: Content
    var body: Never { fatalError() }
    func winCreateWidget(in context: RenderContext) -> HWND? {
        win32CreateLiftedLayer(in: context, geometry: geometry) { winRenderView(content, in: $0) }
    }
}

private func lifted(_ text: String, dx: Double = 0, dy: Double = 0, outset: Double = 0) -> Lifted<Text> {
    Lifted(geometry: Win32LiftGeometry(dx: dx, dy: dy, outset: outset), content: Text(text))
}

/// The layer whose content shows `text`.
private func layer(showing text: String, in root: HWND) throws -> Win32LiftedLayer {
    let label = try XCTUnwrap(descendants(of: root).first { windowText(of: $0) == text }, "no \"\(text)\"")
    let liftedWindow = try XCTUnwrap(GetParent(label))
    return try XCTUnwrap(win32LiftedLayer(lifted: liftedWindow))
}

private final class Probe { var show: Binding<Bool>?; var count: Binding<Int>? }

private struct Toggled: View {
    let probe: Probe
    @State var show = true
    @State var count = 0
    var body: some View {
        let _ = { probe.show = $show; probe.count = $count }()
        VStack {
            Text("count \(count)")
            if show { lifted("toggled", dx: 4) }
        }
    }
}

// The lifted-layer infrastructure (docs/proposals/win32-visual-overflow.md,
// phase 1): a placeholder stays in the layout slot, and the content draws
// from a window in the lift root that follows it.
final class Win32LiftedLayerTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    func testLiftsIntoTheRootAndFollowsThePlaceholder() throws {
        let root = try XCTUnwrap(winRenderView(VStack(spacing: 0) {
            Text("above")
            lifted("moved", dx: 10, dy: 5)
        }, in: testContext()))
        let layer = try layer(showing: "moved", in: testWindow)
        XCTAssertEqual(GetParent(layer.lifted), testWindow, "the top-level window is the root here")
        XCTAssertEqual(className(of: layer.placeholder), "SwiftUILiftPlaceholder")
        XCTAssertEqual(GetParent(layer.placeholder), root, "the placeholder stays in the slot")

        func check(_ message: String) {
            let slot = rect(of: layer.placeholder, in: testWindow), drawn = rect(of: layer.lifted, in: testWindow)
            XCTAssertEqual(drawn.left, slot.left + px(10, for: testWindow), message)
            XCTAssertEqual(drawn.top, slot.top + px(5, for: testWindow), message)
            XCTAssertEqual(drawn.right - drawn.left, slot.right - slot.left, message)
            XCTAssertTrue(isShown(layer.lifted), message)
        }
        check("after creation")
        // Later siblings must not paint over it.
        var sibling = GetWindow(layer.lifted, UINT(GW_HWNDNEXT))
        while let s = sibling {
            XCTAssertNotEqual(win32_GetWindowLongPtrW(s, GWL_STYLE) & LONG_PTR(WS_CLIPSIBLINGS), 0,
                              "\(className(of: s)) clips the lifted window out")
            sibling = GetWindow(s, UINT(GW_HWNDNEXT))
        }
        SetWindowPos(root, nil, 37, 21, 300, 200, UINT(SWP_NOZORDER))
        check("after the stack moves and relays out")
    }

    func testOutsetEnlargesTheLiftedWindowAroundTheContent() throws {
        _ = try XCTUnwrap(winRenderView(VStack { lifted("spread", outset: 6) }, in: testContext()))
        let layer = try layer(showing: "spread", in: testWindow)
        let slot = rect(of: layer.placeholder, in: testWindow), drawn = rect(of: layer.lifted, in: testWindow)
        let outset = px(6, for: testWindow)
        XCTAssertEqual(drawn.left, slot.left - outset)
        XCTAssertEqual(drawn.right - drawn.left, slot.right - slot.left + 2 * outset)
        XCTAssertEqual(drawn.bottom - drawn.top, slot.bottom - slot.top + 2 * outset)
        let content = try XCTUnwrap(layer.content)
        let inner = rect(of: content, in: testWindow)
        XCTAssertEqual(inner.left, slot.left, "the content stays over the slot")
        XCTAssertEqual(inner.top, slot.top)
    }

    func testHidesAndShowsWithAnAncestor() throws {
        let root = try XCTUnwrap(winRenderView(VStack { HStack { lifted("hidden") } }, in: testContext()))
        let layer = try layer(showing: "hidden", in: testWindow)
        let inner = try XCTUnwrap(GetWindow(root, UINT(GW_CHILD)))
        ShowWindow(inner, SW_HIDE)
        XCTAssertFalse(isShown(layer.lifted))
        ShowWindow(inner, SW_SHOW)
        XCTAssertTrue(isShown(layer.lifted))
    }

    func testDestroyedWithThePlaceholder() throws {
        let root = try XCTUnwrap(winRenderView(VStack { lifted("gone") }, in: testContext()))
        let layer = try layer(showing: "gone", in: testWindow)
        let liftedWindow = layer.lifted, placeholder = layer.placeholder
        DestroyWindow(root)
        XCTAssertFalse(IsWindow(liftedWindow))
        XCTAssertNil(win32LiftedLayer(placeholder: placeholder))
    }

    func testRootIsTheScrollContentSoItScrollsAlong() throws {
        let scroll = try XCTUnwrap(winRenderView(ScrollView {
            VStack(spacing: 0) {
                ForEach(0..<30, id: \.self) { Text("row \($0)") }
                lifted("in scroll", dx: 3)
            }
        }, in: testContext()))
        SetWindowPos(scroll, nil, 0, 0, 200, 150, UINT(SWP_NOZORDER))
        pump()
        let layer = try layer(showing: "in scroll", in: scroll)
        let content = try XCTUnwrap(GetWindow(scroll, UINT(GW_CHILD)))
        XCTAssertEqual(GetParent(layer.lifted), content)
        let before = rect(of: layer.lifted, in: content)
        SendMessageW(scroll, UINT(WM_VSCROLL), WPARAM(SB_BOTTOM), 0)
        pump()
        XCTAssertEqual(rect(of: layer.lifted, in: content).top, before.top, "moves with the content")
    }

    func testRootIsAClippedAncestor() throws {
        _ = try XCTUnwrap(winRenderView(VStack { VStack { lifted("clipped") }.clipped() }, in: testContext()))
        let layer = try layer(showing: "clipped", in: testWindow)
        let root = try XCTUnwrap(GetParent(layer.lifted))
        XCTAssertNotEqual(root, testWindow)
        let region = CreateRectRgn(0, 0, 0, 0)
        defer { DeleteObject(region) }
        XCTAssertNotEqual(GetWindowRgn(root, region), ERROR, "the clipping window")
    }

    func testRebuildReplacesTheLayerWithoutLeaking() throws {
        let probe = Probe()
        _ = try XCTUnwrap(winRenderView(Toggled(probe: probe), in: testContext()))
        func liftedWindows() -> [HWND] { descendants(of: testWindow).filter { className(of: $0) == "SwiftUILifted" } }
        XCTAssertEqual(liftedWindows().count, 1)
        try XCTUnwrap(probe.count).wrappedValue = 1
        pump()
        XCTAssertEqual(liftedWindows().count, 1, "the rebuild's old layer is gone")
        let layer = try layer(showing: "toggled", in: testWindow)
        XCTAssertNotEqual(GetParent(layer.lifted), testWindow, "the host's container is the root")
        try XCTUnwrap(probe.show).wrappedValue = false
        pump()
        XCTAssertEqual(liftedWindows().count, 0)
    }
}
