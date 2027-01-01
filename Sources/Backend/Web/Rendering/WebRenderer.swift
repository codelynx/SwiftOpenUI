import JavaScriptKit
import SwiftOpenUISymbols
import SwiftOpenUI

// MARK: - JSClosure lifetime management

/// Fallback for closures created outside any WebViewHost (e.g. at the root of the app).
private var _webFallbackRetainedClosures: [JSClosure] = []
private var _webFallbackRetainedObjects: [AnyObject] = []

/// Create a JSClosure and capture the current host context.
/// When the closure executes, it restores the host context so any
/// late-bound closures (e.g. from timers) are correctly retained by the host.
public func webMakeClosure(_ handler: @escaping ([JSValue]) -> JSValue) -> JSClosure {
    let host = WebViewHost.currentRebuilding
    // The DOM calls this later, after rendering has restored the ambient
    // environment: run it under the environment it was rendered in, so an
    // action reading @Environment (navigate, dismiss, an injected object)
    // sees its view's values. See deferred-callback-environment-binding.md.
    let handler = webBindingRenderEnvironment(handler)
    // The host weakly: a released host's closures (on detached elements)
    // mustn't keep it alive. A live host is retained by its owner.
    let closure = JSClosure { [weak host] args in
        if let host = host {
            return WebViewHost.withHost(host) { handler(args) }
        } else {
            return handler(args)
        }
    }
    webRetainClosure(closure)
    return closure
}

/// `webBindingRenderEnvironment` for an action without an argument.
func webBindingRenderEnvironment(_ action: @escaping () -> Void) -> () -> Void {
    let bound: (Void) -> Void = webBindingRenderEnvironment { (_: Void) in action() }
    return { bound(()) }
}

/// Wraps a callback so it runs under the current (render-time) environment
/// and restores the ambient one afterwards.
func webBindingRenderEnvironment<Argument, Result>(
    _ body: @escaping (Argument) -> Result
) -> (Argument) -> Result {
    let renderEnvironment = getCurrentEnvironment()
    return { argument in
        let ambient = getCurrentEnvironment()
        setCurrentEnvironment(renderEnvironment)
        defer { setCurrentEnvironment(ambient) }
        return body(argument)
    }
}

/// Retain a JSClosure so it lives as long as its DOM element.
/// Uses the current WebViewHost if one is active, otherwise falls back to a global bucket.
func webRetainClosure(_ closure: JSClosure) {
    if let host = WebViewHost.currentRebuilding {
        host.retainedClosures.append(closure)
    } else {
        _webFallbackRetainedClosures.append(closure)
    }
}

/// Keep `object` as long as `webRetainClosure` keeps a closure made now, for
/// closures that hold it weakly.
func webRetainObject(_ object: AnyObject) {
    if let host = WebViewHost.currentRebuilding {
        host.retainedObjects.append(object)
    } else {
        _webFallbackRetainedObjects.append(object)
    }
}

/// Clear the fallback closure bucket. Used after initial app render.
func webClearFallbackClosures() {
    _webFallbackRetainedClosures.removeAll()
}

/// Ensure global CSS for List row borders is present in the document.
private var _webListStylesInstalled = false
func webEnsureListRowStyles() {
    guard !_webListStylesInstalled else { return }
    _webListStylesInstalled = true

    let style = document.createElement("style")
    style.textContent = """
        .swiftopenui-list-row:not(:last-child) {
            border-bottom: 1px solid #333;
        }
    """
    _ = document.head.appendChild(style)
}

/// Retains the hosts built outside any pass (the app's root, content an event
/// handler builds) for the life of the page. A host built in a parent's pass
/// is owned by its parent instead (`WebViewHost.ownedChildren`).
var _webRetainedHosts: [WebViewHost] = []

// MARK: - Hosted-node tagging

/// Tag a DOM element with its hosted kind for slot capture.
func webMarkHostedNodeKind(_ element: JSValue, kind: WebHostedNodeKind) {
    _ = element.setAttribute("data-hosted-kind", kind.rawValue)
}

/// Read the hosted kind from a tagged DOM element.
func webHostedNodeKind(of element: JSValue) -> WebHostedNodeKind {
    guard let attr = element.getAttribute("data-hosted-kind").string else { return .unknown }
    return WebHostedNodeKind(rawValue: attr) ?? .unknown
}

// MARK: - Web rendering protocol

/// Protocol that views implement (via extensions) to provide DOM element creation.
public protocol WebRenderable {
    func webCreateElement() -> JSValue
}

/// Protocol for views that provide multiple DOM child elements.
public protocol WebMultiChildRenderable {
    func webForEachChild(_ body: (JSValue) -> Void)
}

// MARK: - Rendering dispatch

let document = JSObject.global.document

/// Render any SwiftOpenUI View into a DOM element.
public func webRenderView<V: View>(_ view: V) -> JSValue {
    // A modifier over list content (`ForEach { … }.border()`) is its
    // modified elements, laid out as a bare ForEach is (#5).
    // A custom modifier isn't: its body runs once, with the list in it.
    if view is any _DistributableModifierView, V.Body.self == Never.self,
       let elements = webLayoutElements(of: view) {
        let div = document.createElement("div")
        webRenderElements(elements) { _ = div.appendChild($0) }
        return div
    }

    // Primitive views with known DOM rendering
    if let renderable = view as? WebRenderable {
        return view is WebRendersChildrenUntracked
            ? renderable.webCreateElement()
            : webTrackOwnReads { renderable.webCreateElement() }
    }

    // Composite view with reactive state — wrap in WebViewHost
    if hasReactiveProperties(view) {
        return webRenderStatefulView(view)
    }

    // Stateless composite view — recurse through body
    return webRenderView(webTrackOwnReads { view.body })
}

/// Call a closure for each child of a view, avoiding intermediate array allocations.
public func webRenderChildren<V: View>(_ view: V, _ body: (JSValue) -> Void) {
    if let multi = view as? WebMultiChildRenderable {
        if view is WebRendersChildrenUntracked {
            multi.webForEachChild(body)
        } else {
            webTrackOwnReads { multi.webForEachChild(body) }
        }
        return
    }
    // List content contributes its views, however its lists are nested, a
    // modifier or a style over it its modified ones (#5), a loose GridRow its
    // cells (#261), a custom view those of its body. A real stack is one
    // child, not its children (#311).
    if let elements = webLayoutElements(of: view) {
        webRenderElements(elements, body)
    } else {
        body(webRenderView(view))
    }
}

/// Render each view inside its path, so its identity survives an `if` above
/// it showing or hiding (#173).
private func webRenderElements(_ elements: [(path: ViewPath, view: any View)], _ body: (JSValue) -> Void) {
    for child in elements {
        let element = withViewPath(child.path) { webRenderAnyView(child.view) }
        webMarkScrollTarget(element, child.path)
        body(element)
    }
}

/// The views a container lays out for `view`; nil for a single view. Those in
/// a custom view's body are among them, stateful or not: such a view has no
/// host, and what it reads is the current host's. This evaluates its body, so
/// call it once per render (docs/proposals/multi-view-bodies.md).
func webLayoutElements(of view: any View, keepingRows: Bool = false) -> [(path: ViewPath, view: any View)]? {
    webTrackOwnReads { layoutElements(of: view, keepingRows: keepingRows, bodies: webBody) }
}

/// A custom view's body, evaluated as part of the current host. Nil for a view
/// with a renderer, and for a stateful one outside a pass: it needs its own
/// host to update.
private func webBody(of view: any View) -> (any View)? {
    webBody(of: view, lifecycle: WebViewHost.currentBuilding?.lifecycle, host: WebViewHost.currentBuilding)
}

/// Needs no DOM.
func webBody(of view: any View, lifecycle: WebLifecycle?, host: AnyViewHost?) -> (any View)? {
    func body<V: View>(_ view: V) -> (any View)? {
        guard !(view is WebRenderable), !(view is WebMultiChildRenderable) else { return nil }
        if hasReactiveProperties(view) {
            guard let lifecycle, let host else { return nil }
            // As webRenderStatefulView: restore the state, then wire it.
            _ = lifecycle.adoptChild(view)
            installState(view, host: host)
        }
        return view.body
    }
    return body(view)
}

/// Render an existential (any View).
public func webRenderAnyView(_ view: any View) -> JSValue {
    func render<V: View>(_ v: V) -> JSValue { webRenderView(v) }
    return render(view)
}

/// Flatten a view's children into an array of existential views.
public func flattenChildren<V: View>(_ view: V) -> [any View] {
    if let multi = view as? any TransparentMultiChildView {
        return multi.children
    }
    // A modifier over list content: its modified elements (#5).
    if isDistributedList(view), let elements = listElements(of: view) {
        return elements.map(\.view)
    }
    return [view]
}

/// The descriptors of a container's children, matching the elements
/// webRenderChildren makes: each view of list content, else the one view, a
/// real stack included (#311). Like all of a description, the body of a
/// stateful view here has its initial state.
func webDescribeChildren<V: View>(_ content: V) -> [WebDescriptorNode] {
    func body<C: View>(_ view: C) -> (any View)? {
        view is WebRenderable || view is WebMultiChildRenderable ? nil : view.body
    }
    if let elements = layoutElements(of: content, bodies: { body($0) }) {
        return elements.map { webDescribeAnyView($0.view) }
    }
    return [webDescribeView(content)]
}

// MARK: - Primitive view extensions

extension Text: WebRendersChildrenUntracked, WebRenderable, WebDescribable {
    public func webCreateElement() -> JSValue {
        let span = document.createElement("span")
        span.textContent = .string(content)
        webMarkHostedNodeKind(span, kind: .text)
        if let whiteSpace = webTextWhiteSpace(content) {
            // Each "\n" starts a new line; other whitespace still collapses.
            _ = span.style.setProperty("white-space", whiteSpace)
            _ = span.setAttribute(webMultilineTextAttribute, "")
        }
        return webLimitedText(span)
    }

    public func webDescribeNode() -> WebDescriptorNode {
        WebDescriptorNode(kind: .text, typeName: "Text",
                          props: .text(WebTextDescriptor(content: content)))
    }
}

/// Marks a Text whose string has line breaks.
let webMultilineTextAttribute = "data-multiline"

/// The white-space a Text needs: "pre-line" when its string has a line
/// break, so it renders as one; nil to inherit (and wrap) as usual.
func webTextWhiteSpace(_ content: String) -> String? {
    content.contains(where: \.isNewline) ? "pre-line" : nil
}

extension EmptyView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        return document.createElement("span")
    }
}

extension Spacer: WebRendersChildrenUntracked, WebRenderable, WebDescribable {
    public func webDescribeNode() -> WebDescriptorNode {
        WebDescriptorNode(kind: .spacer, typeName: "Spacer")
    }

    public func webCreateElement() -> JSValue {
        let div = document.createElement("div")
        div.style = "flex: 1;"
        // The stack sizes it along its axis (webAdoptFlexChild).
        _ = div.setAttribute(webSpacerAttribute, String(minLength ?? resolveStackSpacing(-1)))
        return div
    }
}

extension SwiftOpenUI.Divider: WebRendersChildrenUntracked, WebRenderable, WebDescribable {
    public func webDescribeNode() -> WebDescriptorNode {
        WebDescriptorNode(kind: .divider, typeName: "Divider")
    }

    public func webCreateElement() -> JSValue {
        let hr = document.createElement("hr")
        // Only the 1pt line: the stack's spacing separates it from its neighbors.
        hr.style = "border: none; border-top: 1px solid #ccc; margin: 0; width: 100%;"
        _ = hr.setAttribute("data-divider", "")
        // A Divider spans its stack's cross axis: the width of a VStack.
        webSetFlexAxes(hr, .horizontal)
        return hr
    }
}

/// In an HStack, a Divider is a vertical line as tall as the stack.
func webMakeDividerVertical(_ element: JSValue) {
    guard element.hasAttribute("data-divider").boolean == true else { return }
    element.style = "border: none; border-left: 1px solid #ccc; margin: 0; width: 0; align-self: stretch; flex-shrink: 0;"
    webSetFlexAxes(element, .vertical)
}

/// Flag to suppress input handler during programmatic value updates.
private var _webSuppressInputHandler = false

extension SwiftOpenUI.TextField: WebRenderable {
    public func webCreateElement() -> JSValue {
        let input = document.createElement("input")
        input.type = "text"
        input.value = .string(text.wrappedValue)
        input.placeholder = .string(title)
        let disabled = webIsDisabled()
        let env = getCurrentEnvironment()
        let fieldCSS: String
        switch env.textFieldStyle {
        case .plain:
            fieldCSS = "padding: 6px 8px; font-size: 16px; width: 100%; box-sizing: border-box; border: none; outline: none; opacity: \(disabled ? 0.4 : 1.0);"
        case .roundedBorder:
            fieldCSS = "padding: 6px 8px; font-size: 16px; width: 100%; box-sizing: border-box; border: 1px solid #ccc; border-radius: 4px; opacity: \(disabled ? 0.4 : 1.0);"
        case .automatic:
            fieldCSS = "padding: 6px 8px; font-size: 16px; width: 100%; box-sizing: border-box; opacity: \(disabled ? 0.4 : 1.0);"
        }
        input.style = .string(fieldCSS)
        if disabled { input.disabled = .boolean(true) }
        webInstallIMECompositionGuard(on: input)

        // Wire text changes back through Binding<String>
        let binding = text
        let handler = webMakeClosure { _ in
            guard !_webSuppressInputHandler else { return .undefined }
            let newValue = input.value.string ?? ""
            if newValue != binding.wrappedValue {
                binding.wrappedValue = newValue
            }
            return .undefined
        }
        _ = input.addEventListener("input", handler)

        // Wire onSubmit: fire on Enter key
        if let submitAction = env.submitAction {
            let keyHandler = webMakeClosure { args in
                let e = args[0]
                if e.key.string == "Enter" {
                    submitAction()
                }
                return .undefined
            }
            _ = input.addEventListener("keydown", keyHandler)
        }

        return input
    }
}

extension FocusedView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let child = webRenderView(content)

        // Wire DOM focus/blur to update @FocusState<Bool> (#276)
        let storage = focusState.storage
        let focusHandler = webMakeClosure { _ in
            webApplyDOMFocusChange(storage, true)
            return .undefined
        }
        _ = child.addEventListener("focus", focusHandler)
        webOnFocusLoss(of: child) { webApplyDOMFocusChange(storage, false) }

        // Handle programmatic focus changes
        let childRef = child
        storage.addPlatformFocusCallback(key: AnyHashable(ObjectIdentifier(storage))) { newValue in
            if let focused = newValue {
                if focused {
                    _ = childRef.focus()
                } else {
                    _ = childRef.blur()
                }
            }
        }

        // Apply initial focus if already set
        if focusState.wrappedValue {
            // Defer focus to after DOM insertion
            let applyFocus = webMakeClosure { _ in
                _ = childRef.focus()
                return .undefined
            }
            _ = JSObject.global.requestAnimationFrame!(applyFocus)
        }

        return child
    }
}

extension FocusedEqualsView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let child = webRenderView(content)

        // Wire DOM focus/blur to update @FocusState<Value?> (#276)
        let storage = focusState.storage
        let matchValue = value
        let focusHandler = webMakeClosure { _ in
            webApplyDOMFocusChange(storage, matchValue)
            return .undefined
        }
        _ = child.addEventListener("focus", focusHandler)
        webOnFocusLoss(of: child) {
            // Only clear if we're still the focused field
            if storage.value == matchValue {
                webApplyDOMFocusChange(storage, nil)
            }
        }

        // Handle programmatic focus changes
        let childRef = child
        storage.addPlatformFocusCallback(key: AnyHashable(matchValue)) { newValue in
            if newValue == matchValue {
                _ = childRef.focus()
            } else {
                _ = childRef.blur()
            }
        }

        // Apply initial focus if already set to our value
        if focusState.wrappedValue == value {
            let applyFocus = webMakeClosure { _ in
                _ = childRef.focus()
                return .undefined
            }
            _ = JSObject.global.requestAnimationFrame!(applyFocus)
        }

        return child
    }
}

// MARK: - Animation modifier views

/// Map an Animation.Curve to a CSS timing function string.
func webCSSTimingFunction(_ curve: Animation.Curve) -> String {
    switch curve {
    case .linear: return "linear"
    case .easeIn: return "ease-in"
    case .easeOut: return "ease-out"
    case .easeInOut: return "ease-in-out"
    case .spring: return "cubic-bezier(0.5, 1.8, 0.3, 0.8)"
    }
}

/// Marks an effect's wrapper for the two-phase rebuild animation
/// (docs/architecture/web-animation-two-phase-rebuild.md). Rendered under an
/// animation (`.animation(_:value:)` around it, or the rebuild's
/// `withAnimation`), it also records that animation's CSS transition, and
/// the next rebuild animates it from the value it has now.
func webMarkAnimatable(_ wrapper: JSValue, role: String) {
    _ = wrapper.setAttribute("data-anim-role", role)
    if let anim = getCurrentAnimation() {
        _ = wrapper.setAttribute(webAnimTransitionAttribute, webCSSTransition(anim))
    }
}

/// The attribute holding the CSS transition a marked wrapper animates with.
let webAnimTransitionAttribute = "data-anim-transition"

/// `transition` for an animation: every property, its duration and curve.
func webCSSTransition(_ anim: Animation) -> String {
    "all \(anim.duration)s \(webCSSTimingFunction(anim.curve))"
}

extension OpacityView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let child = webRenderView(content)
        let wrapper = document.createElement("div")
        wrapper.style = .string("display: inline-block; opacity: \(opacity);")
        webMarkAnimatable(wrapper, role: "opacity")
        _ = wrapper.appendChild(child)
        webAdoptFlexRoot(wrapper, child: child)
        return wrapper
    }
}

extension OffsetView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let child = webRenderView(content)
        let wrapper = document.createElement("div")
        wrapper.style = .string("display: inline-block; transform: translate(\(x)px, \(y)px);")
        webMarkAnimatable(wrapper, role: "offset")
        _ = wrapper.appendChild(child)
        webAdoptFlexRoot(wrapper, child: child)
        return wrapper
    }
}

extension ScaleEffectView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let child = webRenderView(content)
        let wrapper = document.createElement("div")
        let scale = scaleX == scaleY ? "scale(\(scaleX))" : "scale(\(scaleX), \(scaleY))"
        wrapper.style = .string("display: inline-block; transform: \(scale); transform-origin: center;")
        webMarkAnimatable(wrapper, role: "scale")
        _ = wrapper.appendChild(child)
        webAdoptFlexRoot(wrapper, child: child)
        return wrapper
    }
}

extension AnimatedView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        // Scope currentAnimation into TLS so descendant modifier renderers
        // and the containing WebViewHost can see it.
        let previous = getCurrentAnimation()
        setCurrentAnimation(animation)
        defer { setCurrentAnimation(previous) }

        let element = webRenderView(content)
        if let anim = animation ?? previous {
            let timing = webCSSTimingFunction(anim.curve)
            _ = element.style.setProperty("transition", "all \(anim.duration)s \(timing)")
        }
        return element
    }
}

// MARK: - Text formatting Web extensions

// As in SwiftUI, both are environment values, which each text reads as it is
// built: the inner one wins, and a view that rebuilds itself keeps them (#651).

private struct WebLineLimitKey: EnvironmentKey { static var defaultValue: Int? { nil } }
private struct WebTruncationModeKey: EnvironmentKey { static var defaultValue: TruncationMode? { nil } }
private struct WebInListRowKey: EnvironmentKey { static var defaultValue: Bool { false } }

extension EnvironmentValues {
    var webLineLimit: Int? {
        get { self[WebLineLimitKey.self] }
        set { self[WebLineLimitKey.self] = newValue }
    }
    var webTruncationMode: TruncationMode? {
        get { self[WebTruncationModeKey.self] }
        set { self[WebTruncationModeKey.self] = newValue }
    }
    /// In a List row a link's title wraps, so it takes the limit around it.
    var webInListRow: Bool {
        get { self[WebInListRowKey.self] }
        set { self[WebInListRowKey.self] = newValue }
    }
}

private func webRendering<R>(with change: (inout EnvironmentValues) -> Void, _ body: () -> R) -> R {
    let previous = getCurrentEnvironment()
    var environment = previous
    change(&environment)
    setCurrentEnvironment(environment)
    defer { setCurrentEnvironment(previous) }
    return body()
}

extension LineLimitView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        webRendering(with: { $0.webLineLimit = lineLimit }) { webRenderView(content) }
    }
}

extension TruncationModeView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        webRendering(with: { $0.webTruncationMode = mode }) { webRenderView(content) }
    }
}

// Around a ForEach or Group each view gets the setting, and stays a view of
// the stack it is in.
extension LineLimitView: _DistributableModifierView {
    public var _distributableContent: any View { content }
    public func _applied(to child: any View) -> any View {
        func wrap<C: View>(_ c: C) -> any View { c.lineLimit(lineLimit) }
        return wrap(child)
    }
}

extension TruncationModeView: _DistributableModifierView {
    public var _distributableContent: any View { content }
    public func _applied(to child: any View) -> any View {
        func wrap<C: View>(_ c: C) -> any View { c.truncationMode(mode) }
        return wrap(child)
    }
}

/// How a text's lines are cut.
enum WebTextCut: Equatable { case none, oneLine(TruncationMode), lines(Int) }

/// A truncation mode shows one line, but for `.tail` with more lines allowed.
/// A Text with line breaks is cut by lines.
func webTextCut(limit: Int?, mode: TruncationMode?, multiline: Bool) -> WebTextCut {
    if let mode, mode != .tail || (limit ?? 1) == 1 { return .oneLine(mode) }
    guard let limit else { return .none }
    return limit == 1 && !multiline ? .oneLine(.tail) : .lines(limit)
}

/// A string that isn't a `Text`, such as the title of a Label.
private func webPlainText(_ string: String) -> JSValue {
    let text = document.createElement("span")
    text.textContent = .string(string)
    _ = text.setAttribute(webPlainTextAttribute, "")
    return text
}

/// `text`, an element that shows a string, cut as the environment says.
func webLimitedText(_ text: JSValue) -> JSValue {
    let limited = webCutText(text)
    if text.hasAttribute("data-hosted-kind").boolean == true, limited != text {
        // A stack spaces it as the Text it is.
        webSetSpacingRole(limited, .text)
    }
    return limited
}

private func webCutText(_ text: JSValue) -> JSValue {
    let environment = getCurrentEnvironment()
    let cut = webTextCut(limit: environment.webLineLimit, mode: environment.webTruncationMode,
                         multiline: text.hasAttribute(webMultilineTextAttribute).boolean == true)
    let line = document.createElement("div")
    switch cut {
    case .none:
        return text
    case .lines(let limit):
        line.style = .string(webLineLimitCSS(limit, multiline: true))
        _ = line.appendChild(text)
        return line
    case .oneLine(.middle):
        // CSS can't cut in the middle: fit "prefix…suffix" by measuring.
        let outer = webMiddleTruncation(text)
        _ = outer.setAttribute(webOneLineAttribute, "")
        return outer
    case .oneLine(let mode):
        // A right-to-left line has its "…" at the start.
        line.style = .string(webLineLimitCSS(1) + (mode == .head ? " direction: rtl;" : ""))
        _ = line.appendChild(text)
    }
    // One line that doesn't fit is cut with "…" instead of overflowing:
    // this grid can shrink below the line's width, so a frame or a stack
    // around it isn't widened to the whole line.
    let shrinkable = document.createElement("div")
    shrinkable.style = .string(webShrinkableLineCSS)
    _ = shrinkable.setAttribute(webOneLineAttribute, "")
    _ = shrinkable.appendChild(line)
    return shrinkable
}

/// On a text kept to one line: in a row it shares the width (`webShareRowWidth`).
private let webOneLineAttribute = "data-one-line"

/// A container as wide as its one line of content, or narrower when that
/// doesn't fit: its column is at least 0 and at most the line's width.
let webShrinkableLineCSS = "display: grid; grid-template-columns: minmax(0, max-content);"

/// CSS for `.lineLimit(limit)`. A multiline Text (with "\n") limited to one
/// line shows its first line with an ellipsis, as in SwiftUI.
func webLineLimitCSS(_ limit: Int, multiline: Bool = false) -> String {
    if limit == 1 && !multiline {
        // Inside webShrinkableLineCSS, which sets its width.
        return "white-space: nowrap; overflow: hidden; text-overflow: ellipsis;"
    }
    // Multi-line clamp; it wraps in a one-line title too.
    return "white-space: normal; display: -webkit-box; -webkit-line-clamp: \(limit); -webkit-box-orient: vertical; overflow: hidden;"
}

// MARK: - Middle truncation (#130)

/// `.truncationMode(.middle)`: one line cut as "prefix…suffix", as in
/// SwiftUI. The line keeps the width of its whole text (an invisible copy
/// sits in the same grid cell), so it can shrink below it and grow back;
/// a ResizeObserver fits the visible text to the width it gets. Until the
/// first fit, and for a Text with line breaks, the cut is at the end
/// (CSS ellipsis). The line is never wrapped (white-space: nowrap), so a
/// `.lineLimit` above 1 also shows one line here, as with `.head`/`.tail`.
func webMiddleTruncation(_ child: JSValue) -> JSValue {
    let outer = document.createElement("div")
    outer.style = .string(webShrinkableLineCSS + " " + webMiddleTruncationOuterCSS)

    // Sets the width: the whole text, invisible, as tall as nothing. Not a
    // hosted node: its kind tags are dropped so slot capture skips it.
    let ghost = child.cloneNode(true)
    webStripHostedNodeKinds(ghost)
    let ghostBox = document.createElement("div")
    ghostBox.style = .string(webMiddleTruncationGhostCSS)
    _ = ghostBox.setAttribute("aria-hidden", "true")
    _ = ghostBox.appendChild(ghost)

    let visible = document.createElement("div")
    visible.style = .string(webMiddleTruncationVisibleCSS)
    _ = visible.appendChild(child)
    _ = outer.appendChild(visible)
    _ = outer.appendChild(ghostBox)

    // One with line breaks isn't cut in the middle.
    let text = child
    guard text.hasAttribute(webMultilineTextAttribute).boolean != true,
          let full = text.textContent.string else { return outer }

    var lastWidth = -1.0
    var observer: JSValue = .undefined
    let callback = webMakeClosure { _ in
        guard outer.isConnected.boolean == true else {
            // Removed (or replaced by a rebuild): stop observing.
            _ = observer.disconnect()
            return .undefined
        }
        let width = visible.clientWidth.number ?? 0
        guard width != lastWidth else { return .undefined }
        lastWidth = width
        text.textContent = .string(webFitMiddle(full) { candidate in
            text.textContent = .string(candidate)
            let right = text.getBoundingClientRect().right.number ?? 0
            let limit = (visible.getBoundingClientRect().left.number ?? 0) + width
            return right <= limit + 0.5
        })
        return .undefined
    }
    observer = JSObject.global.ResizeObserver.function!.new(callback).jsValue
    _ = observer.observe(visible)
    return outer
}

let webMiddleTruncationOuterCSS = "direction: ltr; overflow: hidden;"
/// In the grid's one cell, over the ghost; may shrink below its text.
let webMiddleTruncationVisibleCSS = "grid-area: 1 / 1; min-width: 0; overflow: hidden; white-space: nowrap; text-overflow: ellipsis;"
/// In the same cell: gives the column its whole-text width, shows nothing.
let webMiddleTruncationGhostCSS = "grid-area: 1 / 1; min-width: 0; height: 0; overflow: hidden; visibility: hidden; white-space: nowrap;"

/// Drop the hosted-kind tags of `element` and everything inside it.
func webStripHostedNodeKinds(_ element: JSValue) {
    _ = element.removeAttribute("data-hosted-kind")
    let tagged = element.querySelectorAll("[data-hosted-kind]")
    for i in 0..<Int(tagged.length.number ?? 0) {
        _ = tagged[i].removeAttribute("data-hosted-kind")
    }
}

