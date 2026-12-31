import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

/// A custom view contributes every view in its body to its container on Web
/// (docs/proposals/multi-view-bodies.md): the parts that need no DOM. The
/// layouts and updates are checked in Chrome.
final class WebMultiViewBodyTests: XCTestCase {
    private final class Host: AnyViewHost {
        var rebuilds = 0
        func scheduleRebuild() { rebuilds += 1 }
        func suppressNextFocusRestore() {}
    }

    private let lifecycle = WebLifecycle()
    private let host = Host()

    /// The texts of a container's content in one pass of the host.
    private func pass<V: View>(_ content: V) -> [String]? {
        lifecycle.beginPass()
        defer { _ = lifecycle.commit(lifecycle.recorder.endPass()) }
        return layoutElements(of: content) { webBody(of: $0, lifecycle: self.lifecycle, host: self.host) }?
            .map { ($0.view as? Text)?.content ?? "?" }
    }

    func testStatefulViewsKeepTheirStateAndUpdateTheHost() {
        func content() -> (Pair, Pair, some View) {
            let x = Pair(name: "x"), y = Pair(name: "y")
            return (x, y, Group { x; y; Text("c") })
        }
        let first = content()
        XCTAssertEqual(pass(first.2), ["x0", "|", "y0", "|", "c"])
        first.1.n = 5
        XCTAssertEqual(host.rebuilds, 1)
        XCTAssertEqual(pass(content().2), ["x0", "|", "y5", "|", "c"])
    }

    /// Outside a pass nothing would update a stateful view that is split, so
    /// it stays whole, with a host of its own.
    func testOutsideAPass() {
        XCTAssertNil(webBody(of: Pair(name: "x"), lifecycle: nil, host: nil))
        XCTAssertNotNil(webBody(of: Two(), lifecycle: nil, host: nil))
    }

    func testViewsWithARendererStayWhole() {
        XCTAssertNil(webBody(of: VStack { Text("a") }, lifecycle: lifecycle, host: host))
        XCTAssertNil(webBody(of: Group { Text("a") }, lifecycle: lifecycle, host: host))
    }

    func testDescriptionsMatch() {
        XCTAssertEqual(webDescribeView(HStack { Two(); Text("c") }).children.map(\.typeName), ["Text", "Text", "Text"])
        XCTAssertEqual(webDescribeView(VStack { Two().padding(4) }).children.count, 2)
    }

    func testGrid() {
        let grid = Grid { Rows(); GridRow { Two(); Text("c") } }
        let rows = webGridRows(of: grid.content)
        XCTAssertEqual(rows.map { $0.cells?.count }, [2, nil, 3])
        XCTAssertEqual(webGridColumnCount(cells: rows.map(\.cells)), 3)
        XCTAssertEqual(webGridCells(of: Group { Two(); Text("c") }).count, 3)
    }
}

private struct Two: View { @ViewBuilder var body: some View { Text("a"); Text("b") } }
private struct Rows: View { @ViewBuilder var body: some View { GridRow { Text("a"); Text("b") }; Divider() } }
private struct Pair: View {
    let name: String
    @SwiftOpenUI.State var n = 0
    @ViewBuilder var body: some View { Text("\(name)\(n)"); Text("|") }
}
