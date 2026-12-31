import XCTest
@testable import SwiftOpenUI

/// A `Section` in a lazy stack splits into its header, item and footer rows
/// (#287, docs/proposals/lazy-sections-pinned-views.md), so a long section
/// stays lazy and a backend can pin its header.
final class LazyStackSectionTests: XCTestCase {
    private struct Group: Identifiable {
        let id: String
        let items: [Int]
    }

    private final class Counter {
        var built = 0
    }

    func testSectionSplitsIntoHeaderItemsAndFooter() {
        let stack = LazyVStack {
            Section(header: "Top", footer: "End") {
                ForEach(0..<3, id: \.self) { Text("item \($0)") }
            }
        }
        XCTAssertEqual(stack.items.map(\.role), [.sectionHeader, .item, .item, .item, .sectionFooter])
        XCTAssertEqual(stack.items.map(\.section), [0, 0, 0, 0, 0])
    }

    /// The usual shape: a ForEach of sections, each a ForEach of items.
    /// Splitting builds no item view.
    func testForEachOfSectionsStaysLazy() {
        let counter = Counter()
        let groups = [Group(id: "a", items: Array(0..<500)), Group(id: "b", items: Array(0..<500))]
        let stack = LazyVStack(pinnedViews: [.sectionHeaders]) {
            ForEach(groups) { group in
                Section {
                    ForEach(group.items, id: \.self) { i in
                        let _ = { counter.built += 1 }()
                        Text("\(group.id) \(i)")
                    }
                } header: {
                    Text(group.id)
                }
            }
        }
        XCTAssertEqual(stack.items.count, 1002)
        XCTAssertEqual(counter.built, 0, "item views were built when the stack was created")
        XCTAssertEqual(stack.items[0].role, .sectionHeader)
        XCTAssertEqual(stack.items[501].role, .sectionHeader)
        XCTAssertEqual(stack.items[501].section, 1)
        _ = stack.contentBuilder(stack.items[600])
        XCTAssertEqual(counter.built, 1)
    }

    /// Two sections can each have an item with the same id; the rows' ids
    /// stay distinct, and each row is found by its own id for scrollTo.
    func testItemIDsAreScopedBySection() {
        let groups = [Group(id: "a", items: [1, 2]), Group(id: "b", items: [1, 2])]
        let stack = LazyVStack {
            ForEach(groups) { group in
                Section(group.id) { ForEach(group.items, id: \.self) { Text("\($0)") } }
            }
        }
        XCTAssertEqual(Set(stack.items.map(\.id)).count, stack.items.count, "two rows share an id")
        let items = stack.items.filter { $0.role == .item }
        XCTAssertEqual(items.map(\.scrollID), [1, 2, 1, 2].map(AnyHashable.init))
        XCTAssertEqual(stack.items[0].scrollID, stack.items[0].id, "a header is found by its own id")
    }

    /// Rows outside any section keep the ids they had before sections were
    /// split, so their kept state doesn't move.
    func testRowsOutsideSectionsKeepTheirIDs() {
        let stack = LazyVStack {
            ForEach([10, 20], id: \.self) { Text("\($0)") }
        }
        XCTAssertEqual(stack.items.map(\.id), [AnyHashable(10), AnyHashable(20)])
        XCTAssertEqual(stack.items.map(\.role), [.item, .item])
        XCTAssertEqual(stack.items.map(\.section), [nil, nil])
    }

    func testMixedContentWithSections() {
        let stack = LazyVStack {
            Text("intro")
            Section("One") { Text("a"); Text("b") }
            Section("Two") { Text("c") }
        }
        XCTAssertEqual(stack.items.map(\.role), [.item, .sectionHeader, .item, .item, .sectionHeader, .item])
        XCTAssertEqual(stack.items.map(\.section), [nil, 0, 0, 0, 1, 1])
        XCTAssertEqual(Set(stack.items.map(\.id)).count, 6)
    }

    func testSectionWithoutHeaderHasOnlyItems() {
        let stack = LazyVStack {
            Section { Text("a"); Text("b") }
        }
        XCTAssertEqual(stack.items.map(\.role), [.item, .item])
        XCTAssertEqual(stack.items.map(\.section), [0, 0])
    }

    /// A section inside a section's content stays one row.
    func testNestedSectionIsOneRow() {
        let stack = LazyVStack {
            Section("Outer") {
                Text("a")
                Section("Inner") { Text("b"); Text("c") }
            }
        }
        XCTAssertEqual(stack.items.map(\.role), [.sectionHeader, .item, .item])
    }

    func testGridsSplitSectionsToo() {
        let grid = LazyVGrid(columns: [GridItem(), GridItem()]) {
            Section("S") { ForEach(0..<4, id: \.self) { Text("\($0)") } }
        }
        XCTAssertEqual(grid.items.map(\.role), [.sectionHeader, .item, .item, .item, .item])
        let hgrid = LazyHGrid(rows: [GridItem()]) {
            Section("S") { Text("x") }
        }
        XCTAssertEqual(hgrid.items.map(\.role), [.sectionHeader, .item])
    }

    /// SwiftUI's view-builder footer forms, and a view footer splits into
    /// its own row.
    func testViewFooterForms() {
        let both = Section { Text("a") } header: { Text("H") } footer: { Text("F") }
        XCTAssertNotNil(both.headerView)
        XCTAssertNotNil(both.footerView)
        let footerOnly = Section { Text("a") } footer: { Text("F") }
        XCTAssertNil(footerOnly.headerView)
        XCTAssertNotNil(footerOnly.footerView)
        let stack = LazyVStack {
            Section { Text("a") } header: { Text("H") } footer: { Text("F") }
        }
        XCTAssertEqual(stack.items.map(\.role), [.sectionHeader, .item, .sectionFooter])
    }

    /// SwiftUI finds a ForEach's element by its id also with other views
    /// beside the ForEach (measured on macOS 27.3.1, in a List, a LazyVStack
    /// and a Section).
    func testScrollIDsWithSiblings() {
        let ids: [AnyHashable] = [7, 8]
        let stack = LazyVStack { Text("top"); ForEach([7, 8], id: \.self) { Text("\($0)") } }
        XCTAssertEqual(stack.items.suffix(2).map(\.scrollID), ids)
        XCTAssertFalse(ids.contains(stack.items[0].scrollID))
        let section = LazyVStack { Section { Text("top"); ForEach([7, 8], id: \.self) { Text("\($0)") } } }
        XCTAssertEqual(section.items.suffix(2).map(\.scrollID), ids)
    }
}
