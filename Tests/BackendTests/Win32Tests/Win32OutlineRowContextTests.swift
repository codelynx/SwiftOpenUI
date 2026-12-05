import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// PR #51 found that GTK4's lazily built rows lost the render context of the
// list that created them. Win32's lazy stacks and grids build every row
// during the body pass, but OutlineGroup re-renders its visible rows on each
// expand/collapse, from the toggle message, after the body pass has
// returned. These tests check that such rows keep the context.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIOutlineRowContextTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, rowContextRebuildProc, 93, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD handling.
private let rowContextRebuildProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
    if uMsg == WM_SWIFTUI_REBUILD {
        let ptr = UnsafeMutableRawPointer(bitPattern: Int(lParam))!
        Unmanaged<Win32ViewHost>.fromOpaque(ptr).takeRetainedValue().rebuild()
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

private func labels(in root: HWND) -> [String] {
    descendants(of: root).filter { className(of: $0) == "Static" }.map(windowText(of:))
}

private func flatButton(in root: HWND, titled title: String) -> HWND? {
    descendants(of: root).first { hwnd in
        var ref: DWORD_PTR = 0
        guard GetWindowSubclass(hwnd, flatButtonProc, 48, &ref), ref != 0 else { return false }
        return Unmanaged<FlatButtonState>
            .fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(ref))!)
            .takeUnretainedValue().title == title
    }
}

private func outlineTree(in root: HWND) -> HWND? {
    ([root] + descendants(of: root)).first { className(of: $0) == "SwiftUIOutlineTree" }
}

/// Expands `key` through the real path: the arrow click's deferred toggle
/// message, which re-renders the visible rows outside the body pass.
private func expand(_ key: String, in root: HWND) throws {
    let tree = try XCTUnwrap(outlineTree(in: root))
    let ud = win32_GetWindowLongPtrW(tree, GWLP_USERDATA)
    let model = Unmanaged<Win32OutlineModel>
        .fromOpaque(try XCTUnwrap(UnsafeMutableRawPointer(bitPattern: Int(ud))))
        .takeUnretainedValue()
    model.pendingToggleKey = key
    SendMessageW(tree, UINT(WM_APP) + 0x21, 0, 0)
}

/// The stack's context, as Win32RenderTests reads it: `stack` is the
/// window winRenderView returned for the NavigationStack.
private func navigationContext(of stack: HWND) -> Win32NavigationContext? {
    let raw = win32_GetWindowLongPtrW(stack, GWLP_USERDATA)
    guard raw != 0, let ptr = UnsafeRawPointer(bitPattern: Int(raw)) else { return nil }
    return Unmanaged<Win32NavigationContext>.fromOpaque(ptr).takeUnretainedValue()
}

private struct Node: Identifiable {
    let id: String
    var children: [Node]?
}

private let tree = [
    Node(id: "a", children: [Node(id: "a1")]),
    Node(id: "b"),
]

private struct TagKey: EnvironmentKey { static let defaultValue = "default" }
extension EnvironmentValues {
    fileprivate var rowContextTag: String {
        get { self[TagKey.self] }
        set { self[TagKey.self] = newValue }
    }
}

private struct TagReader: View {
    let id: String
    @Environment(\.rowContextTag) var tag
    var body: some View { Text("\(id):\(tag)") }
}

/// Hands the view's `@State` binding to the test.
private final class Probe {
    var flag: Binding<Bool>!
}

/// `flag` is read only by row a1, which exists only after "a" expands.
private struct ChildOnlyState: View {
    let probe: Probe
    @State var flag = false
    var body: some View {
        let _ = { probe.flag = $flag }()
        OutlineGroup(tree, id: \.id, children: \.children) { node in
            if node.id == "a1" {
                Text(flag ? "a1:on" : "a1:off")
            } else {
                Text(node.id)
            }
        }
    }
}

final class Win32OutlineRowContextTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        super.tearDown()
    }

    /// Rows built on expand see environment values set above the group.
    func testExpandedRowsKeepEnvironment() throws {
        let view = OutlineGroup(tree, id: \.id, children: \.children) { TagReader(id: $0.id) }
            .environment(\.rowContextTag, "set")
        let root = try XCTUnwrap(winRenderView(view, in: testContext()))
        try expand("0", in: root)
        // (The expand arrow is also a Static: a Material Symbols glyph.)
        XCTAssertTrue(Set(["a:set", "a1:set", "b:set"]).isSubset(of: labels(in: root)), "labels: \(labels(in: root))")
    }

    /// A NavigationLink in a row built on expand pushes onto the stack.
    func testExpandedRowLinkPushes() throws {
        let view = NavigationStack {
            OutlineGroup(tree, id: \.id, children: \.children) { NavigationLink($0.id, value: $0.id) }
                .navigationDestination(for: String.self) { Text("Page \($0)") }
        }
        let root = try XCTUnwrap(winRenderView(view, in: testContext()))
        let nav = try XCTUnwrap(navigationContext(of: root))
        try expand("0", in: root)
        // Every visible row is re-rendered on expand, the root rows too.
        XCTAssertNotNil(flatButton(in: root, titled: "b"), "root row b should still be a link")
        let link = try XCTUnwrap(flatButton(in: root, titled: "a1"))
        SendMessageW(link, UINT(WM_LBUTTONDOWN), 0, 0)
        SendMessageW(link, UINT(WM_LBUTTONUP), 0, 0)
        pump()
        XCTAssertEqual(nav.entries.count, 2, "the a1 link should push a page")
    }

    /// State read only by a row built on expand still updates that row.
    func testStateReadOnlyByExpandedRowUpdatesIt() throws {
        let probe = Probe()
        let root = try XCTUnwrap(winRenderView(ChildOnlyState(probe: probe), in: testContext()))
        try expand("0", in: root)
        XCTAssertTrue(labels(in: root).contains("a1:off"))
        probe.flag.wrappedValue = true
        pump()
        XCTAssertTrue(labels(in: root).contains("a1:on"), "labels: \(labels(in: root))")
    }
}
