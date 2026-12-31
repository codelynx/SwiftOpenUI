import XCTest
@testable import SwiftOpenUI
@testable import BackendAndroid

/// Pages of a NavigationStack, opened and closed as Kotlin does it: by the
/// id of the button tapped.
final class AndroidNavigationTests: XCTestCase {
    private var host: AndroidViewHost!
    private var root: RenderNode!

    override func setUp() {
        super.setUp()
        actions = [:]
        pageCounter = nil
    }

    private func show<V: View>(_ view: V) {
        host = AndroidViewHost { [unowned self] in
            root = androidRenderView(view)
            return ""
        }
        _ = host.render()
    }

    private func rebuildIfNeeded() {
        guard host.needsRebuild else { return }
        host.needsRebuild = false
        host.rebuild()
    }

    private func allNodes(_ node: RenderNode) -> [RenderNode] { [node] + node.children.flatMap(allNodes) }
    private var texts: [String] { allNodes(root).filter { $0.type == "text" }.compactMap { $0.props["content"] } }
    private var stack: RenderNode { allNodes(root).first { $0.type == "navigationStack" }! }

    private func tap(_ label: String, at index: Int = 0, line: UInt = #line) {
        let links = allNodes(root).filter { $0.type == "navigationLink" && $0.props["label"] == label }
        guard links.indices.contains(index) else { return XCTFail("no link \(label)", line: line) }
        androidButtonActions[links[index].id]?()
        rebuildIfNeeded()
    }

    private func back(line: UInt = #line) {
        guard let id = stack.props["backNodeId"].flatMap(Int64.init) else { return XCTFail("no back button", line: line) }
        androidButtonActions[id]?()
        rebuildIfNeeded()
    }

    func testLinkWithoutAPath() {
        show(NavigationStack { NavigationLink("go", title: "Page") { Text("page") }.navigationTitle("Root") })
        XCTAssertNil(stack.props["showBack"])
        tap("go")
        XCTAssertEqual(texts, ["page"])
        XCTAssertEqual(stack.props["destTitle"], "Page")
        back()
        XCTAssertEqual(texts, [])
        XCTAssertEqual(stack.props["title"], "Root")
        XCTAssertNil(stack.props["showBack"])
        tap("go")
        XCTAssertEqual(texts, ["page"])
    }

    /// A page opened from a page, and each page's own title.
    func testPagesInPages() {
        show(NavigationStack {
            NavigationLink("one") {
                NavigationLink("two") { Text("second").navigationTitle("Second") }
                Text("first")
            }
        })
        tap("one")
        tap("two")
        XCTAssertEqual(texts, ["second"])
        XCTAssertEqual(stack.props["destTitle"], "Second")
        back()
        XCTAssertEqual(texts, ["first"])
        XCTAssertEqual(stack.props["destTitle"], "one")
        back()
        XCTAssertNil(stack.props["showBack"])
    }

    func testLinksWithTheSameTitle() {
        show(NavigationStack {
            VStack { ForEach([1, 2], id: \.self) { i in NavigationLink("open") { Text("page \(i)") } } }
        })
        tap("open", at: 1)
        XCTAssertEqual(texts, ["page 2"])
        back()
        tap("open", at: 0)
        XCTAssertEqual(texts, ["page 1"])
    }

    func testValueLinks() {
        show(NavigationStack {
            VStack { ForEach([1, 2], id: \.self) { NavigationLink("open", value: $0) } }
                .navigationDestination(for: Int.self) { Text("number \($0)") }
        })
        tap("open", at: 1)
        XCTAssertEqual(texts, ["number 2"])
        back()
        XCTAssertNil(stack.props["showBack"])
    }

    /// An open page shows new values, keeps its state, and stays when its
    /// link's row moves or goes.
    func testAnOpenPageAcrossRebuilds() {
        show(Rows())
        tap("row 2")
        XCTAssertEqual(texts, ["row 2 v0", "count 0"])
        pageCounter?.wrappedValue = 5
        rebuildIfNeeded()
        XCTAssertEqual(texts, ["row 2 v0", "count 5"])
        for (action, version) in [("version", 1), ("insert", 1), ("remove", 1)] {
            actions[action]?()
            rebuildIfNeeded()
            XCTAssertEqual(texts, ["row 2 v\(version)", "count 5"], action)
        }
        back()
        XCTAssertNil(stack.props["showBack"])
        XCTAssertEqual(allNodes(root).filter { $0.type == "navigationLink" }.map { $0.props["label"] }, ["row 0", "row 1"])
    }

    /// A stack that goes away forgets its pages.
    func testAStackThatGoesForgetsItsPages() {
        show(ComingAndGoing())
        tap("go")
        XCTAssertEqual(texts, ["page"])
        for _ in 0..<2 { actions["toggle"]?(); rebuildIfNeeded() }
        XCTAssertNil(stack.props["showBack"])
    }

    /// The root's title, with a destination before or after it.
    func testTheRootsTitle() {
        let root = Text("root")
        show(NavigationStack { root.navigationTitle("A").navigationDestination(for: Int.self) { Text("\($0)") } })
        XCTAssertEqual(stack.props["title"], "A")
        show(NavigationStack { root.navigationDestination(for: Int.self) { Text("\($0)") }.navigationTitle("B") })
        XCTAssertEqual(stack.props["title"], "B")
    }

    func testTheAppsPathFollows() {
        show(WithPath())
        tap("closure")
        XCTAssertEqual(texts, ["closure page 1"])
        back()
        actions["push"]?()
        rebuildIfNeeded()
        XCTAssertEqual(texts, ["number 7 of 1"])
        actions["pop"]?()
        rebuildIfNeeded()
        XCTAssertEqual(texts, ["depth 0"])
    }
}

private var actions: [String: () -> Void] = [:]
private var pageCounter: Binding<Int>?

private struct Rows: View {
    @SwiftOpenUI.State private var ids = [1, 2]
    @SwiftOpenUI.State private var version = 0
    var body: some View {
        actions["version"] = { version += 1 }
        actions["insert"] = { ids.insert(0, at: 0) }
        actions["remove"] = { ids.removeLast() }
        return NavigationStack {
            List { ForEach(ids, id: \.self) { i in NavigationLink("row \(i)") { Text("row \(i) v\(version)"); Counter() } } }
        }
    }
}

private struct Counter: View {
    @SwiftOpenUI.State private var count = 0
    var body: some View {
        if pageCounter == nil { pageCounter = $count }
        return Text("count \(count)")
    }
}

private struct ComingAndGoing: View {
    @SwiftOpenUI.State private var shown = true
    var body: some View {
        actions["toggle"] = { shown.toggle() }
        return VStack { if shown { NavigationStack { NavigationLink("go") { Text("page") } } } }
    }
}

private struct WithPath: View {
    @SwiftOpenUI.State private var path = NavigationPath()
    var body: some View {
        actions["push"] = { path.append(7) }
        actions["pop"] = { path.removeLast() }
        return NavigationStack(path: $path) {
            VStack {
                Text("depth \(path.count)")
                NavigationLink("closure") { Text("closure page \(path.count)") }
            }
            .navigationDestination(for: Int.self) { Text("number \($0) of \(path.count)") }
        }
    }
}
