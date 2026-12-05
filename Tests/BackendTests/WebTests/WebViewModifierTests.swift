import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

private struct Card: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(8)
            .background(Color.yellow)
    }
}

/// A custom `ViewModifier`'s `content` (#123). The Web test target has no DOM,
/// so this checks the conformance the renderer looks for.
final class WebViewModifierTests: XCTestCase {

    /// Without a Web renderer, the renderer fell back to `body`, which traps.
    func testContentIsWebRenderable() {
        let content = _ViewModifierContent<Card>(AnyView(Text("Inside")))
        XCTAssertTrue((content as Any) is WebRenderable)
    }
}