/// `text` cut in the middle to `kept` characters plus "…": the first half
/// (rounded down) and the last half, without the spaces next to the "…".
/// `text` itself when `kept` covers all of it.
func webMiddleTruncated(_ text: String, keeping kept: Int) -> String {
    let characters = Array(text)
    guard kept < characters.count else { return text }
    let kept = max(0, kept)
    let prefix = characters[..<(kept / 2)]
    let suffix = characters[(characters.count - (kept - kept / 2))...]
    return String(prefix.reversed().drop(while: \.isWhitespace).reversed())
        + "…"
        + String(suffix.drop(while: \.isWhitespace))
}

/// The longest middle cut of `text` that `fits` (just "…" if none does);
/// `text` itself when it fits whole. `fits` is checked O(log n) times.
func webFitMiddle(_ text: String, fits: (String) -> Bool) -> String {
    if fits(text) { return text }
    var low = 0, high = text.count - 1   // keep `low` characters: fits
    var best = webMiddleTruncated(text, keeping: 0)
    while low <= high {
        let mid = (low + high) / 2
        let candidate = webMiddleTruncated(text, keeping: mid)
        if fits(candidate) {
            best = candidate
            low = mid + 1
        } else {
            high = mid - 1
        }
    }
    return best
}

extension LineSpacingView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let child = webRenderView(content)
        let wrapper = document.createElement("div")
        wrapper.style = .string("display: inline-block; line-height: calc(1em + \(spacing)px);")
        _ = wrapper.appendChild(child)
        webAdoptFlexRoot(wrapper, child: child)
        return wrapper
    }
}

extension MultilineTextAlignmentView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let child = webRenderView(content)
        let wrapper = document.createElement("div")
        let align: String
        switch alignment {
        case .leading:  align = "left"
        case .center:   align = "center"
        case .trailing: align = "right"
        }
        wrapper.style = .string("text-align: \(align);")
        _ = wrapper.appendChild(child)
        webAdoptFlexRoot(wrapper, child: child)
        return wrapper
    }
}

// MARK: - Shape Web extensions

private let svgNS = "http://www.w3.org/2000/svg"

/// Create an SVG container that fills available space.
private func webCreateSVGContainer() -> JSValue {
    let svg = JSObject.global.document.createElementNS(svgNS, "svg")
    _ = svg.setAttribute("width", "100%")
    _ = svg.setAttribute("height", "100%")
    svg.style = .string("display: block;")
    return svg
}

/// Create an SVG shape element for a given shape, using viewBox for sizing.
private func webCreateShapeSVG<S: Shape>(_ shape: S, fill: String, stroke: String? = nil, strokeWidth: Double? = nil) -> JSValue {
    let svg = JSObject.global.document.createElementNS(svgNS, "svg")
    _ = svg.setAttribute("width", "100%")
    _ = svg.setAttribute("height", "100%")
    _ = svg.setAttribute("viewBox", "0 0 100 100")
    _ = svg.setAttribute("preserveAspectRatio", "none")
    svg.style = .string("display: block;")

    let el: JSValue
    if shape is Circle {
        el = JSObject.global.document.createElementNS(svgNS, "circle")
        _ = el.setAttribute("cx", "50")
        _ = el.setAttribute("cy", "50")
        _ = el.setAttribute("r", "50")
    } else if shape is Ellipse {
        el = JSObject.global.document.createElementNS(svgNS, "ellipse")
        _ = el.setAttribute("cx", "50")
        _ = el.setAttribute("cy", "50")
        _ = el.setAttribute("rx", "50")
        _ = el.setAttribute("ry", "50")
    } else if let rr = shape as? RoundedRectangle {
        el = JSObject.global.document.createElementNS(svgNS, "rect")
        _ = el.setAttribute("width", "100")
        _ = el.setAttribute("height", "100")
        // Scale corner radius relative to viewBox (0-100 range)
        let rx = min(rr.cornerRadius, 50)
        _ = el.setAttribute("rx", "\(rx)")
    } else if shape is Capsule {
        el = JSObject.global.document.createElementNS(svgNS, "rect")
        _ = el.setAttribute("width", "100")
        _ = el.setAttribute("height", "100")
        _ = el.setAttribute("rx", "50")
    } else {
        // Rectangle or fallback
        el = JSObject.global.document.createElementNS(svgNS, "rect")
        _ = el.setAttribute("width", "100")
        _ = el.setAttribute("height", "100")
    }

    _ = el.setAttribute("fill", fill)
    if let stroke, let strokeWidth {
        _ = el.setAttribute("stroke", stroke)
        _ = el.setAttribute("stroke-width", "\(strokeWidth)")
        _ = el.setAttribute("fill", "none")
    }

    _ = svg.appendChild(el)
    return svg
}

extension Circle: WebRenderable {
    public func webCreateElement() -> JSValue {
        webCreateShapeSVG(self, fill: "currentColor")
    }
}

extension SwiftOpenUI.Rectangle: WebRenderable {
    public func webCreateElement() -> JSValue {
        webCreateShapeSVG(self, fill: "currentColor")
    }
}

extension RoundedRectangle: WebRenderable {
    public func webCreateElement() -> JSValue {
        webCreateShapeSVG(self, fill: "currentColor")
    }
}

extension Capsule: WebRenderable {
    public func webCreateElement() -> JSValue {
        webCreateShapeSVG(self, fill: "currentColor")
    }
}

extension Ellipse: WebRenderable {
    public func webCreateElement() -> JSValue {
        webCreateShapeSVG(self, fill: "currentColor")
    }
}

extension FilledShape: WebRenderable {
    public func webCreateElement() -> JSValue {
        let css = color.cssColor
        return webCreateShapeSVG(shape, fill: css)
    }
}

extension StrokedShape: WebRenderable {
    public func webCreateElement() -> JSValue {
        let css = color.cssColor
        return webCreateShapeSVG(shape, fill: "none", stroke: css, strokeWidth: style.lineWidth)
    }
}

// MARK: - Clip modifier Web extensions

/// Build a CSS clip-path value for a known shape type.
func webClipPathCSS<S: Shape>(_ shape: S) -> String? {
    if shape is Circle {
        return "clip-path: circle(50%);"
    } else if shape is Ellipse {
        return "clip-path: ellipse(50% 50%);"
    } else if let rr = shape as? RoundedRectangle {
        return "clip-path: inset(0 round \(Int(rr.cornerRadius))px);"
    } else if shape is Capsule {
        return "clip-path: inset(0 round 9999px);"
    } else if shape is SwiftOpenUI.Rectangle {
        return nil // Rectangle clip is just overflow: hidden
    }
    return nil // A shape of its own: webClip(_:to:)
}

/// `path` as the data of an SVG path, which CSS takes as `path("…")`: closed
/// where it's open, as a fill is. Arcs and ellipses are Béziers. Without an
/// area it is one point, as an empty one wouldn't clip.
func webSVGPathData(_ path: Path) -> String {
    var data = "M0 0"
    /// After a closed subpath a line or curve starts from its start.
    var hasPoint = false
    func text(_ point: CGPoint) -> String {
        func number(_ value: CGFloat) -> String {
            value.isFinite ? "\((Double(value) * 1000).rounded() / 1000)" : "0"
        }
        return "\(number(point.x)) \(number(point.y))"
    }
    func move(_ point: CGPoint) { data += "M" + text(point); hasPoint = true }
    func line(_ point: CGPoint) { if hasPoint { data += "L" + text(point) } else { move(point) } }
    func arc(_ center: CGPoint, _ rx: CGFloat, _ ry: CGFloat, from start: CGFloat, sweep: CGFloat) {
        func point(_ angle: CGFloat, _ t: CGFloat) -> CGPoint {
            CGPoint(x: center.x + rx * (cos(angle) - t * sin(angle)), y: center.y + ry * (sin(angle) + t * cos(angle)))
        }
        line(point(start, 0))
        let pieces = Int((abs(sweep) / (.pi / 2)).rounded(.up))
        guard pieces > 0 else { return }
        let step = sweep / CGFloat(pieces), t = 4 / 3 * tan(step / 4)
        for i in 0..<pieces {
            let a = start + CGFloat(i) * step, b = a + step
            data += "C" + text(point(a, t)) + " " + text(point(b, -t)) + " " + text(point(b, 0))
        }
    }
    for element in path.elements {
        switch element {
        case .moveTo(let point): move(point)
        case .lineTo(let point): line(point)
        case .curve(let end, let c1, let c2):
            if hasPoint { data += "C" + text(c1) + " " + text(c2) + " " + text(end) } else { move(end) }
        case .arc(let center, let radius, let start, let end, let clockwise):
            arc(center, radius, radius, from: start, sweep: webArcSweep(from: start, to: end, clockwise: clockwise))
        case .ellipse(let center, let rx, let ry):
            move(CGPoint(x: center.x + rx, y: center.y))
            arc(center, rx, ry, from: 0, sweep: 2 * .pi)
            data += "Z"
            hasPoint = false
        case .closeSubpath:
            if hasPoint { data += "Z" }
        }
    }
    return data
}

/// The signed sweep of an arc as SwiftUI draws it (measured, #692): a turn or
/// more in the direction asked is a full circle. Otherwise what is left after
/// whole turns counts, and nothing left is a full circle too.
func webArcSweep(from start: CGFloat, to end: CGFloat, clockwise: Bool) -> CGFloat {
    let turn = 2 * CGFloat.pi, rounding: CGFloat = 1e-6
    let angle = clockwise ? start - end : end - start
    guard angle.isFinite, abs(angle) > rounding else { return 0 }
    var rest = angle.truncatingRemainder(dividingBy: turn)
    if rest < 0 { rest += turn }
    if angle >= turn || rest < rounding { rest = turn }
    return clockwise ? -rest : rest
}

/// Clip `element` to the path that `shape` has in its size, whenever that
/// changes. Nothing else clips it: a path larger than the view shows what
/// reaches past it, as in SwiftUI.
private func webClip(_ element: JSValue, to shape: some Shape) {
    func clip(_ width: Double, _ height: Double) {
        let path = shape.path(in: CGRect(x: 0, y: 0, width: width, height: height))
        _ = element.style.setProperty("clip-path", "path(\"\(webSVGPathData(path))\")")
    }
    var lastSize = (-1.0, -1.0)
    var observer: JSValue = .undefined
    let callback = webMakeClosure { entries in
        guard element.isConnected.boolean == true else {
            _ = observer.disconnect()
            return .undefined
        }
        guard let size = webObservedContentSize(entries), size != lastSize else { return .undefined }
        lastSize = size
        clip(size.width, size.height)
        return .undefined
    }
    observer = JSObject.global.ResizeObserver.function!.new(callback).jsValue
    _ = observer.observe(element)
}

extension ClipShapeView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let child = webRenderView(content)
        let wrapper = document.createElement("div")
        if let clipCSS = webClipPathCSS(shape) {
            wrapper.style = .string("display: inline-block; overflow: hidden; \(clipCSS)")
        } else if shape is SwiftOpenUI.Rectangle {
            wrapper.style = "display: inline-block; overflow: hidden;"
        } else {
            wrapper.style = "display: inline-block;"
            webClip(wrapper, to: shape)
        }
        _ = wrapper.appendChild(child)
        // The clip takes its content's size, so it expands with it.
        webAdoptFlexRoot(wrapper, child: child)
        return wrapper
    }
}

extension ClippedView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let child = webRenderView(content)
        let wrapper = document.createElement("div")
        wrapper.style = .string("display: inline-block; overflow: hidden;")
        _ = wrapper.appendChild(child)
        webAdoptFlexRoot(wrapper, child: child)
        return wrapper
    }
}

// MARK: - onSubmit Web extension

extension OnSubmitView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        var env = getCurrentEnvironment()
        env.submitAction = SubmitAction(handler: action)
        let prev = getCurrentEnvironment()
        setCurrentEnvironment(env)
        defer { setCurrentEnvironment(prev) }
        return webRenderView(content)
    }
}

extension KeyboardShortcutView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let prev = getCurrentEnvironment()
        var env = prev
        env.keyboardShortcut = shortcut
        setCurrentEnvironment(env)
        defer { setCurrentEnvironment(prev) }
        return webRenderView(content)
    }
}

extension FocusedValueView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        // Active-window focused values not yet implemented for Web backend.
        return webRenderView(content)
    }
}

extension DropDestinationView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        // Drop destination not yet implemented for Web backend.
        return webRenderView(content)
    }
}

// MARK: - Tag Web extension

extension TagView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        setCurrentTagValue(tagValue)
        defer { clearCurrentTagValue() }
        return webRenderView(content)
    }
}

// MARK: - fullScreenCover Web extension

extension FullScreenCoverView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let child = withViewPathComponent(.child(0)) { webRenderView(content) }
        let wrapper = document.createElement("div")
        wrapper.style = .string("display: inline-block;")
        _ = wrapper.appendChild(child)
        webAdoptFlexRoot(wrapper, child: child)

        // Tracked as a sheet is: onDismiss runs once when the cover goes
        // away, by its dismiss action or by isPresented set to false.
        let host = WebViewHost.currentRebuilding
        let sheetKey = host?.sheetKey(for: Self.self)
        if webTrackOwnReads({ isPresented.wrappedValue }) {
            if let sheetKey { host?.currentSheetState[sheetKey] = onDismiss }
            // Escape doesn't close a cover, as in SwiftUI: only its content does.
            let overlay = webMakeModal(css: "background: white; overflow: auto;", onEscape: nil)

            let binding = isPresented
            var env = getCurrentEnvironment()
            env.dismiss = DismissAction { binding.wrappedValue = false }
            env.webSheetDismiss = nil
            env.webInListRow = false
            let prevEnv = getCurrentEnvironment()
            setCurrentEnvironment(env)
            let coverChild = withViewPathComponent(.child(1)) { webRenderView(coverContent) }
            setCurrentEnvironment(prevEnv)

            _ = overlay.appendChild(coverChild)
            _ = wrapper.appendChild(overlay)
        }

        return wrapper
    }
}

// MARK: - Aspect ratio Web extension

extension AspectRatioView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let child = webRenderView(content)
        let wrapper = document.createElement("div")
        var css = "display: inline-block;"
        if let ratio {
            css += " aspect-ratio: \(ratio);"
        }
        switch contentMode {
        case .fit:
            css += " object-fit: contain; max-width: 100%; max-height: 100%;"
        case .fill:
            css += " object-fit: cover; overflow: hidden; width: 100%; height: 100%;"
        }
        wrapper.style = .string(css)
        _ = wrapper.appendChild(child)
        return wrapper
    }
}

// MARK: - Gradient Web extensions

private func webGradientStopsCSS(_ stops: [Gradient.Stop]) -> String {
    stops.map { stop in
        let c = stop.color
        let r = Int(c.red * 255)
        let g = Int(c.green * 255)
        let b = Int(c.blue * 255)
        let a = c.alpha
        return "rgba(\(r), \(g), \(b), \(a)) \(Int(stop.location * 100))%"
    }.joined(separator: ", ")
}

private func webUnitPointToDeg(start: UnitPoint, end: UnitPoint) -> String {
    // Map common unit point pairs to CSS gradient directions
    let dx = end.x - start.x
    let dy = end.y - start.y
    if dx == 0 && dy > 0 { return "180deg" }     // top to bottom
    if dx == 0 && dy < 0 { return "0deg" }       // bottom to top
    if dy == 0 && dx > 0 { return "90deg" }      // left to right
    if dy == 0 && dx < 0 { return "270deg" }     // right to left
    if dx > 0 && dy > 0 { return "135deg" }      // topLeading to bottomTrailing
    if dx < 0 && dy > 0 { return "225deg" }      // topTrailing to bottomLeading
    if dx > 0 && dy < 0 { return "45deg" }       // bottomLeading to topTrailing
    if dx < 0 && dy < 0 { return "315deg" }      // bottomTrailing to topLeading
    return "180deg" // fallback: top to bottom
}

// A gradient takes all the space it's offered, as a Color does: a stack or
// frame sizes it through data-flex, and the percentages fill other
// containers.
let webGradientFlexAxes: Axis = [.horizontal, .vertical]

func webGradientCSS(background: String?) -> String {
    "width: 100%; height: 100%;" + (background.map { " background: \($0);" } ?? "")
}

extension LinearGradient: WebRenderable {
    public func webCreateElement() -> JSValue {
        let div = document.createElement("div")
        let stops = webGradientStopsCSS(gradient.stops)
        let angle = webUnitPointToDeg(start: startPoint, end: endPoint)
        div.style = .string(webGradientCSS(
            background: stops.isEmpty ? nil : "linear-gradient(\(angle), \(stops))"))
        webSetFlexAxes(div, webGradientFlexAxes)
        return div
    }
}

extension RadialGradient: WebRenderable {
    public func webCreateElement() -> JSValue {
        let div = document.createElement("div")
        let stops = webGradientStopsCSS(gradient.stops)
        let cx = Int(center.x * 100)
        let cy = Int(center.y * 100)
        div.style = .string(webGradientCSS(
            background: stops.isEmpty ? nil : "radial-gradient(circle at \(cx)% \(cy)%, \(stops))"))
        webSetFlexAxes(div, webGradientFlexAxes)
        return div
    }
}

// MARK: - Text decoration Web extensions

extension BoldView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let child = webRenderView(content)
        let wrapper = document.createElement("span")
        wrapper.style = .string(webTextWeightCSS(700))
        webSetSpacingRole(wrapper, .content)
        _ = wrapper.appendChild(child)
        webAdoptFlexRoot(wrapper, child: child)
        return wrapper
    }
}

extension ItalicView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let child = webRenderView(content)
        let wrapper = document.createElement("span")
        wrapper.style = .string("font-style: italic;")
        webSetSpacingRole(wrapper, .content)
        _ = wrapper.appendChild(child)
        webAdoptFlexRoot(wrapper, child: child)
        return wrapper
    }
}

extension FontWeightView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let child = webRenderView(content)
        let wrapper = document.createElement("span")
        wrapper.style = .string(webTextWeightCSS(webFontWeight(weight)))
        webSetSpacingRole(wrapper, .content)
        _ = wrapper.appendChild(child)
        webAdoptFlexRoot(wrapper, child: child)
        return wrapper
    }
}

extension UnderlineView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue { webDecorated(content, webUnderlineAttribute, isActive) }
}

extension StrikethroughView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue { webDecorated(content, webStrikethroughAttribute, isActive) }
}

private let webUnderlineAttribute = "data-underline"
private let webStrikethroughAttribute = "data-strikethrough"
/// On an element that shows a string of its own, other than a Text or a label.
private let webPlainTextAttribute = "data-plain-text"

/// `.underline` and `.strikethrough` set a CSS variable, which the texts inside
/// read: the nearest one wins, also `.underline(false)` in an underlined view.
/// A `text-decoration` on the view itself couldn't be undone further in.
let webDecorationStyles = """
    [\(webUnderlineAttribute)="true"] { --swiftopenui-underline: underline; }
    [\(webUnderlineAttribute)="false"] { --swiftopenui-underline: ; }
    [\(webStrikethroughAttribute)="true"] { --swiftopenui-strikethrough: line-through; }
    [\(webStrikethroughAttribute)="false"] { --swiftopenui-strikethrough: ; }
    [data-hosted-kind="text"], label, [\(webPlainTextAttribute)] { text-decoration-line: var(--swiftopenui-underline,) var(--swiftopenui-strikethrough,); }
    """

private var _webDecorationStylesInstalled = false

/// Sets it on the content's own element: a wrapper would change the layout.
private func webDecorated<V: View>(_ content: V, _ attribute: String, _ isActive: Bool) -> JSValue {
    if !_webDecorationStylesInstalled {
        _webDecorationStylesInstalled = true
        let style = document.createElement("style")
        style.textContent = .string(webDecorationStyles)
        _ = document.head.appendChild(style)
    }
    let child = webRenderView(content)
    // The inner of two wins.
    if child.hasAttribute(attribute).boolean != true { _ = child.setAttribute(attribute, "\(isActive)") }
    return child
}

extension TextCaseView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let child = webRenderView(content)
        // The inner of two wins.
        if child.style.getPropertyValue("text-transform").string?.isEmpty ?? true {
            _ = child.style.setProperty("text-transform", webTextTransform(textCase))
        }
        return child
    }
}

/// Nil undoes a `.textCase` further out.
func webTextTransform(_ textCase: TextCaseType?) -> String {
    switch textCase {
    case .uppercase: return "uppercase"
    case .lowercase: return "lowercase"
    case nil: return "none"
    }
}

// MARK: - ScrollViewReader + ID Web extensions

extension IdView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let element = withViewPathComponent(.explicit(AnyHashable(id))) { webRenderView(content) }
        webMarkScrollTarget(element, AnyHashable(id), as: webViewIDAttribute)
        return element
    }
}

/// The attributes with the ids an element has for `scrollTo`, by hash value:
/// its `.id(_:)`s, and those of the `ForEach` elements it belongs to. They go
/// with the element, so they can't name a removed one or keep it alive, and a
/// reader finds only those in its own content.
private let webViewIDAttribute = "data-view-id"
private let webScrollTargetAttribute = "data-scroll-target"

private func webMarkScrollTarget(_ element: JSValue, _ path: ViewPath) {
    for case .element(let id) in path.components {
        webMarkScrollTarget(element, id, as: webScrollTargetAttribute)
    }
}

private func webMarkScrollTarget(_ element: JSValue, _ id: AnyHashable, as attribute: String) {
    guard element.setAttribute.function != nil else { return }
    let others = element.getAttribute(attribute).string.map { $0 + " " } ?? ""
    _ = element.setAttribute(attribute, "\(others)\(id.hashValue)")
}

/// What `scrollTo(id)` goes to in the reader's content, as in SwiftUI: the
/// first view with that `.id(_:)`, else the first one of the `ForEach`
/// element with that id. A view outside the reader isn't found.
private func webScrollTarget(_ id: AnyHashable, in content: JSValue?) -> JSValue? {
    guard let content, content.isConnected.boolean == true else { return nil }
    for attribute in [webViewIDAttribute, webScrollTargetAttribute] {
        let selector = "[\(attribute)~=\"\(id.hashValue)\"]"
        if content.matches(selector).boolean == true { return content }
        let found = content.querySelector(selector)
        if !found.isNull { return found }
    }
    return nil
}

/// Where a scroll view showing `viewport` points from `offset` goes for a view
/// of `length` at `start` of its content. As in SwiftUI (measured, #705): with
/// an anchor, that point of the view meets the same point of the visible area;
/// without one it moves as little as needed, and stays if the view is visible
/// or fills the area. The browser keeps the result within the content.
func webScrollOffset(from offset: Double, viewport: Double, to start: Double, length: Double, anchor: Double?) -> Double {
    if let anchor { return start + anchor * (length - viewport) }
    let end = start + length
    let startIsIn = start >= offset, endIsIn = end <= offset + viewport
    if startIsIn == endIsIn { return offset }
    return startIsIn == (length <= viewport) ? end - viewport : start
}

/// Scroll the innermost scroll view around `element` to it, and none further
/// out, as in SwiftUI. One whose content fits it is passed over: without a
/// limit to its height, it's the one around it, or the page, that scrolls.
private func webScrollToElement(_ element: JSValue, anchor: UnitPoint?) {
    // In a tab that isn't shown it has no place.
    guard webNumber(element.getClientRects().length) > 0 else { return }
    var horizontalIsDone = false

    /// Whether `view` scrolled, and there's nothing to do further out.
    func scroll(_ view: JSValue, isPage: Bool = false) -> Bool {
        let style = JSObject.global.getComputedStyle!(view)
        func canScroll(_ overflow: JSValue) -> Bool { isPage || ["auto", "scroll"].contains(overflow.string) }
        let vertical = canScroll(style.overflowY) && webNumber(view.scrollHeight) > webNumber(view.clientHeight)
        let horizontal = !horizontalIsDone && canScroll(style.overflowX) && webNumber(view.scrollWidth) > webNumber(view.clientWidth)
        let target = element.getBoundingClientRect(), box = view.getBoundingClientRect()
        /// Along one axis. The boxes are as shown, so under a `.scaleEffect`.
        func scroll(_ offset: JSValue, _ viewport: JSValue, _ border: JSValue, _ start: JSValue, _ length: JSValue,
                    _ boxStart: JSValue, _ boxLength: JSValue, _ unscaled: JSValue, _ anchor: Double?) -> JSValue {
            // `unscaled` is rounded, so a difference below a point is no scale.
            let shown = webNumber(boxLength), full = webNumber(unscaled)
            let scale = isPage || shown == 0 || full == 0 || abs(shown - full) < 1 ? 1 : shown / full
            let inView = isPage ? webNumber(start) : (webNumber(start) - webNumber(boxStart)) / scale - webNumber(border)
            return .number(webScrollOffset(from: webNumber(offset), viewport: webNumber(viewport), to: inView + webNumber(offset),
                                           length: webNumber(length) / scale, anchor: anchor))
        }
        if vertical {
            view.scrollTop = scroll(view.scrollTop, view.clientHeight, view.clientTop, target.top, target.height,
                                    box.top, box.height, view.offsetHeight, anchor?.y)
        }
        if horizontal {
            view.scrollLeft = scroll(view.scrollLeft, view.clientWidth, view.clientLeft, target.left, target.width,
                                     box.left, box.width, view.offsetWidth, anchor?.x)
            horizontalIsDone = true
        }
        // A List can have a row that is too wide, and its height from its rows.
        return vertical || horizontal && !canScroll(style.overflowY)
    }

    var view: JSValue = element.parentElement
    while !view.isNull, !view.isUndefined, view != document.body, view != document.documentElement {
        // What is behind a sheet isn't around its content. A popover moves with
        // the page, which may be all that can show the rest of a tall one.
        if scroll(view) || view.matches("[\(webModalAttribute)]").boolean == true { return }
        view = view.parentElement
    }
    _ = scroll(document.scrollingElement, isPage: true)
}

private func webNumber(_ value: JSValue) -> Double { value.number ?? 0 }

/// A reader's content, which its proxy searches: made after the proxy. Kept
/// by the reader's identity, so a proxy from before a rebuild (in a `Task`)
/// finds the new content.
private final class WebReaderContent {
    var element: JSValue?
}

extension ScrollViewReader: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let lifecycle = WebViewHost.currentBuilding?.lifecycle
        let identity = lifecycle?.recorder.record(Self.self)
        let rendered = lifecycle?.restorable.value(WebReaderContent.self, for: identity) ?? WebReaderContent()
        lifecycle?.restorable.set(rendered, for: identity)
        var proxy = ScrollViewProxy()
        proxy.scrollToAction = { anyID, anchor in
            func scroll() -> Bool {
                guard var element = webScrollTarget(anyID, in: rendered.element) else { return false }
                // A Group has no box of its own to scroll to.
                while JSObject.global.getComputedStyle!(element).display.string == "contents",
                      !element.firstElementChild.isNull {
                    element = element.firstElementChild
                }
                guard element.getBoundingClientRect.function != nil else { return false }
                webScrollToElement(element, anchor: anchor)
                return true
            }
            // A scrollTo made while a body is built (from onAppear or
            // onChange) finds its target not yet in the page: the new
            // element isn't attached yet, or not yet built, so the ID still
            // names the removed one. Look it up again on the next frame,
            // after the rebuild has restored the old offsets, so it wins.
            if !scroll() {
                let deferred = webMakeClosure { _ in
                    _ = scroll()
                    return .undefined
                }
                _ = JSObject.global.requestAnimationFrame!(deferred)
            }
        }
        let element = webRenderView(webTrackOwnReads { content(proxy) })
        rendered.element = element
        return element
    }
}

// MARK: - Popover Web extension

