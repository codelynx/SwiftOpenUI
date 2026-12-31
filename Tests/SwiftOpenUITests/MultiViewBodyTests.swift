import XCTest
@testable import SwiftOpenUI

/// A custom view contributes every view in its body to its container, as
/// measured in SwiftUI (docs/proposals/multi-view-bodies.md).
final class MultiViewBodyTests: XCTestCase {
    private var evaluated: [String] = []

    override func setUp() {
        super.setUp()
        evaluated = []
    }

    private func body(of view: any View) -> (any View)? {
        func body<V: View>(_ v: V) -> (any View)? {
            if v is Drawn { return nil }
            evaluated.append(String(String(describing: V.self).prefix { $0 != "<" }))
            return v.body
        }
        return body(view)
    }

    private func describe(_ view: any View) -> String {
        if let text = view as? Text { return text.content }
        if let any = view as? AnyView { return describe(any.wrapped) }
        if let content = view as? _ViewModifierContent<AddsOne> { return describe(content.wrapped) }
        if let padded = view as? any _DistributableModifierView, !(padded is any TransparentMultiChildView) {
            return "+" + describe(padded._distributableContent)
        }
        if isGridRow(view) { return "row(\(gridRowCells(of: view, bodies: body)!.map { describe($0.view) }.joined(separator: " ")))" }
        return String(String(describing: type(of: view)).prefix { $0 != "<" })
    }

    /// The views in a container, space separated; "one" for a single view.
    private func views<V: View>(keepingRows: Bool = false, @ViewBuilder _ content: () -> V) -> String {
        guard let elements = layoutElements(of: content(), keepingRows: keepingRows, bodies: body) else { return "one" }
        XCTAssertEqual(Set(elements.map(\.path)).count, elements.count, "each view has its own path")
        return elements.map { describe($0.view) }.joined(separator: " ")
    }

    func testAViewContributesItsBodysViews() {
        XCTAssertEqual(views { Two(); Text("c") }, "a b c")
        XCTAssertEqual(views { StatefulTwo(); Text("c") }, "a b c")
        XCTAssertEqual(views { Two() }, "a b")
        XCTAssertEqual(views { Nested(); Text("c") }, "a b n c")
        XCTAssertEqual(views { Rows(count: 3); Text("c") }, "0 1 2 c")
        XCTAssertEqual(views { Group { Two() }; ForEach([1, 2], id: \.self) { _ in Two() } }, "a b a b a b")
        XCTAssertEqual(views { AnyView(Two()); InAnyView(); Text("c") }, "a b a b c")
        XCTAssertEqual(views { Tree(depth: 2) }, "2 1 0")
    }

    func testNoViews() {
        XCTAssertEqual(views { Text("a"); Nothing(); Rows(count: 0); If(shown: false); EmptyView(); Text("c") }, "a c")
        XCTAssertEqual(views { Text("a"); Nothing().padding(2); Text("c") }, "a c")
        XCTAssertEqual(views { If(shown: true); Text("c") }, "a c")
    }

    func testModifiersApplyToEachView() {
        XCTAssertEqual(views { Two().padding(2); Text("c") }, "+a +b c")
        XCTAssertEqual(views { PaddedTwo().padding(2); Text("c") }, "++a ++b c")
        XCTAssertEqual(views { AnyView(Two()).padding(2) }, "+a +b")
    }

    /// Its body runs once, with all the views as its content.
    func testCustomModifiers() {
        XCTAssertEqual(views { Two().modifier(Pads()); Text("c") }, "+a +b c")
        XCTAssertEqual(evaluated, ["ModifiedContent", "Two"])
        XCTAssertEqual(views { Two().modifier(AddsOne()); Text("c") }, "a b extra c")
        XCTAssertEqual(views { Text("a").modifier(AddsOne()); Text("c") }, "a extra c")
        XCTAssertEqual(views { Two().modifier(Stacks()) }, "one")
        XCTAssertEqual(views { Text("a").modifier(Pads()) }, "one")
    }

    /// A view whose body is one view is one view, and isn't evaluated.
    func testOneView() {
        XCTAssertEqual(views { One() }, "one")
        XCTAssertEqual(views { One(); Text("c") }, "One c")
        XCTAssertEqual(views { OneInGroup(); EitherOne(first: true); EitherOne(first: false) }, "OneInGroup EitherOne EitherOne")
        XCTAssertEqual(views { EitherTwo(two: true); EitherTwo(two: false) }, "a b c")
        XCTAssertEqual(evaluated, ["EitherTwo", "Two", "EitherTwo"])
        evaluated = []
        XCTAssertEqual(views { ForEach(0..<1000) { _ in One() } }.split(separator: " ").count, 1000)
        XCTAssertEqual(evaluated, [])
    }

