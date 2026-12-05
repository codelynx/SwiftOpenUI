import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

/// Which scene a page shows at startup. A page has one window (#app): the
/// first WindowGroup gets it, as SwiftUI on macOS opens only the first
/// scene's window at launch.
final class WebSceneTests: XCTestCase {

    private func actions(_ scene: any SwiftOpenUI.Scene) -> [WebStartupAction] {
        webStartupActions(webLeafScenes(scene).map(webStartupKind))
    }

    /// ParityCommands: a WindowGroup (with .commands) and a Window.
    func testWindowGroupAndWindowShowsTheWindowGroup() {
        let scene = TupleScene(
            WindowGroup("Main") { Text("main") }.commands { CommandGroup(replacing: .newItem) { CommandMenuItem("Item") {} } },
            SwiftOpenUI.Window("Secondary", id: "secondary") { Text("secondary") })
        XCTAssertEqual(actions(scene), [.render, .notShownAtLaunch])
    }

    func testOnlyTheFirstWindowGroupIsShown() {
        let scene = TupleScene(WindowGroup("A") { Text("a") }, WindowGroup("B") { Text("b") })
        XCTAssertEqual(actions(scene), [.render, .skipExtraWindowGroup])
    }

    /// The WindowGroup is shown even when a Window comes first.
    func testWindowBeforeWindowGroup() {
        let scene = TupleScene(
            SwiftOpenUI.Window("Secondary", id: "secondary") { Text("secondary") },
            WindowGroup("Main") { Text("main") })
        XCTAssertEqual(actions(scene), [.notShownAtLaunch, .render])
    }

    /// Nested TupleScenes are walked in order.
    func testNestedTupleScenes() {
        let scene = TupleScene(
            TupleScene(WindowGroup("A") { Text("a") }, SwiftOpenUI.Window("W", id: "w") { Text("w") }),
            WindowGroup("B") { Text("b") })
        XCTAssertEqual(actions(scene), [.render, .notShownAtLaunch, .skipExtraWindowGroup])
    }

    func testSingleWindowGroupUnchanged() {
        XCTAssertEqual(actions(WindowGroup("Main") { Text("main") }), [.render])
    }
}