extension PopoverView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let child = withViewPathComponent(.child(0)) { webRenderView(content) }
        let wrapper = document.createElement("div")
        wrapper.style = .string("display: inline-block; position: relative;")
        _ = wrapper.appendChild(child)
        webAdoptFlexRoot(wrapper, child: child)

        if webTrackOwnReads({ isPresented.wrappedValue }) {
            let overlay = document.createElement("div")
            _ = overlay.setAttribute(webPopoverAttribute, "")
            overlay.style = .string("""
                position: absolute; top: 100%; left: 0; margin-top: 4px; \
                background: white; border: 1px solid #ccc; border-radius: 8px; \
                padding: 12px; box-shadow: 0 4px 12px rgba(0,0,0,0.15); \
                z-index: 10000; min-width: 150px;
                """)

            if webFlexAxes(fromAttribute: child.getAttribute(webFlexAttribute).string).contains(.vertical) {
                // Below a view that fills the window it would be out of sight.
                _ = overlay.style.setProperty("top", "auto")
                _ = overlay.style.setProperty("bottom", "4px")
            }

            // Inject dismiss action
            let binding = isPresented
            var env = getCurrentEnvironment()
            env.dismiss = DismissAction { binding.wrappedValue = false }
            env.webSheetDismiss = nil
            env.webInListRow = false
            let prevEnv = getCurrentEnvironment()
            setCurrentEnvironment(env)
            let popChild = withViewPathComponent(.child(1)) { webRenderView(popoverContent) }
            setCurrentEnvironment(prevEnv)

            _ = overlay.appendChild(popChild)
            _ = wrapper.appendChild(overlay)

            // Dismiss on outside click — deferred to next frame so the
            // presenting click doesn't immediately trigger dismissal.
            // A rebuild replaces this popover: the replaced one's listener
            // must neither stay nor dismiss (it saw every click, even one
            // inside the new popover, as outside its detached wrapper).
            // The listener is kept on the wrapper, to remove it from inside.
            let stopListening = {
                _ = JSObject.global.document.removeEventListener("click", wrapper.object?[webPopoverListenerKey] ?? .undefined)
            }
            let dismissHandler = webMakeClosure { args in
                let action = webPopoverClickAction(
                    connected: wrapper.isConnected.boolean == true,
                    inside: wrapper.contains(args[0].target).boolean == true)
                switch action {
                case .ignore:
                    break
                case .dismiss:
                    if webInteractiveDismissDisabled(in: overlay) { break }
                    binding.wrappedValue = false
                    stopListening()
                case .detach:
                    stopListening()
                }
                return .undefined
            }
            wrapper.object?[webPopoverListenerKey] = .object(dismissHandler)
            // Defer registration to avoid immediate dismiss from the presenting click
            let deferredSetup = webMakeClosure { _ in
                if wrapper.isConnected.boolean == true {
                    _ = JSObject.global.document.addEventListener("click", dismissHandler)
                }
                return .undefined
            }
            _ = JSObject.global.requestAnimationFrame!(deferredSetup)
        }

        return wrapper
    }
}

/// Where a popover's wrapper keeps its document click listener.
let webPopoverListenerKey = "_swiftOpenUIPopoverListener"

/// What a popover's document click listener does with a click.
enum WebPopoverClickAction: Equatable {
    /// A click inside the popover or its anchor: nothing.
    case ignore
    /// A click outside: close the popover and stop listening.
    case dismiss
    /// The popover left the page (closed, or replaced by a rebuild): stop
    /// listening, and leave isPresented alone.
    case detach
}

func webPopoverClickAction(connected: Bool, inside: Bool) -> WebPopoverClickAction {
    guard connected else { return .detach }
    return inside ? .ignore : .dismiss
}

// MARK: - Layout modifier Web extensions

extension PositionView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let child = webRenderView(content)
        // SwiftUI .position() places the CENTER of the view at (x, y).
        // Use CSS transform to offset by -50% of the child's own size.
        let inner = document.createElement("div")
        inner.style = .string("position: absolute; left: \(x)px; top: \(y)px; transform: translate(-50%, -50%);")
        _ = inner.appendChild(child)
        let outer = document.createElement("div")
        outer.style = .string("position: relative; display: inline-block;")
        _ = outer.appendChild(inner)
        return outer
    }
}

extension LayoutPriorityView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        // The stack reads it to weight its flexible children (webApplyLayoutPriorities).
        let element = webRenderView(content)
        _ = element.setAttribute(webLayoutPriorityAttribute, String(priority))
        return element
    }
}

extension FixedSizeView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let child = webRenderView(content)
        let wrapper = document.createElement("div")
        var css = "display: inline-block;"
        if horizontal {
            css += " flex-shrink: 0; width: max-content; white-space: nowrap;"
        }
        if vertical {
            css += " flex-shrink: 0;"
        }
        wrapper.style = .string(css)
        _ = wrapper.appendChild(child)
        return wrapper
    }
}

// MARK: - contextMenu Web extension

extension ContextMenuView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let child = webRenderView(content)
        let wrapper = document.createElement("div")
        wrapper.style = .string("display: inline-block; position: relative;")
        _ = wrapper.appendChild(child)
        webAdoptFlexRoot(wrapper, child: child)

        // Build menu overlay (initially hidden)
        let menu = document.createElement("div")
        // In the browser's top layer while it is open: a shadow, blur or
        // rotation around the view would place and draw it as a part of it.
        _ = menu.setAttribute("popover", "manual")
        menu.style = .string("display: none; position: fixed; right: auto; bottom: auto; margin: 0; border: none; background: #2a2a2a; color: white; border-radius: 6px; padding: 4px 0; min-width: 140px; box-shadow: 0 4px 12px rgba(0,0,0,0.3); z-index: 10000; font-size: 14px;")

        for element in menuElements {
            switch element {
            case .item(let label, let action):
                let item = document.createElement("div")
                item.textContent = .string(label)
                item.style = .string("padding: 6px 16px; cursor: pointer;")
                let actionClosure = webMakeClosure { _ in
                    menu.style.object?.display = .string("none")
                    action()
                    return .undefined
                }
                item.onclick = .object(actionClosure)
                // Hover effect
                let overClosure = webMakeClosure { _ in
                    item.style.object?.background = .string("#3a3a3a")
                    return .undefined
                }
                let outClosure = webMakeClosure { _ in
                    item.style.object?.background = .string("transparent")
                    return .undefined
                }
                _ = item.addEventListener("mouseenter", overClosure)
                _ = item.addEventListener("mouseleave", outClosure)
                _ = menu.appendChild(item)
            case .divider:
                let hr = document.createElement("hr")
                hr.style = .string("border: none; border-top: 1px solid #444; margin: 4px 0;")
                _ = menu.appendChild(hr)
            case .submenu(_, _):
                // Submenus deferred for contextMenu — render label only
                break
            }
        }

        _ = wrapper.appendChild(menu)

        // Show on right-click
        let showHandler = webMakeClosure { args in
            let e = args[0]
            _ = e.preventDefault()
            let x = e.clientX.number ?? 0
            let y = e.clientY.number ?? 0
            menu.style.object?.left = .string("\(Int(x))px")
            menu.style.object?.top = .string("\(Int(y))px")
            menu.style.object?.display = .string("block")
            _ = menu.togglePopover(true)
            return .undefined
        }
        _ = wrapper.addEventListener("contextmenu", showHandler)

        // Dismiss on outside click
        let dismissHandler = webMakeClosure { _ in
            menu.style.object?.display = .string("none")
            // Throws once the view is gone; its menu went with it.
            if menu.isConnected.boolean == true { _ = menu.togglePopover(false) }
            return .undefined
        }
        _ = JSObject.global.document.addEventListener("click", dismissHandler)

        return wrapper
    }
}

// MARK: - onChange Web extension

/// Fire an `.onChange` in the host being built. Outside a pass (content an
/// event handler builds) nothing is compared: no rebuild builds it again.
private func webFireOnChange<V, Value: Equatable>(_ type: V.Type, _ value: Value,
                                                  _ action: (Value, Value) -> Void) {
    guard let lifecycle = WebViewHost.currentBuilding?.lifecycle else { return }
    webTrackOwnReads { lifecycle.fireOnChange(type, value, action) }
}

extension OnChangeView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        webFireOnChange(Self.self, value) { _, new in action(new) }
        return webRenderView(content)
    }
}

extension OnChangeTwoArgView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        webFireOnChange(Self.self, value, action)
        return webRenderView(content)
    }
}

// MARK: - Appearance modifier Web extensions

extension HiddenView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let child = webRenderView(content)
        let wrapper = document.createElement("div")
        // visibility: hidden preserves layout space (like SwiftUI).
        // display: none would collapse layout entirely.
        // pointer-events: none blocks interaction on the invisible content.
        wrapper.style = .string("visibility: hidden; pointer-events: none;")
        _ = wrapper.appendChild(child)
        webAdoptFlexRoot(wrapper, child: child)
        return wrapper
    }
}

extension BlurView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let child = webRenderView(content)
        if radius > 0 {
            let wrapper = document.createElement("div")
            wrapper.style = .string("display: inline-block; filter: blur(\(radius)px);")
            _ = wrapper.appendChild(child)
            webAdoptFlexRoot(wrapper, child: child)
            return wrapper
        }
        return child
    }
}

// MARK: - Style modifier Web extensions

extension ButtonStyleModifier: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        var env = getCurrentEnvironment()
        env.buttonStyle = style
        let prev = getCurrentEnvironment()
        setCurrentEnvironment(env)
        defer { setCurrentEnvironment(prev) }
        return webRenderView(content)
    }
}

extension ToggleStyleModifier: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        var env = getCurrentEnvironment()
        env.toggleStyle = style
        let prev = getCurrentEnvironment()
        setCurrentEnvironment(env)
        defer { setCurrentEnvironment(prev) }
        return webRenderView(content)
    }
}

extension TextFieldStyleModifier: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        var env = getCurrentEnvironment()
        env.textFieldStyle = style
        let prev = getCurrentEnvironment()
        setCurrentEnvironment(env)
        defer { setCurrentEnvironment(prev) }
        return webRenderView(content)
    }
}

// MARK: - Navigation views

/// Destination registry for type-based path navigation.
private class WebDestinationRegistry {
    private var factories: [(matches: (AnyHashable) -> Bool, factory: (AnyHashable) -> JSValue?)] = []

    func register<V: Hashable>(for type: V.Type, factory: @escaping (V) -> JSValue) {
        factories.append((matches: { $0.base is V }, factory: { value in
            guard let typed = value.base as? V else { return nil }
            return factory(typed)
        }))
    }

    /// Whether a destination is registered for `value`'s type.
    func handles(_ value: AnyHashable) -> Bool {
        factories.contains { $0.matches(value) }
    }

    func resolve(_ value: AnyHashable) -> JSValue? {
        for entry in factories {
            if let result = entry.factory(value) {
                return result
            }
        }
        return nil
    }
}

/// Collects the `.navigationTitle` of a page while it renders. Only the
/// outermost title counts: the first one met, since a modifier renders
/// before its content. Titles rendered outside a capture are ignored.
struct WebNavigationTitleCapture {
    private var active = false
    private var title: String?
    private var saved: [(active: Bool, title: String?)] = []

    mutating func begin() {
        saved.append((active, title))
        active = true
        title = nil
    }

    mutating func record(_ navigationTitle: String) {
        if active && title == nil { title = navigationTitle }
    }

    /// Ends the capture and returns the title found, if any.
    mutating func end() -> String? {
        let found = title
        if let previous = saved.popLast() {
            active = previous.active
            title = previous.title
        } else {
            active = false
            title = nil
        }
        return found
    }
}

/// The title of a page pushed by value. SwiftUI (macOS 27.2.1) shows the
/// destination's `.navigationTitle`; a destination without one shows the
/// root's title, even above a titled page (root "Navigation", then
/// "Alpha", then an untitled page: "Navigation"), never the value.
func webPushedPageTitle(destinationTitle: String?, rootTitle: String) -> String {
    destinationTitle ?? rootTitle
}

/// The title of a page pushed by a destination-closure NavigationLink.
/// SwiftUI (macOS 27.2.1) shows the destination's `.navigationTitle`, else
/// the root's title, as for value pushes. SwiftUI has no `title:` argument;
/// SwiftOpenUI's, when given, comes between the two. Core defaults `title`
/// to the label, so a title equal to the label was not given.
func webClosureLinkPageTitle(destinationTitle: String?, linkTitle: String,
                             linkLabel: String, rootTitle: String) -> String {
    let explicitTitle = linkTitle != linkLabel && !linkTitle.isEmpty ? linkTitle : nil
    return webPushedPageTitle(destinationTitle: destinationTitle ?? explicitTitle,
                              rootTitle: rootTitle)
}

/// The root page's title: its `.navigationTitle`, or "Home" without one.
func webRootPageTitle(_ captured: String?) -> String {
    captured ?? "Home"
}

enum WebNavigationLinkAction: Equatable {
    case pushValue(AnyHashable)
    case pushDestination
}

/// What clicking a NavigationLink does: a link made with a value pushes
/// the value; a link made with a destination pushes that view.
func webNavigationLinkAction(pushValue: AnyHashable?) -> WebNavigationLinkAction {
    pushValue.map(WebNavigationLinkAction.pushValue) ?? .pushDestination
}

/// Whether a push from the UI writes the bound path first and lets the
/// rebuild it schedules show the page (#181): only with a bound path, and
/// not while the stack is replaying that path.
func webNavigationPushWritesPathFirst(hasPathBinding: Bool, isSyncing: Bool) -> Bool {
    hasPathBinding && !isSyncing
}

/// The remembered pages a recreated stack shows (#193): those pushed on top
/// of as many path pages as the stack now has. A page pushed below a path
/// page can't be put back in order, so it's dropped.
func webRememberedPagesToReplay<Page>(_ pages: [(page: Page, pathDepth: Int)],
                                      pathDepth: Int) -> [(page: Page, pathDepth: Int)] {
    pages.filter { $0.pathDepth == pathDepth }
}

/// What Back does with a stack's top page.
enum WebNavigationPop: Equatable {
    /// Remove it from the stack's memory, then rebuild its host (#193).
    case forgetRemembered
    /// Remove it from the bound path; the rebuild replays one page fewer (#181).
    case removeFromPath
    /// Remove it here.
    case removeHere
}

func webNavigationPop(topFromMemory: Bool, hasLiveMemory: Bool,
                      topFromPath: Bool, hasPathBinding: Bool, isSyncing: Bool) -> WebNavigationPop {
    if topFromMemory && hasLiveMemory { return .forgetRemembered }
    if hasPathBinding && !isSyncing && topFromPath { return .removeFromPath }
    return .removeHere
}

/// The pages of a NavigationStack that the bound path doesn't own: pushed
/// by a closure NavigationLink, or by value with no bound path (#193).
///
/// Kept in the building host's `RestorableStateStore` under the stack's
/// identity. A rebuild of that host recreates the stack, which shows its
/// root and the path's pages, then these. A push writes the page here and
/// asks the host for a full rebuild, so the page is first built inside a
/// pass, at its own path, and appears once. Back and pop-to-root work the
/// same way.
private final class WebNavigationMemory {
    enum Page {
        /// A closure link's page: its builder, given the stack showing it
        /// (a recreated stack, not the one the link was in), and its title
        /// from the destination's `.navigationTitle` and the root's title.
        case destination(make: (WebNavigationContext) -> JSValue,
                         title: (_ destinationTitle: String?, _ rootTitle: String) -> String)
        case value(AnyHashable)
    }
    /// Each page, with the number of path pages below it when it was pushed.
    var pages: [(page: Page, pathDepth: Int)] = []
    /// The host whose pass rendered the stack.
    weak var host: WebViewHost?
    /// The stack showing these pages now.
    weak var context: WebNavigationContext?
}

/// For the leak check: navigation contexts alive at all.
@_spi(Debug) public private(set) var debugNavigationContextCount = 0

/// Thread-local navigation context for the Web backend.
/// Manages a stack of DOM elements with push/pop transitions and path binding sync.
/// Owned by the host that rendered the stack (`webRetainObject`). Closures
/// must hold it weakly: the ones it keeps, or that its elements keep, would
/// otherwise keep it for good (#468).
private class WebNavigationContext {
    let container: JSValue         // outer div
    let headerTitle: JSValue       // <span> for title text
    let backButton: JSValue        // <button> Back
    let contentArea: JSValue       // div holding current page
    /// `fromPath`: pushed for an element of the bound path, so the path
    /// owns the page. `fromMemory`: kept in the stack's memory (a closure
    /// link, or a value with no bound path), so the memory owns it (#193).
    var stack: [(element: JSValue, title: String, fromPath: Bool, fromMemory: Bool)] = []
    var pathBinding: Binding<NavigationPath>?
    /// The environment around the stack, with `navigate`: its pages have it,
    /// not the one around the link that opened them, as in SwiftUI.
    var environment = EnvironmentValues()
    let destinationRegistry = WebDestinationRegistry()
    private var isSyncing = false
    let toolbarArea: JSValue  // Right side of header for toolbar items
    /// Per-render toolbar configuration — set by ToolbarConfigurationView,
    /// consumed by ToolbarView, regardless of modifier order.
    var pendingToolbarConfig: ToolbarConfiguration?
    /// Collects the `.navigationTitle` of the page being rendered.
    var titleCapture = WebNavigationTitleCapture()
    /// Pages the path doesn't own, when the stack was rendered in a host's
    /// pass (#193).
    var memory: WebNavigationMemory?
    /// Replaying `memory` into this new stack.
    private var isReplaying = false

    deinit { debugNavigationContextCount -= 1 }

    init() {
        debugNavigationContextCount += 1
        let doc = JSObject.global.document
        container = doc.createElement("div")
        container.style = "display: flex; flex-direction: column; width: 100%;"

        // Header bar
        let header = doc.createElement("div")
        header.style = "display: flex; align-items: center; padding: 8px 12px; background: #f0f0f0; border-bottom: 1px solid #ccc; gap: 8px;"

        backButton = doc.createElement("button")
        backButton.textContent = "← Back"
        backButton.style = "display: none; padding: 4px 8px; cursor: pointer;"
        _ = header.appendChild(backButton)

        headerTitle = doc.createElement("span")
        // Wraps before the toolbar's titles get narrower.
        headerTitle.style = "font-weight: bold; font-size: 17px; flex-shrink: 1000000;"
        _ = header.appendChild(headerTitle)

        // Spacer pushes toolbar to the right
        let spacer = doc.createElement("div")
        spacer.style = "flex: 1;"
        _ = header.appendChild(spacer)

        // Toolbar area (right side of header)
        toolbarArea = doc.createElement("div")
        toolbarArea.style = "display: flex; align-items: center; gap: 4px;"
        _ = header.appendChild(toolbarArea)

        _ = container.appendChild(header)

        // Content area
        contentArea = doc.createElement("div")
        contentArea.style = .string(webNavigationContentCSS)
        _ = container.appendChild(contentArea)

        // Wire back button
        let backHandler = webMakeClosure { [weak self] _ in
            self?.pop()
            return .undefined
        }
        backButton.onclick = .object(backHandler)
    }

    /// Shows a page in the content area, which lays it out as a window
    /// does: centered on each axis where it doesn't expand.
    private func show(_ element: JSValue) {
        contentArea.innerHTML = ""
        _ = webAdoptFlexChild(element, mainAxis: .vertical)
        _ = contentArea.appendChild(element)
    }

    /// The environment's `navigate` for this stack's pages. One kept across a
    /// rebuild (by a task, say) acts on the stack that replaced this one.
    var navigateAction: NavigateAction {
        let current = { [weak self, weak memory] in self ?? memory?.context }
        return NavigateAction(
            push: { current()?.pushValue($0) },
            pop: { current()?.pop() },
            popToRoot: { current()?.popToRoot() }
        )
    }

    var rootTitle: String { stack.first?.title ?? "" }

    /// The memory, if a live host will rebuild this stack from it.
    private var liveMemory: (memory: WebNavigationMemory, host: WebViewHost)? {
        guard !isReplaying, let memory, let host = memory.host, !host.isReleased else { return nil }
        return (memory, host)
    }

    private var pathDepth: Int { stack.filter(\.fromPath).count }

    /// Push a page the path doesn't own (#193): through the memory and a
    /// full rebuild of its host when there is one; otherwise here, as before.
    func pushRemembered(_ page: WebNavigationMemory.Page) {
        if let (memory, host) = liveMemory {
            memory.pages.append((page, pathDepth))
            host.scheduleFullRebuild()
            return
        }
        showPage(page)
    }

    /// Build `page` at its own path (the root is page 0) and show it here.
    private func showPage(_ page: WebNavigationMemory.Page) {
        let index = stack.count
        switch page {
        case .destination(let make, let title):
            titleCapture.begin()
            let element = withViewPathComponent(.child(index)) { make(self) }
            let destinationTitle = titleCapture.end()
            push(element: element, title: title(destinationTitle, rootTitle))
        case .value(let value):
            pushResolved(value, page: index, fromPath: false)
        }
        if stack.count == index + 1, memory != nil {
            stack[index].fromMemory = true
        }
    }

    /// After the root and the path's pages: show the remembered pages that
    /// were pushed on top of this many path pages, dropping the others.
    func replayMemory() {
        guard let memory else { return }
        memory.pages = webRememberedPagesToReplay(memory.pages, pathDepth: pathDepth)
        isReplaying = true
        for entry in memory.pages { showPage(entry.page) }
        isReplaying = false
    }

    func push(element: JSValue, title: String, fromPath: Bool = false) {
        stack.append((element: element, title: title, fromPath: fromPath, fromMemory: false))
        show(element)
        headerTitle.textContent = .string(title)
        backButton.style = "display: inline-block; padding: 4px 8px; cursor: pointer;"
    }

    /// Push a value (a value-based NavigationLink, NavigateAction or the
    /// path), resolved through `.navigationDestination(for:)`. The page is
    /// titled with the destination's `.navigationTitle`, never the value.
    func pushValue(_ value: AnyHashable) {
        guard destinationRegistry.handles(value) else {
            _ = JSObject.global.console.object?.warn?(
                "SwiftOpenUI Web: no .navigationDestination for \(type(of: value.base)); nothing pushed.")
            return
        }
        if pathBinding == nil, liveMemory != nil {
            // No path owns it: the memory does (#193).
            pushRemembered(.value(value))
            return
        }
        let page = stack.count
        if webNavigationPushWritesPathFirst(hasPathBinding: pathBinding != nil, isSyncing: isSyncing) {
            // With a bound path, append to it first (#181). If that
            // schedules a rebuild of a host this stack is in, the rebuild
            // recreates the stack and replays the page inside its pass, so
            // it appears once. Building it here as well made it appear
            // twice (and, with onDisappear, disappear in between).
            syncPathAfterPush(value)
            if webRebuildPending(around: container) { return }
            // Nothing rebuilds this stack (the path isn't host state):
            // push it here, as before.
            pushResolved(value, page: page, fromPath: false)
            return
        }
        pushResolved(value, page: page, fromPath: isSyncing)
        syncPathAfterPush(value)
    }

    /// Build the page for `value` and show it. Each page renders at its own
    /// path (the root is page 0), so two pages of one type are two views.
    private func pushResolved(_ value: AnyHashable, page: Int, fromPath: Bool) {
        titleCapture.begin()
        let resolved = withViewPathComponent(.child(page)) { destinationRegistry.resolve(value) }
        let destinationTitle = titleCapture.end()
        guard let element = resolved else { return }
        let title = webPushedPageTitle(destinationTitle: destinationTitle,
                                       rootTitle: rootTitle)
        push(element: element, title: title, fromPath: fromPath)
    }

    func pop() {
        guard stack.count > 1, let top = stack.last else { return }
        let live = liveMemory
        switch webNavigationPop(topFromMemory: top.fromMemory,
                                hasLiveMemory: live.map { !$0.memory.pages.isEmpty } ?? false,
                                topFromPath: top.fromPath, hasPathBinding: pathBinding != nil,
                                isSyncing: isSyncing) {
        case .forgetRemembered:
            // The rebuild shows one page fewer (#193).
            live!.memory.pages.removeLast()
            live!.host.scheduleFullRebuild()
        case .removeFromPath:
            // A page replayed from the bound path goes away by removing it
            // from the path; the rebuild then replays one page fewer (#181).
            syncPathAfterPop()
            if webRebuildPending(around: container) { return }
            removeTop()
        case .removeHere:
            removeTop()
            syncPathAfterPop()
        }
    }

    /// Remove the top page here, without touching the path.
    private func removeTop() {
        guard stack.count > 1 else { return }
        stack.removeLast()
        let current = stack.last!
        show(current.element)
        headerTitle.textContent = .string(current.title)
        if stack.count <= 1 {
            backButton.style = "display: none; padding: 4px 8px; cursor: pointer;"
        }
    }

    func popToRoot() {
        guard stack.count > 1 else { return }
        // Remembered pages: forget them all, and empty the path; the
        // rebuild shows only the root (#193).
        if let (memory, host) = liveMemory, !memory.pages.isEmpty {
            memory.pages = []
            clearPath()
            host.scheduleFullRebuild()
            return
        }
        // Path-owned pages: empty the path in one write; the rebuild
        // replays none of them (#181). Outside a pass, pages a closure link
        // pushed live only in this stack and go with it.
        if pathBinding != nil, !isSyncing, stack.dropFirst().contains(where: { $0.fromPath }) {
            clearPath()
            if webRebuildPending(around: container) { return }
            showRoot()
            return
        }
        showRoot()
        clearPath()
    }

    /// Show the root page here, without touching the path.
    private func showRoot() {
        guard stack.count > 1 else { return }
        let root = stack[0]
        stack = [root]
        show(root.element)
        headerTitle.textContent = .string(root.title)
        backButton.style = "display: none; padding: 4px 8px; cursor: pointer;"
    }

    /// Empty the bound path in one write.
    private func clearPath() {
        guard !isSyncing, var path = pathBinding?.wrappedValue, !path.isEmpty else { return }
        isSyncing = true
        path.removeLast(path.count)
        pathBinding?.wrappedValue = path
        isSyncing = false
    }

    func setRoot(element: JSValue, title: String) {
        stack = [(element: element, title: title, fromPath: false, fromMemory: false)]
        show(element)
        headerTitle.textContent = .string(title)
        backButton.style = "display: none; padding: 4px 8px; cursor: pointer;"
    }

    // MARK: - Path binding sync (bidirectional with re-entrancy guard)

    func beginSync() { isSyncing = true }
    func endSync() { isSyncing = false }

    private func syncPathAfterPush(_ value: AnyHashable) {
        guard !isSyncing, var path = pathBinding?.wrappedValue else { return }
        isSyncing = true
        path.append(value)
        pathBinding?.wrappedValue = path
        isSyncing = false
    }

    private func syncPathAfterPop() {
        guard !isSyncing, var path = pathBinding?.wrappedValue, !path.isEmpty else { return }
        isSyncing = true
        path.removeLast()
        pathBinding?.wrappedValue = path
        isSyncing = false
    }
}

/// Current navigation context — set during NavigationStack rendering.
private var _webCurrentNavContext: WebNavigationContext?

extension NavigationStack: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let ctx = WebNavigationContext()
        webRetainObject(ctx)
        ctx.pathBinding = pathBinding
        // Inside a host's pass, the stack remembers the pages the path
        // doesn't own across that host's rebuilds (#193).
        if let host = WebViewHost.currentBuilding,
           let identity = host.lifecycle.recorder.record(Self.self) {
            let store = host.lifecycle.restorable
            let memory = store.value(WebNavigationMemory.self, for: identity) ?? WebNavigationMemory()
            store.set(memory, for: identity)
            memory.host = host
            memory.context = ctx
            ctx.memory = memory
        }
        let previousCtx = _webCurrentNavContext
        _webCurrentNavContext = ctx


        // Wire NavigateAction into the environment
        let prevEnv = getCurrentEnvironment()
        var env = prevEnv
        env.navigate = ctx.navigateAction
        ctx.environment = env
        setCurrentEnvironment(env)

        // Render root content, collecting its .navigationTitle wherever it
        // is among the modifiers.
        ctx.titleCapture.begin()
        // The root page is page 0; pages pushed for the path are 1, 2, …
        let rootElement = withViewPathComponent(.child(0)) { webRenderView(content) }
        let title = webRootPageTitle(ctx.titleCapture.end())
        ctx.setRoot(element: rootElement, title: title)

        // Consume initial path if present
        if let path = webTrackOwnReads({ pathBinding?.wrappedValue }), !path.isEmpty {
            ctx.beginSync()
            for element in path.elements {
                ctx.pushValue(element)
            }
            ctx.endSync()
        }

        // Then the pages the path doesn't own (#193), under this stack's
        // navigation context and environment, as the root.
        ctx.replayMemory()

        setCurrentEnvironment(prevEnv)
        _webCurrentNavContext = previousCtx
        // Fills its window or stack, as in SwiftUI.
        webSetFlexAxes(ctx.container, [.horizontal, .vertical])
        return ctx.container
    }
}

