import XCTest
@testable import SwiftOpenUI

final class ClipboardTests: XCTestCase {
    func testCopyGoesToTheBackend() {
        let previous = Clipboard.backendCopy
        defer { Clipboard.backendCopy = previous }

        Clipboard.backendCopy = nil
        XCTAssertFalse(Clipboard.isAvailable)
        Clipboard.copy("nowhere")

        var copied: [String] = []
        Clipboard.backendCopy = { copied.append($0) }
        XCTAssertTrue(Clipboard.isAvailable)
        Clipboard.copy("#50A0DC")
        XCTAssertEqual(copied, ["#50A0DC"])
    }
}
