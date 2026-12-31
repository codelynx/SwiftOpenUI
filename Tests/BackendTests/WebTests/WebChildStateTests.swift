import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

/// RFC #37 on Web: a stateful child keeps its @State and @StateObject
/// across its parent's passes, by identity (the parts that need no DOM).
final class WebChildStateTests: XCTestCase {

    private final class Model: SwiftOpenUI.ObservableObject {
        @SwiftOpenUI.Published var value = 0
        static var made = 0
        init() { Model.made += 1 }
    }

    private struct Counter: View {
        @State var n = 0
        var body: some View { Text("\(n)") }
    }

    private struct Owner: View {
        @SwiftOpenUI.StateObject var model = Model()
        var body: some View { Text("\(model.value)") }
    }

    override func setUp() { Model.made = 0 }

    /// One pass of `parent` that renders each view at its path, as
    /// webRenderStatefulView does.
    private func pass<V: View>(_ parent: WebLifecycle, _ children: [(ViewPath, V)]) {
        parent.recorder.beginPass()
        for (path, view) in children {
            _ = withViewPath(path) { parent.adoptChild(view) }
        }
        _ = parent.commit(parent.recorder.endPass())
    }

    private func path(_ components: ViewPathComponent...) -> ViewPath { ViewPath(components) }

    func testCounterSurvivesAParentPass() {
        let parent = WebLifecycle()
        let first = Counter()
        pass(parent, [(path(.child(1)), first)])
        first.n = 3
        let second = Counter()
        pass(parent, [(path(.child(1)), second)])
        XCTAssertEqual(second.n, 3)
    }

    /// A sibling an `if` shows above the child has a path of its own, so
    /// the child keeps its identity and its state.
    func testInsertedSiblingDoesNotShiftState() {
        let parent = WebLifecycle()
        let first = Counter()
        pass(parent, [(path(.child(1)), first)])
        first.n = 4
        let inserted = Counter(), second = Counter()
        pass(parent, [(path(.child(0), .branch(0)), inserted), (path(.child(1)), second)])
        XCTAssertEqual(inserted.n, 0)
        XCTAssertEqual(second.n, 4)
    }

    func testKeyedRowsKeepTheirStateWhenReordered() {
        let parent = WebLifecycle()
        let a = Counter(), b = Counter()
        pass(parent, [(path(.element("a")), a), (path(.element("b")), b)])
        a.n = 1
        b.n = 2
        let b2 = Counter(), a2 = Counter()
        pass(parent, [(path(.element("b")), b2), (path(.element("a")), a2)])
        XCTAssertEqual(a2.n, 1)
        XCTAssertEqual(b2.n, 2)
    }

    /// A child the parent's pass no longer renders loses its state.
    func testHiddenChildStartsFresh() {
        let parent = WebLifecycle()
        let first = Counter()
        pass(parent, [(path(.branch(0)), first)])
        first.n = 5
        pass(parent, [(ViewPath, Counter)]())
        let shown = Counter()
        pass(parent, [(path(.branch(0)), shown)])
        XCTAssertEqual(shown.n, 0)
    }

    /// Two children claiming one identity: the second restores nothing,
    /// and next pass neither does.
    func testCollisionRestoresNothing() {
        let parent = WebLifecycle()
        let a = Counter(), b = Counter()
        pass(parent, [(path(.child(0)), a)])
        a.n = 7
        pass(parent, [(path(.child(0)), a), (path(.child(0)), b)])
        XCTAssertEqual(b.n, 0, "the second claimant restores nothing")
        let c = Counter()
        pass(parent, [(path(.child(0)), c)])
        XCTAssertEqual(c.n, 0, "the slot was reset after the collision")
    }

    func testStateObjectKeepsItsObjectAcrossParentPasses() {
        let parent = WebLifecycle()
        let first = Owner()
        pass(parent, [(path(.child(0)), first)])
        let object = first.model
        let second = Owner()
        pass(parent, [(path(.child(0)), second)])
        XCTAssertTrue(second.model === object)
        XCTAssertEqual(Model.made, 1)
    }

    // MARK: - Skipping a rebuild

    private func snapshot(_ storages: StateStorage<Int>...) -> [StorageSnapshot] {
        storages.map { StorageSnapshot(storage: $0, generation: $0.generation) }
    }

    /// A child reads its parent's @State through a @Binding; the parent's
    /// own body reads only `other`.
    func testParentRebuildsForStateOnlyAChildReads() {
        let other = StateStorage(0), bound = StateStorage(0)
        let own = snapshot(other), child = snapshot(bound)
        XCTAssertTrue(webCanSkipRebuild(own: own, inside: [child]))
        bound.setValue(1)
        XCTAssertFalse(webCanSkipRebuild(own: own, inside: [child]))
        XCTAssertFalse(webCanSkipRebuild(own: own, inside: [[], child]), "at any depth")
    }

    func testParentSkipsWhenNothingReadChanged() {
        let other = StateStorage(0), unread = StateStorage(0)
        let own = snapshot(other)
        unread.setValue(1)
        XCTAssertTrue(webCanSkipRebuild(own: own, inside: [[]]), "a child that read nothing changes nothing")
        XCTAssertFalse(webCanSkipRebuild(own: [], inside: []))
        XCTAssertFalse(webCanSkipRebuild(own: nil, inside: []))
        other.setValue(1)
        XCTAssertFalse(webCanSkipRebuild(own: own, inside: []))
    }
}