extension NavigationLink: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        // Capture the nav context NOW (during render), not at click time
        let capturedCtx = _webCurrentNavContext

        // A value-based link pushes its value, resolved through
        // .navigationDestination(for:), as GTK does.
        if case let .pushValue(value) = webNavigationLinkAction(pushValue: pushValue) {
            return webStyledButton(labelView, title: label.isEmpty ? nil : label, isLink: true) { [weak capturedCtx] in
                capturedCtx?.pushValue(value)
            }
        }

        // The stack remembers the page, so a rebuild that recreates the
        // stack keeps it (#193).
        let destination = self.destination
        let linkTitle = self.title, linkLabel = self.label
        return webStyledButton(labelView, title: label.isEmpty ? nil : label, isLink: true) { [weak capturedCtx] in
            guard let ctx = capturedCtx else { return }
            ctx.pushRemembered(.destination(make: { ctx in
                let prevCtx = _webCurrentNavContext
                _webCurrentNavContext = ctx
                let prevEnv = getCurrentEnvironment()
                setCurrentEnvironment(ctx.environment)
                let element = webRenderView(webTrackOwnReads { destination() })
                setCurrentEnvironment(prevEnv)
                _webCurrentNavContext = prevCtx
                return element
            }, title: { destinationTitle, rootTitle in
                webClosureLinkPageTitle(destinationTitle: destinationTitle, linkTitle: linkTitle,
                                        linkLabel: linkLabel, rootTitle: rootTitle)
            }))
        }
    }
}

extension TitledView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        _webCurrentNavContext?.titleCapture.record(navigationTitle)
        return webRenderView(content)
    }
}

extension NavigationDestinationModifier: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        // Register destination factory in current navigation context
        if let ctx = _webCurrentNavContext {
            // Weakly: the context keeps the registry. It is alive whenever
            // the registry is used.
            ctx.destinationRegistry.register(for: dataType) { [weak ctx] value in
                guard let ctx else { return .undefined }
                let prevCtx = _webCurrentNavContext
                _webCurrentNavContext = ctx
                let prevEnv = getCurrentEnvironment()
                setCurrentEnvironment(ctx.environment)
                let element = webRenderView(webTrackOwnReads { self.destination(value) })
                setCurrentEnvironment(prevEnv)
                _webCurrentNavContext = prevCtx
                return element
            }
        }
        return webRenderView(content)
    }
}

// MARK: - Gesture views

/// `.disabled` turns gestures off, as in SwiftUI: those inside it.
extension TapGestureView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let element = webRenderView(content)
        if webIsDisabled() { return element }

        if count <= 1 {
            // Single tap — use click event
            let handler = webMakeClosure { _ in
                self.action()
                return .undefined
            }
            _ = element.addEventListener("click", handler)
        } else {
            // Multi-tap (e.g. double-click) — track click count with timeout
            var clickCount = 0
            var timer: JSValue = .undefined
            let requiredCount = count

            let handler = webMakeClosure { _ in
                clickCount += 1
                // Clear previous timeout
                if timer != .undefined {
                    _ = JSObject.global.clearTimeout!(timer)
                }
                if clickCount >= requiredCount {
                    clickCount = 0
                    self.action()
                } else {
                    // Reset after 400ms (double-click window)
                    let resetClosure = webMakeClosure { _ in
                        clickCount = 0
                        return .undefined
                    }
                    timer = JSObject.global.setTimeout!(resetClosure, 400)
                }
                return .undefined
            }
            _ = element.addEventListener("click", handler)
        }

        return element
    }
}

extension LongPressGestureView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let element = webRenderView(content)
        if webIsDisabled() { return element }
        let durationMs = Int(minimumDuration * 1000)

        var timer: JSValue = .undefined
        var fired = false

        // Start timer on pointerdown
        let downHandler = webMakeClosure { _ in
            fired = false
            let fireClosure = webMakeClosure { _ in
                fired = true
                self.action()
                return .undefined
            }
            timer = JSObject.global.setTimeout!(fireClosure, durationMs)
            return .undefined
        }
        _ = element.addEventListener("pointerdown", downHandler)

        // Cancel on pointerup / pointerleave
        let cancelHandler = webMakeClosure { _ in
            if timer != .undefined {
                _ = JSObject.global.clearTimeout!(timer)
                timer = .undefined
            }
            return .undefined
        }
        _ = element.addEventListener("pointerup", cancelHandler)
        _ = element.addEventListener("pointerleave", cancelHandler)

        // Prevent context menu if long press fired
        let contextHandler = webMakeClosure { event in
            if fired {
                _ = event[0].preventDefault()
            }
            return .undefined
        }
        _ = element.addEventListener("contextmenu", contextHandler)

        // Make element interactive
        _ = element.style.setProperty("touch-action", "none")
        _ = element.style.setProperty("user-select", "none")
        _ = element.style.setProperty("-webkit-user-select", "none")

        return element
    }
}

/// A drag value in the dragged element's local space, as SwiftUI and the
/// GTK4/Win32 backends report it. Pointer events give client (viewport)
/// coordinates; `elementOrigin` is the element's top-left in the same space.
/// `translation` doesn't depend on the origin.
func webDragGestureValue(
    startClient: (x: Double, y: Double),
    client: (x: Double, y: Double),
    elementOrigin: (x: Double, y: Double)
) -> DragGestureValue {
    DragGestureValue(
        startLocation: (x: startClient.x - elementOrigin.x, y: startClient.y - elementOrigin.y),
        location: (x: client.x - elementOrigin.x, y: client.y - elementOrigin.y),
        translation: (width: client.x - startClient.x, height: client.y - startClient.y)
    )
}

extension DragGestureView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let element = webRenderView(content)
        if webIsDisabled() { return element }
        let minDist = minimumDistance

        var startX: Double = 0
        var startY: Double = 0
        // The element's top-left in client coordinates, read at pointerdown
        // and kept for the whole drag, so a rebuild mid-drag doesn't move
        // the local space.
        var origin: (x: Double, y: Double) = (0, 0)
        var dragging = false

        let moveHandler = webMakeClosure { event in
            let e = event[0]
            let clientX = e.clientX.number!
            let clientY = e.clientY.number!
            let dx = clientX - startX
            let dy = clientY - startY

            if !dragging {
                let dist = (dx * dx + dy * dy).squareRoot()
                if dist < minDist { return .undefined }
                dragging = true
            }

            self.onChanged?(webDragGestureValue(
                startClient: (startX, startY), client: (clientX, clientY), elementOrigin: origin))
            return .undefined
        }

        // Declared first so the handler can remove itself.
        var upHandler: JSClosure!
        upHandler = webMakeClosure { event in
            let doc = JSObject.global.document
            _ = doc.removeEventListener("pointermove", moveHandler)
            _ = doc.removeEventListener("pointerup", upHandler)
            guard dragging else { return .undefined }
            dragging = false
            let e = event[0]
            self.onEnded?(webDragGestureValue(
                startClient: (startX, startY),
                client: (e.clientX.number!, e.clientY.number!),
                elementOrigin: origin))
            return .undefined
        }

        let downHandler = webMakeClosure { event in
            let e = event[0]
            startX = e.clientX.number!
            startY = e.clientY.number!
            let rect = element.getBoundingClientRect()
            origin = (rect.left.number ?? 0, rect.top.number ?? 0)
            dragging = false
            _ = JSObject.global.document.addEventListener("pointermove", moveHandler)
            _ = JSObject.global.document.addEventListener("pointerup", upHandler)
            return .undefined
        }
        _ = element.addEventListener("pointerdown", downHandler)

        // Prevent default drag behavior
        _ = element.style.setProperty("touch-action", "none")
        _ = element.style.setProperty("user-select", "none")
        _ = element.style.setProperty("-webkit-user-select", "none")

        return element
    }
}

/// The CSS property with the color that `.foregroundColor` set, for views that
/// have another default than the text's color. An element that sets `color`
/// itself, with views inside, sets this back to `initial`.
let webTextColorProperty = "--text-color"

extension SwiftOpenUI.Button: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        webStyledButton(label, title: (label as? Text)?.content) { self.action() }
    }
}

/// The look of a button that the environment's style and `.disabled` give.
func webButtonCSS(_ style: ButtonStyleType, disabled: Bool) -> String {
    let look: String
    switch style {
    case .plain:
        look = "padding: 0; border: none; background: none; color: inherit;"
    case .borderless:
        // Half the text's color, unless `.foregroundColor` set one, also
        // outside the button. A label with its own color doesn't fade when
        // it's disabled, as in SwiftUI on macOS.
        look = "padding: 0; border: none; background: none; color: var(\(webTextColorProperty), color-mix(in srgb, currentColor \(disabled ? 25 : 50)%, transparent));"
    case .bordered:
        look = "padding: 6px 12px; border: 1px solid currentColor; background: none; color: inherit; border-radius: 4px;"
    case .borderedProminent:
        look = "padding: 8px 16px; border: none; background: #007AFF; color: white; \(webTextColorProperty): initial; border-radius: 6px;"
    case .automatic:
        look = "padding: 6px 12px; border: none; background: none; color: inherit;"
    }
    let fade = style == .borderless ? "" : " opacity: \(disabled ? 0.4 : 1.0);"
    return look + " cursor: \(disabled ? "default" : "pointer"); font: inherit; display: flex; align-items: center; justify-content: center;" + fade
}

// A title stays on one line, cut short with "…", except in a bare style, or a
// link's in a List row, as in SwiftUI (#633).

/// Marks a button with such a title: "button" or "link".
let webTitleAttribute = "data-title"

/// The title again, for its narrowest width.
private let webTitleTextAttribute = "data-title-text"

/// The grid lets a title get narrower than its line, and with it the stacks
/// around the button, but not than it would be if it wrapped as much as it can:
/// that is the width of an unseen copy in the same cell. What a List row presents is inside it, but not in the row.
let webTitleStyles = """
    [\(webTitleAttribute)] { white-space: nowrap; }
    [\(webTitleAttribute)] > * { grid-area: 1 / 1; overflow: hidden; text-overflow: ellipsis; }
    [\(webTitleAttribute)]::after { content: attr(\(webTitleTextAttribute)); grid-area: 1 / 1; white-space: normal; width: min-content; height: 0; visibility: hidden; }
    .swiftopenui-list-row [\(webTitleAttribute)="link"] { white-space: normal; }
    :is([data-modal], [data-popover]) [\(webTitleAttribute)="link"] { white-space: nowrap; }
    :is([data-modal], [data-popover]) .swiftopenui-list-row [\(webTitleAttribute)="link"] { white-space: normal; }
    """

private var _webTitleStylesInstalled = false

private func webMarkTitle(_ title: String, of button: JSValue, isLink: Bool) {
    if !_webTitleStylesInstalled {
        _webTitleStylesInstalled = true
        let style = document.createElement("style")
        style.textContent = .string(webTitleStyles)
        _ = document.head.appendChild(style)
    }
    _ = button.setAttribute(webTitleAttribute, isLink ? "link" : "button")
    _ = button.setAttribute(webTitleTextAttribute, title)
    _ = button.style.setProperty("display", "grid")
    _ = button.style.setProperty("grid-template-columns", "minmax(auto, max-content)")
}

/// Whether a long title wraps in a button of this style.
func webTitleWraps(_ style: ButtonStyleType) -> Bool { style == .plain || style == .borderless }

/// A `<button>` in the environment's style, for a Button or a NavigationLink.
/// `title`: its label, if that is just a text.
private func webStyledButton<Label: View>(_ label: Label, title: String?, isLink: Bool = false,
                                          action: @escaping () -> Void) -> JSValue {
    let button = document.createElement("button")
    let style = getCurrentEnvironment().buttonStyle, disabled = webIsDisabled()
    button.style = .string(webButtonCSS(style, disabled: disabled))
    if let title, !webTitleWraps(style) { webMarkTitle(title, of: button, isLink: isLink) }
    if disabled { button.disabled = .boolean(true) }
    // A label is one line, whatever the limit around the button, as in
    // SwiftUI. Without a limit one that isn't just a title still wraps.
    _ = button.appendChild(webRendering(with: {
        if !webTitleWraps(style) && !(isLink && $0.webInListRow) {
            $0.webLineLimit = title == nil && $0.webLineLimit != nil ? 1 : nil
        }
    }) { webRenderView(label) })
    let handler = webMakeClosure { _ in
        action()
        return .undefined
    }
    button.onclick = .object(handler)
    return button
}

extension SwiftOpenUI.Color: WebRendersChildrenUntracked, WebRenderable, WebDescribable {
    public func webCreateElement() -> JSValue {
        let div = document.createElement("div")
        // A Color takes all the space it's offered: a stack or frame sizes
        // it through data-flex. The percentages fill other containers.
        div.style = .string("background-color: \(cssColor); width: 100%; height: 100%;")
        webMarkHostedNodeKind(div, kind: .color)
        webSetFlexAxes(div, [.horizontal, .vertical])
        return div
    }

    var cssColor: String {
        "rgba(\(Int(red * 255)), \(Int(green * 255)), \(Int(blue * 255)), \(alpha))"
    }

    public func webDescribeNode() -> WebDescriptorNode {
        WebDescriptorNode(kind: .color, typeName: "Color",
                          props: .color(webColorDescriptor(self)))
    }
}

// MARK: - Container views

// MARK: - Flexibility

// SwiftUI views like ScrollView expand to fill what their parent offers.
// CSS flex items don't, so an expanding element carries its axes in
// `data-flex`, and stacks, single-child wrappers and hosts size such
// children and pass the axes on.

/// The attribute that carries an element's expanding axes.
let webFlexAttribute = "data-flex"

/// The `data-flex` value for `axes`: "h", "v" or "hv"; nil for none.
func webFlexAttributeValue(_ axes: Axis) -> String? {
    var value = ""
    if axes.contains(.horizontal) { value += "h" }
    if axes.contains(.vertical) { value += "v" }
    return value.isEmpty ? nil : value
}

/// The axes encoded in a `data-flex` value.
func webFlexAxes(fromAttribute value: String?) -> Axis {
    var axes: Axis = []
    if let value {
        if value.contains("h") { axes.insert(.horizontal) }
        if value.contains("v") { axes.insert(.vertical) }
    }
    return axes
}

/// CSS for a child that expands along `axes`, inside a flex container whose
/// main axis is `mainAxis`: it grows along the main axis and stretches along
/// the cross axis. It may shrink to its own minimum (a frame's `minWidth`),
/// else to zero, below its content, which a ScrollView then scrolls.
func webFlexChildCSS(_ axes: Axis, mainAxis: Axis,
                     minWidth: Double = 0, minHeight: Double = 0) -> [(property: String, value: String)] {
    var css: [(property: String, value: String)] = []
    let crossAxis: Axis = mainAxis == .horizontal ? .vertical : .horizontal
    func minimum(_ axis: Axis) -> (property: String, value: String) {
        axis == .horizontal ? ("min-width", webCSSLength(minWidth)) : ("min-height", webCSSLength(minHeight))
    }
    if axes.contains(mainAxis) {
        css.append(("flex", "\(webFlexGrow(priorityRank: 0)) 1 0"))
        css.append(minimum(mainAxis))
    }
    if axes.contains(crossAxis) {
        // A cross size (a Color's 100%) would stop the stretch.
        css.append(("align-self", "stretch"))
        css.append((crossAxis == .horizontal ? "width" : "height", "auto"))
        css.append(minimum(crossAxis))
    }
    return css
}

/// Marks a Spacer; the value is its minimum length along its stack.
let webSpacerAttribute = "data-spacer"

// How a stack splits its length (#131, core's distributeStackSpace): a
// Spacer keeps its minLength while other flexible children take the free
// space, and Spacers take only what is left once those are capped (or when
// there are none). In CSS flex that's grow weights: a Spacer grows 1, a
// flexible child 10^6 times more, so the Spacer's share stays below Chrome's
// 1/64px layout unit. When a capped child freezes, the rest of the free space
// goes to the Spacers. (A near-zero Spacer weight wouldn't work: when the
// unfrozen weights add up to less than 1, CSS hands out only that fraction.)

/// The flex-grow of a Spacer.
let webSpacerFlexGrow = "1"

/// The flex-grow of a flexible child whose layoutPriority is the
/// `priorityRank`-th lowest in its stack (0 for most). Each rank is 10^6
/// times the one below it, so a higher priority takes all it can first.
func webFlexGrow(priorityRank: Int) -> String {
    // 10^(6(rank+1)): CSS reads the exponent form; 10^36 still fits a float.
    "1e\(6 * (min(max(priorityRank, 0), 5) + 1))"
}

/// Marks a child with `.layoutPriority(_:)`; the value is the priority.
let webLayoutPriorityAttribute = "data-layout-priority"

/// The rank of each priority among the distinct priorities given, lowest 0.
func webPriorityRanks(_ priorities: [Double]) -> [Int] {
    let distinct = Set(priorities).sorted()
    return priorities.map { distinct.firstIndex(of: $0)! }
}

/// Weights a stack's flexible children by their layoutPriority, as SwiftUI
/// gives space to higher priorities first. Children without one count as 0.
/// `sharing`: those of `webShareRowWidth`, flexible too.
func webApplyLayoutPriorities(_ children: [JSValue], sharing: [JSValue] = []) {
    let flexible = children.filter { child in
        child.hasAttribute(webSpacerAttribute).boolean != true
            && (child.hasAttribute(webFlexAttribute).boolean == true || sharing.contains(child))
    }
    let priorities = flexible.map { Double($0.getAttribute(webLayoutPriorityAttribute).string ?? "") ?? 0 }
    guard Set(priorities).count > 1 else { return }
    for (child, rank) in zip(flexible, webPriorityRanks(priorities)) {
        _ = child.style.setProperty("flex-grow", webFlexGrow(priorityRank: rank))
    }
}

/// Whether `element` is, or has in it, a one-line title or text.
func webHasOneLineText(_ element: JSValue) -> Bool {
    let title = "[\(webTitleAttribute)], [\(webOneLineAttribute)]"
    return element.matches(title).boolean == true || !element.querySelector(title).isNull
}

/// A row with a one-line title in it gives each view an equal share, up to
/// the width it wants, as SwiftUI does. By default CSS takes what is missing
/// from the views in proportion: "Save" beside a paragraph would get narrower
/// too. Returns the views it did this for.
func webShareRowWidth(_ children: [JSValue]) -> [JSValue] {
    guard children.contains(where: webHasOneLineText) else { return [] }
    // A TextField is as wide as it can be.
    func fills(_ child: JSValue) -> Bool { child.style.width.string == "100%" }
    let sharing = children.filter { child in
        // Those with a width of their own, or that expand, have their CSS.
        child.hasAttribute(webSpacerAttribute).boolean != true
            && !webFlexAxes(fromAttribute: child.getAttribute(webFlexAttribute).string).contains(.horizontal)
            && ["width", "max-width", "flex-shrink"].allSatisfy {
                child.style.getPropertyValue($0).string?.isEmpty ?? true || ($0 == "width" && fills(child))
            }
    }
    for child in sharing {
        _ = child.style.setProperty("flex", "\(webFlexGrow(priorityRank: 0)) 1 0")
        if !fills(child) { _ = child.style.setProperty("max-width", "max-content") }
    }
    return sharing
}

/// CSS for a Spacer in a stack laid out along `mainAxis`: it grows along the
/// stack, no shorter than `minLength`, and takes nothing across it.
func webSpacerChildCSS(minLength: Int, mainAxis: Axis) -> [(property: String, value: String)] {
    [("flex", "\(webSpacerFlexGrow) 1 0"),
     (mainAxis == .horizontal ? "min-width" : "min-height", webCSSLength(Double(minLength)))]
}

/// SwiftUI adds no stack spacing next to a Spacer; CSS `gap` always does.
/// For each gap that has a Spacer on either side, the Spacer gets a negative
/// margin of `gap` on that side, once per gap. Returns the start and end
/// margins for each child (0 for none). The space between a Spacer's
/// neighbors is then the Spacer's own length, which keeps its minLength.
func webSpacerGapMargins(isSpacer: [Bool], gap: Int) -> [(start: Int, end: Int)] {
    var margins = Array(repeating: (start: 0, end: 0), count: isSpacer.count)
    guard gap != 0 else { return margins }
    for i in isSpacer.indices.dropLast() {
        if isSpacer[i + 1] {
            margins[i + 1].start = -gap
        } else if isSpacer[i] {
            margins[i].end = -gap
        }
    }
    return margins
}

/// Applies `webSpacerGapMargins` to a stack's children.
func webCancelGapsAroundSpacers(_ children: [JSValue], gap: Int, mainAxis: Axis) {
    let isSpacer = children.map { $0.hasAttribute(webSpacerAttribute).boolean == true }
    guard isSpacer.contains(true) else { return }
    let (startSide, endSide) = mainAxis == .horizontal
        ? ("margin-left", "margin-right") : ("margin-top", "margin-bottom")
    for (child, margin) in zip(children, webSpacerGapMargins(isSpacer: isSpacer, gap: gap)) {
        if margin.start != 0 { _ = child.style.setProperty(startSide, "\(margin.start)px") }
        if margin.end != 0 { _ = child.style.setProperty(endSide, "\(margin.end)px") }
    }
}

/// A length in CSS pixels; "0" for zero.
func webCSSLength(_ value: Double) -> String {
    if value == 0 { return "0" }
    return value == value.rounded() ? "\(Int(value))px" : "\(value)px"
}

/// A pixel length from an inline style value ("40px"); 0 when unset.
private func webPixels(_ value: String?) -> Double {
    guard let value, value.hasSuffix("px") else { return 0 }
    return Double(value.dropLast(2)) ?? 0
}

func webSetFlexAxes(_ element: JSValue, _ axes: Axis) {
    if let value = webFlexAttributeValue(axes) {
        _ = element.setAttribute(webFlexAttribute, value)
    } else {
        _ = element.removeAttribute(webFlexAttribute)
    }
}

/// Size `child` for a flex container laid out along `mainAxis`, and return
/// the axes it expands on.
@discardableResult
func webAdoptFlexChild(_ child: JSValue, mainAxis: Axis) -> Axis {
    // A Spacer expands along whichever stack it's in.
    if let minLength = child.getAttribute(webSpacerAttribute).string.flatMap({ Int($0) }) {
        for (property, value) in webSpacerChildCSS(minLength: minLength, mainAxis: mainAxis) {
            _ = child.style.setProperty(property, value)
        }
        return mainAxis
    }
    let axes = webFlexAxes(fromAttribute: child.getAttribute(webFlexAttribute).string)
    guard !axes.isEmpty else { return [] }
    let css = webFlexChildCSS(axes, mainAxis: mainAxis,
                              minWidth: webPixels(child.style.minWidth.string),
                              minHeight: webPixels(child.style.minHeight.string))
    for (property, value) in css {
        _ = child.style.setProperty(property, value)
    }
    return axes
}

/// For an element with a single child (a modifier's wrapper, a view host's
/// container, the window): if the child expands, lay the element out as a
/// flex column so the child can fill it, and pass the axes on.
func webAdoptFlexRoot(_ host: JSValue, child: JSValue) {
    let axes = webAdoptFlexChild(child, mainAxis: .vertical)
    if !axes.isEmpty {
        _ = host.style.setProperty("display", "flex")
        _ = host.style.setProperty("flex-direction", "column")
    }
    // A capped child (.frame(maxWidth: 100)) caps the element too, so a
    // .background around it stops where the frame does. Padding and
    // borders add to it (content-box).
    for (axis, property) in [(Axis.horizontal, "max-width"), (Axis.vertical, "max-height")] {
        guard axes.contains(axis), let max = child.style.getPropertyValue(property).string,
              !max.isEmpty, host.style.getPropertyValue(property).string?.isEmpty ?? true else { continue }
        _ = host.style.setProperty(property, max)
    }
    webSetFlexAxes(host, axes)
    // A modifier around a prioritized view keeps its priority in the stack.
    if let priority = child.getAttribute(webLayoutPriorityAttribute).string,
       host.hasAttribute(webLayoutPriorityAttribute).boolean != true {
        _ = host.setAttribute(webLayoutPriorityAttribute, priority)
    }
}

/// The CSS `align-items` that places a column's narrower children by
/// `alignment`.
func webCSSAlignItems(_ alignment: HorizontalAlignment) -> String {
    switch alignment {
    case .leading: return "flex-start"
    case .trailing: return "flex-end"
    default: return "center"
    }
}

/// The CSS `align-items` that places a row's shorter children by
/// `alignment`.
func webCSSAlignItems(_ alignment: VerticalAlignment) -> String {
    switch alignment {
    case .top: return "flex-start"
    case .bottom: return "flex-end"
    default: return "center"
    }
}

/// The style of a stack's flex container: laid out along `mainAxis`,
/// `spacing` (resolved, in px) between children, narrower children placed
/// by `alignItems`.
func webStackStyle(mainAxis: Axis, spacing: Int, alignItems: String) -> String {
    let direction = mainAxis == .vertical ? "column" : "row"
    return "display: flex; flex-direction: \(direction); gap: \(spacing)px; align-items: \(alignItems);"
}

/// A stack's element: a flex container along `mainAxis` holding the
/// children `renderChildren` gives, `spacing` (resolved) apart. It expands
/// along the axes its children do, plus `alsoExpands` (a lazy stack's
/// cross axis).
func webMakeStack(mainAxis: Axis, spacing: Int, alignItems: String, alsoExpands: Axis = [],
                  perPairSpacing: Bool = false,
                  _ renderChildren: ((JSValue) -> Void) -> Void) -> JSValue {
    let div = document.createElement("div")
    div.style = .string(webStackStyle(mainAxis: mainAxis, spacing: spacing, alignItems: alignItems))

    var flex = alsoExpands
    var children: [JSValue] = []
    renderChildren { child in
        if mainAxis == .horizontal { webMakeDividerVertical(child) }
        flex.formUnion(webAdoptFlexChild(child, mainAxis: mainAxis))
        _ = div.appendChild(child)
        children.append(child)
    }
    webCancelGapsAroundSpacers(children, gap: spacing, mainAxis: mainAxis)
    // SwiftUI's default spacing differs per pair of neighbors in a column
    // (`defaultStackSpacing`); in a row it is always the one gap.
    if perPairSpacing { webMarkDefaultSpacingVStack(div, gap: spacing) }
    webApplyLayoutPriorities(children, sharing: mainAxis == .horizontal ? webShareRowWidth(children) : [])
    webSetFlexAxes(div, flex)
    return div
}

extension VStack: WebRendersChildrenUntracked, WebRenderable, WebDescribable {
    public func webCreateElement() -> JSValue {
        let stack = webMakeStack(mainAxis: .vertical, spacing: resolveStackSpacing(spacing),
                                 alignItems: webCSSAlignItems(alignment),
                                 perPairSpacing: webUsesPerPairSpacing(mainAxis: .vertical, spacing: spacing)) {
            webRenderChildren(content, $0)
        }
        webSetSpacingRole(stack, .vStack)
        return stack
    }

    public func webDescribeNode() -> WebDescriptorNode {
        let childDescs = webDescribeChildren(content)
        return WebDescriptorNode(
            kind: .vStack, typeName: "VStack",
            props: .vStack(WebVStackDescriptor(
                spacing: resolveStackSpacing(spacing),
                alignment: webHorizontalAlignmentDescriptor(alignment))),
            children: childDescs)
    }
}

extension HStack: WebRendersChildrenUntracked, WebRenderable, WebDescribable {
    public func webCreateElement() -> JSValue {
        let stack = webMakeStack(mainAxis: .horizontal, spacing: resolveStackSpacing(spacing),
                                 alignItems: webCSSAlignItems(alignment)) { webRenderChildren(content, $0) }
        webSetSpacingRole(stack, .hStack)
        return stack
    }

    public func webDescribeNode() -> WebDescriptorNode {
        let childDescs = webDescribeChildren(content)
        return WebDescriptorNode(
            kind: .hStack, typeName: "HStack",
            props: .hStack(WebHStackDescriptor(
                spacing: resolveStackSpacing(spacing),
                alignment: webVerticalAlignmentDescriptor(alignment))),
            children: childDescs)
    }
}

