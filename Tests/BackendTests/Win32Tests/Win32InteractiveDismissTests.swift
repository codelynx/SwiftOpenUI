import XCTest
import Foundation
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// .interactiveDismissDisabled(), as measured in SwiftUI on macOS:
// - Anywhere in a sheet's content: Escape and the close button don't close
//   it, and a dismissal confirmation isn't asked. In a popover, neither
//   Escape nor a click outside does. isPresented, dismiss() and a
//   .cancelAction button still work.
// - The first in the content decides: the outermost, then in view order. A
//   `false` counts too. It may change while the sheet is open.
// - In an inner sheet it's about that sheet only; on the presenting view it
//   does nothing. It doesn't change the layout.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIInteractiveDismissTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, dismissTestProc, 94, 0)
    }
    var env = getCurrentEnvironment()
    env.windowID = Int(bitPattern: testWindow)
    setCurrentEnvironment(env)
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let dismissTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

/// The texts in the open presentations.
private func presented() -> [String] {
    roots().flatMap { descendants(of: $0).map(windowText(of:)) }.filter { !$0.isEmpty }
}

/// As the app's message loop: keyboard shortcuts first.
private func pump(_ ms: DWORD = 100) {
    let start = GetTickCount()
    var msg = MSG()
    repeat {
        while PeekMessageW(&msg, nil, 0, 0, UINT(PM_REMOVE)) {
            if msg.message == UINT(WM_KEYDOWN) || msg.message == UINT(WM_SYSKEYDOWN),
               let hwnd = msg.hwnd, win32DispatchKeyboardShortcut(wParam: msg.wParam, hwnd: hwnd) {
                continue
            }
            TranslateMessage(&msg)
            DispatchMessageW(&msg)
        }
        Sleep(1)
    } while GetTickCount() - start < ms
}

/// Escape, pressed in the first control of the open presentation.
private func pressEscape(line: UInt = #line) {
    guard let target = roots().first.flatMap({ descendants(of: $0).last ?? $0 }) else {
        return XCTFail("nothing presented", line: line)
    }
    PostMessageW(target, UINT(WM_KEYDOWN), WPARAM(VK_ESCAPE), 1)
    PostMessageW(target, UINT(WM_KEYUP), WPARAM(VK_ESCAPE), LPARAM(bitPattern: 0xC000_0001))
    pump()
}


private final class Probe {
    var log: [String] = []
    var isOpen: Binding<Bool>!
    var flag: Binding<Bool>?
    var asking: Binding<Bool>?
    var dismiss: DismissAction?
}

/// Where the modifier goes in the sheet's content.
private enum Placement {
    case none, onContent, deep, onPresenter
    case outerFalseInnerTrue, firstFalseThenTrue, firstTrueThenFalse
    case fromState          // `flag` in the content's own state, true at first
    case withConfirmation   // with a dismissalConfirmationDialog too
    case cancelButton       // with a .cancelAction button
}

