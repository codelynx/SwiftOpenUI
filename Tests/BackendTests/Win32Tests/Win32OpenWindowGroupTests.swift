import XCTest
import WinSDK
import SwiftOpenUI
@testable import BackendWin32

/// `openWindow(id:)` on a `WindowGroup` opens a new window each time, with its
/// own state, as in SwiftUI. Real windows.
final class Win32OpenWindowGroupTests: XCTestCase {
    private let realShell = Win32StatusItem.notifyShell
    private let hInstance = GetModuleHandleW(nil)!
    private var savedEnvironment = getCurrentEnvironment()

    override func setUp() {
        super.setUp()
        savedEnvironment = getCurrentEnvironment()
        // As run() does, so a button can open windows.
        var env = savedEnvironment
        env.openWindow = OpenWindowAction { [hInstance] id in
            Win32WindowRegistry.shared.open(id: id, hInstance: hInstance)
        }
        setCurrentEnvironment(env)
        Win32StatusItem.removeAll()
        _ = tookQuitMessage()
        Seen.environments = []
    }

    override func tearDown() {
        allWindows().forEach { DestroyWindow($0) }
        Win32StatusItem.removeAll()
        Win32StatusItem.notifyShell = realShell
        _ = tookQuitMessage()
        setCurrentEnvironment(savedEnvironment)
        super.tearDown()
    }

    /// Whether the app was told to quit. Windows gives that message out only
    /// when nothing else is queued, so this empties the queue.
    private func tookQuitMessage() -> Bool {
        var message = MSG()
        var quit = false
        while PeekMessageW(&message, nil, 0, 0, UINT(PM_REMOVE)) {
            if message.message == UINT(WM_QUIT) { quit = true; continue }
            TranslateMessage(&message)
            DispatchMessageW(&message)
        }
        return quit
    }

    private func launch(_ scene: some Scene) {
        win32RenderScenes(of: scene, hInstance: hInstance)
    }

    private func open(_ id: String) {
        Win32WindowRegistry.shared.open(id: id, hInstance: hInstance)
    }

    /// This test's top-level windows titled `title`, oldest first.
    private func windows(_ title: String) -> [HWND] {
        allWindows().filter { text(of: $0) == title }.reversed()
    }

    private func allWindows() -> [HWND] {
        var found: [HWND] = []
        let process = GetCurrentProcessId()
        var next = FindWindowExW(nil, nil, nil, nil)
        while let window = next {
            var owner: DWORD = 0
            GetWindowThreadProcessId(window, &owner)
            if owner == process, text(of: window).hasPrefix("group-"), className(of: window) != "SwiftOpenUIStatusItem" {
                found.append(window)
            }
            next = FindWindowExW(nil, window, nil, nil)
        }
        return found
    }

    private func close(_ window: HWND) {
        SendMessageW(window, UINT(WM_CLOSE), 0, 0)
        XCTAssertFalse(IsWindow(window))
    }

    private var counter: some Scene {
        WindowGroup("group-counter", id: "group-counter") { Counter() }
    }

    func testEachOpenGivesANewWindow() {
        launch(counter)
        XCTAssertEqual(windows("group-counter").count, 1, "the first scene opens at launch")
        open("group-counter")
        open("group-counter")
        XCTAssertEqual(windows("group-counter").count, 3)
    }

    func testAButtonInOneWindowChangesOnlyThatWindowsState() throws {
        launch(counter)
        open("group-counter")
        let (first, second) = try XCTUnwrap(pair(windows("group-counter")))
        try click("Count 0", in: second)
        try click("Count 1", in: second)
        XCTAssertEqual(buttonTitles(in: first), ["Count 0"])
        XCTAssertEqual(buttonTitles(in: second), ["Count 2"])
        // One opened after that starts anew.
        open("group-counter")
        let third = try XCTUnwrap(windows("group-counter").last)
        XCTAssertEqual(buttonTitles(in: third), ["Count 0"])
    }

    func testClosingOneOfTwoDoesNotQuitAndClosingTheLastDoes() throws {
        launch(counter)
        open("group-counter")
        let (first, second) = try XCTUnwrap(pair(windows("group-counter")))
        close(first)
        XCTAssertFalse(tookQuitMessage(), "the other window is still open")
        XCTAssertTrue(Win32WindowRegistry.shared.hasMainWindow)
        close(second)
        XCTAssertTrue(tookQuitMessage(), "that was the last window")
        XCTAssertFalse(Win32WindowRegistry.shared.hasMainWindow)
    }

