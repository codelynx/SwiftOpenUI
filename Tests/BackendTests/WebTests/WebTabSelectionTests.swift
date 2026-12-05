import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

/// #223: a TabView keeps its picked tab across its host's rebuilds, stored
/// in the host's RestorableStateStore under the TabView's identity.
final class WebTabSelectionTests: XCTestCase {

    /// The shown tab: the kept one if in range, else initialTab if in
    /// range, else the first.
    func testShownTabIndex() {
        // First show: initialTab is honored.
        XCTAssertEqual(webShownTabIndex(kept: nil, initialTab: nil, count: 3), 0)
        XCTAssertEqual(webShownTabIndex(kept: nil, initialTab: 1, count: 3), 1)
        // A picked tab wins over initialTab after a rebuild.
        XCTAssertEqual(webShownTabIndex(kept: 2, initialTab: 1, count: 3), 2)
        XCTAssertEqual(webShownTabIndex(kept: 0, initialTab: 1, count: 3), 0)
        // Tabs reduced: a kept index out of range falls back to initialTab,
        // then to the first.
        XCTAssertEqual(webShownTabIndex(kept: 2, initialTab: 1, count: 2), 1)
        XCTAssertEqual(webShownTabIndex(kept: 2, initialTab: 5, count: 2), 0)
        XCTAssertEqual(webShownTabIndex(kept: nil, initialTab: -1, count: 2), 0)
        XCTAssertEqual(webShownTabIndex(kept: 0, initialTab: nil, count: 0), 0)
    }

    /// One pass of `lifecycle` rendering a TabView at `path`; returns its
    /// identity and kept index.
    private func pass(_ lifecycle: WebLifecycle, at path: ViewPath) -> (ViewIdentity, Int?) {
        lifecycle.recorder.beginPass()
        let identity = withViewPath(path) { lifecycle.recorder.record(TabView.self)! }
        let kept = lifecycle.restorable.value(Int.self, for: identity)
        _ = lifecycle.commit(lifecycle.recorder.endPass())
        return (identity, kept)
    }

    /// A picked tab survives a rebuild that inserts rows above the TabView
    /// (its path doesn't change).
    func testPickedTabSurvivesRebuild() {
        let lifecycle = WebLifecycle()
        let path = ViewPath([.child(2)])
        let (identity, kept) = pass(lifecycle, at: path)
        XCTAssertNil(kept)
        lifecycle.restorable.set(2, for: identity)   // a tab click
        XCTAssertEqual(pass(lifecycle, at: path).1, 2)
        XCTAssertEqual(pass(lifecycle, at: path).1, 2)
    }

    /// An `.id` change gives the TabView a new identity: it starts at
    /// initialTab (nothing kept), and the old one's index is dropped.
    func testIdChangeStartsOver() {
        let lifecycle = WebLifecycle()
        let first = ViewPath([.child(2), .explicit(0)])
        let (identity, _) = pass(lifecycle, at: first)
        lifecycle.restorable.set(2, for: identity)

        let (newIdentity, kept) = pass(lifecycle, at: ViewPath([.child(2), .explicit(1)]))
        XCTAssertNotEqual(newIdentity, identity)
        XCTAssertNil(kept)
        XCTAssertNil(lifecycle.restorable.value(Int.self, for: identity))
    }
}
