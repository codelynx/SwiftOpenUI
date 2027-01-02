import JavaScriptKit
#if canImport(JavaScriptEventLoop)
import JavaScriptEventLoop
#endif
import SwiftOpenUI

/// Protocol for scenes that can render into the DOM.
protocol WebWindowRenderable {
    func webRender()
}

extension WindowGroup: WebWindowRenderable {
    func webRender() {
        let document = JSObject.global.document

        // Set page title
        document.title = .string(title)

        // Determine container sizing from WindowGroup properties
        let sizing = windowSizing ?? .automatic
        let hasExplicitSize: Bool
        var containerWidth: Double?
        var containerHeight: Double?

        switch sizing {
        case .size(let w, let h):
            containerWidth = w
            containerHeight = h
            hasExplicitSize = true
        case .content, .contentFixed:
            containerWidth = defaultWindowWidth
            containerHeight = defaultWindowHeight
            hasExplicitSize = containerWidth != nil || containerHeight != nil
        case .automatic:
            containerWidth = defaultWindowWidth
            containerHeight = defaultWindowHeight
            hasExplicitSize = containerWidth != nil || containerHeight != nil
        }

        // Body style: center the container if it has an explicit size
        if hasExplicitSize {
            document.body.style = .string("""
                margin: 0; min-height: 100vh; \
                display: flex; justify-content: center; align-items: flex-start; \
                padding-top: 20px; \
                background: #1a1a1a;
                """)
        } else {
            document.body.style = .string("margin: 0; min-height: 100vh;")
        }

        // Create app container
        let container = document.createElement("div")
        container.id = "app"

        var containerStyles = "font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, sans-serif;"
        if let w = containerWidth {
            containerStyles += " width: \(Int(w))px;"
        }
        if let h = containerHeight {
            containerStyles += " height: \(Int(h))px;"
        }
        containerStyles += " " + webRootContainerCSS
        if !hasExplicitSize {
            containerStyles += " min-height: 100vh;"
        } else {
            // A sized window sits on the dark backdrop above; give it the
            // light window background the content is drawn for.
            containerStyles += " overflow: hidden; background: #fff;"
        }
        container.style = .string(containerStyles)

        // Render content into DOM
        let element = webRenderRoot(content)
        _ = container.appendChild(element)
        webAdoptFlexRoot(container, child: element)
        _ = document.body.appendChild(container)
    }
}

/// WebAssembly/DOM rendering backend for SwiftOpenUI.
public struct WebBackend: RenderBackend {
    public init() {}

    public func run<A: App>(_ appType: A.Type) {
        // Run Swift concurrency jobs (`.task`, `Task { }`) on the browser's
        // event loop (#196). Without an executor they never run. Before the
        // app's body is built, so a `.task` started in the first render runs.
        // Wasm only: the module is a WASI-only dependency (it doesn't build
        // for macOS, where BackendWeb is only compiled for tests).
        #if canImport(JavaScriptEventLoop)
        JavaScriptEventLoop.installGlobalExecutor()
        #endif
        webRegisterSymbolFont()
        webSetUpClipboard()
        webRestoreAppStorage(appName: String(reflecting: A.self))
        let instance = A()
        let scenes = webLeafScenes(instance.body)
        let actions = webStartupActions(scenes.map(webStartupKind))
        for (scene, action) in zip(scenes, actions) {
            switch action {
            case .render:
                (scene as? WebWindowRenderable)?.webRender()
            case .skipExtraWindowGroup:
                webWarn("SwiftOpenUI Web: only the first WindowGroup is shown; the page has one window.")
            case .notShownAtLaunch:
                break
            case .unsupported:
                webWarn("SwiftOpenUI Web: \(type(of: scene)) isn't supported and isn't shown.")
            }
        }
    }
}

/// Browsers offer the clipboard only on a secure page: https or localhost.
private func webSetUpClipboard() {
    guard let clipboard = JSObject.global.navigator.object?.clipboard.object else { return }
    Clipboard.backendCopy = { text in
        guard let promise = clipboard.writeText?(text).object else { return }
        _ = promise.catch?(JSOneshotClosure { _ in
            webWarn("SwiftOpenUI Web: the browser didn't allow copying.")
            return .undefined
        })
    }
}

// MARK: - Scenes at startup

// A page has one window (#app). As SwiftUI on macOS opens only the first
// scene's window at launch, the first WindowGroup gets #app; a later
// WindowGroup is skipped with a warning, and a Window (opened by id with
// openWindow, not at launch alongside a WindowGroup) isn't shown.

/// A scene made of other scenes (TupleScene), rendered in order.
protocol WebCompositeScene {
    var webChildScenes: [any Scene] { get }
}

extension TupleScene: WebCompositeScene {
    var webChildScenes: [any Scene] { [scene0, scene1] }
}

/// A Window scene: not shown at startup on Web.
protocol WebDeferredWindowScene {}
extension Window: WebDeferredWindowScene {}

/// What a leaf scene is, for choosing what the page shows at startup.
enum WebStartupKind: Equatable {
    case windowGroup, window, unsupported
}

/// What the page does with a leaf scene at startup.
enum WebStartupAction: Equatable {
    case render, skipExtraWindowGroup, notShownAtLaunch, unsupported
}

/// The scenes `scene` is made of, in order: composite scenes (TupleScene)
/// and scenes with a body are walked down to WindowGroup, Window, or a
/// primitive scene Web doesn't know.
func webLeafScenes(_ scene: any Scene) -> [any Scene] {
    if let composite = scene as? WebCompositeScene {
        return composite.webChildScenes.flatMap(webLeafScenes)
    }
    if scene is WebWindowRenderable || scene is WebDeferredWindowScene {
        return [scene]
    }
    return webBodyLeafScenes(scene)
}

private func webBodyLeafScenes<S: Scene>(_ scene: S) -> [any Scene] {
    S.Body.self == Never.self ? [scene] : webLeafScenes(scene.body)
}

func webStartupKind(_ scene: any Scene) -> WebStartupKind {
    if scene is WebWindowRenderable { return .windowGroup }
    if scene is WebDeferredWindowScene { return .window }
    return .unsupported
}

/// The first WindowGroup is rendered into #app; later ones are skipped.
func webStartupActions(_ kinds: [WebStartupKind]) -> [WebStartupAction] {
    var appClaimed = false
    return kinds.map { kind in
        switch kind {
        case .windowGroup:
            defer { appClaimed = true }
            return appClaimed ? .skipExtraWindowGroup : .render
        case .window:
            return .notShownAtLaunch
        case .unsupported:
            return .unsupported
        }
    }
}

func webWarn(_ message: String) {
    _ = JSObject.global.console.object?.warn?(message)
}

/// The window (`#app`) lays out its top-level view as SwiftUI does, with or
/// without a window size: on each axis where the view expands (a Color, a
/// stack with a Spacer, `.frame(maxWidth: .infinity)`) it fills the window
/// (webAdoptFlexRoot stretches it); elsewhere it keeps its own size and is
/// centered. `safe` keeps content larger than the window at the top-left
/// instead of pushing it off-screen where the page can't scroll to it.
let webRootContainerCSS = "display: flex; flex-direction: column; align-items: safe center; justify-content: safe center;"
