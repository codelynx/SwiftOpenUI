import XCTest
import Foundation
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// #478 on Win32: `.onChange(of:)` compares a view's value with that view's
// own previous value, whichever hosts rebuild and in whatever order; and two
// children of one type in a two-child container keep their own @State.
// Ported from GTK4OnChangeTests (without its GeometryReader cases).

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIOnChangeTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, onChangeTestProc, 97, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let onChangeTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

/// Close the covers, sheets and popovers left open on the test window: the
/// window keeps one of each for all its views, so the next case's would not
/// open.
private func closePresentations() {
    guard let testWindow else { return }
    var owned: [HWND] = []
    var window = GetTopWindow(nil)
    while let w = window {
        if GetWindow(w, UINT(GW_OWNER)) == testWindow { owned.append(w) }
        window = GetWindow(w, UINT(GW_HWNDNEXT))
    }
    owned.forEach { DestroyWindow($0) }
}

final class Win32OnChangeTests: XCTestCase {
    override func setUp() {
        super.setUp()
        clearOnChangeState()
        fired = []
        states = [:]
        loops = 0
    }

    /// A child host rebuilding alone, for state no `.onChange` watches.
    func testChildRebuildAloneFiresNothing() throws {
        try show(Parent())
        set("child.other", 1)
        XCTAssertEqual(fired, [])
        set("child.other", 2)
        XCTAssertEqual(fired, [])
    }

    func testParentRebuildAfterAChildsFiresNothing() throws {
        try show(Parent())
        set("child.other", 1)
        fired = []
        set("parent.other", 1)
        XCTAssertEqual(fired, [])
    }

    /// Real changes fire once, with the view's own old value.
    func testChangesFireOnceWithTheirOldValue() throws {
        try show(Parent())
        set("parent.watched", 11)
        XCTAssertEqual(fired, ["parent 10>11"])
        fired = []
        set("child.watched", 101)
        XCTAssertEqual(fired, ["child 100>101"])
        fired = []
        set("parent.watched", 12)
        XCTAssertEqual(fired, ["parent 11>12"])
    }

    /// Siblings of one type.
    func testSiblingsKeepTheirOwnValues() throws {
        try show(Siblings())
        set("a.watched", 2)
        XCTAssertEqual(fired, ["a 1>2"])
        fired = []
        set("b.other", 1)
        XCTAssertEqual(fired, [])
        set("b.watched", 51)
        XCTAssertEqual(fired, ["b 50>51"])
    }

    /// A view with an `.onChange` appearing before others doesn't shift them.
    func testInsertingAViewFiresNothing() throws {
        try show(Inserting())
        set("inserted", 1)
        XCTAssertEqual(fired, [])
        set("inserted", 0)
        XCTAssertEqual(fired, [])
    }

    /// Two modifiers on one view, and an optional value.
    func testChainedAndOptionalValues() throws {
        try show(Chained())
        set("n", 1)
        XCTAssertEqual(fired.sorted(), ["double 0>2", "n 0>1", "optional nil>1"])
        fired = []
        set("n", 2)
        XCTAssertEqual(fired.sorted(), ["double 2>4", "n 1>2", "optional 1>nil"])
    }

