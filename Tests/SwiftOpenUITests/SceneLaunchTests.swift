import XCTest
@testable import SwiftOpenUI

/// Which windows open when an app starts. The expected results are SwiftUI's,
/// measured on macOS 27.3.1, except where a test says otherwise.
final class SceneLaunchTests: XCTestCase {
    private func group(_ name: String) -> WindowGroup<Text> { WindowGroup(name) { Text(name) } }

    private func window(_ name: String, _ behavior: WindowLaunchBehavior = .automatic) -> Window<Text> {
        Window(name, id: name) { Text(name) }.defaultLaunchBehavior(behavior)
    }

    private let menu = MenuBarExtra("M", image: "m") { Button("Quit") {} }

    private func opened(_ root: some Scene) -> [String] {
        appScenes(in: root).filter(\.opensAtLaunch).map {
            ($0.scene as? WindowGroup<Text>)?.title ?? ($0.scene as? Window<Text>)?.title ?? "?"
        }
    }

    func testOnlyTheFirstSceneOpens() {
        XCTAssertEqual(opened(group("G")), ["G"])
        XCTAssertEqual(opened(TupleScene(group("G"), window("W"))), ["G"])
        XCTAssertEqual(opened(TupleScene(window("W"), group("G"))), ["W"])
        XCTAssertEqual(opened(TupleScene(window("W1"), window("W2"))), ["W1"])
        XCTAssertEqual(opened(TupleScene(group("G1"), group("G2"))), ["G1"])
    }

    func testPresentedWindowsOpenInsteadOfTheFirst() {
        XCTAssertEqual(opened(TupleScene(group("G"), window("W", .presented))), ["W"])
        XCTAssertEqual(
            opened(TupleScene(group("G"), TupleScene(window("W1", .presented), window("W2", .presented)))),
            ["W1", "W2"])
        XCTAssertEqual(
            opened(TupleScene(window("W1", .suppressed), TupleScene(window("W2", .presented), group("G")))), ["W2"])
    }

    func testNothingOpensWhenTheFirstSceneDoesNot() {
        XCTAssertEqual(opened(menu), [])
        XCTAssertEqual(opened(TupleScene(menu, window("W"))), [])
        XCTAssertEqual(opened(TupleScene(window("W1", .suppressed), window("W2"))), [])
    }

    /// Not as in SwiftUI, where nothing opens: a WindowGroup can't be opened
    /// later here.
    func testAWindowGroupOpensWhereNothingElseDoes() {
        XCTAssertEqual(opened(TupleScene(menu, group("G"))), ["G"])
        XCTAssertEqual(opened(TupleScene(menu, TupleScene(window("W"), group("G")))), ["G"])
        XCTAssertEqual(opened(TupleScene(window("W", .suppressed), group("G"))), ["G"])
    }

    /// As in SwiftUI: openWindow can open this one.
    func testAWindowGroupWithAnIDWaitsForOpenWindow() {
        let group = WindowGroup("G", id: "g") { Text("G") }.defaultWindowSize(width: 200, height: 100)
        XCTAssertEqual(opened(TupleScene(group, window("W"))), ["G"])
        XCTAssertEqual(opened(TupleScene(window("W"), group)), ["W"])
        XCTAssertEqual(opened(TupleScene(menu, group)), [])
        XCTAssertEqual(opened(TupleScene(menu, TupleScene(group, self.group("without")))), ["without"])
    }

    func testEachWindowOfAGroupHasItsOwnState() {
        struct Counter: View {
            @State var count = 0
            var body: some View { Text("\(count)") }
        }
        let group = WindowGroup("G", id: "g") { Counter() }.windowSizing(.content)
        let (first, second) = (group.content, group.content)
        first.count = 1
        XCTAssertEqual([first.count, second.count], [1, 0])
    }

    func testScenesOfACustomSceneAreInItsPlace() {
        struct Both: Scene {
            var body: some Scene {
                Window("In1", id: "In1") { Text("1") }
                Window("In2", id: "In2") { Text("2") }
            }
        }
        let root = TupleScene(Both(), group("G"))
        XCTAssertEqual(opened(root), ["In1"])
        XCTAssertEqual(appScenes(in: root).map(\.path), ["0.0.0", "0.0.1", "0.1"])
        XCTAssertEqual(appScenes(in: group("G")).map(\.path), ["0"])
    }
}
