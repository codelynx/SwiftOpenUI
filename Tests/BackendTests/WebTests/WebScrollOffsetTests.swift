import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

/// Issue #117: a rebuild keeps each ScrollView's scroll offset, matched by
/// its position among the host's ScrollViews.
final class WebScrollOffsetTests: XCTestCase {

    func testSnapshotKeepsOnlyMovedScrollViews() {
        let snapshot = webMakeScrollSnapshot([(x: 0, y: 0), (x: 80, y: 60), (x: 0, y: 12)])
        XCTAssertEqual(snapshot, WebScrollSnapshot(count: 3, offsets: [
            WebScrollOffset(index: 1, x: 80, y: 60),
            WebScrollOffset(index: 2, x: 0, y: 12),
        ]))
    }

    /// Nothing to restore when every ScrollView is at the start.
    func testNoSnapshotWhenAllAtTheStart() {
        XCTAssertNil(webMakeScrollSnapshot([(x: 0, y: 0), (x: 0, y: 0)]))
        XCTAssertNil(webMakeScrollSnapshot([]))
    }

    func testSameCountRestoresByPosition() {
        let snapshot = webMakeScrollSnapshot([(x: 0, y: 0), (x: 80, y: 60)])!
        XCTAssertEqual(webScrollOffsetsToRestore(snapshot, newCount: 2),
                       [WebScrollOffset(index: 1, x: 80, y: 60)])
    }

    /// A ScrollView added or removed shifts the positions: restore nothing
    /// rather than give an offset to the wrong ScrollView.
    func testDifferentCountRestoresNothing() {
        let snapshot = webMakeScrollSnapshot([(x: 0, y: 0), (x: 80, y: 60)])!
        XCTAssertEqual(webScrollOffsetsToRestore(snapshot, newCount: 1), [])
        XCTAssertEqual(webScrollOffsetsToRestore(snapshot, newCount: 3), [])
    }

    func testScrollViewMarker() {
        XCTAssertEqual(webScrollViewAttribute, "data-scroll-view")
    }
}
