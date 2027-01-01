import XCTest
@testable import SwiftOpenUI

final class TintModifierTests: XCTestCase {
    func testTintIsUnsetByDefault() {
        XCTAssertNil(EnvironmentValues().tint)
    }

    func testTintSetsTheEnvironmentValue() {
        let color = Color(red: 1, green: 0, blue: 0)
        let view = Text("A").tint(color)
        var environment = EnvironmentValues()
        environment[keyPath: view.keyPath] = view.value
        XCTAssertEqual(environment.tint, color)
    }
}
