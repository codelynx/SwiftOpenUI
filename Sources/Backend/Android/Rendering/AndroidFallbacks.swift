import SwiftOpenUI

// MARK: - Views without a renderer

/// The node of a view that Android can't draw and that has no body of its
/// own (#534): a modifier's content, without the effect, or else the view's
/// name, so that it's seen to be missing. Asking such a view for its body
/// would end the app.
func androidFallbackNode<V: View>(_ view: V) -> RenderNode {
    let content = Mirror(reflecting: view).children.first { $0.label == "content" }?.value
    if let content = content as? any View { return androidRenderAnyView(content) }
    let name = String(describing: V.self).prefix { $0 != "<" }
    return androidRenderView(Text("[\(name)]"))
}

// MARK: - Containers made of the ones Compose draws

/// Every row is built, and the stack is as wide as its widest row.
extension LazyVStack: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        androidRenderView(VStack(alignment: alignment, spacing: spacing) { androidLazyItems(items, contentBuilder) })
    }
}

extension LazyHStack: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        androidRenderView(HStack(alignment: alignment, spacing: spacing) { androidLazyItems(items, contentBuilder) })
    }
}

/// As many columns as there are items; their sizes and alignments aren't
/// applied.
extension LazyVGrid: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let gap = resolveStackSpacing(spacing)
        return androidRenderView(Grid(columns: androidLineCount(gridItems), spacing: gap) {
            androidLazyItems(items, contentBuilder)
        })
    }
}

/// Filled a column at a time.
extension LazyHGrid: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let rows = androidLineCount(gridItems)
        // A one-column grid: unlike a stack, it gives its cells no positions.
        let node = androidRenderView(Grid(columns: 1) { androidLazyItems(items, contentBuilder) })
        let cells = node.children.flatMap(\.children)
        let line = RenderNode(type: "grid")
        line.id = node.id
        let gap = resolveStackSpacing(spacing)
        line.props["hSpacing"] = "\(gap)"
        line.props["vSpacing"] = "\(gap)"
        line.children = (0..<min(rows, cells.count)).map { row in
            let result = RenderNode(type: "gridrow")
            result.children = stride(from: row, to: cells.count, by: rows).map { cells[$0] }
            return result
        }
        return line
    }
}

/// An adaptive item counts as those that fit a phone 360 dp wide: Swift
/// doesn't know the width.
private func androidLineCount(_ items: [GridItem]) -> Int {
    max(1, items.reduce(0) { count, item in
        if case .adaptive(let minimum, _) = item.size { return count + max(1, Int(360 / max(1, Double(minimum)))) }
        return count + 1
    })
}

private struct AndroidLazyItem {
    let id: AnyHashable
    let view: AnyView
}

/// The items of a lazy container, each at its id, as in an eager one.
private func androidLazyItems<Data, Content: View>(
    _ items: [Data], _ content: (Data) -> Content
) -> ForEach<AndroidLazyItem, AnyHashable, AnyView> {
    func id<T: Identifiable>(_ value: T) -> AnyHashable { AnyHashable(value.id) }
    let rows = items.enumerated().map { index, item in
        let key = (item as? any Identifiable).map { id($0) } ?? (item as? AnyHashable) ?? AnyHashable(index)
        return AndroidLazyItem(id: key, view: AnyView(content(item)))
    }
    return ForEach(rows, id: \.id) { $0.view }
}

/// Its header, content and footer below each other.
extension Section: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        androidRenderView(VStack(alignment: .leading) {
            if let header = _lazySectionHeader { AnyView(androidAny: header) }
            content
            if let footer = _lazySectionFooter { AnyView(androidAny: footer) }
        })
    }
}

private extension AnyView {
    init(androidAny view: any View) {
        func wrap<V: View>(_ view: V) -> AnyView { AnyView(view) }
        self = wrap(view)
    }
}

/// `scrollTo` does nothing yet.
extension ScrollViewReader: AndroidRenderable {
    public func androidCreateNode() -> RenderNode { androidRenderView(content(ScrollViewProxy())) }
}

/// The first candidate: Swift doesn't know the space there is.
extension ViewThatFits: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        guard let first = children.first else { return RenderNode(type: "empty") }
        return withViewPathComponent(.child(0)) { androidRenderView(first) }
    }
}
