import JavaScriptKit
import SwiftOpenUI

// SwiftUI's default stack spacing between kinds of views
// (`defaultStackSpacing`): text-like neighbors in a VStack touch, every
// other pair is 8. A VStack with default spacing keeps its CSS gap and
// cancels it with a negative margin where its two neighbors' edges give 0,
// as `webCancelGapsAroundSpacers` does next to a Spacer. The edges are read
// from the DOM, so a child host that rebuilds in place
// (`webRefreshDefaultSpacing`) updates the gaps around it.

/// What a node is, for the default spacing. The same rule as Win32's
/// `win32VerticalSpacingEdge`.
enum WebSpacingRole: String {
    /// A Text, or an `Image(systemName:)`, which SwiftUI spaces as text.
    case text
    /// A wrapper that keeps its content's edge: `.frame`, `.background`,
    /// `.border`, `.foregroundColor`, the font and weight modifiers, a
    /// view host's container.
    case content
    case vStack = "v"
    case hStack = "h"
    case spacer
    /// Everything else, `.padding` included.
    case other
}

/// A node of a tree the default spacing is read from: the DOM, or (in
/// tests) a view tree.
protocol WebSpacingNode {
    var spacingRole: WebSpacingRole { get }
    var spacingChildren: [Self] { get }
}

/// What `node` shows at its top (`top`) or bottom edge.
func webVerticalSpacingEdge<N: WebSpacingNode>(_ node: N, top: Bool, depth: Int = 0) -> StackSpacingEdge {
    guard depth < 32 else { return .other }
    switch node.spacingRole {
    case .text:
        return .text
    case .content:
        // A `.background(view)` holds the background beside the content;
        // the content decides.
        return node.spacingChildren.contains {
            webVerticalSpacingEdge($0, top: top, depth: depth + 1) == .text
        } ? .text : .other
    case .vStack:
        let children = node.spacingChildren
        guard let edge = top ? children.first : children.last,
              edge.spacingRole != .spacer else { return .other }
        return webVerticalSpacingEdge(edge, top: top, depth: depth + 1)
    case .hStack:
        // A row's top or bottom is text when everything in it is.
        let items = node.spacingChildren.filter { $0.spacingRole != .spacer }
        guard !items.isEmpty else { return .other }
        return items.allSatisfy { webVerticalSpacingEdge($0, top: top, depth: depth + 1) == .text }
            ? .text : .other
    case .spacer, .other:
        return .other
    }
}

/// The default gap after each child of a VStack but the last; nil next to
/// a Spacer, whose gaps `webCancelGapsAroundSpacers` removes.
func webDefaultVStackGaps<N: WebSpacingNode>(_ children: [N]) -> [Int?] {
    zip(children, children.dropFirst()).map { first, second in
        guard first.spacingRole != .spacer, second.spacingRole != .spacer else { return nil }
        return defaultStackSpacing(between: webVerticalSpacingEdge(first, top: false),
                                   and: webVerticalSpacingEdge(second, top: true),
                                   axis: .vertical)
    }
}

/// Whether a stack along `mainAxis` with declared `spacing` sets each gap
/// from its neighbors: a VStack with default spacing (`spacing < 0`). An
/// explicit spacing, and any HStack, keeps the one gap.
func webUsesPerPairSpacing(mainAxis: Axis, spacing: Int) -> Bool {
    mainAxis == .vertical && spacing < 0
}

/// The gap after each child of a stack but the last; nil next to a Spacer
/// in a default-spacing VStack.
func webStackGaps<N: WebSpacingNode>(mainAxis: Axis, spacing: Int, children: [N]) -> [Int?] {
    guard webUsesPerPairSpacing(mainAxis: mainAxis, spacing: spacing) else {
        return Array(repeating: resolveStackSpacing(spacing), count: max(children.count - 1, 0))
    }
    return webDefaultVStackGaps(children)
}

// MARK: - DOM

/// An element's `WebSpacingRole`, when its kind alone doesn't say.
let webSpacingRoleAttribute = "data-spacing-role"

/// Marks a VStack with default spacing; the value is its CSS gap.
let webDefaultSpacingAttribute = "data-default-spacing"

/// Marks a child whose top margin cancels (part of) its stack's gap.
let webSpacingMarginAttribute = "data-spacing-margin"

func webSetSpacingRole(_ element: JSValue, _ role: WebSpacingRole) {
    _ = element.setAttribute(webSpacingRoleAttribute, role.rawValue)
}

struct WebDOMSpacingNode: WebSpacingNode {
    let element: JSValue

    var spacingRole: WebSpacingRole {
        if element.hasAttribute(webSpacerAttribute).boolean == true { return .spacer }
        if let role = element.getAttribute(webSpacingRoleAttribute).string.flatMap(WebSpacingRole.init) {
            return role
        }
        switch webHostedNodeKind(of: element) {
        case .text: return .text
        case .background, .foregroundColor: return .content
        default: return .other
        }
    }

    var spacingChildren: [WebDOMSpacingNode] { webElementChildren(element).map(WebDOMSpacingNode.init) }
}

private func webElementChildren(_ element: JSValue) -> [JSValue] {
    let children: JSValue = element.children
    let count = Int(children.length.number ?? 0)
    return (0..<count).map { children[$0] }
}

/// Mark `stack` as a VStack with default spacing and set its gaps.
func webMarkDefaultSpacingVStack(_ stack: JSValue, gap: Int) {
    _ = stack.setAttribute(webDefaultSpacingAttribute, "\(gap)")
    webApplyDefaultVStackSpacing(stack)
}

/// Set each gap of a default-spacing VStack from its neighbors' edges.
func webApplyDefaultVStackSpacing(_ stack: JSValue) {
    guard let gap = stack.getAttribute(webDefaultSpacingAttribute).string.flatMap({ Int($0) }) else { return }
    let children = webElementChildren(stack)
    for child in children where child.hasAttribute(webSpacingMarginAttribute).boolean == true {
        _ = child.style.removeProperty("margin-top")
        _ = child.removeAttribute(webSpacingMarginAttribute)
    }
    for (index, spacing) in webDefaultVStackGaps(children.map(WebDOMSpacingNode.init)).enumerated() {
        guard let spacing, spacing != gap else { continue }
        let child = children[index + 1]
        _ = child.style.setProperty("margin-top", "\(spacing - gap)px")
        _ = child.setAttribute(webSpacingMarginAttribute, "")
    }
}

/// After `element`'s content changed in place (a view host rebuilt), reset
/// the gaps of each default-spacing VStack around it, as its edges may have
/// changed.
func webRefreshDefaultSpacing(around element: JSValue) {
    // `element` may be off the page, with no parent.
    var node: JSValue = element.parentElement
    while node.object != nil,
          let stack = node.closest("[\(webDefaultSpacingAttribute)]").object {
        webApplyDefaultVStackSpacing(.object(stack))
        node = stack.parentElement
    }
}
