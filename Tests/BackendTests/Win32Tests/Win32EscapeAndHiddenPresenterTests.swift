import XCTest
import Foundation
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// Escape in an open sheet, and presentations whose presenting view is
// hidden (an unselected tab, a covered navigation page), as measured in
// SwiftUI on macOS 27.3.1:
// - Escape closes a sheet (isPresented false, onDismiss runs), unless a
//   .cancelAction button or an .onExitCommand in it takes the key instead.
// - A sheet closes before its content disappears: onDismiss, then the
//   content's onDisappear.
// - A sheet asked for by a hidden view waits until it's shown. Hiding the
//   view closes its sheet: onDismiss runs, isPresented stays true, and the
//   sheet opens again, with new state, when the view is shown.
// - A popover or confirmation dialog asked for by a hidden view waits too.
//   Hiding the view closes it and sets isPresented to false: it doesn't come
//   back.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIEscapeHiddenTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, escapeTestProc, 94, 0)
    }
    var env = getCurrentEnvironment()
    env.windowID = Int(bitPattern: testWindow)
    setCurrentEnvironment(env)
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let escapeTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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
    var path: Binding<NavigationPath>!
    var count: Binding<Int>?
}

final class Win32EscapeAndHiddenPresenterTests: XCTestCase {
    override func tearDown() {
        win32DialogTestHook = nil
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

    // MARK: Escape

    func testEscapeClosesASheet() throws {
        for content in [SheetContent.text, .field] {
            let p = Probe()
            _ = try show(SheetPresenter(probe: p, content: content, startsOpen: true))
            XCTAssertEqual(roots().count, 1, "\(content): not open")
            pressEscape()
            XCTAssertEqual(roots().count, 0, "\(content): Escape didn't close the sheet")
            XCTAssertEqual(p.isOpen.wrappedValue, false, "\(content)")
            XCTAssertEqual(p.log.filter { $0 == "dismissed" }.count, 1, "\(content): \(p.log)")
            tearDown()
        }
    }

    func testEscapeRunsTheCancelActionButtonOnly() throws {
        let p = Probe()
        _ = try show(SheetPresenter(probe: p, content: .cancelButton, startsOpen: true))
        pressEscape()
        XCTAssertEqual(p.log, ["cancel"])
        XCTAssertEqual(roots().count, 1, "the sheet closed")
        XCTAssertEqual(p.isOpen.wrappedValue, true)
    }

    func testEscapeRunsOnExitCommandInstead() throws {
        let p = Probe()
        _ = try show(SheetPresenter(probe: p, content: .exitCommand, startsOpen: true))
        pressEscape()
        XCTAssertEqual(p.log, ["exit command"])
        XCTAssertEqual(roots().count, 1, "the sheet closed")
        XCTAssertEqual(p.isOpen.wrappedValue, true)
    }

    /// onDismiss runs before the content's onDisappear.
    func testOnDismissRunsBeforeTheContentDisappears() throws {
        for how in ["binding", "Escape"] {
            let p = Probe()
            _ = try show(SheetPresenter(probe: p, content: .text, startsOpen: true))
            p.log = []
            if how == "binding" { p.isOpen.wrappedValue = false; pump() } else { pressEscape() }
            XCTAssertEqual(p.log, ["dismissed", "disappear"], how)
            tearDown()
        }
    }

    // MARK: Hidden tab

    func testSheetInAHiddenTabWaitsForIt() throws {
        let p = Probe()
        let root = try show(TabsPresenter(probe: p, kind: .sheet, startsOpen: true))
        XCTAssertEqual(roots().count, 0, "a hidden tab's sheet opened")
        XCTAssertEqual(p.isOpen.wrappedValue, true)
        XCTAssertFalse(p.log.contains("dismissed"), "\(p.log)")

        try selectTab("Two", in: root)
        XCTAssertEqual(roots().count, 1, "it didn't open when the tab was shown")
        p.count?.wrappedValue = 3
        pump()
        XCTAssertTrue(presented().contains("count 3"), "\(presented())")

        p.log = []
        try selectTab("One", in: root)
        XCTAssertEqual(roots().count, 0, "leaving the tab didn't close it")
        XCTAssertEqual(p.isOpen.wrappedValue, true, "isPresented should stay true")
        XCTAssertEqual(p.log.filter { $0 == "dismissed" }.count, 1, "\(p.log)")

        try selectTab("Two", in: root)
        XCTAssertEqual(roots().count, 1, "it didn't open again")
        XCTAssertTrue(presented().contains("count 0"), "not new state: \(presented())")
    }

    func testPopoverAndDialogInAHiddenTabWaitForIt() throws {
        for kind in [Kind.popover, .dialog] {
            var dialogs = 0
            win32DialogTestHook = { _ in dialogs += 1; return nil }
            let p = Probe()
            let root = try show(TabsPresenter(probe: p, kind: kind, startsOpen: true))
            XCTAssertEqual(roots().count + dialogs, 0, "\(kind): a hidden tab's \(kind) opened")
            XCTAssertEqual(p.isOpen.wrappedValue, true, "\(kind)")
            try selectTab("Two", in: root)
            XCTAssertEqual(roots().count + dialogs, 1, "\(kind): it didn't open when the tab was shown")
            if kind == .popover {
                try selectTab("One", in: root)
                XCTAssertEqual(roots().count, 0, "leaving the tab didn't close the popover")
                XCTAssertEqual(p.isOpen.wrappedValue, false, "isPresented should be false")
                try selectTab("Two", in: root)
                XCTAssertEqual(roots().count, 0, "the popover came back")
            }
            tearDown()
        }
    }

    // MARK: Covered navigation page

    func testPushingAPageClosesTheSheetAndPoppingOpensItAgain() throws {
        let p = Probe()
        _ = try show(NavigationPresenter(probe: p, kind: .sheet, startsOpen: true))
        XCTAssertEqual(roots().count, 1, "not open")
        p.count?.wrappedValue = 3
        pump()
        p.log = []
        p.path.wrappedValue.append(1)
        pump()
        XCTAssertEqual(roots().count, 0, "pushing a page didn't close the sheet")
        XCTAssertEqual(p.isOpen.wrappedValue, true, "isPresented should stay true")
        XCTAssertEqual(p.log.filter { $0 == "dismissed" }.count, 1, "\(p.log)")
        p.path.wrappedValue = NavigationPath()
        pump()
        XCTAssertEqual(roots().count, 1, "popping didn't open it again")
        XCTAssertTrue(presented().contains("count 0"), "not new state: \(presented())")
    }

    func testASheetAskedForUnderAPageWaitsForThePop() throws {
        let p = Probe()
        _ = try show(NavigationPresenter(probe: p, kind: .sheet, startsOpen: false))
        p.path.wrappedValue.append(1)
        pump()
        p.isOpen.wrappedValue = true
        pump()
        XCTAssertEqual(roots().count, 0, "it opened over the pushed page")
        p.path.wrappedValue = NavigationPath()
        pump()
        XCTAssertEqual(roots().count, 1, "it didn't open on the pop")
    }

    func testPushingAPageClosesAPopoverForGood() throws {
        let p = Probe()
        _ = try show(NavigationPresenter(probe: p, kind: .popover, startsOpen: true))
        XCTAssertEqual(roots().count, 1, "not open")
        p.path.wrappedValue.append(1)
        pump()
        XCTAssertEqual(roots().count, 0, "pushing a page didn't close the popover")
        XCTAssertEqual(p.isOpen.wrappedValue, false)
        p.path.wrappedValue = NavigationPath()
        pump()
        XCTAssertEqual(roots().count, 0, "the popover came back")
    }

    func testAPopoverOrDialogAskedForUnderAPageWaitsForThePop() throws {
        for kind in [Kind.popover, .dialog] {
            var dialogs = 0
            win32DialogTestHook = { _ in dialogs += 1; return nil }
            let p = Probe()
            _ = try show(NavigationPresenter(probe: p, kind: kind, startsOpen: false))
            p.path.wrappedValue.append(1)
            pump()
            p.isOpen.wrappedValue = true
            pump()
            XCTAssertEqual(roots().count + dialogs, 0, "\(kind): it opened over the pushed page")
            p.path.wrappedValue = NavigationPath()
            pump()
            XCTAssertEqual(roots().count + dialogs, 1, "\(kind): it didn't open on the pop")
            tearDown()
        }
    }

    /// A page in the middle of a replayed path is covered from the start:
    /// rebuilds don't open and close its sheet, and popping to it opens it.
    func testAMiddlePagesSheetWaitsAcrossRebuilds() throws {
        let p = Probe()
        _ = try show(MiddlePagePresenter(probe: p))
        p.path.wrappedValue.append(1)
        p.path.wrappedValue.append(2)
        pump()
        p.log = []
        for n in 1...2 {
            p.count?.wrappedValue = n
            pump()
        }
        XCTAssertEqual(roots().count, 0, "page 1's sheet is open under page 2")
        XCTAssertEqual(p.log.filter { $0 == "dismissed" }, [], "rebuilds opened and closed it")
        XCTAssertEqual(p.isOpen.wrappedValue, true)
        p.path.wrappedValue.removeLast()
        pump()
        XCTAssertEqual(roots().count, 1, "popping to page 1 didn't open it")
        XCTAssertEqual(p.log.filter { $0 == "dismissed" }, [])
    }

    /// A path value with no destination isn't pushed, so it doesn't cover
    /// the page below: with path [1, "unregistered"], page 1 is on top and
    /// its sheet opens, and stays open across rebuilds.
    func testAnUnresolvedPathValueDoesNotCoverThePageBelow() throws {
        let p = Probe()
        _ = try show(MiddlePagePresenter(probe: p))
        p.path.wrappedValue.append(1)
        p.path.wrappedValue.append("unregistered")
        pump()
        XCTAssertEqual(roots().count, 1, "page 1's sheet didn't open")
        p.log = []
        for n in 1...2 {
            p.count?.wrappedValue = n
            pump()
        }
        XCTAssertEqual(roots().count, 1, "page 1's sheet closed on a rebuild")
        XCTAssertEqual(p.log.filter { $0 == "dismissed" }, [], "rebuilds opened and closed it")
    }

    /// The same for the root when no value in the path has a destination.
    func testAPathWithNoDestinationLeavesTheRootUncovered() throws {
        let p = Probe()
        _ = try show(RootSheetUnderPath(probe: p))
        p.path.wrappedValue.append("unregistered")
        pump()
        XCTAssertEqual(roots().count, 1, "the root's sheet didn't open")
        p.log = []
        p.count?.wrappedValue = 1
        pump()
        XCTAssertEqual(roots().count, 1, "the root's sheet closed on a rebuild")
        XCTAssertEqual(p.log.filter { $0 == "dismissed" }, [])
    }

    /// Escape in a popover opened from a sheet closes the popover only.
    func testEscapeInAPopoverInASheetClosesThePopoverOnly() throws {
        let p = Probe()
        _ = try show(SheetPresenter(probe: p, content: .popover, startsOpen: true))
        let popover = try XCTUnwrap(roots().first { w in descendants(of: w).contains { windowText(of: $0) == "in popover" } },
                                    "the popover isn't open")
        let target = descendants(of: popover).last ?? popover
        PostMessageW(target, UINT(WM_KEYDOWN), WPARAM(VK_ESCAPE), 1)
        pump()
        XCTAssertFalse(IsWindow(popover), "the popover stayed open")
        XCTAssertTrue(presented().contains("count 0"), "the sheet closed too: \(presented())")
        XCTAssertEqual(p.isOpen.wrappedValue, true)
        XCTAssertEqual(p.log.filter { $0 == "dismissed" }, [])
    }

    /// Escape with a picker's list open in a sheet closes the list only.
    func testEscapeWithAPickersListOpenClosesTheListOnly() throws {
        let p = Probe()
        _ = try show(SheetPresenter(probe: p, content: .picker, startsOpen: true))
        let trigger = try XCTUnwrap(roots().flatMap { descendants(of: $0) }.first { className(of: $0) == "SwiftUIDropdownTrigger" },
                                    "no picker")
        SendMessageW(trigger, UINT(WM_LBUTTONDOWN), WPARAM(MK_LBUTTON), 0)
        SendMessageW(trigger, UINT(WM_LBUTTONUP), 0, 0)
        pump()
        XCTAssertTrue(win32DropdownListIsOpen(trigger), "the list didn't open")
        PostMessageW(trigger, UINT(WM_KEYDOWN), WPARAM(VK_ESCAPE), 1)
        pump()
        XCTAssertFalse(win32DropdownListIsOpen(trigger), "the list stayed open")
        XCTAssertTrue(presented().contains("count 0"), "the sheet closed: \(presented())")
        XCTAssertEqual(p.isOpen.wrappedValue, true)
    }

    private func selectTab(_ title: String, in root: HWND, line: UInt = #line) throws {
        let button = try XCTUnwrap(descendants(of: root).first {
            className(of: $0).lowercased() == "button" && windowText(of: $0) == title
        }, "no tab \(title)", line: line)
        XCTAssertTrue(dispatchCommand(wParam: WPARAM(GetDlgCtrlID(button))), line: line)
        pump()
    }
}

// MARK: - Fixtures

private enum SheetContent { case text, field, cancelButton, exitCommand, popover, picker }
private enum Kind { case sheet, popover, dialog }

private struct SheetPresenter: View {
    let probe: Probe
    let content: SheetContent
    @State var isOpen: Bool
    init(probe: Probe, content: SheetContent, startsOpen: Bool) {
        self.probe = probe
        self.content = content
        _isOpen = State(wrappedValue: startsOpen)
    }
    var body: some View {
        let _ = { probe.isOpen = $isOpen }()
        Text("presenter").sheet(isPresented: $isOpen, onDismiss: { probe.log.append("dismissed") }) {
            Shown(probe: probe, content: content)
        }
    }
}

private struct Shown: View {
    let probe: Probe
    let content: SheetContent
    @State var count = 0
    var body: some View {
        let _ = { probe.count = $count }()
        VStack {
            Text("count \(count)")
            switch content {
            case .text: Text("sheet")
            case .field: TextField("field", text: .constant("typed"))
            case .cancelButton: Button("Cancel") { probe.log.append("cancel") }.keyboardShortcut(.cancelAction)
            case .exitCommand: Text("sheet").onExitCommand { probe.log.append("exit command") }
            case .popover: Text("anchor").popover(isPresented: .constant(true)) { Text("in popover") }
            case .picker: Picker("Pick", selection: .constant(0)) { Text("a").tag(0); Text("b").tag(1) }
            }
        }
        .onDisappear { probe.log.append("disappear") }
    }
}

/// `kind`, presented by a view in a tab.
private struct Presenting: View {
    let probe: Probe
    let kind: Kind
    let isOpen: Binding<Bool>
    var body: some View {
        switch kind {
        case .sheet:
            Text("presenter").sheet(isPresented: isOpen, onDismiss: { probe.log.append("dismissed") }) {
                Shown(probe: probe, content: .text)
            }
        case .popover:
            Text("presenter").popover(isPresented: isOpen) { Text("popover") }
        case .dialog:
            Text("presenter").confirmationDialog("Sure?", isPresented: isOpen, actions: [
                AlertButton("Yes") { probe.log.append("yes") },
            ])
        }
    }
}

private struct TabsPresenter: View {
    let probe: Probe
    let kind: Kind
    @State var isOpen: Bool
    init(probe: Probe, kind: Kind, startsOpen: Bool) {
        self.probe = probe
        self.kind = kind
        _isOpen = State(wrappedValue: startsOpen)
    }
    var body: some View {
        let _ = { probe.isOpen = $isOpen }()
        TabView {
            Tab("One") { Text("first") }
            Tab("Two") { Presenting(probe: probe, kind: kind, isOpen: $isOpen) }
        }
    }
}

private struct NavigationPresenter: View {
    let probe: Probe
    let kind: Kind
    @State var isOpen: Bool
    @State var path = NavigationPath()
    init(probe: Probe, kind: Kind, startsOpen: Bool) {
        self.probe = probe
        self.kind = kind
        _isOpen = State(wrappedValue: startsOpen)
    }
    var body: some View {
        let _ = { probe.isOpen = $isOpen; probe.path = $path }()
        NavigationStack(path: $path) {
            Presenting(probe: probe, kind: kind, isOpen: $isOpen)
                .navigationDestination(for: Int.self) { Text("page \($0)") }
        }
    }
}

/// A path's page 1 presents a sheet; page 2 goes over it.
private struct MiddlePagePresenter: View {
    let probe: Probe
    @State var isOpen = true
    @State var path = NavigationPath()
    @State var count = 0
    var body: some View {
        let _ = { probe.isOpen = $isOpen; probe.path = $path; probe.count = $count }()
        NavigationStack(path: $path) {
            Text("root \(count)")
                .navigationDestination(for: Int.self) { n in
                    if n == 1 {
                        Presenting(probe: probe, kind: .sheet, isOpen: $isOpen)
                    } else {
                        Text("page \(n) \(count)")
                    }
                }
        }
    }
}

private struct RootSheetUnderPath: View {
    let probe: Probe
    @State var isOpen = true
    @State var path = NavigationPath()
    @State var count = 0
    var body: some View {
        let _ = { probe.isOpen = $isOpen; probe.path = $path; probe.count = $count }()
        NavigationStack(path: $path) {
            Presenting(probe: probe, kind: .sheet, isOpen: $isOpen)
                .navigationDestination(for: Int.self) { Text("page \($0) \(count)") }
        }
    }
}
