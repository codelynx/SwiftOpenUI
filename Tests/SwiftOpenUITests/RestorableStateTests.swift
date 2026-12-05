import XCTest
@testable import SwiftOpenUI

/// #175: UI-only widget state kept per view identity across passes.
final class RestorableStateTests: XCTestCase {

    private let recorder = ViewPassRecorder()
    private let store = RestorableStateStore()

    /// One pass recording a view at each path; returns their identities.
    @discardableResult
    private func pass(_ paths: [ViewPath], pin: ViewPath? = nil) -> [ViewIdentity] {
        recorder.beginPass()
        if let pin { recorder.pinSubtree(pin) }
        let ids = paths.compactMap { path in withViewPath(path) { recorder.record(DisclosureGroup<Text>.self) } }
        store.commit(recorder.endPass())
        return ids
    }

    private let a = ViewPath([.child(0)])
    private let b = ViewPath([.child(1)])

    func testStateSurvivesPasses() {
        let ids = pass([a, b])
        store.set(true, for: ids[0])
        pass([a, b])
        pass([a, b])
        let again = pass([a, b])
        XCTAssertEqual(store.value(Bool.self, for: again[0]), true)
        XCTAssertNil(store.value(Bool.self, for: again[1]))
    }

    /// A view that disappears loses its state, as in SwiftUI: shown again,
    /// it starts fresh.
    func testDisappearedViewLosesState() {
        let ids = pass([a, b])
        store.set(true, for: ids[1])
        pass([a])
        let back = pass([a, b])
        XCTAssertNil(store.value(Bool.self, for: back[1]))
    }

    func testPinnedViewKeepsState() {
        let ids = pass([a, b])
        store.set(true, for: ids[1])
        pass([a], pin: b)
        let back = pass([a, b])
        XCTAssertEqual(store.value(Bool.self, for: back[1]), true)
    }

    /// Two views with one identity: neither gets the state back.
    func testCollisionDropsState() {
        let ids = pass([a])
        store.set(true, for: ids[0])
        pass([a, a])
        let back = pass([a])
        XCTAssertNil(store.value(Bool.self, for: back[0]))
    }

    func testWrongTypeReadsNil() {
        let ids = pass([a])
        store.set(42, for: ids[0])
        XCTAssertNil(store.value(Bool.self, for: ids[0]))
        XCTAssertEqual(store.value(Int.self, for: ids[0]), 42)
    }

    func testNilIdentityStoresNothing() {
        store.set(true, for: nil)
        XCTAssertEqual(store.count, 0)
        XCTAssertNil(store.value(Bool.self, for: nil))
    }

    func testClearingAndRemoveAll() {
        let ids = pass([a, b])
        store.set(true, for: ids[0])
        store.set(true, for: ids[1])
        store.set(Bool?.none, for: ids[0])
        XCTAssertEqual(store.count, 1)
        store.removeAll()
        XCTAssertEqual(store.count, 0)
    }
}
