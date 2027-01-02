import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// A long text in a view label stays on one line with "…" as a string title
// does, unless the button is .plain or .borderless, or is a link in a List
// row (#626). As measured in SwiftUI on macOS, 200 points wide. A
// .lineLimit in the label wins; texts outside a button are unchanged.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIViewLabelOneLineTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, viewLabelOneLineTestProc, 102, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

private let viewLabelOneLineTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

final class Win32ViewLabelOneLineTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    /// With no style and .bordered, one line with "…", in an HStack and in
    /// a VStack (each text on one line).
    func testBorderedLabelsStayOnOneLine() throws {
        let line = try lineHeight()
        let cases: [(String, AnyView)] = [
            ("HStack, no style", AnyView(Button {} label: { HStack { Image(systemName: "star"); Text(long) } })),
            ("HStack, bordered", AnyView(Button {} label: { HStack { Image(systemName: "star"); Text(long) } }.buttonStyle(.bordered))),
            ("VStack, no style", AnyView(Button {} label: { VStack { Text(long); Text("two") } })),
            ("link, no style", AnyView(NavigationStack { NavigationLink { Text("P") } label: { HStack { Text(long) } } })),
        ]
        for (name, view) in cases {
            let root = try show(VStack { view }, width: 200, height: 400)
            let label = try text(long, in: root)
            XCTAssertEqual(height(label), line, "\(name): the text wrapped")
            XCTAssertLessThanOrEqual(width(label), 200, "\(name): the text runs past the button")
            XCTAssertTrue(win32TitleTextShown(label).hasSuffix("…"), "\(name): not cut short with …")
            let button = try XCTUnwrap(labelButtons(in: root).first)
            XCTAssertLessThanOrEqual(width(button), 200, name)
            DestroyWindow(root)
            pump()
        }
    }

    /// With .plain and .borderless the text wraps, and the button is as tall
    /// as its lines.
    func testPlainAndBorderlessLabelsWrap() throws {
        let line = try lineHeight()
        for style in [ButtonStyleType.plain, .borderless] {
            let root = try show(VStack { Button {} label: { HStack { Text("a"); Text(long) } }.buttonStyle(style) },
                                width: 200, height: 400)
            let label = try text(long, in: root)
            XCTAssertGreaterThan(height(label), line, "\(style): the text didn't wrap")
            XCTAssertLessThanOrEqual(width(label), 200, "\(style)")
            XCTAssertGreaterThanOrEqual(height(try XCTUnwrap(labelButtons(in: root).first)), height(label),
                                        "\(style): the button isn't as tall as its label")
            DestroyWindow(root)
            pump()
        }
    }

    /// In a List row a link's label wraps in every style, as in #616.
    func testALinkInAListRowWraps() throws {
        let line = try lineHeight()
        let root = try show(NavigationStack {
            List { NavigationLink { Text("P") } label: { HStack { Text(long) } }.buttonStyle(.bordered) }
        }, width: 200, height: 400)
        XCTAssertGreaterThan(height(try text(long, in: root)), line, "a List row's link label didn't wrap")
    }

    /// A .lineLimit in the label wins.
    func testALineLimitInTheLabelWins() throws {
        let line = try lineHeight()
        let root = try show(VStack {
            Button {} label: { HStack { Text(long).lineLimit(2) } }.buttonStyle(.bordered)
        }, width: 200, height: 400)
        let label = try text(long, in: root)
        XCTAssertGreaterThan(height(label), line, "the label's .lineLimit(2) lost")
        XCTAssertLessThanOrEqual(height(label), 2 * line + 4)
    }

    /// .lineLimit(1) in the label is a title too: cut short with "…".
    func testALineLimitOfOneIsATitle() throws {
        let root = try show(VStack {
            Button {} label: { HStack { Text(long).lineLimit(1) } }.buttonStyle(.bordered)
        }, width: 200, height: 400)
        let label = try text(long, in: root)
        XCTAssertLessThanOrEqual(width(label), 200)
        XCTAssertTrue(win32TitleTextShown(label).hasSuffix("…"))
    }

    /// A text with a line break keeps its lines; a plain button in a
    /// bordered label decides for its own texts, which wrap.
    func testALineBreakAndANestedButton() throws {
        let line = try lineHeight()
        let root = try show(VStack {
            Button {} label: { HStack { Text("One\nTwo") } }.buttonStyle(.bordered)
            Button {} label: {
                HStack { Button {} label: { HStack { Text(long) } }.buttonStyle(.plain) }
            }.buttonStyle(.bordered)
        }, width: 200, height: 400)
        let twoLines = try text("One\nTwo", in: root)
        XCTAssertFalse(win32IsTitleText(twoLines), "a text with a line break is a title")
        XCTAssertGreaterThan(height(twoLines), line)
        XCTAssertFalse(win32IsTitleText(try text(long, in: root)), "the outer button marked the inner one's text")
    }

    /// A text outside a button still wraps.
    func testATextOutsideAButtonWraps() throws {
        let line = try lineHeight()
        let root = try show(VStack { Text(long); Button {} label: { HStack { Text("Go") } } }, width: 200, height: 400)
        XCTAssertGreaterThan(height(try text(long, in: root)), line)
    }

    /// The button gets narrower than its label: in an HStack beside a text
    /// that keeps its width, cut short with "…".
    func testTheButtonGetsNarrowerThanItsLabel() throws {
        let root = try show(HStack(spacing: 0) {
            Text("Keep this text whole").fixedSize()
            Button {} label: { HStack { Text(long) } }
        }, width: 300, height: 200)
        let button = try XCTUnwrap(labelButtons(in: root).first)
        let label = try text(long, in: root)
        XCTAssertLessThan(width(button), 200, "the button keeps its label's width")
        XCTAssertGreaterThan(width(button), 0)
        XCTAssertTrue(win32TitleTextShown(label).hasSuffix("…"))
        XCTAssertLessThanOrEqual(try XCTUnwrap(win32CustomLabelButtonMinWidth(button)), 30 + px(24, for: button),
                                 "it can't get narrower than its label")
    }

    func testChangingTheStyleInARebuild() throws {
        let line = try lineHeight()
        let probe = StyleProbe()
        let root = try show(StyleFlip(probe: probe), width: 200, height: 400)
        XCTAssertEqual(height(try text(long, in: root)), line)
        probe.plain?.wrappedValue = true
        pump()
        XCTAssertGreaterThan(height(try text(long, in: root)), line, "still one line after the rebuild")
        probe.plain?.wrappedValue = false
        pump()
        XCTAssertEqual(height(try text(long, in: root)), line, "still wraps after the rebuild")
    }
}

private final class StyleProbe {
    var plain: Binding<Bool>?
}

private struct StyleFlip: View {
    let probe: StyleProbe
    @State var plain = false
    var body: some View {
        let _ = { probe.plain = $plain }()
        VStack {
            Button {} label: { HStack { Text(long) } }
        }
        .buttonStyle(plain ? .plain : .bordered)
    }
}
