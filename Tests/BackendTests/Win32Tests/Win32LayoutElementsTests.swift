import XCTest
import Foundation
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// A stack lays out each view of a nested list as its own child, with the
// stack's spacing, also when a modifier or a style is applied to the list,
// as in SwiftUI: `HStack { ForEach(...) { a; b }.padding(2) }` puts every a
// and b side by side. Core's layoutElements(of:) (#503) says which views.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUILayoutElementsTest".utf16) + [0]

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
                            0, 0, 800, 600, nil, nil, testHInstance, nil)
        }
        SetWindowSubclass(testWindow, layoutTestProc, 93, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let layoutTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private func children(of parent: HWND) -> [HWND] {
    var result: [HWND] = []
    var child = GetWindow(parent, UINT(GW_CHILD))
    while let c = child {
        result.append(c)
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
    return result
}

private func descendants(of parent: HWND) -> [HWND] {
    children(of: parent).flatMap { [$0] + descendants(of: $0) }
}

private func windowText(of hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 256)
    GetWindowTextW(hwnd, &buffer, Int32(buffer.count))
    return String(decodingCString: buffer, as: UTF16.self)
}

private func screenRect(_ hwnd: HWND) -> RECT {
    var r = RECT()
    GetWindowRect(hwnd, &r)
    return r
}

/// The texts under `root` starting with `prefix`, by their place on screen.
private func texts(_ prefix: String, in root: HWND) -> [(text: String, rect: RECT)] {
    descendants(of: root)
        .map { (windowText(of: $0), screenRect($0)) }
        .filter { $0.0.hasPrefix(prefix) }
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

/// Each nested list, with the number of views it should lay out, handed to
/// `check` generically: AnyView around it would make it one view anywhere.
private protocol ListCheck {
    mutating func check<L: View>(_ name: String, _ count: Int, @ViewBuilder _ list: () -> L) throws
}

private func eachCase<C: ListCheck>(_ checker: inout C) throws {
    let flag = true
    try checker.check("ForEach of two views", 4) { ForEach(0..<2) { i in Text("x a\(i)"); Text("x b\(i)") } }
    try checker.check("modified ForEach", 3) { ForEach(0..<3) { Text("x \($0)") }.padding(2) }
    try checker.check("styled Group", 2) { Group { Text("x a"); Text("x b") }.bold() }
    try checker.check("Group in a ForEach", 4) { ForEach(0..<2) { i in Group { Text("x a\(i)"); Text("x b\(i)") } } }
    try checker.check("modified view in an if", 1) { if flag { Text("x m").padding(2) } }
    try checker.check("modified list in an if", 2) { if flag { ForEach(0..<2) { Text("x \($0)") }.padding(2) } }
    try checker.check("modified ForEach of modified views", 4) {
        ForEach(0..<2) { i in Text("x a\(i)").padding(1); Text("x b\(i)").padding(1) }.padding(2)
    }
}

private struct StackCheck: ListCheck {
    var wrong: [String] = []
    mutating func check<L: View>(_ name: String, _ count: Int, @ViewBuilder _ list: () -> L) throws {
        let l = list()
        try one("VStack", name, count, VStack(spacing: 10) { Text("t"); l })
        try one("HStack", name, count, HStack(spacing: 10) { Text("t"); l })
        try one("ZStack", name, count, ZStack { Text("t"); l })
    }
    private mutating func one<V: View>(_ axis: String, _ name: String, _ count: Int, _ view: V) throws {
        let root = try XCTUnwrap(winRenderView(view, in: testContext()))
        defer { DestroyWindow(root) }
        pump()
        let shown = texts("x", in: root)
        let laidOut = children(of: root).count
        // Its own children: one per view, plus "t".
        guard laidOut == count + 1, shown.count == count else {
            wrong.append("\(axis), \(name): \(laidOut) children for \(shown.count) views, want \(count + 1)")
            return
        }
        guard axis != "ZStack" else { return }
        // Side by side, or one below another, with the stack's spacing.
        let sorted = shown.map(\.rect).sorted { axis == "HStack" ? $0.left < $1.left : $0.top < $1.top }
        for (a, b) in zip(sorted, sorted.dropFirst()) {
            let gap = axis == "HStack" ? b.left - a.right : b.top - a.bottom
            if gap < 5 {
                wrong.append("\(axis), \(name): views \(gap)px apart, want the spacing")
                return
            }
        }
    }
}

private struct ListRowsCheck: ListCheck {
    var wrong: [String] = []
    mutating func check<L: View>(_ name: String, _ count: Int, @ViewBuilder _ list: () -> L) throws {
        let l = list()
        let root = try XCTUnwrap(winRenderView(List { l }, in: testContext()))
        defer { DestroyWindow(root) }
        pump()
        let rows = Set(texts("x", in: root).map(\.rect.top))
        if rows.count != count { wrong.append("List, \(name): \(rows.count) rows, want \(count)") }
    }
}

private struct GridRowCheck: ListCheck {
    var wrong: [String] = []
    mutating func check<L: View>(_ name: String, _ count: Int, @ViewBuilder _ list: () -> L) throws {
        let l = list()
        let root = try XCTUnwrap(winRenderView(Grid { GridRow { Text("t"); l } }, in: testContext()))
        defer { DestroyWindow(root) }
        pump()
        let cells = Set(texts("x", in: root).map(\.rect.left))
        if cells.count != count { wrong.append("GridRow, \(name): \(cells.count) columns, want \(count)") }
    }
}

final class Win32LayoutElementsTests: XCTestCase {
    /// A VStack, HStack or ZStack: one child window per view.
    func testStacks() throws {
        var checker = StackCheck()
        try eachCase(&checker)
        XCTAssertEqual(checker.wrong, [], checker.wrong.joined(separator: "\n"))
    }

    /// A List: one row per view.
    func testListRows() throws {
        var checker = ListRowsCheck()
        try eachCase(&checker)
        XCTAssertEqual(checker.wrong, [], checker.wrong.joined(separator: "\n"))
    }

    /// A GridRow: one cell per view, side by side; a modified row stays one row.
    func testGridRowCells() throws {
        var checker = GridRowCheck()
        try eachCase(&checker)
        var wrong = checker.wrong
        let root = try XCTUnwrap(winRenderView(Grid { GridRow { Text("x a"); Text("x b") }.padding(2) },
                                               in: testContext()))
        defer { DestroyWindow(root) }
        pump()
        let shown = texts("x", in: root)
        if Set(shown.map(\.rect.top)).count != 1 || shown.count != 2 {
            wrong.append("modified GridRow: not one row of two cells")
        }
        XCTAssertEqual(wrong, [], wrong.joined(separator: "\n"))
    }

    /// Each view keeps its path: inserting one before keeps the others' state.
    func testStateSurvivesAnInsert() throws {
        var wrong: [String] = []
        let wrappers: [(String, ([Int]) -> any View)] = [
            ("modified ForEach in a VStack", { ids in VStack { ForEach(ids, id: \.self) { Cell(id: $0) }.padding(2) } }),
            ("ForEach of two views in an HStack", { ids in
                HStack { ForEach(ids, id: \.self) { id in Cell(id: id); Text("s") } } }),
            ("styled Group in a ForEach in a VStack", { ids in
                VStack { ForEach(ids, id: \.self) { id in Group { Cell(id: id); Text("s") }.bold() } } }),
            ("modified views in an if", { ids in
                VStack { if ids.count > 2 { Text("new").padding(1) }; ForEach(ids.suffix(2), id: \.self) { Cell(id: $0).padding(1) } } }),
            ("List", { ids in List { ForEach(ids, id: \.self) { id in Cell(id: id); Text("s") } } }),
        ]
        for (name, make) in wrappers {
            (setIDs, states) = (nil, [:])
            let root = try XCTUnwrap(winRenderView(Host(make: make), in: testContext()))
            defer { DestroyWindow(root) }
            pump()
            for id in [1, 2] {
                guard let state = states[id] else { wrong.append("\(name): no cell \(id)"); continue }
                state.wrappedValue = id * 10
            }
            pump()
            setIDs?.wrappedValue = [0, 1, 2]
            pump()
            let shown = texts("c", in: root).map(\.text).sorted()
            let want = name == "modified views in an if" ? ["c1=10", "c2=20"] : ["c0=0", "c1=10", "c2=20"]
            if shown != want { wrong.append("\(name): \(shown), want \(want)") }
        }
        XCTAssertEqual(wrong, [], wrong.joined(separator: "\n"))
    }
}

nonisolated(unsafe) private var setIDs: Binding<[Int]>?
nonisolated(unsafe) private var states: [Int: Binding<Int>] = [:]

private struct Host: View {
    let make: ([Int]) -> any View
    @SwiftOpenUI.State private var ids = [1, 2]
    var body: some View {
        if setIDs == nil { setIDs = $ids }
        return AnyView(make(ids))
    }
}

private struct Cell: View {
    let id: Int
    @SwiftOpenUI.State private var number = 0
    var body: some View {
        if win32CurrentPassLifecycle()?.recorder.isInPass == true { states[id] = $number }
        return Text("c\(id)=\(number)")
    }
}