    /// Two views in every container, each with values of its own.
    func testContainersKeepViewsApart() throws {
        try assertApart("VStack") { a, b in VStack { a; b } }
        try assertApart("HStack") { a, b in HStack { a; b } }
        try assertApart("ZStack") { a, b in ZStack { a; b } }
        try assertApart("Group") { a, b in Group { a; b } }
        try assertApart("Group in VStack") { a, b in VStack { Group { a }; Group { b } } }
        try assertApart("modified Group") { a, b in VStack { Group { a; b }.padding() } }
        try assertApart("Form") { a, b in Form { a; b } }
        try assertApart("Section") { a, b in Section("s") { a; b } }
        try assertApart("List") { a, b in List { a; b } }
        try assertApart("ScrollView") { a, b in ScrollView { a; b } }
        try assertApart("Grid") { a, b in Grid { GridRow { a; b } } }
        try assertApart("Grid rows") { a, b in Grid { GridRow { a }; GridRow { b } } }
        try assertApart("LazyVStack") { a, b in LazyVStack { a; b } }
        try assertApart("overlay") { a, b in a.overlay { b } }
        try assertApart("background") { a, b in a.background { b } }
        try assertApart("Section header") { a, b in Section(content: { a }, header: { b }) }
        try assertApart("safeAreaInset") { a, b in a.safeAreaInset(edge: .bottom) { b } }
        try assertApart("DisclosureGroup") { a, b in DisclosureGroup("d", isExpanded: alwaysOpen) { a; b } }
        try assertApart("Button labels") { a, b in VStack { Button(action: {}) { a }; Button(action: {}) { b } } }
        try assertApart("AnyView") { a, b in VStack { AnyView(a); AnyView(b) } }
        // Not Menu: on Win32 its content becomes native menu items, not views.
        try assertApart("DisclosureGroup label") { a, b in
            DisclosureGroup(isExpanded: true, content: { b }, label: { a })
        }
        try assertApart("split view") { a, b in NavigationSplitView { a } detail: { b } }
        try assertApart("TabView") { a, b in TabView { Tab("a") { VStack { a; b } } } }
        try assertApart("NavigationStack") { a, b in NavigationStack { VStack { a; b } } }
        try assertApart("toolbar") { a, b in a.toolbar { ToolbarItem { b } } }
        try assertApart("toolbar items") { a, b in
            Text("content").toolbar { ToolbarItem(placement: .leading) { a }; ToolbarItem { b } }
        }
        try assertApart("toolbar in a NavigationStack") { a, b in NavigationStack { a.toolbar { ToolbarItem { b } } } }
        try assertApart("toolbar group") { a, b in Text("content").toolbar { ToolbarItemGroup { a; b } } }
        try assertApart("toolbar group in a NavigationStack") { a, b in
            NavigationStack { Text("content").toolbar { ToolbarItemGroup(placement: .cancellationAction) { a; b } } }
        }
    }

    private func assertApart<V: View>(_ name: String, line: UInt = #line,
                                      @ViewBuilder _ wrap: @escaping (Row, Row) -> V) throws {
        fired = []; states = [:]
        clearOnChangeState()
        try show(Pair(wrap: wrap))
        set("pair.other", 1)
        XCTAssertEqual(fired, [], "\(name): fired with nothing changed", line: line)
        fired = []
        set("pair.n", 1)
        XCTAssertEqual(fired.sorted(), ["a 10>11", "b 20>21"], name, line: line)
    }

    /// A TabView's hidden page is built only to be measured: its views run
    /// no actions.
    func testHiddenTabPageRunsNoActions() throws {
        try show(Pair { a, b in TabView { Tab("a") { a }; Tab("b") { b } } })
        set("pair.n", 1)
        XCTAssertEqual(fired, ["a 10>11"])
        fired = []
        set("pair.n", 2)
        XCTAssertEqual(fired, ["a 11>12"])
    }

    /// `@State` in two views of one type survives the parent's rebuild, each
    /// view keeping its own.
    func testTwoChildContainersKeepStateApart() throws {
        try assertStateApart("overlay") { a, b in a.overlay { b } }
        try assertStateApart("safeAreaInset") { a, b in a.safeAreaInset(edge: .bottom) { b } }
        try assertStateApart("split view") { a, b in NavigationSplitView { a } detail: { b } }
        try assertStateApart("three columns") { a, b in
            NavigationSplitView { Text("s") } content: { a } detail: { b }
        }
        try assertStateApart("DisclosureGroup label") { a, b in
            DisclosureGroup(isExpanded: true, content: { b }, label: { a })
        }
        try assertStateApart("Section header") { a, b in Section(content: { a }, header: { b }) }
        try assertStateApart("popover") { a, b in a.popover(isPresented: alwaysOpen) { b } }
        try assertStateApart("fullScreenCover") { a, b in a.fullScreenCover(isPresented: alwaysOpen) { b } }
        try assertStateApart("sheet") { a, b in a.sheet(isPresented: alwaysOpen) { b } }
        try assertStateApart("toolbar") { a, b in a.toolbar { ToolbarItem { b } } }
        try assertStateApart("toolbar items") { a, b in
            Text("content").toolbar { ToolbarItem(placement: .leading) { a }; ToolbarItem { b } }
        }
        try assertStateApart("toolbar in a NavigationStack") { a, b in NavigationStack { a.toolbar { ToolbarItem { b } } } }
        try assertStateApart("toolbar group") { a, b in Text("content").toolbar { ToolbarItemGroup { a; b } } }
        try assertStateApart("toolbar group in a NavigationStack") { a, b in
            NavigationStack { Text("content").toolbar { ToolbarItemGroup(placement: .cancellationAction) { a; b } } }
        }
        try assertStateApart("background view") { a, b in a.background { b } }
    }

