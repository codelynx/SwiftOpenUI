import XCTest
import SwiftOpenUI

final class SliderEditingTests: XCTestCase {
    func testSliderKeepsItsEditingCallback() {
        var states: [Bool] = []
        let slider = Slider(value: .constant(0), in: 0...1) { states.append($0) }
        slider.onEditingChanged?(true)
        slider.onEditingChanged?(false)
        XCTAssertEqual(states, [true, false])
        XCTAssertNil(Slider(value: .constant(0)).onEditingChanged)
    }
}
