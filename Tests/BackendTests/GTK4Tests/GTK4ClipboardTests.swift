import XCTest
import CGTK
@testable import SwiftOpenUI
@testable import BackendGTK4

final class GTK4ClipboardTests: XCTestCase {
    override func setUpWithError() throws {
        guard gtk_is_initialized() != 0 || gtk_init_check() != 0 else {
            throw XCTSkip("GTK could not initialize in this environment.")
        }
    }

    func testCopiedTextCanBeReadBack() throws {
        let previous = Clipboard.backendCopy
        defer { Clipboard.backendCopy = previous }
        Clipboard.backendCopy = nil
        gtkSetUpClipboard()
        XCTAssertTrue(Clipboard.isAvailable)

        Clipboard.copy("before")
        Clipboard.copy("色 #50A0DC")
        XCTAssertEqual(try clipboardText(), "色 #50A0DC")
    }

    private final class Answer {
        var arrived = false
        var text: String?
    }

    private func clipboardText() throws -> String? {
        let clipboard = gdk_display_get_clipboard(try XCTUnwrap(gdk_display_get_default()))
        let answer = Answer()
        gdk_clipboard_read_text_async(clipboard, nil, { source, result, data in
            let answer = Unmanaged<Answer>.fromOpaque(data!).takeRetainedValue()
            if let text = gdk_clipboard_read_text_finish(OpaquePointer(source), result, nil) {
                answer.text = String(cString: text)
                g_free(text)
            }
            answer.arrived = true
        }, Unmanaged.passRetained(answer).toOpaque())
        let deadline = Date(timeIntervalSinceNow: 5)
        while !answer.arrived, Date() < deadline {
            if g_main_context_iteration(nil, 0) == 0 { g_usleep(1000) }
        }
        XCTAssertTrue(answer.arrived, "The clipboard didn't answer")
        return answer.text
    }
}
