import XCTest
import WinSDK
import SwiftOpenUI
@testable import BackendWin32

/// Only the first scene's window opens at launch; `openWindow(id:)` opens the
/// others. Real windows.
final class Win32SceneLaunchTests: XCTestCase {
    private let realShell = Win32StatusItem.notifyShell

    override func setUp() {
        super.setUp()
        // A tray that takes every icon.
        Win32StatusItem.notifyShell = { _, _ in true }
    }

    override func tearDown() {
        for (_, window) in windows() { DestroyWindow(window) }
        Win32StatusItem.removeAll()
        Win32StatusItem.notifyShell = realShell
        // Closing the last window posts WM_QUIT; later tests expect none.
        var message = MSG()
        while PeekMessageW(&message, nil, 0, 0, UINT(PM_REMOVE)) {}
        super.tearDown()
    }

    private func launch(_ scene: some Scene) {
        win32RenderScenes(of: scene, hInstance: GetModuleHandleW(nil)!)
    }

    /// This test's top-level windows, by title; not a tray icon's hidden
    /// message window, which has the menu's title too.
    private func windows() -> [String: HWND] {
        var found: [String: HWND] = [:]
        let process = GetCurrentProcessId()
        var next = FindWindowExW(nil, nil, nil, nil)
        while let window = next {
            var owner: DWORD = 0
            GetWindowThreadProcessId(window, &owner)
            var title = [WCHAR](repeating: 0, count: 128)
            GetWindowTextW(window, &title, 128)
            let name = String(decodingCString: title, as: UTF16.self)
            var className = [WCHAR](repeating: 0, count: 128)
            GetClassNameW(window, &className, 128)
            let isTrayIcon = String(decodingCString: className, as: UTF16.self) == "SwiftOpenUIStatusItem"
            if owner == process, name.hasPrefix("launch-"), !isTrayIcon { found[name] = window }
            next = FindWindowExW(nil, window, nil, nil)
        }
        return found
    }

    private func window(_ name: String) -> SwiftOpenUI.Window<Text> {
        Window("launch-\(name)", id: "launch-\(name)") { Text(name) }
    }

    func testASecondWindowOpensOnlyWhenAsked() {
        launch(TupleScene(WindowGroup("launch-group") { Text("group") }, window("second")))
        XCTAssertEqual(windows().keys.sorted(), ["launch-group"])
        Win32WindowRegistry.shared.open(id: "launch-second", hInstance: GetModuleHandleW(nil)!)
        XCTAssertEqual(windows().keys.sorted(), ["launch-group", "launch-second"])
    }

    func testAWindowGroupAfterAWindowDoesNotOpen() {
        launch(TupleScene(window("first"), WindowGroup("launch-group") { Text("group") }))
        XCTAssertEqual(windows().keys.sorted(), ["launch-first"])
    }

    func testAPresentedWindowOpensInsteadOfTheFirst() {
        launch(TupleScene(
            WindowGroup("launch-group") { Text("group") }, window("shown").defaultLaunchBehavior(.presented)))
        XCTAssertEqual(windows().keys.sorted(), ["launch-shown"])
    }

    func testAWindowGroupAfterAMenuBarExtraOpens() {
        launch(TupleScene(
            MenuBarExtra("launch-menu", image: "missing") { Button("Item") {} },
            WindowGroup("launch-group") { Text("group") }))
        XCTAssertEqual(windows().keys.sorted(), ["launch-group"])
    }

    func testAWindowAfterAMenuBarExtraDoesNotOpenButTheIconKeepsTheAppRunning() {
        launch(TupleScene(
            MenuBarExtra("launch-menu", image: "missing") { Button("Item") {} }, window("after")))
        XCTAssertEqual(windows().keys.sorted(), [])
        XCTAssertFalse(win32NothingOpenedAtLaunch)
    }

    func testASuppressedWindowAloneOpensNothingAndTheAppQuits() {
        launch(window("hidden").defaultLaunchBehavior(.suppressed))
        XCTAssertEqual(windows().keys.sorted(), [])
        XCTAssertTrue(win32NothingOpenedAtLaunch)
        // It can still be opened.
        Win32WindowRegistry.shared.open(id: "launch-hidden", hInstance: GetModuleHandleW(nil)!)
        XCTAssertEqual(windows().keys.sorted(), ["launch-hidden"])
        XCTAssertFalse(win32NothingOpenedAtLaunch)
    }

    func testWithoutATrayTheMenuBarExtraFallbackWindowKeepsTheAppRunning() {
        Win32StatusItem.notifyShell = { _, _ in false }
        launch(TupleScene(
            MenuBarExtra("launch-menu", image: "missing") { Button("Item") {} }, window("after")))
        XCTAssertEqual(windows().keys.sorted(), ["launch-menu"], "the fallback window, not the Window")
        XCTAssertFalse(win32NothingOpenedAtLaunch)
    }
}
