import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// `.textCase(_:)` on Win32 (it was a pass-through): the case goes down in the
// environment and each Text applies it before measuring, also when a
// stateful child below updates its text in place.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUITextCaseTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, textCaseTestProc, 101, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let textCaseTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private func windowText(of hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 256)
    GetWindowTextW(hwnd, &buffer, Int32(buffer.count))
    return String(decodingCString: buffer, as: UTF16.self)
}

private func texts(in root: HWND) -> [String] {
    ([root] + descendants(of: root)).filter { className(of: $0) == "Static" }.map(windowText)
        .filter { !$0.isEmpty }
}

private func label(_ text: String, in root: HWND) throws -> HWND {
    try XCTUnwrap(([root] + descendants(of: root)).first { windowText(of: $0) == text }, "no \"\(text)\"")
}

private final class Probe {
    var count: Binding<Int>?
}

private struct Counter: View {
    let probe: Probe
    @State var count = 0
    var body: some View {
        let _ = { probe.count = $count }()
        Text("count \(count)")
    }
}

final class Win32TextCaseTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    func testUppercaseAndLowercase() throws {
        let root = try XCTUnwrap(winRenderView(VStack {
            Text("Hello World").textCase(.uppercase)
            Text("Quiet Please").textCase(.lowercase)
            Text("As Written")
        }, in: testContext()))
        XCTAssertEqual(Set(texts(in: root)), ["HELLO WORLD", "quiet please", "As Written"])
    }

    /// Measured as shown: the uppercase label is wider than the same text
    /// as written.
    func testUppercaseIsMeasuredAsShown() throws {
        let root = try XCTUnwrap(winRenderView(VStack {
            Text("measure me").textCase(.uppercase)
            Text("measure me")
        }, in: testContext()))
        var upper = RECT(), plain = RECT()
        GetWindowRect(try label("MEASURE ME", in: root), &upper)
        GetWindowRect(try label("measure me", in: root), &plain)
        XCTAssertGreaterThan(upper.right - upper.left, plain.right - plain.left)
    }

    /// It reaches every Text below; `.textCase(nil)` turns it off inside.
    func testReachesDescendantsAndNilTurnsItOff() throws {
        let root = try XCTUnwrap(winRenderView(VStack {
            Text("outer")
            HStack {
                Text("inner")
                Text("kept").textCase(nil)
            }
        }.textCase(.uppercase), in: testContext()))
        XCTAssertEqual(Set(texts(in: root)), ["OUTER", "INNER", "kept"])
    }

    /// A stateful child below rebuilds itself and keeps the case.
    func testStatefulChildKeepsTheCaseWhenItRebuilds() throws {
        let probe = Probe()
        let root = try XCTUnwrap(winRenderView(VStack { Counter(probe: probe) }.textCase(.uppercase),
                                               in: testContext()))
        SetWindowPos(root, nil, 0, 0, 300, 200, UINT(SWP_NOZORDER))
        pump()
        XCTAssertTrue(texts(in: root).contains("COUNT 0"))
        try XCTUnwrap(probe.count).wrappedValue = 1
        pump()
        XCTAssertTrue(texts(in: root).contains("COUNT 1"), "after the rebuild: \(texts(in: root))")
    }
}
