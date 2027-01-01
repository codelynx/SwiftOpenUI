import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// A NavigationLink is drawn in its button style, as a Button is (#616). As
// measured in SwiftUI on macOS: with no style, a long title stays on one
// line with "…"; with .plain and .borderless it wraps, with .bordered it
// doesn't. In a List row it wraps with every style; in a Form it doesn't.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUILinkStyleTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, linkStyleTestProc, 100, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

private let linkStyleTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private func height(_ hwnd: HWND) -> Int32 {
    var r = RECT()
    GetWindowRect(hwnd, &r)
    return r.bottom - r.top
}

/// Whether a flat button's title is drawn on one line (with "…" when it
/// doesn't fit), not wrapped.
private func isOneLine(_ button: HWND) -> Bool { win32FlatButtonTitleBox(button) != nil }

/// Whether `hwnd` and its parents up to `root` are shown (the test window
/// itself never is, so IsWindowVisible doesn't tell).
private func shown(_ hwnd: HWND, in root: HWND) -> Bool {
    var window: HWND? = hwnd
    while let w = window, w != root {
        if win32_GetWindowLongPtrW(w, GWL_STYLE) & LONG_PTR(WS_VISIBLE) == 0 { return false }
        window = GetParent(w)
    }
    return true
}

private func visibleText(_ text: String, in root: HWND) -> Bool {
    all(root).contains { className(of: $0) == "Static" && windowText(of: $0) == text && shown($0, in: root) }
}

private let buttonFace = LRESULT(Int(bitPattern: GetSysColorBrush(COLOR_BTNFACE)))

