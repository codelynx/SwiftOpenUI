import XCTest
import Foundation
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// The content of a sheet, cover or popover takes the color and text
// settings set around the view that opens it (#699).

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIPresentedSettingsTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, presentedSettingsProc, 699, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let presentedSettingsProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private func windowText(of hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 256)
    GetWindowTextW(hwnd, &buffer, Int32(buffer.count))
    return String(decodingCString: buffer, as: UTF16.self)
}

private func className(of hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 64)
    GetClassNameW(hwnd, &buffer, Int32(buffer.count))
    return String(decodingCString: buffer, as: UTF16.self)
}

private func isButton(_ hwnd: HWND) -> Bool { className(of: hwnd).lowercased() == "button" }

/// The open presentations: the visible windows the test window owns,
/// directly or through another.
private func roots() -> [HWND] {
    guard let testWindow else { return [] }
    var owned: [HWND] = []
    var window = GetTopWindow(nil)
    while let w = window {
        var owner = GetWindow(w, UINT(GW_OWNER))
        while let o = owner, o != testWindow { owner = GetWindow(o, UINT(GW_OWNER)) }
        if owner != nil, IsWindowVisible(w) { owned.append(w) }
        window = GetWindow(w, UINT(GW_HWNDNEXT))
    }
    return owned
}

/// The "value …" texts in the open presentations.
private func shown() -> [String] {
    roots().flatMap { descendants(of: $0).map(windowText(of:)) }.filter { $0.hasPrefix("value") }.sorted()
}

private func pump(_ ms: DWORD = 100) {
    let start = GetTickCount()
    var msg = MSG()
    repeat {
        while PeekMessageW(&msg, nil, 0, 0, UINT(PM_REMOVE)) {
            TranslateMessage(&msg)
            DispatchMessageW(&msg)
        }
        Sleep(1)
    } while GetTickCount() - start < ms
}


private func font(of w: HWND) -> LOGFONTW {
    var lf = LOGFONTW()
    let f = SendMessageW(w, UINT(WM_GETFONT), 0, 0)
    if f != 0 { GetObjectW(HFONT(bitPattern: Int(f)), Int32(MemoryLayout<LOGFONTW>.size), &lf) }
    return lf
}

/// The text color a Static gets from its parents, as when it paints.
private func textColor(of label: HWND) -> COLORREF {
    let dc = CreateCompatibleDC(nil)!
    defer { DeleteDC(dc) }
    SetTextColor(dc, 0)
    SendMessageW(GetParent(label), UINT(WM_CTLCOLORSTATIC),
                 WPARAM(UInt(bitPattern: Int(bitPattern: UnsafeRawPointer(dc)))),
                 LPARAM(Int(bitPattern: UnsafeRawPointer(label))))
    return GetTextColor(dc)
}

private let longText = "value the quick brown fox jumps over the lazy dog and runs on and on past the end of the line again"

