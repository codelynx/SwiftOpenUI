import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

/// #192 on Web: each lazy stack or grid item renders at its own path, by
/// the rule GTK4 uses (id, else the item, else the index).
final class WebLazyItemPathTests: XCTestCase {

    private struct Row: Identifiable { let id: Int; let title: String }
    private struct Plain { let value: Int }

    func testIdentifiableItemsUseTheirID() {
        let paths = webLazyItemPaths([Row(id: 7, title: "a"), Row(id: 3, title: "a")])
        XCTAssertEqual(paths, [ViewPath([.element(AnyHashable(7))]), ViewPath([.element(AnyHashable(3))])])
    }

    func testHashableItemsUseThemselves() {
        let paths = webLazyItemPaths(["b", "a"])
        XCTAssertEqual(paths, [ViewPath([.element(AnyHashable("b"))]), ViewPath([.element(AnyHashable("a"))])])
    }

    func testOtherItemsUseTheirIndex() {
        let paths = webLazyItemPaths([Plain(value: 1), Plain(value: 1)])
        XCTAssertEqual(paths, [ViewPath([.child(0)]), ViewPath([.child(1)])])
    }

    /// A reorder moves each keyed item's path with it.
    func testReorderKeepsEachItemsPath() {
        let before = webLazyItemPaths(["x", "y"])
        let after = webLazyItemPaths(["y", "x"])
        XCTAssertEqual(before[0], after[1])
        XCTAssertEqual(before[1], after[0])
    }
}
