import XCTest
@testable import SwiftOpenUI

/// Tests for `ButtonRole` and the `Button(role:)` initializers.
final class ButtonRoleTests: XCTestCase {

    func testTitleInitializerStoresRole() {
        var deleted = false
        let button = Button("Delete", role: .destructive) { deleted = true }

        XCTAssertEqual(button.role, .destructive)
        XCTAssertEqual(button.label.content, "Delete")
        button.action()
        XCTAssertTrue(deleted)
    }

    func testLabelInitializerStoresRole() {
        let button = Button(role: .cancel, action: {}) {
            Text("Cancel")
        }

        XCTAssertEqual(button.role, .cancel)
        XCTAssertEqual(button.label.content, "Cancel")
    }

    func testButtonsWithoutRoleHaveNone() {
        let titled = Button("OK") {}
        let labeled = Button(action: {}) { Text("OK") }
        let explicit = Button("OK", role: nil) {}

        XCTAssertNil(titled.role)
        XCTAssertNil(labeled.role)
        XCTAssertNil(explicit.role)
    }

    func testRolesAreDistinct() {
        let roles: [ButtonRole] = [.destructive, .cancel, .confirm, .close]

        XCTAssertEqual(Set(roles).count, roles.count)
        XCTAssertEqual(ButtonRole.destructive, .destructive)
        XCTAssertNotEqual(ButtonRole.destructive, .cancel)
    }

    func testRoleSurvivesViewBuilderComposition() {
        let content = VStack {
            Button("Delete", role: .destructive) {}
            Button("Cancel", role: .cancel) {}
        }
        let roles = (content.content as? MultiChildView)?.children
            .compactMap { ($0 as? Button<Text>)?.role }

        XCTAssertEqual(roles, [.destructive, .cancel])
    }

    func testAlertButtonRoleFromButtonRole() {
        XCTAssertEqual(AlertButtonRole(ButtonRole.destructive), .destructive)
        XCTAssertEqual(AlertButtonRole(ButtonRole.cancel), .cancel)
        XCTAssertEqual(AlertButtonRole(ButtonRole.confirm), .default)
        XCTAssertEqual(AlertButtonRole(ButtonRole.close), .default)
        XCTAssertEqual(AlertButtonRole(nil), .default)
    }
}