extension ZStack: WebRendersChildrenUntracked, WebRenderable, WebDescribable {
    public func webCreateElement() -> JSValue {
        let div = document.createElement("div")
        // Every child is in the one grid cell, so the stack is as big as its
        // largest child; the alignment places the smaller ones.
        let placement = webZStackPlacement(alignment)
        div.style = .string("display: grid; justify-items: \(placement.justify); align-items: \(placement.align);")

        var flex: Axis = []
        webRenderChildren(content) { child in
            // All children stack in the same grid cell
            child.style.object?.gridArea = "1 / 1"
            // An expanding child (a Color) fills the stack.
            let axes = webFlexAxes(fromAttribute: child.getAttribute(webFlexAttribute).string)
            if axes.contains(.horizontal) {
                _ = child.style.setProperty("justify-self", "stretch")
                _ = child.style.setProperty("width", "auto")
            }
            if axes.contains(.vertical) {
                _ = child.style.setProperty("align-self", "stretch")
                _ = child.style.setProperty("height", "auto")
            }
            flex.formUnion(axes)
            _ = div.appendChild(child)
        }
        webSetFlexAxes(div, flex)
        return div
    }

    public func webDescribeNode() -> WebDescriptorNode {
        let childDescs = webDescribeChildren(content)
        return WebDescriptorNode(
            kind: .zStack, typeName: "ZStack",
            props: .zStack(WebZStackDescriptor(
                alignment: webAlignmentDescriptor(alignment))),
            children: childDescs)
    }
}

/// Where a ZStack places a child smaller than the stack, as the grid's
/// justify-items (horizontal) and align-items (vertical).
func webZStackPlacement(_ alignment: Alignment) -> (justify: String, align: String) {
    func grid(_ flex: String) -> String {
        switch flex {
        case "flex-start": return "start"
        case "flex-end": return "end"
        default: return "center"
        }
    }
    let placement = webFramePlacement(alignment)
    return (grid(placement.horizontal), grid(placement.vertical))
}

extension Group: WebRendersChildrenUntracked, WebRenderable, WebMultiChildRenderable {
    public func webCreateElement() -> JSValue {
        // display: contents makes Group invisible to layout —
        // children participate directly in the parent flex container.
        let div = document.createElement("div")
        div.style = "display: contents;"
        webRenderChildren(content) { child in
            _ = div.appendChild(child)
        }

        return div
    }

    public func webForEachChild(_ body: (JSValue) -> Void) {
        BackendWeb.webRenderChildren(content, body)
    }
}

extension ForEach: WebRendersChildrenUntracked, WebRenderable, WebMultiChildRenderable {
    public func webCreateElement() -> JSValue {
        let div = document.createElement("div")
        webForEachChild { child in
            _ = div.appendChild(child)
        }
        return div
    }

    public func webForEachChild(_ body: (JSValue) -> Void) {
        for item in data {
            let (view, itemID) = webTrackOwnReads { (content(item), AnyHashable(item[keyPath: id])) }
            withViewPathComponent(.element(itemID)) {
                webRenderChildren(view) { element in
                    webMarkScrollTarget(element, ViewPath([.element(itemID)]))
                    body(element)
                }
            }
        }
    }
}

extension ForEach: WebDescribable {
    public func webDescribeNode() -> WebDescriptorNode {
        let childDescs = data.map { item in
            webDescribeView(content(item))
        }
        return WebDescriptorNode(kind: .composite, typeName: "ForEach", children: childDescs)
    }
}

extension Group: WebDescribable {
    public func webDescribeNode() -> WebDescriptorNode {
        WebDescriptorNode(
            kind: .composite, typeName: "Group",
            children: BackendWeb.flattenChildren(content).map(webDescribeAnyView))
    }
}

extension _ConditionalView: WebDescribable {
    public func webDescribeNode() -> WebDescriptorNode {
        switch self {
        case .trueContent(let v): return webDescribeView(v)
        case .falseContent(let v): return webDescribeView(v)
        }
    }
}

extension Optional: WebDescribable where Wrapped: View {
    public func webDescribeNode() -> WebDescriptorNode {
        switch self {
        case .none: return WebDescriptorNode(kind: .composite, typeName: "Optional.none")
        case .some(let v): return webDescribeView(v)
        }
    }
}

// MARK: - ViewThatFits

extension ViewThatFits: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        guard !children.isEmpty else {
            return document.createElement("div")
        }

        // Best-effort first-fit adaptive container.
        //
        // All children are rendered into hidden wrapper divs inside the
        // container. After mount (via requestAnimationFrame), each candidate's
        // scrollWidth is compared against the container's clientWidth. The
        // first child that fits is shown; all others are removed. If none
        // fit, the last child is shown as fallback.
        //
        // Selection is one-shot at initial mount. Resize re-evaluation is
        // not supported because removed children cannot be re-measured.
        //
        // Known limitation: lifecycle hooks (onAppear) fire for all candidates
        // during rendering, not just the chosen one. A side-effect-free
        // measurement path does not exist in the Web renderer yet.

        let container = document.createElement("div")
        container.style = "overflow: hidden; width: 100%;"

        // Render all children into hidden wrappers inside the container
        var wrappers: [JSValue] = []
        for (index, child) in children.enumerated() {
            let wrapper = document.createElement("div")
            wrapper.style = "display: none; width: max-content;"
            // Each candidate at its own path, so same-type candidates don't
            // share an identity (RFC #37).
            let el = withViewPathComponent(.child(index)) { webRenderAnyView(child) }
            _ = wrapper.appendChild(el)
            _ = container.appendChild(wrapper)
            wrappers.append(wrapper)
        }

        // Show the first child initially (will be corrected after mount)
        wrappers[0].style = "display: block; width: max-content;"

        // Post-mount measurement and selection
        let selectFit = webMakeClosure { [wrappers] _ in
            let availableWidth = container.clientWidth.number ?? (JSObject.global.window.innerWidth.number ?? 9999)

            // Briefly show all for measurement
            for w in wrappers { w.style = "display: block; width: max-content;" }

            var chosenIndex = wrappers.count - 1 // fallback to last
            for i in 0..<wrappers.count {
                let childWidth = wrappers[i].scrollWidth.number ?? 0
                if childWidth <= availableWidth {
                    chosenIndex = i
                    break
                }
            }

            // Show only the chosen child, remove others from DOM
            for (i, w) in wrappers.enumerated() {
                if i == chosenIndex {
                    w.style = "display: block;"
                } else {
                    _ = container.removeChild(w)
                }
            }
            return .undefined
        }
        _ = JSObject.global.requestAnimationFrame!(selectFit)

        return container
    }
}

// MARK: - Disabled modifier

/// Read the current isEnabled state from the environment.
private func webIsDisabled() -> Bool {
    !getCurrentEnvironment().isEnabled
}

extension DisabledView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        // Update environment: if this wrapper disables, set isEnabled false.
        // Ancestor disabled(true) cannot be undone by child disabled(false).
        let previousEnv = getCurrentEnvironment()
        var env = previousEnv
        if isDisabled {
            env.isEnabled = false
        }
        // If already disabled by ancestor, child disabled(false) is a no-op
        setCurrentEnvironment(env)
        let child = webRenderView(content)
        setCurrentEnvironment(previousEnv)
        return child
    }
}

// MARK: - Modifier views

extension PaddedView: WebRendersChildrenUntracked, WebRenderable, WebDescribable {
    public func webCreateElement() -> JSValue {
        let child = webRenderView(content)
        let padding = "padding: \(top)px \(trailing)px \(bottom)px \(leading)px;"
        let wrapper = document.createElement("div")
        wrapper.style = .string(padding)
        webMarkHostedNodeKind(wrapper, kind: .padding)
        _ = wrapper.appendChild(child)
        webAdoptFlexRoot(wrapper, child: child)
        return wrapper
    }

    public func webDescribeNode() -> WebDescriptorNode {
        WebDescriptorNode(
            kind: .padding, typeName: "PaddedView",
            props: .padding(WebPaddingDescriptor(
                top: top, bottom: bottom, leading: leading, trailing: trailing)),
            children: [webDescribeView(content)])
    }
}

/// The axes on which a frame is flexible: those without a fixed size whose
/// max is larger than its min. `.frame(maxWidth: .infinity)` fills;
/// `.frame(minWidth: 40, maxWidth: 100)` takes what it's offered, clamped
/// by its min-width and max-width.
func webFrameFlexAxes(width: Double?, height: Double?,
                      minWidth: Double?, maxWidth: Double?,
                      minHeight: Double?, maxHeight: Double?) -> Axis {
    var axes: Axis = []
    if width == nil, let maxWidth, maxWidth > (minWidth ?? 0) { axes.insert(.horizontal) }
    if height == nil, let maxHeight, maxHeight > (minHeight ?? 0) { axes.insert(.vertical) }
    return axes
}

/// Where a frame places its content, as a flex column's align-items
/// (horizontal) and justify-content (vertical).
func webFramePlacement(_ alignment: Alignment) -> (horizontal: String, vertical: String) {
    let horizontal: String
    switch alignment {
    case .topLeading, .leading, .bottomLeading: horizontal = "flex-start"
    case .topTrailing, .trailing, .bottomTrailing: horizontal = "flex-end"
    default: horizontal = "center"
    }
    let vertical: String
    switch alignment {
    case .topLeading, .top, .topTrailing: vertical = "flex-start"
    case .bottomLeading, .bottom, .bottomTrailing: vertical = "flex-end"
    default: vertical = "center"
    }
    return (horizontal, vertical)
}

extension FrameView: WebRendersChildrenUntracked, WebRenderable, WebDescribable {
    public func webCreateElement() -> JSValue {
        let child = webRenderView(content)
        var styles = [String]()
        if let w = width { styles.append("width: \(w)px") }
        if let h = height { styles.append("height: \(h)px") }
        if let minW = minWidth { styles.append("min-width: \(minW)px") }
        if let maxW = maxWidth { styles.append("max-width: \(maxW == .infinity ? 99999 : maxW)px") }
        if let minH = minHeight { styles.append("min-height: \(minH)px") }
        if let maxH = maxHeight { styles.append("max-height: \(maxH == .infinity ? 99999 : maxH)px") }
        // A flex column, so an expanding child fills the frame; the
        // alignment places other content (center by default).
        let placement = webFramePlacement(alignment)
        styles.append("display: flex")
        styles.append("flex-direction: column")
        styles.append("align-items: \(placement.horizontal)")
        styles.append("justify-content: \(placement.vertical)")

        let wrapper = document.createElement("div")
        wrapper.style = .string(styles.joined(separator: "; ") + ";")
        // The frame expands where its child does, except on an axis it fixes,
        // and where its own max is larger than its min.
        var flex = webAdoptFlexChild(child, mainAxis: .vertical)
        if width != nil { flex.remove(.horizontal) }
        if height != nil { flex.remove(.vertical) }
        flex.formUnion(webFrameFlexAxes(width: width, height: height,
                                        minWidth: minWidth, maxWidth: maxWidth,
                                        minHeight: minHeight, maxHeight: maxHeight))
        webSetFlexAxes(wrapper, flex)
        webSetSpacingRole(wrapper, .content)
        _ = wrapper.appendChild(child)
        return wrapper
    }

    public func webDescribeNode() -> WebDescriptorNode {
        WebDescriptorNode(
            kind: .frame, typeName: "FrameView",
            props: .frame(WebFrameDescriptor(
                width: width, height: height,
                minWidth: minWidth, minHeight: minHeight,
                maxWidth: maxWidth, maxHeight: maxHeight,
                alignment: webAlignmentDescriptor(alignment))),
            children: [webDescribeView(content)])
    }
}

extension ForegroundColorView: WebRendersChildrenUntracked, WebRenderable, WebDescribable {
    public func webCreateElement() -> JSValue {
        let child = webRenderView(content)
        let css = "color: \(color.cssColor); \(webTextColorProperty): \(color.cssColor);"
        let wrapper = document.createElement("div")
        wrapper.style = .string(css)
        webMarkHostedNodeKind(wrapper, kind: .foregroundColor)
        _ = wrapper.appendChild(child)
        webAdoptFlexRoot(wrapper, child: child)
        return wrapper
    }

    public func webDescribeNode() -> WebDescriptorNode {
        WebDescriptorNode(
            kind: .foregroundColor, typeName: "ForegroundColorView",
            props: .foregroundColor(webColorDescriptor(color)),
            children: [webDescribeView(content)])
    }
}

extension BackgroundView: WebRendersChildrenUntracked, WebRenderable, WebDescribable {
    public func webCreateElement() -> JSValue {
        if let color = background as? Color {
            let child = webRenderView(content)
            let css = "background-color: \(color.cssColor); display: flex; flex-direction: column;"
            let wrapper = document.createElement("div")
            wrapper.style = .string(css)
            webMarkHostedNodeKind(wrapper, kind: .background)
            _ = wrapper.appendChild(child)
            // The background takes its content's size, so it expands with it.
            webAdoptFlexRoot(wrapper, child: child)
            return wrapper
        }

        let stack = webRenderView(ZStack(alignment: alignment) {
            self.background
            content
        })
        // A background takes its content's size and never changes it (an
        // expanding gradient stretches to the content, not beyond): the
        // stack expands only as its content does.
        var contentAxes: Axis = []
        let count = Int(stack.children.length.number ?? 0)
        for index in stride(from: 1, to: count, by: 1) {
            contentAxes.formUnion(webFlexAxes(fromAttribute: stack.children[index].getAttribute(webFlexAttribute).string))
        }
        webSetFlexAxes(stack, contentAxes)
        // Nor does it make smaller content bigger (a GeometryReader behind a
        // thin line): stretched over the stack, it adds no size of its own.
        if count == 2, webFlexAxes(fromAttribute: stack.children[0].getAttribute(webFlexAttribute).string)
            == [.horizontal, .vertical] {
            _ = stack.children[0].style.setProperty("contain", "size")
            _ = stack.children[0].style.setProperty("contain-intrinsic-size", "0px")
        }
        webSetSpacingRole(stack, .content)
        return stack
    }

    public func webDescribeNode() -> WebDescriptorNode {
        if let color = background as? Color {
            return WebDescriptorNode(
                kind: .background, typeName: "BackgroundView",
                props: .background(webColorDescriptor(color)),
                children: [webDescribeView(content)])
        }

        return webDescribeView(ZStack(alignment: alignment) {
            self.background
            content
        })
    }
}

/// The CSS for a `.font(_:)`: its size, and its weight. As in SwiftUI,
/// every text style is regular weight except `.headline`, which is
/// semibold; a custom font takes the weight it names. A `.bold()` or
/// `.fontWeight(_:)` on the same text or around it replaces it.
func webFontCSS(_ font: Font) -> String {
    switch font {
    case .headline:
        return "font-size: \(Int(webFontPointSize(font)))px; font-weight: var(\(webTextWeightProperty), 600);"
    case .largeTitle, .title, .title2, .title3, .subheadline, .body, .callout, .footnote, .caption, .caption2:
        return "font-size: \(Int(webFontPointSize(font)))px; font-weight: var(\(webTextWeightProperty), 400);"
    case .custom(let size, let weight, _):
        return "font-size: \(size)px; font-weight: var(\(webTextWeightProperty), \(webFontWeight(weight)));"
    }
}

/// The weight set by `.bold()` or `.fontWeight(_:)`. A font reads it, as such
/// a weight, inside or around the font, replaces the font's own (#659).
let webTextWeightProperty = "--swiftopenui-weight"

func webTextWeightCSS(_ weight: Int) -> String {
    "font-weight: \(weight); \(webTextWeightProperty): \(weight);"
}

func webFontWeight(_ weight: FontWeight) -> Int {
    switch weight {
    case .ultraLight: return 100
    case .thin:       return 200
    case .light:      return 300
    case .regular:    return 400
    case .medium:     return 500
    case .semibold:   return 600
    case .bold:       return 700
    case .heavy:      return 800
    case .black:      return 900
    }
}

extension FontModifiedView: WebRendersChildrenUntracked, WebRenderable, WebDescribable {
    public func webDescribeNode() -> WebDescriptorNode {
        WebDescriptorNode(
            kind: .font, typeName: "FontModifiedView",
            props: .font(WebFontDescriptor(font: font)),
            children: [webDescribeView(content)])
    }

    public func webCreateElement() -> JSValue {
        let child = webRenderView(content)
        let wrapper = document.createElement("div")
        wrapper.style = .string(webFontWrapperCSS(font))
        webSetSpacingRole(wrapper, .content)
        _ = wrapper.appendChild(child)
        webAdoptFlexRoot(wrapper, child: child)
        return wrapper
    }
}

extension BorderView: WebRendersChildrenUntracked, WebRenderable, WebDescribable {
    public func webCreateElement() -> JSValue {
        let child = webRenderView(content)
        let wrapper = document.createElement("div")
        wrapper.style = .string(webBorderCSS(width: width, color: color.cssColor))
        webSetSpacingRole(wrapper, .content)
        _ = wrapper.appendChild(child)
        webAdoptFlexRoot(wrapper, child: child)
        return wrapper
    }

    public func webDescribeNode() -> WebDescriptorNode {
        WebDescriptorNode(
            kind: .border, typeName: "BorderView",
            props: .border(WebBorderDescriptor(
                color: webColorDescriptor(color), width: width)),
            children: [webDescribeView(content)])
    }
}

/// `.border`: drawn over the view, inside its frame, as in SwiftUI (#118).
/// An outline with a negative offset takes no space, so the view keeps its
/// size and position, and paints after the content. (A CSS border grew the
/// box and moved the content in; an inset box-shadow would paint under the
/// content's background.)
func webBorderCSS(width: Int, color: String) -> String {
    "outline: \(width)px solid \(color); outline-offset: -\(width)px;"
}

// MARK: - Type-erased / conditional views

extension AnyView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        webRenderAnyView(wrapped)
    }
}

/// The view a custom `ViewModifier` receives as `content`; renders the
/// modified view.
extension _ViewModifierContent: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        webRenderAnyView(wrapped.wrapped)
    }
}

extension _ConditionalView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        switch self {
        case .trueContent(let view): return withViewPathComponent(.branch(0)) { webRenderView(view) }
        case .falseContent(let view): return withViewPathComponent(.branch(1)) { webRenderView(view) }
        }
    }
}

extension ViewList: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let container = document.createElement("div")
        for (path, child) in webTrackOwnReads({ identifiedChildren(of: self) }) {
            _ = container.appendChild(withViewPath(path) { webRenderAnyView(child) })
        }
        return container
    }
}

// MARK: - TupleView rendering

extension TupleView: WebRendersChildrenUntracked, WebMultiChildRenderable {
    public func webForEachChild(_ body: (JSValue) -> Void) {
        var index = 0
        func render<C: View>(_ child: C) {
            withViewPathComponent(.child(index)) { webRenderChildren(child, body) }
            index += 1
        }
        repeat render(each value)
    }
}

// MARK: - Optional view

extension Optional: WebRendersChildrenUntracked, WebRenderable where Wrapped: View {
    public func webCreateElement() -> JSValue {
        switch self {
        case .some(let view): return withViewPathComponent(.branch(0)) { webRenderView(view) }
        case .none: return document.createElement("span")
        }
    }
}

// MARK: - Environment modifier views

extension EnvironmentObjectModifierView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        var env = getCurrentEnvironment()
        env.setObject(object)
        setCurrentEnvironment(env)
        let result = webRenderView(content)
        return result
    }
}

extension EnvironmentObservableModifierView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        var env = getCurrentEnvironment()
        env.setObject(object)
        setCurrentEnvironment(env)
        let result = webRenderView(content)
        return result
    }
}

extension EnvironmentModifierView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        webWithEnvironment(keyPath, value) { webRenderView(content) }
    }
}

/// Runs `body` with one environment value changed, then restores the
/// previous environment, so the change reaches only the modifier's content
/// and not its siblings (as the other backends do).
func webWithEnvironment<V, R>(_ keyPath: WritableKeyPath<EnvironmentValues, V>, _ value: V,
                              _ body: () -> R) -> R {
    let previous = getCurrentEnvironment()
    var env = previous
    env[keyPath: keyPath] = value
    setCurrentEnvironment(env)
    defer { setCurrentEnvironment(previous) }
    return body()
}

// MARK: - Phase A views

extension Toggle: WebRenderable {
    public func webCreateElement() -> JSValue {
        let disabled = webIsDisabled()
        let env = getCurrentEnvironment()
        let container = document.createElement("label")
        container.style = .string("display: flex; align-items: center; gap: 8px; cursor: \(disabled ? "default" : "pointer"); opacity: \(disabled ? 0.4 : 1.0);")

        let input = document.createElement("input")
        input.type = "checkbox"
        // Apply switch style via CSS appearance
        if env.toggleStyle == .switch {
            input.style = .string("appearance: none; -webkit-appearance: none; width: 40px; height: 22px; background: #ccc; border-radius: 11px; position: relative; cursor: pointer; transition: background 0.2s;")
            // TODO: add ::before pseudo-element for the knob via CSS class
        }
        _ = input.style.setProperty("flex-shrink", "0")
        input.checked = .boolean(isOn.wrappedValue)
        if disabled { input.disabled = .boolean(true) }

        let binding = isOn
        let handler = webMakeClosure { _ in
            binding.wrappedValue = input.checked.boolean ?? false
            return .undefined
        }
        _ = input.addEventListener("change", handler)

        let text = webLimitedText(webPlainText(label))
        _ = container.appendChild(input)
        _ = container.appendChild(text)
        return container
    }
}

/// A Slider takes the width offered, as in SwiftUI: the rest of an HStack
/// beside a fixed-width Text, the width of a VStack. Its height is its own.
let webSliderFlexAxes: Axis = .horizontal

extension Slider: WebRenderable, WebDescribable {
    public func webCreateElement() -> JSValue {
        let input = document.createElement("input")
        input.type = "range"
        input.min = .string("\(range.lowerBound)")
        input.max = .string("\(range.upperBound)")
        input.step = .string("\(step)")
        let disabled = webIsDisabled()
        if disabled { input.disabled = .boolean(true) }
        input.value = .string("\(value.wrappedValue)")
        input.style = .string("width: 100%; opacity: \(disabled ? 0.4 : 1.0);")

        let binding = value
        let handler = webMakeClosure { _ in
            if let str = input.value.string, let val = Double(str) {
                binding.wrappedValue = val
            }
            return .undefined
        }
        _ = input.addEventListener("input", handler)
        webMarkHostedNodeKind(input, kind: .slider)
        webSetFlexAxes(input, webSliderFlexAxes)

        // Interactive deferral: during a pointer drag, no host around the
        // slider rebuilds, as any of them would replace it.
        let drag = WebInteraction()
        let downHandler = webMakeClosure { _ in
            drag.begin(on: webContainingViewHosts(of: input))
            // Add document-level pointerup/pointercancel to catch release anywhere
            let doc = JSObject.global.document
            var upHandler: JSClosure!
            upHandler = webMakeClosure { _ in
                drag.end()
                _ = doc.removeEventListener("pointerup", upHandler)
                _ = doc.removeEventListener("pointercancel", upHandler)
                return .undefined
            }
            _ = doc.addEventListener("pointerup", upHandler)
            _ = doc.addEventListener("pointercancel", upHandler)
            return .undefined
        }
        _ = input.addEventListener("pointerdown", downHandler)

        return input
    }

    public func webDescribeNode() -> WebDescriptorNode {
        WebDescriptorNode(
            kind: .slider, typeName: "Slider",
            props: .slider(WebSliderDescriptor(
                value: value.wrappedValue, range: range, step: step)))
    }
}

extension ScrollView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let div = document.createElement("div")
        let overflowX = axes.contains(.horizontal) ? "auto" : "hidden"
        let overflowY = axes.contains(.vertical) ? "auto" : "hidden"
        div.style = .string("overflow-x: \(overflowX); overflow-y: \(overflowY); max-height: 100%;")

        // The offset survives the host's rebuilds (#175).
        webKeepScrollOffset(div, of: Self.self)

        // One content element. Several views (a ForEach, a list of views)
        // sit in an implicit stack, as in SwiftUI: a VStack, or an HStack in
        // a horizontal-only ScrollView. A VStack or HStack is kept as is.
        let child: JSValue
        let elements = webLayoutElements(of: content)
        if let elements {
            let stack = document.createElement("div")
            let direction = axes == .horizontal ? "row" : "column"
            stack.style = .string("display: flex; flex-direction: \(direction); gap: \(resolveStackSpacing(-1))px; align-items: center;")
            webRenderElements(elements) { _ = stack.appendChild($0) }
            child = stack
        } else {
            child = webRenderView(content)
        }
        // Content sits top-leading. Along a horizontal scroll axis it keeps
        // its own width instead of stretching to the ScrollView's: a column
        // aligned to the start sizes it like its content and leaves an
        // explicit width alone.
        let contentAxes = webFlexAxes(fromAttribute: child.getAttribute(webFlexAttribute).string)
        if axes.contains(.horizontal) {
            _ = div.style.setProperty("display", "flex")
            _ = div.style.setProperty("flex-direction", "column")
            _ = div.style.setProperty("align-items", "flex-start")
            _ = child.style.setProperty("flex-shrink", "0")
            // One-line titles would rather get narrower than scroll.
            if webHasOneLineText(child), ["min-width", "width", "max-width"].allSatisfy({
                child.style.getPropertyValue($0).string?.isEmpty ?? true
            }) {
                _ = child.style.setProperty("min-width", "max-content")
            }
            // Content that expands vertically (a LazyHGrid) fills the height
            // of a horizontal-only ScrollView.
            if !axes.contains(.vertical) && contentAxes.contains(.vertical) {
                _ = child.style.setProperty("flex-grow", "1")
            }
        }
        // A vertical-only ScrollView is a block, so content that expands
        // horizontally already fills its width.
        _ = div.appendChild(child)
        webSetFlexAxes(div, webScrollViewFlexAxes(scrollAxes: axes, contentAxes: contentAxes))
        return div
    }
}

/// The axes a ScrollView expands on: its scroll axes, and the other axis
/// only where its content expands (a LazyVStack, a
/// `.frame(maxWidth: .infinity)`), as in SwiftUI. Otherwise it hugs its
/// content on that axis (`scenario_scrollViewVerticalFixedFrame`).
func webScrollViewFlexAxes(scrollAxes: Axis, contentAxes: Axis) -> Axis {
    scrollAxes.union(contentAxes)
}

extension SecureField: WebRenderable {
    public func webCreateElement() -> JSValue {
        let input = document.createElement("input")
        input.type = "password"
        input.value = .string(text.wrappedValue)
        input.placeholder = .string(placeholder)
        let disabled = webIsDisabled()
        input.style = .string("padding: 6px 8px; font-size: 16px; width: 100%; box-sizing: border-box; opacity: \(disabled ? 0.4 : 1.0);")
        if disabled { input.disabled = .boolean(true) }
        webInstallIMECompositionGuard(on: input)

        let binding = text
        let handler = webMakeClosure { _ in
            let newValue = input.value.string ?? ""
            if newValue != binding.wrappedValue {
                binding.wrappedValue = newValue
            }
            return .undefined
        }
        _ = input.addEventListener("input", handler)

        // Wire onSubmit: fire on Enter key
        let env = getCurrentEnvironment()
        if let submitAction = env.submitAction {
            let keyHandler = webMakeClosure { args in
                let e = args[0]
                if e.key.string == "Enter" {
                    submitAction()
                }
                return .undefined
            }
            _ = input.addEventListener("keydown", keyHandler)
        }

        return input
    }
}

extension TextEditor: WebRenderable {
    public func webCreateElement() -> JSValue {
        let textarea = document.createElement("textarea")
        textarea.value = .string(text.wrappedValue)
        let disabled = webIsDisabled()
        textarea.style = .string("padding: 6px 8px; font-size: 16px; width: 100%; min-height: 80px; box-sizing: border-box; resize: vertical; opacity: \(disabled ? 0.4 : 1.0);")
        if disabled { textarea.disabled = .boolean(true) }
        webInstallIMECompositionGuard(on: textarea)

        let binding = text
        let handler = webMakeClosure { _ in
            let newValue = textarea.value.string ?? ""
            if newValue != binding.wrappedValue {
                binding.wrappedValue = newValue
            }
            return .undefined
        }
        _ = textarea.addEventListener("input", handler)

        return textarea
    }
}

