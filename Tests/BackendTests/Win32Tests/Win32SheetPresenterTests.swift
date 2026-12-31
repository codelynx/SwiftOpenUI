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

/// The windows the test window owns, directly or through another: its open
/// sheets, and the sheets opened from inside them.
private func ownedWindows() -> [HWND] {
    guard let testWindow else { return [] }
    var owned: [HWND] = []
    var window = GetTopWindow(nil)
    while let w = window {
        var owner = GetWindow(w, UINT(GW_OWNER))
        while let o = owner, o != testWindow { owner = GetWindow(o, UINT(GW_OWNER)) }
        if owner != nil, IsWindowVisible(w) { owned.append(w) }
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

/// A sheet presenter that comes and goes, inside a TabView page or a
/// NavigationStack's root page. The sheet's binding is the parent's, so it
/// stays true when the presenter goes.
private struct ComingAndGoing: View {
    enum Place { case plain, tab, navigation }
    let place: Place
    var cover = false
    @SwiftOpenUI.State private var show = true
    @SwiftOpenUI.State private var open = false
    @SwiftOpenUI.State private var path = NavigationPath()
    @SwiftOpenUI.State private var other = 0
    var body: some View {
        expose("show", $show)
        expose("open", $open)
        expose("pushed", Binding(get: { !path.isEmpty }, set: { if $0 { path.append(1) } else { path = NavigationPath() } }))
        if win32CurrentPassLifecycle()?.recorder.isInPass == true { counter = $other }
        return VStack {
            Text("other \(other)")
            switch place {
            case .plain:
                if show { Presenter(isPresented: $open, cover: cover) }
            case .tab:
                TabView {
                    Tab("One") { Presenter(isPresented: $open, cover: cover) }
                    Tab("Two") { Text("page two") }
                }
            case .navigation:
                NavigationStack(path: $path) {
                    Presenter(isPresented: $open, cover: cover).navigationDestination(for: Int.self) { Text("page \($0)") }
                }
            }
        }
    }
}

private struct Presenter: View {
    @SwiftOpenUI.Binding var isPresented: Bool
    let cover: Bool
    var body: some View {
        if cover {
            Text("anchor").fullScreenCover(isPresented: $isPresented, onDismiss: { dismissed.append("p") }) {
                Text("sheet P")
            }
        } else {
            Text("anchor").sheet(isPresented: $isPresented, onDismiss: { dismissed.append("p") }) { Text("sheet P") }
        }
    }
}

/// A cover whose content has a cover and a sheet of its own.
private struct NestedInACover: View {
    @SwiftOpenUI.State private var a = false
    var body: some View {
        expose("a", $a)
        return Text("anchor")
            .fullScreenCover(isPresented: $a, onDismiss: { dismissed.append("a") }) { InnerOfACover() }
    }
}

private struct InnerOfACover: View {
    @SwiftOpenUI.State private var b = false
    @SwiftOpenUI.State private var c = false
    var body: some View {
        expose("b", $b)
        expose("c", $c)
        return Text("sheet A")
            .fullScreenCover(isPresented: $b, onDismiss: { dismissed.append("b") }) { Text("sheet B") }
            .sheet(isPresented: $c, onDismiss: { dismissed.append("c") }) { Text("sheet C") }
    }
}

/// Two covers on one view. Their content is named "sheet …" for `openSheets`.
private struct TwoCovers: View {
    @SwiftOpenUI.State private var a = false
    @SwiftOpenUI.State private var b = false
    @SwiftOpenUI.State private var other = 0
    var body: some View {
        expose("a", $a)
        expose("b", $b)
        if win32CurrentPassLifecycle()?.recorder.isInPass == true { counter = $other }
        return VStack { Text("anchor \(other)"); ForEach(0..<other) { Text("row \($0)") } }
            .fullScreenCover(isPresented: $a, onDismiss: { dismissed.append("a") }) { Text("sheet A") }
            .fullScreenCover(isPresented: $b, onDismiss: { dismissed.append("b") }) { Text("sheet B") }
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

    /// The presenting view goes: its sheet closes and onDismiss runs once.
    /// isPresented stays, so the view coming back opens exactly one.
    func testASheetClosesWhenItsPresenterGoes() throws {
        try show(ComingAndGoing(place: .plain))
        set("open", true)
        XCTAssertEqual(openSheets(), ["sheet P"])
        counter?.wrappedValue = 1
        pump()
        XCTAssertEqual(openSheets(), ["sheet P"], "a parent rebuild closed it")
        set("show", false)
        XCTAssertEqual(openSheets(), [], "it stayed open with no presenter")
        XCTAssertEqual(dismissed, ["p"])
        XCTAssertEqual(states["open"]?.wrappedValue, true, "isPresented changed")
        set("show", true)
        XCTAssertEqual(openSheets(), ["sheet P"], "the returning presenter didn't open exactly one")
        XCTAssertEqual(dismissed, ["p"])
    }

    /// The whole view goes: its sheet closes too.
    func testASheetClosesWhenItsHostGoes() throws {
        let root = try show(ComingAndGoing(place: .plain))
        set("open", true)
        XCTAssertEqual(openSheets(), ["sheet P"])
        DestroyWindow(root)
        pump()
        XCTAssertEqual(openSheets(), [], "it stayed open with no presenter")
        XCTAssertEqual(dismissed, ["p"])
    }

    /// An unselected tab or a covered page presents nothing, as in SwiftUI
    /// (macOS 27.3.1): hiding it closes its sheet, running onDismiss but
    /// keeping isPresented, and showing it opens the sheet again.
    func testASheetClosesOnAHiddenTabOrACoveredPageAndComesBack() throws {
        let tabs = try show(ComingAndGoing(place: .tab))
        set("open", true)
        XCTAssertEqual(openSheets(), ["sheet P"])
        try pick("Two", in: tabs)
        counter?.wrappedValue = 1
        pump()
        XCTAssertEqual(openSheets(), [], "an unselected tab kept it")
        XCTAssertEqual(dismissed, ["p"])
        try pick("One", in: tabs)
        counter?.wrappedValue = 2
        pump()
        XCTAssertEqual(openSheets(), ["sheet P"], "it didn't come back")
        XCTAssertEqual(dismissed, ["p"])
        tearDown()
        setUp()

        try show(ComingAndGoing(place: .navigation))
        set("open", true)
        XCTAssertEqual(openSheets(), ["sheet P"])
        set("pushed", true)
        XCTAssertEqual(openSheets(), [], "a covered page kept it")
        XCTAssertEqual(dismissed, ["p"])
        set("pushed", false)
        XCTAssertEqual(openSheets(), ["sheet P"], "it didn't come back")
        XCTAssertEqual(dismissed, ["p"])
    }

    /// Closing a sheet closes the sheet opened from inside it.
    func testASheetInsideASheetClosesWithIt() throws {
        try show(NestedSheets())
        set("a", true)
        set("b", true)
        XCTAssertEqual(openSheets(), ["sheet A", "sheet B"])
        set("a", false)
        XCTAssertEqual(openSheets(), [], "the inner sheet stayed open")
        XCTAssertEqual(Set(dismissed), ["a", "b"])
        XCTAssertEqual(dismissed.count, 2)
    }

    func testTwoCoverModifiersEachShowTheirOwn() throws {
        try show(TwoCovers())
        set("a", true)
        XCTAssertEqual(openSheets(), ["sheet A"])
        counter?.wrappedValue = 1
        pump()
        XCTAssertEqual(openSheets(), ["sheet A"], "a rebuild closed the cover")
        set("b", true)
        XCTAssertEqual(openSheets(), ["sheet A", "sheet B"])
        set("a", false)
        XCTAssertEqual(openSheets(), ["sheet B"])
        XCTAssertEqual(dismissed, ["a"], "the wrong onDismiss ran")
    }

    /// As for a sheet: the cover closes when its presenting view or host
    /// goes, and stays for a parent rebuild, a hidden tab or a covered page.
    func testACoverClosesWhenItsPresenterGoes() throws {
        try show(ComingAndGoing(place: .plain, cover: true))
        set("open", true)
        XCTAssertEqual(openSheets(), ["sheet P"])
        counter?.wrappedValue = 1
        pump()
        XCTAssertEqual(openSheets(), ["sheet P"], "a parent rebuild closed it")
        set("show", false)
        XCTAssertEqual(openSheets(), [], "it stayed open with no presenter")
        XCTAssertEqual(dismissed, ["p"])
        XCTAssertEqual(states["open"]?.wrappedValue, true, "isPresented changed")
        set("show", true)
        XCTAssertEqual(openSheets(), ["sheet P"], "the returning presenter didn't open exactly one")
        tearDown()
        setUp()

        let root = try show(ComingAndGoing(place: .plain, cover: true))
        set("open", true)
        DestroyWindow(root)
        pump()
        XCTAssertEqual(openSheets(), [], "it stayed open when its host went")
        XCTAssertEqual(dismissed, ["p"])
        tearDown()
        setUp()

        let tabs = try show(ComingAndGoing(place: .tab, cover: true))
        set("open", true)
        try pick("Two", in: tabs)
        counter?.wrappedValue = 1
        pump()
        XCTAssertEqual(openSheets(), ["sheet P"], "an unselected tab closed it")
        tearDown()
        setUp()

        try show(ComingAndGoing(place: .navigation, cover: true))
        set("open", true)
        set("pushed", true)
        XCTAssertEqual(openSheets(), ["sheet P"], "a covered page closed it")
        XCTAssertEqual(dismissed, [])
    }

    /// Closing a cover closes the cover and the sheet opened from inside it.
    func testWhatACoverOpenedClosesWithIt() throws {
        try show(NestedInACover())
        set("a", true)
        set("b", true)
        set("c", true)
        XCTAssertEqual(openSheets(), ["sheet A", "sheet B", "sheet C"])
        set("a", false)
        XCTAssertEqual(openSheets(), [], "what the cover opened stayed open")
        XCTAssertEqual(Set(dismissed), ["a", "b", "c"])
        XCTAssertEqual(dismissed.count, 3)
    }

    @discardableResult
    private func show<V: View>(_ view: V) throws -> HWND {
        let root = try XCTUnwrap(winRenderView(view, in: testContext()))
        addTeardownBlock { DestroyWindow(root) }
        pump()
        return root
    }

    private func pick(_ title: String, in root: HWND) throws {
        let button = try XCTUnwrap(descendants(of: root).first { windowText(of: $0) == title }, "no tab \(title)")
        XCTAssertTrue(dispatchCommand(wParam: WPARAM(GetDlgCtrlID(button))))
        pump()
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
