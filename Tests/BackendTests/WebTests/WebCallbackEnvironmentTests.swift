import XCTest
@testable import SwiftOpenUI
@testable import BackendWeb

/// DOM callbacks run after rendering has restored the ambient environment.
/// They must see the environment their view was rendered in, as
/// docs/architecture/deferred-callback-environment-binding.md requires.
final class WebCallbackEnvironmentTests: XCTestCase {

    override func tearDown() {
        setCurrentEnvironment(nil)
        super.tearDown()
    }

    private func environment(colorScheme: ColorScheme) -> EnvironmentValues {
        var env = EnvironmentValues()
        env.colorScheme = colorScheme
        return env
    }

    func testCallbackSeesItsRenderEnvironment() {
        setCurrentEnvironment(environment(colorScheme: .dark))
        let callback = webBindingRenderEnvironment { (_: Void) in getCurrentEnvironment().colorScheme }
        // Rendering ends; the click comes later under another environment.
        setCurrentEnvironment(environment(colorScheme: .light))
        XCTAssertEqual(callback(()), .dark)
    }

    func testAmbientEnvironmentIsRestoredAfterTheCallback() {
        setCurrentEnvironment(environment(colorScheme: .dark))
        let callback = webBindingRenderEnvironment { (_: Void) in () }
        setCurrentEnvironment(environment(colorScheme: .light))
        callback(())
        XCTAssertEqual(getCurrentEnvironment().colorScheme, .light)
    }

    /// The navigate action a pushed page reads in a Button action is the
    /// one installed while the page rendered, not the default no-op.
    func testNavigateActionReadAtClickTime() {
        var pushed: [AnyHashable] = []
        var env = EnvironmentValues()
        env.navigate = NavigateAction(push: { pushed.append($0) }, pop: {}, popToRoot: {})
        setCurrentEnvironment(env)
        let action = webBindingRenderEnvironment { (_: Void) in getCurrentEnvironment().navigate.push(8) }
        setCurrentEnvironment(nil)
        action(())
        XCTAssertEqual(pushed, [AnyHashable(8)])
    }
}