    private func assertStateApart<V: View>(_ name: String, line: UInt = #line,
                                           @ViewBuilder _ wrap: @escaping (Watcher, Watcher) -> V) throws {
        fired = []; states = [:]
        clearOnChangeState()
        try show(StatePair(wrap: wrap))
        set("a.watched", 2)
        set("b.watched", 51)
        fired = []
        set("pair.other", 1)
        XCTAssertEqual(states["a.watched"]?.wrappedValue, 2, "\(name): a", line: line)
        XCTAssertEqual(states["b.watched"]?.wrappedValue, 51, "\(name): b", line: line)
        XCTAssertEqual(fired, [], name, line: line)
    }

    /// Content that stays open while its presenter rebuilds doesn't disappear.
    func testOpenContentDoesNotDisappear() throws {
        try assertNothingDisappears("popover") { a, b in a.popover(isPresented: alwaysOpen) { b } }
        try assertNothingDisappears("fullScreenCover") { a, b in a.fullScreenCover(isPresented: alwaysOpen) { b } }
        try assertNothingDisappears("sheet") { a, b in a.sheet(isPresented: alwaysOpen) { b } }
    }

    private func assertNothingDisappears<V: View>(_ name: String, line: UInt = #line,
                                                  @ViewBuilder _ wrap: @escaping (Appearing, Appearing) -> V) throws {
        // The last case's presentation: its content, with a host of its own,
        // disappears when it closes.
        closePresentations()
        fired = []; states = [:]; appearances = []
        try show(Presenting(content: wrap(Appearing(name: "a"), Appearing(name: "b"))))
        XCTAssertEqual(appearances.sorted(), ["a on", "b on"], name, line: line)
        set("pair.other", 1)
        set("pair.other", 2)
        XCTAssertEqual(appearances.sorted(), ["a on", "b on"], "\(name): after rebuilds", line: line)
    }

    /// An action that changes state settles.
    func testActionChangingStateSettles() throws {
        try show(LoopParent())
        set("loop.other", 1)
        spin(0.3)
        XCTAssertEqual(loops, 0, "actions run with nothing watched changed")
    }

    @discardableResult
    private func show<V: View>(_ view: V) throws -> HWND {
        closePresentations()
        let root = try XCTUnwrap(winRenderView(view, in: testContext()))
        addTeardownBlock {
            DestroyWindow(root)
            closePresentations()
        }
        spin()
        XCTAssertEqual(fired, [], "fired on the first build")
        XCTAssertEqual(loops, 0, "fired on the first build")
        fired = []
        return root
    }

    private func set(_ name: String, _ value: Int) {
        guard let state = states[name] else { return XCTFail("no state \(name)") }
        state.wrappedValue = value
        spin()
    }

    private func spin(_ seconds: Double = 0.1) {
        let start = GetTickCount()
        var msg = MSG()
        repeat {
            while PeekMessageW(&msg, nil, 0, 0, UINT(PM_REMOVE)) {
                TranslateMessage(&msg)
                DispatchMessageW(&msg)
            }
            Sleep(1)
        } while Double(GetTickCount() - start) < seconds * 1000
    }
}

private let alwaysOpen = Binding<Bool>(get: { true }, set: { _ in })
nonisolated(unsafe) private var fired: [String] = []
nonisolated(unsafe) private var states: [String: Binding<Int>] = [:]
nonisolated(unsafe) private var loops = 0
/// Only from a build: a describe pass evaluates copies. A parent's rebuild
/// gives the child new storage, so keep the last.
private func expose(_ name: String, _ binding: Binding<Int>) {
    if states[name] == nil || win32CurrentPassLifecycle()?.recorder.isInPass == true { states[name] = binding }
}

