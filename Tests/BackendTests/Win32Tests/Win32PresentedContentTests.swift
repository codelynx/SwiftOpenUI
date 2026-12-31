import XCTest
import Foundation
import Observation
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// What an open sheet, cover or popover shows follows its presenting view: it
// used to keep the values it was opened with. Ported from
// GTK4PresentedContentTests, without its GTK sizing and drag cases.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIPresentedContentTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, presentedTestProc, 94, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let presentedTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private func isButton(_ hwnd: HWND) -> Bool { className(of: hwnd).lowercased() == "button" }

/// The open presentations: the visible windows the test window owns,
/// directly or through another.
private func roots() -> [HWND] {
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

/// The "value …" texts in the open presentations.
private func shown() -> [String] {
    roots().flatMap { descendants(of: $0).map(windowText(of:)) }.filter { $0.hasPrefix("value") }.sorted()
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

private func set<T>(_ binding: Binding<T>?, _ newValue: T, line: UInt = #line) {
    guard let binding else { return XCTFail("no binding", line: line) }
    binding.wrappedValue = newValue
    pump()
}

final class Win32PresentedContentTests: XCTestCase {
    override func setUp() {
        super.setUp()
        value = nil; open = nil; own = nil; itemID = nil; dismissAction = nil
        model = Model()
        log = []
    }

    override func tearDown() {
        roots().forEach { DestroyWindow($0) }
        pump()
        super.tearDown()
    }

    /// Text built from the parent's value.
    func testTextFollowsTheParent() throws { try assertFollows(.text) }
    /// Views more or less.
    func testRowsFollowTheParent() throws { try assertFollows(.rows) }
    /// A view with state of its own is passed the value.
    func testStatefulContentFollowsTheParent() throws { try assertFollows(.stateful) }
    /// Only the content reads the value, through a binding.
    func testBindingContentFollowsTheParent() throws { try assertFollows(.binding) }
    func testEnvironmentFollowsTheParent() throws { try assertFollows(.environment) }

    private func assertFollows(_ content: Content, line: UInt = #line) throws {
        for kind in Kind.allCases {
            let name = "\(kind), \(content)"
            open = nil
            let root = try show(Parent(kind: kind, content: content))
            set(open, true)
            XCTAssertEqual(shown(), ["value 0"], name, line: line)
            let before = roots()
            for n in 1...3 {
                set(value, n)
                XCTAssertEqual(shown(), ["value \(n)"], name, line: line)
            }
            XCTAssertEqual(roots(), before, "\(name): reopened", line: line)
            XCTAssertEqual(open?.wrappedValue, true, name, line: line)
            set(open, false)
            XCTAssertEqual(shown(), [], "\(name): not closed", line: line)
            // Opened again with the value of now.
            set(value, 7)
            set(open, true)
            XCTAssertEqual(shown(), ["value 7"], name, line: line)
            close(root)
        }
    }

    /// New values from the parent keep the content's own state, and its
    /// views don't appear again.
    func testContentKeepsItsState() throws {
        for kind in Kind.allCases {
            open = nil
            log = []
            let root = try show(Parent(kind: kind, content: .counting))
            set(open, true)
            set(own, 5)
            XCTAssertEqual(shown(), ["value 0 own 5"], "\(kind)")
            set(value, 1)
            set(value, 2)
            XCTAssertEqual(shown(), ["value 2 own 5"], "\(kind)")
            XCTAssertEqual(log, ["appear"], "\(kind)")
            set(open, false)
            XCTAssertEqual(log.filter { !$0.hasPrefix("dismissed") }, ["appear", "disappear"], "\(kind)")
            set(open, true)
            XCTAssertEqual(shown(), ["value 2 own 0"], "\(kind): state kept after closing")
            close(root)
        }
    }

    /// A stateless view in the content reads an @Observable model.
    func testObservableReadInTheContent() throws {
        for kind in Kind.allCases {
            open = nil
            model.count = 0
            let root = try show(Parent(kind: kind, content: .model))
            set(open, true)
            for n in 1...3 {
                model.count = n
                pump()
                XCTAssertEqual(shown(), ["value \(n)"], "\(kind)")
            }
            close(root)
        }
    }

    /// `onDismiss` and the binding are the latest ones.
    func testOnDismissIsTheLatest() throws {
        for kind in Kind.allCases where kind != .popover {
            open = nil
            log = []
            let root = try show(Parent(kind: kind, content: .text))
            set(open, true)
            set(value, 4)
            for window in roots() { SendMessageW(window, UINT(WM_CLOSE), 0, 0) }
            pump()
            XCTAssertEqual(log, ["dismissed at 4"], "\(kind)")
            XCTAssertEqual(open?.wrappedValue, false, "\(kind)")
            close(root)
        }
    }

    /// The content dismisses itself after an update.
    func testDismissAfterAnUpdate() throws {
        for kind in Kind.allCases where kind != .popover {
            open = nil
            log = []
            let root = try show(Parent(kind: kind, content: .dismissing))
            set(open, true)
            set(value, 1)
            set(value, 2)
            XCTAssertEqual(shown(), ["value 2"], "\(kind)")
            dismissAction?()
            pump()
            XCTAssertEqual(open?.wrappedValue, false, "\(kind)")
            XCTAssertEqual(shown(), [], "\(kind)")
            XCTAssertEqual(log, ["dismissed at 2"], "\(kind)")
            close(root)
        }
    }

    /// A button in the content acts on the values it shows, also when they
    /// change nothing on screen.
    func testButtonActsOnTheNewValues() throws {
        for kind in Kind.allCases {
            open = nil
            log = []
            let root = try show(Parent(kind: kind, content: .button))
            set(open, true)
            set(value, 3)
            // A D2D surface, or a native button.
            let windows = roots().flatMap { descendants(of: $0) }
            if let surface = windows.first(where: { className(of: $0) == "SwiftUID2DSurface" }) {
                SendMessageW(surface, UINT(WM_LBUTTONDOWN), WPARAM(MK_LBUTTON), 0x0002_0002)
                SendMessageW(surface, UINT(WM_LBUTTONUP), 0, 0x0002_0002)
            } else {
                let button = try XCTUnwrap(windows.first(where: isButton), "\(kind): no button")
                XCTAssertTrue(dispatchCommand(wParam: WPARAM(GetDlgCtrlID(button))), "\(kind)")
            }
            pump()
            XCTAssertEqual(log, ["saved 3"], "\(kind)")
            close(root)
        }
    }

    /// A sheet opened from a sheet's content by the parent's state, with no
    /// view with state of its own between them.
    func testParentOpensASheetInItsSheet() throws {
        for kind in Kind.allCases where kind != .popover {
            open = nil
            let root = try show(Parent(kind: kind, content: .nested))
            set(open, true)
            XCTAssertEqual(shown(), ["value 0"], "\(kind)")
            set(value, 1)
            XCTAssertEqual(shown(), ["value 1", "value inner 1"], "\(kind)")
            close(root)
        }
    }

    /// `sheet(item:)` showing another item keeps the open sheet, as SwiftUI
    /// on macOS does: its content shows the new item and keeps its state, and
    /// nothing is dismissed, appears or disappears. Setting nil closes it;
    /// opening it again starts over.
    func testAnotherItemKeepsTheSheet() throws {
        let root = try show(ItemParent())
        set(itemID, 1)
        set(own, 5)
        XCTAssertEqual(shown(), ["value 1 own 5"])
        let sheet = roots()
        set(itemID, 2)
        XCTAssertEqual(roots(), sheet, "another sheet opened")
        XCTAssertEqual(shown(), ["value 2 own 5"], "the content lost its state")
        XCTAssertEqual(log, ["appear"], "something was dismissed, appeared or disappeared")
        set(itemID, nil)
        XCTAssertEqual(shown(), [])
        // As in SwiftUI, onDismiss runs before the content disappears.
        XCTAssertEqual(log, ["appear", "dismissed", "disappear"])
        set(itemID, 3)
        XCTAssertEqual(shown(), ["value 3 own 0"], "reopened with the old state")
        close(root)
    }

    @discardableResult
    private func show<V: View>(_ view: V) throws -> HWND {
        let root = try XCTUnwrap(winRenderView(view, in: testContext()))
        pump()
        return root
    }

    private func close(_ root: HWND) {
        roots().forEach { DestroyWindow($0) }
        DestroyWindow(root)
        pump()
    }
}

// MARK: - Fixtures

private enum Kind: CaseIterable { case sheet, itemSheet, cover, popover }
private enum Content { case text, rows, stateful, binding, environment, counting, model, dismissing, button, nested }

@Observable private final class Model { var count = 0 }
private struct Item: Identifiable { var id = 1; var n = 0 }
private struct ValueKey: EnvironmentKey { static let defaultValue = -1 }
extension EnvironmentValues {
    fileprivate var win32TestValue: Int { get { self[ValueKey.self] } set { self[ValueKey.self] = newValue } }
}

nonisolated(unsafe) private var value: Binding<Int>?
nonisolated(unsafe) private var open: Binding<Bool>?
nonisolated(unsafe) private var own: Binding<Int>?
nonisolated(unsafe) private var itemID: Binding<Int?>?
nonisolated(unsafe) private var dismissAction: DismissAction?
nonisolated(unsafe) private var model = Model()
nonisolated(unsafe) private var log: [String] = []

private struct Parent: View {
    let kind: Kind
    let content: Content
    @SwiftOpenUI.State private var n = 0
    @SwiftOpenUI.State private var isOpen = false
    var body: some View {
        if open == nil { value = $n; open = $isOpen }
        return Presenting(kind: kind, content: content, open: $isOpen, value: $n)
            .environment(\.win32TestValue, content == .environment ? n : -1)
    }
}

private struct Presenting: View {
    let kind: Kind
    let content: Content
    let open: Binding<Bool>
    let value: Binding<Int>

    @SwiftOpenUI.ViewBuilder
    var body: some View {
        // Not read here: only the content does.
        let n = content == .binding ? 0 : value.wrappedValue
        let dismissed = { log.append("dismissed at \(n)") }
        switch kind {
        case .sheet:
            Text("presenter").sheet(isPresented: open, onDismiss: dismissed) { Shown(content: content, n: n, value: value) }
        case .itemSheet:
            let item = Binding<Item?>(get: { open.wrappedValue ? Item(n: n) : nil }, set: { open.wrappedValue = $0 != nil })
            Text("presenter").sheet(item: item, onDismiss: dismissed) { Shown(content: content, n: $0.n, value: value) }
        case .cover:
            Text("presenter").fullScreenCover(isPresented: open, onDismiss: dismissed) {
                Shown(content: content, n: n, value: value)
            }
        case .popover:
            Text("presenter").popover(isPresented: open) { Shown(content: content, n: n, value: value) }
        }
    }
}

private struct Shown: View {
    let content: Content
    let n: Int
    let value: Binding<Int>

    @SwiftOpenUI.ViewBuilder
    var body: some View {
        switch content {
        case .text: Text("value \(n)")
        case .rows: VStack { ForEach(0..<n) { Text("row \($0)") }; Text("value \(n)") }
        case .stateful: Stateful(n: n)
        case .binding: Text("value \(value.wrappedValue)")
        case .environment: FromEnvironment()
        case .counting: Counting(n: n)
        case .model: Text("value \(model.count)")
        case .dismissing: Dismissing(n: n)
        case .button: Button("Save") { log.append("saved \(n)") }
        case .nested:
            Text("value \(n)").sheet(isPresented: Binding(get: { n > 0 }, set: { _ in })) { Text("value inner \(n)") }
        }
    }
}

private struct Stateful: View {
    let n: Int
    @SwiftOpenUI.State private var unused = 0
    var body: some View { Text("value \(n)") }
}

private struct FromEnvironment: View {
    @SwiftOpenUI.Environment(\.win32TestValue) private var testValue
    var body: some View { Text("value \(testValue)") }
}

private struct Counting: View {
    let n: Int
    @SwiftOpenUI.State private var count = 0
    var body: some View {
        Text("value \(n) own \(count)")
            // The view shown, not a copy that is only described.
            .onAppear { log.append("appear"); own = $count }
            .onDisappear { log.append("disappear") }
    }
}

private struct Dismissing: View {
    let n: Int
    @SwiftOpenUI.Environment(\.dismiss) private var dismiss
    var body: some View {
        dismissAction = dismiss
        return Text("value \(n)")
    }
}

/// `sheet(item:)` whose item the test picks by id.
private struct ItemParent: View {
    @SwiftOpenUI.State private var id: Int? = nil
    var body: some View {
        if itemID == nil { itemID = $id }
        let item = Binding<Item?>(get: { id.map { Item(id: $0, n: $0) } }, set: { id = $0?.id })
        return Text("presenter").sheet(item: item, onDismiss: { log.append("dismissed") }) { Counting(n: $0.n) }
    }
}