    func testGrid() {
        XCTAssertEqual(views(keepingRows: true) { TwoRows(); GridRow { Two(); Text("c") } }, "row(a b) row(c d) row(a b c)")
        XCTAssertEqual(views(keepingRows: true) { OneRow(); Two() }, "row(a b) a b")
        XCTAssertEqual(views { OneRow(); Text("c") }, "a b c")
        func cells<V: View>(_ row: V) -> [String]? { gridRowCells(of: row, bodies: body)?.map { describe($0.view) } }
        XCTAssertEqual(cells(GridRow { Two(); Text("c") }.padding(2)), ["+a", "+b", "+c"])
        XCTAssertEqual(cells(AnyView(GridRow { Two() })), ["a", "b"])
        XCTAssertNil(cells(Two()))
    }

    /// A view that a backend draws itself stays whole.
    func testDrawnViews() {
        XCTAssertEqual(views { Drawn() }, "one")
        XCTAssertEqual(views { Drawn().padding(2); Text("c") }, "+Drawn c")
    }

    /// Each body is evaluated once, at its view's path.
    func testBodiesAreEvaluatedOnceAtTheirPath() {
        let recorder = ViewPassRecorder()
        var identities: [ViewIdentity] = []
        recorder.beginPass()
        _ = layoutElements(of: Group { Two(); Two(); ForEach([7, 8], id: \.self) { _ in Two().padding(2) } }) { view in
            func record<V: View>(_ v: V) -> any View { identities.append(recorder.record(V.self)!); return v.body }
            return record(view)
        }
        _ = recorder.endPass()
        XCTAssertEqual(identities.count, 4)
        XCTAssertEqual(Set(identities).count, 4)
    }

    /// Without an evaluator, a custom view is one view.
    func testNotSplitWithoutAnEvaluator() {
        XCTAssertNil(layoutElements(of: Two()))
        XCTAssertEqual(layoutElements(of: Group { Two(); Text("c") })?.count, 2)
    }
}

private struct Two: View { @ViewBuilder var body: some View { Text("a"); Text("b") } }
private struct StatefulTwo: View { @SwiftOpenUI.State var n = 0; @ViewBuilder var body: some View { Text("a"); Text("b") } }
private struct Nested: View { @ViewBuilder var body: some View { StatefulTwo(); Text("n") } }
private struct Rows: View { let count: Int; var body: some View { ForEach(Array(0..<count), id: \.self) { Text("\($0)") } } }
private struct InAnyView: View { var body: some View { AnyView(Two()) } }
private struct Tree: View {
    let depth: Int
    @ViewBuilder var body: some View { Text("\(depth)"); if depth > 0 { AnyView(Tree(depth: depth - 1)) } }
}
private struct Nothing: View { var body: some View { EmptyView() } }
private struct If: View { let shown: Bool; @ViewBuilder var body: some View { if shown { Text("a") } } }
private struct PaddedTwo: View { var body: some View { Two().padding(1) } }
private struct Pads: ViewModifier { func body(content: Content) -> some View { content.padding(10) } }
private struct AddsOne: ViewModifier { @ViewBuilder func body(content: Content) -> some View { content; Text("extra") } }
private struct Stacks: ViewModifier { func body(content: Content) -> some View { VStack { content } } }
private struct One: View { var body: some View { VStack { Text("a"); Text("b") } } }
private struct OneInGroup: View { var body: some View { Group { VStack { Text("a") } }.padding(1) } }
private struct EitherOne: View { let first: Bool; @ViewBuilder var body: some View { if first { Text("a") } else { Text("b") } } }
private struct EitherTwo: View { let two: Bool; @ViewBuilder var body: some View { if two { Two() } else { Text("c") } } }
private struct TwoRows: View {
    @ViewBuilder var body: some View { GridRow { Text("a"); Text("b") }; GridRow { Text("c"); Text("d") } }
}
private struct OneRow: View { var body: some View { GridRow { Text("a"); Text("b") } } }
private struct Drawn: View { @ViewBuilder var body: some View { Text("a"); Text("b") } }
