import XCTest
import Foundation
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// #467: each `.sheet` keeps its own sheet. They used to share one slot on
// the root window, so one sheet modifier closed, replaced or blocked
// another's sheet, and took over its onDismiss.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUISheetPresenterTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, sheetTestProc, 96, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let sheetTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

/// The windows owned by the test window: its open sheets.
private func ownedWindows() -> [HWND] {
    guard let testWindow else { return [] }
    var owned: [HWND] = []
    var window = GetTopWindow(nil)
    while let w = window {
        if GetWindow(w, UINT(GW_OWNER)) == testWindow, IsWindowVisible(w) { owned.append(w) }
        window = GetWindow(w, UINT(GW_HWNDNEXT))
    }
    return owned
}

/// The text shown in each open sheet, sorted.
private func openSheets() -> [String] {
    ownedWindows().compactMap { sheet in
        descendants(of: sheet).map(windowText(of:)).first { $0.hasPrefix("sheet ") }
    }.sorted()
}

nonisolated(unsafe) private var states: [String: Binding<Bool>] = [:]
nonisolated(unsafe) private var counter: Binding<Int>?
nonisolated(unsafe) private var dismissed: [String] = []

private func expose(_ name: String, _ binding: Binding<Bool>) {
    if states[name] == nil || win32CurrentPassLifecycle()?.recorder.isInPass == true { states[name] = binding }
}

/// Two sheets on one view.
private struct TwoSheets: View {
    @SwiftOpenUI.State private var a = false
    @SwiftOpenUI.State private var b = false
    @SwiftOpenUI.State private var other = 0
    var body: some View {
        expose("a", $a)
        expose("b", $b)
        if win32CurrentPassLifecycle()?.recorder.isInPass == true { counter = $other }
        return VStack { Text("anchor \(other)"); ForEach(0..<other) { Text("row \($0)") } }
            .sheet(isPresented: $a, onDismiss: { dismissed.append("a") }) { Text("sheet A") }
            .sheet(isPresented: $b, onDismiss: { dismissed.append("b") }) { Text("sheet B") }
    }
}

/// A sheet whose content has a sheet of its own.
private struct NestedSheets: View {
    @SwiftOpenUI.State private var a = false
    var body: some View {
        expose("a", $a)
        return Text("anchor")
            .sheet(isPresented: $a, onDismiss: { dismissed.append("a") }) { Inner() }
    }
}

private struct Inner: View {
    @SwiftOpenUI.State private var b = false
    var body: some View {
        expose("b", $b)
        return Text("sheet A")
            .sheet(isPresented: $b, onDismiss: { dismissed.append("b") }) { Text("sheet B") }
    }
}

final class Win32SheetPresenterTests: XCTestCase {
    override func setUp() {
        super.setUp()
        states = [:]
        counter = nil
        dismissed = []
    }

    override func tearDown() {
        ownedWindows().forEach { DestroyWindow($0) }
        pump()
        super.tearDown()
    }

    func testAnOpenSheetSurvivesAnotherSheetModifiersRebuild() throws {
        try show(TwoSheets())
        set("a", true)
        XCTAssertEqual(openSheets(), ["sheet A"])
        counter?.wrappedValue = 1
        pump()
        counter?.wrappedValue = 2
        pump()
        XCTAssertEqual(openSheets(), ["sheet A"], "a rebuild closed the sheet")
        XCTAssertEqual(states["a"]?.wrappedValue, true)
        XCTAssertEqual(dismissed, [])
    }

    func testTwoSheetModifiersEachShowTheirOwn() throws {
        try show(TwoSheets())
        set("a", true)
        set("b", true)
        XCTAssertEqual(openSheets(), ["sheet A", "sheet B"])
        set("a", false)
        XCTAssertEqual(openSheets(), ["sheet B"])
        XCTAssertEqual(dismissed, ["a"], "the wrong onDismiss ran")
        XCTAssertEqual(states["b"]?.wrappedValue, true)
    }

    func testASheetInsideASheetDoesNotCloseIt() throws {
        try show(NestedSheets())
        set("a", true)
        XCTAssertEqual(openSheets(), ["sheet A"], "the inner modifier closed the sheet it's in")
        XCTAssertEqual(states["a"]?.wrappedValue, true)
        set("b", true)
        XCTAssertEqual(openSheets(), ["sheet A", "sheet B"])
        XCTAssertEqual(dismissed, [])
    }

    @discardableResult
    private func show<V: View>(_ view: V) throws -> HWND {
        let root = try XCTUnwrap(winRenderView(view, in: testContext()))
        addTeardownBlock { DestroyWindow(root) }
        pump()
        return root
    }

    private func set(_ name: String, _ value: Bool) {
        guard let state = states[name] else { return XCTFail("no state \(name)") }
        state.wrappedValue = value
        pump()
    }

    private func pump(_ ms: DWORD = 100) {
        let start = GetTickCount()
        var msg = MSG()
        repeat {
            while PeekMessageW(&msg, nil, 0, 0, UINT(PM_REMOVE)) {
                TranslateMessage(&msg)
                DispatchMessageW(&msg)
            }
            Sleep(1)
        } while GetTickCount() - start < ms
    }
}