final class Win32InteractiveDismissTests: XCTestCase {
    override func tearDown() {
        roots().forEach { DestroyWindow($0) }
        if let testWindow {
            while let child = GetWindow(testWindow, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    private func show<V: View>(_ view: V) throws -> HWND {
        let root = try XCTUnwrap(winRenderView(view, in: testContext()))
        pump()
        return root
    }

    private func openSheet(_ placement: Placement, line: UInt = #line) throws -> Probe {
        let p = Probe()
        _ = try show(Presenter(probe: p, placement: placement))
        XCTAssertEqual(roots().count, 1, "the sheet isn't open", line: line)
        return p
    }

    /// Escape and the close button leave the sheet, wherever the modifier is
    /// in its content; without it, or on the presenting view, they close it.
    func testEscapeAndTheCloseButton() throws {
        var wrong: [String] = []
        for (placement, closes) in [(Placement.none, true), (.onContent, false), (.deep, false), (.onPresenter, true),
                                    (.outerFalseInnerTrue, true), (.firstFalseThenTrue, true), (.firstTrueThenFalse, false)] {
            for how in ["Escape", "close button"] {
                let p = try openSheet(placement)
                if how == "Escape" { pressEscape() } else { SendMessageW(roots()[0], UINT(WM_CLOSE), 0, 0); pump() }
                let closed = roots().isEmpty
                if closed != closes { wrong.append("\(placement), \(how): \(closed ? "closed" : "stayed open")") }
                if closed != !p.isOpen.wrappedValue { wrong.append("\(placement), \(how): isPresented \(p.isOpen.wrappedValue)") }
                if p.log.contains("dismissed") != closed { wrong.append("\(placement), \(how): \(p.log)") }
                tearDown()
            }
        }
        XCTAssertEqual(wrong, [], wrong.joined(separator: "\n"))
    }

    /// The app still closes it: isPresented, dismiss().
    func testTheAppStillClosesIt() throws {
        var p = try openSheet(.onContent)
        p.isOpen.wrappedValue = false
        pump()
        XCTAssertEqual(roots().count, 0, "isPresented = false didn't close it")
        XCTAssertEqual(p.log, ["dismissed"])
        tearDown()

        p = try openSheet(.onContent)
        try XCTUnwrap(p.dismiss).callAsFunction()
        pump()
        XCTAssertEqual(roots().count, 0, "dismiss() didn't close it")
        XCTAssertEqual(p.isOpen.wrappedValue, false)
    }

    /// Escape runs a .cancelAction button.
    func testEscapeRunsTheCancelActionButton() throws {
        let p = try openSheet(.cancelButton)
        pressEscape()
        XCTAssertEqual(p.log, ["cancel"])
        XCTAssertEqual(roots().count, 1)
    }

    /// With a dismissal confirmation too: Escape does nothing, no question.
    func testNoConfirmationIsAsked() throws {
        let p = try openSheet(.withConfirmation)
        pressEscape()
        XCTAssertEqual(roots().count, 1, "it closed")
        XCTAssertEqual(p.asking?.wrappedValue, false, "it asked")
    }

    /// Turned off while the sheet is open, from the content's own state:
    /// Escape closes it then. (Only the value changes, so the content's
    /// windows could be updated in place; they mustn't keep the old mark.)
    func testItChangesWhileOpen() throws {
        let p = try openSheet(.fromState)
        pressEscape()
        XCTAssertEqual(roots().count, 1, "closed while disabled")
        p.flag?.wrappedValue = false
        pump()
        pressEscape()
        XCTAssertEqual(roots().count, 0, "didn't close once enabled")
        XCTAssertEqual(p.log, ["dismissed"])
    }

    /// In an inner sheet it's about that sheet only.
    func testAnInnerSheet() throws {
        // In the inner one: Escape there leaves it; the outer one still
        // closes.
        _ = try show(Nested(disabledIn: .inner))
        XCTAssertEqual(roots().count, 2)
        let inner = try XCTUnwrap(sheet(showing: "inner"))
        let outer = try XCTUnwrap(sheet(showing: "outer"))
        PostMessageW(descendants(of: inner).last ?? inner, UINT(WM_KEYDOWN), WPARAM(VK_ESCAPE), 1)
        pump()
        XCTAssertTrue(IsWindow(inner), "the inner sheet closed")
        SendMessageW(outer, UINT(WM_CLOSE), 0, 0)
        pump()
        XCTAssertFalse(IsWindow(outer), "the outer sheet stayed")
        tearDown()

        // In the outer one: the inner one closes.
        _ = try show(Nested(disabledIn: .outer))
        let inner2 = try XCTUnwrap(sheet(showing: "inner"))
        PostMessageW(descendants(of: inner2).last ?? inner2, UINT(WM_KEYDOWN), WPARAM(VK_ESCAPE), 1)
        pump()
        XCTAssertFalse(IsWindow(inner2), "the inner sheet stayed")
        let outer2 = try XCTUnwrap(sheet(showing: "outer"))
        SendMessageW(outer2, UINT(WM_CLOSE), 0, 0)
        pump()
        XCTAssertTrue(IsWindow(outer2), "the outer sheet closed")
    }

    /// A popover: neither Escape nor a click outside closes it; without the
    /// modifier both do.
    func testAPopover() throws {
        var wrong: [String] = []
        for disabled in [false, true] {
            for how in ["Escape", "click outside"] {
                let open = BoolBox()
                _ = try show(PopoverPresenter(open: open, disabled: disabled))
                let popover = try XCTUnwrap(roots().first, "\(disabled), \(how): not open")
                if how == "Escape" {
                    PostMessageW(descendants(of: popover).last ?? popover, UINT(WM_KEYDOWN), WPARAM(VK_ESCAPE), 1)
                } else {
                    SendMessageW(popover, UINT(WM_ACTIVATE), WPARAM(WA_INACTIVE), 0)
                }
                pump()
                if IsWindow(popover) != disabled { wrong.append("\(disabled), \(how): open \(IsWindow(popover))") }
                if open.value != disabled { wrong.append("\(disabled), \(how): isPresented \(open.value)") }
                tearDown()
            }
        }
        XCTAssertEqual(wrong, [], wrong.joined(separator: "\n"))
    }

    /// A full-screen cover doesn't close on a close request either, and
    /// still closes from the app. (Run first, or alone, it's also the cover
    /// opened before any stack has registered its window class.)
    func testAFullScreenCover() throws {
        let p = Probe()
        _ = try show(CoverPresenter(probe: p))
        let cover = try XCTUnwrap(roots().first)
        SendMessageW(cover, UINT(WM_CLOSE), 0, 0)
        pump()
        XCTAssertTrue(IsWindow(cover), "it closed")
        XCTAssertEqual(p.isOpen.wrappedValue, true)
        p.isOpen.wrappedValue = false
        pump()
        XCTAssertFalse(IsWindow(cover), "isPresented = false didn't close it")
    }

    /// Views under it still join the stack: the same spacing between each.
    func testTheLayoutStays() throws {
        let root = try show(VStack(spacing: 20) {
            Text("a")
            Group { Text("b"); Text("c") }.interactiveDismissDisabled()
        })
        SetWindowPos(root, nil, 0, 0, 300, 300, UINT(SWP_NOZORDER))
        pump()
        var frames: [String: RECT] = [:]
        for w in descendants(of: root) where ["a", "b", "c"].contains(windowText(of: w)) {
            var r = RECT(); GetWindowRect(w, &r); frames[windowText(of: w)] = r
        }
        let a = try XCTUnwrap(frames["a"]), b = try XCTUnwrap(frames["b"]), c = try XCTUnwrap(frames["c"])
        XCTAssertEqual(b.top - a.bottom, c.top - b.bottom, "b and c aren't the stack's own children")
    }

    private func sheet(showing text: String) -> HWND? {
        roots().first { descendants(of: $0).contains { windowText(of: $0) == text } }
    }
}

// MARK: - Fixtures

private final class BoolBox {
    var value = true
    var binding: Binding<Bool> { Binding(get: { self.value }, set: { self.value = $0 }) }
}

private struct Presenter: View {
    let probe: Probe
    let placement: Placement
    @State var isOpen = true
    var body: some View {
        let _ = { probe.isOpen = $isOpen }()
        let presenter = Text("presenter").sheet(isPresented: $isOpen, onDismiss: { probe.log.append("dismissed") }) {
            Content(probe: probe, placement: placement)
        }
        if placement == .onPresenter { presenter.interactiveDismissDisabled() } else { presenter }
    }
}

private struct Content: View {
    let probe: Probe
    let placement: Placement
    @State var flag = true
    @State var asking = false
    @Environment(\.dismiss) var dismiss
    var body: some View {
        let _ = { probe.flag = $flag; probe.asking = $asking; probe.dismiss = dismiss }()
        switch placement {
        case .none, .onPresenter:
            Text("sheet")
        case .onContent:
            VStack { Text("sheet") }.interactiveDismissDisabled()
        case .deep:
            VStack { Text("sheet"); HStack { Text("deep").interactiveDismissDisabled() } }
        case .outerFalseInnerTrue:
            VStack { Text("sheet").interactiveDismissDisabled() }.interactiveDismissDisabled(false)
        case .firstFalseThenTrue:
            VStack { Text("one").interactiveDismissDisabled(false); Text("two").interactiveDismissDisabled() }
        case .firstTrueThenFalse:
            VStack { Text("one").interactiveDismissDisabled(); Text("two").interactiveDismissDisabled(false) }
        case .fromState:
            VStack { Text("sheet \(flag)") }.interactiveDismissDisabled(flag)
        case .withConfirmation:
            VStack { Text("sheet") }
                .dismissalConfirmationDialog("Discard?", shouldPresent: $asking, actions: [AlertButton("Discard") {}])
                .interactiveDismissDisabled()
        case .cancelButton:
            VStack {
                Button("Cancel") { probe.log.append("cancel") }.keyboardShortcut(.cancelAction)
            }.interactiveDismissDisabled()
        }
    }
}

private enum Where { case inner, outer }

private struct Nested: View {
    let disabledIn: Where
    var body: some View {
        Text("presenter").sheet(isPresented: .constant(true)) {
            let outer = VStack {
                Text("outer").sheet(isPresented: .constant(true)) {
                    if disabledIn == .inner { Text("inner").interactiveDismissDisabled() } else { Text("inner") }
                }
            }
            if disabledIn == .outer { outer.interactiveDismissDisabled() } else { outer }
        }
    }
}

private struct PopoverPresenter: View {
    let open: BoolBox
    let disabled: Bool
    var body: some View {
        Text("anchor").popover(isPresented: open.binding) {
            VStack { Text("in popover") }.interactiveDismissDisabled(disabled)
        }
    }
}

private struct CoverPresenter: View {
    let probe: Probe
    @State var isOpen = true
    var body: some View {
        let _ = { probe.isOpen = $isOpen }()
        Text("anchor").fullScreenCover(isPresented: $isOpen) {
            VStack { Text("cover") }.interactiveDismissDisabled()
        }
    }
}