extension Link: WebRenderable {
    public func webCreateElement() -> JSValue {
        let a = document.createElement("a")
        a.href = .string(destination)
        a.target = "_blank"
        a.textContent = .string(title)
        a.style = "color: #0a84ff; text-decoration: underline; text-decoration-line: underline var(--swiftopenui-strikethrough,); cursor: pointer;"
        return webLimitedText(a)
    }
}

extension Form: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let div = document.createElement("div")
        div.style = "display: flex; flex-direction: column; gap: 8px; padding: 12px;"

        webRenderChildren(content) { child in
            _ = div.appendChild(child)
        }
        return div
    }
}

extension Section: WebRendersChildrenUntracked, WebRenderable {
    /// [Header (a view, or text)] [Content] [Footer (a view, or text)], each
    /// at a path of its own, as on GTK4: views of one type in them keep
    /// their own state.
    public func webCreateElement() -> JSValue {
        let div = document.createElement("div")
        div.style = "display: flex; flex-direction: column; gap: 4px;"

        func append(_ tag: String, _ css: String, _ view: AnyView?, _ text: String?, at path: ViewPathComponent) {
            guard view != nil || text != nil else { return }
            let part = document.createElement(view == nil ? tag : "div")
            part.style = .string("margin: 0; " + css + (view == nil ? "" : " display: flex; flex-direction: column; gap: 4px;"))
            if let view {
                withViewPathComponent(path) {
                    webRenderChildren(view) { child in
                        _ = part.appendChild(child)
                    }
                }
            } else if let text {
                _ = part.appendChild(webLimitedText(webPlainText(text)))
            }
            _ = div.appendChild(part)
        }

        append("h3", "font-size: 14px; font-weight: var(\(webTextWeightProperty), 600); color: #888; \(webTextColorProperty): initial;", headerView, header, at: .child(0))
        withViewPathComponent(.child(1)) {
            webRenderChildren(content) { child in
                _ = div.appendChild(child)
            }
        }
        append("p", "font-size: 12px; color: #666; \(webTextColorProperty): initial;", footerView, footer, at: .child(2))
        return div
    }
}

// MARK: - Phase A modifiers

extension CornerRadiusView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let child = webRenderView(content)
        let wrapper = document.createElement("div")
        wrapper.style = .string("display: inline-block; border-radius: \(radius)px; overflow: hidden;")
        _ = wrapper.appendChild(child)
        webAdoptFlexRoot(wrapper, child: child)
        return wrapper
    }
}

extension LabelsHiddenView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        // Push `labelsHidden = true` for the content subtree so
        // label-bearing controls (currently `Picker`) can consult
        // the flag and omit their inline label prefix. Mirrors the
        // GTK4 renderer — without this push, the modifier would be
        // a no-op on Web even though its renderable extension
        // exists. (Web's Picker renderer does not yet consult the
        // flag as of this writing, but completing the env plumbing
        // now means the inline-label suppression will work once
        // WebPicker is updated in parity with GTK4/Win32.)
        var env = getCurrentEnvironment()
        env.labelsHidden = true
        setCurrentEnvironment(env)
        return webRenderView(content)
    }
}

extension HelpView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let element = webRenderView(content)
        // The `title` attribute is the web-native tooltip mechanism,
        // honored by every mainstream browser on hover.
        element.title = .string(text)
        return element
    }
}

/// The CSS `filter` for `.shadow(color:radius:x:y:)`: as in SwiftUI, the
/// shadow of what the view draws, such as the letters of a text, not of its
/// box. SwiftUI's radius is about the blur's standard deviation, and so is
/// this filter's (a `box-shadow` takes twice that).
func webShadowCSS(x: Double, y: Double, radius: Double, color: Color) -> String {
    "drop-shadow(\(x)px \(y)px \(radius)px \(color.cssColor))"
}

/// On the wrapper of a shadowed view, and on a `Menu`'s dropdown while open.
private let webShadowAttribute = "data-swiftopenui-shadow"
private let webOpenMenuAttribute = "data-swiftopenui-open-menu"

/// A filter keeps the z-index of what is in it to itself, so the view comes
/// before its siblings while a menu or popover in it is open.
private let webShadowStyles = """
    [\(webShadowAttribute)]:has([\(webOpenMenuAttribute)], [\(webPopoverAttribute)]) { position: relative; z-index: 10000; }
    """

private var _webShadowStylesInstalled = false

extension ShadowView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        if !_webShadowStylesInstalled {
            _webShadowStylesInstalled = true
            let style = document.createElement("style")
            style.textContent = .string(webShadowStyles)
            _ = document.head.appendChild(style)
        }
        let child = webRenderView(content)
        let wrapper = document.createElement("div")
        _ = wrapper.setAttribute(webShadowAttribute, "")
        wrapper.style = .string("display: inline-block; filter: \(webShadowCSS(x: x, y: y, radius: radius, color: color));")
        _ = wrapper.appendChild(child)
        webAdoptFlexRoot(wrapper, child: child)
        return wrapper
    }
}

extension RotationView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let child = webRenderView(content)
        let wrapper = document.createElement("div")
        wrapper.style = .string("display: inline-block; transform: rotate(\(angle)deg); transform-origin: center;")
        webMarkAnimatable(wrapper, role: "rotation")
        _ = wrapper.appendChild(child)
        webAdoptFlexRoot(wrapper, child: child)
        return wrapper
    }
}

// MARK: - Phase B views

extension NavigationSplitViewColumnWidthView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        // Renders content; width constraints are consumed by NavigationSplitView (Phase C).
        webRenderView(content)
    }
}

/// A List fills its space, so rows beyond it scroll inside the List
/// rather than being clipped.
/// A List takes the space offered on both axes, as in SwiftUI.
let webListFlexAxes: Axis = [.horizontal, .vertical]

let webListCSS = "display: flex; flex-direction: column; border: 1px solid #333; border-radius: 4px; overflow: auto;"

extension List: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let div = document.createElement("div")
        div.style = .string(webListCSS)
        // A List scrolls its own div; its offset survives the host's
        // rebuilds, as a ScrollView's does (#216 / #220 on GTK4 / Win32).
        webKeepScrollOffset(div, of: Self.self)

        webRendering(with: { $0.webInListRow = true }) { webRenderChildren(content) { child in
            let row = document.createElement("div")
            // Use CSS to add border to all but the last item
            row.style = "padding: 8px 12px;"
            row.className = "swiftopenui-list-row"
            _ = row.appendChild(child)
            _ = div.appendChild(row)
        } }

        // Add a global style tag for the list row borders if not already present
        webEnsureListRowStyles()

        webSetFlexAxes(div, webListFlexAxes)
        return div
    }
}

// MARK: - Material Symbols

/// The bundled Material Symbols font, served beside the example pages by
/// web/build-wasm.sh and registered once at startup (webRegisterSymbolFont).
let webSymbolFontURL = "fonts/MaterialSymbolsRounded-Regular.ttf"

/// Its filled instance, for SF `.fill` names (`SFSymbolCompatibility.isFilled`).
let webFilledSymbolFontURL = "fonts/MaterialSymbolsRounded-Regular-Filled.ttf"

/// The symbol font faces the page registers: each family and its URL.
let webSymbolFontFaces: [(family: String, url: String)] = [
    (MaterialSymbolsResources.roundedRegularFamilyName, webSymbolFontURL),
    (MaterialSymbolsResources.roundedFilledFamilyName, webFilledSymbolFontURL),
]

/// Set by `.font()` to its point size, so a symbol inside takes the font's
/// size, as in SwiftUI (and Win32 since #144).
let webSymbolFontSizeProperty = "--swiftopenui-font-size"

/// Whether an SF name draws in the filled family: a `.fill` name the map
/// knows. The placeholder for an unknown name stays outlined.
func webSystemSymbolIsFilled(_ name: String) -> Bool {
    SFSymbolCompatibility.isFilled(name) && SFSymbolCompatibility.materialName(for: name) != nil
}

/// The glyph element for an SF name (`Image(systemName:)`, a Label's
/// `systemImage`): its Material glyph, filled for a `.fill` name.
func webSystemSymbolElement(_ name: String, scale: ImageScale) -> JSValue {
    webMaterialSymbolElement(webMaterialName(forSystemName: name), scale: scale, accessibleName: name,
                             filled: webSystemSymbolIsFilled(name))
}

/// The Material name drawn for `Image(systemName:)`: the SF→Material map,
/// or the `help_outline` placeholder for a name it doesn't know, as GTK4.
func webMaterialName(forSystemName name: String) -> String {
    SFSymbolCompatibility.materialName(for: name)
        ?? SFSymbolCompatibility.missingSymbolPlaceholderName
}

/// The point size of a `Font` as the Web backend renders it (its CSS
/// font-size). Core's `Font.pointSize` holds GTK4's sizes, which differ.
func webFontPointSize(_ font: Font) -> Double {
    switch font {
    case .largeTitle: return 34
    case .title: return 28
    case .title2: return 22
    case .title3: return 20
    case .headline, .body: return 17
    case .subheadline: return 15
    case .callout: return 16
    case .footnote: return 13
    case .caption: return 12
    case .caption2: return 11
    case .custom(let size, _, _): return Double(size)
    }
}

/// CSS for a `.font()` wrapper: the font, plus its plain size in
/// `--swiftopenui-font-size` for the symbols inside. Each wrapper sets its
/// own, so the innermost `.font()` wins; text never reads the property.
func webFontWrapperCSS(_ font: Font) -> String {
    webFontCSS(font) + " \(webSymbolFontSizeProperty): \(webFontPointSize(font))px;"
}

/// A symbol's em per point of the font in effect: `ImageScale.medium` (20)
/// at a 14 pt body, so its ink is about the font's size, as on macOS. The
/// same factor as Win32's `win32SymbolEmPerFontSize` and GTK4's
/// `gtkSymbolEmPerFontSize`.
let webSymbolEmPerFontSize = Double(ImageScale.medium.pointSize) / 14

/// What a symbol's em is the font size times: the factor above, scaled by
/// `.imageScale` relative to `.medium`. Rounded to 6 places for the CSS.
func webSymbolEmScale(_ scale: ImageScale) -> Double {
    let ratio = Double(scale.pointSize) / Double(ImageScale.medium.pointSize)
    return (webSymbolEmPerFontSize * ratio * 1_000_000).rounded() / 1_000_000
}

/// CSS for a Material Symbols glyph. The glyph is the symbol's name, which
/// the font's ligatures replace. Its em is the font in effect (Web's body
/// size with no `.font()`) × `webSymbolEmScale`, so no font is the same as
/// `.font(.body)`. The box is the em square, the glyph filling it: a block,
/// so a `.font()` wrapper's line height doesn't add to it. Its color is
/// inherited, so `.foregroundColor` applies.
func webMaterialSymbolCSS(scale: ImageScale, filled: Bool = false) -> String {
    let body = webFontPointSize(.body)
    let bodyText = body == body.rounded() ? String(Int(body)) : String(body)
    return "font-family: '\(MaterialSymbolsResources.familyName(filled: filled))'; "
        + "font-size: calc(var(\(webSymbolFontSizeProperty), \(bodyText)px) * \(webSymbolEmScale(scale))); "
        + "font-weight: normal; font-style: normal; line-height: 1; letter-spacing: normal; "
        + "text-transform: none; white-space: nowrap; font-feature-settings: 'liga'; "
        + "display: block; width: 1em; height: 1em; text-align: center; "
        + "overflow: hidden; user-select: none;"
}

/// A glyph element. `accessibleName` is the name the app gave (the SF name
/// for `Image(systemName:)`), so a screen reader doesn't read the drawn
/// Material name, which for an unmapped SF name is the placeholder's.
func webMaterialSymbolElement(_ name: String, scale: ImageScale, accessibleName: String,
                              filled: Bool = false) -> JSValue {
    let span = document.createElement("span")
    span.textContent = .string(name)
    span.style = .string(webMaterialSymbolCSS(scale: scale, filled: filled))
    _ = span.setAttribute("role", "img")
    _ = span.setAttribute("aria-label", accessibleName)
    return span
}

/// Registers the bundled Material Symbols fonts (outlined and filled) with
/// the page once. The browser downloads each only when a symbol in it is
/// first drawn; until then (at
/// most 3s) symbol text stays invisible rather than showing the name.
func webRegisterSymbolFont() {
    guard let fontFace = JSObject.global.FontFace.function,
          let fonts = document.fonts.object else { return }
    for (family, url) in webSymbolFontFaces {
        let descriptors = JSObject.global.Object.function!.new()
        descriptors.display = "block"
        _ = fonts.add?(fontFace.new(family, "url(\(url))", descriptors))
    }
}

extension SwiftOpenUI.Image: WebRenderable {
    public func webCreateElement() -> JSValue {
        let size = scale.pointSize
        switch source {
        case .filePath(let path):
            let img = document.createElement("img")
            img.src = .string(path)
            if isResizable {
                // Resizable: fill any surrounding frame. The image stretches
                // to match the parent's width/height (set by the .frame()
                // wrapper). object-fit: fill matches SwiftUI's resizable
                // semantics (no aspect preservation).
                img.style = .string("width: 100%; height: 100%; object-fit: fill;")
            } else {
                // Non-resizable: render at the image's natural pixel size.
                // Surrounding frames position but do not scale the image.
                img.style = .string("display: inline-block;")
            }
            return img
        case .systemName(let name):
            // SwiftUI spaces a symbol as text in a stack.
            let symbol = webSystemSymbolElement(name, scale: scale)
            webSetSpacingRole(symbol, .text)
            return symbol
        case .materialSymbol(let name):
            return webMaterialSymbolElement(name, scale: scale, accessibleName: name)
        case .decoded(_, let width, let height, _):
            // TODO(Image-decoded, Web): render via a <canvas> + ImageData
            // (canvas is RGBA — swizzle from .bgra8). Placeholder until the Web
            // backend gets a platform pass; GTK4 is the verified reference.
            let span = document.createElement("span")
            span.textContent = .string("[decoded \(width)×\(height)]")
            span.style = .string("font-size: \(size)px; color: #888;")
            return span
        }
    }
}

extension ProgressView: WebRenderable {
    public func webCreateElement() -> JSValue {
        let progress = document.createElement("progress")
        progress.style = "width: 100%;"
        if let val = value {
            progress.value = .number(val)
            progress.max = .number(total)
        }
        // No value attribute = indeterminate (browser handles natively)
        return progress
    }
}

extension Stepper: WebRenderable {
    /// SwiftUI's `Stepper(_:value:in:step:)`: the label and a −/+ pair, with
    /// no value readout (RFC `docs/proposals/stepper-value-display.md`,
    /// option C). The button that can't move the value is disabled.
    public func webCreateElement() -> JSValue {
        let disabled = webIsDisabled()
        let container = document.createElement("div")
        container.style = .string("display: flex; align-items: center; gap: 8px; opacity: \(disabled ? 0.4 : 1.0);")

        if !label.isEmpty {
            let labelSpan = document.createElement("label")
            labelSpan.textContent = .string(label)
            _ = container.appendChild(webLimitedText(labelSpan))
        }

        let binding = value
        let rng = range
        let stp = step

        let minus = document.createElement("button")
        minus.textContent = "-"
        minus.style = "width: 28px; height: 28px;"
        let plus = document.createElement("button")
        plus.textContent = "+"
        plus.style = "width: 28px; height: 28px;"

        // Disable the direction that can't change the value; `.disabled`
        // disables both.
        let updateEnabled = {
            let v = binding.wrappedValue
            minus.disabled = .boolean(disabled || v <= rng.lowerBound)
            plus.disabled = .boolean(disabled || v >= rng.upperBound)
        }
        updateEnabled()

        let minusHandler = webMakeClosure { _ in
            let newVal = max(rng.lowerBound, binding.wrappedValue - stp)
            if newVal != binding.wrappedValue { binding.wrappedValue = newVal }
            updateEnabled()
            return .undefined
        }
        minus.onclick = .object(minusHandler)
        let plusHandler = webMakeClosure { _ in
            let newVal = min(rng.upperBound, binding.wrappedValue + stp)
            if newVal != binding.wrappedValue { binding.wrappedValue = newVal }
            updateEnabled()
            return .undefined
        }
        plus.onclick = .object(plusHandler)

        let pair = document.createElement("div")
        pair.style = "display: flex; gap: 2px;"
        _ = pair.appendChild(minus)
        _ = pair.appendChild(plus)
        _ = container.appendChild(pair)
        return container
    }
}

extension SwiftOpenUI.Label: WebRenderable {
    public func webCreateElement() -> JSValue {
        let container = document.createElement("span")
        container.style = "display: inline-flex; align-items: center; gap: 4px;"

        if let path = imagePath {
            let img = document.createElement("img")
            img.src = .string(path)
            img.style = "width: 16px; height: 16px; flex-shrink: 0; object-fit: contain;"
            _ = container.appendChild(img)
        } else if let sysName = systemImage {
            let symbol = webSystemSymbolElement(sysName, scale: .medium)
            _ = symbol.style.setProperty("flex-shrink", "0")
            _ = container.appendChild(symbol)
        }

        _ = container.appendChild(webLimitedText(webPlainText(title)))
        return container
    }
}

/// What a DisclosureGroup's <summary> shows: its label view when it has one
/// (the content:label: form, and OutlineGroup's parent rows), else its title.
enum WebDisclosureSummary: Equatable {
    case title(String)
    case labelView
}

func webDisclosureSummary(title: String, hasLabelView: Bool) -> WebDisclosureSummary {
    hasLabelView ? .labelView : .title(title)
}

extension DisclosureGroup: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let details = document.createElement("details")

        // Expansion. With a binding, the app owns it. Without one, the group
        // keeps its own (#175): stored by identity in the host's pass, so a
        // rebuild keeps it. <details> toggles itself and already holds its
        // content, so a toggle only writes the new value through; no
        // rebuild. Outside a pass (no identity) it stays as built.
        var expanded = isExpanded
        var writeThrough: ((Bool) -> Void)?
        if onExpandedChange == nil,
           let lifecycle = WebViewHost.currentBuilding?.lifecycle,
           let identity = lifecycle.recorder.record(Self.self) {
            let store = lifecycle.restorable
            expanded = store.value(Bool.self, for: identity) ?? isExpanded
            writeThrough = { store.set($0, for: identity) }
        }
        if expanded {
            details.open = .boolean(true)
        }

        let summary = document.createElement("summary")
        switch webDisclosureSummary(title: title, hasLabelView: labelView != nil) {
        case .title(let text):
            summary.style = .string("cursor: pointer; font-weight: var(\(webTextWeightProperty), 600); padding: 4px 0;")
            // Beside the disclosure marker, also when it is cut.
            let label = document.createElement("span")
            label.style = "display: inline-flex; vertical-align: middle; max-width: calc(100% - 1.5em);"
            _ = label.appendChild(webLimitedText(webPlainText(text)))
            _ = summary.appendChild(label)
        case .labelView:
            // DisclosureGroup(content:label:), and every OutlineGroup parent
            // row: the label view, beside the disclosure marker, as GTK4 and
            // Win32 draw it.
            summary.style = "cursor: pointer; padding: 4px 0;"
            let label = document.createElement("span")
            label.style = "display: inline-flex; vertical-align: middle;"
            // Label and content are the group's two children, so views in
            // one never share an identity with views in the other.
            _ = label.appendChild(withViewPathComponent(.child(0)) { webRenderView(labelView!) })
            _ = summary.appendChild(label)
        }
        _ = details.appendChild(summary)

        let contentDiv = document.createElement("div")
        contentDiv.style = "padding: 4px 0 4px 16px;"
        let child = withViewPathComponent(.child(1)) { webRenderView(content) }
        _ = contentDiv.appendChild(child)
        _ = details.appendChild(contentDiv)

        // Attached after `open` is set. Setting `open` above also queues a
        // "toggle" event; it fires later with the value set here, so it
        // writes the value the group already has.
        if let callback = onExpandedChange ?? writeThrough {
            let handler = webMakeClosure { _ in
                let isOpen = details.open.boolean ?? false
                callback(isOpen)
                return .undefined
            }
            _ = details.addEventListener("toggle", handler)
        }

        return details
    }
}

extension Picker: WebRenderable {
    public func webCreateElement() -> JSValue {
        let disabled = webIsDisabled()
        let container = document.createElement("div")
        container.style = .string("display: flex; align-items: center; gap: 8px; opacity: \(disabled ? 0.4 : 1.0);")

        if !label.isEmpty {
            let labelEl = document.createElement("label")
            labelEl.textContent = .string(label)
            _ = container.appendChild(webLimitedText(labelEl))
        }

        switch style {
        case .segmented, .palette:
            // Segmented control: row of buttons with active state
            let row = document.createElement("div")
            row.style = "display: flex; gap: 0;"
            for (i, option) in options.enumerated() {
                let btn = document.createElement("button")
                btn.textContent = .string(option)
                let isActive = i == selected
                let bg = isActive ? "#0a84ff" : "#444"
                let color = isActive ? "white" : "#ccc"
                let cursor = disabled ? "default" : "pointer"
                var btnStyle = "padding: 4px 12px; font-size: 13px; cursor: \(cursor); border: 1px solid #555; background: \(bg); color: \(color);"
                if i == 0 { btnStyle += " border-radius: 4px 0 0 4px;" }
                else if i == options.count - 1 { btnStyle += " border-radius: 0 4px 4px 0; border-left: none;" }
                else { btnStyle += " border-radius: 0; border-left: none;" }
                btn.style = .string(btnStyle)
                if disabled { btn.disabled = .boolean(true) }

                if !disabled, let callback = onChanged {
                    let idx = i
                    let handler = webMakeClosure { _ in
                        callback(idx)
                        return .undefined
                    }
                    btn.onclick = .object(handler)
                }
                _ = row.appendChild(btn)
            }
            _ = container.appendChild(row)
            return container

        case .automatic:
            break // fall through to <select> below
        }

        let select = document.createElement("select")
        select.style = "padding: 4px 8px; font-size: 14px;"
        if disabled { select.disabled = .boolean(true) }
        for (i, option) in options.enumerated() {
            let opt = document.createElement("option")
            opt.value = .string("\(i)")
            opt.textContent = .string(option)
            if i == selected {
                opt.selected = .boolean(true)
            }
            _ = select.appendChild(opt)
        }

        if let callback = onChanged {
            let handler = webMakeClosure { _ in
                if let idxStr = select.value.string, let idx = Int(idxStr) {
                    callback(idx)
                }
                return .undefined
            }
            _ = select.addEventListener("change", handler)
        }

        _ = container.appendChild(select)
        return container
    }
}

extension DatePicker: WebRenderable {
    public func webCreateElement() -> JSValue {
        let disabled = webIsDisabled()
        let container = document.createElement("div")
        container.style = .string("display: flex; align-items: center; gap: 8px; opacity: \(disabled ? 0.4 : 1.0);")

        if !title.isEmpty {
            let labelEl = document.createElement("label")
            labelEl.textContent = .string(title)
            _ = container.appendChild(webLimitedText(labelEl))
        }

        let input = document.createElement("input")
        input.type = "date"
        if disabled { input.disabled = .boolean(true) }

        // Set initial value from binding or default to today
        if let sel = selection {
            let dc = sel.wrappedValue
            input.value = .string(String(format: "%04d-%02d-%02d", dc.year, dc.month, dc.day))
        }

        let sel = selection
        let cb = onChange
        let handler = webMakeClosure { _ in
            guard let str = input.value.string else { return .undefined }
            let parts = str.split(separator: "-")
            guard parts.count == 3,
                  let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]) else {
                return .undefined
            }
            let dc = DateComponents(year: y, month: m, day: d)
            sel?.wrappedValue = dc
            cb?(dc)
            return .undefined
        }
        _ = input.addEventListener("change", handler)

        _ = container.appendChild(input)
        return container
    }
}

// MARK: - Phase B modifiers

/// CSS that places an overlay over its content: across it on the axes the
/// overlay expands on (`fills`), else at its own size by `alignment`. The
/// margins align an expanding overlay that has a maximum size.
func webOverlayCSS(_ alignment: Alignment, fills: Axis) -> String {
    let placement = webZStackPlacement(alignment)
    var css = "position: absolute;"
    func place(_ position: String, fills: Bool, start: String, end: String) -> String {
        if fills {
            css += " \(start): 0; \(end): 0;"
            if position != "start" { css += " margin-\(start): auto;" }
            if position != "end" { css += " margin-\(end): auto;" }
            return "0"
        }
        switch position {
        case "start": css += " \(start): 0;"
        case "end": css += " \(end): 0;"
        default:
            css += " \(start): 50%;"
            return "-50%"
        }
        return "0"
    }
    let x = place(placement.justify, fills: fills.contains(.horizontal), start: "left", end: "right")
    let y = place(placement.align, fills: fills.contains(.vertical), start: "top", end: "bottom")
    if x != "0" || y != "0" { css += " transform: translate(\(x), \(y));" }
    return css
}

extension OverlayView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let wrapper = document.createElement("div")
        wrapper.style = "position: relative; display: inline-block;"

        let base = withViewPathComponent(.child(0)) { webRenderView(content) }
        _ = wrapper.appendChild(base)
        // The overlay takes its content's size, so it expands with it.
        webAdoptFlexRoot(wrapper, child: base)

        let overlayEl = withViewPathComponent(.child(1)) { webRenderView(overlay) }
        let overlayWrapper = document.createElement("div")
        overlayWrapper.style = .string(webOverlayCSS(
            alignment, fills: webFlexAxes(fromAttribute: overlayEl.getAttribute(webFlexAttribute).string)))
        _ = overlayWrapper.appendChild(overlayEl)
        webAdoptFlexRoot(overlayWrapper, child: overlayEl)
        _ = wrapper.appendChild(overlayWrapper)

        return wrapper
    }
}

extension IgnoresSafeAreaView: WebRendersChildrenUntracked, WebRenderable, WebDescribable {
    public func webCreateElement() -> JSValue {
        // Batch 1: passthrough until the Web backend grows a real safe-area model.
        webRenderView(content)
    }

    public func webDescribeNode() -> WebDescriptorNode {
        WebDescriptorNode(
            kind: .composite,
            typeName: "IgnoresSafeAreaView",
            props: .ignoresSafeArea(
                WebIgnoresSafeAreaDescriptor(
                    regionsRawValue: regions.rawValue,
                    edgesRawValue: edges.rawValue
                )
            ),
            children: [webDescribeView(content)]
        )
    }
}

extension SafeAreaInsetView: WebRendersChildrenUntracked, WebRenderable, WebDescribable {
    public func webCreateElement() -> JSValue {
        let container = document.createElement("div")
        container.style = .string(webSafeAreaContainerStyle(edge: edge, spacing: spacing))

        let contentElement = withViewPathComponent(.child(0)) { webRenderView(content) }
        let insetElement = withViewPathComponent(.child(1)) { webRenderView(inset) }
        let contentWrapper = webSafeAreaWrappedContent(contentElement, edge: edge, spacing: spacing)
        let insetWrapper = webSafeAreaWrappedInset(insetElement, edge: edge, alignment: alignment, spacing: spacing)

        switch edge {
        case .top, .leading:
            _ = container.appendChild(insetWrapper)
            _ = container.appendChild(contentWrapper)
        case .bottom, .trailing:
            _ = container.appendChild(contentWrapper)
            _ = container.appendChild(insetWrapper)
        }

        return container
    }

    public func webDescribeNode() -> WebDescriptorNode {
        let contentDescriptor = webDescribeView(content)
        let insetDescriptor = webDescribeView(inset)
        let children: [WebDescriptorNode]
        switch edge {
        case .top, .leading:
            children = [insetDescriptor, contentDescriptor]
        case .bottom, .trailing:
            children = [contentDescriptor, insetDescriptor]
        }

        return WebDescriptorNode(
            kind: .composite,
            typeName: "SafeAreaInsetView",
            props: .safeAreaInset(webSafeAreaInsetDescriptor(edge: edge, alignment: alignment, spacing: spacing)),
            children: children
        )
    }
}

