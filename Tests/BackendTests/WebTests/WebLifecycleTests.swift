import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

/// #173 / #181 on Web: the parts of the host lifecycle that need no DOM.
final class WebLifecycleTests: XCTestCase {

    private struct Page: View { var body: some View { EmptyView() } }

    /// One pass of `parent` that renders a stateful child `view` at
    /// each of `paths`; returns the children's lifecycles.
    private func pass<V: View>(_ parent: WebLifecycle, _ view: V, at paths: [ViewPath]) -> (lifecycles: [WebLifecycle], actions: ViewAppearanceActions) {
        parent.recorder.beginPass()
        let children = paths.compactMap { path in withViewPath(path) { parent.adoptChild(view) } }
        return (children, parent.commit(parent.recorder.endPass()))
    }

    /// A child's own pass that renders one view with `onDisappear`.
    private func renderDisappear(in lifecycle: WebLifecycle, _ action: @escaping () -> Void) {
        lifecycle.recorder.beginPass()
        lifecycle.appearance.registerDisappear(action, for: lifecycle.recorder.record(String.self))
        _ = lifecycle.commit(lifecycle.recorder.endPass())
    }

    /// A parent rebuild hands the recreated child host the lifecycle the
    /// child had, so its views don't appear again.
    func testParentPassKeepsChildLifecycle() {
        let parent = WebLifecycle()
        let first = pass(parent, Page(), at: [ViewPath([.child(0)])]).lifecycles
        let second = pass(parent, Page(), at: [ViewPath([.child(0)])]).lifecycles
        XCTAssertEqual(first.count, 1)
        XCTAssertTrue(first[0] === second[0])
    }

    /// Outside the parent's pass there is no lifecycle to take over: the
    /// child host makes its own.
    func testNoChildLifecycleOutsideAPass() {
        XCTAssertNil(WebLifecycle().adoptChild(Page()))
    }

    /// A child the parent's pass no longer renders disappears: its views'
    /// onDisappear actions come with the parent's actions.
    func testDroppedChildDisappears() {
        let parent = WebLifecycle()
        let child = pass(parent, Page(), at: [ViewPath([.child(1)])]).lifecycles[0]
        var log: [String] = []
        renderDisappear(in: child) { log.append("child disappear") }

        let dropped = pass(parent, Page(), at: []).actions
        XCTAssertTrue(log.isEmpty, "runs when the actions run, not on commit")
        dropped.run()
        XCTAssertEqual(log, ["child disappear"])
        XCTAssertTrue(parent.children.isEmpty)
    }

    /// Pushed pages render at their own path (root .child(0), then
    /// .child(1), .child(2), …), so two pages of one type are two views:
    /// popping the top one disappears only it.
    func testPagesOfOneTypeAreDistinct() {
        let parent = WebLifecycle()
        let pages = pass(parent, Page(), at: [ViewPath([.child(1)]), ViewPath([.child(2)])]).lifecycles
        XCTAssertEqual(pages.count, 2)
        XCTAssertFalse(pages[0] === pages[1])
        var log: [String] = []
        renderDisappear(in: pages[0]) { log.append("page 1 disappear") }
        renderDisappear(in: pages[1]) { log.append("page 2 disappear") }

        pass(parent, Page(), at: [ViewPath([.child(1)])]).actions.run()
        XCTAssertEqual(log, ["page 2 disappear"])
    }

    /// #175: a group's expansion is kept while it's present, dropped when
    /// it goes away, and goes with a stateful child's lifecycle.
    func testRestorableStateFollowsThePasses() {
        let parent = WebLifecycle()
        let group = ViewPath([.child(0)])
        parent.recorder.beginPass()
        let identity = withViewPath(group) { parent.recorder.record(Bool.self) }
        _ = parent.commit(parent.recorder.endPass())
        parent.restorable.set(true, for: identity)

        parent.recorder.beginPass()
        _ = withViewPath(group) { parent.recorder.record(Bool.self) }
        _ = parent.commit(parent.recorder.endPass())
        XCTAssertEqual(parent.restorable.value(Bool.self, for: identity), true)

        parent.recorder.beginPass()
        _ = parent.commit(parent.recorder.endPass())
        XCTAssertNil(parent.restorable.value(Bool.self, for: identity))

        parent.restorable.set(true, for: identity)
        _ = parent.teardown()
        XCTAssertEqual(parent.restorable.count, 0)
    }

    /// #181: a push from the UI with a bound path writes the path first
    /// (the rebuild that schedules shows the page); replaying the path, or
    /// a stack without one, pushes directly.
    func testPushWritesPathFirstOnlyFromTheUIWithABoundPath() {
        XCTAssertTrue(webNavigationPushWritesPathFirst(hasPathBinding: true, isSyncing: false))
        XCTAssertFalse(webNavigationPushWritesPathFirst(hasPathBinding: true, isSyncing: true))
        XCTAssertFalse(webNavigationPushWritesPathFirst(hasPathBinding: false, isSyncing: false))
    }
}
