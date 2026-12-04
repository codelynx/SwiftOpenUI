import JavaScriptKit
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
        let element = webRenderView(content)
        _ = container.appendChild(element)
        webAdoptFlexRoot(container, child: element)
        _ = document.body.appendChild(container)
    }
}

/// WebAssembly/DOM rendering backend for SwiftOpenUI.
public struct WebBackend: RenderBackend {
    public init() {}

    public func run<A: App>(_ appType: A.Type) {
        let instance = A()
        webRenderScene(instance.body)
    }
}

/// Recursively render a Scene. Terminal scenes (WindowGroup) render directly;
/// composite scenes recurse through their body.
private func webRenderScene<S: Scene>(_ scene: S) {
    if let renderable = scene as? WebWindowRenderable {
        renderable.webRender()
        return
    }
    if S.Body.self != Never.self {
        webRenderScene(scene.body)
    }
}

/// The window (`#app`) lays out its top-level view as SwiftUI does, with or
/// without a window size: on each axis where the view expands (a Color, a
/// stack with a Spacer, `.frame(maxWidth: .infinity)`) it fills the window
/// (webAdoptFlexRoot stretches it); elsewhere it keeps its own size and is
/// centered. `safe` keeps content larger than the window at the top-left
/// instead of pushing it off-screen where the page can't scroll to it.
let webRootContainerCSS = "display: flex; flex-direction: column; align-items: safe center; justify-content: safe center;"