func webSafeAreaContainerStyle(edge: SafeAreaInsetEdge, spacing: Int) -> String {
    let normalizedSpacing = max(spacing, 0)
    switch edge {
    case .top, .bottom:
        return "display: flex; flex-direction: column; gap: \(normalizedSpacing)px; align-items: stretch;"
    case .leading, .trailing:
        return "display: flex; flex-direction: row; gap: \(normalizedSpacing)px; align-items: stretch;"
    }
}

private func webSafeAreaWrappedContent(_ child: JSValue, edge: SafeAreaInsetEdge, spacing: Int) -> JSValue {
    let wrapper = document.createElement("div")
    wrapper.style = .string(webSafeAreaContentWrapperStyle(edge: edge, spacing: spacing))
    _ = wrapper.appendChild(child)
    return wrapper
}

private func webSafeAreaWrappedInset(
    _ child: JSValue,
    edge: SafeAreaInsetEdge,
    alignment: SafeAreaInsetAlignment,
    spacing: Int
) -> JSValue {
    let wrapper = document.createElement("div")
    wrapper.style = .string(webSafeAreaInsetWrapperStyle(edge: edge, alignment: alignment, spacing: spacing))
    _ = wrapper.appendChild(child)
    return wrapper
}

func webSafeAreaContentWrapperStyle(edge: SafeAreaInsetEdge, spacing: Int) -> String {
    var styles: [String]
    switch edge {
    case .top, .bottom:
        styles = [
            "display: flex",
            "width: 100%",
            "justify-content: flex-start",
            "align-items: flex-start",
        ]
    case .leading, .trailing:
        styles = [
            "display: flex",
            "height: 100%",
            "justify-content: flex-start",
            "align-items: flex-start",
        ]
    }

    if spacing < 0 {
        switch edge {
        case .top:
            styles.append("margin-top: \(spacing)px")
        case .leading:
            styles.append("margin-left: \(spacing)px")
        case .bottom, .trailing:
            break
        }
    }

    return styles.joined(separator: "; ") + ";"
}

func webSafeAreaInsetWrapperStyle(
    edge: SafeAreaInsetEdge,
    alignment: SafeAreaInsetAlignment,
    spacing: Int
) -> String {
    var styles: [String]
    switch edge {
    case .top, .bottom:
        styles = [
            "display: flex",
            "width: 100%",
            "justify-content: \(webSafeAreaHorizontalAlignment(alignment))",
        ]
    case .leading, .trailing:
        styles = [
            "display: flex",
            "height: 100%",
            "align-items: \(webSafeAreaVerticalAlignment(alignment))",
        ]
    }

    if spacing < 0 {
        switch edge {
        case .bottom:
            styles.append("margin-top: \(spacing)px")
        case .trailing:
            styles.append("margin-left: \(spacing)px")
        case .top, .leading:
            break
        }
    }

    return styles.joined(separator: "; ") + ";"
}

private func webSafeAreaHorizontalAlignment(_ alignment: SafeAreaInsetAlignment) -> String {
    let horizontalAlignment: HorizontalAlignment
    switch alignment {
    case .horizontal(let value):
        horizontalAlignment = value
    case .vertical:
        horizontalAlignment = .center
    }

    switch horizontalAlignment {
    case .leading:
        return "flex-start"
    case .center:
        return "center"
    case .trailing:
        return "flex-end"
    }
}

private func webSafeAreaVerticalAlignment(_ alignment: SafeAreaInsetAlignment) -> String {
    let verticalAlignment: VerticalAlignment
    switch alignment {
    case .horizontal:
        verticalAlignment = .center
    case .vertical(let value):
        verticalAlignment = value
    }

    switch verticalAlignment {
    case .top:
        return "flex-start"
    case .center:
        return "center"
    case .bottom:
        return "flex-end"
    }
}

private func webSafeAreaInsetDescriptor(
    edge: SafeAreaInsetEdge,
    alignment: SafeAreaInsetAlignment,
    spacing: Int
) -> WebSafeAreaInsetDescriptor {
    switch edge {
    case .top:
        return WebSafeAreaInsetDescriptor(
            edge: .top,
            horizontalAlignment: webSafeAreaHorizontalAlignmentDescriptor(alignment),
            verticalAlignment: nil,
            spacing: spacing
        )
    case .bottom:
        return WebSafeAreaInsetDescriptor(
            edge: .bottom,
            horizontalAlignment: webSafeAreaHorizontalAlignmentDescriptor(alignment),
            verticalAlignment: nil,
            spacing: spacing
        )
    case .leading:
        return WebSafeAreaInsetDescriptor(
            edge: .leading,
            horizontalAlignment: nil,
            verticalAlignment: webSafeAreaVerticalAlignmentDescriptor(alignment),
            spacing: spacing
        )
    case .trailing:
        return WebSafeAreaInsetDescriptor(
            edge: .trailing,
            horizontalAlignment: nil,
            verticalAlignment: webSafeAreaVerticalAlignmentDescriptor(alignment),
            spacing: spacing
        )
    }
}

private func webSafeAreaHorizontalAlignmentDescriptor(
    _ alignment: SafeAreaInsetAlignment
) -> WebHorizontalAlignmentDescriptor {
    switch alignment {
    case .horizontal(let value):
        return webHorizontalAlignmentDescriptor(value)
    case .vertical:
        return .center
    }
}

private func webSafeAreaVerticalAlignmentDescriptor(
    _ alignment: SafeAreaInsetAlignment
) -> WebVerticalAlignmentDescriptor {
    switch alignment {
    case .horizontal:
        return .center
    case .vertical(let value):
        return webVerticalAlignmentDescriptor(value)
    }
}

// MARK: - Safe Area Padding

/// Synthetic safe-area padding default for Batch A (no native measurement).
private let webSafeAreaPaddingSyntheticDefault = 16

extension SafeAreaPaddingView: WebRendersChildrenUntracked, WebRenderable, WebDescribable {
    public func webCreateElement() -> JSValue {
        let child = webRenderView(content)
        let amount = max(length ?? webSafeAreaPaddingSyntheticDefault, 0)

        let top = edges.contains(.top) ? amount : 0
        let bottom = edges.contains(.bottom) ? amount : 0
        let leading = edges.contains(.leading) ? amount : 0
        let trailing = edges.contains(.trailing) ? amount : 0

        let wrapper = document.createElement("div")
        wrapper.style = .string("padding: \(top)px \(trailing)px \(bottom)px \(leading)px;")
        _ = wrapper.appendChild(child)
        return wrapper
    }

    public func webDescribeNode() -> WebDescriptorNode {
        let amount = max(length ?? webSafeAreaPaddingSyntheticDefault, 0)
        let top = edges.contains(.top) ? amount : 0
        let bottom = edges.contains(.bottom) ? amount : 0
        let leading = edges.contains(.leading) ? amount : 0
        let trailing = edges.contains(.trailing) ? amount : 0

        return WebDescriptorNode(
            kind: .composite,
            typeName: "SafeAreaPaddingView",
            props: .safeAreaPadding(
                WebSafeAreaPaddingDescriptor(
                    top: top, bottom: bottom, leading: leading, trailing: trailing
                )
            ),
            children: [webDescribeView(content)]
        )
    }
}

extension OnAppearView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let child = webRenderView(content)
        // Inside a host's pass, fire only when this view's identity is new
        // (#173), on the frame after the pass's DOM is in place.
        if let lifecycle = WebViewHost.currentBuilding?.lifecycle,
           lifecycle.appearance.registerAppear(webBindingRenderEnvironment(action),
                                               for: lifecycle.recorder.record(Self.self)) {
            return child
        }
        // Outside a pass (content built by an event handler, such as a page
        // pushed on a stack rendered outside a host's pass): fire on
        // render, as before.
        action()
        return child
    }
}

extension OnDisappearView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let child = webRenderView(content)
        // Inside a host's pass, fire when this view's identity goes away
        // (#173), on the frame after the pass that dropped it. Outside a
        // pass nothing tracks it, so it doesn't fire there.
        if let lifecycle = WebViewHost.currentBuilding?.lifecycle {
            lifecycle.appearance.registerDisappear(webBindingRenderEnvironment(action),
                                                   for: lifecycle.recorder.record(Self.self))
        }
        return child
    }
}

extension SearchableView: WebRendersChildrenUntracked, WebRenderable, WebDescribable {
    public func webCreateElement() -> JSValue {
        let container = document.createElement("div")
        container.style = "display: flex; flex-direction: column; gap: 8px;"

        // Determine if search is dismissed early so tokens/suggestions also hide
        let searchDismissed = webTrackOwnReads { isPresented.map { !$0.wrappedValue } ?? false }

        // Render tokens as pills above the search input
        if !tokens.isEmpty && !searchDismissed {
            let tokenBar = document.createElement("div")
            tokenBar.style = "display: flex; flex-wrap: wrap; gap: 4px;"
            for token in tokens {
                let pill = document.createElement("span")
                pill.textContent = .string(token.label)
                pill.style = "display: inline-block; padding: 2px 8px; background: #555; color: white; border-radius: 12px; font-size: 12px;"
                _ = tokenBar.appendChild(pill)
            }
            _ = container.appendChild(tokenBar)
        }

        let input = document.createElement("input")
        input.type = "search"
        input.placeholder = .string(prompt)
        input.value = .string(webTrackOwnReads { text.wrappedValue })
        input.style = "padding: 6px 8px; font-size: 14px; width: 100%; box-sizing: border-box;"
        webInstallIMECompositionGuard(on: input)

        // Honor isPresented: hide search field when dismissed
        if searchDismissed {
            input.style = "display: none;"
        }

        let binding = text
        let presentedBinding = isPresented
        let handler = webMakeClosure { _ in
            let newValue = input.value.string ?? ""
            if newValue != binding.wrappedValue {
                binding.wrappedValue = newValue
            }
            // When text changes and isPresented binding exists, ensure it's true
            if let presented = presentedBinding, !presented.wrappedValue {
                presented.wrappedValue = true
            }
            return .undefined
        }
        _ = input.addEventListener("input", handler)

        _ = container.appendChild(input)

        // Render scope controls below the search input (hidden when dismissed)
        if !scopes.isEmpty && !searchDismissed {
            let scopeBar = document.createElement("div")
            scopeBar.style = "display: flex; gap: 0; border: 1px solid #555; border-radius: 4px; overflow: hidden;"
            let currentID = webTrackOwnReads { selectedScopeID }
            for scope in scopes {
                let btn = document.createElement("button")
                btn.textContent = .string(scope.label)
                let isSelected = scope.id == currentID
                let bgColor = isSelected ? "#0a84ff" : "#333"
                btn.style = .string("flex: 1; padding: 6px 8px; border: none; cursor: pointer; font-size: 13px; background: \(bgColor); color: white;")

                let scopeID = scope.id
                let view = self
                let clickHandler = webMakeClosure { _ in
                    view.selectScope(id: scopeID)
                    return .undefined
                }
                btn.onclick = .object(clickHandler)
                _ = scopeBar.appendChild(btn)
            }
            _ = container.appendChild(scopeBar)
        }

        // Render suggestions below the search input (hidden when search is dismissed)
        if !suggestions.isEmpty && !searchDismissed {
            let suggestionsDiv = document.createElement("div")
            suggestionsDiv.style = "display: flex; flex-direction: column; border: 1px solid #444; border-radius: 4px; overflow: hidden;"
            for suggestion in suggestions {
                let row = document.createElement("div")
                row.textContent = .string(suggestion.label)
                row.style = "padding: 6px 8px; cursor: pointer; font-size: 14px; border-bottom: 1px solid #333;"

                let completionText = suggestion.completion ?? suggestion.label
                let textBinding = text
                let clickHandler = webMakeClosure { _ in
                    textBinding.wrappedValue = completionText
                    input.value = .string(completionText)
                    return .undefined
                }
                row.onclick = .object(clickHandler)
                _ = suggestionsDiv.appendChild(row)
            }
            _ = container.appendChild(suggestionsDiv)
        }

        let contentEl = webRenderView(content)
        _ = container.appendChild(contentEl)

        return container
    }

    public func webDescribeNode() -> WebDescriptorNode {
        WebDescriptorNode(
            kind: .composite,
            typeName: "SearchableView",
            props: .searchable(
                WebSearchableDescriptor(
                    prompt: prompt,
                    placement: webSearchFieldPlacementString(placement),
                    isPresented: isPresented?.wrappedValue,
                    tokens: tokens.map { WebSearchTokenDescriptor(id: $0.id, label: $0.label) },
                    tokenMode: tokenMode.map { $0 == .editableTokens ? "editableTokens" : "tokens" },
                    suggestions: suggestions.map {
                        WebSearchSuggestionDescriptor(id: $0.id, label: $0.label, completion: $0.completion)
                    },
                    scopes: scopes.map { WebSearchScopeDescriptor(id: $0.id, label: $0.label) },
                    selectedScopeID: selectedScopeID
                )
            ),
            children: [webDescribeView(content)]
        )
    }
}

private func webSearchFieldPlacementString(_ placement: SearchFieldPlacement) -> String {
    switch placement {
    case .automatic: return "automatic"
    case .toolbar: return "toolbar"
    case .sidebar: return "sidebar"
    case .navigationBarDrawer(let displayMode):
        switch displayMode {
        case .automatic: return "navigationBarDrawer"
        case .always: return "navigationBarDrawerAlways"
        }
    }
}

/// Closes the sheet around a `dismissalConfirmationDialog`, for its buttons.
/// In the environment, which a view in the sheet keeps when it updates alone.
private struct WebSheetDismissKey: EnvironmentKey { static var defaultValue: (() -> Void)? { nil } }

private extension EnvironmentValues {
    var webSheetDismiss: (() -> Void)? {
        get { self[WebSheetDismissKey.self] }
        set { self[WebSheetDismissKey.self] = newValue }
    }
}

extension ConfirmationDialogView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let child = webRenderView(content)
        let isQuestion = participatesInDismissalInterception
        let ask = { [isPresented] in isPresented.wrappedValue = true }

        if webTrackOwnReads({ isPresented.wrappedValue }) {
            let visibleTitle = titleVisibility == .hidden ? "" : title

            // If this is a sheet's dismissal question, wrap non-cancel
            // buttons to also dismiss the parent sheet after their action.
            let effectiveButtons: [AlertButton]
            if isQuestion, let sheetDismiss = getCurrentEnvironment().webSheetDismiss {
                effectiveButtons = buttons.map { button in
                    if button.role == .cancel {
                        return button
                    }
                    let originalAction = button.action
                    return AlertButton(button.label, role: button.role) {
                        originalAction()
                        sheetDismiss()
                    }
                }
            } else {
                effectiveButtons = buttons
            }

            let overlay = webCreateModalOverlay(
                title: visibleTitle,
                close: { [isPresented] in isPresented.wrappedValue = false },
                message: message.isEmpty ? nil : message,
                buttons: DialogButtons(effectiveButtons, isConfirmationDialog: true)
            )
            let wrapper = document.createElement("div")
            _ = wrapper.appendChild(child)
            _ = wrapper.appendChild(overlay)
            if isQuestion { webMarkDismissalQuestion(wrapper, ask: ask) }
            return wrapper
        }

        if isQuestion { webMarkDismissalQuestion(child, ask: ask) }
        return child
    }
}

// MARK: - Modal overlay helper

/// Shared modal overlay used by ConfirmationDialog, .sheet(), and .alert().
/// `close` runs for a sheet's close button and Escape, and after a dialog's
/// button.
private func webCreateModalOverlay(
    title: String,
    close: @escaping () -> Void,
    message: String? = nil,
    buttons dialogButtons: DialogButtons? = nil,
    sheetContent: JSValue? = nil
) -> JSValue {
    func press(_ button: AlertButton) {
        button.action()
        close()
    }
    // Escape does what the Close button or the cancel button does. A dialog
    // with no cancel button waits for one of its buttons.
    let onEscape: (() -> Void)?
    if sheetContent != nil {
        onEscape = close
    } else {
        onEscape = dialogButtons.flatMap { dialog in dialog.cancelIndex.map { cancel in { press(dialog.buttons[cancel]) } } }
    }
    let overlay = webMakeModal(
        css: "background: rgba(0,0,0,0.4); display: flex; align-items: center; justify-content: center;",
        onEscape: onEscape)
    if let dialogButtons, let index = dialogButtons.defaultIndex {
        // Return, unless a button has the focus. Not while it's held down
        // from opening the dialog.
        _ = overlay.addEventListener("keydown", webMakeClosure { args in
            let event = args[0]
            guard event.key.string == "Enter", event.repeat.boolean != true, event.target == overlay else {
                return .undefined
            }
            _ = event.preventDefault()
            press(dialogButtons.buttons[index])
            return .undefined
        })
    }

    let dialog = document.createElement("div")
    dialog.style = .string("background: #2a2a2a; border-radius: 8px; padding: 20px; min-width: 280px; max-width: 480px; color: white; \(webTextColorProperty): initial;")

    if !title.isEmpty {
        let titleEl = document.createElement("h3")
        titleEl.textContent = .string(title)
        titleEl.style = "margin: 0 0 12px 0; font-size: 16px;"
        _ = dialog.appendChild(titleEl)
    }

    if let msg = message, !msg.isEmpty {
        let msgEl = document.createElement("p")
        msgEl.textContent = .string(msg)
        msgEl.style = "margin: 0 0 12px 0; font-size: 14px; color: #aaa;"
        _ = dialog.appendChild(msgEl)
    }

    if let content = sheetContent {
        _ = dialog.appendChild(content)
        let closeBtn = document.createElement("button")
        closeBtn.textContent = "Close"
        _ = closeBtn.setAttribute(webModalCloseAttribute, "")
        closeBtn.style = "display: block; width: 100%; padding: 8px; margin-top: 12px; cursor: pointer; border: none; border-radius: 4px; font-size: 14px; background: #555; color: white;"
        let handler = webMakeClosure { _ in
            close()
            return .undefined
        }
        closeBtn.onclick = .object(handler)
        _ = dialog.appendChild(closeBtn)
    }

    for button in dialogButtons?.buttons ?? [] {
        let btn = document.createElement("button")
        btn.textContent = .string(button.label)
        var btnStyle = "display: block; width: 100%; padding: 8px; margin-top: 4px; cursor: pointer; border: none; border-radius: 4px; font-size: 14px;"
        switch button.role {
        case .destructive: btnStyle += " background: #d33; color: white;"
        case .cancel: btnStyle += " background: #555; color: white;"
        default: btnStyle += " background: #0a84ff; color: white;"
        }
        btn.style = .string(btnStyle)

        btn.onclick = .object(webMakeClosure { _ in
            press(button)
            return .undefined
        })
        _ = dialog.appendChild(btn)
    }

    _ = overlay.appendChild(dialog)
    return overlay
}

// MARK: - Phase C views

extension TabView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let container = document.createElement("div")
        container.style = "display: flex; flex-direction: column; height: 100%;"

        // Tab bar
        let tabBar = document.createElement("div")
        tabBar.style = "display: flex; gap: 0; border-bottom: 1px solid #444;"

        // Content panels — pre-render all, show active only
        let contentArea = document.createElement("div")
        contentArea.style = "flex: 1; overflow: auto; display: flex; flex-direction: column;"

        // The picked tab survives the host's rebuilds (#223): kept in the
        // host's RestorableStateStore under the TabView's identity, written
        // through on a tab click. A TabView with a new identity (an `.id`
        // change, another branch) starts at `initialTab`.
        let lifecycle = WebViewHost.currentBuilding?.lifecycle
        let identity = lifecycle?.recorder.record(Self.self)
        let store = lifecycle?.restorable
        let activeIndex = webShownTabIndex(
            kept: store?.value(Int.self, for: identity),
            initialTab: initialTab, count: tabs.count)
        var panels: [JSValue] = []

        // The content area scrolls the visible tab. Each tab keeps its own
        // offset, across the host's rebuilds and across tab switches, under
        // a marker identity at the tab's path.
        var visibleTab = activeIndex
        var tabScrollIdentities: [ViewIdentity?] = []
        if let lifecycle {
            tabScrollIdentities = tabs.indices.map { i in
                withViewPathComponent(.child(i)) { lifecycle.recorder.record(WebTabScroll.self) }
            }
            webKeepScrollOffset(contentArea, in: lifecycle.restorable) {
                tabScrollIdentities.indices.contains(visibleTab) ? tabScrollIdentities[visibleTab] : nil
            }
        }

        for (i, tab) in tabs.enumerated() {
            // Tab button
            let btn = document.createElement("button")
            btn.textContent = .string(tab.title)
            let isActive = i == activeIndex
            btn.style = .string("padding: 8px 16px; cursor: pointer; border: none; border-bottom: 2px solid \(isActive ? "#0a84ff" : "transparent"); background: \(isActive ? "#2a2a2a" : "#1a1a1a"); color: \(isActive ? "white" : "#888"); font-size: 14px;")
            btn.dataset.index = .string("\(i)")

            // Panel
            let panel = document.createElement("div")
            panel.style = .string(webTabPanelCSS(active: isActive))
            // Each tab at its own path, so tabs of one type are distinct
            // views with their own state (RFC #37).
            let rendered = withViewPathComponent(.child(i)) { webRenderAnyView(tab.wrapped) }
            _ = webAdoptFlexChild(rendered, mainAxis: .vertical)
            _ = panel.appendChild(rendered)
            panels.append(panel)
            _ = contentArea.appendChild(panel)

            let tabBarRef = tabBar
            let handler = webMakeClosure { _ in
                // Hide all panels, show this one
                for (j, p) in panels.enumerated() {
                    p.style = .string(webTabPanelCSS(active: j == i))
                    // Update tab button styles
                    if let tabBtn = tabBarRef.children[j].object {
                        tabBtn.style = .string("padding: 8px 16px; cursor: pointer; border: none; border-bottom: 2px solid \(j == i ? "#0a84ff" : "transparent"); background: \(j == i ? "#2a2a2a" : "#1a1a1a"); color: \(j == i ? "white" : "#888"); font-size: 14px;")
                    }
                }
                webShowModals()
                // Show the tab at its own offset (the top if it has none).
                visibleTab = i
                store?.set(i, for: identity)
                if let store, tabScrollIdentities.indices.contains(i) {
                    let offset = store.value(WebScrollOffset.self, for: tabScrollIdentities[i])
                    contentArea.scrollLeft = .number(offset?.x ?? 0)
                    contentArea.scrollTop = .number(offset?.y ?? 0)
                }
                return .undefined
            }
            btn.onclick = .object(handler)

            _ = tabBar.appendChild(btn)
        }

        _ = container.appendChild(tabBar)
        _ = container.appendChild(contentArea)
        // Fills its window or stack, as in SwiftUI.
        webSetFlexAxes(container, [.horizontal, .vertical])
        return container
    }
}

/// The tab a TabView shows when it's built: the one picked before a
/// rebuild if it's still in range, else `initialTab` if in range, else the
/// first.
func webShownTabIndex(kept: Int?, initialTab: Int?, count: Int) -> Int {
    if let kept, (0..<count).contains(kept) { return kept }
    if let initialTab, (0..<count).contains(initialTab) { return initialTab }
    return 0
}

/// Marks a TabView tab's scroll offset in the host's RestorableStateStore,
/// at the tab's path (beside the tab's own content, of another type).
enum WebTabScroll {}

// A NavigationStack's page, a TabView's tab and a NavigationSplitView's
// detail are laid out as a window lays out its view (webRootContainerCSS):
// centered on each axis where the view doesn't expand. An expanding view
// still fills, through webAdoptFlexChild.

/// The area below a NavigationStack's bar.
let webNavigationContentCSS = "flex: 1; " + webRootContainerCSS

/// A TabView's panel; it fills the area below the tab bar.
func webTabPanelCSS(active: Bool) -> String {
    active ? "flex: 1 0 auto; " + webRootContainerCSS : "display: none;"
}

/// A NavigationSplitView's detail column.
let webSplitDetailCSS = "flex: 1; overflow: auto; " + webRootContainerCSS

extension Grid: WebRendersChildrenUntracked, WebRenderable {
    /// The grid container's style. Both modes size each column by its widest
    /// cell: an explicit-row grid has as many columns as its widest row, an
    /// auto-wrap grid the `columns` it was given.
    func webStyle(rows: [WebGridChild]) -> String {
        let count = useExplicitRows ? webGridColumnCount(cells: rows.map(\.cells)) : columns
        return webGridStyle(columns: count, hSpacing: hSpacing, vSpacing: vSpacing)
    }

    public func webCreateElement() -> JSValue {
        let div = document.createElement("div")

        if useExplicitRows {
            // Once: this evaluates the bodies of the custom views in it.
            let children = webGridRows(of: content)
            div.style = .string(webStyle(rows: children))

            // Render each row's children as grid cells. Each row and cell
            // at its element's path, so its state follows it when others
            // are inserted, removed or reordered (RFC #37).
            for (rowPath, child, cells) in children {
                withViewPath(rowPath) {
                    guard let cells else {
                        // Not a GridRow (a Divider, an HStack): one cell
                        // spanning every column, as in SwiftUI (#261).
                        let cell = webRenderAnyView(child)
                        cell.style.object?.gridColumn = .string(webGridFullWidthColumn)
                        _ = div.appendChild(cell)
                        return
                    }
                    for (cellPath, rc) in cells {
                        let cell = withViewPath(cellPath) { webRenderAnyView(rc) }
                        if let span = rc as? GridCellSpanProvider, span.gridColumnSpan > 1 {
                            let wrapper = document.createElement("div")
                            wrapper.style = .string("grid-column: span \(span.gridColumnSpan);")
                            _ = wrapper.appendChild(cell)
                            _ = div.appendChild(wrapper)
                        } else {
                            _ = div.appendChild(cell)
                        }
                    }
                }
            }
        } else {
            // Auto-wrap mode (SwiftOpenUI's `Grid(columns:)`): each column as
            // wide as its widest cell, as core's computeGridLayout sizes it.
            div.style = .string(webStyle(rows: []))
            for (path, cell) in webGridCells(of: content) {
                _ = div.appendChild(withViewPath(path) { webRenderAnyView(cell) })
            }
        }

        return div
    }
}

/// A child of an explicit-row Grid. `cells`: a GridRow's; nil for another view.
typealias WebGridChild = (path: ViewPath, view: any View, cells: [(path: ViewPath, view: any View)]?)

/// An explicit-row Grid's rows, each with its path: list content's views,
/// else the content itself (a single GridRow is one row).
func webGridRows(of content: any View) -> [WebGridChild] {
    let rows = webLayoutElements(of: content, keepingRows: true) ?? [(ViewPath([.child(0)]), content)]
    return rows.map { row in
        let cells = withViewPath(row.path) {
            webTrackOwnReads { gridRowCells(of: row.view, bodies: webBody) }
        }
        return (row.path, row.view, cells)
    }
}

/// An auto-wrap Grid's cells, each with its path.
func webGridCells(of content: any View) -> [(path: ViewPath, view: any View)] {
    webLayoutElements(of: content) ?? [(ViewPath([.child(0)]), content)]
}

/// The `grid-column` of a Grid child that isn't a GridRow: every column.
let webGridFullWidthColumn = "1 / -1"

/// The number of columns of an explicit-row Grid: its widest GridRow,
/// counting a spanning cell's span. A child that isn't a GridRow spans the
/// columns there are and doesn't add any. At least 1.
func webGridColumnCount(cells rows: [[(path: ViewPath, view: any View)]?]) -> Int {
    var maxCols = 1
    for cells in rows {
        guard let cells else { continue }
        let cols = cells.reduce(0) { count, cell in
            count + ((cell.view as? GridCellSpanProvider)?.gridColumnSpan ?? 1)
        }
        maxCols = max(maxCols, cols)
    }
    return maxCols
}

/// The style of a Grid, explicit-row or auto-wrap, as SwiftUI and core's
/// computeGridLayout lay one out (#250): each column as wide as its widest
/// cell (`auto` tracks, which a spanning cell widens only when it doesn't
/// fit, sharing the extra across its columns), packed at the start rather
/// than stretched to fill, and each cell centered in its column and row.
func webGridStyle(columns: Int, hSpacing: Int, vSpacing: Int) -> String {
    "display: grid; grid-template-columns: repeat(\(columns), auto); justify-content: start; "
        + "justify-items: center; align-items: center; gap: \(vSpacing)px \(hSpacing)px;"
}

