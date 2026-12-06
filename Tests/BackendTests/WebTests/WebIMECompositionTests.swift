import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

/// The deferral bookkeeping of a composing field (#249): its containing
/// hosts hold their rebuilds from the composition's start to its end.
final class WebIMECompositionTests: XCTestCase {

    /// Counts its interactive updates as a `WebViewHost` does.
    private final class FakeHost: WebInteractiveUpdating {
        var depth = 0
        var begins = 0
        var ends = 0
        func beginInteractiveUpdate() { depth += 1; begins += 1 }
        func endInteractiveUpdate() {
            ends += 1
            if depth > 0 { depth -= 1 }
        }
    }

    func testStartHoldsEveryContainingHost() {
        let inner = FakeHost(), outer = FakeHost()
        let field = WebIMECompositionGuard()
        field.begin(on: [inner, outer])
        XCTAssertTrue(field.isComposing)
        XCTAssertEqual(inner.depth, 1)
        XCTAssertEqual(outer.depth, 1)
    }

    func testEndReleasesTheHostsOnce() {
        let inner = FakeHost(), outer = FakeHost()
        let field = WebIMECompositionGuard()
        field.begin(on: [inner, outer])
        field.end()
        XCTAssertFalse(field.isComposing)
        XCTAssertEqual(inner.depth, 0)
        XCTAssertEqual(outer.depth, 0)
        XCTAssertTrue(field.hosts.isEmpty)
    }

    func testOneEndBalancesRepeatedStarts() {
        let host = FakeHost()
        let field = WebIMECompositionGuard()
        field.begin(on: [host])
        field.begin(on: [host])
        field.begin(on: [host])
        XCTAssertEqual(host.begins, 1)
        field.end()
        XCTAssertEqual(host.depth, 0)
    }

    /// compositionend then blur (or blur then compositionend) end once.
    func testRepeatedEndsEndOnce() {
        let host = FakeHost()
        let field = WebIMECompositionGuard()
        field.begin(on: [host])
        field.end()
        field.end()
        XCTAssertEqual(host.ends, 1)
    }

    func testEndWithoutStartDoesNothing() {
        let field = WebIMECompositionGuard()
        field.end()
        XCTAssertFalse(field.isComposing)
    }

    /// A composition ends on the hosts it began on, even if the field has
    /// other hosts by then.
    func testEndUsesTheHostsBegunOn() {
        let first = FakeHost(), second = FakeHost()
        let field = WebIMECompositionGuard()
        field.begin(on: [first])
        field.end()
        field.begin(on: [second])
        XCTAssertEqual(first.depth, 0)
        XCTAssertEqual(second.depth, 1)
        field.end()
        XCTAssertEqual(second.depth, 0)
        XCTAssertEqual(first.begins, 1)
    }

    /// Another interaction (a slider drag) on the same host keeps it held
    /// after the composition ends.
    func testCompositionNestsWithOtherInteractions() {
        let host = FakeHost()
        host.beginInteractiveUpdate()
        let field = WebIMECompositionGuard()
        field.begin(on: [host])
        field.end()
        XCTAssertEqual(host.depth, 1)
    }
}
