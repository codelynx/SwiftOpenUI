import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

/// Presentations across parent rebuilds (follow-up to #230 / #231). Web
/// draws them in the page, inside the presenting view, so a rebuild can't
/// open a second window; these guard the bookkeeping around them. The DOM
/// behaviour (one presentation, isPresented kept, text kept, onDismiss once)
/// is checked in Chrome: see the PR.
final class WebPresentationRebuildTests: XCTestCase {

    private struct Sheet {}
    private struct Other {}

    /// One pass of `lifecycle` rendering sheets of type `Sheet` at `paths`;
    /// returns their keys.
    private func pass(_ lifecycle: WebLifecycle, at paths: [ViewPath]) -> [AnyHashable] {
        lifecycle.recorder.beginPass()
        var counter = 0
        let keys = paths.map { path in
            withViewPath(path) {
                webSheetKey(recorder: lifecycle.recorder, type: Sheet.self) {
                    defer { counter += 1 }
                    return counter
                }
            }
        }
        _ = lifecycle.commit(lifecycle.recorder.endPass())
        return keys
    }

    /// A sheet's key is its identity: inserting another sheet above it
    /// doesn't change it. (By order, the presented sheet's key moved, and
    /// its onDismiss fired while it stayed open.)
    func testInsertedSheetAboveKeepsTheKey() {
        let lifecycle = WebLifecycle()
        let presented = ViewPath([.child(3)])
        let before = pass(lifecycle, at: [presented])
        let after = pass(lifecycle, at: [ViewPath([.child(2), .branch(0)]), presented])
        XCTAssertEqual(after[1], before[0])
        XCTAssertNotEqual(after[0], before[0])
    }

    /// Rendered outside a pass, a sheet falls back to its order.
    func testOutsideAPassKeyIsTheOrder() {
        var next = 5
        let key = webSheetKey(recorder: nil, type: Sheet.self) { defer { next += 1 }; return next }
        XCTAssertEqual(key, AnyHashable(5))
        XCTAssertEqual(next, 6)
    }

    /// onDismiss runs for a sheet that presented and no longer does, and
    /// for nothing else.
    func testDismissedSheets() {
        var calls: [String] = []
        let a: AnyHashable = "a", b: AnyHashable = "b"
        let previous: [AnyHashable: (() -> Void)?] = [a: { calls.append("a") }, b: { calls.append("b") }]

        // Both still presenting (rebuilds): nothing.
        webDismissedSheets(previous: previous, current: previous).forEach { $0() }
        XCTAssertEqual(calls, [])

        // a dismissed: a's onDismiss once.
        webDismissedSheets(previous: previous, current: [b: previous[b]!]).forEach { $0() }
        XCTAssertEqual(calls, ["a"])

        // A sheet without onDismiss: nothing to call.
        XCTAssertTrue(webDismissedSheets(previous: [a: nil], current: [:]).isEmpty)
    }

    // MARK: - The presenting view goes away

    private struct Presenter: View { var body: some View { Text("") } }

    /// One pass of `lifecycle`: `build`, then its actions run.
    private func build(_ lifecycle: WebLifecycle, _ build: () -> Void) {
        lifecycle.beginPass()
        build()
        lifecycle.commit(lifecycle.recorder.endPass()).run()
    }

    /// A stateful view that presents a sheet and is removed: onDismiss runs,
    /// once. A parent's rebuild that only builds it again doesn't run it.
    func testOnDismissRunsOnceWhenThePresenterGoes() {
        var calls: [String] = []
        let parent = WebLifecycle()
        func child() {
            let child = parent.adoptChild(Presenter())!
            build(child) { child.presentedSheets = ["sheet": { calls.append("dismiss") }] }
        }
        build(parent, child)
        build(parent, child)
        XCTAssertEqual(calls, [])
        build(parent) {}
        XCTAssertEqual(calls, ["dismiss"])
        build(parent) {}
        _ = parent.teardown()
        XCTAssertEqual(calls, ["dismiss"])
    }

    /// Sheet B opened by a stateful view in sheet A, and A closes: both
    /// onDismiss run, B's first, then onDisappear, as in SwiftUI.
    func testClosingASheetDismissesTheOnesInsideFirst() {
        var calls: [String] = []
        let parent = WebLifecycle()
        build(parent) {
            parent.presentedSheets = ["a": { calls.append("a") }]
            let inA = parent.adoptChild(Presenter())!
            build(inA) {
                inA.presentedSheets = ["b": { calls.append("b") }]
                inA.appearance.registerDisappear({ calls.append("disappear") }, for: inA.recorder.record(Text.self))
                let inB = inA.adoptChild(Presenter())!
                build(inB) { inB.presentedSheets = ["c": { calls.append("c") }, "none": nil] }
            }
        }
        build(parent) {}
        XCTAssertEqual(calls, ["c", "b", "a", "disappear"])
    }

    func testModalsDoNotInheritWhatHidesTheirPresenter() {
        XCTAssertTrue(webModalCSS.contains("visibility: visible;"))
        XCTAssertTrue(webModalCSS.contains("pointer-events: auto;"))
    }

    /// A popover's click listener: a click inside does nothing, one
    /// outside dismisses, and a listener whose popover left the page (a
    /// rebuild replaced it) stops without touching isPresented.
    func testPopoverClickAction() {
        XCTAssertEqual(webPopoverClickAction(connected: true, inside: true), .ignore)
        XCTAssertEqual(webPopoverClickAction(connected: true, inside: false), .dismiss)
        XCTAssertEqual(webPopoverClickAction(connected: false, inside: false), .detach)
        XCTAssertEqual(webPopoverClickAction(connected: false, inside: true), .detach)
    }
}