extension GridRow: WebRendersChildrenUntracked, WebRenderable, WebMultiChildRenderable {
    public func webCreateElement() -> JSValue {
        // GridRow is typically consumed by Grid; standalone renders as a div
        let div = document.createElement("div")
        div.style = "display: contents;"
        webRenderChildren(content) { child in
            _ = div.appendChild(child)
        }

        return div
    }

    public func webForEachChild(_ body: (JSValue) -> Void) {
        BackendWeb.webRenderChildren(content, body)
    }
}

extension GridCellSpanView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let child = webRenderView(content)
        let wrapper = document.createElement("div")
        wrapper.style = .string("grid-column: span \(gridColumnSpan);")
        _ = wrapper.appendChild(child)
        return wrapper
    }
}

/// The path of each lazy stack or grid item below its container, as an
/// eager container would give it (the rule GTK4's gtkLazyRowPaths uses):
/// the item's id when it is `Identifiable`, the item itself when it is
/// `Hashable` (as `ForEach(data, id: \.self)`), else its index.
func webLazyItemPaths<Data>(_ items: [Data]) -> [ViewPath] {
    items.enumerated().map { index, item in
        func id<T: Identifiable>(_ value: T) -> AnyHashable { AnyHashable(value.id) }
        if let identifiable = item as? any Identifiable {
            return ViewPath([.element(id(identifiable))])
        }
        if let hashable = item as? AnyHashable {
            return ViewPath([.element(hashable)])
        }
        return ViewPath([.child(index)])
    }
}

/// Render a lazy container's items, each at its own path (#192). Web's lazy
/// stacks and grids build every item in the parent's pass, so a row keeps
/// its identity, and its state, across the parent's rebuilds. A row that is
/// several views is split first, like any container's child.
func webRenderLazyItems<Data, Content: View>(
    _ items: [Data], _ contentBuilder: (Data) -> Content, _ body: (JSValue) -> Void
) {
    if let rows = items as? [LazyStackRow] {
        for row in webTrackOwnReads({ lazyStackRows(rows, bodies: webBody) }) {
            let element = withViewPath(ViewPath([.element(row.id)])) { webRenderView(webTrackOwnReads { row.view() }) }
            webMarkScrollTarget(element, ViewPath([.element(row.scrollID)]))
            body(element)
        }
        return
    }
    for (item, path) in zip(items, webTrackOwnReads { webLazyItemPaths(items) }) {
        let element = withViewPath(path) { webRenderView(webTrackOwnReads { contentBuilder(item) }) }
        webMarkScrollTarget(element, path)
        body(element)
    }
}

// A lazy stack lays out as a VStack / HStack (#296), except that, as in
// SwiftUI, it takes the whole width (LazyVStack) or height (LazyHStack)
// offered, so `alignment` places narrower rows within it.

extension LazyVStack: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        webMakeStack(mainAxis: .vertical, spacing: resolveStackSpacing(spacing),
                     alignItems: webCSSAlignItems(alignment), alsoExpands: .horizontal) {
            webRenderLazyItems(items, contentBuilder, $0)
        }
    }
}

extension LazyHStack: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        webMakeStack(mainAxis: .horizontal, spacing: resolveStackSpacing(spacing),
                     alignItems: webCSSAlignItems(alignment), alsoExpands: .vertical) {
            webRenderLazyItems(items, contentBuilder, $0)
        }
    }
}

// LazyVGrid / LazyHGrid: WebLazyGrid.swift

extension Menu: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let container = document.createElement("div")
        container.style = "position: relative; display: inline-block;"

        // View-shaped trigger: render the `label` view into the button.
        let btn = document.createElement("button")
        btn.style = "padding: 6px 12px; cursor: pointer; font-size: 14px;"
        _ = btn.appendChild(withViewPathComponent(.child(0)) { webRenderView(label) })

        let dropdown = document.createElement("div")
        dropdown.style = "display: none; position: absolute; top: 100%; left: 0; min-width: 160px; background: #2a2a2a; border: 1px solid #444; border-radius: 4px; z-index: 9999; padding: 4px 0;"

        // View-shaped items: the `content` views (Buttons) render natively
        // with their own onclick actions.
        _ = dropdown.appendChild(withViewPathComponent(.child(1)) { webRenderView(content) })

        let toggleHandler = webMakeClosure { _ in
            let current = dropdown.style.object?.display.string ?? "none"
            dropdown.style.object?.display = .string(current == "none" ? "block" : "none")
            _ = dropdown.toggleAttribute(webOpenMenuAttribute, current == "none")
            return .undefined
        }
        btn.onclick = .object(toggleHandler)

        // Close on outside click
        let dropdownRef = dropdown
        let dismissHandler = webMakeClosure { args in
            guard let event = args.first?.object else { return .undefined }
            let target = event.target
            // Check if click is outside the container
            if container.contains(target).boolean != true {
                dropdownRef.style.object?.display = .string("none")
                _ = dropdownRef.removeAttribute(webOpenMenuAttribute)
            }
            return .undefined
        }
        _ = JSObject.global.document.addEventListener("click", dismissHandler)

        _ = container.appendChild(btn)
        _ = container.appendChild(dropdown)
        return container
    }
}

private func webRenderMenuElements(_ elements: [MenuElement], into container: JSValue) {
    for element in elements {
        switch element {
        case .item(let label, let action):
            let item = document.createElement("button")
            item.textContent = .string(label)
            item.style = "display: block; width: 100%; padding: 6px 16px; border: none; background: none; color: white; text-align: left; cursor: pointer; font-size: 13px;"
            let handler = webMakeClosure { _ in
                action()
                return .undefined
            }
            item.onclick = .object(handler)
            _ = container.appendChild(item)

        case .divider:
            let hr = document.createElement("hr")
            hr.style = "margin: 4px 0; border: none; border-top: 1px solid #444;"
            _ = container.appendChild(hr)

        case .submenu(let label, let children):
            let sub = document.createElement("div")
            sub.style = "position: relative;"
            let subBtn = document.createElement("button")
            subBtn.textContent = .string("\(label) ▸")
            subBtn.style = "display: block; width: 100%; padding: 6px 16px; border: none; background: none; color: white; text-align: left; cursor: pointer; font-size: 13px;"

            let subMenu = document.createElement("div")
            subMenu.style = "display: none; position: absolute; left: 100%; top: 0; min-width: 140px; background: #2a2a2a; border: 1px solid #444; border-radius: 4px; padding: 4px 0;"
            webRenderMenuElements(children, into: subMenu)

            let subHandler = webMakeClosure { _ in
                let current = subMenu.style.object?.display.string ?? "none"
                subMenu.style.object?.display = .string(current == "none" ? "block" : "none")
                return .undefined
            }
            subBtn.onclick = .object(subHandler)

            _ = sub.appendChild(subBtn)
            _ = sub.appendChild(subMenu)
            _ = container.appendChild(sub)
        }
    }
}

extension NavigationSplitView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let container = document.createElement("div")
        container.style = "display: flex; flex-direction: row; height: 100%;"

        // Sidebar
        let sidebarEl = document.createElement("div")
        sidebarEl.style = .string("width: \(sidebarWidth)px; min-width: \(sidebarWidth)px; border-right: 1px solid #444; overflow: auto;")

        // Extract column width from sidebar if present
        if let provider = sidebar as? NavigationSplitViewColumnWidthProvider,
           let ideal = provider.columnIdealWidth {
            let minW = provider.columnMinWidth ?? ideal
            let maxW = provider.columnMaxWidth ?? ideal
            sidebarEl.style = .string("width: \(Int(ideal))px; min-width: \(Int(minW))px; max-width: \(Int(maxW))px; border-right: 1px solid #444; overflow: auto;")
        }

        let sidebarContent = withViewPathComponent(.child(0)) { webRenderView(sidebar) }
        _ = sidebarEl.appendChild(sidebarContent)
        _ = container.appendChild(sidebarEl)

        // Content column (three-column mode)
        if hasContentColumn {
            let contentEl = document.createElement("div")
            contentEl.style = "width: 250px; min-width: 200px; border-right: 1px solid #444; overflow: auto;"
            let contentRendered = withViewPathComponent(.child(1)) { webRenderView(content) }
            _ = contentEl.appendChild(contentRendered)
            _ = container.appendChild(contentEl)
        }

        // Detail
        let detailEl = document.createElement("div")
        detailEl.style = .string(webSplitDetailCSS)
        let detailContent = withViewPathComponent(.child(2)) { webRenderView(detail) }
        _ = webAdoptFlexChild(detailContent, mainAxis: .vertical)
        _ = detailEl.appendChild(detailContent)
        _ = container.appendChild(detailEl)

        // Fills its window or stack, as in SwiftUI.
        webSetFlexAxes(container, [.horizontal, .vertical])
        return container
    }
}

// MARK: - Phase C modifiers

/// A sheet's modal, with `content` rendered in it. Its close button, Escape
/// and the content's `dismiss()` ask the content's
/// `dismissalConfirmationDialog` first, if it has one by then.
private func webMakeSheet(_ content: any View, close: @escaping () -> Void) -> JSValue {
    final class Modal { var element: JSValue = .undefined }
    let modal = Modal()
    let askOrClose = {
        if !webAskBeforeDismissing(modal.element) { close() }
    }
    let previousEnv = getCurrentEnvironment()
    var env = previousEnv
    env.dismiss = DismissAction { askOrClose() }
    env.webSheetDismiss = close
    env.webInListRow = false
    setCurrentEnvironment(env)
    let contentEl = withViewPathComponent(.child(1)) { webRenderAnyView(content) }
    setCurrentEnvironment(previousEnv)
    modal.element = webCreateModalOverlay(title: "", close: askOrClose, sheetContent: contentEl)
    return modal.element
}

extension SheetModifierView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let child = withViewPathComponent(.child(0)) { webRenderView(content) }
        let host = WebViewHost.currentRebuilding
        let sheetKey = host?.sheetKey(for: Self.self)

        if webTrackOwnReads({ isPresented.wrappedValue }) {
            // Register this sheet as active for transition detection
            if let sheetKey { host?.currentSheetState[sheetKey] = onDismiss }

            let binding = isPresented
            let overlay = webMakeSheet(sheetContent) { binding.wrappedValue = false }
            let wrapper = document.createElement("div")
            _ = wrapper.appendChild(child)
            _ = wrapper.appendChild(overlay)
            return wrapper
        }

        // Not presenting — host post-render check handles onDismiss transition
        return child
    }
}

extension ItemSheetModifierView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let child = withViewPathComponent(.child(0)) { webRenderView(content) }
        let host = WebViewHost.currentRebuilding
        let sheetKey = host?.sheetKey(for: Self.self)

        if let currentItem = webTrackOwnReads({ item.wrappedValue }) {
            // Register this item sheet as active for transition detection
            if let sheetKey { host?.currentSheetState[sheetKey] = onDismiss }

            let sheetContentView = webTrackOwnReads { sheetContent(currentItem) }
            let binding = item
            let overlay = webMakeSheet(sheetContentView) { binding.wrappedValue = nil }
            let wrapper = document.createElement("div")
            _ = wrapper.appendChild(child)
            _ = wrapper.appendChild(overlay)
            return wrapper
        }

        // Not presenting — host post-render check handles onDismiss transition
        return child
    }
}

extension AlertModifierView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let child = webRenderView(content)

        if webTrackOwnReads({ isPresented.wrappedValue }) {
            let overlay = webCreateModalOverlay(
                title: title,
                close: { [isPresented] in isPresented.wrappedValue = false },
                message: message,
                buttons: DialogButtons(buttons, isConfirmationDialog: false)
            )
            let wrapper = document.createElement("div")
            _ = wrapper.appendChild(child)
            _ = wrapper.appendChild(overlay)
            return wrapper
        }

        return child
    }
}

// MARK: - Phase D (partial)

/// Default toolbar area style — used to reset after hidden state.
private let webToolbarAreaDefaultStyle = "display: flex; align-items: center; gap: 4px;"

/// Apply pending toolbar configuration (visibility + removal) to the toolbar area.
private func webApplyToolbarConfig(_ ctx: WebNavigationContext) {
    guard let config = ctx.pendingToolbarConfig else { return }

    // Apply visibility
    switch config.visibility {
    case .hidden:
        ctx.toolbarArea.style = "display: none;"
    case .visible, .automatic, nil:
        ctx.toolbarArea.style = .string(webToolbarAreaDefaultStyle)
    }

    // Apply removal by filtering already-rendered children.
    // We re-collect items from the toolbar area's parent ToolbarView if available,
    // but since items are already in the DOM, we use a simpler approach:
    // clear and re-render with the config's removed placements excluded.
    // This is handled at injection time in ToolbarView, so no extra work here.
}

extension ToolbarView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let child = withViewPathComponent(.child(0)) { webRenderView(content) }

        // Inject toolbar items into the current NavigationStack header.
        // Use the merged config from core (covers both modifier orders).
        if let ctx = _webCurrentNavContext {
            ctx.toolbarArea.style = .string(webToolbarAreaDefaultStyle)
            ctx.toolbarArea.innerHTML = ""

            // Filter out removed placements from the merged config
            let config = toolbarConfiguration
            let removedSet = Set(config.removedPlacements)
            for (index, item) in toolbarItems.enumerated() where !removedSet.contains(item.placement) {
                let rendered = withViewPathComponent(.child(index + 1)) { webRenderAnyView(item.wrapped) }
                _ = ctx.toolbarArea.appendChild(rendered)
            }

            // Apply visibility from the merged config
            switch config.visibility {
            case .hidden:
                ctx.toolbarArea.style = "display: none;"
            case .visible, .automatic, nil:
                break // already set to default above
            }

            // Also consume any pending config from ToolbarConfigurationView
            ctx.pendingToolbarConfig = nil
        }

        return child
    }
}

extension ToolbarConfigurationView: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        if let ctx = _webCurrentNavContext {
            // Store config in nav context so ToolbarView can read it
            // regardless of modifier order
            ctx.pendingToolbarConfig = toolbarConfiguration
        }

        let child = webRenderView(content)

        // After rendering content (which may contain ToolbarView),
        // apply config in case ToolbarView already rendered items
        // or in case there is no ToolbarView at all.
        if let ctx = _webCurrentNavContext {
            webApplyToolbarConfig(ctx)
            // Clear consumed config so it doesn't leak to later screens
            ctx.pendingToolbarConfig = nil
        }

        return child
    }
}

// MARK: - Canvas

/// Wraps a JS CanvasRenderingContext2D for use as DrawingContext.cr
private class WebCanvasContext {
    let jsContext: JSValue
    init(_ ctx: JSValue) { self.jsContext = ctx }
}

/// Retained Web canvas contexts (prevent deallocation during draw).
private var _webCanvasContexts: [WebCanvasContext] = []

extension DrawingContext {
    /// Access the underlying JS Canvas 2D context.
    fileprivate var jsCtx: JSValue {
        Unmanaged<WebCanvasContext>.fromOpaque(UnsafeMutableRawPointer(cr)).takeUnretainedValue().jsContext
    }

    // MARK: - Color
    public func setColor(r: Double, g: Double, b: Double) {
        jsCtx.strokeStyle = .string("rgb(\(Int(r * 255)), \(Int(g * 255)), \(Int(b * 255)))")
        jsCtx.fillStyle = .string("rgb(\(Int(r * 255)), \(Int(g * 255)), \(Int(b * 255)))")
    }
    public func setColor(r: Double, g: Double, b: Double, a: Double) {
        jsCtx.strokeStyle = .string("rgba(\(Int(r * 255)), \(Int(g * 255)), \(Int(b * 255)), \(a))")
        jsCtx.fillStyle = .string("rgba(\(Int(r * 255)), \(Int(g * 255)), \(Int(b * 255)), \(a))")
    }

    // MARK: - Line style
    public func setLineWidth(_ width: Double) {
        jsCtx.lineWidth = .number(width)
    }
    public func setLineCap(_ cap: LineCap) {
        let v: String
        switch cap {
        case .butt: v = "butt"
        case .round: v = "round"
        case .square: v = "square"
        }
        jsCtx.lineCap = .string(v)
    }
    public func setLineJoin(_ join: LineJoin) {
        let v: String
        switch join {
        case .miter: v = "miter"
        case .round: v = "round"
        case .bevel: v = "bevel"
        }
        jsCtx.lineJoin = .string(v)
    }

    // MARK: - Path operations
    public func moveTo(x: Double, y: Double) {
        _ = jsCtx.object!.moveTo!(x, y)
    }
    public func lineTo(x: Double, y: Double) {
        _ = jsCtx.object!.lineTo!(x, y)
    }
    public func rectangle(x: Double, y: Double, width: Double, height: Double) {
        _ = jsCtx.object!.rect!(x, y, width, height)
    }
    public func arc(centerX: Double, centerY: Double, radius: Double,
                    startAngle: Double = 0, endAngle: Double = .pi * 2) {
        _ = jsCtx.object!.arc!(centerX, centerY, radius, startAngle, endAngle)
    }

    // MARK: - Drawing
    // stroke() and fill() consume the path, as cairo_stroke/cairo_fill do on
    // GTK and the Win32 context does; Canvas2D keeps it, so without the
    // beginPath the next stroke() or fill() would draw these shapes again.
    public func stroke() {
        let c = jsCtx.object!
        _ = c.stroke!()
        _ = c.beginPath!()
    }
    public func fill() {
        let c = jsCtx.object!
        _ = c.fill!()
        _ = c.beginPath!()
    }
    public func paint() {
        let c = jsCtx.object!
        let w = c.canvas.object!.width.number ?? 0
        let h = c.canvas.object!.height.number ?? 0
        _ = c.fillRect!(0, 0, w, h)
    }

    // MARK: - State
    public func save() { _ = jsCtx.object!.save!() }
    public func restore() { _ = jsCtx.object!.restore!() }
    public func scale(x: Double, y: Double) { _ = jsCtx.object!.scale!(x, y) }

    // MARK: - Path drawing (unified Canvas API, matches GTK4/Win32)

    /// Stroke a Path with the given shading and style.
    public func stroke(_ path: Path, with shading: Shading, style: StrokeStyle = StrokeStyle()) {
        let (r, g, b, a) = shading.colorComponents
        setColor(r: r, g: g, b: b, a: a)
        setLineWidth(Double(style.lineWidth))
        setLineCap(style.lineCap)
        setLineJoin(style.lineJoin)
        let c = jsCtx.object!
        _ = c.setLineDash!(style.dash.map { Double($0) })
        c.lineDashOffset = .number(Double(style.dashPhase))
        applyPathOps(webCanvasPathOps(path))
        _ = c.stroke!()
        // Consume the path, like the low-level stroke(), so a later fill()
        // or stroke() doesn't draw this Path again.
        _ = c.beginPath!()
        // Reset the dash so a later low-level stroke() is solid.
        _ = c.setLineDash!([Double]())
        c.lineDashOffset = .number(0)
    }

    /// Fill a Path with the given shading.
    public func fill(_ path: Path, with shading: Shading) {
        let (r, g, b, a) = shading.colorComponents
        setColor(r: r, g: g, b: b, a: a)
        applyPathOps(webCanvasPathOps(path))
        let c = jsCtx.object!
        _ = c.fill!()
        // Consume the path, like the low-level fill().
        _ = c.beginPath!()
    }

    /// Start a new Canvas2D path and replay `ops` on it.
    private func applyPathOps(_ ops: [WebCanvasPathOp]) {
        let c = jsCtx.object!
        _ = c.beginPath!()
        for op in ops {
            switch op {
            case .moveTo(let x, let y):
                _ = c.moveTo!(x, y)
            case .lineTo(let x, let y):
                _ = c.lineTo!(x, y)
            case .bezierCurveTo(let c1x, let c1y, let c2x, let c2y, let x, let y):
                _ = c.bezierCurveTo!(c1x, c1y, c2x, c2y, x, y)
            case .arc(let cx, let cy, let r, let start, let end, let anticlockwise):
                _ = c.arc!(cx, cy, r, start, end, anticlockwise)
            case .ellipse(let cx, let cy, let rx, let ry):
                _ = c.ellipse!(cx, cy, rx, ry, 0, 0, 2 * Double.pi)
            case .closePath:
                _ = c.closePath!()
            }
        }
    }
}

/// One Canvas2D path call. `webCanvasPathOps` maps a Path to these, so the
/// mapping can be tested without a DOM.
enum WebCanvasPathOp: Equatable {
    case moveTo(Double, Double)
    case lineTo(Double, Double)
    case bezierCurveTo(Double, Double, Double, Double, Double, Double)
    case arc(Double, Double, Double, Double, Double, anticlockwise: Bool)
    case ellipse(Double, Double, Double, Double)
    case closePath
}

/// Map Path elements to Canvas2D path calls.
///
/// - `arc`: SwiftUI's `clockwise: true` sweeps toward decreasing angles (GTK
///   uses `cairo_arc_negative`, Win32 a negative sweep). Canvas2D's
///   `anticlockwise: true` does the same, so `anticlockwise = clockwise`.
/// - `ellipse`: a full ellipse, preceded by a `moveTo` to its rightmost point
///   so it doesn't join the previous point with a line.
func webCanvasPathOps(_ path: Path) -> [WebCanvasPathOp] {
    var ops: [WebCanvasPathOp] = []
    for element in path.elements {
        switch element {
        case .moveTo(let p):
            ops.append(.moveTo(Double(p.x), Double(p.y)))
        case .lineTo(let p):
            ops.append(.lineTo(Double(p.x), Double(p.y)))
        case .curve(let end, let c1, let c2):
            ops.append(.bezierCurveTo(Double(c1.x), Double(c1.y), Double(c2.x), Double(c2.y),
                                      Double(end.x), Double(end.y)))
        case .arc(let center, let radius, let start, let end, let clockwise):
            ops.append(.arc(Double(center.x), Double(center.y), Double(radius),
                            Double(start), Double(end), anticlockwise: clockwise))
        case .ellipse(let center, let rx, let ry):
            guard rx > 0 && ry > 0 else { continue }
            ops.append(.moveTo(Double(center.x + rx), Double(center.y)))
            ops.append(.ellipse(Double(center.x), Double(center.y), Double(rx), Double(ry)))
        case .closeSubpath:
            ops.append(.closePath)
        }
    }
    return ops
}

extension Canvas: WebRenderable {
    public func webCreateElement() -> JSValue {
        if usesLayoutSize { return webCreateLayoutSizedElement() }
        let canvas = document.createElement("canvas")
        let w = width > 0 ? width : 300
        let h = height > 0 ? height : 150
        canvas.width = .number(Double(w))
        canvas.height = .number(Double(h))
        canvas.style = .string("width: \(w)px; height: \(h)px;")

        // Get 2D context and wrap for DrawingContext
        let jsCtx = canvas.object!.getContext!("2d")
        let webCtx = WebCanvasContext(jsCtx)
        _webCanvasContexts.append(webCtx)

        let ptr = Unmanaged.passRetained(webCtx).toOpaque()
        let drawCtx = DrawingContext(cr: OpaquePointer(ptr))

        // Call the draw handler
        _ = jsCtx.object!.beginPath!()
        drawHandler(drawCtx, w, h)

        return canvas
    }

    /// `Canvas { context, size in ... }` takes the space offered, as in
    /// SwiftUI (or its .frame's size), and draws at that size: the <canvas>
    /// fills a wrapper, and its bitmap is resized and redrawn whenever the
    /// wrapper's size changes. (Canvas(width:height:) keeps its fixed size.)
    private func webCreateLayoutSizedElement() -> JSValue {
        let wrapper = document.createElement("div")
        wrapper.style = .string(webLayoutSizedCanvasWrapperCSS)
        let canvas = document.createElement("canvas")
        canvas.style = .string(webLayoutSizedCanvasCSS)
        canvas.width = 0
        canvas.height = 0
        _ = wrapper.appendChild(canvas)

        let jsCtx = canvas.object!.getContext!("2d")
        let webCtx = WebCanvasContext(jsCtx)
        _webCanvasContexts.append(webCtx)
        let drawCtx = DrawingContext(cr: OpaquePointer(Unmanaged.passRetained(webCtx).toOpaque()))
        let draw = drawHandler

        var lastSize = (width: -1, height: -1)
        let observerCallback = webMakeClosure { entries in
            guard let observed = webObservedContentSize(entries) else { return .undefined }
            let size = (width: Int(observed.width.rounded()), height: Int(observed.height.rounded()))
            guard size != lastSize else { return .undefined }
            lastSize = size
            // Setting the bitmap size clears it.
            canvas.width = .number(Double(size.width))
            canvas.height = .number(Double(size.height))
            guard size.width > 0, size.height > 0 else { return .undefined }
            _ = jsCtx.object!.beginPath!()
            draw(drawCtx, size.width, size.height)
            return .undefined
        }
        let observer = JSObject.global.ResizeObserver.function!.new(observerCallback)
        _ = observer.observe!(wrapper)

        webSetFlexAxes(wrapper, webCanvasFlexAxes(usesLayoutSize: true))
        return wrapper
    }
}

/// `Canvas { context, size in }` takes the space offered on both axes, as
/// in SwiftUI; `Canvas(width:height:)` has a fixed size, like a .frame.
func webCanvasFlexAxes(usesLayoutSize: Bool) -> Axis {
    usesLayoutSize ? [.horizontal, .vertical] : []
}

/// The wrapper has no size of its own; the layout gives it one.
let webLayoutSizedCanvasWrapperCSS = "position: relative; overflow: hidden;"
/// The <canvas> covers its wrapper without its bitmap size feeding back
/// into the layout.
let webLayoutSizedCanvasCSS = "position: absolute; left: 0; top: 0; width: 100%; height: 100%; display: block;"

// MARK: - GeometryReader

/// The content size a ResizeObserver callback reports for its first entry.
/// The callback's first argument is the array of entries.
func webObservedContentSize(_ args: [JSValue]) -> (width: Double, height: Double)? {
    guard let rect = args.first?.object?[0].object?.contentRect.object else { return nil }
    return (rect.width.number ?? 0, rect.height.number ?? 0)
}

/// A GeometryReader takes the space offered on both axes, as in SwiftUI.
let webGeometryReaderFlexAxes: Axis = [.horizontal, .vertical]

/// A GeometryReader's size never depends on its content, as in SwiftUI: it
/// fills what it's offered, and is 10 points where a container asks for its
/// own size (a ScrollView, `.fixedSize()`). Sized by its content, it would be
/// measured, rebuilt and resized again without end.
let webGeometryReaderCSS = "flex: 1; position: relative; contain: size; contain-intrinsic-size: 10px;"

extension GeometryReader: WebRendersChildrenUntracked, WebRenderable {
    public func webCreateElement() -> JSValue {
        let wrapper = document.createElement("div")
        wrapper.style = .string(webGeometryReaderCSS)

        // The content has a host of its own: built now at the size known so
        // far (zero at first), and rebuilt when the ResizeObserver reports
        // another one.
        let builder = content
        let host = webMakeGeometryHost(for: self) { size in
            webRenderView(webTrackOwnReads { builder(GeometryProxy(size: size)) })
        }
        // It's offered the reader's size, from its top leading corner.
        _ = host.container.style.setProperty("position", "absolute")
        _ = host.container.style.setProperty("inset", "0")
        _ = wrapper.appendChild(host.container)

        let observerCallback = webMakeClosure { [weak host] entries in
            guard let host, !host.isReleased, let size = webObservedContentSize(entries),
                  size.width != host.lifecycle.geometrySize?.width
                    || size.height != host.lifecycle.geometrySize?.height else { return .undefined }
            host.lifecycle.measured(GeometrySize(width: size.width, height: size.height))
            host.rebuildNow()
            return .undefined
        }

        let observer = JSObject.global.ResizeObserver.function!.new(observerCallback)
        _ = observer.observe!(wrapper)

        webSetFlexAxes(wrapper, webGeometryReaderFlexAxes)
        return wrapper
    }
}
