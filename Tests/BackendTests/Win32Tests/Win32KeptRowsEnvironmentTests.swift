import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// Rows of a long List show a .buttonStyle, .foregroundColor or .disabled
// that changes for the whole List: the rows in view, and rows built later
// as they scroll into view (#619). Scroll position, focus and @State stay;
// without such a change, rows are kept.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIKeptRowsTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, keptRowsTestProc, 101, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

private let keptRowsTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private func all(_ root: HWND) -> [HWND] { [root] + descendants(of: root) }

/// The flat buttons (string titles) under `root`, in order.
private func flatButtons(in root: HWND) -> [HWND] {
    all(root).filter { win32FlatButtonTitleColor($0) != nil }
}

/// The buttons with a view as their label under `root`.
private func labelButtons(in root: HWND) -> [HWND] {
    all(root).filter { className(of: $0) == "SwiftUICustomButton" }
}

private func label(_ text: String, in root: HWND) throws -> HWND {
    try XCTUnwrap(all(root).first { className(of: $0) == "Static" && windowText(of: $0) == text }, "no \"\(text)\"")
}

/// The text color and background brush a Static gets from its parents, as
/// when it paints.
private func colors(of label: HWND) -> (text: COLORREF, brush: LRESULT) {
    let dc = CreateCompatibleDC(nil)!
    defer { DeleteDC(dc) }
    SetTextColor(dc, 0)
    let brush = SendMessageW(GetParent(label), UINT(WM_CTLCOLORSTATIC),
                             WPARAM(UInt(bitPattern: Int(bitPattern: UnsafeRawPointer(dc)))),
                             LPARAM(Int(bitPattern: UnsafeRawPointer(label))))
    return (GetTextColor(dc), brush)
}

private func red(_ c: COLORREF) -> Int { Int(c & 0xFF) }
private func green(_ c: COLORREF) -> Int { Int((c >> 8) & 0xFF) }

private func show<V: View>(_ view: V, width: Int32 = 400, height: Int32 = 300) throws -> HWND {
    let root = try XCTUnwrap(winRenderRootView(view, in: testContext()))
    SetWindowPos(root, nil, 0, 0, width, height, UINT(SWP_NOZORDER))
    pump()
    return root
}


private func shown(_ hwnd: HWND, in root: HWND) -> Bool {
    var window: HWND? = hwnd
    while let w = window, w != root {
        if win32_GetWindowLongPtrW(w, GWL_STYLE) & LONG_PTR(WS_VISIBLE) == 0 { return false }
        window = GetParent(w)
    }
    return true
}

/// Whether `hwnd` and every window above it up to `root` are enabled.
private func usable(_ hwnd: HWND, in root: HWND) -> Bool {
    var window: HWND? = hwnd
    while let w = window, w != root {
        if !IsWindowEnabled(w) { return false }
        window = GetParent(w)
    }
    return true
}

private func scrollState(in root: HWND) -> (HWND, ScrollViewState)? {
    all(root).lazy.compactMap { w in winScrollViewState(of: w).map { (w, $0) } }.first
}

private func scrollToBottom(_ root: HWND) {
    guard let (scroll, _) = scrollState(in: root) else { return XCTFail("no scroll view") }
    SendMessageW(scroll, UINT(WM_VSCROLL), WPARAM(SB_BOTTOM), 0)
    pump()
}

/// The shown rows' texts, string-title buttons and bare shapes.
private func texts(_ root: HWND) -> [HWND] {
    all(root).filter { className(of: $0) == "Static" && windowText(of: $0).hasPrefix("T") && shown($0, in: root) }
}
private func buttons(_ root: HWND) -> [HWND] { flatButtons(in: root).filter { shown($0, in: root) } }
private func shapes(_ root: HWND) -> [HWND] { all(root).filter { win32BareShapeFill($0) != nil && shown($0, in: root) } }

private let redRef: COLORREF = 0x0000_00FF
private let blueRef: COLORREF = 0x00FF_0000

final class Win32KeptRowsEnvironmentTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    /// Texts, buttons and shapes show the new color, in view and in rows
    /// built later.
    func testAColorChange() throws {
        let probe = Probe()
        let root = try show(Rows(probe: probe, change: .color), width: 300, height: 300)
        try check(root, text: blueRef, button: [0, 0, 1], shape: [0, 0, 1, 1], "before")
        probe.on?.wrappedValue = true
        pump()
        try check(root, text: redRef, button: [1, 0, 0], shape: [1, 0, 0, 1], "in view")
        scrollToBottom(root)
        try check(root, text: redRef, button: [1, 0, 0], shape: [1, 0, 0, 1], "scrolled into view")
    }

    /// A string title built later has the List's color (it had the default).
    func testAColorInRowsBuiltLater() throws {
        let root = try show(Rows(probe: Probe(), change: .color, startOn: true), width: 300, height: 300)
        scrollToBottom(root)
        try check(root, text: redRef, button: [1, 0, 0], shape: [1, 0, 0, 1], "scrolled into view")
    }

    /// The nearest color wins: one on a row's button over the List's, in
    /// view and in rows built later.
    func testANestedColor() throws {
        let root = try show(List {
            ForEach(0..<100, id: \.self) { i in Button("B\(i)") {}.foregroundColor(.red) }
        }.foregroundColor(.blue), width: 300, height: 300)
        XCTAssertEqual(Set(buttons(root).compactMap { win32FlatButtonTitleColor($0)?.0 }), [1], "in view")
        scrollToBottom(root)
        XCTAssertEqual(Set(buttons(root).compactMap { win32FlatButtonTitleColor($0)?.0 }), [1], "scrolled into view")
    }

    func testAStyleChange() throws {
        let probe = Probe()
        // A borderless title wraps, and has no one-line title box; a
        // bordered one has (the List's color keeps the title's strength).
        let root = try show(Rows(probe: probe, change: .style), width: 300, height: 300)
        XCTAssertEqual(Set(buttons(root).map { win32FlatButtonTitleBox($0) != nil }), [true])
        probe.on?.wrappedValue = true
        pump()
        XCTAssertEqual(Set(buttons(root).map { win32FlatButtonTitleBox($0) != nil }), [false], "in view")
        scrollToBottom(root)
        XCTAssertEqual(Set(buttons(root).map { win32FlatButtonTitleBox($0) != nil }), [false], "scrolled into view")
    }

    /// Disabled, rows in view and rows built later are disabled.
    func testADisabledChange() throws {
        let probe = Probe()
        let root = try show(Rows(probe: probe, change: .disabled), width: 300, height: 300)
        probe.on?.wrappedValue = true
        pump()
        for tag in ["in view", "scrolled into view"] {
            let controls = texts(root) + buttons(root)
            XCTAssertFalse(controls.isEmpty, tag)
            XCTAssertEqual(controls.filter { IsWindowEnabled($0) }.count, 0, "\(tag): enabled rows")
            XCTAssertEqual(Set(buttons(root).compactMap { win32FlatButtonTitleColor($0)?.0 }), [0.6], "\(tag): not faded")
            if tag == "in view" { scrollToBottom(root) }
        }
        // Enabled again: the rows and every window above them up to the
        // root (a disabled one takes the input of all below it).
        probe.on?.wrappedValue = false
        pump()
        XCTAssertEqual((texts(root) + buttons(root)).filter { !usable($0, in: root) }.count, 0, "still disabled")
    }

    /// The scroll position, the focus and the rows' @State stay.
    func testScrollFocusAndStateStay() throws {
        let probe = Probe()
        let root = try show(Rows(probe: probe, change: .color, counters: true), width: 300, height: 300)
        let (scroll, state) = try XCTUnwrap(scrollState(in: root))
        SendMessageW(scroll, UINT(WM_VSCROLL), WPARAM(SB_PAGEDOWN), 0)
        pump()
        let offset = state.scrollY
        XCTAssertGreaterThan(offset, 0)
        let button = try XCTUnwrap(buttons(root).first)
        let title = try XCTUnwrap(winButtonLabelText(button))
        SendMessageW(button, UINT(WM_LBUTTONDOWN), WPARAM(MK_LBUTTON), 0x0002_0002)
        SendMessageW(button, UINT(WM_LBUTTONUP), 0, 0x0002_0002)
        pump()
        let tapped = try XCTUnwrap(buttons(root).first { winButtonLabelText($0)?.hasSuffix(" 1") == true }, "the counter didn't count")
        let tappedTitle = try XCTUnwrap(winButtonLabelText(tapped))
        SetFocus(tapped)
        probe.on?.wrappedValue = true
        pump()
        XCTAssertEqual(try XCTUnwrap(scrollState(in: root)).1.scrollY, offset, "the scroll position moved")
        XCTAssertTrue(buttons(root).contains { winButtonLabelText($0) == tappedTitle }, "\(title): the row's @State was lost")
        let focus = try XCTUnwrap(GetFocus(), "no focus")
        XCTAssertEqual(winButtonLabelText(focus), tappedTitle, "the focus moved")
    }

    /// Without such a change, rows are kept: an unrelated update rebuilds none.
    func testRowsAreKeptOtherwise() throws {
        let probe = Probe()
        let root = try show(Rows(probe: probe, change: .unrelated), width: 300, height: 300)
        let before = Set(texts(root))
        probe.on?.wrappedValue = true
        pump()
        XCTAssertTrue(all(root).contains { windowText(of: $0) == "Changed" }, "no update")
        XCTAssertEqual(Set(texts(root)), before, "rows were rebuilt")
    }

    private func check(_ root: HWND, text: COLORREF, button: [Float], shape: [Float], _ tag: String,
                       file: StaticString = #filePath, line: UInt = #line) throws {
        let t = texts(root), b = buttons(root), s = shapes(root)
        XCTAssertFalse(t.isEmpty || b.isEmpty || s.isEmpty, "\(tag): no rows", file: file, line: line)
        XCTAssertEqual(Set(t.map { colors(of: $0).text }), [text], "\(tag): texts", file: file, line: line)
        XCTAssertEqual(Set(b.compactMap { win32FlatButtonTitleColor($0) }.map { "\([$0.0, $0.1, $0.2])" }),
                       ["\(button)"], "\(tag): buttons", file: file, line: line)
        XCTAssertEqual(Set(s.compactMap(win32BareShapeFill).map { "\([$0.0, $0.1, $0.2, $0.3])" }),
                       ["\(shape)"], "\(tag): shapes", file: file, line: line)
    }
}

private final class Probe { var on: Binding<Bool>? }

private enum Change { case color, style, disabled, unrelated }

private struct Rows: View {
    let probe: Probe
    let change: Change
    var startOn = false
    var counters = false
    @State var on = false
    var body: some View {
        let _ = { probe.on = $on }()
        let flag = on != startOn
        VStack {
            Text(change == .unrelated && flag ? "Changed" : "Same")
            List {
                ForEach(0..<100, id: \.self) { i in
                    if counters {
                        Counter(i: i)
                    } else if change == .unrelated {
                        // Rows compared by value: a button's action can't be.
                        Text("T\(i)")
                    } else {
                        HStack { Text("T\(i)"); Circle().frame(width: 8, height: 8); Button("B\(i)") {} }
                    }
                }
            }
            .buttonStyle(change == .style && flag ? .borderless : .bordered)
            .foregroundColor(change == .color && flag ? .red : .blue)
            .disabled(change == .disabled && flag)
        }
    }
}

private struct Counter: View {
    let i: Int
    @State var count = 0
    var body: some View {
        HStack { Text("T\(i)"); Button("B\(i) \(count)") { count += 1 } }
    }
}
