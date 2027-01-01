import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// A row of a lazy stack, grid or List that is several views is a row for each
// view, as in SwiftUI (docs/proposals/multi-view-bodies.md, point 6):
// `List { Two() }` has two rows. Rows that are one view stay lazy.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUILazyMultiViewTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, lazyMultiTestProc, 95, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

private let lazyMultiTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private func pump(timeoutMs: DWORD = 30, limitMs: DWORD = 3000) {
    let start = GetTickCount()
    var msg = MSG()
    var idle = false
    repeat {
        idle = true
        while (GetTickCount() - start) < limitMs, PeekMessageW(&msg, nil, 0, 0, UINT(PM_REMOVE)) {
            idle = false
            TranslateMessage(&msg)
            DispatchMessageW(&msg)
        }
        Sleep(1)
    } while (GetTickCount() - start) < limitMs && (!idle || (GetTickCount() - start) < timeoutMs)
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

private func texts(in root: HWND) -> [String] {
    descendants(of: root).filter { className(of: $0) == "Static" }.map(windowText)
}

private func scrollView(in root: HWND) throws -> HWND {
    try XCTUnwrap(([root] + descendants(of: root)).first { className(of: $0) == "SwiftUIScrollView" })
}

private func lazyStack(in root: HWND) throws -> Win32LazyStackState {
    try XCTUnwrap(([root] + descendants(of: root)).lazy.compactMap(winLazyStackState(of:)).first,
                  "no virtualized lazy stack")
}

/// Each text's frame on screen, by text.
private func frames(_ names: [String], in root: HWND) -> [String: RECT] {
    var result: [String: RECT] = [:]
    for hwnd in descendants(of: root) where className(of: hwnd) == "Static" {
        let text = windowText(of: hwnd)
        guard names.contains(text) else { continue }
        var r = RECT()
        GetWindowRect(hwnd, &r)
        result[text] = r
    }
    return result
}

private func show<V: View>(_ view: V) throws -> HWND {
    let root = try XCTUnwrap(winRenderRootView(view, in: testContext()))
    SetWindowPos(root, nil, 0, 0, 400, 300, UINT(SWP_NOZORDER))
    pump()
    return root
}

private final class Probe {
    var counts: [Int: Binding<Int>] = [:]
    var bodies = 0
    var evaluated: Set<Int> = []
    var log: [String] = []
    var proxy: ScrollViewProxy?
}

final class Win32LazyMultiViewRowsTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    /// One below another, the stack's spacing between each, as rows of
    /// their own: in a LazyVStack and in a List.
    func testAViewWithTwoViewsIsTwoRows() throws {
        var wrong: [String] = []
        func check<V: View>(_ name: String, _ view: V, rows: Int) throws {
            let root = try show(view)
            defer { tearDown() }
            let found = frames(["a", "b", "c"], in: root)
            guard let a = found["a"], let b = found["b"], let c = found["c"] else {
                wrong.append("\(name): \(found.keys.sorted())")
                return
            }
            if !(a.bottom <= b.top && b.bottom <= c.top) { wrong.append("\(name): not one below another") }
            let gaps = [b.top - a.bottom, c.top - b.bottom]
            if gaps[0] != gaps[1] { wrong.append("\(name): gaps \(gaps)") }
            let stack = try lazyStack(in: root)
            if stack.builtIndices.count != rows { wrong.append("\(name): \(stack.builtIndices.count) rows, want \(rows)") }
        }
        try check("LazyVStack Two", ScrollView { LazyVStack { Two(); Text("c") } }, rows: 3)
        try check("LazyVStack TwoWithState", ScrollView { LazyVStack { TwoWithState(); Text("c") } }, rows: 3)
        try check("List Two", List { Two(); Text("c") }, rows: 3)
        try check("ForEach element { a; b }", ScrollView {
            LazyVStack {
                ForEach(["x"], id: \.self) { _ in Text("a"); Text("b") }
                Text("c")
            }
        }, rows: 3)
        XCTAssertEqual(wrong, [], wrong.joined(separator: "\n"))
    }

    /// An empty element has no row and adds no spacing.
    func testAnEmptyElementHasNoRow() throws {
        let root = try show(ScrollView { LazyVStack(spacing: 20) { Text("a"); Nothing(); Text("b") } })
        XCTAssertEqual(try lazyStack(in: root).builtIndices.count, 2)
        let found = frames(["a", "b"], in: root)
        XCTAssertEqual(found["b"].map { $0.top - found["a"]!.bottom }, px(20, for: testWindow))
    }

    /// In a lazy grid, a cell each.
    func testAViewWithTwoViewsIsTwoCells() throws {
        let root = try show(ScrollView {
            LazyVGrid(columns: [GridItem(), GridItem(), GridItem()]) { Two(); Text("c") }
        })
        let found = frames(["a", "b", "c"], in: root)
        XCTAssertEqual(found.count, 3, "\(texts(in: root))")
        XCTAssertEqual(Set(found.values.map(\.top)).count, 1, "not one line: \(found)")
        XCTAssertEqual(Set(found.values.map(\.left)).count, 3, "not three cells")
    }

    /// A section header with two views is two rows; a Section in a custom
    /// view's body is a section of the stack.
    func testSections() throws {
        let root = try show(List {
            Section { Text("item") } header: { Two() }
            SectionBody()
        })
        let stack = try lazyStack(in: root)
        // a, b (header), item, its header "h2", "item 2".
        XCTAssertEqual(stack.builtIndices.count, 5, "\(texts(in: root))")
        let found = frames(["a", "b", "item", "h2", "item 2"], in: root)
        XCTAssertEqual(found.count, 5, "\(texts(in: root))")
    }

    /// With the data initializer, each item stays one row.
    func testTheDataInitializerKeepsOneRowAnItem() throws {
        let root = try show(ScrollView { LazyVStack(["x", "y"]) { _ in Two() } })
        XCTAssertEqual(try lazyStack(in: root).builtIndices.count, 2)
    }

    /// A split view going from 2 to 1 to 3 views: the layout follows, and it
    /// and its sibling keep their state.
    func testAChangingNumberOfViews() throws {
        let p = Probe()
        let root = try show(VaryingList(probe: p))
        p.counts[9]?.wrappedValue = 5
        p.counts[1]?.wrappedValue = 7
        pump()
        for n in [1, 3] {
            p.counts[0]?.wrappedValue = n
            pump()
            let shown = texts(in: root)
            XCTAssertEqual(shown.filter { $0.hasPrefix("v") }.count, n, "\(n): \(shown)")
            XCTAssertTrue(shown.contains("v0 of \(n), other 7"), "\(n): its own state: \(shown)")
            XCTAssertTrue(shown.contains("sibling 5"), "\(n): the sibling's state: \(shown)")
            XCTAssertEqual(try lazyStack(in: root).builtIndices.count, n + 1, "\(n)")
            let tops = frames((0..<n).map { $0 == 0 ? "v0 of \(n), other 7" : "v\($0)" } + ["sibling 5"], in: root)
                .values.map(\.top).sorted()
            XCTAssertEqual(Set(tops).count, n + 1, "\(n): rows overlap")
        }
    }

    /// A split row built after a scroll updates when its state changes.
    func testASplitRowBuiltAfterAScrollUpdates() throws {
        let p = Probe()
        let root = try show(ManyRows(probe: p))
        let scroll = try scrollView(in: root)
        for _ in 0..<20 { SendMessageW(scroll, UINT(WM_VSCROLL), WPARAM(SB_PAGEDOWN), 0) }
        pump()
        let built = texts(in: root).filter { $0.hasPrefix("name ") }.compactMap { Int($0.dropFirst(5)) }
        let later = try XCTUnwrap(built.filter { $0 > 20 }.min(), "no later row: \(built)")
        p.counts[later]?.wrappedValue = 4
        pump()
        XCTAssertTrue(texts(in: root).contains("count \(later) = 4"), "row \(later) didn't update")
    }

    /// Rows on screen stay where they are when a row above splits further,
    /// in a LazyVStack. (A List keeps its scroll offset instead, as
    /// SwiftUI's does, so there they move down.)
    func testVisibleRowsStayWhenARowAboveSplits() throws {
        let p = Probe()
        let root = try show(ManyRows(probe: p, varying: true, list: false))
        let scroll = try scrollView(in: root)
        for _ in 0..<10 { SendMessageW(scroll, UINT(WM_VSCROLL), WPARAM(SB_PAGEDOWN), 0) }
        pump()
        let visible = texts(in: root).filter { $0.hasPrefix("name ") }.compactMap { Int($0.dropFirst(5)) }
        let target = try XCTUnwrap(visible.filter { $0 > 5 }.max())
        let before = try XCTUnwrap(frames(["name \(target)"], in: root)["name \(target)"])
        p.counts[-1]?.wrappedValue = 3   // row 0 above goes from 2 to 3 views
        pump()
        let after = try XCTUnwrap(frames(["name \(target)"], in: root)["name \(target)"], "row \(target) went away")
        XCTAssertEqual(after.top, before.top, "row \(target) moved")
    }

    /// scrollTo a split row's id reaches its first row, built or not. (The
    /// ForEach has a sibling before it in the List, so its rows' ids are
    /// paths ending in the element's id.)
    func testScrollToASplitRow() throws {
        let p = Probe()
        let root = try show(ManyRows(probe: p, reader: true))
        try XCTUnwrap(p.proxy).scrollTo(150, anchor: .top)
        pump()
        let found = frames(["name 150", "count 150 = 0"], in: root)
        let first = try XCTUnwrap(found["name 150"], "row 150 not built")
        let scroll = try scrollView(in: root)
        var pt = POINT(x: first.left, y: first.top)
        ScreenToClient(scroll, &pt)
        XCTAssertLessThan(abs(pt.y), 4, "its first row isn't at the top: \(pt.y)")
    }

    /// The same in a Section, beside another view: the row's id is then a
    /// split row's id around a section item's id around a path ending in
    /// the element's id. In a List and in a LazyVStack; and a ForEach of
    /// one-view rows beside a view in a Section, whose ids are section
    /// items around paths.
    func testScrollToARowInASection() throws {
        for list in [true, false] {
            for split in [true, false] {
                let p = Probe()
                let root = try show(SectionRows(probe: p, list: list, split: split))
                try XCTUnwrap(p.proxy).scrollTo(150, anchor: .top)
                pump()
                let name = "\(list ? "List" : "LazyVStack"), \(split ? "two" : "one")-view rows"
                let found = frames(["name 150"], in: root)
                let scroll = try scrollView(in: root)
                guard let first = found["name 150"] else {
                    XCTFail("\(name): row 150 not built")
                    DestroyWindow(root)
                    continue
                }
                var pt = POINT(x: first.left, y: first.top)
                ScreenToClient(scroll, &pt)
                XCTAssertLessThan(abs(pt.y), 4, "\(name): row 150 isn't at the top: \(pt.y)")
                DestroyWindow(root)
                pump()
            }
        }
    }

    /// A long List whose rows are single views builds only the rows shown and
    /// evaluates no other row's body.
    func testALongListStaysLazy() throws {
        let p = Probe()
        let root = try show(List { ForEach(0..<2000, id: \.self) { CountingRow(id: $0, probe: p) } })
        let built = try lazyStack(in: root).builtIndices
        XCTAssertLessThan(built.count, 100)
        XCTAssertEqual(p.evaluated.subtracting(built), [], "bodies of unshown rows were evaluated")
        XCTAssertTrue(texts(in: root).contains("row 0"))
    }
}

