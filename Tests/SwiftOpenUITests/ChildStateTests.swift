import XCTest
@testable import SwiftOpenUI

/// RFC #37: a stateful child's state carried across its parent's rebuilds.
final class ChildStateTests: XCTestCase {

    private final class Model: SwiftOpenUI.ObservableObject {
        @SwiftOpenUI.Published var value = 0
        static var made = 0
        init() { Model.made += 1 }
    }

    private struct Counter: View {
        @State var n = 0
        @State var text = ""
        var body: some View { Text("\(n)") }
    }

    private struct Owner: View {
        @SwiftOpenUI.StateObject var model = Model()
        var body: some View { Text("\(model.value)") }
    }

    private struct Other: View {
        @State var n = 0
        var body: some View { Text("\(n)") }
    }

    override func setUp() { Model.made = 0 }

    func testStateValuesCarryOver() {
        let slot = ChildStateSlot()
        let first = Counter()
        XCTAssertFalse(slot.adopt(first))
        first.n = 5
        first.text = "typed"
        let second = Counter()
        XCTAssertTrue(slot.adopt(second))
        XCTAssertEqual(second.n, 5)
        XCTAssertEqual(second.text, "typed")
        // And on to the next rebuild.
        second.n = 6
        let third = Counter()
        slot.adopt(third)
        XCTAssertEqual(third.n, 6)
    }

    func testStateObjectKeepsItsObjectAndFactoryRunsOnce() {
        let slot = ChildStateSlot()
        let first = Owner()
        slot.adopt(first)
        let object = first.model            // the factory runs here
        object.value = 3
        let second = Owner()
        slot.adopt(second)
        XCTAssertTrue(second.model === object)
        XCTAssertEqual(Model.made, 1)
    }

    /// The replaced storage stops observing the object, so observers don't
    /// pile up across rebuilds.
    func testReplacedStateObjectStorageStopsObserving() {
        final class Host: AnyViewHost {
            var rebuilds = 0
            func scheduleRebuild() { rebuilds += 1 }
            func suppressNextFocusRestore() {}
        }
        let oldHost = Host(), newHost = Host()
        let slot = ChildStateSlot()
        let first = Owner()
        slot.adopt(first)
        stateStorages(of: first)[0].host = oldHost
        let second = Owner()
        slot.adopt(second)
        stateStorages(of: second)[0].host = newHost
        second.model.value = 1
        XCTAssertEqual(oldHost.rebuilds, 0)
        XCTAssertEqual(newHost.rebuilds, 1)
    }

    /// A slot never restores into a view of another type.
    func testTypeChangeDoesNotRestore() {
        let slot = ChildStateSlot()
        let counter = Counter()
        slot.adopt(counter)
        counter.n = 5
        let other = Other()
        XCTAssertFalse(slot.adopt(other))
        XCTAssertEqual(other.n, 0)
    }

    func testResetStartsFresh() {
        let slot = ChildStateSlot()
        let first = Counter()
        slot.adopt(first)
        first.n = 5
        slot.reset()
        let second = Counter()
        XCTAssertFalse(slot.adopt(second))
        XCTAssertEqual(second.n, 0)
    }

    /// The same struct adopted again (a host re-rendering the same value)
    /// restores nothing from itself.
    func testSameStorageIsLeftAlone() {
        let slot = ChildStateSlot()
        let owner = Owner()
        slot.adopt(owner)
        let object = owner.model
        XCTAssertFalse(slot.adopt(owner))
        XCTAssertTrue(owner.model === object)
    }

    func testTimesRecorded() {
        let recorder = ViewPassRecorder()
        recorder.beginPass()
        let id = withViewPath(ViewPath([.child(0)])) { recorder.record(Counter.self) }!
        XCTAssertEqual(recorder.timesRecorded(id), 1)
        _ = withViewPath(ViewPath([.child(0)])) { recorder.record(Counter.self) }
        XCTAssertEqual(recorder.timesRecorded(id), 2)
        _ = recorder.endPass()
        XCTAssertEqual(recorder.timesRecorded(id), 0)
    }
}
