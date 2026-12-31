import XCTest
import Foundation
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// What an open sheet, cover or popover shows follows its presenting view
// (#512) while the user works in it: typing keeps the field's focus and
// cursor, a drag goes on while new content waits, and a popover takes its
// content's size. The cases GTK4PresentedContentTests has that #512 left
// out.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIPresentedInteractionTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, interactionTestProc, 92, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let interactionTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

/// The open presentations: the visible windows the test window owns.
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

private func inPresentations(_ match: (HWND) -> Bool) -> HWND? {
    roots().flatMap { descendants(of: $0) }.first(where: match)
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

private func set<T>(_ binding: Binding<T>?, _ newValue: T, line: UInt = #line) {
    guard let binding else { return XCTFail("no binding", line: line) }
    binding.wrappedValue = newValue
    pump()
}

private func lParam(x: Int32, y: Int32) -> LPARAM {
    LPARAM(Int(bitPattern: UInt((UInt32(UInt16(truncatingIfNeeded: y)) << 16) | UInt32(UInt16(truncatingIfNeeded: x)))))
}

final class Win32PresentedInteractionTests: XCTestCase {
    override func setUp() {
        super.setUp()
        value = nil; open = nil
    }

    override func tearDown() {
        roots().forEach { DestroyWindow($0) }
        pump()
        super.tearDown()
    }

    /// Typing in the content changes the parent's state, which rebuilds the
    /// content: the field keeps the focus and the cursor stays at the end.
    /// (A changed TextField isn't updated in place on Win32, in a window too:
    /// a rebuild makes it again and restores its focus and selection.)
    func testTypingInTheContent() throws {
        for kind in Kind.allCases {
            open = nil
            let root = try show(Parent(kind: kind, content: .field))
            set(open, true)
            func field() -> HWND? { inPresentations { className(of: $0).lowercased() == "edit" } }
            let first = try XCTUnwrap(field(), "\(kind): no field")
            SetFocus(first)
            XCTAssertEqual(GetFocus(), first, "\(kind): can't focus the field")
            for text in ["4", "42", "421"] {
                let current = try XCTUnwrap(field(), "\(kind): no field")
                let wide: [WCHAR] = Array(text.utf16) + [0]
                _ = wide.withUnsafeBufferPointer { SetWindowTextW(current, $0.baseAddress!) }
                let end = WPARAM(text.utf16.count)
                SendMessageW(current, UINT(EM_SETSEL), end, LPARAM(Int(end)))
                let command = WPARAM(WPARAM(GetDlgCtrlID(current)) | (WPARAM(EN_CHANGE) << 16))
                SendMessageW(current, UINT(WM_COMMAND), command, LPARAM(Int(bitPattern: current)))
                pump()
                XCTAssertEqual(value?.wrappedValue, Int(text), "\(kind)")
                XCTAssertEqual(shown(), ["value \(text)"], "\(kind)")
                let after = try XCTUnwrap(field(), "\(kind): the field is gone")
                XCTAssertEqual(windowText(of: after), text, "\(kind)")
                XCTAssertEqual(GetFocus(), after, "\(kind): the field lost its focus")
                var start: DWORD = 0, stop: DWORD = 0
                SendMessageW(after, UINT(EM_GETSEL), WPARAM(UInt(bitPattern: withUnsafeMutablePointer(to: &start) { Int(bitPattern: $0) })),
                             LPARAM(withUnsafeMutablePointer(to: &stop) { Int(bitPattern: $0) }))
                XCTAssertEqual(start, DWORD(text.utf16.count), "\(kind): the cursor moved")
                XCTAssertEqual(stop, DWORD(text.utf16.count), "\(kind): the cursor moved")
            }
            close(root)
        }
    }

    /// New content that needs new windows waits for a drag in the content to
    /// end: the slider stays, and the content follows when it's released.
    func testADragInTheContentGoesOn() throws {
        for kind in Kind.allCases {
            open = nil
            sliderValue = 0
            let root = try show(Parent(kind: kind, content: .slider))
            set(open, true)
            let slider = try XCTUnwrap(inPresentations { hostedNodeKind(of: $0) == .slider }, "\(kind): no slider")
            var r = RECT()
            GetClientRect(slider, &r)
            SendMessageW(slider, UINT(WM_LBUTTONDOWN), WPARAM(MK_LBUTTON), lParam(x: 2, y: 5))
            SendMessageW(slider, UINT(WM_MOUSEMOVE), WPARAM(MK_LBUTTON), lParam(x: r.right / 2, y: 5))
            // Rows more: new windows.
            set(value, 2)
            SendMessageW(slider, UINT(WM_MOUSEMOVE), WPARAM(MK_LBUTTON), lParam(x: r.right * 3 / 4, y: 5))
            XCTAssertTrue(IsWindow(slider), "\(kind): the drag was cancelled")
            XCTAssertGreaterThan(sliderValue, 60, "\(kind): the drag stopped")
            SendMessageW(slider, UINT(WM_LBUTTONUP), 0, lParam(x: r.right * 3 / 4, y: 5))
            pump()
            XCTAssertEqual(shown(), ["value 2"], "\(kind): not updated after the drag")
            close(root)
        }
    }

    /// A popover takes its content's size as it grows and shrinks, from the
    /// parent's state, and stays open.
    func testPopoverTakesItsContentsSize() throws {
        open = nil
        let root = try show(Parent(kind: .popover, content: .rows))
        set(open, true)
        let before = roots()
        var heights: [Int32] = []
        for n in [1, 12, 3, 0] {
            set(value, n)
            XCTAssertEqual(roots(), before, "\(n): closed or reopened")
            XCTAssertEqual(open?.wrappedValue, true, "\(n)")
            let popup = try XCTUnwrap(before.first)
            let label = try XCTUnwrap(inPresentations { windowText(of: $0) == "value \(n)" }, "\(n): no label")
            var p = RECT(), l = RECT()
            GetWindowRect(popup, &p)
            GetWindowRect(label, &l)
            XCTAssertLessThanOrEqual(l.bottom, p.bottom, "\(n): the content is cut off")
            heights.append(p.bottom - p.top)
        }
        XCTAssertLessThan(heights[0], heights[1], "it didn't grow: \(heights)")
        XCTAssertLessThan(heights[3], heights[1], "it didn't shrink: \(heights)")
        XCTAssertLessThan(heights[3], 120, "it isn't its content's size: \(heights)")
        close(root)
    }

    /// Content without a size of its own still gets a usable popover, and
    /// content taller than the screen is limited to it, as in SwiftUI
    /// (measured on macOS: a List 276x276, a Color 36x36).
    func testPopoverSizeForFlexibleAndTallContent() throws {
        var report: [String] = []
        for sizing in Sizing.allCases {
            open = nil
            let root = try show(SizingParent(sizing: sizing))
            set(open, true)
            guard let popup = roots().first else {
                XCTFail("\(sizing): no popover, isPresented \(String(describing: open?.wrappedValue))")
                close(root)
                continue
            }
            var client = RECT(), window = RECT()
            GetClientRect(popup, &client)
            GetWindowRect(popup, &window)
            var info = MONITORINFO()
            info.cbSize = DWORD(MemoryLayout<MONITORINFO>.size)
            GetMonitorInfoW(MonitorFromWindow(popup, DWORD(MONITOR_DEFAULTTONEAREST)), &info)
            let work = info.rcWork
            let scale = Double(GetDpiForWindow(popup)) / 96
            let w = Double(client.right) / scale, h = Double(client.bottom) / scale
            report.append("\(sizing): \(Int(w))x\(Int(h))pt, window \(window.top)...\(window.bottom) of \(work.top)...\(work.bottom)")
            XCTAssertGreaterThanOrEqual(w, 30, "\(sizing): too narrow")
            XCTAssertGreaterThanOrEqual(h, 30, "\(sizing): too short")
            XCTAssertGreaterThanOrEqual(window.top, work.top, "\(sizing): off the screen")
            XCTAssertLessThanOrEqual(window.bottom, work.bottom, "\(sizing): off the screen")
            switch sizing {
            case .list:
                XCTAssertGreaterThanOrEqual(w, 150, "a List's popover is too narrow to use")
                XCTAssertGreaterThanOrEqual(h, 150, "a List's popover is too short to use")
                XCTAssertNotNil(inPresentations { windowText(of: $0) == "row 0" }, "no row shown")
            case .tall:
                XCTAssertNotNil(inPresentations { windowText(of: $0) == "row 0" }, "no row shown")
            case .scrollText:
                XCTAssertGreaterThanOrEqual(w, 20)
            default:
                break
            }
            close(root)
        }
        print("POPOVER SIZES\n" + report.joined(separator: "\n"))
    }

    @discardableResult
    private func show<V: View>(_ view: V) throws -> HWND {
        let root = try XCTUnwrap(winRenderView(view, in: testContext()))
        pump()
        return root
    }

    private func close(_ root: HWND) {
        roots().forEach { DestroyWindow($0) }
        DestroyWindow(root)
        pump()
    }
}

// MARK: - Fixtures

private enum Kind: CaseIterable { case sheet, itemSheet, cover, popover }
private enum Content { case field, slider, rows }
private struct Item: Identifiable { let id = 1; var n = 0 }

nonisolated(unsafe) private var value: Binding<Int>?
nonisolated(unsafe) private var open: Binding<Bool>?
nonisolated(unsafe) private var sliderValue = 0.0

private struct Parent: View {
    let kind: Kind
    let content: Content
    @SwiftOpenUI.State private var n = 0
    @SwiftOpenUI.State private var isOpen = false
    var body: some View {
        if open == nil { value = $n; open = $isOpen }
        return Presenting(kind: kind, content: content, open: $isOpen, value: $n)
    }
}

private struct Presenting: View {
    let kind: Kind
    let content: Content
    let open: Binding<Bool>
    let value: Binding<Int>

    @SwiftOpenUI.ViewBuilder
    var body: some View {
        let n = value.wrappedValue
        switch kind {
        case .sheet:
            Text("presenter").sheet(isPresented: open) { Shown(content: content, n: n, value: value) }
        case .itemSheet:
            let item = Binding<Item?>(get: { open.wrappedValue ? Item(n: n) : nil }, set: { open.wrappedValue = $0 != nil })
            Text("presenter").sheet(item: item) { Shown(content: content, n: $0.n, value: value) }
        case .cover:
            Text("presenter").fullScreenCover(isPresented: open) { Shown(content: content, n: n, value: value) }
        case .popover:
            Text("presenter").popover(isPresented: open) { Shown(content: content, n: n, value: value) }
        }
    }
}

private struct Shown: View {
    let content: Content
    let n: Int
    let value: Binding<Int>

    @SwiftOpenUI.ViewBuilder
    var body: some View {
        switch content {
        case .field:
            VStack {
                TextField("field", text: Binding(get: { "\(n)" }, set: { value.wrappedValue = Int($0) ?? 0 }))
                Text("value \(n)")
            }
        case .slider:
            VStack {
                Slider(value: Binding(get: { sliderValue }, set: { sliderValue = $0 }), in: 0...100)
                ForEach(0..<n) { Text("row \($0)") }
                Text("value \(n)")
            }
        case .rows:
            VStack(spacing: 0) {
                ForEach(0..<n) { Text("row \($0)") }
                Text("value \(n)")
            }
        }
    }
}


private enum Sizing: CaseIterable { case list, color, scrollText, spacer, tall }

private struct SizingParent: View {
    let sizing: Sizing
    @SwiftOpenUI.State private var isOpen = false
    var body: some View {
        if open == nil { open = $isOpen }
        return Text("presenter").popover(isPresented: $isOpen) { SizingContent(sizing: sizing) }
    }
}

private struct SizingContent: View {
    let sizing: Sizing
    @SwiftOpenUI.ViewBuilder
    var body: some View {
        switch sizing {
        case .list: List { ForEach(0..<3) { Text("row \($0)") } }
        case .color: Color.red
        case .scrollText: ScrollView { Text("hello") }
        case .spacer: HStack { Text("a"); Spacer(); Text("b") }
        case .tall: VStack(spacing: 0) { ForEach(0..<200) { Text("row \($0)").frame(height: 20) } }
        }
    }
}
