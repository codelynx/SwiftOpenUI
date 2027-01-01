import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// The .borderless button style on Win32 (#600), as measured in SwiftUI on
// macOS: no border or background; a long title wraps; the label is half as
// strong as the text color (a quarter disabled) unless it has a color,
// which stays as strong when the button is disabled. Shapes in the label
// are dimmed as its text is.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIBorderlessButtonTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, borderlessTestProc, 97, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

private let borderlessTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

final class Win32BorderlessButtonTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    // MARK: 1. Titles as a string and as a view, enabled and disabled

    /// A string title is the text color at half strength, a quarter when
    /// disabled; .plain's is at full strength.
    func testAStringTitleIsDimmed() throws {
        let root = try show(VStack {
            Button("Borderless") {}.buttonStyle(.borderless)
            Button("Disabled") {}.buttonStyle(.borderless).disabled(true)
            Button("Plain") {}.buttonStyle(.plain)
        })
        let alphas = flatButtons(in: root).compactMap { win32FlatButtonTitleColor($0)?.3 }
        XCTAssertEqual(alphas, [0.5, 0.25, 1])
    }

    /// A long string title wraps, as with .plain; a bordered one stays on
    /// one line.
    func testALongStringTitleWraps() throws {
        let root = try show(VStack(spacing: 0) {
            Button(long) {}.buttonStyle(.borderless)
            Button(long) {}.buttonStyle(.bordered)
        }, width: 200)
        let buttons = flatButtons(in: root)
        XCTAssertEqual(buttons.count, 2)
        guard buttons.count == 2 else { return }
        var b = RECT(), o = RECT()
        GetWindowRect(buttons[0], &b)
        GetWindowRect(buttons[1], &o)
        XCTAssertGreaterThan(b.bottom - b.top, o.bottom - o.top + 10, "the borderless title didn't wrap")
        XCTAssertNil(win32FlatButtonTitleBox(buttons[0]), "a borderless title is drawn on one line")
    }

    /// A view as the label: no button-face background, and its text dimmed:
    /// about half of black over what is behind it, lighter when disabled.
    func testAViewLabelIsDimmed() throws {
        let root = try show(VStack {
            Button {} label: { HStack { Text("Borderless") } }.buttonStyle(.borderless)
            Button {} label: { HStack { Text("Disabled") } }.buttonStyle(.borderless).disabled(true)
            Button {} label: { HStack { Text("Plain") } }.buttonStyle(.plain)
        }.background(Color.yellow))
        let enabled = colors(of: try label("Borderless", in: root))
        let disabled = colors(of: try label("Disabled", in: root))
        let plain = colors(of: try label("Plain", in: root))
        XCTAssertEqual(red(plain.text), 0, "a plain label isn't dimmed")
        XCTAssertTrue((100...160).contains(red(enabled.text)), "half strength: \(red(enabled.text))")
        XCTAssertTrue((170...215).contains(red(disabled.text)), "a quarter: \(red(disabled.text))")
        // On yellow, the label's background is the yellow behind it.
        XCTAssertNotEqual(enabled.brush, LRESULT(Int(bitPattern: GetSysColorBrush(COLOR_BTNFACE))),
                          "a borderless label has a button-face background")
        // Neither has a background since #611: both get the yellow's brush.
        XCTAssertEqual(plain.brush, enabled.brush, "a plain label's background differs")
        XCTAssertLessThan(Int((enabled.text >> 16) & 0xFF), 30, "dimmed over yellow, blue stays low")
        XCTAssertTrue(IsWindowEnabled(try label("Disabled", in: root)), "a disabled Static would be drawn gray")
        XCTAssertFalse(IsWindowEnabled(try XCTUnwrap(labelButtons(in: root).dropFirst().first)), "the button isn't disabled")
    }

    /// Disabled, a control in the label is disabled too; only its texts
    /// stay enabled, so they keep their colors. A borderless button in a
    /// borderless label isn't dimmed twice.
    func testADisabledLabelsControlsAndANestedButton() throws {
        let root = try show(VStack {
            Button {} label: { HStack { Text("Label"); Toggle("Inner", isOn: .constant(true)) } }
                .buttonStyle(.borderless).disabled(true)
            Button {} label: { HStack { Button {} label: { HStack { Text("Nested") } } } }
                .buttonStyle(.borderless)
        })
        XCTAssertTrue(IsWindowEnabled(try label("Label", in: root)))
        let controls = all(root).filter { className(of: $0) == "Button" }
        XCTAssertFalse(controls.isEmpty, "no native toggle")
        for control in controls {
            XCTAssertFalse(IsWindowEnabled(control), "a control in a disabled label stays enabled")
        }
        let nested = colors(of: try label("Nested", in: root)).text
        XCTAssertTrue((100...160).contains(red(nested)), "dimmed twice or not at all: \(red(nested))")
    }

    // MARK: 2. A color replaces the dimmed one

    /// On the label or outside the button, a color is kept at full strength,
    /// also when the button is disabled.
    func testAColorIsKept() throws {
        let root = try show(VStack {
            Button {} label: { HStack { Text("Own") .foregroundColor(.red) } }.buttonStyle(.borderless)
            Button {} label: { HStack { Text("Own off").foregroundColor(.red) } }.buttonStyle(.borderless).disabled(true)
            Button {} label: { HStack { Text("Outside") } }.buttonStyle(.borderless).foregroundColor(.red)
            Button("String outside") {}.buttonStyle(.borderless).foregroundColor(.red)
            Button("String off") {}.buttonStyle(.borderless).foregroundColor(.red).disabled(true)
        })
        for name in ["Own", "Own off", "Outside"] {
            let c = colors(of: try label(name, in: root)).text
            XCTAssertEqual([red(c), green(c)], [255, 0], "\(name) isn't red")
        }
        let strings = flatButtons(in: root).compactMap { win32FlatButtonTitleColor($0) }
        XCTAssertEqual(strings.count, 2)
        for color in strings {
            XCTAssertEqual([color.0, color.1, color.3], [1, 0, 1], "a string title with a color is dimmed")
        }
    }

    /// Shapes in the label are dimmed as its text is, unless a color is set.
    func testShapesInTheLabelAreDimmed() throws {
        let root = try show(VStack {
            Button {} label: { Circle().frame(width: 10, height: 10) }.buttonStyle(.borderless)
            Button {} label: { Circle().frame(width: 10, height: 10) }.buttonStyle(.borderless).disabled(true)
            Button {} label: { Circle().frame(width: 10, height: 10) }.buttonStyle(.borderless).foregroundColor(.red)
            Button {} label: { Circle().frame(width: 10, height: 10) }.buttonStyle(.plain)
        })
        let buttons = labelButtons(in: root)
        XCTAssertEqual(buttons.count, 4)
        let alphas = buttons.map { button in descendants(of: button).compactMap(win32DimmedShapeAlpha).first }
        XCTAssertEqual(alphas, [0.5, 0.25, nil, nil])
    }

    // MARK: 3. Click, focus, Return and Space, as with .plain

    func testClickFocusAndKeysWork() throws {
        var count = 0
        let root = try show(VStack {
            Button("String") { count += 1 }.buttonStyle(.borderless)
            Button { count += 10 } label: { HStack { Text("View") } }.buttonStyle(.borderless)
        })
        let string = try XCTUnwrap(flatButtons(in: root).first), view = try XCTUnwrap(labelButtons(in: root).first)
        for button in [string, view] {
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
        }
        XCTAssertEqual(count, 3 + 30, "a click, Return and Space each run the action once")
    }

    // MARK: 4. A style changed in a rebuild

    func testChangingTheStyleInARebuild() throws {
        let probe = StyleProbe()
        let root = try show(StyleFlip(probe: probe))
        XCTAssertEqual(flatButtons(in: root).first.flatMap { win32FlatButtonTitleColor($0)?.3 }, 1)
        probe.borderless?.wrappedValue = true
        pump()
        let button = try XCTUnwrap(flatButtons(in: root).first)
        XCTAssertEqual(win32FlatButtonTitleColor(button)?.3, 0.5, "still bordered after the rebuild")
        XCTAssertNil(win32FlatButtonTitleBox(button), "still drawn on one line")
        let viewLabel = colors(of: try label("View", in: root)).text
        XCTAssertTrue((100...160).contains(red(viewLabel)), "the view label isn't dimmed after the rebuild")
    }

    // MARK: 5. In a toolbar, a List row and an HStack

    func testInAToolbarAListAndAnHStack() throws {
        let cases: [(String, AnyView)] = [
            ("toolbar", AnyView(NavigationStack {
                Text("Content").toolbar { ToolbarItem { Button("Edit") {}.buttonStyle(.borderless) } }
            })),
            ("List row", AnyView(List { Button("Edit") {}.buttonStyle(.borderless) })),
            ("HStack", AnyView(HStack { Text("Name"); Button("Edit") {}.buttonStyle(.borderless) })),
        ]
        for (name, view) in cases {
            let root = try show(view)
            let alphas = flatButtons(in: root).compactMap { win32FlatButtonTitleColor($0)?.3 }
            XCTAssertEqual(alphas, [0.5], name)
            DestroyWindow(root)
            pump()
        }
        // A long title shares an HStack, and wraps.
        let root = try show(HStack(spacing: 10) { Text(long); Button(long) {}.buttonStyle(.borderless) }, width: 300)
        let button = try XCTUnwrap(flatButtons(in: root).first)
        var r = RECT(), stack = RECT()
        GetWindowRect(button, &r)
        GetWindowRect(root, &stack)
        XCTAssertLessThanOrEqual(r.right, stack.right, "the button runs past the stack")
        XCTAssertGreaterThan(r.bottom - r.top, 40, "the title didn't wrap")
    }
}

private final class StyleProbe {
    var borderless: Binding<Bool>?
}

private struct StyleFlip: View {
    let probe: StyleProbe
    @State var borderless = false
    var body: some View {
        let _ = { probe.borderless = $borderless }()
        VStack {
            Button("String") {}
            Button {} label: { HStack { Text("View") } }
        }
        .buttonStyle(borderless ? .borderless : .bordered)
    }
}
