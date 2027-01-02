import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK

/// Clipboard.copy on Win32: Unicode text on the Windows clipboard.
final class Win32ClipboardTests: XCTestCase {
    func testCopiesUnicodeText() {
        XCTAssertTrue(win32CopyToClipboard("色 #50A0DC"))
        XCTAssertEqual(win32ClipboardText(), "色 #50A0DC")
        // Owned by a window of the app, not opened without one.
        XCTAssertNotNil(win32ClipboardOwner())
        XCTAssertEqual(GetClipboardOwner(), win32ClipboardOwner())
    }

    /// Another program holding the clipboard: a few short tries, then it
    /// gives up without a fuss.
    func testGivesUpQuietlyWhenTheClipboardIsHeld() {
        XCTAssertTrue(win32CopyToClipboard("before"))
        let held = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
        // Held by a window of another thread, as another program would.
        let thread = Thread {
            let holder = CreateWindowExW(0, Array("STATIC".utf16) + [0], nil, 0, 0, 0, 0, 0, nil, nil, nil, nil)
            XCTAssertTrue(OpenClipboard(holder))
            held.signal()
            done.wait()
            CloseClipboard()
            DestroyWindow(holder)
        }
        thread.start()
        held.wait()
        let start = GetTickCount()
        XCTAssertFalse(win32CopyToClipboard("after"))
        XCTAssertLessThan(GetTickCount() - start, 500, "it gives up soon")
        done.signal()
        Sleep(50)
        XCTAssertEqual(win32ClipboardText(), "before")
    }
}
