import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// `.onDisappear` on Win32, where the identity-based lifecycle (#173) runs
// it: once, when its view's identity goes away, and not on an unrelated
// update or a reorder. Navigation, tabs, lazy rows and a destroyed host
// have their own tests; these cover a conditional branch, a ForEach
// element, a stateful child's own update, a sheet and a closed window.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIOnDisappearTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, onDisappearTestProc, 96, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let onDisappearTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private final class Log { var entries: [String] = [] }

private final class Probe {
    var show: Binding<Bool>?
    var items: Binding<[Int]>?
    var other: Binding<Int>?
}

private struct Conditional: View {
    let log: Log
    let probe: Probe
    @State var show = true
    @State var other = 0
    var body: some View {
        let _ = { probe.show = $show; probe.other = $other }()
        VStack {
            Text("other \(other)")
            if show {
                Text("a").padding(4).onDisappear { log.entries.append("a") }
            } else {
                Button("b") {}
            }
        }
    }
}

private struct Rows: View {
    let log: Log
    let probe: Probe
    @State var items = [1, 2, 3]
    var body: some View {
        let _ = { probe.items = $items }()
        VStack {
            ForEach(items, id: \.self) { i in
                Text("row \(i)").onDisappear { log.entries.append("row \(i)") }
            }
        }
    }
}

private struct Inner: View {
    let log: Log
    let probe: Probe
    @State var show = true
    var body: some View {
        let _ = { probe.show = $show }()
        VStack {
            if show { Text("inner").onDisappear { log.entries.append("inner") } }
        }
    }
}

private struct Outer: View {
    let log: Log
    let probe: Probe
    var body: some View {
        VStack {
            Text("outer")
            Inner(log: log, probe: probe)
        }
    }
}

private struct Sheeted: View {
    let log: Log
    let probe: Probe
    @State var show = false
    var body: some View {
        let _ = { probe.show = $show }()
        Text("base").sheet(isPresented: $show) {
            Text("in sheet").onDisappear { log.entries.append("sheet") }
        }
    }
}

final class Win32OnDisappearTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump(timeoutMs: 60)
        super.tearDown()
    }

    func testConditionalRemoval() throws {
        let log = Log(), probe = Probe()
        _ = try XCTUnwrap(winRenderView(Conditional(log: log, probe: probe), in: testContext()))
        pump()
        try XCTUnwrap(probe.other).wrappedValue = 1
        pump()
        XCTAssertEqual(log.entries, [], "an unrelated update")
        try XCTUnwrap(probe.show).wrappedValue = false
        pump()
        XCTAssertEqual(log.entries, ["a"])
        try XCTUnwrap(probe.other).wrappedValue = 2
        pump()
        XCTAssertEqual(log.entries, ["a"], "once")
    }

    func testForEachElementRemoval() throws {
        let log = Log(), probe = Probe()
        _ = try XCTUnwrap(winRenderView(Rows(log: log, probe: probe), in: testContext()))
        pump()
        try XCTUnwrap(probe.items).wrappedValue = [1, 3]
        pump()
        XCTAssertEqual(log.entries, ["row 2"])
        try XCTUnwrap(probe.items).wrappedValue = [3, 1]
        pump()
        XCTAssertEqual(log.entries, ["row 2"], "a reorder disappears nothing")
    }

    func testRemovalInsideAStatefulChild() throws {
        let log = Log(), probe = Probe()
        _ = try XCTUnwrap(winRenderView(Outer(log: log, probe: probe), in: testContext()))
        pump()
        try XCTUnwrap(probe.show).wrappedValue = false
        pump()
        XCTAssertEqual(log.entries, ["inner"])
    }

    func testSheetDismissal() throws {
        let log = Log(), probe = Probe()
        _ = try XCTUnwrap(winRenderView(Sheeted(log: log, probe: probe), in: testContext()))
        pump()
        try XCTUnwrap(probe.show).wrappedValue = true
        pump(timeoutMs: 100)
        XCTAssertEqual(log.entries, [])
        try XCTUnwrap(probe.show).wrappedValue = false
        pump(timeoutMs: 100)
        XCTAssertEqual(log.entries, ["sheet"])
    }

    func testClosingTheWindow() throws {
        let log = Log()
        let hInstance = GetModuleHandleW(nil)!
        _ = testContext()
        let top = testClassName.withUnsafeBufferPointer { ptr in
            CreateWindowExW(0, ptr.baseAddress!, nil, DWORD(WS_OVERLAPPEDWINDOW),
                            0, 0, 300, 200, nil, nil, hInstance, nil)
        }!
        SetWindowSubclass(top, onDisappearTestProc, 96, 0)
        _ = try XCTUnwrap(winRenderView(VStack { Text("w").onDisappear { log.entries.append("w") } },
                                        in: RenderContext(parent: top, hInstance: hInstance)))
        pump()
        DestroyWindow(top)
        pump()
        XCTAssertEqual(log.entries, ["w"])
    }
}
