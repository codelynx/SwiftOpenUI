import XCTest
import Foundation
import Observation
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// A custom view whose body is a list of views contributes each of them to
// its container, with or without state (docs/proposals/multi-view-bodies.md):
// `HStack { Two(); Text("c") }` lays out three views, as in SwiftUI.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIMultiViewBodiesTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, multiTestProc, 95, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let multiTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private func className(of hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 64)
    GetClassNameW(hwnd, &buffer, Int32(buffer.count))
    return String(decodingCString: buffer, as: UTF16.self)
}

private func rect(_ hwnd: HWND) -> RECT {
    var r = RECT()
    GetWindowRect(hwnd, &r)
    return r
}

/// The text windows under `root` whose text is one of `names`, by text.
private func labels(_ names: [String], in root: HWND) -> [String: RECT] {
    var result: [String: RECT] = [:]
    for hwnd in descendants(of: root) {
        let text = windowText(of: hwnd)
        if names.contains(text), className(of: hwnd).lowercased() != "button" { result[text] = rect(hwnd) }
    }
    return result
}

private func texts(in root: HWND) -> [String] {
    descendants(of: root).map(windowText(of:)).filter { !$0.isEmpty }
}

private func pump(_ ms: DWORD = 80) {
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

private final class Probe {
    var log: [String] = []
    var bodies = 0
    var counts: [Int: Binding<Int>] = [:]
    var field: Binding<String>?
}

final class Win32MultiViewBodiesTests: XCTestCase {
    override func tearDown() {
        if let testWindow {
            while let child = GetWindow(testWindow, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    private func show<V: View>(_ view: V) throws -> HWND {
        let root = try XCTUnwrap(winRenderRootView(view, in: testContext()))
        pump()
        return root
    }

    // MARK: Layout

    /// Side by side in an HStack, one below another in a VStack, the views
    /// of a body each with the stack's spacing; with and without state.
    func testStacksLayOutEachViewOfABody() throws {
        var wrong: [String] = []
        func check<V: View>(_ name: String, _ axis: String, _ view: V) throws {
            let root = try show(view)
            defer { tearDown() }
            let found = labels(["a", "b", "c"], in: root)
            guard found.count == 3, let a = found["a"], let b = found["b"], let c = found["c"] else {
                wrong.append("\(name): \(found.keys.sorted())")
                return
            }
            let ordered = axis == "H"
                ? a.right <= b.left && b.right <= c.left && a.top == b.top && b.top == c.top
                : a.bottom <= b.top && b.bottom <= c.top
            if axis == "Z" {
                if a.left != b.left && a.top != b.top { wrong.append("\(name): not on top of each other") }
            } else if !ordered {
                wrong.append("\(name): a \(a.left),\(a.top) b \(b.left),\(b.top) c \(c.left),\(c.top)")
            } else {
                let gaps = axis == "H" ? [b.left - a.right, c.left - b.right] : [b.top - a.bottom, c.top - b.bottom]
                // Padding on a and b widens their gaps: 2 + 10 + 2, then 2 + 10.
                let want = name.contains("padding") ? [gaps[1] + 2, gaps[1]] : [gaps[1], gaps[1]]
                if gaps != want { wrong.append("\(name): gaps \(gaps), want the stack's spacing twice") }
            }
        }
        try check("HStack Two", "H", HStack(spacing: 10) { Two(); Text("c") })
        try check("HStack TwoWithState", "H", HStack(spacing: 10) { TwoWithState(); Text("c") })
        try check("VStack Two", "V", VStack(spacing: 10) { Two(); Text("c") })
        try check("VStack TwoWithState", "V", VStack(spacing: 10) { TwoWithState(); Text("c") })
        try check("ZStack Two", "Z", ZStack { Two(); Text("c") })
        try check("HStack nested", "H", HStack(spacing: 10) { Wrapping(); Text("c") })
        try check("HStack Group", "H", HStack(spacing: 10) { Group { Two() }; Text("c") })
        try check("HStack AnyView", "H", HStack(spacing: 10) { AnyView(Two()); Text("c") })
        try check("HStack padding", "H", HStack(spacing: 10) { Two().padding(2); Text("c") })
        try check("HStack ForEach body", "H", HStack(spacing: 10) { Each(names: ["a", "b"]); Text("c") })
        XCTAssertEqual(wrong, [], wrong.joined(separator: "\n"))
    }

    /// An empty body takes no place and adds no spacing.
    func testAnEmptyBodyTakesNoPlace() throws {
        let root = try show(HStack(spacing: 20) { Text("a"); Each(names: []); Text("b") })
        let found = labels(["a", "b"], in: root)
        let reference = try show(HStack(spacing: 20) { Text("a"); Text("b") })
        let expected = labels(["a", "b"], in: reference)
        XCTAssertEqual(found["b"].map { $0.left - found["a"]!.right }, expected["b"].map { $0.left - expected["a"]!.right })
    }

    /// In a GridRow, a cell each; in a Grid, a row each.
    func testGridsLayOutEachViewOfABody() throws {
        let row = try show(Grid { GridRow { TwoWithState(); Text("c") } })
        let cells = labels(["a", "b", "c"], in: row)
        XCTAssertEqual(Set(cells.values.map(\.top)).count, 1, "not one row: \(cells)")
        XCTAssertEqual(Set(cells.values.map(\.left)).count, 3, "not three cells: \(cells)")
        tearDown()

        let grid = try show(Grid { Two(); GridRow { Text("c"); Text("d") } })
        let rows = labels(["a", "b", "c"], in: grid)
        XCTAssertEqual(Set(rows.values.map(\.top)).count, 3, "a and b aren't rows of their own: \(rows)")
    }

    // MARK: State

    /// A view showing 2, 3, 0, then 1 views: it and its siblings keep their
    /// state; only the views that come or go appear or disappear.
    func testAChangingNumberOfViewsKeepsState() throws {
        let p = Probe()
        let root = try show(HStack { Varying(probe: p); Counter(id: 9, probe: p) })
        p.counts[9]?.wrappedValue = 5
        p.counts[1]?.wrappedValue = 7   // Varying's own other state
        pump()
        p.log = []
        let steps: [(Int, [String])] = [
            (3, ["appear v2"]),
            (0, ["disappear v0", "disappear v1", "disappear v2"]),
            (1, ["appear v0"]),
        ]
        for (n, appearance) in steps {
            p.counts[0]?.wrappedValue = n
            pump()
            let shown = texts(in: root)
            XCTAssertEqual(shown.filter { $0.hasPrefix("v") }.count, n, "\(n): \(shown)")
            XCTAssertTrue(shown.contains("counter 9 = 5"), "\(n): the sibling lost its state: \(shown)")
            if n > 0 { XCTAssertTrue(shown.contains("v0 of \(n), other 7"), "\(n): its own state: \(shown)") }
            XCTAssertEqual(p.log.filter { !$0.contains("counter") }.sorted(), appearance.sorted(), "\(n)")
            XCTAssertFalse(p.log.contains { $0.contains("counter") }, "\(n): the sibling appeared again: \(p.log)")
            p.log = []
        }
    }

    /// Two views of one type side by side keep their state apart.
    func testTwoOfOneTypeKeepStateApart() throws {
        let p = Probe()
        let root = try show(HStack { SplitCounter(id: 1, probe: p); SplitCounter(id: 2, probe: p) })
        p.counts[1]?.wrappedValue = 4
        pump()
        let shown = texts(in: root)
        XCTAssertTrue(shown.contains("split 1 = 4"), "\(shown)")
        XCTAssertTrue(shown.contains("split 2 = 0"), "\(shown)")
        XCTAssertEqual(labels(["split 1 = 4", "split 2 = 0"], in: root).count, 2)
    }

    /// A change in a split view lays out the views around it again, and a
    /// TextField beside it keeps its focus, text and cursor.
    func testAChangeUpdatesTheViewsAround() throws {
        let p = Probe()
        let root = try show(Beside(probe: p))
        let field = try XCTUnwrap(descendants(of: root).first { className(of: $0).lowercased() == "edit" })
        ShowWindow(testWindow, SW_SHOWNOACTIVATE)
        defer { ShowWindow(testWindow, SW_HIDE) }
        SetFocus(field)
        let typed: [WCHAR] = Array("hello".utf16) + [0]
        _ = typed.withUnsafeBufferPointer { SetWindowTextW(field, $0.baseAddress!) }
        let command = WPARAM(WPARAM(GetDlgCtrlID(field)) | (WPARAM(EN_CHANGE) << 16))
        SendMessageW(field, UINT(WM_COMMAND), command, LPARAM(Int(bitPattern: field)))
        SendMessageW(field, UINT(EM_SETSEL), 2, 2)
        pump()
        let before = labels(["c"], in: root)["c"]
        p.counts[3]?.wrappedValue = 123456
        pump()
        let after = labels(["c"], in: root)["c"]
        XCTAssertTrue(texts(in: root).contains("grow 123456"), "\(texts(in: root))")
        XCTAssertGreaterThan(after?.left ?? 0, before?.left ?? 0, "c didn't move")
        let current = try XCTUnwrap(descendants(of: root).first { className(of: $0).lowercased() == "edit" })
        XCTAssertEqual(windowText(of: current), "hello")
        XCTAssertEqual(GetFocus(), current, "the field lost its focus")
        var start: DWORD = 0, stop: DWORD = 0
        SendMessageW(current, UINT(EM_GETSEL), WPARAM(UInt(bitPattern: withUnsafeMutablePointer(to: &start) { Int(bitPattern: $0) })),
                     LPARAM(withUnsafeMutablePointer(to: &stop) { Int(bitPattern: $0) }))
        XCTAssertEqual([start, stop], [2, 2], "the cursor moved")
    }

    /// Models read in a split view's body update it.
    func testModelsReadInASplitBody() throws {
        let object = SplitObject()
        let observable = SplitObservable()
        let root = try show(HStack { ModelReader(object: object, observable: observable); Text("c") })
        XCTAssertEqual(labels(["object 0", "observable 0", "c"], in: root).count, 3, "\(texts(in: root))")
        object.value = 1
        pump()
        XCTAssertTrue(texts(in: root).contains("object 1"), "\(texts(in: root))")
        observable.value = 2
        pump()
        XCTAssertTrue(texts(in: root).contains("observable 2"), "\(texts(in: root))")
    }

    /// One body evaluation per update.
    func testOneBodyEvaluationPerUpdate() throws {
        let p = Probe()
        _ = try show(HStack { SplitCounter(id: 1, probe: p); Text("c") })
        p.bodies = 0
        p.counts[1]?.wrappedValue = 1
        pump()
        XCTAssertEqual(p.bodies, 1)
    }

    /// A lazy row built when it scrolls in is split as the first rows are,
    /// keeps its state when it scrolls away and back, and updates.
    func testALazyRowBuiltLaterIsSplit() throws {
        let p = Probe()
        let root = try show(LazyRows(probe: p))
        let scroll = try XCTUnwrap(([root] + descendants(of: root)).first { className(of: $0) == "SwiftUIScrollView" })
        func page(_ code: Int32, times: Int) {
            for _ in 0..<times { SendMessageW(scroll, UINT(WM_VSCROLL), WPARAM(code), 0); pump(20) }
            pump()
        }
        func rowLayout(_ id: Int) -> String? {
            let found = labels(["a\(id)", "b\(id)", "c\(id)"], in: root)
            guard found.count == 3, let a = found["a\(id)"], let b = found["b\(id)"], let c = found["c\(id)"] else { return nil }
            return a.right <= b.left && b.right <= c.left && a.top == c.top ? "side by side" : "stacked"
        }
        XCTAssertEqual(rowLayout(0), "side by side", "the first row")
        page(SB_PAGEDOWN, times: 30)
        // Rows far below the first screen, built on scroll.
        let built = texts(in: root).filter { $0.hasPrefix("a") }.compactMap { Int($0.dropFirst()) }
        let later = try XCTUnwrap(built.filter { $0 > 20 && labels(["c\($0)"], in: root).count == 1 }.min(), "no later row built")
        XCTAssertEqual(rowLayout(later), "side by side", "row \(later), built on scroll")
        p.counts[later]?.wrappedValue = 5
        pump()
        XCTAssertTrue(texts(in: root).contains("n\(later) = 5"), "row \(later) didn't update")
        page(SB_PAGEUP, times: 60)
        page(SB_PAGEDOWN, times: 30)
        XCTAssertTrue(texts(in: root).contains("n\(later) = 5"), "row \(later) lost its state")
        XCTAssertEqual(rowLayout(later), "side by side")
    }

    /// A tab picked after launch is split, and its split views update.
    func testATabPickedLaterIsSplit() throws {
        let p = Probe()
        let root = try show(TabView {
            Tab("One") { Text("first") }
            Tab("Two") { HStack { SplitCounter(id: 1, probe: p); Text("c") } }
        })
        let two = try XCTUnwrap(descendants(of: root).first { windowText(of: $0) == "Two" && className(of: $0).lowercased() == "button" })
        XCTAssertTrue(dispatchCommand(wParam: WPARAM(GetDlgCtrlID(two))))
        pump()
        let found = labels(["split 1 = 0", "second 1", "c"], in: root)
        XCTAssertEqual(found.count, 3, "\(texts(in: root))")
        XCTAssertEqual(Set(found.values.map(\.top)).count, 1, "not side by side: \(found)")
        p.counts[1]?.wrappedValue = 3
        pump()
        XCTAssertTrue(texts(in: root).contains("split 1 = 3"), "\(texts(in: root))")
        XCTAssertEqual(Set(labels(["split 1 = 3", "second 1", "c"], in: root).values.map(\.top)).count, 1)
    }

    /// A modifier over a custom view rendered on its own applies to each
    /// view: Two().padding(10) as a window's root pads a and b apart.
    func testAModifiedCustomViewOnItsOwnIsSplit() throws {
        let root = try show(Two().padding(10))
        let found = labels(["a", "b"], in: root)
        let a = try XCTUnwrap(found["a"]), b = try XCTUnwrap(found["b"])
        XCTAssertEqual(b.top - a.bottom, 20, "not padded each: a \(a.top)...\(a.bottom), b \(b.top)...\(b.bottom)")
    }

    /// In a window whose root has no state, a split view's change shows.
    func testASplitViewUnderARootWithoutState() throws {
        let p = Probe()
        let root = try show(StatelessRoot(probe: p))
        p.counts[1]?.wrappedValue = 6
        pump()
        XCTAssertTrue(texts(in: root).contains("split 1 = 6"), "\(texts(in: root))")
        XCTAssertEqual(labels(["split 1 = 6", "c"], in: root).count, 2)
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

private struct Wrapping: View {
    var body: some View { Two() }
}

private struct Each: View {
    let names: [String]
    var body: some View { ForEach(names, id: \.self) { Text($0) } }
}

private struct Counter: View {
    let id: Int
    let probe: Probe
    @State var n = 0
    var body: some View {
        let _ = { probe.counts[id] = $n }()
        Text("counter \(id) = \(n)")
            .onAppear { probe.log.append("appear counter \(id)") }
            .onDisappear { probe.log.append("disappear counter \(id)") }
    }
}

/// Its body shows `n` views, from its own state.
private struct Varying: View {
    let probe: Probe
    @State var n = 2
    @State var other = 0
    var body: some View {
        let _ = { probe.counts[0] = $n; probe.counts[1] = $other }()
        ForEach(0..<n, id: \.self) { i in
            Text(i == 0 ? "v0 of \(n), other \(other)" : "v\(i)")
                .onAppear { probe.log.append("appear v\(i)") }
                .onDisappear { probe.log.append("disappear v\(i)") }
        }
    }
}

private struct SplitCounter: View {
    let id: Int
    let probe: Probe
    @State var n = 0
    var body: some View {
        let _ = { probe.counts[id] = $n; probe.bodies += 1 }()
        Text("split \(id) = \(n)")
        Text("second \(id)")
    }
}

private struct Grow: View {
    let probe: Probe
    @State var n = 0
    var body: some View {
        let _ = { probe.counts[3] = $n }()
        Text("grow \(n)")
        Text("more")
    }
}

private struct Beside: View {
    let probe: Probe
    @State var text = ""
    var body: some View {
        VStack {
            TextField("field", text: $text)
            HStack { Grow(probe: probe); Text("c") }
        }
    }
}

private final class SplitObject: SwiftOpenUI.ObservableObject {
    @SwiftOpenUI.Published var value = 0
}

@available(macOS 14.0, iOS 17.0, *)
@Observable
private final class SplitObservable {
    var value = 0
}

private struct ModelReader: View {
    @SwiftOpenUI.ObservedObject var object: SplitObject
    let observable: SplitObservable
    var body: some View {
        Text("object \(object.value)")
        Text("observable \(observable.value)")
    }
}

private struct StatelessRoot: View {
    let probe: Probe
    var body: some View {
        HStack { SplitCounter(id: 1, probe: probe); Text("c") }
    }
}

private struct LazyRow: View {
    let id: Int
    let probe: Probe
    @State var n = 0
    var body: some View {
        let _ = { probe.counts[id] = $n }()
        Text("a\(id)")
        Text("b\(id)")
        Text("n\(id) = \(n)")
    }
}

private struct LazyRows: View {
    let probe: Probe
    var body: some View {
        ScrollView(.vertical) {
            LazyVStack {
                ForEach(0..<200, id: \.self) { i in HStack { LazyRow(id: i, probe: probe); Text("c\(i)") } }
            }
        }
    }
}