    func testAGroupWithAnIDAfterAMenuBarExtraOpensOnlyWhenAsked() throws {
        Win32StatusItem.notifyShell = { _, _ in true }
        launch(TupleScene(MenuBarExtra("group-menu", image: "missing") { Button("Item") {} }, counter))
        XCTAssertEqual(windows("group-counter").count, 0, "only the icon")
        XCTAssertFalse(win32NothingOpenedAtLaunch)
        open("group-counter")
        XCTAssertEqual(windows("group-counter").count, 1)
    }

    func testWithATrayIconCloseAllAndOpenAgain() throws {
        Win32StatusItem.notifyShell = { _, _ in true }
        launch(TupleScene(MenuBarExtra("group-menu", image: "missing") { Button("Item") {} }, counter))
        open("group-counter")
        open("group-counter")
        windows("group-counter").forEach(close)
        XCTAssertFalse(tookQuitMessage(), "the tray icon keeps the app running")
        open("group-counter")
        let window = try XCTUnwrap(windows("group-counter").first)
        XCTAssertEqual(buttonTitles(in: window), ["Count 0"])
    }

    /// A window opened from a button doesn't take that button's environment.
    func testAWindowOpenedFromAButtonHasTheAppsEnvironment() throws {
        launch(TupleScene(
            WindowGroup("group-opener") {
                Button("Open") { openWindowFromEnvironment("group-probe") }.tint(.red)
            },
            WindowGroup("group-probe", id: "group-probe") { EnvironmentProbe() }))
        try click("Open", in: XCTUnwrap(windows("group-opener").first))
        XCTAssertEqual(windows("group-probe").count, 1)
        XCTAssertFalse(Seen.environments.isEmpty)
        XCTAssertTrue(Seen.environments.allSatisfy { $0.tint == nil }, "it has the button's tint")
        // As a disabled view's action would: not disabled in the new window.
        Seen.environments = []
        var env = getCurrentEnvironment()
        env.isEnabled = false
        env.tint = .red
        setCurrentEnvironment(env)
        env.openWindow(id: "group-probe")
        XCTAssertEqual(windows("group-probe").count, 2)
        XCTAssertFalse(Seen.environments.isEmpty)
        XCTAssertTrue(Seen.environments.allSatisfy { $0.isEnabled && $0.tint == nil }, "it has the opener's environment")
    }

    /// The same for a Window scene.
    func testAWindowSceneOpenedFromADisabledViewIsNotDisabled() throws {
        launch(TupleScene(
            WindowGroup("group-opener") { Text("opener") },
            Window("group-probe-window", id: "group-probe-window") { EnvironmentProbe() }))
        var env = getCurrentEnvironment()
        env.isEnabled = false
        setCurrentEnvironment(env)
        env.openWindow(id: "group-probe-window")
        XCTAssertEqual(windows("group-probe-window").count, 1)
        XCTAssertFalse(Seen.environments.isEmpty)
        XCTAssertTrue(Seen.environments.allSatisfy(\.isEnabled), "it has the opener's environment")
    }

    private func pair(_ windows: [HWND]) -> (HWND, HWND)? {
        windows.count == 2 ? (windows[0], windows[1]) : nil
    }

    private func buttons(in window: HWND) -> [HWND] {
        descendants(of: window).filter { winButtonLabelText($0) != nil || className(of: $0) == "Button" }
    }

    private func buttonTitles(in window: HWND) -> [String] {
        buttons(in: window).map { winButtonLabelText($0) ?? text(of: $0) }
    }

    private func click(_ title: String, in window: HWND) throws {
        let button = try XCTUnwrap(buttons(in: window).first { (winButtonLabelText($0) ?? text(of: $0)) == title },
                                   "no button \(title): \(buttonTitles(in: window))")
        SendMessageW(button, UINT(WM_LBUTTONDOWN), WPARAM(MK_LBUTTON), 0x0002_0002)
        SendMessageW(button, UINT(WM_LBUTTONUP), 0, 0x0002_0002)
        _ = tookQuitMessage()
    }
}

private func openWindowFromEnvironment(_ id: String) {
    getCurrentEnvironment().openWindow(id: id)
}

private struct Counter: View {
    @State var count = 0
    var body: some View {
        Button("Count \(count)") { count += 1 }
    }
}

private enum Seen {
    static var environments: [(isEnabled: Bool, tint: Color?)] = []
}

private struct EnvironmentProbe: View {
    @Environment(\.isEnabled) var isEnabled
    @Environment(\.tint) var tint
    var body: some View {
        let _ = { Seen.environments.append((isEnabled, tint)) }()
        Text("probe")
    }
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

private func text(of hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 256)
    GetWindowTextW(hwnd, &buffer, Int32(buffer.count))
    return String(decodingCString: buffer, as: UTF16.self)
}

private func className(of hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 128)
    GetClassNameW(hwnd, &buffer, Int32(buffer.count))
    return String(decodingCString: buffer, as: UTF16.self)
}
