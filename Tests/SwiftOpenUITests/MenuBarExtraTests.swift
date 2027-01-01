import XCTest
@testable import SwiftOpenUI

private final class Counter {
    var count = 0
}

private struct CounterMenu: View {
    @Environment(Counter.self) var counter

    var body: some View {
        Button("Count \(counter.count)") { counter.count += 1 }
    }
}

private func shape(_ entries: [MenuEntry]) -> [String] {
    entries.map { entry in
        switch entry {
        case .item(let title, let isDisabled, _): return isDisabled ? "(\(title))" : title
        case .divider: return "---"
        case .submenu(let title, _, let children):
            return "\(title) > [\(shape(children).joined(separator: ", "))]"
        }
    }
}

final class MenuBarExtraTests: XCTestCase {
    func testStyle() {
        let extra = MenuBarExtra("App", image: "tray") { Button("Quit") {} }
        XCTAssertFalse(extra.isWindowStyle)
        XCTAssertFalse(extra.menuBarExtraStyle(.menu).isWindowStyle)
        XCTAssertFalse(extra.menuBarExtraStyle(.automatic).isWindowStyle)
        XCTAssertTrue(extra.menuBarExtraStyle(.window).isWindowStyle)
    }

    func testSystemImageIsKeptByTheModifiers() {
        let extra = MenuBarExtra("App", systemImage: "star.fill") { Button("Quit") {} }
            .menuBarExtraStyle(.window)
            .defaultWindowSize(width: 320, height: 480)
        XCTAssertEqual(extra.systemImage, "star.fill")
        XCTAssertTrue(extra.isWindowStyle)
        XCTAssertNil(MenuBarExtra("App", image: "tray") { Button("Quit") {} }.systemImage)
    }

    func testWindowKeepsSizeAndStaysClosedAtLaunch() {
        let window = MenuBarExtra("App", image: "tray") { Text("Hello") }
            .menuBarExtraStyle(.window)
            .defaultWindowSize(width: 320, height: 480)
            .window(scenePath: "0")
        XCTAssertEqual(window.title, "App")
        XCTAssertEqual(window.defaultWindowWidth, 320)
        XCTAssertEqual(window.defaultWindowHeight, 480)
        XCTAssertEqual(window.launchBehavior, .suppressed)
    }

    func testEntriesOfAViewTheAppComposed() {
        let counter = Counter()
        let content = CounterMenu().environment(counter)
        let entries = menuEntries(from: content)
        XCTAssertEqual(shape(entries), ["Count 0"])

        guard case .item(_, _, let action) = entries.first else { return XCTFail() }
        action()
        XCTAssertEqual(shape(menuEntries(from: content)), ["Count 1"])
    }

    func testEntriesInTheOrderWritten() {
        let entries = menuEntries(from: Group {
            Button("Open") {}
            Divider()
            Menu("More") { Button("About") {} }
            Button("Quit") {}.disabled(true)
        })
        XCTAssertEqual(shape(entries), ["Open", "---", "More > [About]", "(Quit)"])
    }
}