final class Win32PresentedSettingsTests: XCTestCase {
    override func tearDown() {
        roots().forEach { DestroyWindow($0) }
        if let parent = testWindow { while let c = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(c) } }
        pump()
        super.tearDown()
    }

    /// The content's text window of `view`, opened.
    private func presented(_ view: some View) throws -> HWND {
        _ = try XCTUnwrap(winRenderView(view, in: testContext()))
        pump(200)
        return try XCTUnwrap((roots().flatMap(descendants(of:)) + descendants(of: testWindow))
            .first { windowText(of: $0).lowercased().hasPrefix("value") }, "the content's text")
    }

    private func open(_ kind: Kind, _ content: some View) -> AnyView {
        switch kind {
        case .popover: return AnyView(Text("presenter").popover(isPresented: .constant(true)) { content })
        case .sheet: return AnyView(Text("presenter").sheet(isPresented: .constant(true)) { content })
        case .cover: return AnyView(Text("presenter").fullScreenCover(isPresented: .constant(true)) { content })
        }
    }

    private func rgb(_ c: COLORREF) -> [Int] { [Int(c & 0xFF), Int((c >> 8) & 0xFF), Int((c >> 16) & 0xFF)] }

    /// A font and a color around the presenter reach the content.
    func testFontAndColor() throws {
        for kind in Kind.allCases {
            let text = try presented(VStack { open(kind, Text(longText)) }.font(.largeTitle).foregroundColor(.red))
            let reference = try presented(Text("value").font(.largeTitle))
            XCTAssertEqual(font(of: text).lfHeight, font(of: reference).lfHeight, "\(kind): the large title")
            XCTAssertEqual(rgb(textColor(of: text)), [255, 0, 0], "\(kind): red")
            tearDown()
        }
    }

    /// The line limit, letter case, truncation and alignment around the
    /// presenter reach the content.
    func testTextLayout() throws {
        for kind in Kind.allCases {
            let text = try presented(VStack { open(kind, Text(longText).frame(width: 150)) }
                .lineLimit(2).textCase(.uppercase).truncationMode(.tail).multilineTextAlignment(.trailing))
            let style = win32_GetWindowLongPtrW(text, GWL_STYLE)
            XCTAssertEqual(win32LineLimit(text), 2, "\(kind): the line limit")
            XCTAssertTrue(windowText(of: text).hasPrefix("VALUE THE"), "\(kind): upper case")
            XCTAssertEqual(style & 0x4000, 0x4000, "\(kind): an ellipsis at the end")
            XCTAssertEqual(style & 0x3, LONG_PTR(SS_RIGHT), "\(kind): trailing")
            tearDown()
        }
    }

    /// What is set inside the content still wins.
    func testInsideWins() throws {
        let text = try presented(VStack {
            open(.sheet, Text(longText).foregroundColor(.blue).lineLimit(1).multilineTextAlignment(.center))
        }.foregroundColor(.red).lineLimit(3).multilineTextAlignment(.trailing))
        XCTAssertEqual(rgb(textColor(of: text)), [0, 0, 255], "blue inside")
        XCTAssertEqual(win32LineLimit(text), 1, "one line inside")
        XCTAssertEqual(win32_GetWindowLongPtrW(text, GWL_STYLE) & 0x3, LONG_PTR(SS_CENTER), "centered inside")
    }

    /// A change of the settings shows while the content is open.
    func testAChangeShowsWhileOpen() throws {
        for kind in [Kind.popover, .sheet] {
            let probe = Probe()
            let first = try presented(Presenter(probe: probe, kind: kind))
            XCTAssertEqual(rgb(textColor(of: first)), [255, 0, 0], "\(kind): red at first")
            XCTAssertEqual(win32LineLimit(first), 2)
            probe.blue?.wrappedValue = true
            pump(200)
            let kept = try XCTUnwrap(roots().flatMap(descendants(of:)).first { windowText(of: $0).hasPrefix("value") })
            XCTAssertEqual(rgb(textColor(of: kept)), [0, 0, 255], "\(kind): blue")
            probe.limit?.wrappedValue = 3
            pump(200)
            let rebuilt = try XCTUnwrap(roots().flatMap(descendants(of:)).first { windowText(of: $0).hasPrefix("value") })
            XCTAssertEqual(win32LineLimit(rebuilt), 3, "\(kind): the new limit")
            XCTAssertEqual(rgb(textColor(of: rebuilt)), [0, 0, 255], "\(kind): still blue")
            tearDown()
        }
    }

    /// A sheet opened from the label of a disabled borderless button (with
    /// no color around, so that label is dimmed) isn't taken as inside a
    /// dimmed label: a borderless button in it dims its own label, as
    /// anywhere.
    func testADisabledButtonsLabelDoesNotDim() throws {
        _ = try XCTUnwrap(winRenderView(VStack {
            Button(action: {}) {
                Text("presenter").sheet(isPresented: .constant(true)) {
                    Button(action: {}) { Circle().frame(width: 20, height: 20) }.buttonStyle(.borderless)
                }
            }.buttonStyle(.borderless).disabled(true)
        }, in: testContext()))
        pump(200)
        let circle = try XCTUnwrap(roots().flatMap(descendants(of:)).first { win32BareShapeFill($0) != nil }, "the circle")
        XCTAssertNotNil(win32DimmedShapeAlpha(circle), "its own button dims it")
    }

    /// A string-title button in the content takes the color, as a text does.
    func testAButtonTitleTakesTheColor() throws {
        _ = try XCTUnwrap(winRenderView(VStack {
            Text("presenter").sheet(isPresented: .constant(true)) { Button("Done") {}.buttonStyle(.plain) }
        }.foregroundColor(.red), in: testContext()))
        pump(200)
        let button = try XCTUnwrap(roots().flatMap(descendants(of:)).first { win32FlatButtonTitleColor($0) != nil }, "the button")
        RedrawWindow(button, nil, nil, UINT(RDW_INVALIDATE | RDW_UPDATENOW))
        let c = try XCTUnwrap(win32FlatButtonTitleColor(button))
        XCTAssertEqual([c.0, c.1, c.2], [1, 0, 0], "red")
    }

    /// A truncation inside the content keeps the alignment around the
    /// presenter.
    func testATruncationInsideKeepsTheAlignmentAround() throws {
        let text = try presented(VStack {
            open(.sheet, Text(longText).truncationMode(.tail))
        }.multilineTextAlignment(.trailing))
        let style = win32_GetWindowLongPtrW(text, GWL_STYLE)
        XCTAssertEqual(style & 0x3, LONG_PTR(SS_RIGHT), "trailing")
        XCTAssertEqual(style & 0x4000, 0x4000, "an ellipsis at the end")
    }

    /// A shape in the content follows the color, as a text does.
    func testShapesFollowTheColor() throws {
        _ = try XCTUnwrap(winRenderView(VStack { open(.sheet, VStack { Text("value"); Circle().frame(width: 20, height: 20) }) }
            .foregroundColor(.red), in: testContext()))
        pump(200)
        let circle = try XCTUnwrap(roots().flatMap(descendants(of:)).first { win32BareShapeFill($0) != nil }, "the circle")
        let fill = try XCTUnwrap(win32BareShapeFill(circle))
        XCTAssertEqual([fill.0, fill.1, fill.2, fill.3], [1, 0, 0, 1], "red")
    }

    /// Reported as asked: a text built later in one window (a child that
    /// rebuilds itself) also takes the line limit and alignment around it
    /// now, as it takes its font since #681.
    func testATextBuiltLaterInOneWindow() throws {
        let probe = Probe()
        _ = try XCTUnwrap(winRenderView(VStack { Counter(probe: probe) }.lineLimit(2).multilineTextAlignment(.trailing),
                                        in: testContext()))
        pump()
        probe.count?.wrappedValue = 1
        pump(200)
        let added = try XCTUnwrap(descendants(of: testWindow).first { windowText(of: $0) == "value added" })
        XCTAssertEqual(win32LineLimit(added), 2, "the line limit")
        XCTAssertEqual(win32_GetWindowLongPtrW(added, GWL_STYLE) & 0x3, LONG_PTR(SS_RIGHT), "trailing")
    }
}

private enum Kind: CaseIterable { case popover, sheet, cover }

private final class Probe {
    var blue: Binding<Bool>?
    var limit: Binding<Int>?
    var count: Binding<Int>?
}

private struct Presenter: View {
    let probe: Probe
    let kind: Kind
    @State var blue = false
    @State var limit = 2
    var body: some View {
        let _ = { probe.blue = $blue; probe.limit = $limit }()
        VStack {
            switch kind {
            case .popover: Text("presenter").popover(isPresented: .constant(true)) { Text(longText).frame(width: 150) }
            default: Text("presenter").sheet(isPresented: .constant(true)) { Text(longText).frame(width: 150) }
            }
        }
        .foregroundColor(blue ? .blue : .red)
        .lineLimit(limit)
    }
}

private struct Counter: View {
    let probe: Probe
    @State var count = 0
    var body: some View {
        let _ = { probe.count = $count }()
        VStack {
            Text("value \(count)")
            if count > 0 { Text("value added") }
        }
    }
}
