import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// A .plain button with a view as its label has no background, as in SwiftUI
// and as a .plain button with a string title (#611). Its label isn't
// dimmed. The other styles keep the button face.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIPlainLabelTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, plainLabelTestProc, 99, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

private let plainLabelTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private let buttonFace = LRESULT(Int(bitPattern: GetSysColorBrush(COLOR_BTNFACE)))

/// The color `button` erases its background with, at its center.
private func erasedColor(of button: HWND) -> COLORREF {
    var rect = RECT()
    GetClientRect(button, &rect)
    let screen = GetDC(nil)
    let dc = CreateCompatibleDC(screen)!
    let bitmap = CreateCompatibleBitmap(screen, rect.right, rect.bottom)
    ReleaseDC(nil, screen)
    let old = SelectObject(dc, bitmap)
    defer { SelectObject(dc, old); DeleteObject(bitmap); DeleteDC(dc) }
    SendMessageW(button, UINT(WM_ERASEBKGND), WPARAM(UInt(bitPattern: Int(bitPattern: UnsafeRawPointer(dc)))), 0)
    return GetPixel(dc, rect.right / 2, 1)
}

/// Color.yellow (1, 0.8, 0) as a COLORREF.
private let yellow: COLORREF = win32_RGB(UInt8(Color.yellow.red * 255), UInt8(Color.yellow.green * 255),
                                         UInt8(Color.yellow.blue * 255))

final class Win32PlainLabelBackgroundTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    /// It shows what is behind it: the yellow around it.
    func testAPlainLabelHasNoBackground() throws {
        let root = try show(VStack {
            Button {} label: { HStack { Text("Plain") } }.buttonStyle(.plain)
        }.background(Color.yellow))
        let button = try XCTUnwrap(labelButtons(in: root).first)
        XCTAssertEqual(erasedColor(of: button), yellow, "a plain button paints a background")
        XCTAssertNotEqual(colors(of: try label("Plain", in: root)).brush, buttonFace,
                          "a plain label's text is on the button face")
    }

    /// Its label is the full text color, and faded when disabled.
    func testAPlainLabelIsNotDimmed() throws {
        let root = try show(VStack {
            Button {} label: { HStack { Text("Plain") } }.buttonStyle(.plain)
            Button {} label: { HStack { Text("Off") } }.buttonStyle(.plain).disabled(true)
            Button {} label: { HStack { Text("Red").foregroundColor(.red) } }.buttonStyle(.plain)
        }.background(Color.yellow))
        XCTAssertEqual(colors(of: try label("Plain", in: root)).text, 0, "a plain label is dimmed")
        XCTAssertEqual(colors(of: try label("Red", in: root)).text, 0x0000_00FF)
        // Disabled, Windows draws the text faded, as a plain string title.
        XCTAssertFalse(IsWindowEnabled(try label("Off", in: root)))
    }

    /// The other styles keep the button face, so white text stays readable.
    func testOtherStylesKeepTheButtonFace() throws {
        let root = try show(VStack {
            Button {} label: { HStack { Text("Automatic").foregroundColor(.white) } }
            Button {} label: { HStack { Text("Bordered").foregroundColor(.white) } }.buttonStyle(.bordered)
            Button {} label: { HStack { Text("Prominent").foregroundColor(.white) } }.buttonStyle(.borderedProminent)
        }.background(Color.yellow))
        for name in ["Automatic", "Bordered", "Prominent"] {
            XCTAssertEqual(colors(of: try label(name, in: root)).brush, buttonFace, name)
        }
        for button in labelButtons(in: root) {
            XCTAssertEqual(erasedColor(of: button), GetSysColor(COLOR_BTNFACE))
        }
    }

    func testClickFocusAndKeysWork() throws {
        var count = 0
        let root = try show(Button { count += 1 } label: { HStack { Text("Plain") } }.buttonStyle(.plain))
        let button = try XCTUnwrap(labelButtons(in: root).first)
        XCTAssertNotEqual(win32_GetWindowLongPtrW(button, GWL_STYLE) & LONG_PTR(WS_TABSTOP), 0, "not a tab stop")
        SetFocus(button)
        XCTAssertEqual(GetFocus(), button, "it can't take the focus")
        SendMessageW(button, UINT(WM_LBUTTONDOWN), WPARAM(MK_LBUTTON), 0x0002_0002)
        SendMessageW(button, UINT(WM_LBUTTONUP), 0, 0x0002_0002)
        for key in [VK_RETURN, VK_SPACE] {
            SendMessageW(button, UINT(WM_KEYDOWN), WPARAM(key), 0)
            SendMessageW(button, UINT(WM_KEYUP), WPARAM(key), 0)
        }
        pump()
        XCTAssertEqual(count, 3, "a click, Return and Space each run the action once")
    }

    func testChangingTheStyleInARebuild() throws {
        let probe = StyleProbe()
        let root = try show(VStack { StyleFlip(probe: probe) }.background(Color.yellow))
        XCTAssertEqual(erasedColor(of: try XCTUnwrap(labelButtons(in: root).first)), GetSysColor(COLOR_BTNFACE))
        probe.plain?.wrappedValue = true
        pump()
        XCTAssertEqual(erasedColor(of: try XCTUnwrap(labelButtons(in: root).first)), yellow,
                       "still bordered after the rebuild")
        probe.plain?.wrappedValue = false
        pump()
        XCTAssertEqual(erasedColor(of: try XCTUnwrap(labelButtons(in: root).first)), GetSysColor(COLOR_BTNFACE),
                       "still plain after the rebuild")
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
        Button {} label: { HStack { Text("View") } }
            .buttonStyle(plain ? .plain : .bordered)
    }
}
