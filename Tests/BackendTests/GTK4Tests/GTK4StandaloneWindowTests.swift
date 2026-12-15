import XCTest
import SwiftOpenUI
import CGTK
@testable import BackendGTK4

final class GTK4StandaloneWindowTests: XCTestCase {

    /// `openStandaloneWindow` requires a running `GtkApplication` (it parents the
    /// new window to the process default). With no default application it must
    /// return `nil` rather than trap or create an unparented window. This holds
    /// without a display, so it is safe under the GTK4 CI's xvfb.
    func testReturnsNilWithoutRunningApplication() {
        XCTAssertNil(g_application_get_default(), "precondition: no default GApplication")
        let handle = GTK4Backend.openStandaloneWindow(
            title: "Test", width: 100, height: 100
        ) {
            Text("content")
        }
        XCTAssertNil(handle)
    }
}
