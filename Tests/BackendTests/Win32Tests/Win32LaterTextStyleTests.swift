import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// A text built after the text modifiers around it ran still gets their
// font and style (#681): a child with its own @State that rebuilds itself,
// and a lazy stack's rows that scroll into view. The inner of two still
// wins (#646).

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUILaterTextStyleTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, laterTextTestProc, 681, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

private let laterTextTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private func show<V: View>(_ view: V, width: Int32 = 400, height: Int32 = 300) throws -> HWND {
    let root = try XCTUnwrap(winRenderRootView(view, in: testContext()))
    SetWindowPos(root, nil, 0, 0, width, height, UINT(SWP_NOZORDER))
    pump()
    return root
}

private func text(_ s: String, in root: HWND) throws -> HWND {
    try XCTUnwrap(all(root).first { className(of: $0) == "Static" && windowText(of: $0) == s }, "no \"\(s)\"")
}

private func font(of w: HWND) -> LOGFONTW {
    var lf = LOGFONTW()
    let f = SendMessageW(w, UINT(WM_GETFONT), 0, 0)
    if f != 0 { GetObjectW(HFONT(bitPattern: Int(f)), Int32(MemoryLayout<LOGFONTW>.size), &lf) }
    return lf
}

private func width(_ w: HWND) -> Int32 { var r = RECT(); GetWindowRect(w, &r); return r.right - r.left }
private func height(_ w: HWND) -> Int32 { var r = RECT(); GetWindowRect(w, &r); return r.bottom - r.top }

/// The font and size of `s` when built with `view` at first.
private func reference(_ s: String, _ view: some View) throws -> (font: LOGFONTW, width: Int32, height: Int32) {
    let root = try show(view)
    defer { DestroyWindow(root); pump() }
    let t = try text(s, in: root)
    return (font(of: t), width(t), height(t))
}

private final class Probe { var count: Binding<Int>? }

/// A view with its own state: a change rebuilds only it, and builds a new
/// text (a changed string alone is written into the window it has).
private struct Counter: View {
    let probe: Probe
    @State var count = 0
    var body: some View {
        let _ = { probe.count = $count }()
        VStack {
            Text("Count \(count)")
            if count > 0 { Text("Added \(count)") }
        }
    }
}

