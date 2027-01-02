import SwiftOpenUI

// SwiftUI's default stack spacing between kinds of views
// (`defaultStackSpacing`, #414): text-like neighbors in a VStack touch,
// every other pair is 8. A VStack with default spacing reads each gap from
// its neighbors' edges on the render-node tree and hands the gaps to
// Compose in its "gaps" prop (and to the precision layout). The same rule
// as Win32's `win32VerticalSpacingEdge` and Web's `webVerticalSpacingEdge`.

/// What a render node is, for the default spacing.
enum AndroidSpacingRole: Equatable {
    /// A Text.
    case text
    /// A wrapper that keeps its content's edge: `.frame`, `.background`,
    /// `.border`, `.foregroundColor`, `.font`, a text style, `.hidden`.
    case content
    case vStack
    case hStack
    case spacer
    /// Everything else, `.padding` included.
    case other
}

/// Marks a node that keeps its content's edge though its type doesn't say
/// so: `.background(view)` renders as a "zstack" of the background and the
/// content, which a real ZStack must not be taken for.
let androidSpacingContentProp = "spacingContent"

func androidSpacingRole(_ node: RenderNode) -> AndroidSpacingRole {
    if node.props[androidSpacingContentProp] != nil { return .content }
    switch node.type {
    case "text": return .text
    case "frame", "backgroundColor", "border", "foregroundColor", "font", "textStyle", "hidden", "overlay", "shadow": return .content
    case "vstack": return .vStack
    case "hstack": return .hStack
    case "spacer": return .spacer
    default: return .other
    }
}

/// Nodes Compose draws nothing for, which a stack's gaps skip: a modal
/// (shown over the window) and an empty view (`if` false, `EmptyView`).
/// The same set the renderer's `RenderChildren` leaves out.
func androidIsLaidOut(_ node: RenderNode) -> Bool {
    !["sheet", "alert", "empty"].contains(node.type)
}

/// What `node` shows at its top (`top`) or bottom edge.
func androidVerticalSpacingEdge(_ node: RenderNode, top: Bool, depth: Int = 0) -> StackSpacingEdge {
    guard depth < 32 else { return .other }
    switch androidSpacingRole(node) {
    case .text:
        return .text
    case .content:
        // A `.background(view)` holds the background beside the content;
        // the content decides.
        // An overlay comes after its content, and doesn't count.
        let children = node.type == "overlay" ? node.children.prefix(1) : node.children[...]
        return children.contains {
            androidVerticalSpacingEdge($0, top: top, depth: depth + 1) == .text
        } ? .text : .other
    case .vStack:
        let children = node.children.filter(androidIsLaidOut)
        guard let edge = top ? children.first : children.last,
              androidSpacingRole(edge) != .spacer else { return .other }
        return androidVerticalSpacingEdge(edge, top: top, depth: depth + 1)
    case .hStack:
        // A row's top or bottom is text when everything in it is.
        let items = node.children.filter { androidIsLaidOut($0) && androidSpacingRole($0) != .spacer }
        guard !items.isEmpty else { return .other }
        return items.allSatisfy { androidVerticalSpacingEdge($0, top: top, depth: depth + 1) == .text }
            ? .text : .other
    case .spacer, .other:
        return .other
    }
}

/// The default gap after each laid-out child of a VStack but the last
/// (`children` already filtered by `androidIsLaidOut`): from the two
/// neighbors' edges, and none beside a Spacer.
func androidDefaultVStackGaps(_ children: [RenderNode]) -> [Int] {
    zip(children, children.dropFirst()).map { first, second in
        guard androidSpacingRole(first) != .spacer, androidSpacingRole(second) != .spacer else { return 0 }
        return defaultStackSpacing(between: androidVerticalSpacingEdge(first, top: false),
                                   and: androidVerticalSpacingEdge(second, top: true),
                                   axis: .vertical)
    }
}

/// The per-pair gaps of a VStack, or nil when it keeps one gap: an explicit
/// `spacing:` (`spacing >= 0`).
func androidVStackGaps(spacing: Int, children: [RenderNode]) -> [Int]? {
    guard spacing < 0 else { return nil }
    return androidDefaultVStackGaps(children.filter(androidIsLaidOut))
}
