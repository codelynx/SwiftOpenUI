import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

// #276: when a `.focused` field's blur means it lost focus. The DOM isn't
// available on macOS; the focus and blur events are checked in Chrome.

final class WebFocusStateTests: XCTestCase {
    /// Focus moved elsewhere (a click, Tab): the field lost it.
    func testBlurOfAConnectedFieldLosesFocus() {
        XCTAssertTrue(webBlurLosesFocus(fieldConnected: true, fieldFocused: false, otherElementFocused: true))
        XCTAssertTrue(webBlurLosesFocus(fieldConnected: true, fieldFocused: false, otherElementFocused: false))
    }

    /// A field focused again before the check keeps its focus.
    func testRefocusedFieldKeepsFocus() {
        XCTAssertFalse(webBlurLosesFocus(fieldConnected: true, fieldFocused: true, otherElementFocused: false))
    }

    /// A rebuild removed the field and focused its replacement.
    func testRemovedFieldWhoseFocusWasRestoredKeepsFocus() {
        XCTAssertFalse(webBlurLosesFocus(fieldConnected: false, fieldFocused: false, otherElementFocused: true))
    }

    /// The field was removed and nothing has focus.
    func testRemovedFieldWithNothingFocusedLosesFocus() {
        XCTAssertTrue(webBlurLosesFocus(fieldConnected: false, fieldFocused: false, otherElementFocused: false))
    }
}
