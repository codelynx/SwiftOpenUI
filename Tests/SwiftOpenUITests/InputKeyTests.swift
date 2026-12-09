import XCTest
@testable import SwiftOpenUI

// #291: an input's key is its pass's lifecycle (held weakly) and its
// identity there.
final class InputKeyTests: XCTestCase {
    private final class Owner {}

    func testMatchesTheSameOwnerAndIdentity() {
        let owner = Owner()
        let id = ViewIdentity(path: ViewPath([.child(1)]), type: Text.self)
        XCTAssertTrue(InputKey(owner: owner, identity: id).matches(InputKey(owner: owner, identity: id)))
        let other = ViewIdentity(path: ViewPath([.child(2)]), type: Text.self)
        XCTAssertFalse(InputKey(owner: owner, identity: id).matches(InputKey(owner: owner, identity: other)))
        XCTAssertFalse(InputKey(owner: owner, identity: id).matches(InputKey(owner: Owner(), identity: id)))
    }

    /// A key whose owner is gone matches nothing.
    func testKeyOfAGoneOwnerMatchesNothing() {
        let id = ViewIdentity(path: ViewPath([.child(0)]), type: Text.self)
        var owner: Owner? = Owner()
        let key = InputKey(owner: owner!, identity: id)
        owner = nil
        XCTAssertNil(key.owner)
        XCTAssertFalse(key.matches(key))
    }
}