final class Win32LinkButtonStyleTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    /// A string title, pushed by destination and by value, in each style.
    func testAStringTitleFollowsTheStyle() throws {
        let root = try show(NavigationStack {
            VStack(spacing: 0) {
                NavigationLink(long) { Text("Page") }
                NavigationLink(long) { Text("Page") }.buttonStyle(.plain)
                NavigationLink(long, value: 1).buttonStyle(.borderless)
                NavigationLink(long, value: 1).buttonStyle(.bordered)
                NavigationLink(long) { Text("Page") }.buttonStyle(.borderedProminent)
            }
            .navigationDestination(for: Int.self) { Text("Value \($0)") }
        }, width: 200, height: 500)
        let buttons = flatButtons(in: root)
        XCTAssertEqual(buttons.count, 5)
        guard buttons.count == 5 else { return }
        XCTAssertEqual(buttons.map(isOneLine), [true, false, false, true, true], "wraps: plain and borderless only")
        XCTAssertGreaterThan(height(buttons[1]), height(buttons[0]) + 10, "a plain title didn't wrap")
        // The style's colors: borderless dims the title, prominent is white.
        XCTAssertEqual(win32FlatButtonTitleColor(buttons[2])?.3, 0.5)
        XCTAssertEqual(win32FlatButtonTitleColor(buttons[4])?.0, 1)
    }

    /// A view as the label: .plain and .borderless have no button face.
    func testAViewLabelFollowsTheStyle() throws {
        let root = try show(NavigationStack {
            VStack {
                NavigationLink { Text("Page") } label: { HStack { Text("Automatic") } }
                NavigationLink { Text("Page") } label: { HStack { Text("Plain") } }.buttonStyle(.plain)
                NavigationLink(value: 1) { HStack { Text("Borderless") } }.buttonStyle(.borderless)
                NavigationLink(value: 1) { HStack { Text("Bordered") } }.buttonStyle(.bordered)
            }
            .background(Color.yellow)
            .navigationDestination(for: Int.self) { Text("Value \($0)") }
        })
        let faces = try ["Automatic", "Plain", "Borderless", "Bordered"].map { colors(of: try label($0, in: root)).brush == buttonFace }
        XCTAssertEqual(faces, [true, false, false, true])
        let borderless = colors(of: try label("Borderless", in: root)).text
        XCTAssertTrue((100...160).contains(red(borderless)), "a borderless label isn't dimmed")
    }

    /// In a List row a title wraps with every style; in a Form it doesn't.
    func testInAListRowAndAForm() throws {
        let list = try show(NavigationStack {
            List {
                NavigationLink(long) { Text("Page") }
                NavigationLink(long) { Text("Page") }.buttonStyle(.bordered)
                NavigationLink(long, value: 1).buttonStyle(.borderedProminent)
            }
            .navigationDestination(for: Int.self) { Text("Value \($0)") }
        }, width: 200, height: 400)
        XCTAssertEqual(flatButtons(in: list).map(isOneLine), [false, false, false], "a List row's title is on one line")
        // Laid out on its lines, not only drawn so.
        let rowHeights = flatButtons(in: list).map(height)
        DestroyWindow(list)
        pump()

        let form = try show(NavigationStack {
            Form {
                NavigationLink(long) { Text("Page") }
                NavigationLink(long) { Text("Page") }.buttonStyle(.bordered)
            }
        }, width: 200, height: 400)
        XCTAssertEqual(flatButtons(in: form).map(isOneLine), [true, true], "a Form's title wraps")
        let formHeight = try XCTUnwrap(flatButtons(in: form).first.map(height))
        for h in rowHeights {
            XCTAssertGreaterThan(h, formHeight + 10, "a List row isn't as tall as its lines")
        }
    }

    /// What a List row opens isn't in the row: a link on the pushed page
    /// stays on one line.
    func testAPageOpenedFromAListRowIsNotInIt() throws {
        let root = try show(NavigationStack {
            List {
                NavigationLink("Open") {
                    VStack { Text("Page"); NavigationLink(long) { Text("Deeper") }.buttonStyle(.bordered) }
                }
            }
        }, width: 200, height: 400)
        let open = try XCTUnwrap(flatButtons(in: root).first)
        SendMessageW(open, UINT(WM_KEYDOWN), WPARAM(VK_RETURN), 0)
        SendMessageW(open, UINT(WM_KEYUP), WPARAM(VK_RETURN), 0)
        pump()
        XCTAssertTrue(visibleText("Page", in: root), "the link didn't push")
        let deeper = try XCTUnwrap(flatButtons(in: root).first { shown($0, in: root) && winButtonLabelText($0) == long })
        XCTAssertTrue(isOneLine(deeper), "a pushed page counts as in the List row")
    }

    /// Click, focus, Return and Space push, as before, in a style.
    func testClickFocusAndKeysPush() throws {
        for (key, viewLabel) in [(0, false), (VK_RETURN, false), (VK_SPACE, true), (VK_RETURN, true)] {
            let root = try show(NavigationStack {
                VStack {
                    if viewLabel {
                        NavigationLink { Text("Page") } label: { HStack { Text("Go") } }.buttonStyle(.plain)
                    } else {
                        NavigationLink("Go") { Text("Page") }.buttonStyle(.borderless)
                    }
                }
            })
            let button = try XCTUnwrap(viewLabel ? labelButtons(in: root).first : flatButtons(in: root).first)
            SetFocus(button)
            XCTAssertEqual(GetFocus(), button, "it can't take the focus")
            if key == 0 {
                SendMessageW(button, UINT(WM_LBUTTONDOWN), WPARAM(MK_LBUTTON), 0x0002_0002)
                SendMessageW(button, UINT(WM_LBUTTONUP), 0, 0x0002_0002)
            } else {
                SendMessageW(button, UINT(WM_KEYDOWN), WPARAM(key), 0)
                SendMessageW(button, UINT(WM_KEYUP), WPARAM(key), 0)
            }
            pump()
            XCTAssertTrue(visibleText("Page", in: root), "key \(key), view label \(viewLabel): no push")
            DestroyWindow(root)
            pump()
        }
    }

    func testChangingTheStyleInARebuild() throws {
        let probe = StyleProbe()
        let root = try show(StyleFlip(probe: probe), width: 200)
        XCTAssertEqual(flatButtons(in: root).map(isOneLine), [true])
        XCTAssertEqual(colors(of: try label("View", in: root)).brush, buttonFace)
        probe.plain?.wrappedValue = true
        pump()
        XCTAssertEqual(flatButtons(in: root).map(isOneLine), [false], "still bordered after the rebuild")
        XCTAssertNotEqual(colors(of: try label("View", in: root)).brush, buttonFace, "the view label still has a face")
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
        NavigationStack {
            VStack {
                NavigationLink(long) { Text("Page") }
                NavigationLink { Text("Page") } label: { HStack { Text("View") } }
            }
            .buttonStyle(plain ? .plain : .bordered)
            // Behind a bare button: its label's text gets the yellow.
            .background(Color.yellow)
        }
    }
}
