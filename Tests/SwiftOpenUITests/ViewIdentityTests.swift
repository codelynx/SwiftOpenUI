import XCTest
@testable import SwiftOpenUI

/// RFC #37 sections 1 and 3, step 1 of
/// docs/proposals/rebuild-appearance-and-expansion.md: view identity by
/// structural path, and the render-pass boundary.
final class ViewIdentityTests: XCTestCase {

    private func build<V: View>(@ViewBuilder _ content: () -> V) -> V { content() }

    private func paths<V: View>(_ view: V) -> [String] {
        identifiedChildren(of: view).map { $0.path.description }
    }

    private func texts<V: View>(_ view: V) -> [String] {
        identifiedChildren(of: view).compactMap { ($0.view as? Text)?.content }
    }

    /// Renders `view`'s children as a backend would, recording each one.
    private func pass<V: View>(_ recorder: ViewPassRecorder, _ view: V) -> ViewPassResult {
        recorder.beginPass()
        for child in identifiedChildren(of: view) {
            withViewPath(child.path) { _ = recorder.record(type(of: child.view)) }
        }
        return recorder.endPass()
    }

    // MARK: - Paths from the builder

    func testIdentifiedChildrenMatchChildren() {
        let flag = true
        let view = build {
            Text("a")
            if flag { Text("b"); Text("c") }
            ForEach(["d", "e"], id: \.self) { Text($0) }
            if flag { Text("f") } else { Image(systemName: "g") }
        }
        let flat = (view as any MultiChildView).children.compactMap { ($0 as? Text)?.content }
        XCTAssertEqual(texts(view), flat)
        XCTAssertEqual(flat, ["a", "b", "c", "d", "e", "f"])
    }

    /// The RFC's insertion case: a sibling shown by an `if` doesn't shift
    /// the statement after it. Today's flat `children` index does shift.
    func testIfAboveDoesNotShiftSibling() {
        func body(_ show: Bool) -> some View {
            build {
                if show { Text("banner") }
                Text("counter")
            }
        }
        XCTAssertEqual(paths(body(false)), ["/1"])
        XCTAssertEqual(paths(body(true)), ["/0/?0", "/1"])
    }

    func testElseBranchIsDistinct() {
        func body(_ flag: Bool) -> some View {
            build {
                if flag { Text("x") } else { Text("y") }
                Text("z")
            }
        }
        XCTAssertEqual(paths(body(true)), ["/0/?0", "/1"])
        XCTAssertEqual(paths(body(false)), ["/0/?1", "/1"])
    }

    func testForEachRowsUseTheirIds() {
        func body(_ items: [String]) -> some View {
            build {
                ForEach(items, id: \.self) { Text($0) }
                Text("footer")
            }
        }
        XCTAssertEqual(paths(body(["a", "b"])), ["/0/[a]", "/0/[b]", "/1"])
        XCTAssertEqual(paths(body(["b", "a", "c"])), ["/0/[b]", "/0/[a]", "/0/[c]", "/1"])
    }

    /// A multi-statement branch keeps each statement's position inside it.
    func testNestedBranchStatements() {
        let view = build {
            Text("a")
            if true { Text("b"); Text("c") }
        }
        XCTAssertEqual(paths(view), ["/0", "/1/?0/0", "/1/?0/1"])
    }

    func testGroupKeepsBranchStructure() {
        func body(_ show: Bool) -> some View {
            build {
                Group {
                    if show { Text("a") }
                    Text("b")
                }
                Text("c")
            }
        }
        XCTAssertEqual(paths(body(false)), ["/0/1", "/1"])
        XCTAssertEqual(paths(body(true)), ["/0/0/?0", "/0/1", "/1"])
        let flat = (body(true) as Any as? any MultiChildView)?.children.compactMap { ($0 as? Text)?.content }
        XCTAssertEqual(texts(body(true)), flat)
    }

    /// A list built from an array (not the builder) falls back to indices.
    func testArrayViewListUsesIndices() {
        XCTAssertEqual(paths(ViewList([Text("a"), Text("b")])), ["/0", "/1"])
    }

    func testSingleStatementBodyIsUnchanged() {
        let view: Text = build { Text("only") }
        XCTAssertEqual(view.content, "only")
    }

    // MARK: - Passes

    func testFirstPassAllAppear() {
        let recorder = ViewPassRecorder()
        let result = pass(recorder, build { Text("a"); Text("b") })
        XCTAssertEqual(result.appeared.count, 2)
        XCTAssertTrue(result.disappeared.isEmpty)
    }

    func testSameStructureNothingChanges() {
        let recorder = ViewPassRecorder()
        _ = pass(recorder, build { Text("a"); Text("b") })
        let result = pass(recorder, build { Text("a2"); Text("b2") })
        XCTAssertTrue(result.appeared.isEmpty)
        XCTAssertTrue(result.disappeared.isEmpty)
        XCTAssertEqual(result.present.count, 2)
    }