private struct Watcher: View {
    let name: String
    @SwiftOpenUI.State private var watched: Int
    @SwiftOpenUI.State private var other = 0
    init(name: String, start: Int) { self.name = name; _watched = SwiftOpenUI.State(wrappedValue: start) }
    var body: some View {
        expose(name + ".watched", $watched)
        expose(name + ".other", $other)
        let name = name
        // The rows make a change rebuild, not update a text in place.
        return VStack { Text("w \(watched)"); ForEach(0..<other) { Text("row \($0)") } }
            .onChange(of: watched) { fired.append("\(name) \($0)>\($1)") }
    }
}

private struct Parent: View {
    @SwiftOpenUI.State private var watched = 10
    @SwiftOpenUI.State private var other = 0
    var body: some View {
        expose("parent.watched", $watched)
        expose("parent.other", $other)
        return VStack { Watcher(name: "child", start: 100); ForEach(0..<other) { Text("row \($0)") } }
            .onChange(of: watched) { fired.append("parent \($0)>\($1)") }
    }
}

private struct Siblings: View {
    var body: some View { VStack { Watcher(name: "a", start: 1); Watcher(name: "b", start: 50) } }
}

private struct Inserting: View {
    @SwiftOpenUI.State private var inserted = 0
    var body: some View {
        expose("inserted", $inserted)
        return VStack {
            if inserted > 0 { Text("new").onChange(of: 7) { fired.append("new \($0)>\($1)") } }
            Text("x").onChange(of: 20) { fired.append("x \($0)>\($1)") }
            Text("y").onChange(of: 30) { fired.append("y \($0)>\($1)") }
        }
    }
}

private struct LoopChild: View {
    @SwiftOpenUI.State private var other = 0
    var body: some View {
        expose("loop.other", $other)
        return VStack { ForEach(0..<(other % 5)) { Text("row \($0)") } }
            // Capped, so a loop ends the test.
            .onChange(of: 2) { _, _ in loops += 1; if loops < 50 { other += 1 } }
    }
}

private struct LoopParent: View {
    var body: some View {
        VStack { LoopChild(); Text("z").onChange(of: 3) { _, _ in loops += 1 } }.onChange(of: 1) { _, _ in loops += 1 }
    }
}

private struct Chained: View {
    @SwiftOpenUI.State private var n = 0
    var body: some View {
        expose("n", $n)
        let optional: Int? = n == 1 ? 1 : nil
        return Text("n \(n)")
            .onChange(of: n) { fired.append("n \($0)>\($1)") }
            .onChange(of: n * 2) { fired.append("double \($0)>\($1)") }
            .onChange(of: optional) {
                fired.append("optional \($0.map(String.init) ?? "nil")>\($1.map(String.init) ?? "nil")")
            }
    }
}

private struct Row: View {
    let name: String
    let value: Int
    var body: some View {
        let name = name
        return Text(name).onChange(of: value) { fired.append("\(name) \($0)>\($1)") }
    }
}

private struct Pair<V: View>: View {
    let wrap: (Row, Row) -> V
    @SwiftOpenUI.State private var n = 0
    @SwiftOpenUI.State private var other = 0
    var body: some View {
        expose("pair.n", $n)
        expose("pair.other", $other)
        return VStack { Text("\(n) \(other)"); wrap(Row(name: "a", value: 10 + n), Row(name: "b", value: 20 + n)) }
    }
}

private struct StatePair<V: View>: View {
    let wrap: (Watcher, Watcher) -> V
    @SwiftOpenUI.State private var other = 0
    var body: some View {
        expose("pair.other", $other)
        return VStack { ForEach(0..<other) { Text("row \($0)") }; wrap(Watcher(name: "a", start: 1), Watcher(name: "b", start: 50)) }
    }
}

nonisolated(unsafe) private var appearances: [String] = []

private struct Appearing: View {
    let name: String
    @SwiftOpenUI.State private var unused = 0
    var body: some View {
        let name = name
        return Text(name).onAppear { appearances.append("\(name) on") }.onDisappear { appearances.append("\(name) off") }
    }
}

private struct Presenting<V: View>: View {
    let content: V
    @SwiftOpenUI.State private var other = 0
    var body: some View {
        expose("pair.other", $other)
        return VStack { ForEach(0..<other) { Text("row \($0)") }; content }
    }
}
