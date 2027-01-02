import XCTest
import SwiftOpenUI
@testable import BackendGTK4

final class GTK4SliderEditingTests: XCTestCase {
    func testAKeptSliderTakesTheNewCallback() {
        func plan(from old: Slider, to new: Slider) -> GTK4DescriptorPlan {
            gtkPlanDescriptorTree(
                old: gtkRetainDescriptorTree(gtkIdentifyDescriptorTree(gtkDescribeView(old))),
                new: gtkIdentifyDescriptorTree(gtkDescribeView(new)))
        }

        let plain = Slider(value: .constant(0.5))
        let tracked = Slider(value: .constant(0.5)) { _ in }

        XCTAssertEqual(plan(from: plain, to: plain).kind, .reuse)
        XCTAssertEqual(plan(from: tracked, to: tracked).updateIntent, .sliderValue)
        XCTAssertEqual(plan(from: plain, to: tracked).updateIntent, .sliderConfiguration)
    }
}