final class Win32LaterTextStyleTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    /// The text of a child that rebuilds itself, after a change.
    private func changed(_ make: (Probe) -> some View) throws -> (font: LOGFONTW, width: Int32, height: Int32) {
        let probe = Probe()
        let root = try show(VStack { make(probe); Spacer() })
        defer { DestroyWindow(root); pump() }
        XCTAssertNotNil(all(root).first { windowText(of: $0) == "Count 0" })
        probe.count?.wrappedValue = 12
        pump(timeoutMs: 60)
        let t = try XCTUnwrap(all(root).first { ["Static", "Edit"].contains(className(of: $0)) && windowText(of: $0) == "Added 12" },
                              "no \"Added 12\"")
        return (font(of: t), width(t), height(t))
    }

    /// `VStack { Counter() }.font(.title)`: after a change the text still
    /// has the title font and its size.
    func testAFontAroundAChildThatRebuilds() throws {
        let after = try changed { p in VStack { Counter(probe: p) }.font(.title) }
        let ref = try reference("Added 12", VStack { Text("Added 12").font(.title); Spacer() })
        XCTAssertEqual(after.font.lfHeight, ref.font.lfHeight, "the title's height")
        XCTAssertEqual(after.width, ref.width, "width")
        XCTAssertEqual(after.height, ref.height, "height")
    }

    /// `.bold()`, `.italic()`, `.underline()`, `.strikethrough()` and
    /// `.fontWeight(_:)` around it.
    func testAStyleAroundAChildThatRebuilds() throws {
        let bold = try changed { p in VStack { Counter(probe: p) }.bold() }
        XCTAssertEqual(bold.font.lfWeight, FW_BOLD, "bold")
        XCTAssertEqual(bold.width, try reference("Added 12", VStack { Text("Added 12").bold(); Spacer() }).width, "bold width")
        let styled = try changed { p in VStack { Counter(probe: p) }.italic().underline().strikethrough().fontWeight(.light) }
        XCTAssertEqual(styled.font.lfItalic, 1, "italic")
        XCTAssertEqual(styled.font.lfUnderline, 1, "underline")
        XCTAssertEqual(styled.font.lfStrikeOut, 1, "strikethrough")
        XCTAssertEqual(styled.font.lfWeight, FW_LIGHT, "light")
        let both = try changed { p in VStack { Counter(probe: p) }.font(.title).bold() }
        let ref = try reference("Added 12", VStack { Text("Added 12").font(.title).bold(); Spacer() })
        XCTAssertEqual(both.font.lfHeight, ref.font.lfHeight, "a bold title's height")
        XCTAssertEqual(both.font.lfWeight, FW_BOLD, "a bold title")
    }

    /// The inner of two still wins (#646), also after a change.
    func testTheInnerOfTwoWins() throws {
        let inner = try changed { p in VStack { Counter(probe: p).font(.title3) }.font(.title) }
        let ref = try reference("Added 12", VStack { Text("Added 12").font(.title3); Spacer() })
        XCTAssertEqual(inner.font.lfHeight, ref.font.lfHeight, "the inner title3 font")
        XCTAssertEqual(inner.width, ref.width, "the inner font's width")
        let light = try changed { p in VStack { Counter(probe: p).fontWeight(.light) }.bold() }
        XCTAssertEqual(light.font.lfWeight, FW_LIGHT, "the inner weight")
        let lined = try changed { p in VStack { Counter(probe: p).underline() }.underline(false) }
        XCTAssertEqual(lined.font.lfUnderline, 1, "the inner underline()")
        // Passes without #681 too: the default is no underline.
        let plain = try changed { p in VStack { Counter(probe: p).underline(false) }.underline() }
        XCTAssertEqual(plain.font.lfUnderline, 0, "the inner underline(false)")
    }

    /// A selectable text built later is sized for the font around it, as
    /// at the first build.
    func testASelectableTextBuiltLater() throws {
        let after = try changed { p in VStack { Counter(probe: p) }.textSelection(.enabled).font(.title) }
        let probe = Probe()
        let root = try show(VStack { VStack { Counter(probe: probe, count: 12) }.textSelection(.enabled).font(.title); Spacer() })
        defer { DestroyWindow(root); pump() }
        let first = try XCTUnwrap(all(root).first { className(of: $0) == "Edit" && windowText(of: $0) == "Added 12" })
        XCTAssertEqual(after.font.lfHeight, font(of: first).lfHeight, "the title font")
        XCTAssertEqual(after.width, width(first), "width")
        XCTAssertEqual(after.height, height(first), "height")
    }

    /// A `LazyVStack` of 200 texts in a `ScrollView` with `.bold()` and a
    /// font around it: the rows that appear when it scrolls have them too.
    func testRowsThatScrollIntoView() throws {
        let root = try show(ScrollView {
            LazyVStack { ForEach(0..<200, id: \.self) { Text("Row \($0)") } }
        }.bold().font(.title3))
        let scroll = try XCTUnwrap(all(root).first { className(of: $0) == "SwiftUIScrollView" })
        XCTAssertNil(all(root).first { className(of: $0) == "Static" && windowText(of: $0) == "Row 199" },
                     "the last row isn't built yet")
        var last: Int32 = -1
        for _ in 0..<2000 {
            SendMessageW(scroll, UINT(WM_VSCROLL), WPARAM(SB_PAGEDOWN), 0)
            let pos = GetScrollPos(scroll, INT(SB_VERT))
            if pos == last { break }
            last = pos
        }
        pump()
        let row = try text("Row 199", in: root)
        let ref = try reference("Row 199", VStack { Text("Row 199").bold().font(.title3); Spacer() })
        XCTAssertEqual(font(of: row).lfWeight, FW_BOLD, "bold")
        XCTAssertEqual(font(of: row).lfHeight, ref.font.lfHeight, "the title3 height")
        XCTAssertEqual(width(row), ref.width, "width")
    }
}
