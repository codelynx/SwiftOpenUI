import XCTest
@testable import SwiftOpenUI

/// #173, step 2 of docs/proposals/rebuild-appearance-and-expansion.md:
/// onAppear / onDisappear fire by identity across passes, as in SwiftUI.
final class ViewAppearanceTests: XCTestCase {

    private var log: [String] = []
    private let recorder = ViewPassRecorder()
    private let tracker = ViewAppearanceTracker()

    private func build<V: View>(@ViewBuilder _ content: () -> V) -> V { content() }

    /// Renders `view`'s children as a backend would: each child inside its
    /// path, registering its lifecycle actions. Returns the log of one
    /// pass's actions.
    @discardableResult
    private func pass<V: View>(_ view: V) -> [String] {
        log = []
        recorder.beginPass()
        for child in identifiedChildren(of: view) {
            withViewPath(child.path) { render(child.view) }
        }
        tracker.commit(recorder.endPass()).run()
        return log
    }

    /// The two lifecycle modifiers, as a backend renders them.
    private func render(_ view: any View) {
        if let appear = view as? any _AppearProbe {
            tracker.registerAppear(appear.probeAction, for: recorder.record(type(of: view)))
            render(appear.probeContent)
        } else if let disappear = view as? any _DisappearProbe {
            tracker.registerDisappear(disappear.probeAction, for: recorder.record(type(of: view)))
            render(disappear.probeContent)
        }
    }

    private func tracked(_ name: String) -> OnDisappearView<OnAppearView<Text>> {
        Text(name)
            .onAppear { [unowned self] in log.append("appear \(name)") }
            .onDisappear { [unowned self] in log.append("disappear \(name)") }
    }

    // MARK: - Tests

    func testFirstPassAppearsOnce() {
        XCTAssertEqual(pass(build { tracked("a"); tracked("b") }), ["appear a", "appear b"])
    }

    /// The #173 bug on Web and Win32: a rebuild must not fire onAppear again.
    func testRebuildDoesNotRefire() {
        pass(build { tracked("a"); tracked("b") })
        XCTAssertEqual(pass(build { tracked("a"); tracked("b") }), [])
        XCTAssertEqual(pass(build { tracked("a"); tracked("b") }), [])
    }

    /// The #173 bug on GTK4: a view first shown in a later pass must appear.
    func testLateViewAppears() {
        func body(_ show: Bool) -> some View {
            build {
                tracked("a")
                if show { tracked("late") }
            }
        }
        pass(body(false))
        XCTAssertEqual(pass(body(true)), ["appear late"])
        XCTAssertEqual(pass(body(false)), ["disappear late"])
        XCTAssertEqual(pass(body(true)), ["appear late"])
    }

    /// Showing a view above doesn't make the ones below disappear and
    /// reappear.
    func testInsertAboveDoesNotRefireSiblings() {
        func body(_ show: Bool) -> some View {
            build {
                if show { tracked("banner") }
                tracked("counter")
            }
        }
        pass(body(false))
        XCTAssertEqual(pass(body(true)), ["appear banner"])
    }

    func testBranchSwapDisappearsThenAppears() {
        func body(_ flag: Bool) -> some View {
            build {
                if flag { tracked("on") } else { tracked("off") }
            }
        }
        pass(body(true))
        XCTAssertEqual(pass(body(false)), ["disappear on", "appear off"])
    }

    func testReorderedRowsDoNotRefire() {
        func body(_ items: [String]) -> some View {
            build { ForEach(items, id: \.self) { self.tracked($0) } }
        }
        pass(body(["a", "b", "c"]))
        XCTAssertEqual(pass(body(["c", "a", "b"])), [])
        XCTAssertEqual(pass(body(["c", "b", "d"])), ["disappear a", "appear d"])
    }

    /// onDisappear runs the action from the last pass the view was in, so
    /// it sees that render's values.
    func testDisappearUsesLatestAction() {
        var generation = 0
        func body(_ show: Bool) -> some View {
            let g = generation
            return build {
                if show { Text("x").onDisappear { [unowned self] in log.append("disappear g\(g)") } }
            }
        }
        pass(body(true))
        generation = 1
        pass(body(true))
        XCTAssertEqual(pass(body(false)), ["disappear g1"])
    }

    /// A narrow update isn't a pass: nothing fires, and the next pass
    /// compares with the last full one.
    func testNoPassFiresNothing() {
        pass(build { tracked("a") })
        XCTAssertNil(recorder.record(Text.self))
        XCTAssertEqual(pass(build { tracked("a") }), [])
    }

    func testCancelledPassFiresNothing() {
        pass(build { tracked("a") })
        recorder.beginPass()
        withViewPathComponent(.child(7)) { () -> Void in
            tracker.registerAppear({ [unowned self] in log.append("never") }, for: recorder.record(Text.self))
        }
        recorder.cancelPass()
        tracker.cancel()
        log = []
        XCTAssertEqual(pass(build { tracked("a") }), [])
    }

    /// A pinned view (alive, not rendered) neither disappears nor
    /// reappears, and keeps its onDisappear for later.
    func testPinnedViewKeepsItsDisappear() {
        func body(_ tab: Int) -> some View {
            build {
                if tab == 0 { tracked("tab0") } else { tracked("tab1") }
            }
        }
        pass(body(0))
        // Switch tabs with tab 0 pinned: only tab 1 appears.
        log = []
        recorder.beginPass()
        recorder.pinSubtree(ViewPath([.branch(0)]))
        for child in identifiedChildren(of: body(1)) { withViewPath(child.path) { render(child.view) } }
        tracker.commit(recorder.endPass()).run()
        XCTAssertEqual(log, ["appear tab1"])
        // Unpinned on the next pass: tab 0 disappears with its own action.
        XCTAssertEqual(pass(body(1)), ["disappear tab0"])
    }

    /// Two views sharing an identity (duplicate ForEach ids) each fire.
    func testCollidingViewsEachFire() {
        let view = build { ForEach([1, 1], id: \.self) { _ in self.tracked("dup") } }
        XCTAssertEqual(pass(view), ["appear dup", "appear dup"])
        XCTAssertEqual(pass(view), [])
    }

    func testTeardownDisappearsEverything() {
        pass(build { tracked("a"); tracked("b") })
        log = []
        tracker.teardown().run()
        XCTAssertEqual(log, ["disappear a", "disappear b"])
        log = []
        tracker.teardown().run()
        XCTAssertEqual(log, [])
    }

    func testNilIdentityIsNotRegistered() {
        XCTAssertFalse(tracker.registerAppear({}, for: nil))
        XCTAssertFalse(tracker.registerDisappear({}, for: nil))
    }

    func testOrderIsTreeOrder() {
        let paths: [ViewPath] = [ViewPath([.child(10)]), ViewPath([.child(2)]), ViewPath([.child(2), .child(0)])]
        let sorted = paths.map { ViewIdentity(path: $0, type: Text.self) }
            .sorted(by: ViewAppearanceTracker.order)
            .map(\.path.description)
        XCTAssertEqual(sorted, ["/2", "/2/0", "/10"])
    }
}

// Lets the test renderer read the lifecycle modifiers generically.
private protocol _AppearProbe { var probeAction: () -> Void { get }; var probeContent: any View { get } }
private protocol _DisappearProbe { var probeAction: () -> Void { get }; var probeContent: any View { get } }
extension OnAppearView: _AppearProbe {
    var probeAction: () -> Void { action }
    var probeContent: any View { content }
}
extension OnDisappearView: _DisappearProbe {
    var probeAction: () -> Void { action }
    var probeContent: any View { content }
}
