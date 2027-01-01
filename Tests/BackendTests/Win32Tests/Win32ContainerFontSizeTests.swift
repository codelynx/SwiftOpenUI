import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// A .font or a style around a stack makes its texts larger: the stack, and
// every container between, takes the size they need, as with the font on
// the text itself (#654).

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIContainerFontTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, containerFontTestProc, 106, 0)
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

final class Win32ContainerFontSizeTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    /// The size of the stack around "Hello world", and of the text.
    private func sizes(_ view: some View) throws -> (stack: (Int32, Int32), text: (Int32, Int32), x: Int32) {
        let root = try show(VStack { view; Spacer() })
        defer { DestroyWindow(root); pump() }
        let text = try staticText("Hello world", in: root)
        let stack = try XCTUnwrap(GetParent(text))
        var r = RECT(), rr = RECT()
        GetWindowRect(text, &r); GetWindowRect(root, &rr)
        return (size(stack), size(text), r.left - rr.left)
    }

    private func assertSame(_ around: some View, _ inside: some View, _ name: String,
                            file: StaticString = #filePath, line: UInt = #line) throws {
        let a = try sizes(around), b = try sizes(inside)
        XCTAssertEqual(a.text.0, b.text.0, "\(name): text width", file: file, line: line)
        XCTAssertEqual(a.stack.0, b.stack.0, "\(name): stack width", file: file, line: line)
        XCTAssertEqual(a.stack.1, b.stack.1, "\(name): stack height", file: file, line: line)
        XCTAssertEqual(a.x, b.x, "\(name): where the text is", file: file, line: line)
    }

    func testAFontAroundAStack() throws {
        try assertSame(VStack { Text("Hello world") }.font(.title),
                       VStack { Text("Hello world").font(.title) }, "VStack")
        try assertSame(HStack { Text("Hello world"); Text("b") }.font(.title),
                       HStack { Text("Hello world").font(.title); Text("b").font(.title) }, "HStack")
        try assertSame(VStack { VStack { Text("Hello world") }.padding(4) }.font(.title),
                       VStack { VStack { Text("Hello world").font(.title) }.padding(4) }, "nested, padded")
        try assertSame(VStack { VStack { Text("Hello world") }.font(.title) }.frame(maxWidth: 300),
                       VStack { VStack { Text("Hello world").font(.title) } }.frame(maxWidth: 300), "a frame outside")
    }

    /// A color, a background or a border right around the text.
    func testAWrapperAroundTheText() throws {
        func sizes(_ view: some View) throws -> ((Int32, Int32), (Int32, Int32)) {
            let root = try show(VStack { view; Spacer() })
            defer { DestroyWindow(root); pump() }
            let text = try staticText("Hello world", in: root)
            let wrapper = try XCTUnwrap(GetParent(text))
            return (size(text), size(try XCTUnwrap(GetParent(wrapper))))
        }
        for (name, around, inside) in [
            ("color", AnyView(VStack { Text("Hello world").foregroundColor(.red) }.font(.title)),
             AnyView(VStack { Text("Hello world").font(.title).foregroundColor(.red) })),
            ("background", AnyView(VStack { Text("Hello world").background(Color.yellow) }.font(.title)),
             AnyView(VStack { Text("Hello world").font(.title).background(Color.yellow) })),
            ("border", AnyView(VStack { Text("Hello world").border(Color.gray) }.font(.title)),
             AnyView(VStack { Text("Hello world").font(.title).border(Color.gray) })),
        ] {
            let a = try sizes(around), b = try sizes(inside)
            XCTAssertEqual(a.0.0, b.0.0, "\(name): text width")
            XCTAssertEqual(a.0.1, b.0.1, "\(name): text height")
            XCTAssertEqual(a.1.0, b.1.0, "\(name): stack width")
            XCTAssertEqual(a.1.1, b.1.1, "\(name): stack height")
        }
    }

    func testAStyleAroundAStack() throws {
        try assertSame(VStack { Text("Hello world") }.bold(),
                       VStack { Text("Hello world").bold() }, "bold")
        try assertSame(VStack { Text("Hello world") }.italic(),
                       VStack { Text("Hello world").italic() }, "italic")
        try assertSame(VStack { Text("Hello world") }.fontWeight(.black),
                       VStack { Text("Hello world").fontWeight(.black) }, "black")
    }

    /// In a row with other views: they move aside.
    func testInARow() throws {
        func neighbour(_ view: some View) throws -> Int32 {
            let root = try show(VStack { view; Spacer() })
            defer { DestroyWindow(root); pump() }
            var r = RECT(), rr = RECT()
            GetWindowRect(try staticText("next", in: root), &r); GetWindowRect(root, &rr)
            return r.left - rr.left
        }
        XCTAssertEqual(try neighbour(HStack { VStack { Text("Hello world") }.font(.title); Text("next") }),
                       try neighbour(HStack { VStack { Text("Hello world").font(.title) }; Text("next") }))
        // Two texts that grow: each takes its size.
        func second(_ view: some View) throws -> (Int32, Int32) {
            let root = try show(VStack { view; Spacer() })
            defer { DestroyWindow(root); pump() }
            let b = try staticText("b", in: root)
            var r = RECT(), rr = RECT(); GetWindowRect(b, &r); GetWindowRect(root, &rr)
            return (width(b), r.left - rr.left)
        }
        let a = try second(HStack { Text("Hello world"); Text("b") }.font(.title))
        let b = try second(HStack { Text("Hello world").font(.title); Text("b").font(.title) })
        XCTAssertEqual(a.0, b.0, "the second text's width")
        XCTAssertEqual(a.1, b.1, "where the second text is")
    }

    /// A string title in the stack.
    func testAStringTitle() throws {
        func button(_ view: some View) throws -> (Int32, Int32, Int32) {
            let root = try show(VStack { view; Spacer() })
            defer { DestroyWindow(root); pump() }
            let b = try XCTUnwrap(all(root).first { win32FlatButtonTitleColor($0) != nil })
            let stack = try XCTUnwrap(GetParent(b))
            return (width(b), width(stack), height(stack))
        }
        let around = try button(VStack { Button("Hello world") {} }.font(.title))
        let inside = try button(VStack { Button("Hello world") {}.font(.title) })
        XCTAssertEqual(around.0, inside.0, "button width")
        XCTAssertEqual(around.1, inside.1, "stack width")
        XCTAssertEqual(around.2, inside.2, "stack height")
    }

    /// In a ScrollView and in a List row.
    func testInAScrollViewAndAList() throws {
        /// The text's width, and the height of the List's row or the
        /// ScrollView's content it is in.
        func textWidthAndRow(_ view: some View) throws -> (Int32, Int32) {
            let root = try show(view)
            defer { DestroyWindow(root); pump() }
            let text = try staticText("Hello world", in: root)
            var node = text
            while let parent = GetParent(node), parent != root,
                  winLazyStackState(of: parent) == nil, winScrollViewState(of: parent) == nil {
                node = parent
            }
            return (width(text), height(node))
        }
        let a = try textWidthAndRow(ScrollView { VStack { Text("Hello world") }.font(.title) })
        let b = try textWidthAndRow(ScrollView { VStack { Text("Hello world").font(.title) } })
        XCTAssertEqual(a.0, b.0, "ScrollView: text")
        XCTAssertEqual(a.1, b.1, "ScrollView: stack height")
        let c = try textWidthAndRow(List { VStack { Text("Hello world") }.font(.title) })
        let d = try textWidthAndRow(List { VStack { Text("Hello world").font(.title) } })
        XCTAssertEqual(c.0, d.0, "List: text")
        XCTAssertEqual(c.1, d.1, "List: row height")
    }

    /// Under a container that doesn't take part (a Grid, a Form, a
    /// Toggle's label), the text keeps the size its font needs: its
    /// container may be too small, but the text isn't cut down.
    func testUnderAContainerThatDoesNotTakePart() throws {
        let needed = try sizes(VStack { Text("Hello world").font(.title) }).text
        func textSize(_ view: some View) throws -> (Int32, Int32) {
            let root = try show(VStack { view; Spacer() })
            defer { DestroyWindow(root); pump() }
            // A Toggle's label is its checkbox's own text.
            return size(try XCTUnwrap(all(root).first { windowText(of: $0) == "Hello world" }, "no \"Hello world\""))
        }
        for (name, view) in [
            ("Grid", AnyView(Grid { GridRow { Text("Hello world") } }.font(.title))),
            ("Form", AnyView(Form { Text("Hello world") }.font(.title))),
            ("Toggle label", AnyView(Toggle("Hello world", isOn: .constant(true)).font(.title))),
            ("stack with a Grid", AnyView(VStack { Text("other"); Grid { GridRow { Text("Hello world") } } }.font(.title))),
        ] {
            let got = try textSize(view)
            XCTAssertGreaterThanOrEqual(got.0, needed.0, "\(name): text width")
            XCTAssertGreaterThanOrEqual(got.1, needed.1, "\(name): text height")
        }
    }

    /// A stack with a size of its own keeps it.
    func testAFixedFrameKeepsItsSize() throws {
        let root = try show(VStack { VStack { Text("Hello world") }.frame(width: 60, height: 20).font(.title); Spacer() })
        defer { DestroyWindow(root); pump() }
        let frame = try XCTUnwrap(GetParent(try XCTUnwrap(GetParent(try staticText("Hello world", in: root)))))
        let scale = dpiScaleFactor(for: frame)
        XCTAssertEqual(width(frame), Int32((60 * scale).rounded()))
        XCTAssertEqual(height(frame), Int32((20 * scale).rounded()))
    }

    /// A rebuild that changes the font outside gives a first build's sizes.
    func testARebuild() throws {
        let probe = Probe()
        let root = try show(Rebuilt(probe: probe))
        probe.font?.wrappedValue = .largeTitle
        pump(timeoutMs: 60)
        let text = try staticText("Hello world", in: root)
        let rebuilt = (size(try XCTUnwrap(GetParent(text))), width(text))
        let first = try sizes(VStack { Text("Hello world").font(.largeTitle) })
        XCTAssertEqual(rebuilt.0.0, first.stack.0, "stack width")
        XCTAssertEqual(rebuilt.0.1, first.stack.1, "stack height")
        XCTAssertEqual(rebuilt.1, first.text.0, "text width")
    }
}

private final class Probe { var font: Binding<Font>? }

private struct Rebuilt: View {
    let probe: Probe
    @State var font: Font = .body
    var body: some View {
        let _ = { probe.font = $font }()
        VStack {
            VStack { Text("Hello world") }.font(font)
            Spacer()
        }
    }
}
