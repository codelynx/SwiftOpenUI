import XCTest
import Foundation
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// A Grid's rows and cells keep their own state when others are inserted,
// removed or reordered, and `.onChange` doesn't compare them with each other.
// Ported from GTK4GridIdentityTests.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIGridIdentityTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, gridTestProc, 95, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let gridTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

final class Win32GridIdentityTests: XCTestCase {
    func testCellsOfARow() throws {
        try assertCellsKeepTheirState("ForEach") { ids, _ in
            Grid { GridRow { ForEach(ids, id: \.self) { Cell(id: $0) } } }
        }
        try assertCellsKeepTheirState("after an if", moves: false) { _, banner in
            Grid { GridRow { if banner { Text("new") }; Cell(id: 1); Cell(id: 2) } }
        }
    }

    func testRows() throws {
        try assertCellsKeepTheirState("ForEach") { ids, _ in
            Grid { ForEach(ids, id: \.self) { id in GridRow { Text("r"); Cell(id: id) } } }
        }
        try assertCellsKeepTheirState("after an if", moves: false) { _, banner in
            Grid { if banner { Divider() }; GridRow { Cell(id: 1) }; GridRow { Cell(id: 2) } }
        }
        try assertCellsKeepTheirState("in a Group") { ids, _ in
            Grid { Group { ForEach(ids, id: \.self) { id in GridRow { Text("r"); Cell(id: id) } } } }
        }
        try assertCellsKeepTheirState("in an if in a ForEach") { ids, _ in
            Grid { ForEach(ids, id: \.self) { id in if id < 9 { GridRow { Text("r"); Cell(id: id) } } } }
        }
    }

    /// A cell that expands mustn't make the cells render a second time.
    func testBesideAnExpandingCell() throws {
        try assertCellsKeepTheirState("Spacer") { ids, _ in
            Grid { ForEach(ids, id: \.self) { id in GridRow { Cell(id: id); Spacer() } } }
        }
        try assertCellsKeepTheirState("two rows per element") { ids, _ in
            Grid { ForEach(ids, id: \.self) { id in GridRow { Text("r"); Cell(id: id) }; Divider() } }
        }
        try assertCellsKeepTheirState("columns, Spacer") { ids, _ in
            Grid(columns: 2) { ForEach(ids, id: \.self) { Cell(id: $0) }; Spacer() }
        }
    }

    /// Outside a Grid, a row's cells are its stack's.
    func testRowOutsideAGrid() throws {
        try assertCellsKeepTheirState("ForEach") { ids, _ in GridRow { ForEach(ids, id: \.self) { Cell(id: $0) } } }
        try assertCellsKeepTheirState("in a stack") { ids, banner in
            VStack { Text("t"); GridRow { if banner { Text("new") }; ForEach(ids, id: \.self) { Cell(id: $0) } } }
        }
    }

    /// `moves`: the view follows the ids; otherwise only the `if` changes.
    private func assertCellsKeepTheirState<V: View>(
        _ name: String, moves: Bool = true, line: UInt = #line,
        @ViewBuilder _ make: @escaping ([Int], Bool) -> V
    ) throws {
        let changes: [(String, [Int], Bool)] = [
            ("insert", [0, 1, 2], true), ("reorder", [2, 1], false), ("remove", [2], false),
        ]
        for (change, ids, banner) in moves ? changes : [("if", [1, 2], true)] {
            (setIDs, setBanner, states, fired) = (nil, nil, [:], [])
            let root = try XCTUnwrap(winRenderView(Host(make: make), in: testContext()), line: line)
            defer { DestroyWindow(root) }
            pump()
            for id in [1, 2] { try XCTUnwrap(states[id], "\(name): no cell \(id)", line: line).wrappedValue = id * 10 }
            pump()
            XCTAssertEqual(cells(in: root), ["c1=10", "c2=20"], "\(name), before", line: line)
            fired = []
            setIDs?.wrappedValue = ids
            setBanner?.wrappedValue = banner
            pump()
            XCTAssertEqual(cells(in: root), ids.sorted().map { "c\($0)=\($0 * 10)" }, "\(name), \(change)", line: line)
            XCTAssertEqual(fired, [], "\(name), \(change): onChange", line: line)
        }
    }

    private func cells(in root: HWND) -> [String] {
        descendants(of: root).map(windowText(of:)).filter { $0.hasPrefix("c") }.sorted()
    }

    private func pump(_ ms: DWORD = 60) {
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

nonisolated(unsafe) private var setIDs: Binding<[Int]>?
nonisolated(unsafe) private var setBanner: Binding<Bool>?
nonisolated(unsafe) private var states: [Int: Binding<Int>] = [:]
nonisolated(unsafe) private var fired: [String] = []

private struct Host<V: View>: View {
    @ViewBuilder let make: ([Int], Bool) -> V
    @SwiftOpenUI.State private var ids = [1, 2]
    @SwiftOpenUI.State private var banner = false
    init(@ViewBuilder make: @escaping ([Int], Bool) -> V) { self.make = make }
    var body: some View {
        if setIDs == nil { (setIDs, setBanner) = ($ids, $banner) }
        return make(ids, banner)
    }
}

private struct Cell: View {
    let id: Int
    @SwiftOpenUI.State private var number = 0
    var body: some View {
        if states[id] == nil { states[id] = $number }
        return Text("c\(id)=\(number)").onChange(of: id) { old, new in fired.append("\(old)>\(new)") }
    }
}
