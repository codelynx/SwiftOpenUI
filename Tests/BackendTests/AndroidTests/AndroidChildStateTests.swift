import XCTest
@testable import SwiftOpenUI
@testable import BackendAndroid

// RFC #37 on Android: a stateful child keeps its @State and @StateObject
// when its parent rebuilds, by identity. Every parent change here is
// structural (a row is added or a child shown), as in Win32ChildStateTests.

/// The children's state, by label, from their latest body.
private final class Probe {
    var counters: [String: Binding<Int>] = [:]
    var objects: [String: AndroidChildModel] = [:]
    var texts: [String] = []
    var appeared: [String] = []
    var disappeared: [String] = []
}

final class AndroidChildModel: SwiftOpenUI.ObservableObject {
    @SwiftOpenUI.Published var value = 0
    static var made = 0
    init() { AndroidChildModel.made += 1 }
}

/// Counts `.task` runs across threads.
private final class TaskRuns: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() { lock.lock(); value += 1; lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
}

private struct Counter: View {
    let label: String
    let probe: Probe
    @State var n = 0
    var body: some View {
        let _ = { probe.counters[label] = $n; probe.texts.append("\(label)=\(n)") }()
        Text("\(label)=\(n)")
    }
}

private struct Owner: View {
    let label: String
    let probe: Probe
    @SwiftOpenUI.StateObject var model = AndroidChildModel()
    var body: some View {
        let _ = { probe.objects[label] = model }()
        Text("\(label) obj \(model.value)")
    }
}

private struct Parent: View {
    let probe: Probe
    let taskRuns: TaskRuns
    @State var rows = 0
    @State var banner = false
    @State var order = ["x", "y"]
    @State var showHidden = true
    @State var token = 0
    var body: some View {
        VStack {
            // A structural change on every rebuild.
            ForEach(0..<rows, id: \.self) { Text("row \($0)") }
            if banner { Counter(label: "banner", probe: probe) }
            Counter(label: "c", probe: probe)
            Owner(label: "o", probe: probe)
            ForEach(order, id: \.self) { Counter(label: $0, probe: probe) }
            if showHidden {
                Counter(label: "h", probe: probe)
                    .onAppear { probe.appeared.append("h") }
                    .onDisappear { probe.disappeared.append("h") }
            }
            Counter(label: "i", probe: probe).id(token)
            Text("t").task { taskRuns.increment() }
        }
    }
}

private struct GridParent: View {
    let probe: Probe
    let auto: Bool
    @State var ids = ["x", "y"]
    var body: some View {
        if auto {
            Grid(columns: 2) { ForEach(ids, id: \.self) { Counter(label: $0, probe: probe) } }
        } else {
            Grid {
                GridRow {
                    if ids.count > 2 { Counter(label: "if", probe: probe) }
                    ForEach(ids, id: \.self) { Counter(label: $0, probe: probe) }
                }
                ForEach(ids, id: \.self) { id in GridRow { Counter(label: "row \(id)", probe: probe) } }
            }
        }
    }
}

final class AndroidChildStateTests: XCTestCase {
    private var probe: Probe!
    private var taskRuns: TaskRuns!
    private var parent: Parent!
    private var host: AndroidViewHost!

    override func setUp() {
        super.setUp()
        AndroidChildModel.made = 0
        probe = Probe()
        taskRuns = TaskRuns()
        let view = Parent(probe: probe, taskRuns: taskRuns)
        parent = view
        host = AndroidViewHost { [view] in renderNodeToJSON(androidRenderView(view)) }
        installState(view, host: host)
        _ = host.render()
    }

    override func tearDown() {
        androidCurrentHost = nil
        super.tearDown()
    }

    /// Rebuild as the JNI entry points do after an event.
    private func pump() {
        while host.needsRebuild {
            host.needsRebuild = false
            host.rebuild()
        }
    }

    /// A structural parent change, then the rebuild.
    private func addRow() {
        parent.rows += 1
        pump()
    }

    private func count(_ label: String) -> Int? { probe.counters[label]?.wrappedValue }

    func testCounterSurvivesAParentRebuild() {
        probe.counters["c"]!.wrappedValue = 3
        pump()
        addRow()
        XCTAssertEqual(count("c"), 3)
    }

    func testSiblingInsertedByIfDoesNotShiftState() {
        probe.counters["c"]!.wrappedValue = 2
        pump()
        parent.banner = true
        pump()
        XCTAssertEqual(count("banner"), 0)
        XCTAssertEqual(count("c"), 2)
    }

