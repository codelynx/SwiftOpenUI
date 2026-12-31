import XCTest
@testable import SwiftOpenUI

/// Each case as measured in SwiftUI on macOS.
final class DialogButtonsTests: XCTestCase {
    /// "Go*" is the one Return presses, "No^" the one Escape does.
    private func shown(_ names: String, confirmation: Bool = false) -> String {
        let written = names.split(separator: " ").map { name in
            AlertButton(String(name), role: name == "No" ? .cancel : name == "Del" ? .destructive : .default)
        }
        let dialog = DialogButtons(written, isConfirmationDialog: confirmation)
        return dialog.buttons.enumerated().map { index, button in
            button.label + (index == dialog.defaultIndex ? "*" : "") + (index == dialog.cancelIndex ? "^" : "")
        }.joined(separator: " ")
    }

    func testAlert() {
        XCTAssertEqual(shown(""), "OK*")
        XCTAssertEqual(shown("Go"), "Go*")
        XCTAssertEqual(shown("A B"), "A* B")
        XCTAssertEqual(shown("No"), "No^")
        XCTAssertEqual(shown("Go No"), "Go* No^")
        XCTAssertEqual(shown("No Go"), "Go* No^")
        XCTAssertEqual(shown("Del"), "Del Cancel^")
        XCTAssertEqual(shown("Del No"), "Del No^")
        XCTAssertEqual(shown("Del Go"), "Del Go Cancel^")
        XCTAssertEqual(shown("Go Del"), "Go* Del Cancel^")
    }

    func testConfirmationDialog() {
        XCTAssertEqual(shown("", confirmation: true), "OK*")
        XCTAssertEqual(shown("Go", confirmation: true), "Go* Cancel^")
        XCTAssertEqual(shown("A B", confirmation: true), "A* B Cancel^")
        XCTAssertEqual(shown("Del", confirmation: true), "Del Cancel^")
        XCTAssertEqual(shown("A B No", confirmation: true), "A* B No^")
    }

    func testButtonsKeepTheirActions() {
        var ran: [String] = []
        let dialog = DialogButtons([AlertButton("No", role: .cancel) { ran.append("no") }, AlertButton("Go") { ran.append("go") }],
                                   isConfirmationDialog: false)
        dialog.buttons.forEach { $0.action() }
        XCTAssertEqual(ran, ["go", "no"])
    }
}
