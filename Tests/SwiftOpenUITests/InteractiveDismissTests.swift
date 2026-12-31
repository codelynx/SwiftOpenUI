import XCTest
@testable import SwiftOpenUI

final class InteractiveDismissTests: XCTestCase {
    private struct Two: View { @ViewBuilder var body: some View { Text("a"); Text("b") } }

    func testValue() {
        XCTAssertTrue(Text("a").interactiveDismissDisabled().isDisabled)
        XCTAssertFalse(Text("a").interactiveDismissDisabled(false).isDisabled)
    }

    /// A backend that doesn't draw it shows its content.
    func testBodyIsTheContent() {
        func content<V: View>(_ view: V) -> Text? { view.body as? Text }
        XCTAssertEqual(content(Text("a").interactiveDismissDisabled())?.content, "a")
    }

    /// Over several views it stays with each, so they join the container.
    func testOverAList() {
        func disabled(_ view: any View) -> Bool? { (view as? InteractiveDismissDisabledView<Text>)?.isDisabled }
        let group = Group { Text("a"); Text("b") }.interactiveDismissDisabled()
        XCTAssertEqual(layoutElements(of: group)?.map { disabled($0.view) }, [true, true])
        func body(_ view: any View) -> (any View)? { func b<V: View>(_ v: V) -> any View { v.body }; return b(view) }
        XCTAssertEqual(layoutElements(of: Two().interactiveDismissDisabled(false), bodies: body)?.map { disabled($0.view) }, [false, false])
        XCTAssertNil(layoutElements(of: Text("a").interactiveDismissDisabled(), bodies: body))
    }
}
