import XCTest
@testable import SwiftOpenUI

/// SwiftUI's semantic toolbar placements and `ToolbarItemGroup`.
final class ToolbarPlacementTests: XCTestCase {

    // MARK: - Placements

    func testNavigationAndCancellationLead() {
        XCTAssertEqual(ToolbarItemPlacement.leading.barEdge, .leading)
        XCTAssertEqual(ToolbarItemPlacement.navigation.barEdge, .leading)
        XCTAssertEqual(ToolbarItemPlacement.cancellationAction.barEdge, .leading)
    }

    func testOtherPlacementsTrail() {
        let trailing: [ToolbarItemPlacement] = [
            .automatic, .trailing, .primaryAction, .confirmationAction, .destructiveAction,
        ]
        for placement in trailing {
            XCTAssertEqual(placement.barEdge, .trailing, "\(placement)")
        }
    }

    func testItemsKeepTheirPlacement() {
        let view = Text("Edit").toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") {} }
            ToolbarItem(placement: .confirmationAction) { Button("Done") {} }
            ToolbarItem(placement: .navigation) { Button("Back") {} }
        }

        XCTAssertEqual(view.toolbarItems.map(\.placement), [.cancellationAction, .confirmationAction, .navigation])
    }

    func testRemovingASemanticPlacement() {
        let view = Text("Edit")
            .toolbar(removing: .cancellationAction)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") {} }
            }

        XCTAssertEqual(view.toolbarConfiguration.removedPlacements, [.cancellationAction])
    }

    // MARK: - ToolbarItemGroup

    func testGroupIsOneItemAtItsPlacement() {
        let view = Text("Words").toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Add") {}
                Button("Train") {}
            }
        }

        XCTAssertEqual(view.toolbarItems.count, 1)
        XCTAssertEqual(view.toolbarItems.first?.placement, .primaryAction)
    }

    func testGroupShowsItsViewsInARowInOrder() throws {
        let view = Text("Words").toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Add") {}
                Button("Train") {}
            }
        }

        let row = try XCTUnwrap(view.toolbarItems.first?.wrapped as? MultiChildView, "not a stack")
        XCTAssertEqual(row.children.compactMap { ($0 as? Button<Text>)?.label.content }, ["Add", "Train"])
    }

    func testGroupPlacementDefaultsToAutomatic() {
        let group = ToolbarItemGroup { Button("Add") {} }

        XCTAssertEqual(group.placement, .automatic)
    }

    func testGroupMixesWithItemsAndConditionals() {
        let showsShare = true
        let view = Text("Word").toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Close") {} }
            if showsShare {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("Share") {}
                    Button("Edit") {}
                }
            }
        }

        XCTAssertEqual(view.toolbarItems.map(\.placement), [.cancellationAction, .primaryAction])
    }
}
