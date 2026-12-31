import XCTest
@testable import SwiftOpenUI

final class ScrollViewReaderTests: XCTestCase {

    // MARK: - IdView

    func testIdViewWrapsContent() {
        let view = Text("Hello").id(42)
        XCTAssertEqual(view.id, 42)
        XCTAssertEqual(view.content.content, "Hello")
    }

    func testIdViewStringID() {
        let view = Text("Hello").id("item-1")
        XCTAssertEqual(view.id, "item-1")
    }

    // MARK: - UnitPoint

    func testUnitPointPresets() {
        XCTAssertEqual(UnitPoint.zero, UnitPoint(x: 0, y: 0))
        XCTAssertEqual(UnitPoint.center, UnitPoint(x: 0.5, y: 0.5))
        XCTAssertEqual(UnitPoint.top, UnitPoint(x: 0.5, y: 0))
        XCTAssertEqual(UnitPoint.bottom, UnitPoint(x: 0.5, y: 1))
    }

    // MARK: - ScrollViewProxy

    func testScrollViewProxyCallsAction() {
        var scrolledTo: AnyHashable?
        var proxy = ScrollViewProxy()
        proxy.scrollToAction = { id, _ in scrolledTo = id }
        proxy.scrollTo(42)
        XCTAssertEqual(scrolledTo, AnyHashable(42))
    }

    func testScrollViewProxyWithAnchor() {
        var receivedAnchor: UnitPoint?
        var proxy = ScrollViewProxy()
        proxy.scrollToAction = { _, anchor in receivedAnchor = anchor }
        proxy.scrollTo("item", anchor: .top)
        XCTAssertEqual(receivedAnchor, .top)
    }

    func testScrollViewProxyDefaultAnchorIsNil() {
        var receivedAnchor: UnitPoint? = .center
        var proxy = ScrollViewProxy()
        proxy.scrollToAction = { _, anchor in receivedAnchor = anchor }
        proxy.scrollTo(1)
        XCTAssertNil(receivedAnchor)
    }

    // MARK: - ScrollViewReader

    func testScrollViewReaderProvideProxy() {
        var proxyReceived = false
        _ = ScrollViewReader { proxy in
            proxyReceived = true
            return Text("Content")
        }
        // The closure is stored, not called yet — verify it compiles
        XCTAssertFalse(proxyReceived)
    }
}
