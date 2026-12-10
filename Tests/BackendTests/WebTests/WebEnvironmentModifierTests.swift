import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

/// `.environment(_:_:)` (and `.imageScale(_:)` on a view) on Web: the value
/// reaches the modifier's content only, and the previous environment is
/// restored for its siblings.
final class WebEnvironmentModifierTests: XCTestCase {

    override func tearDown() {
        setCurrentEnvironment(nil)
        super.tearDown()
    }

    func testValueReachesContentAndIsRestoredAfter() {
        setCurrentEnvironment(EnvironmentValues())
        let inside = webWithEnvironment(\.imageScale, .large) { getCurrentEnvironment().imageScale }
        XCTAssertEqual(inside, .large)
        XCTAssertEqual(getCurrentEnvironment().imageScale, .medium, "a sibling after the modifier")
    }

    /// `HStack { Image(systemName: "star") }.imageScale(.large)`: the image
    /// below takes the container's scale, and its own `.imageScale` wins.
    func testContainerScaleReachesImagesAndOwnScaleWins() {
        setCurrentEnvironment(EnvironmentValues())
        let scales = webWithEnvironment(\.imageScale, .large) {
            (Image(systemName: "star").scale, Image(systemName: "star").imageScale(.small).scale)
        }
        XCTAssertEqual(scales.0, .large)
        XCTAssertEqual(scales.1, .small)
        XCTAssertEqual(Image(systemName: "star").scale, .medium, "a sibling image after the container")
    }

    func testNestedModifiersRestoreInOrder() {
        setCurrentEnvironment(EnvironmentValues())
        webWithEnvironment(\.imageScale, .large) {
            webWithEnvironment(\.imageScale, .small) {
                XCTAssertEqual(getCurrentEnvironment().imageScale, .small)
            }
            XCTAssertEqual(getCurrentEnvironment().imageScale, .large)
        }
        XCTAssertEqual(getCurrentEnvironment().imageScale, .medium)
    }
}