    /// Showing a sibling above makes only that sibling appear.
    func testInsertedSiblingOnlyItAppears() {
        func body(_ show: Bool) -> some View {
            build {
                if show { Text("banner") }
                Text("counter")
            }
        }
        let recorder = ViewPassRecorder()
        _ = pass(recorder, body(false))
        let shown = pass(recorder, body(true))
        XCTAssertEqual(shown.appeared.map(\.path.description), ["/0/?0"])
        XCTAssertTrue(shown.disappeared.isEmpty)
        let hidden = pass(recorder, body(false))
        XCTAssertTrue(hidden.appeared.isEmpty)
        XCTAssertEqual(hidden.disappeared.map(\.path.description), ["/0/?0"])
    }

    func testReorderedRowsKeepIdentity() {
        func body(_ items: [Int]) -> some View {
            build { ForEach(items, id: \.self) { Text("\($0)") } }
        }
        let recorder = ViewPassRecorder()
        _ = pass(recorder, body([1, 2, 3]))
        let result = pass(recorder, body([3, 1, 2]))
        XCTAssertTrue(result.appeared.isEmpty)
        XCTAssertTrue(result.disappeared.isEmpty)
    }

    /// A different type at the same path is a different view.
    func testTypeChangeAtSamePathIsNewIdentity() {
        let recorder = ViewPassRecorder()
        recorder.beginPass()
        recorder.record(Text.self)
        recorder.endPass()
        recorder.beginPass()
        recorder.record(Image.self)
        let result = recorder.endPass()
        XCTAssertEqual(result.appeared.count, 1)
        XCTAssertEqual(result.disappeared.count, 1)
    }

    func testDuplicateIdsCollide() {
        let recorder = ViewPassRecorder()
        let result = pass(recorder, build { ForEach([1, 1, 2], id: \.self) { Text("\($0)") } })
        XCTAssertEqual(result.collisions.map { $0.path.description }, ["/[1]"])
        XCTAssertEqual(result.present.count, 2)
    }

    func testPinnedSubtreeIsKept() {
        let recorder = ViewPassRecorder()
        recorder.beginPass()
        withViewPathComponent(.child(0)) {
            withViewPathComponent(.child(5)) { () -> Void in recorder.record(Text.self) }
        }
        withViewPathComponent(.child(1)) { () -> Void in recorder.record(Text.self) }
        recorder.endPass()

        // Tab 0 is not rendered this pass but stays alive.
        recorder.beginPass()
        recorder.pinSubtree(ViewPath([.child(0)]))
        withViewPathComponent(.child(1)) { () -> Void in recorder.record(Text.self) }
        let result = recorder.endPass()
        XCTAssertTrue(result.disappeared.isEmpty)
        XCTAssertEqual(result.present.count, 2)

        // Without the pin it goes away.
        recorder.beginPass()
        withViewPathComponent(.child(1)) { () -> Void in recorder.record(Text.self) }
        XCTAssertEqual(recorder.endPass().disappeared.map(\.path.description), ["/0/5"])
    }

    /// A narrow update calls nothing, so the last pass is unchanged.
    func testNoPassLeavesLastPass() {
        let recorder = ViewPassRecorder()
        _ = pass(recorder, build { Text("a"); Text("b") })
        let before = recorder.lastPass
        XCTAssertNil(recorder.record(Text.self), "outside a pass nothing is recorded")
        XCTAssertEqual(recorder.lastPass, before)
    }

    func testCancelledPassLeavesLastPass() {
        let recorder = ViewPassRecorder()
        _ = pass(recorder, build { Text("a") })
        let before = recorder.lastPass
        recorder.beginPass()
        recorder.record(Image.self)
        recorder.cancelPass()
        XCTAssertEqual(recorder.lastPass, before)
        XCTAssertEqual(currentViewPath, .root)
    }

    /// A nested host's pass has its own root, and the outer host can't
    /// record while it's open.
    func testNestedPassHasItsOwnScope() {
        let outer = ViewPassRecorder()
        let inner = ViewPassRecorder()
        outer.beginPass()
        withViewPathComponent(.child(2)) {
            inner.beginPass()
            withViewPathComponent(.child(0)) {
                XCTAssertNil(outer.record(Text.self))
                XCTAssertEqual(inner.record(Text.self)?.path.description, "/0")
            }
            inner.endPass()
            XCTAssertEqual(outer.record(Text.self)?.path.description, "/2")
        }
        outer.endPass()
        XCTAssertEqual(currentViewPath, .root)
    }

    func testPathComponentOutsidePassJustRunsBody() {
        XCTAssertEqual(withViewPathComponent(.child(3)) { 42 }, 42)
        XCTAssertEqual(currentViewPath, .root)
    }
}
