import XCTest
import SwiftOpenUI

final class MenuBarExtraLabelTests: XCTestCase {
    func testAnImageLabelIsTheIcon() {
        let extra = MenuBarExtra { Text("content") } label: { Image(systemName: "star") }

        XCTAssertEqual(extra.systemImage, "star")
        XCTAssertEqual(extra.image, "")
    }

    func testALabelGivesTheTitleAndTheIcon() {
        let extra = MenuBarExtra { Text("content") } label: { Label("Tray", systemImage: "star") }
            .menuBarExtraStyle(.window)

        XCTAssertEqual(extra.title, "Tray")
        XCTAssertEqual(extra.systemImage, "star")
        XCTAssertTrue(extra.isWindowStyle)
    }
}