// MARK: - Fixtures

private struct Two: View {
    var body: some View { Text("a"); Text("b") }
}

private struct TwoWithState: View {
    @State var n = 0
    var body: some View { Text("a"); Text(n < 0 ? "x" : "b") }
}

private struct Nothing: View {
    var body: some View { EmptyView() }
}

private struct SectionBody: View {
    var body: some View { Section { Text("item 2") } header: { Text("h2") } }
}

private struct Varying: View {
    let probe: Probe
    @State var n = 2
    @State var other = 0
    var body: some View {
        let _ = { probe.counts[0] = $n; probe.counts[1] = $other }()
        ForEach(0..<n, id: \.self) { i in
            Text(i == 0 ? "v0 of \(n), other \(other)" : "v\(i)")
        }
    }
}

private struct Sibling: View {
    let probe: Probe
    @State var n = 0
    var body: some View {
        let _ = { probe.counts[9] = $n }()
        Text("sibling \(n)")
    }
}

private struct VaryingList: View {
    let probe: Probe
    var body: some View {
        List { Varying(probe: probe); Sibling(probe: probe) }
    }
}

/// Two views: its name and its own count.
private struct NamedCounter: View {
    let id: Int
    let probe: Probe
    @State var n = 0
    var body: some View {
        let _ = { probe.counts[id] = $n }()
        Text("name \(id)")
        Text("count \(id) = \(n)")
    }
}

