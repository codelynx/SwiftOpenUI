import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// A .lineLimit around a button doesn't change a one-line (no style,
// .bordered) label; one in the label does; around a .plain button it does
// (#637). As measured in SwiftUI on macOS, 200 points wide. Of two limits on
// one text, the inner wins, as the limit is an environment value.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIOuterLimitTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, outerLimitTestProc, 104, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

private let outerLimitTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private enum Around { case none, button(Int?), stack(Int?) }

private struct Labelled: View {
    var style: ButtonStyleKind = .automatic
    var link = false
    var body: some View {
        if link {
            NavigationStack {
                NavigationLink {} label: { HStack { Text("a"); Text(long) } }
                    .styled(style)
            }
        } else {
            Button {} label: { HStack { Text("a"); Text(long) } }.styled(style)
        }
    }
}

enum ButtonStyleKind { case automatic, bordered, plain }

extension View {
    @ViewBuilder fileprivate func styled(_ kind: ButtonStyleKind) -> some View {
        switch kind {
        case .automatic: self
        case .bordered: self.buttonStyle(.bordered)
        case .plain: self.buttonStyle(.plain)
        }
    }
}

final class Win32OuterLineLimitTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    /// .lineLimit(2) or .lineLimit(nil) on the button, or .lineLimit(2) on
    /// a VStack around it: still one line, for a Button and a link.
    func testALimitAroundAOneLineLabel() throws {
        let line = try lineHeight()
        for style in [ButtonStyleKind.automatic, .bordered] {
            for link in [false, true] {
                let cases: [(String, AnyView)] = [
                    ("on the button, 2", AnyView(Labelled(style: style, link: link).lineLimit(2))),
                    ("on the button, nil", AnyView(Labelled(style: style, link: link).lineLimit(nil))),
                    ("on a VStack, 2", AnyView(VStack { Labelled(style: style, link: link) }.lineLimit(2))),
                ]
                for (name, view) in cases {
                    let root = try show(VStack { view; Spacer() }, width: 200, height: 400)
                    XCTAssertEqual(height(try text(long, in: root)), line, "\(style), \(link ? "link" : "button"), \(name): not one line")
                    DestroyWindow(root)
                    pump()
                }
            }
        }
    }

    /// A string title, with .lineLimit(2) on a VStack around it.
    func testAStringTitle() throws {
        let root = try show(VStack {
            VStack { Button(long) {} }.lineLimit(2)
            Button("short") {}
            Spacer()
        }, width: 200, height: 400)
        let buttons = flatButtons(in: root)
        XCTAssertEqual(buttons.count, 2)
        XCTAssertEqual(height(buttons[0]), height(buttons[1]), "the title isn't one line")
    }

    /// .lineLimit(2) in the label, on the HStack or on the Text: two lines.
    func testALimitInTheLabel() throws {
        let line = try lineHeight()
        let root = try show(VStack {
            VStack {
                Button {} label: { HStack { Text("a"); Text(long) }.lineLimit(2) }
                Button {} label: { HStack { Text("b"); Text(long + " 2").lineLimit(2) } }
            }.lineLimit(1)
            Spacer()
        }, width: 200, height: 400)
        XCTAssertGreaterThan(height(try text(long, in: root)), line, "on the HStack")
        XCTAssertGreaterThan(height(try text(long + " 2", in: root)), line, "on the Text")
    }

    /// .plain, with .lineLimit(1) on the button: one line, for a string
    /// title and a view; the view wraps without it.
    func testAPlainButton() throws {
        let line = try lineHeight()
        let root = try show(VStack {
            Button {} label: { HStack { Text("a"); Text(long) } }.buttonStyle(.plain).lineLimit(1)
            Button {} label: { HStack { Text("b"); Text(long + " 2") } }.buttonStyle(.plain)
            Button(long + " 3") {}.buttonStyle(.plain).lineLimit(1)
            Button("short") {}.buttonStyle(.plain)
            Spacer()
        }, width: 200, height: 400)
        XCTAssertEqual(height(try text(long, in: root)), line, "view with .lineLimit(1)")
        XCTAssertGreaterThan(height(try text(long + " 2", in: root)), line, "view without")
        let titles = flatButtons(in: root)
        XCTAssertEqual(titles.count, 2)
        XCTAssertEqual(height(titles[0]), height(titles[1]), "string title with .lineLimit(1)")
    }

    /// Of two limits on one text, the inner wins.
    func testTheInnerLimitWins() throws {
        let line = try lineHeight()
        let root = try show(VStack {
            VStack { Text(long).lineLimit(1) }.lineLimit(3)
            VStack { Text(long + " 2").lineLimit(3) }.lineLimit(1)
            VStack { Text(long + " 3").lineLimit(nil) }.lineLimit(1)
            Spacer()
        }, width: 200, height: 400)
        XCTAssertEqual(height(try text(long, in: root)), line, "1 inside 3")
        XCTAssertGreaterThan(height(try text(long + " 2", in: root)), line, "3 inside 1")
        XCTAssertGreaterThan(height(try text(long + " 3", in: root)), line, "nil inside 1")
    }

    /// A text outside a button still takes the limit around it.
    func testATextOutsideAButton() throws {
        let line = try lineHeight()
        let root = try show(VStack {
            VStack { Text(long) }.lineLimit(1)
            VStack { Text(long + " 2") }.lineLimit(2)
            Spacer()
        }, width: 200, height: 400)
        XCTAssertEqual(height(try text(long, in: root)), line)
        XCTAssertGreaterThan(height(try text(long + " 2", in: root)), line)
    }

    /// A changed limit around a LazyVStack reaches its kept rows: their
    /// texts take it. (A kept row isn't measured again, so its height
    /// stays; that was so before #637.)
    func testALazyStackKeepsItsRows() throws {
        let probe = Probe()
        let root = try show(LazyRows(probe: probe), width: 200, height: 400)
        let first = try text(long, in: root)
        XCTAssertEqual(win32LineLimit(first), 1)
        probe.limit?.wrappedValue = nil
        pump(timeoutMs: 60)
        let kept = try text(long, in: root)
        XCTAssertEqual(kept, first, "the row wasn't kept: the test doesn't test what it says")
        XCTAssertNil(win32LineLimit(kept), "no limit")
        probe.limit?.wrappedValue = 2
        pump(timeoutMs: 60)
        XCTAssertEqual(win32LineLimit(try text(long, in: root)), 2, "limit 2")
    }

    /// .plain with .lineLimit(2): two lines at most, cut short with "…".
    func testAPlainTitleWithTwoLines() throws {
        let root = try show(VStack {
            Button(long + " " + long) {}.buttonStyle(.plain).lineLimit(2)
            Button("two\nlines") {}.buttonStyle(.plain)
            Spacer()
        }, width: 200, height: 400)
        let titles = flatButtons(in: root)
        XCTAssertEqual(titles.count, 2)
        XCTAssertEqual(height(titles[0]), height(titles[1]), "not two lines")
        XCTAssertTrue(win32FlatButtonShownTitle(titles[0])?.hasSuffix("…") == true, "not cut short")
    }

    /// A rebuild that changes the limit or the style.
    func testARebuild() throws {
        let line = try lineHeight()
        let probe = Probe()
        let root = try show(Rebuilt(probe: probe), width: 200, height: 400)
        XCTAssertEqual(height(try text(long, in: root)), line, "bordered, no limit")
        probe.limit?.wrappedValue = 2
        pump(timeoutMs: 60)
        XCTAssertEqual(height(try text(long, in: root)), line, "bordered, limit 2")
        probe.plain?.wrappedValue = true
        pump(timeoutMs: 60)
        XCTAssertGreaterThan(height(try text(long, in: root)), line, "plain, limit 2")
        probe.limit?.wrappedValue = 1
        pump(timeoutMs: 60)
        XCTAssertEqual(height(try text(long, in: root)), line, "plain, limit 1")
        probe.plain?.wrappedValue = false
        probe.limit?.wrappedValue = 3
        pump(timeoutMs: 60)
        XCTAssertEqual(height(try text(long, in: root)), line, "bordered, limit 3")
    }
}

private final class Probe {
    var limit: Binding<Int?>?
    var plain: Binding<Bool>?
}

private struct Rebuilt: View {
    let probe: Probe
    @State var limit: Int? = nil
    @State var plain = false
    var body: some View {
        let _ = { probe.limit = $limit; probe.plain = $plain }()
        VStack {
            VStack {
                Button {} label: { HStack { Text("a"); Text(long) } }
                    .styled(plain ? .plain : .bordered)
            }
            .lineLimit(limit)
            Spacer()
        }
    }
}

private struct LazyRows: View {
    let probe: Probe
    @State var limit: Int? = 1
    var body: some View {
        let _ = { probe.limit = $limit }()
        VStack {
            ScrollView { LazyVStack { ForEach(0..<1, id: \.self) { _ in Text(long) } } }
                .lineLimit(limit)
            Spacer()
        }
    }
}
