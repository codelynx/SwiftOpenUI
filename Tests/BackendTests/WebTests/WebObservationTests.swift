import XCTest
import Observation
@testable import SwiftOpenUI
@testable import BackendWeb

/// #463: a host tracks only its own @Observable reads, not those of the
/// child hosts built inside its build (the parts that need no DOM).
final class WebObservationTests: XCTestCase {

    @Observable final class Model {
        var a = 0
        var b = 0
    }

    /// Stands in for a WebViewHost: counts the rebuilds asked of it.
    private final class Host {
        var changes = 0
        lazy var tracker = WebObservationTracker { [weak self] in self?.changes += 1 }
        func build(_ work: () -> Void) { tracker.build(work) }
    }

    func testAHostsOwnReadsRebuildIt() {
        let model = Model(), host = Host()
        host.build { webTrackOwnReads { _ = model.a } }
        model.b += 1
        XCTAssertEqual(host.changes, 0)
        model.a += 1
        XCTAssertEqual(host.changes, 1)
    }

    func testAChildsReadsStayInTheChild() {
        let model = Model(), parent = Host(), child = Host()
        parent.build {
            webTrackOwnReads { _ = model.b }
            child.build { webTrackOwnReads { _ = model.a } }
        }
        model.a += 1
        XCTAssertEqual(child.changes, 1)
        XCTAssertEqual(parent.changes, 0)
        model.b += 1
        XCTAssertEqual(child.changes, 1)
        XCTAssertEqual(parent.changes, 1)
    }

    /// The parent's scopes work again after a child's build.
    func testTheParentsReadsAfterAChildAreItsOwn() {
        let model = Model(), parent = Host(), child = Host()
        parent.build {
            child.build { webTrackOwnReads { _ = model.a } }
            webTrackOwnReads { _ = model.b }
        }
        model.b += 1
        XCTAssertEqual(parent.changes, 1)
        XCTAssertEqual(child.changes, 0)
    }

    func testARebuildDropsTheReadsOfTheBuildBefore() {
        let model = Model(), host = Host()
        host.build { webTrackOwnReads { _ = model.a } }
        host.build { webTrackOwnReads { _ = model.b } }
        XCTAssertEqual(host.changes, 0, "ending the old scopes isn't a change")
        model.a += 1
        XCTAssertEqual(host.changes, 0)
        model.b += 1
        XCTAssertEqual(host.changes, 1)
    }

    func testAReleasedHostStopsTracking() {
        let model = Model(), host = Host()
        host.build { webTrackOwnReads { _ = model.a } }
        host.tracker.endScopes()
        model.a += 1
        XCTAssertEqual(host.changes, 0)
    }

    /// A primitive tracked whole keeps its scope open around a child. The
    /// parent then follows the child's model, but not the child's rebuilds.
    func testAChildInsideAnOpenScopeRebuildingAloneLeavesTheParent() {
        let model = Model(), parent = Host(), child = Host()
        parent.build {
            webTrackOwnReads { child.build { webTrackOwnReads { _ = model.a } } }
        }
        child.build { webTrackOwnReads { _ = model.a } }
        XCTAssertEqual(parent.changes, 0)
        model.a += 1
        XCTAssertEqual(parent.changes, 1)
    }

    /// A child's first scopes, inside its parent's open scope, aren't ended
    /// by its own next build, but no longer count.
    func testAnEnclosedScopeOfAnEarlierBuildIsIgnored() {
        let model = Model(), parent = Host(), child = Host()
        parent.build {
            webTrackOwnReads { child.build { webTrackOwnReads { _ = model.a } } }
        }
        child.build { webTrackOwnReads { _ = model.b } }
        model.a += 1
        XCTAssertEqual(child.changes, 0, "the last build didn't read a")
        model.b += 1
        XCTAssertEqual(child.changes, 1)
    }

    func testOutsideABuildNothingIsTracked() {
        let model = Model(), host = Host()
        host.build {}
        webTrackOwnReads { _ = model.a }
        model.a += 1
        XCTAssertEqual(host.changes, 0)
    }

    /// The primitives that render children, marked so they do it with no
    /// scope open, and some leaves that read bindings, tracked whole.
    func testContainersAreMarkedAndInputsAreNot() {
        let text = Text("x")
        let marked: [any View] = [
            VStack { text }, HStack { text }, ZStack { text }, Group { text }, List { text },
            ScrollView { text }, Form { text }, Section("s") { text }, AnyView(text),
            ForEach(0..<1) { _ in Text("x") }, NavigationStack { text }, GeometryReader { _ in Text("x") },
            text.padding(), text.frame(width: 1), text.sheet(isPresented: .constant(false)) { Text("s") },
        ]
        for view in marked { XCTAssertTrue(view is WebRendersChildrenUntracked, "\(type(of: view))") }
        let whole: [any View] = [
            TextField("t", text: .constant("")), Toggle("t", isOn: .constant(true)),
            Slider(value: .constant(0), in: 0...1),
        ]
        for view in whole { XCTAssertFalse(view is WebRendersChildrenUntracked, "\(type(of: view))") }
    }
}
