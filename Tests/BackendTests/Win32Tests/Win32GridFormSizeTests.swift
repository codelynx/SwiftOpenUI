import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// A Grid and a Picker's label row take the new size of a text in them that
// grew (#669): a font or a weight around them, or a text that changes later.
// A Form (a padded stack) and a Toggle (one window) already did.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIGridFormSizeTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, containerFontTestProc, 166, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

private let containerFontTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private let long = "The quick brown fox jumps over the lazy dog again and again"

private func height(_ w: HWND) -> Int32 { var r = RECT(); GetWindowRect(w, &r); return r.bottom - r.top }
private func width(_ w: HWND) -> Int32 { var r = RECT(); GetWindowRect(w, &r); return r.right - r.left }

private func text(_ s: String, in root: HWND) throws -> HWND {
    try XCTUnwrap(all(root).first { className(of: $0) == "Static" && windowText(of: $0) == s }, "no \"\(s.prefix(10))\"")
}

/// One line's height, from a short text.
private func lineHeight() throws -> Int32 {
    let root = try show(VStack { Text("two"); Spacer() })
    defer { DestroyWindow(root); pump() }
    return height(try text("two", in: root))
}

private func size(_ w: HWND) -> (Int32, Int32) { (width(w), height(w)) }

/// The window of the first view under `root` tagged with `tag` (an
/// `.accessibilityIdentifier` isn't on every backend: find the first child
/// of the root's first child instead).
private func content(of root: HWND) -> HWND { GetWindow(root, UINT(GW_CHILD)) ?? root }

private func staticText(_ s: String, in root: HWND) throws -> HWND {
    try XCTUnwrap(all(root).first { className(of: $0) == "Static" && windowText(of: $0) == s }, "no \"\(s)\"")
}



private enum Pick: Hashable { case a, b }

private func rect(_ h: HWND, in root: HWND) -> RECT {
    var r = RECT(), rr = RECT()
    GetWindowRect(h, &r); GetWindowRect(root, &rr)
    return RECT(left: r.left - rr.left, top: r.top - rr.top, right: r.right - rr.left, bottom: r.bottom - rr.top)
}

private final class TextProbe { var text: Binding<String>? }

/// A cell with state of its own: a change rebuilds only its own host,
/// whose new size goes up through the grid (not a rebuild of the grid).
private struct ChangingCell: View {
    let probe: TextProbe
    @State var text = "Hi"
    var body: some View {
        let _ = { probe.text = $text }()
        Text(text)
    }
}

private struct ChangingGrid: View {
    let probe: TextProbe
    var body: some View {
        Grid {
            GridRow { ChangingCell(probe: probe); Text("x") }
            GridRow { Text("y"); Text("z") }
        }
    }
}

