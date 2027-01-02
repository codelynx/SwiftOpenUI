import XCTest
@testable import SwiftOpenUI
@testable import BackendAndroid

/// #469: `dismiss()` in a sheet closes it. Kotlin calls a tapped node's
/// action after rendering has restored the environment, so the action must
/// see the one its view was rendered in.
final class AndroidSheetDismissTests: XCTestCase {
    private struct SheetBody: View {
        @SwiftOpenUI.Environment(\.dismiss) var dismiss
        var body: some View {
            VStack {
                Button("Close") { dismiss() }
                Button("Twice") { dismiss(); dismiss() }
                Text("Tap").onTapGesture { dismiss() }
                Text("Hold").onLongPressGesture { dismiss() }
            }
        }
    }
    private struct Item: Identifiable { let id: Int }

    private var outerDismissals = 0
    private var log: [String] = []

    override func setUp() {
        super.setUp()
        androidBeginRenderPass()
        androidCurrentHost = nil
        setCurrentEnvironment(nil)
    }

    override func tearDown() {
        setCurrentEnvironment(nil)
        super.tearDown()
    }

    /// Render `view` in an environment with a dismiss action of its own, then
    /// leave it, as a tap comes later.
    private func render<V: View>(_ view: V) -> RenderNode {
        androidBeginRenderPass()
        var env = EnvironmentValues()
        env.dismiss = DismissAction { self.outerDismissals += 1 }
        setCurrentEnvironment(env)
        let node = androidRenderView(view)
        getCurrentEnvironment().dismiss()
        XCTAssertEqual(outerDismissals, 1, "the sheet's dismiss leaked out of its content")
        outerDismissals = 0
        setCurrentEnvironment(nil)
        return node
    }

    private func find(_ node: RenderNode, _ matches: (RenderNode) -> Bool) -> RenderNode? {
        if matches(node) { return node }
        for child in node.children {
            if let found = find(child, matches) { return found }
        }
        return nil
    }

    private func tap(_ label: String, in node: RenderNode, line: UInt = #line) throws {
        let target = try XCTUnwrap(find(node) { $0.props["label"] == label || $0.props["content"] == label }, line: line)
        let gesture = (target.props["taps"] ?? target.props["longPress"])?.split(separator: ":").last.flatMap { Int64($0) }
        try XCTUnwrap(androidButtonActions[gesture ?? target.id], line: line)()
    }

    private static let labels = ["Close", "Twice", "Tap", "Hold"]

    func testDismissClosesASheet() throws {
        for label in Self.labels {
            let shown = State(wrappedValue: true)
            log = []
            let node = render(Text("Main").sheet(isPresented: shown.projectedValue,
                                                 onDismiss: { self.log.append("dismissed, shown \(shown.wrappedValue)") }) { SheetBody() })
            try tap(label, in: node)
            XCTAssertEqual(log, ["dismissed, shown false"], label)
            XCTAssertEqual(outerDismissals, 0, label)
        }
    }

    func testDismissClosesAnItemSheet() throws {
        for label in Self.labels {
            let item = State<Item?>(wrappedValue: Item(id: 7))
            log = []
            let node = render(Text("Main").sheet(item: item.projectedValue,
                                                 onDismiss: { self.log.append("dismissed, item \(item.wrappedValue?.id ?? 0)") }) { _ in SheetBody() })
            try tap(label, in: node)
            XCTAssertEqual(log, ["dismissed, item 0"], label)
            XCTAssertEqual(outerDismissals, 0, label)
        }
    }

    /// Each sheet's content closes its own sheet.
    func testDismissInANestedSheetClosesTheInnerOne() throws {
        let outer = State(wrappedValue: true), inner = State(wrappedValue: true)
        let node = render(Text("Main").sheet(isPresented: outer.projectedValue) {
            Text("Outer").sheet(isPresented: inner.projectedValue) { SheetBody() }
        })
        try tap("Close", in: node)
        XCTAssertFalse(inner.wrappedValue)
        XCTAssertTrue(outer.wrappedValue)
    }

    /// onDismiss belongs to the presenting view, so `dismiss` there is the
    /// presenter's own.
    func testOnDismissRunsInThePresentersEnvironment() throws {
        let shown = State(wrappedValue: true)
        let node = render(Text("Main").sheet(isPresented: shown.projectedValue,
                                             onDismiss: { getCurrentEnvironment().dismiss() }) { SheetBody() })
        try tap("Close", in: node)
        XCTAssertEqual(outerDismissals, 1)
    }

    /// A swipe or a tap outside, which Kotlin reports on the sheet's node.
    func testKotlinsDismissalStillCloses() throws {
        let shown = State(wrappedValue: true)
        let node = render(Text("Main").sheet(isPresented: shown.projectedValue,
                                             onDismiss: { self.log.append("dismissed") }) { SheetBody() })
        let sheet = try XCTUnwrap(find(node) { $0.type == "sheet" })
        let action = try XCTUnwrap(androidButtonActions[sheet.id])
        action()
        action()
        XCTAssertFalse(shown.wrappedValue)
        XCTAssertEqual(log, ["dismissed"])
    }

    func testAlertButtonAndDragSeeTheirRenderEnvironment() throws {
        let shown = State(wrappedValue: true)
        let dismiss = { getCurrentEnvironment().dismiss() }
        let node = render(Text("Main")
            .onDrag(onChanged: { _ in dismiss() }, onEnded: { _ in dismiss() })
            .alert("Title", isPresented: shown.projectedValue, actions: [AlertButton("OK") { dismiss() }], message: ""))
        try tap("OK", in: node)
        XCTAssertEqual(outerDismissals, 1)
        let drag = try XCTUnwrap(androidDragGestures.values.first).handlers
        let value = DragGestureValue(startLocation: (x: 0, y: 0), location: (x: 1, y: 1), translation: (width: 1, height: 1))
        drag.onChanged?(value)
        drag.onEnded?(value)
        XCTAssertEqual(outerDismissals, 3)
    }
}