    /// A Grid's cells and rows keep their state when one is inserted first.
    func testGridCellsKeepTheirStateWhenOneIsInserted() {
        for auto in [true, false] {
            let grid = GridParent(probe: probe, auto: auto)
            host = AndroidViewHost { renderNodeToJSON(androidRenderView(grid)) }
            installState(grid, host: host)
            _ = host.render()
            let labels = auto ? ["x", "y"] : ["x", "y", "row x", "row y"]
            for (i, label) in labels.enumerated() { probe.counters[label]!.wrappedValue = i + 1 }
            pump()
            grid.ids = ["new", "x", "y"]
            pump()
            XCTAssertEqual(labels.map(count), Array(1...labels.count), "auto \(auto)")
            XCTAssertEqual(count("new"), 0, "auto \(auto)")
        }
    }

    func testForEachReorderKeepsEachRowsState() {
        probe.counters["x"]!.wrappedValue = 1
        probe.counters["y"]!.wrappedValue = 2
        pump()
        parent.order = ["y", "x"]
        addRow()
        XCTAssertEqual(count("x"), 1)
        XCTAssertEqual(count("y"), 2)
        XCTAssertEqual(probe.texts.suffix(7).filter { $0.hasPrefix("x=") || $0.hasPrefix("y=") }, ["y=2", "x=1"])
    }

    func testStateObjectKeepsItsObjectAndFactoryRunsOnce() {
        let object = probe.objects["o"]!
        object.value = 3
        pump()
        addRow()
        addRow()
        XCTAssertTrue(probe.objects["o"] === object)
        XCTAssertEqual(probe.objects["o"]?.value, 3)
        XCTAssertEqual(AndroidChildModel.made, 1)
    }

    func testHiddenChildStartsFresh() {
        probe.counters["h"]!.wrappedValue = 5
        pump()
        parent.showHidden = false
        pump()
        addRow()
        parent.showHidden = true
        pump()
        XCTAssertEqual(count("h"), 0)
    }

    /// `.id(token)`: a new id is a new view, with new state.
    func testExplicitIDChangeStartsFresh() {
        probe.counters["i"]!.wrappedValue = 4
        pump()
        addRow()
        XCTAssertEqual(count("i"), 4)
        parent.token = 1
        pump()
        XCTAssertEqual(count("i"), 0)
    }

    /// onAppear runs when the view's identity is new, not on every parent
    /// rebuild; onDisappear when it goes away (#173).
    func testAppearAndDisappearByIdentity() {
        XCTAssertEqual(probe.appeared, ["h"])
        addRow()
        addRow()
        XCTAssertEqual(probe.appeared, ["h"])
        XCTAssertEqual(probe.disappeared, [])
        parent.showHidden = false
        pump()
        XCTAssertEqual(probe.disappeared, ["h"])
        parent.showHidden = true
        pump()
        XCTAssertEqual(probe.appeared, ["h", "h"])
    }

    /// A child's `.task` keeps its run-once flag across parent rebuilds.
    func testTaskRunsOnceAcrossParentRebuilds() {
        let started = expectation(description: "task ran")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { started.fulfill() }
        wait(for: [started], timeout: 2)
        XCTAssertEqual(taskRuns.count, 1)
        for _ in 0..<5 { addRow() }
        let settled = expectation(description: "settled")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { settled.fulfill() }
        wait(for: [settled], timeout: 2)
        XCTAssertEqual(taskRuns.count, 1)
    }

    /// Two views claiming one identity in a pass: the second restores
    /// nothing, and next pass neither does.
    func testCollisionRestoresNothing() {
        let lifecycle = AndroidLifecycle()
        let path = ViewPath([.child(0)])
        func pass(_ views: [Counter]) {
            lifecycle.recorder.beginPass()
            for view in views { withViewPath(path) { lifecycle.adoptChild(view) } }
            _ = lifecycle.commit(lifecycle.recorder.endPass())
        }
        let a = Counter(label: "a", probe: probe)
        pass([a])
        a.n = 7
        let b = Counter(label: "b", probe: probe)
        pass([a, b])
        XCTAssertEqual(b.n, 0)
        let c = Counter(label: "c", probe: probe)
        pass([c])
        XCTAssertEqual(c.n, 0)
    }

    /// Outside a host's pass there is no identity: nothing is restored.
    func testNoRestoreOutsideAPass() {
        let first = Counter(label: "z", probe: probe)
        _ = androidRenderView(first)
        first.n = 9
        let second = Counter(label: "z", probe: probe)
        _ = androidRenderView(second)
        XCTAssertEqual(second.n, 0)
    }
}
