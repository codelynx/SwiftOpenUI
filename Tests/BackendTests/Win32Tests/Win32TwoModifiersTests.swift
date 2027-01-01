import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// Two text modifiers of one kind on one view, or with a VStack between:
// the inner one wins, as measured in SwiftUI (#646), where these are
// environment values. A .font keeps a weight, italic or underline set
// further in: .fontWeight(.light).font(.headline) is a light headline.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUITwoModifiersTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, twoModifiersTestProc, 105, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

private let twoModifiersTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private func hello(in root: HWND) throws -> HWND {
    try XCTUnwrap(all(root).first { className(of: $0) == "Static" && windowText(of: $0).lowercased().hasPrefix("hello") })
}

private func font(of hwnd: HWND) -> LOGFONTW {
    var lf = LOGFONTW()
    let f = SendMessageW(hwnd, UINT(WM_GETFONT), 0, 0)
    if f != 0 { GetObjectW(HFONT(bitPattern: Int(f)), Int32(MemoryLayout<LOGFONTW>.size), &lf) }
    return lf
}

private typealias Mod = (AnyView) -> AnyView

final class Win32TwoModifiersTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    /// The text's font and style with `view`.
    private func measure(_ view: AnyView) throws -> (font: LOGFONTW, style: LONG_PTR) {
        let root = try show(VStack { view; Spacer() })
        defer { DestroyWindow(root); pump() }
        let label = try hello(in: root)
        return (font(of: label), win32_GetWindowLongPtrW(label, GWL_STYLE))
    }

    /// Inner and outer on one view, and with a VStack between.
    private func both(_ inner: Mod, _ outer: Mod) throws -> [(String, LOGFONTW, LONG_PTR)] {
        let text = AnyView(Text("Hello world"))
        return try [("one view", outer(inner(text))), ("VStack between", outer(AnyView(VStack { inner(text) })))].map {
            let m = try measure($0.1)
            return ($0.0, m.font, m.style)
        }
    }

    func testTwoFonts() throws {
        let caption = try measure(AnyView(Text("Hello world").font(.caption))).font.lfHeight
        for (name, lf, _) in try both({ AnyView($0.font(.caption)) }, { AnyView($0.font(.title)) }) {
            XCTAssertEqual(lf.lfHeight, caption, name)
        }
    }

    func testTwoWeights() throws {
        for (name, lf, _) in try both({ AnyView($0.bold()) }, { AnyView($0.fontWeight(.light)) }) {
            XCTAssertEqual(lf.lfWeight, FW_BOLD, "bold inside light, \(name)")
        }
        for (name, lf, _) in try both({ AnyView($0.fontWeight(.light)) }, { AnyView($0.bold()) }) {
            XCTAssertEqual(lf.lfWeight, FW_LIGHT, "light inside bold, \(name)")
        }
    }

    /// A .font outside keeps what is set inside: a light headline, a bold,
    /// italic or underlined title.
    func testAFontKeepsTheStyleInside() throws {
        let headline = try measure(AnyView(Text("Hello world").font(.headline))).font.lfHeight
        let title = try measure(AnyView(Text("Hello world").font(.title))).font.lfHeight
        for (name, lf, _) in try both({ AnyView($0.fontWeight(.light)) }, { AnyView($0.font(.headline)) }) {
            XCTAssertEqual(lf.lfWeight, FW_LIGHT, "light headline, \(name)")
            XCTAssertEqual(lf.lfHeight, headline, "light headline, \(name)")
        }
        for (style, inner) in [("bold", { (v: AnyView) in AnyView(v.bold()) }),
                               ("italic", { AnyView($0.italic()) }),
                               ("underline", { AnyView($0.underline()) })] as [(String, Mod)] {
            for (name, lf, _) in try both(inner, { AnyView($0.font(.title)) }) {
                XCTAssertEqual(lf.lfHeight, title, "\(style) title, \(name)")
                switch style {
                case "bold": XCTAssertEqual(lf.lfWeight, FW_BOLD, "\(style) title, \(name)")
                case "italic": XCTAssertEqual(lf.lfItalic, 1, "\(style) title, \(name)")
                default: XCTAssertEqual(lf.lfUnderline, 1, "\(style) title, \(name)")
                }
            }
        }
        // And the other way round: a font inside, a style outside.
        for (name, lf, _) in try both({ AnyView($0.font(.title)) }, { AnyView($0.bold()) }) {
            XCTAssertEqual(lf.lfWeight, FW_BOLD, "title inside bold, \(name)")
            XCTAssertEqual(lf.lfHeight, title, "title inside bold, \(name)")
        }
    }

    func testUnderlineAndStrikethroughOff() throws {
        for (name, lf, _) in try both({ AnyView($0.underline(false)) }, { AnyView($0.underline()) }) {
            XCTAssertEqual(lf.lfUnderline, 0, name)
        }
        for (name, lf, _) in try both({ AnyView($0.strikethrough(false)) }, { AnyView($0.strikethrough()) }) {
            XCTAssertEqual(lf.lfStrikeOut, 0, name)
        }
        for (name, lf, _) in try both({ AnyView($0.underline()) }, { AnyView($0.underline(false)) }) {
            XCTAssertEqual(lf.lfUnderline, 1, "on inside off, \(name)")
        }
    }

    func testAlignmentAndTruncation() throws {
        for (name, _, style) in try both({ AnyView($0.multilineTextAlignment(.center)) },
                                         { AnyView($0.multilineTextAlignment(.trailing)) }) {
            XCTAssertEqual(style & 0x3, LONG_PTR(SS_CENTER), name)
        }
        for (name, _, style) in try both({ AnyView($0.truncationMode(.middle)) }, { AnyView($0.truncationMode(.tail)) }) {
            XCTAssertEqual(style & 0xC000, 0x8000, "middle inside tail, \(name)")
        }
    }

    /// Already right; kept so: .textCase and .lineSpacing are environment
    /// values.
    func testTextCaseAndLineSpacing() throws {
        let root = try show(VStack {
            Text("Hello a").textCase(.uppercase).textCase(.lowercase)
            VStack { Text("Hello b").lineSpacing(10) }.lineSpacing(2)
            Spacer()
        })
        XCTAssertTrue(all(root).contains { windowText(of: $0) == "HELLO A" })
        let b = try XCTUnwrap(all(root).first { windowText(of: $0) == "Hello b" })
        XCTAssertEqual(win32LineSpacing(b), Int32((10 * dpiScaleFactor(for: b)).rounded()))
    }

    /// One alone is as before; a style on a VStack reaches its texts.
    func testOneAlone() throws {
        let text = AnyView(Text("Hello world"))
        XCTAssertEqual(try measure(AnyView(text.bold())).font.lfWeight, FW_BOLD)
        XCTAssertEqual(try measure(AnyView(text.italic())).font.lfItalic, 1)
        XCTAssertEqual(try measure(AnyView(text.underline())).font.lfUnderline, 1)
        XCTAssertEqual(try measure(AnyView(text.underline(false))).font.lfUnderline, 0)
        XCTAssertEqual(try measure(AnyView(text.strikethrough())).font.lfStrikeOut, 1)
        XCTAssertEqual(try measure(AnyView(text.fontWeight(.light))).font.lfWeight, FW_LIGHT)
        XCTAssertEqual(try measure(AnyView(text.font(.headline))).font.lfWeight, FW_BOLD)
        XCTAssertEqual(try measure(AnyView(VStack { text }.bold())).font.lfWeight, FW_BOLD, "bold on a VStack")
        XCTAssertEqual(try measure(AnyView(VStack { text }.italic())).font.lfItalic, 1, "italic on a VStack")
    }

    /// A string title keeps its font under a style: .underline(false)
    /// alone changes nothing, and a style inside or outside a .font adds to
    /// it.
    func testAStringTitle() throws {
        func title(_ view: some View) throws -> (height: Int32, font: LOGFONTW) {
            let root = try show(VStack { view; Spacer() })
            defer { DestroyWindow(root); pump() }
            let button = try XCTUnwrap(all(root).first { win32FlatButtonTitleColor($0) != nil })
            return (height(button), font(of: button))
        }
        let big = try title(Button("Save") {}.font(.title))
        XCTAssertEqual(try title(Button("Save") {}.font(.title).underline(false)).height, big.height, "underline(false)")
        let boldOutside = try title(Button("Save") {}.font(.title).bold()).font
        XCTAssertEqual(boldOutside.lfHeight, big.font.lfHeight)
        XCTAssertEqual(boldOutside.lfWeight, FW_BOLD)
        let boldInside = try title(Button("Save") {}.bold().font(.title)).font
        XCTAssertEqual(boldInside.lfHeight, big.font.lfHeight)
        XCTAssertEqual(boldInside.lfWeight, FW_BOLD)
        XCTAssertEqual(try title(VStack { Button("Save") {} }.bold()).font.lfWeight, FW_BOLD, "bold on a VStack")
    }

    /// A style on a container leaves a symbol's box and a field's input
    /// alone.
    func testASymbolAndAField() throws {
        func box(_ view: some View) throws -> (Int32, Int32, UInt8) {
            let root = try show(VStack { view; Spacer() })
            defer { DestroyWindow(root); pump() }
            let icon = try XCTUnwrap(all(root).first { GetPropW($0, iconFontLockedPropName) != nil })
            let field = all(root).first { className(of: $0) == "Edit" }
            return (width(icon), height(icon), field.map { font(of: $0).lfUnderline } ?? 0)
        }
        // The box of a bold symbol: fitted to its glyph, not a text line.
        let plain = try box(VStack { Image(systemName: "star").bold(); TextField("f", text: .constant("x")) })
        let styled = try box(VStack { Image(systemName: "star"); TextField("f", text: .constant("x")) }.bold().underline())
        XCTAssertEqual(styled.0, plain.0, "the symbol's box")
        XCTAssertEqual(styled.1, plain.1, "the symbol's box")
        XCTAssertEqual(styled.2, 0, "the field is underlined")
    }

    /// A .font on a symbol: the inner one wins.
    func testAFontOnASymbol() throws {
        func iconHeight(_ view: some View) throws -> Int32 {
            let root = try show(VStack { view; Spacer() })
            defer { DestroyWindow(root); pump() }
            let icon = try XCTUnwrap(all(root).first { GetPropW($0, iconFontLockedPropName) != nil })
            return font(of: icon).lfHeight
        }
        let small = try iconHeight(Image(systemName: "star").font(.system(size: 12)))
        XCTAssertNotEqual(small, try iconHeight(Image(systemName: "star").font(.system(size: 40))))
        XCTAssertEqual(try iconHeight(Image(systemName: "star").font(.system(size: 12)).font(.system(size: 40))), small)
        XCTAssertEqual(try iconHeight(VStack { Image(systemName: "star").font(.system(size: 12)) }.font(.system(size: 40))), small)
    }

    /// A rebuild that changes either one.
    func testARebuild() throws {
        let probe = Probe()
        let root = try show(Rebuilt(probe: probe))
        let caption = try measure(AnyView(Text("Hello world").font(.caption))).font.lfHeight
        let title = try measure(AnyView(Text("Hello world").font(.title))).font.lfHeight
        XCTAssertEqual(font(of: try hello(in: root)).lfHeight, caption)
        probe.outer?.wrappedValue = .largeTitle
        pump(timeoutMs: 60)
        XCTAssertEqual(font(of: try hello(in: root)).lfHeight, caption, "outer changed")
        probe.inner?.wrappedValue = .title
        pump(timeoutMs: 60)
        XCTAssertEqual(font(of: try hello(in: root)).lfHeight, title, "inner changed")
        probe.bold?.wrappedValue = true
        pump(timeoutMs: 60)
        let lf = font(of: try hello(in: root))
        XCTAssertEqual(lf.lfWeight, FW_BOLD, "bold inside")
        XCTAssertEqual(lf.lfHeight, title, "bold inside")
    }
}

private final class Probe {
    var inner: Binding<Font>?
    var outer: Binding<Font>?
    var bold: Binding<Bool>?
}

private struct Rebuilt: View {
    let probe: Probe
    @State var inner: Font = .caption
    @State var outer: Font = .title
    @State var bold = false
    var body: some View {
        let _ = { probe.inner = $inner; probe.outer = $outer; probe.bold = $bold }()
        VStack {
            VStack { Text("Hello world").fontWeight(bold ? .bold : .regular).font(inner) }
                .font(outer)
            Spacer()
        }
    }
}
