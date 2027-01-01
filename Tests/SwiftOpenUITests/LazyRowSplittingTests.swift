import XCTest
@testable import SwiftOpenUI

/// `lazyStackRows(_:bodies:)`: a row that is several views is a row for each.
final class LazyRowSplittingTests: XCTestCase {
    private struct Two: View { var n = ""; @ViewBuilder var body: some View { Text(n + "p"); Text(n + "q") } }
    private struct One: View { let n: String; var body: some View { VStack { Text(n) } } }
    private struct Secs: View {
        @ViewBuilder var body: some View {
            Section { Two() } header: { Text("h1") }
            Section { Text("b") } header: { Two(n: "h2") }
        }
    }

    private struct Outer: View { var body: some View { Inner() } }
    private struct Inner: View { var body: some View { Section { Two() } header: { Text("h") } } }

    private var evaluated: [ViewPath] = []

    private func rows<V: View>(@ViewBuilder _ content: () -> V) -> [LazyStackRow] {
        let recorder = ViewPassRecorder()
        recorder.beginPass()
        defer { _ = recorder.endPass() }
        return lazyStackRows(LazyVStack(content: content).items) { view in
            func body<B: View>(_ view: B) -> any View { view.body }
            self.evaluated.append(currentViewPath)
            return body(view)
        }
    }
    private func texts(_ rows: [LazyStackRow]) -> [String] {
        func text(_ view: any View) -> String {
            if let any = view as? AnyView { return text(any.wrapped) }
            return (view as? Text)?.content ?? String(describing: type(of: view))
        }
        return rows.map { text($0.view()) }
    }

    func testCustomViewIsARowForEachView() {
        let rows = rows { Two(); Text("z") }
        XCTAssertEqual(texts(rows), ["p", "q", "z"])
        XCTAssertEqual(Set(rows.map(\.id)).count, 3)
        XCTAssertEqual(evaluated.count, 1)
    }

    func testForEachElementOfSeveralViews() {
        let rows = rows { ForEach([1, 2], id: \.self) { Two(n: "\($0)") } }
        XCTAssertEqual(texts(rows), ["1p", "1q", "2p", "2q"])
        XCTAssertEqual(rows.map(\.scrollID), [1, 1, 2, 2])
        XCTAssertEqual(evaluated.map { $0.components.last }, [.element(1), .element(2)])
        XCTAssertEqual(texts(self.rows { ForEach([1, 2], id: \.self) { Text("a\($0)"); Text("b\($0)") } }), ["a1", "b1", "a2", "b2"])
    }

    /// `scrollTo` finds a row by its element's id in a section too, and beside
    /// another view, whether the row is one view or several.
    func testScrollIDInASection() {
        let split = rows { Section { Text("first"); ForEach([1, 2], id: \.self) { Two(n: "\($0)") } } }
        XCTAssertEqual(split.suffix(4).map(\.scrollID), [1, 1, 2, 2])
        let whole = rows { Section { Text("first"); ForEach([1, 2], id: \.self) { One(n: "\($0)") } } }
        XCTAssertEqual(whole.suffix(2).map(\.scrollID), [1, 2])
        let alone = rows { Section { ForEach([1, 2], id: \.self) { Two(n: "\($0)") } } }
        XCTAssertEqual(alone.map(\.scrollID), [1, 1, 2, 2])
        struct InBody: View {
            var body: some View { Section { Text("first"); ForEach([1, 2], id: \.self) { Two(n: "\($0)") } } }
        }
        XCTAssertEqual(rows { InBody(); Text("z") }.dropLast().suffix(4).map(\.scrollID), [1, 1, 2, 2])
        let beside = rows { Text("first"); ForEach([1, 2], id: \.self) { Two(n: "\($0)") } }
        XCTAssertEqual(beside.suffix(4).map(\.scrollID), [1, 1, 2, 2])
    }

    /// Known by the type: a long list doesn't build its rows to count them.
    func testRowsOfOneViewAreNotBuilt() {
        var built = 0
        func row(_ n: Int) -> One { built += 1; return One(n: "\(n)") }
        let rows = rows { ForEach(0..<100, id: \.self) { row($0) } }
        XCTAssertEqual(rows.map(\.id), (0..<100).map { AnyHashable($0) })
        XCTAssertEqual(built, 0)
        XCTAssertTrue(evaluated.isEmpty)
    }

    func testEmptyRowsAreGone() {
        XCTAssertEqual(texts(rows { ForEach([1, 2, 3], id: \.self) { if $0 != 2 { Text("\($0)") } } }), ["1", "3"])
        XCTAssertEqual(texts(rows { Text("a"); EmptyView(); Text("z") }), ["a", "z"])
    }

    func testAnyViewAndStyles() {
        XCTAssertEqual(texts(rows { AnyView(Two()); AnyView(Text("z")) }).count, 3)
        XCTAssertEqual(rows { Two().padding(4) }.count, 2)
        XCTAssertEqual(rows { Group { Two(); Text("y") }.bold(); Text("z") }.count, 4)
    }

    func testViewsInASectionKeepIt() {
        let rows = rows { Section { Two(); Text("y") } header: { Two(n: "h") }; Text("z") }
        XCTAssertEqual(texts(rows), ["hp", "hq", "p", "q", "y", "z"])
        XCTAssertEqual(rows.map(\.section), [0, 0, 0, 0, 0, nil])
        XCTAssertEqual(rows.map(\.role), [.sectionHeader, .sectionHeader, .item, .item, .item, .item])
    }

    /// Sections in a custom view's body are sections of the stack.
    func testSectionsInABody() {
        let rows = rows { Section { Text("a") }; Secs(); Section { Text("c") } }
        XCTAssertEqual(texts(rows), ["a", "h1", "p", "q", "h2p", "h2q", "b", "c"])
        XCTAssertEqual(rows.map(\.section), [0, 1, 1, 1, 2, 2, 2, 3])
        XCTAssertEqual(Set(rows.map(\.id)).count, 8)
    }

    func testBodyThatIsOneSection() {
        let rows = rows { Outer(); Text("z") }
        XCTAssertEqual(texts(rows), ["h", "p", "q", "z"])
        XCTAssertEqual(rows.map(\.section), [0, 0, 0, nil])
        XCTAssertEqual(evaluated.count, 3)
    }
}
