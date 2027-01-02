import XCTest
import WinSDK
import SwiftOpenUI
@testable import BackendWin32

/// Closing the main (WindowGroup) window quits the app only when it was the
/// last window and no tray icon is there. Real windows.
final class Win32MainWindowCloseTests: XCTestCase {
    private let realShell = Win32StatusItem.notifyShell
    private let hInstance = GetModuleHandleW(nil)!

    override func setUp() {
        super.setUp()
        Win32StatusItem.removeAll()
        _ = tookQuitMessage()
    }

    override func tearDown() {
        for window in [mainWindow(), Win32WindowRegistry.shared.liveWindow(id: "close-second")] {
            if let window { DestroyWindow(window) }
        }
        Win32StatusItem.removeAll()
        Win32StatusItem.notifyShell = realShell
        _ = tookQuitMessage()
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

    private func mainWindow() -> HWND? {
        "SwiftOpenUIMainWindow".withCString(encodedAs: UTF16.self) { className in
            "close-main".withCString(encodedAs: UTF16.self) { FindWindowW(className, $0) }
        }
    }

    private var group: some Scene { WindowGroup("close-main") { Text("main") } }

    /// The main window and, opened, a second one.
    private func launchBoth() throws -> (main: HWND, second: HWND) {
        win32RenderScenes(
            of: TupleScene(group, Window("close-second", id: "close-second") { Text("second") }),
            hInstance: hInstance)
        Win32WindowRegistry.shared.open(id: "close-second", hInstance: hInstance)
        return (try XCTUnwrap(mainWindow()), try XCTUnwrap(Win32WindowRegistry.shared.liveWindow(id: "close-second")))
    }

    private func close(_ window: HWND) {
        SendMessageW(window, UINT(WM_CLOSE), 0, 0)
        XCTAssertFalse(IsWindow(window))
    }

    func testClosingTheMainWindowWithAnotherOpenDoesNotQuit() throws {
        let (main, second) = try launchBoth()
        close(main)
        XCTAssertFalse(tookQuitMessage(), "the second window is still open")
        XCTAssertTrue(IsWindow(second))
        close(second)
        XCTAssertTrue(tookQuitMessage(), "that was the last window")
    }

    func testClosingTheOtherWindowFirstQuitsWithTheMainWindow() throws {
        let (main, second) = try launchBoth()
        close(second)
        XCTAssertFalse(tookQuitMessage())
        close(main)
        XCTAssertTrue(tookQuitMessage())
    }

    func testClosingTheMainWindowAloneQuits() throws {
        win32RenderScenes(of: group, hInstance: hInstance)
        close(try XCTUnwrap(mainWindow()))
        XCTAssertTrue(tookQuitMessage())
    }

    func testWithATrayIconClosingTheMainWindowDoesNotQuit() throws {
        Win32StatusItem.notifyShell = { _, _ in true }
        win32RenderScenes(
            of: TupleScene(group, MenuBarExtra("close-menu", image: "missing") { Button("Item") {} }),
            hInstance: hInstance)
        XCTAssertTrue(Win32WindowRegistry.shared.hasStatusItem)
        close(try XCTUnwrap(mainWindow()))
        XCTAssertFalse(tookQuitMessage())
    }
}
