import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

/// #476: what a host keeps between builds (`.onChange` values, open sheets)
/// belongs to the view's identity, whichever hosts rebuild. The DOM side
/// (containers' paths, slider drags, onDismiss) is checked in Chrome.
final class WebOnChangeTests: XCTestCase {
    private struct Watcher {}
    private struct Child: View {
        @State var n = 0
        var body: some View { EmptyView() }
    }
    private var fired: [String] = []

    /// One build of `lifecycle` with an `.onChange` at each child index.
    private func build(_ lifecycle: WebLifecycle, _ values: [(Int, Int)], children: () -> Void = {}) {
        lifecycle.recorder.beginPass()
        for (index, value) in values {
            withViewPathComponent(.child(index)) {
                lifecycle.fireOnChange(Watcher.self, value) { self.fired.append("\(index): \($0)>\($1)") }
            }
        }
        children()
        _ = lifecycle.commit(lifecycle.recorder.endPass())
    }

    func testEachViewComparesWithItsOwnValue() {
        let host = WebLifecycle()
        build(host, [(0, 1), (1, 2)])
        build(host, [(0, 1), (1, 2)])
        XCTAssertEqual(fired, [])
        build(host, [(0, 1), (1, 3)])
        XCTAssertEqual(fired, ["1: 2>3"])
    }

    /// Views coming and going don't shift the others' values.
    func testInsertedAndRemovedViews() {
        let host = WebLifecycle()
        build(host, [(1, 10)])
        build(host, [(0, 5), (1, 10)])
        build(host, [(1, 10)])
        build(host, [(0, 6), (1, 10)])
        XCTAssertEqual(fired, [], "a view that comes back starts over")
    }

    /// A child host rebuilds alone, then its parent does.
    func testChildAndParentRebuildSeparately() {
        let parent = WebLifecycle()
        var child: WebLifecycle!
        let buildParent = {
            self.build(parent, [(0, 1)]) {
                withViewPathComponent(.child(5)) { child = parent.adoptChild(Child()) }
                self.build(child, [(0, 100)])
            }
        }
        buildParent()
        build(child, [(0, 100)])
        buildParent()
        XCTAssertEqual(fired, [])
        build(child, [(0, 101)])
        XCTAssertEqual(fired, ["0: 100>101"])
    }

    func testTwoViewsWithOneIdentityCompareNothing() {
        let host = WebLifecycle()
        for _ in 0..<3 { build(host, [(0, 1), (0, 2)]) }
        XCTAssertEqual(fired, [])
    }

    /// Two child hosts with one identity share a lifecycle.
    func testTwoChildHostsWithOneIdentityCompareNothing() {
        let parent = WebLifecycle()
        for _ in 0..<3 {
            build(parent, []) {
                for value in [1, 2] { build(parent.adoptChild(Child())!, [(0, value)]) }
            }
        }
        XCTAssertEqual(fired, [])
    }

    /// A GeometryReader's first build, before it has a size, isn't compared
    /// with; later sizes are.
    func testFirstMeasuredSizeIsNotAChange() {
        let host = WebLifecycle()
        build(host, [(0, 0)])
        host.measured(GeometrySize(width: 300, height: 10))
        build(host, [(0, 300)])
        XCTAssertEqual(fired, [])
        host.measured(GeometrySize(width: 200, height: 10))
        build(host, [(0, 200)])
        XCTAssertEqual(fired, ["0: 300>200"])
    }

    /// The host a parent's rebuild creates sees the sheets its predecessor
    /// had open.
    func testOpenSheetsSurviveTheHostsReplacement() {
        let parent = WebLifecycle()
        build(parent, []) { parent.adoptChild(Child())!.presentedSheets = ["sheet": nil] }
        build(parent, []) {
            XCTAssertEqual(parent.adoptChild(Child())!.presentedSheets.count, 1)
        }
    }

    /// Resizing a GeometryReader adds its content's reads again and again:
    /// one entry per storage, the one its host was built with.
    func testMergedSnapshotsKeepOneEntryPerStorage() {
        final class Storage {}
        let a = Storage(), b = Storage()
        var merged = [StorageSnapshot(storage: a, generation: 1)]
        for generation in 2...5 {
            merged = webMergedSnapshots(merged, adding: [StorageSnapshot(storage: a, generation: UInt64(generation)),
                                                         StorageSnapshot(storage: b, generation: 7)])
        }
        XCTAssertEqual(merged.map(\.generation), [1, 7])
    }
}
