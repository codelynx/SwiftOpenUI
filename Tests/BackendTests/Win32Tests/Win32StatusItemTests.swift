import XCTest
import WinSDK
import SwiftOpenUI
@testable import BackendWin32

final class Win32StatusItemTests: XCTestCase {
    private var shell: [Int32] = []
    private let realShell = Win32StatusItem.notifyShell

    override func setUp() {
        super.setUp()
        useShell(accepts: true)
    }

    override func tearDown() {
        Win32StatusItem.removeAll()
        Win32StatusItem.notifyShell = realShell
        super.tearDown()
    }

    /// A tray that takes every icon, or none.
    private func useShell(accepts: Bool) {
        Win32StatusItem.notifyShell = { [unowned self] message, _ in
            shell.append(message)
            return accepts
        }
    }

    private func itemWindow(_ title: String) -> HWND? {
        "SwiftOpenUIStatusItem".withCString(encodedAs: UTF16.self) { className in
            title.withCString(encodedAs: UTF16.self) { FindWindowW(className, $0) }
        }
    }

    private func click(_ title: String) {
        SendMessageW(itemWindow(title), UINT(WM_APP) + 3, 0, LPARAM(WM_LBUTTONUP))
    }

    private func tellTaskbarWasCreated(_ title: String) {
        let message = "TaskbarCreated".withCString(encodedAs: UTF16.self) { RegisterWindowMessageW($0) }
        SendMessageW(itemWindow(title), message, 0, 0)
    }

    /// Whether the app was told to quit. Windows gives that message out only
    /// when nothing else is queued, so this empties the queue.
    private func tookQuitMessage() -> Bool {
        var message = MSG()
        while PeekMessageW(&message, nil, 0, 0, UINT(PM_REMOVE)) {
            if message.message == UINT(WM_QUIT) { return true }
            TranslateMessage(&message)
            DispatchMessageW(&message)
        }
        return false
    }

    func testWindowStyleTogglesAndKeepsTheWindow() throws {
        let extra = MenuBarExtra("Status item test", image: "missing") { Text("Hello") }
            .menuBarExtraStyle(.window)
        extra.win32Render(hInstance: GetModuleHandleW(nil)!, opensAtLaunch: true)
        let registry = Win32WindowRegistry.shared
        XCTAssertEqual(shell, [Int32(NIM_ADD)])
        XCTAssertNil(registry.liveWindow(id: extra.window(scenePath: "0").id))
        XCTAssertFalse(registry.hasNoLiveWindows)

        click(extra.title)
        let window = try XCTUnwrap(registry.liveWindow(id: extra.window(scenePath: "0").id))
        defer { DestroyWindow(window) }
        XCTAssertTrue(IsWindowVisible(window))

        SendMessageW(window, UINT(WM_CLOSE), 0, 0)
        XCTAssertTrue(IsWindow(window))
        XCTAssertFalse(IsWindowVisible(window))

        click(extra.title)
        XCTAssertTrue(IsWindowVisible(window))
        click(extra.title)
        XCTAssertFalse(IsWindowVisible(window))
    }

    func testWithoutATrayIconTheMenuStyleShowsAWindowAndClosingItQuits() throws {
        useShell(accepts: false)
        let extra = MenuBarExtra("No tray test", image: "missing") { Button("Quit") {} }
        extra.win32Render(hInstance: GetModuleHandleW(nil)!, opensAtLaunch: true)
        let registry = Win32WindowRegistry.shared
        XCTAssertFalse(registry.hasStatusItem)
        let window = try XCTUnwrap(registry.liveWindow(id: extra.window(scenePath: "0").id))
        XCTAssertTrue(IsWindowVisible(window))

        _ = tookQuitMessage()
        SendMessageW(window, UINT(WM_CLOSE), 0, 0)
        XCTAssertFalse(IsWindow(window))
        XCTAssertEqual(tookQuitMessage(), registry.hasNoLiveWindows)
    }

    func testATaskbarThatStartsLaterTakesTheIcon() throws {
        useShell(accepts: false)
        let extra = MenuBarExtra("Late tray test", image: "missing") { Text("Hello") }
            .menuBarExtraStyle(.window)
        extra.win32Render(hInstance: GetModuleHandleW(nil)!, opensAtLaunch: true)
        let registry = Win32WindowRegistry.shared
        let window = try XCTUnwrap(registry.liveWindow(id: extra.window(scenePath: "0").id))
        defer { DestroyWindow(window) }

        useShell(accepts: true)
        tellTaskbarWasCreated(extra.title)
        XCTAssertTrue(registry.hasStatusItem)
        SendMessageW(window, UINT(WM_CLOSE), 0, 0)
        XCTAssertTrue(IsWindow(window))
        XCTAssertFalse(IsWindowVisible(window))
    }

    func testSymbolIconFollowsTheTaskbar() throws {
        for (isLight, color) in [(true, UInt32(0)), (false, 0xFFFFFF)] {
            let pixels = try iconPixels("star.fill", isLight: isLight)
            XCTAssertEqual(pixels.count, 32 * 32)
            XCTAssertEqual(pixels[16 * 32 + 16], 0xFF00_0000 | color)
            XCTAssertEqual(pixels[0] >> 24, 0)
        }
        XCTAssertLessThan(try iconPixels("star", isLight: false)[16 * 32 + 16] >> 24, 128)
    }

    private func iconPixels(_ name: String, isLight: Bool) throws -> [UInt32] {
        let icon = try XCTUnwrap(win32StatusSymbolIcon(systemImage: name, size: 32, isLight: isLight))
        defer { DestroyIcon(icon) }
        var info = ICONINFO()
        XCTAssertTrue(GetIconInfo(icon, &info))
        defer {
            DeleteObject(info.hbmColor)
            DeleteObject(info.hbmMask)
        }
        var header = BITMAPINFO()
        header.bmiHeader.biSize = DWORD(MemoryLayout<BITMAPINFOHEADER>.size)
        header.bmiHeader.biWidth = 32
        header.bmiHeader.biHeight = -32
        header.bmiHeader.biPlanes = 1
        header.bmiHeader.biBitCount = 32
        header.bmiHeader.biCompression = DWORD(BI_RGB)
        var pixels = [UInt32](repeating: 0, count: 32 * 32)
        let screen = GetDC(nil)
        defer { ReleaseDC(nil, screen) }
        XCTAssertEqual(GetDIBits(screen, info.hbmColor, 0, 32, &pixels, &header, UINT(DIB_RGB_COLORS)), 32)
        return pixels
    }
}