final class Win32GridFormSizeTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    private func text(_ s: String, in root: HWND) throws -> HWND {
        try XCTUnwrap(all(root).first { windowText(of: $0) == s }, "no \"\(s)\"")
    }

    /// Where each text is, and the size of the container around the first.
    private func layout(_ view: some View, texts: [String] = ["Hello world"]) throws -> (container: (Int32, Int32), texts: [RECT]) {
        let root = try show(VStack { view; Spacer() })
        defer { DestroyWindow(root); pump() }
        let first = try text(texts[0], in: root)
        let rects = try texts.map { rect(try text($0, in: root), in: root) }
        return (size(try XCTUnwrap(GetParent(first))), rects)
    }

    /// `around` (a font around the container) lays out as `inside` (the
    /// font on each text).
    private func assertSame(_ around: some View, _ inside: some View, texts: [String] = ["Hello world"],
                            _ name: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let a = try layout(around, texts: texts), b = try layout(inside, texts: texts)
        XCTAssertEqual(a.container.0, b.container.0, "\(name): container width", file: file, line: line)
        XCTAssertEqual(a.container.1, b.container.1, "\(name): container height", file: file, line: line)
        for (i, s) in texts.enumerated() {
            XCTAssertEqual(a.texts[i].left, b.texts[i].left, "\(name): \(s) x", file: file, line: line)
            XCTAssertEqual(a.texts[i].top, b.texts[i].top, "\(name): \(s) y", file: file, line: line)
            XCTAssertEqual(a.texts[i].right - a.texts[i].left, b.texts[i].right - b.texts[i].left,
                           "\(name): \(s) width", file: file, line: line)
        }
    }

    func testAFontAroundAGrid() throws {
        try assertSame(Grid { GridRow { Text("Hello world") } }.font(.title),
                       Grid { GridRow { Text("Hello world").font(.title) } }, "one cell")
        try assertSame(Grid { GridRow { Text("Hello world") } }.bold(),
                       Grid { GridRow { Text("Hello world").bold() } }, "a weight")
    }

    /// A cell that grows widens its column: the cells below it and beside
    /// it move, and the columns stay aligned.
    func testTheColumnsStayAligned() throws {
        let texts = ["Hello world", "x", "y", "z"]
        try assertSame(Grid { GridRow { Text("Hello world"); Text("x") }; GridRow { Text("y"); Text("z") } }.font(.title),
                       Grid {
                           GridRow { Text("Hello world").font(.title); Text("x").font(.title) }
                           GridRow { Text("y").font(.title); Text("z").font(.title) }
                       }, texts: texts, "two columns")
        let a = try layout(Grid { GridRow { Text("Hello world"); Text("x") }; GridRow { Text("y"); Text("z") } }.font(.title),
                           texts: texts)
        XCTAssertGreaterThanOrEqual(a.texts[1].left, a.texts[0].right, "x is right of the grown text")
        XCTAssertEqual(a.texts[3].left - a.texts[1].left, 0, accuracy: 2, "z under x, both centered in the column")
    }

    /// A cell spanning two columns widens them.
    func testACellAcrossColumns() throws {
        try assertSame(Grid { GridRow { Text("Hello world").gridCellColumns(2) }; GridRow { Text("y"); Text("z") } }.font(.title),
                       Grid {
                           GridRow { Text("Hello world").font(.title).gridCellColumns(2) }
                           GridRow { Text("y").font(.title); Text("z").font(.title) }
                       }, texts: ["Hello world", "y", "z"], "a spanning cell")
    }

    /// The grid keeps the new sizes when it is laid out again (a resize):
    /// it used to put its cells back to the sizes it measured when built.
    func testTheNewSizesOutliveAResize() throws {
        let root = try show(VStack { Grid { GridRow { Text("Hello world") } }.font(.title); Spacer() })
        let cell = try text("Hello world", in: root)
        let grown = size(cell)
        SetWindowPos(root, nil, 0, 0, 300, 250, UINT(SWP_NOZORDER | SWP_NOMOVE))
        pump()
        SetWindowPos(root, nil, 0, 0, 400, 300, UINT(SWP_NOZORDER | SWP_NOMOVE))
        pump()
        XCTAssertEqual(size(cell).0, grown.0, "the text's width")
        XCTAssertEqual(size(cell).1, grown.1, "the text's height")
        XCTAssertGreaterThanOrEqual(size(try XCTUnwrap(GetParent(cell))).0, grown.0, "the grid holds it")
    }

    /// A text in a grid that changes later: its column follows.
    func testATextThatChangesLater() throws {
        let probe = TextProbe()
        let root = try show(VStack { ChangingGrid(probe: probe); Spacer() })
        let before = rect(try text("x", in: root), in: root)
        try XCTUnwrap(probe.text).wrappedValue = "A much longer text"
        pump()
        let grown = rect(try text("A much longer text", in: root), in: root)
        let x = rect(try text("x", in: root), in: root), z = rect(try text("z", in: root), in: root)
        XCTAssertGreaterThan(x.left, before.left, "x moved right")
        XCTAssertGreaterThanOrEqual(x.left, grown.right, "past the longer text")
        XCTAssertEqual(z.left - x.left, 0, accuracy: 2, "the column below moved with it")
        XCTAssertGreaterThanOrEqual(size(try XCTUnwrap(GetParent(try text("x", in: root)))).0, x.right - grown.left,
                                    "the grid is as wide as its columns")
    }

    /// A Picker's label that a font makes larger: the control moves right
    /// of it, and the row takes the new size.
    func testAPickerLabel() throws {
        for (name, style) in [("menu", 0), ("segmented", 1)] {
            func picker(_ font: Bool) -> AnyView {
                let p = Picker("Hello world", selection: .constant(Pick.a)) { Text("A").tag(Pick.a); Text("B").tag(Pick.b) }
                let styled = style == 0 ? AnyView(p) : AnyView(p.pickerStyle(.segmented))
                return font ? AnyView(styled.font(.title)) : styled
            }
            let root = try show(VStack { picker(true); Spacer() })
            defer { DestroyWindow(root); pump() }
            let label = try text("Hello world", in: root)
            let row = try XCTUnwrap(GetParent(label))
            let l = rect(label, in: root)
            let control = try XCTUnwrap(descendants(of: row).first { $0 != label }, "\(name): the control")
            let c = rect(control, in: root), r = rect(row, in: root)
            XCTAssertGreaterThanOrEqual(c.left, l.right, "\(name): the control is right of the label")
            XCTAssertGreaterThanOrEqual(r.right, c.right, "\(name): the row holds the control")
            XCTAssertGreaterThanOrEqual(r.bottom - r.top, l.bottom - l.top, "\(name): the row holds the label")
            XCTAssertGreaterThanOrEqual(l.top, r.top, "\(name): label inside the row")
            XCTAssertLessThanOrEqual(l.bottom, r.bottom, "\(name): the label's bottom inside the row")
            XCTAssertEqual(Double(c.top - r.top), Double(r.bottom - c.bottom), accuracy: 1, "\(name): the control centered")
        }
    }

    /// A Form and a Toggle already took the new size.
    func testAFormAndAToggle() throws {
        try assertSame(Form { Text("Hello world") }.font(.title), Form { Text("Hello world").font(.title) }, "form")
        try assertSame(Form { Section("Head") { Text("Hello world") } }.font(.title),
                       Form { Section("Head") { Text("Hello world").font(.title) } }, "form with a section")
        let root = try show(VStack { Toggle("Hello world", isOn: .constant(true)).font(.title); Spacer() })
        let plain = try show(VStack { Toggle("Hello world", isOn: .constant(true)); Spacer() })
        XCTAssertGreaterThan(size(try text("Hello world", in: root)).0, size(try text("Hello world", in: plain)).0,
                             "the toggle grows with its label")
    }
}