/// Row 0's views, 2 at first, from its own state (`counts[-1]`).
private struct Grows: View {
    let probe: Probe
    @State var n = 2
    var body: some View {
        let _ = { probe.counts[-1] = $n }()
        ForEach(0..<n, id: \.self) { Text("grows \($0)") }
    }
}

private struct ManyRows: View {
    let probe: Probe
    var varying = false
    var reader = false
    var list = true
    var body: some View {
        ScrollViewReader { proxy in
            let _ = { probe.proxy = proxy }()
            if list {
                List {
                    if varying { Grows(probe: probe) }
                    ForEach(0..<300, id: \.self) { NamedCounter(id: $0, probe: probe) }
                }
            } else {
                ScrollView {
                    LazyVStack {
                        if varying { Grows(probe: probe) }
                        ForEach(0..<300, id: \.self) { NamedCounter(id: $0, probe: probe) }
                    }
                }
            }
        }
    }
}

private struct SectionRows: View {
    let probe: Probe
    let list: Bool
    let split: Bool
    var body: some View {
        ScrollViewReader { proxy in
            let _ = { probe.proxy = proxy }()
            if list {
                List { section }
            } else {
                ScrollView { LazyVStack { section } }
            }
        }
    }

    private var section: some View {
        Section {
            Text("first")
            ForEach(0..<300, id: \.self) { id in
                if split { NamedCounter(id: id, probe: probe) } else { Text("name \(id)") }
            }
        } header: {
            Text("header")
        }
    }
}

private struct CountingRow: View {
    let id: Int
    let probe: Probe
    var body: some View {
        let _ = { probe.bodies += 1; probe.evaluated.insert(id) }()
        Text("row \(id)")
    }
}
