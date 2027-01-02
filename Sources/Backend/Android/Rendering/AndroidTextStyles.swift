import SwiftOpenUI

// MARK: - Bold, italic, weight, underline, strikethrough

/// The content with one text style. Of two that disagree, the inner one
/// wins; a font around or inside them doesn't undo them.
private func androidTextStyleNode<V: View>(_ content: V, _ style: String, _ value: String) -> RenderNode {
    let node = RenderNode(type: "textStyle")
    node.props[style] = value
    let child = androidRenderView(content)
    // Swift's widths are for regular text, so Compose lays out what's inside.
    androidRemoveLayout(child)
    node.children = [child]
    return node
}

extension BoldView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode { androidTextStyleNode(content, "weight", "700") }
}

extension ItalicView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode { androidTextStyleNode(content, "italic", "true") }
}

extension FontWeightView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        androidTextStyleNode(content, "weight", "\(androidFontWeight(weight))")
    }
}

func androidFontWeight(_ weight: FontWeight) -> Int {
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

extension UnderlineView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode { androidTextStyleNode(content, "underline", "\(isActive)") }
}

extension StrikethroughView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode { androidTextStyleNode(content, "strikethrough", "\(isActive)") }
}

// MARK: - Hidden, disabled

/// Compose gives the content its space, but doesn't place it.
extension HiddenView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = RenderNode(type: "hidden")
        node.children = [androidRenderView(content)]
        return node
    }
}

/// `.disabled(false)` doesn't enable what an outer `.disabled(true)` disables.
extension DisabledView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let previous = getCurrentEnvironment()
        defer { setCurrentEnvironment(previous) }
        if isDisabled {
            var environment = previous
            environment.isEnabled = false
            setCurrentEnvironment(environment)
        }
        return androidRenderView(content)
    }
}

/// Mark a control that `.disabled` applies to; Compose then ignores input.
func androidSetEnabled(_ node: RenderNode) {
    if !getCurrentEnvironment().isEnabled { node.props["enabled"] = "false" }
}

/// Of a text with several lines, and of what is typed in a field.
extension MultilineTextAlignmentView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode { androidTextStyleNode(content, "align", "\(alignment)") }
}
