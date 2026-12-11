import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIImageScaleTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, imageScaleTestProc, 106, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let imageScaleTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private func size(_ view: some View) throws -> (width: Int32, height: Int32) {
    let hwnd = try XCTUnwrap(winRenderView(view, in: testContext()))
    var r = RECT()
    GetWindowRect(hwnd, &r)
    return (r.right - r.left, r.bottom - r.top)
}

// `.imageScale` on Win32 sizes symbol images: a Material Symbols glyph and
// a Windows stock icon alike, small < medium < large.
final class Win32ImageScaleTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    func testScalesSymbolImages() throws {
        // "star" is a Material Symbols glyph; "info.circle" a stock icon.
        for name in ["star", "info.circle"] {
            let small = try size(Image(systemName: name).imageScale(.small))
            let medium = try size(Image(systemName: name))
            let large = try size(Image(systemName: name).imageScale(.large))
            XCTAssertLessThan(small.height, medium.height, name)
            XCTAssertLessThan(medium.height, large.height, name)
            XCTAssertEqual(try size(Image(systemName: name).imageScale(.medium)).height, medium.height, name)
        }
    }

    func testContainerScaleReachesImagesBelowAndAnImageOwnWins() throws {
        // Each symbol's box fits its own glyph, so compare each with the
        // same symbol alone at the scale it should get.
        let expected = [
            try size(Image(systemName: "star").imageScale(.large)).height,
            try size(Image(systemName: "info.circle").imageScale(.large)).height,
            try size(Image(systemName: "trash").imageScale(.small)).height,
        ]
        let root = try XCTUnwrap(winRenderView(HStack {
            Image(systemName: "star")
            Image(systemName: "info.circle")
            Image(systemName: "trash").imageScale(.small)
        }.imageScale(.large), in: testContext()))
        let heights = children(of: root).map(height)
        XCTAssertEqual(heights, expected)
    }

    /// Measured by width: the test's host container keeps its first
    /// height (an app's parent lays it out again).
    func testChangingTheContainerScaleResizes() throws {
        let probe = Probe()
        let root = try XCTUnwrap(winRenderView(Scaled(probe: probe), in: testContext()))
        let small = try size(Image(systemName: "star").imageScale(.small)).width
        let large = try size(Image(systemName: "star").imageScale(.large)).width
        func icon() -> HWND? { children(of: root).first.flatMap { children(of: $0).first } }
        XCTAssertEqual(try width(XCTUnwrap(icon())), small)
        try XCTUnwrap(probe.large).wrappedValue = true
        pump()
        XCTAssertEqual(try width(XCTUnwrap(icon())), large)
    }
}

private func children(of parent: HWND) -> [HWND] {
    var result: [HWND] = []
    var child = GetWindow(parent, UINT(GW_CHILD))
    while let c = child {
        result.append(c)
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
    return result
}

private func height(_ hwnd: HWND) -> Int32 { var r = RECT(); GetWindowRect(hwnd, &r); return r.bottom - r.top }
private func width(_ hwnd: HWND) -> Int32 { var r = RECT(); GetWindowRect(hwnd, &r); return r.right - r.left }

private final class Probe { var large: Binding<Bool>? }

private struct Scaled: View {
    let probe: Probe
    @State var large = false
    var body: some View {
        let _ = { probe.large = $large }()
        HStack { Image(systemName: "star") }.imageScale(large ? .large : .small)
    }
}
