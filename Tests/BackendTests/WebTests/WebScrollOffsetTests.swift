import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

/// #117 / #175: a rebuild keeps each ScrollView's offset, stored in its
/// host's RestorableStateStore by the ScrollView's identity.
final class WebScrollOffsetTests: XCTestCase {

    private struct Scroll {}

    /// A ScrollView at the start stores nothing; a scrolled one its offset.
    func testStoredOffset() {
        XCTAssertNil(webStoredScrollOffset(x: 0, y: 0))
        XCTAssertEqual(webStoredScrollOffset(x: 0, y: 12), WebScrollOffset(x: 0, y: 12))
        XCTAssertEqual(webStoredScrollOffset(x: 80, y: 60), WebScrollOffset(x: 80, y: 60))
    }

    /// Retry on the next frame when the element isn't in the page yet, or
    /// its content isn't laid out and the browser clamped the offset.
    func testRestoreRetry() {
        let wanted = WebScrollOffset(x: 0, y: 1890)
        XCTAssertFalse(webScrollRestoreNeedsRetry(connected: true, wanted: wanted, actual: wanted))
        XCTAssertFalse(webScrollRestoreNeedsRetry(connected: true, wanted: wanted, actual: WebScrollOffset(x: 0, y: 1889.5)))
        XCTAssertTrue(webScrollRestoreNeedsRetry(connected: true, wanted: wanted, actual: WebScrollOffset(x: 0, y: 200)))
        XCTAssertTrue(webScrollRestoreNeedsRetry(connected: false, wanted: wanted, actual: wanted))
    }

    /// One pass of `lifecycle` rendering a ScrollView at each of `paths`;
    /// returns each one's stored offset.
    private func pass(_ lifecycle: WebLifecycle, at paths: [ViewPath]) -> [ViewIdentity: WebScrollOffset?] {
        lifecycle.recorder.beginPass()
        var found: [ViewIdentity: WebScrollOffset?] = [:]
        for path in paths {
            withViewPath(path) {
                let identity = lifecycle.recorder.record(Scroll.self)!
                found[identity] = lifecycle.restorable.value(WebScrollOffset.self, for: identity)
            }
        }
        _ = lifecycle.commit(lifecycle.recorder.endPass())
        return found
    }

    /// A rebuild that inserts a ScrollView above a scrolled one keeps the
    /// scrolled one's offset: the `if` adds a branch at its own statement,
    /// and the scrolled one's path doesn't change. (Matching by position
    /// restored nothing when the count changed.)
    func testInsertedScrollViewAboveKeepsOffset() {
        let lifecycle = WebLifecycle()
        let scrolled = ViewPath([.child(2)])
        let inserted = ViewPath([.child(1), .branch(0)])
        let identity = pass(lifecycle, at: [scrolled]).keys.first!
        lifecycle.restorable.set(webStoredScrollOffset(x: 0, y: 300), for: identity)

        let after = pass(lifecycle, at: [inserted, scrolled])
        XCTAssertEqual(after[identity], WebScrollOffset(x: 0, y: 300))
        XCTAssertEqual(after[ViewIdentity(path: inserted, type: Scroll.self)], .some(nil))
    }

    /// A TabView keeps one offset per tab, under a WebTabScroll marker at
    /// the tab's path. The marker shares the path with the tab's content,
    /// so it must not collide with it, and each tab's offset survives a
    /// rebuild.
    func testTabViewKeepsAnOffsetPerTab() {
        let lifecycle = WebLifecycle()
        let tabView = ViewPath([.child(2)])
        func tabPass() -> [ViewIdentity] {
            lifecycle.recorder.beginPass()
            let ids = (0..<2).map { i in
                withViewPath(tabView.appending(.child(i))) { () -> ViewIdentity in
                    let marker = lifecycle.recorder.record(WebTabScroll.self)!
                    _ = lifecycle.recorder.record(Scroll.self)   // the tab's content
                    return marker
                }
            }
            let result = lifecycle.recorder.endPass()
            XCTAssertTrue(result.collisions.isEmpty)
            _ = lifecycle.commit(result)
            return ids
        }
        let ids = tabPass()
        XCTAssertNotEqual(ids[0], ids[1])
        lifecycle.restorable.set(webStoredScrollOffset(x: 0, y: 300), for: ids[0])
        lifecycle.restorable.set(webStoredScrollOffset(x: 0, y: 120), for: ids[1])

        XCTAssertEqual(tabPass(), ids)
        XCTAssertEqual(lifecycle.restorable.value(WebScrollOffset.self, for: ids[0]), WebScrollOffset(x: 0, y: 300))
        XCTAssertEqual(lifecycle.restorable.value(WebScrollOffset.self, for: ids[1]), WebScrollOffset(x: 0, y: 120))
    }

    /// A ScrollView hidden and shown again starts at the top.
    func testHiddenThenShownStartsAtTheTop() {
        let lifecycle = WebLifecycle()
        let path = ViewPath([.child(1), .branch(0)])
        let identity = pass(lifecycle, at: [path]).keys.first!
        lifecycle.restorable.set(webStoredScrollOffset(x: 0, y: 300), for: identity)

        _ = pass(lifecycle, at: [])
        XCTAssertEqual(pass(lifecycle, at: [path])[identity], .some(nil))
    }
}
