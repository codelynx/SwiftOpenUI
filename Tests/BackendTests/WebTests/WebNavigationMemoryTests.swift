import XCTest
@testable import BackendWeb

/// #193: pages a closure NavigationLink pushes (or a value with no bound
/// path) are kept in the stack's memory. The DOM side is checked in Chrome;
/// these are the decisions it makes.
final class WebNavigationMemoryTests: XCTestCase {

    func testRecreatedStackReplaysPagesPushedAtTheCurrentPathDepth() {
        let pages = [(page: "a", pathDepth: 0), (page: "b", pathDepth: 0)]
        XCTAssertEqual(webRememberedPagesToReplay(pages, pathDepth: 0).map(\.page), ["a", "b"])
    }

    /// A page pushed on top of a path page that has since gone (or below a
    /// path page pushed later) can't be put back in order: dropped.
    func testPagesPushedAtAnotherPathDepthAreDropped() {
        let pages = [(page: "a", pathDepth: 0), (page: "b", pathDepth: 1), (page: "c", pathDepth: 2)]
        XCTAssertEqual(webRememberedPagesToReplay(pages, pathDepth: 1).map(\.page), ["b"])
        XCTAssertEqual(webRememberedPagesToReplay(pages, pathDepth: 3).map(\.page), [])
    }

    func testBackOnARememberedPageForgetsIt() {
        XCTAssertEqual(webNavigationPop(topFromMemory: true, hasLiveMemory: true, topFromPath: false,
                                        hasPathBinding: true, isSyncing: false), .forgetRemembered)
    }

    /// Without a live memory (rendered outside a pass, or its host gone),
    /// Back removes the page here, as before.
    func testBackWithoutALiveMemoryRemovesThePageHere() {
        XCTAssertEqual(webNavigationPop(topFromMemory: true, hasLiveMemory: false, topFromPath: false,
                                        hasPathBinding: false, isSyncing: false), .removeHere)
        XCTAssertEqual(webNavigationPop(topFromMemory: false, hasLiveMemory: false, topFromPath: false,
                                        hasPathBinding: false, isSyncing: false), .removeHere)
    }

    /// A path page still goes through the path (#181).
    func testBackOnAPathPageRemovesItFromThePath() {
        XCTAssertEqual(webNavigationPop(topFromMemory: false, hasLiveMemory: true, topFromPath: true,
                                        hasPathBinding: true, isSyncing: false), .removeFromPath)
        XCTAssertEqual(webNavigationPop(topFromMemory: false, hasLiveMemory: true, topFromPath: true,
                                        hasPathBinding: true, isSyncing: true), .removeHere)
    }
}
