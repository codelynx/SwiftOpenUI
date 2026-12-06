import XCTest
@testable import SwiftOpenUI

// #5: a modifier on list content (ForEach, Group, a builder block, if/else)
// applies to each element, as in SwiftUI. See
// docs/proposals/modifier-distribution.md.

private struct Highlight: ViewModifier {
    func body(content: Content) -> some View { content.padding(2) }
}

final class ModifierDistributionTests: XCTestCase {
    private func typeNames(_ views: [any View]) -> [String] {
        views.map { String(describing: type(of: $0)) }
    }

    /// The issue's snippet: one statement, a bordered ForEach.
    func testBorderedForEachInVStackGivesOneBorderPerRow() {
        let stack = VStack {
            ForEach(1..<5) { i in Text("Child \(i)") }
                .border(Color.red)
        }
        XCTAssertEqual(stack.children.count, 4)
        XCTAssertTrue(stack.children.allSatisfy { $0 is BorderView<Text> })
        let texts = stack.children.compactMap { ($0 as? BorderView<Text>)?.content.content }
        XCTAssertEqual(texts, ["Child 1", "Child 2", "Child 3", "Child 4"])
    }

    /// Elements keep the ForEach element paths: the modifier adds none.
    func testElementsKeepTheirPaths() throws {
        let view = ForEach(["a", "b"], id: \.self) { Text($0) }.border(Color.red)
        let elements = try XCTUnwrap(listElements(of: view))
        XCTAssertEqual(elements.map(\.path), [ViewPath([.element(AnyHashable("a"))]),
                                              ViewPath([.element(AnyHashable("b"))])])
        XCTAssertEqual(identifiedChildren(of: view).map(\.path), elements.map(\.path))
    }

    /// Among other statements, the builder splices the modified list, with
    /// statement-prefixed paths.
    func testModifiedListSplicesAmongStatements() {
        let stack = VStack {
            Text("head")
            ForEach(["a", "b"], id: \.self) { Text($0) }.padding(4)
        }
        XCTAssertEqual(typeNames(stack.children), ["Text", "PaddedView<Text>", "PaddedView<Text>"])
        let list = stack.content as! ViewList
        XCTAssertEqual(list.childPaths, [ViewPath([.child(0)]),
                                         ViewPath([.child(1), .element(AnyHashable("a"))]),
                                         ViewPath([.child(1), .element(AnyHashable("b"))])])
    }

    /// Modifiers stack, innermost first.
    func testNestedModifiersWrapEachElement() {
        let stack = HStack {
            ForEach(0..<3) { Text("\($0)") }.padding(4).border(Color.blue)
        }
        XCTAssertEqual(stack.children.count, 3)
        XCTAssertTrue(stack.children.allSatisfy { $0 is BorderView<PaddedView<Text>> })
    }

    /// A modifier on an empty list contributes nothing.
    func testEmptyListStaysEmpty() {
        let stack = VStack { ForEach(0..<0) { Text("\($0)") }.border(Color.red) }
        XCTAssertEqual(stack.children.count, 0)
    }

    /// A modified Group inside an if branch: two modified elements, with
    /// the branch path.
    func testModifiedGroupInIfBranch() {
        let flag = true
        let stack = VStack {
            Text("head")
            if flag {
                Group {
                    Text("A")
                    Text("B")
                }.padding(4)
            }
        }
        XCTAssertEqual(typeNames(stack.children), ["Text", "PaddedView<Text>", "PaddedView<Text>"])
        let list = stack.content as! ViewList
        XCTAssertEqual(list.childPaths, [ViewPath([.child(0)]),
                                         ViewPath([.child(1), .branch(0), .child(0)]),
                                         ViewPath([.child(1), .branch(0), .child(1)])])
    }

    /// A modifier over a single view isn't list content: nothing changes.
    func testModifierOverSingleViewIsNotAList() {
        let view = Text("only").border(Color.red)
        XCTAssertNil(listElements(of: view))
        XCTAssertFalse(isDistributedList(view))
        let stack = VStack { Text("only").border(Color.red) }
        XCTAssertEqual(stack.children.count, 1)
        XCTAssertTrue(stack.children[0] is BorderView<Text>)
    }

    /// A non-distributing modifier (a presentation) keeps applying to the
    /// list as one unit.
    func testSheetOverForEachStaysOneChild() {
        let stack = VStack {
            ForEach(0..<3) { Text("\($0)") }
                .sheet(isPresented: .constant(false)) { Text("sheet") }
        }
        XCTAssertEqual(stack.children.count, 1)
        XCTAssertNil(listElements(of: stack.children[0]))
    }

    /// A custom ViewModifier distributes: one ModifiedContent per element.
    func testCustomViewModifierDistributes() {
        let stack = VStack {
            ForEach(0..<2) { Text("\($0)") }.modifier(Highlight())
        }
        XCTAssertEqual(stack.children.count, 2)
        XCTAssertTrue(stack.children.allSatisfy { $0 is ModifiedContent<Text, Highlight> })
    }

    /// Each phase-1 modifier rebuilds itself with its parameters intact.
    func testParametersArePreserved() throws {
        let frame = try XCTUnwrap(listElements(of: ForEach(0..<1) { Text("\($0)") }
            .frame(width: 40, height: 20, alignment: .leading)))
        let framed = try XCTUnwrap(frame.first?.view as? FrameView<Text>)
        XCTAssertEqual(framed.width, 40)
        XCTAssertEqual(framed.height, 20)
        XCTAssertEqual(framed.alignment, .leading)

        let border = try XCTUnwrap(listElements(of: ForEach(0..<1) { Text("\($0)") }
            .border(Color.red, width: 3))?.first?.view as? BorderView<Text>)
        XCTAssertEqual(border.width, 3)

        let opacity = try XCTUnwrap(listElements(of: ForEach(0..<1) { Text("\($0)") }
            .opacity(0.5))?.first?.view as? OpacityView<Text>)
        XCTAssertEqual(opacity.opacity, 0.5)
    }

    /// Group's own children and Form/GridRow see the elements too.
    func testGroupAndGridRowSeeElements() {
        let group = Group { ForEach(0..<3) { Text("\($0)") }.border(Color.red) }
        XCTAssertEqual(group.children.count, 3)
        let row = GridRow { ForEach(0..<2) { Text("\($0)") }.padding(1) }
        XCTAssertEqual(row.children.count, 2)
    }
}
