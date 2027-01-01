import SwiftOpenUI

// MARK: - Layout measurement

/// Estimator for child view sizes on Android.
/// Since we don't have direct access to Android's measurement APIs during the
/// Swift render pass, we use standard metrics for primitive views.
private struct AndroidLayoutMeasureContext: LayoutMeasureContext {
    let children: [RenderNode]

    func measure(_ subview: LayoutSubview, proposal: ProposedViewSize) -> LayoutMeasurement {
        let node = children[subview.index]
        var size = ViewSize.zero
        var expandsW = false
        var expandsH = false

        switch node.type {
        case "text":
            // Estimate based on standard system font (17pt)
            let content = node.props["content"] ?? ""
            size = ViewSize(width: Double(content.count) * 9.0, height: 22.0)
        case "button":
            // Precision layout admits only text-label buttons (see
            // androidCanUsePrecisionLayout), so the label is there.
            if let label = node.props["label"] {
                size = androidEstimatedButtonSize(label: label)
            } else {
                // Just a text: a plain or borderless one.
                size = AndroidLayoutMeasureContext(children: node.children)
                    .measure(LayoutSubview(index: 0), proposal: proposal).size
            }
        case "textfield", "securefield":
            size = ViewSize(width: proposal.width ?? 200.0, height: 56.0)
        case "toggle":
            size = ViewSize(width: proposal.width ?? 200.0, height: 48.0)
        case "spacer":
            expandsW = true
            expandsH = true
        case "divider":
            size = ViewSize(width: proposal.width ?? 1.0, height: 1.0)
        case "color":
            expandsW = true
            expandsH = true
        case "filledShape", "strokedShape":
            expandsW = true
            expandsH = true
        case "vstack", "hstack", "zstack", "group", "padding", "frame":
            // Nested containers take the proposed size if available
            size = ViewSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
            expandsW = true
            expandsH = true
        default:
            size = ViewSize(width: 0, height: 0)
        }

        return LayoutMeasurement(
            size: size,
            expandsToFillWidth: expandsW,
            expandsToFillHeight: expandsH
        )
    }
}

/// The estimated width of a Material 3 Button's label (labelLarge, 14 sp),
/// a character: the text rule's 9 dp. Compose measured 6.1–8.8 dp a
/// character ("A+" is the widest), so a label doesn't wrap (#246).
let androidButtonLabelCharacterWidth = 9.0
/// Material 3 Button's horizontal content padding, both sides (24 dp each).
let androidButtonHorizontalPadding = 48.0
/// Material 3 Button's minimum width.
let androidButtonMinWidth = 58.0
/// The height Compose gives a Material 3 Button: its minimum interactive
/// size (48 dp) around the 40 dp visible button.
let androidButtonHeight = 48.0

/// The estimated size of a Material 3 Button with a text label: the label
/// at 9 dp a character (twice that for a wide character), plus the
/// button's padding, at least Material's minimum width; 48 dp high (#246).
func androidEstimatedButtonSize(label: String) -> ViewSize {
    let units = label.reduce(0) { $0 + (androidIsWideCharacter($1) ? 2 : 1) }
    let width = Double(units) * androidButtonLabelCharacterWidth + androidButtonHorizontalPadding
    return ViewSize(width: max(androidButtonMinWidth, width), height: androidButtonHeight)
}

/// Whether `character` takes about two Latin characters' width: CJK,
/// kana, Hangul, fullwidth forms and emoji.
func androidIsWideCharacter(_ character: Character) -> Bool {
    guard let scalar = character.unicodeScalars.first?.value else { return false }
    return (0x1100...0x115F).contains(scalar)      // Hangul Jamo
        || (0x2E80...0xA4CF).contains(scalar)      // CJK, kana, Yi
        || (0xAC00...0xD7A3).contains(scalar)      // Hangul syllables
        || (0xF900...0xFAFF).contains(scalar)      // CJK compatibility
        || (0xFF00...0xFF60).contains(scalar)      // fullwidth forms
        || (0xFFE0...0xFFE6).contains(scalar)
        || (0x1F300...0x1FAFF).contains(scalar)    // emoji
        || (0x20000...0x3FFFD).contains(scalar)    // CJK extensions
}

/// Backend-local state for tracking foreground color during the render pass.
/// Used by bare shapes (no .fill()/.stroke()) to determine their color.
private var _androidCurrentForegroundColor: Color?

func androidGetCurrentForegroundColor() -> Color {
    _androidCurrentForegroundColor ?? Color(red: 0.0, green: 0.0, blue: 0.0, opacity: 1.0)
}

func androidSetCurrentForegroundColor(_ color: Color?) {
    _androidCurrentForegroundColor = color
}

// MARK: - Rendering protocol

/// Protocol that views implement (via extensions) to produce RenderNodes.
public protocol AndroidRenderable {
    func androidCreateNode() -> RenderNode
}

// MARK: - Rendering dispatch

/// Render any SwiftOpenUI View into a RenderNode tree.
/// Each call pushes a structural path context so node IDs are position-stable.
public func androidRenderView<V: View>(_ view: V) -> RenderNode {
    let typeTag = String(describing: V.self).prefix(32)
    let nodeId = androidPushChild(typeTag: String(typeTag))
    defer { androidPopChild() }

    // A modifier over list content (`ForEach { … }.border()`) is its
    // modified elements, as a group node, the way a bare ForEach renders (#5).
    // A custom modifier isn't: its body runs once, with the list in it.
    if view is any _DistributableModifierView, V.Body.self == Never.self, let elements = androidLayoutElements(of: view) {
        let node = RenderNode(type: "group")
        node.id = nodeId
        node.children = androidRenderElements(elements)
        return node
    }

    if let renderable = view as? AndroidRenderable {
        let node = renderable.androidCreateNode()
        if node.id == 0 { node.id = nodeId }
        return node
    }

    // Primitive multi-child views like TupleView have Body = Never.
    // Render them as an explicit group node instead of recursing into body.
    if view is MultiChildView {
        let node = RenderNode(type: "group")
        node.id = nodeId
        node.children = androidRenderOwnChildren(view)
        return node
    }

    // Composite view: restore its @State / @StateObject before recursing
    // into body, so nested stateful views keep their state across rebuilds.
    guard V.Body.self != Never.self else { return androidFallbackNode(view) }
    androidAdoptState(view)
    return androidRenderView(view.body)
}

/// Restore a stateful view's @State / @StateObject from the view it
/// replaces, by identity (RFC #37), then wire its storages to the current
/// host so a change rebuilds it. Adopt first: wiring a restored
/// @StateObject observes the object it took over.
///
/// Outside a host's pass (a view rendered without a host) there is no
/// identity, so nothing is restored: each render starts from the view's
/// initial values.
private func androidAdoptState<V: View>(_ view: V) {
    let storages = stateStorages(of: view)
    guard !storages.isEmpty else { return }
    AndroidViewHost.currentBuilding?.lifecycle.adoptChild(view)
    if let host = androidCurrentHost {
        for storage in storages {
            storage.host = host
        }
    }
}

/// The views a container lays out for `view`: also those in the body of a
/// custom view, stateful or not. The body is evaluated here, as part of the
/// session's one host, so call this once per render.
private func androidLayoutElements(
    of view: any View, keepingRows: Bool = false
) -> [(path: ViewPath, view: any View)]? {
    layoutElements(of: view, keepingRows: keepingRows, bodies: androidBody)
}

/// A custom view's body, its state restored; nil for a view with a renderer.
private func androidBody(of view: any View) -> (any View)? {
    func body<V: View>(_ view: V) -> (any View)? {
        guard !(view is AndroidRenderable) else { return nil }
        androidAdoptState(view)
        return view.body
    }
    return body(view)
}

/// Render a container's content as its children, each at its path (so its
/// identity survives an `if` above it showing or hiding, #173). List content
/// contributes its views, however its lists are nested, a modifier or a style
/// over it its modified ones (#5), a loose GridRow its cells (#261). A real
/// stack is one child, laid out by itself (#311, #399).
public func androidRenderChildren<V: View>(_ view: V) -> [RenderNode] {
    guard let elements = androidLayoutElements(of: view) else { return [androidRenderView(view)] }
    return androidRenderElements(elements)
}

/// The children of a multi-child view rendered on its own as a group node
/// (a bare builder block, a `Form` without a renderer): its own children,
/// lists among them split, each at its path.
private func androidRenderOwnChildren<V: View>(_ view: V) -> [RenderNode] {
    androidRenderElements(androidLayoutElements(of: view) ?? identifiedChildren(of: view).flatMap { child in
        withViewPath(child.path) { androidLayoutElements(of: child.view) }?
            .map { (child.path + $0.path, $0.view) } ?? [child]
    })
}

private func androidRenderElements(_ elements: [(path: ViewPath, view: any View)]) -> [RenderNode] {
    elements.map { child in
        withViewPath(child.path) { androidRenderAnyView(child.view) }
    }
}

/// Render an existential (any View).
public func androidRenderAnyView(_ view: any View) -> RenderNode {
    func render<V: View>(_ v: V) -> RenderNode { androidRenderView(v) }
    return render(view)
}

// MARK: - Primitive views

extension Text: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = RenderNode(type: "text")
        node.props["content"] = content
        return node
    }
}

extension EmptyView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        RenderNode(type: "empty")
    }
}

extension Spacer: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        RenderNode(type: "spacer")
    }
}

extension SwiftOpenUI.Divider: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        RenderNode(type: "divider")
    }
}

extension SwiftOpenUI.Button: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = RenderNode(type: "button")
        androidSetEnabled(node)
        // node.id is set by androidRenderView dispatch
        // Register action closure — id will be assigned after return
        // We need the id now, so read it from the current path stack
        let nodeId = androidCurrentNodeId()
        androidButtonActions[nodeId] = androidBindingRenderEnvironment(action)
        androidSetStyledLabel(label, of: node)
        return node
    }
}

/// The label of a button or link, in the environment's button style.
private func androidSetStyledLabel<V: View>(_ label: V, of node: RenderNode) {
    let style = getCurrentEnvironment().buttonStyle
    if style != .automatic { node.props["buttonStyle"] = "\(style)" }
    if style == .plain || style == .borderless {
        // Just the label, laid out as outside a button. Compose dims a
        // borderless one's texts; shapes get their color here.
        let color = _androidCurrentForegroundColor
        if style == .borderless, color == nil {
            _androidCurrentForegroundColor = Color(red: 0, green: 0, blue: 0, opacity: getCurrentEnvironment().isEnabled ? 0.5 : 0.25)
        }
        defer { _androidCurrentForegroundColor = color }
        node.children = [androidRenderView(label)]
    } else {
        androidSetLabel(label, of: node)
    }
}

extension ButtonStyleModifier: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let previous = getCurrentEnvironment()
        var environment = previous
        environment.buttonStyle = style
        setCurrentEnvironment(environment)
        defer { setCurrentEnvironment(previous) }
        return androidRenderView(content)
    }
}

/// A button's or link's label: plain text as the `label` prop, any other
/// view as the only child, which Compose measures. Swift's estimate of a
/// stack is for texts in the body font, and too narrow for some.
private func androidSetLabel<V: View>(_ label: V, of node: RenderNode) {
    let labelNode = androidRenderView(label)
    if labelNode.type == "text", let text = labelNode.props["content"] {
        node.props["label"] = text
    } else {
        androidRemoveLayout(labelNode)
        node.children = [labelNode]
    }
}

func androidRemoveLayout(_ node: RenderNode) {
    node.layout = nil
    node.children.forEach(androidRemoveLayout)
}

extension SwiftOpenUI.TextField: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = RenderNode(type: "textfield")
        androidSetEnabled(node)
        node.props["placeholder"] = title
        node.props["text"] = text.wrappedValue
        let nodeId = androidCurrentNodeId()
        androidTextBindings[nodeId] = text
        return node
    }
}

extension SecureField: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = RenderNode(type: "securefield")
        androidSetEnabled(node)
        node.props["placeholder"] = placeholder
        node.props["text"] = text.wrappedValue
        let nodeId = androidCurrentNodeId()
        androidTextBindings[nodeId] = text
        return node
    }
}

extension TextEditor: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = RenderNode(type: "texteditor")
        androidSetEnabled(node)
        node.props["text"] = text.wrappedValue
        let nodeId = androidCurrentNodeId()
        androidTextBindings[nodeId] = text
        return node
    }
}

extension Toggle: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = RenderNode(type: "toggle")
        androidSetEnabled(node)
        node.props["label"] = label
        node.props["isOn"] = isOn.wrappedValue ? "true" : "false"
        let nodeId = androidCurrentNodeId()
        androidToggleBindings[nodeId] = isOn
        return node
    }
}

extension Slider: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = RenderNode(type: "slider")
        androidSetEnabled(node)
        node.props["value"] = "\(value.wrappedValue)"
        node.props["min"] = "\(range.lowerBound)"
        node.props["max"] = "\(range.upperBound)"
        node.props["step"] = "\(step)"
        let nodeId = androidCurrentNodeId()
        androidSliderBindings[nodeId] = value
        return node
    }
}

extension ProgressView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = RenderNode(type: "progressview")
        if let val = value {
            let progress = max(0.0, min(1.0, val / total))
            node.props["progress"] = "\(progress)"
        }
        return node
    }
}

extension SwiftOpenUI.Color: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = RenderNode(type: "color")
        node.props["r"] = "\(red)"
        node.props["g"] = "\(green)"
        node.props["b"] = "\(blue)"
        node.props["a"] = "\(alpha)"
        return node
    }
}

// MARK: - Container views

private func androidCanUsePrecisionLayout(_ children: [RenderNode]) -> Bool {
    // Only use precision layout if all children have reliable intrinsic measurement estimations.
    // If any child is expanding (Spacer, Color) or unknown, fall back to Compose.
    let allowlist: Set<String> = ["text", "button", "divider"]
    for node in children {
        if !allowlist.contains(node.type) {
            return false
        }
        // A button with a non-text label (no "label" prop) can't be
        // estimated, so its stack falls back to Compose too (#246). The text
        // of a plain or borderless one can, like any text.
        if node.type == "button", node.props["label"] == nil,
           !(node.props["buttonStyle"] != nil && node.children.map(\.type) == ["text"]) {
            return false
        }
    }
    return true
}

extension VStack: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = RenderNode(type: "vstack")
        let spacingValue = resolveStackSpacing(spacing)
        node.props["spacing"] = "\(spacingValue)"
        node.props["alignment"] = "\(alignment)"
        node.children = androidRenderChildren(content)

        // Default spacing: a gap per pair of laid-out neighbors (#414).
        let gaps = androidVStackGaps(spacing: spacing, children: node.children)
        if let gaps {
            node.props["gaps"] = gaps.map(String.init).joined(separator: ",")
        }

        // Precision Layout: compute absolute positions for children if safe
        if androidCanUsePrecisionLayout(node.children) {
            applyPrecisionVStackLayout(node: node,
                                       gaps: gaps?.map(Double.init)
                                           ?? Array(repeating: Double(spacingValue), count: max(node.children.count - 1, 0)),
                                       alignment: alignment)
        }

        return node
    }
}

extension HStack: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = RenderNode(type: "hstack")
        let spacingValue = resolveStackSpacing(spacing)
        node.props["spacing"] = "\(spacingValue)"
        node.props["alignment"] = "\(alignment)"
        node.children = androidRenderChildren(content)

        // Precision Layout: compute absolute positions for children if safe
        if androidCanUsePrecisionLayout(node.children) {
            applyPrecisionHStackLayout(node: node, spacing: Double(spacingValue), alignment: alignment)
        }

        return node
    }
}

private func applyPrecisionVStackLayout(node: RenderNode, gaps: [Double], alignment: HorizontalAlignment) {
    let context = AndroidLayoutMeasureContext(children: node.children)
    let sizes = node.children.indices.map {
        context.measure(LayoutSubview(index: $0), proposal: .unspecified).size
    }
    let result = computeVStackLayout(childSizes: sizes, gaps: gaps, alignment: alignment)
    
    // Set container size
    node.layout = ["width": result.containerSize.width, "height": result.containerSize.height]
    
    // Set child absolute offsets
    for (child, placement) in zip(node.children, result.childPlacements) {
        child.layout = [
            "x": placement.origin.x,
            "y": placement.origin.y,
            "width": placement.size.width,
            "height": placement.size.height
        ]
    }
}

private func applyPrecisionHStackLayout(node: RenderNode, spacing: Double, alignment: VerticalAlignment) {
    let context = AndroidLayoutMeasureContext(children: node.children)
    let result = computeHStackLayout(
        subviews: node.children.indices.map(LayoutSubview.init(index:)),
        context: context,
        spacing: spacing,
        alignment: alignment
    )
    
    // Set container size
    node.layout = ["width": result.containerSize.width, "height": result.containerSize.height]
    
    // Set child absolute offsets
    for (child, placement) in zip(node.children, result.childPlacements) {
        child.layout = [
            "x": placement.origin.x,
            "y": placement.origin.y,
            "width": placement.size.width,
            "height": placement.size.height
        ]
    }
}

extension ZStack: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = RenderNode(type: "zstack")
        node.children = androidRenderChildren(content)
        return node
    }
}

extension Group: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = RenderNode(type: "group")
        node.children = androidRenderChildren(content)
        return node
    }
}

extension ForEach: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = RenderNode(type: "group")
        node.children = androidRenderChildren(self)
        return node
    }
}

extension ScrollView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = RenderNode(type: "scrollview")
        if axes == [.horizontal, .vertical] {
            node.props["axis"] = "both"
        } else {
            node.props["axis"] = axes.contains(.horizontal) ? "horizontal" : "vertical"
        }
        node.children = [androidRenderView(content)]
        return node
    }
}

extension List: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = RenderNode(type: "list")
        node.children = androidRenderChildren(content)
        return node
    }
}

// MARK: - Modifier views

extension PaddedView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = RenderNode(type: "padding")
        node.props["top"] = "\(top)"
        node.props["bottom"] = "\(bottom)"
        node.props["leading"] = "\(leading)"
        node.props["trailing"] = "\(trailing)"
        node.children = [androidRenderView(content)]
        return node
    }
}

// MARK: - Grid (#256)

/// A Grid is a "grid" node of "gridrow" nodes, each a row of cells. Compose
/// sizes and places the cells (it knows the width; Swift doesn't): each
/// column as wide as its widest single-column cell, each row as tall as its
/// tallest, as core's computeExplicitGridLayout does.
///
/// - Explicit rows (`Grid { GridRow { … } }`): each GridRow is a row. Any
///   other child is a row of its own, one cell spanning the grid.
/// - Auto-wrap (`Grid(columns:)`): Swift groups the cells into rows of
///   `columns` (fewer when there are fewer cells, as in computeGridLayout),
///   so Compose lays out both modes the same way.
extension Grid: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = RenderNode(type: "grid")
        node.props["hSpacing"] = "\(hSpacing)"
        node.props["vSpacing"] = "\(vSpacing)"
        if useExplicitRows {
            let rows = androidLayoutElements(of: content, keepingRows: true) ?? [(ViewPath(), content)]
            node.children = rows.map { row in
                withViewPath(row.path) { androidRenderGridChild(row.view) }
            }
        } else {
            let cells = androidRenderChildren(content)
            let perRow = max(1, min(columns, cells.count))
            node.children = stride(from: 0, to: cells.count, by: perRow).map { start in
                let row = RenderNode(type: "gridrow")
                row.children = Array(cells[start..<min(start + perRow, cells.count)])
                return row
            }
        }
        return node
    }
}

/// A Grid's child: a GridRow, a modified one too, as a row of cells, each at
/// its own path; any other view as itself.
private func androidRenderGridChild(_ view: any View) -> RenderNode {
    guard let cells = gridRowCells(of: view, bodies: androidBody) else { return androidRenderAnyView(view) }
    let node = RenderNode(type: "gridrow")
    node.id = androidPushChild(typeTag: "GridRow")
    defer { androidPopChild() }
    node.children = androidRenderElements(cells)
    return node
}

/// A row on its own: Compose draws it as a Group, as SwiftUI does. In a
/// container its cells are the container's, and a Grid renders its own rows.
extension GridRow: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = RenderNode(type: "gridrow")
        node.children = androidRenderElements(gridRowCells(of: self, bodies: androidBody) ?? [])
        return node
    }
}

/// `.gridCellColumns(k)`: the content's node, marked with its span.
extension GridCellSpanView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = androidRenderView(content)
        node.props["gridColumns"] = "\(gridColumnSpan)"
        return node
    }
}

/// `.layoutPriority(_:)`: the content's node, marked with its priority. A
/// row lays it out (ComposeRenderHost's RenderSwiftRow): a lower priority
/// shrinks first when the row doesn't fit (#248). The node keeps its type,
/// so a stack of text and buttons keeps the Swift-side layout.
extension LayoutPriorityView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = androidRenderView(content)
        node.props["layoutPriority"] = "\(priority)"
        return node
    }
}

/// `.fixedSize(horizontal:vertical:)`: the content's node, marked with the
/// fixed axes ("h", "v" or "hv"). A row keeps a horizontally fixed child at
/// its ideal width (#248).
extension FixedSizeView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = androidRenderView(content)
        let axes = (horizontal ? "h" : "") + (vertical ? "v" : "")
        if !axes.isEmpty { node.props["fixedSize"] = axes }
        return node
    }
}

extension FrameView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = RenderNode(type: "frame")
        if let w = width { node.props["width"] = "\(w)" }
        if let h = height { node.props["height"] = "\(h)" }
        func setLimit(_ name: String, _ value: Double?) {
            if let value { node.props[name] = value == .infinity ? "infinity" : "\(value)" }
        }
        if width == nil { setLimit("minWidth", minWidth); setLimit("maxWidth", maxWidth) }
        if height == nil { setLimit("minHeight", minHeight); setLimit("maxHeight", maxHeight) }
        if alignment != .center { node.props["alignment"] = "\(alignment)" }
        node.children = [androidRenderView(content)]
        return node
    }
}

extension ForegroundColorView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = RenderNode(type: "foregroundColor")
        node.props["r"] = "\(color.red)"
        node.props["g"] = "\(color.green)"
        node.props["b"] = "\(color.blue)"
        node.props["a"] = "\(color.alpha)"
        
        let prev = _androidCurrentForegroundColor
        androidSetCurrentForegroundColor(color)
        node.children = [androidRenderView(content)]
        androidSetCurrentForegroundColor(prev)
        
        return node
    }
}

extension BackgroundView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        if let color = background as? Color {
            let node = RenderNode(type: "backgroundColor")
            node.props["r"] = "\(color.red)"
            node.props["g"] = "\(color.green)"
            node.props["b"] = "\(color.blue)"
            node.props["a"] = "\(color.alpha)"
            node.children = [androidRenderView(content)]
            return node
        }

        let node = RenderNode(type: "zstack")
        // Spaced by its content's edge, not as a ZStack (#414).
        node.props[androidSpacingContentProp] = "1"
        node.children = [androidRenderView(background), androidRenderView(content)]
        return node
    }
}

extension FontModifiedView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = RenderNode(type: "font")
        // As in SwiftUI, of the text styles only a headline isn't regular.
        var weightValue = font == .headline ? 600 : 400
        switch font {
        case .largeTitle: node.props["size"] = "34"
        case .title:      node.props["size"] = "28"
        case .title2:     node.props["size"] = "22"
        case .title3:     node.props["size"] = "20"
        case .headline:   node.props["size"] = "17"
        case .subheadline: node.props["size"] = "15"
        case .body:       node.props["size"] = "17"
        case .callout:    node.props["size"] = "16"
        case .footnote:   node.props["size"] = "13"
        case .caption:    node.props["size"] = "12"
        case .caption2:   node.props["size"] = "11"
        case .custom(let size, let weight, _):
            node.props["size"] = "\(size)"
            weightValue = androidFontWeight(weight)
        }
        node.props["weight"] = "\(weightValue)"
        node.children = [androidRenderView(content)]
        return node
    }
}

extension BorderView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = RenderNode(type: "border")
        node.props["r"] = "\(color.red)"
        node.props["g"] = "\(color.green)"
        node.props["b"] = "\(color.blue)"
        node.props["width"] = "\(width)"
        node.children = [androidRenderView(content)]
        return node
    }
}

// MARK: - Focus modifier views

extension FocusedView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = androidRenderView(content)

        // Tell Kotlin whether this node should have focus
        node.props["focused"] = focusState.wrappedValue ? "true" : "false"

        // Register handler under the CHILD node's ID — that's what Kotlin
        // sees and sends back via nativeOnFocusChange.
        let storage = focusState.storage
        androidFocusHandlers[node.id] = { hasFocus in
            // Use setValue (not setProgrammatic) — platform-originated,
            // should NOT trigger rebuild to avoid losing focus
            storage.setValue(hasFocus)
        }

        return node
    }
}

extension FocusedEqualsView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = androidRenderView(content)

        // Tell Kotlin whether this node should have focus
        let isFocused = focusState.storage.value == value
        node.props["focused"] = isFocused ? "true" : "false"

        // Register handler under the CHILD node's ID
        let storage = focusState.storage
        let matchValue = value
        androidFocusHandlers[node.id] = { hasFocus in
            if hasFocus {
                storage.setValue(matchValue)
            } else {
                // Only clear if still this value
                if storage.value == matchValue {
                    storage.setValue(nil)
                }
            }
        }

        return node
    }
}

// MARK: - Navigation views

/// Destination registry for Android type-based path navigation.
private class AndroidDestinationRegistry {
    private var factories: [(type: Any.Type, factory: (AnyHashable) -> RenderNode?)] = []

    func register<V: Hashable>(for type: V.Type, factory: @escaping (V) -> RenderNode?) {
        factories.append((type: V.self, factory: { value in
            guard let typed = value.base as? V else { return nil }
            return factory(typed)
        }))
    }

    func resolve(_ value: AnyHashable) -> RenderNode? {
        for entry in factories {
            if let result = entry.factory(value) {
                return result
            }
        }
        return nil
    }
}

/// The page a `NavigationLink` with a destination pushes. The link's
/// identity tells it from another link with the same title.
private struct AndroidLinkPage: Hashable, CustomStringConvertible {
    let link: AnyHashable
    let description: String
    /// The destination when the link was tapped, for a link that's gone since.
    let render: () -> RenderNode

    static func == (a: Self, b: Self) -> Bool { a.link == b.link }
    func hash(into hasher: inout Hasher) { hasher.combine(link) }
}

/// The pages open in a `NavigationStack` without a path, kept by the stack's
/// identity across rebuilds.
private final class AndroidNavigationMemory {
    var path = NavigationPath()
}

/// One `NavigationStack` while it renders, and for its links after that.
private final class AndroidNavigationContext {
    let registry = AndroidDestinationRegistry()
    /// The destinations of the links rendered so far, as they are now.
    var links: [AnyHashable: () -> RenderNode] = [:]
    let path: Binding<NavigationPath>?

    init(path: Binding<NavigationPath>?) { self.path = path }

    func push(_ value: AnyHashable) {
        path?.wrappedValue.elements.append(value)
    }

    func pop(_ count: Int = 1) {
        guard let path, !path.wrappedValue.isEmpty else { return }
        path.wrappedValue.removeLast(count)
    }

    /// The page for a value in the path; nil when nothing resolves it.
    func render(_ value: AnyHashable) -> RenderNode? {
        if let page = value.base as? AndroidLinkPage {
            return (links[page.link] ?? page.render)()
        }
        return registry.resolve(value)
    }
}

/// The stack being rendered.
private var _androidNavContext: AndroidNavigationContext?

extension NavigationStack: AndroidRenderable {
    /// The app's path, or without one the stack's own; nil for a stack
    /// without a path outside a host's pass, which has nowhere to keep one.
    private var androidPath: Binding<NavigationPath>? {
        if let pathBinding { return pathBinding }
        guard let host = AndroidViewHost.currentBuilding,
              let identity = host.lifecycle.recorder.record(Self.self) else { return nil }
        let store = host.lifecycle.restorable
        let memory = store.value(AndroidNavigationMemory.self, for: identity) ?? AndroidNavigationMemory()
        store.set(memory, for: identity)
        return Binding(get: { memory.path }, set: { [weak host] in
            memory.path = $0
            host?.scheduleRebuild()
        })
    }

    public func androidCreateNode() -> RenderNode {
        let context = AndroidNavigationContext(path: androidPath)
        let prevContext = _androidNavContext
        _androidNavContext = context
        let prevEnv = getCurrentEnvironment()
        var env = prevEnv
        env.navigate = NavigateAction(
            push: { context.push($0) },
            pop: { context.pop() },
            popToRoot: { context.pop(context.path?.wrappedValue.count ?? 0) }
        )
        setCurrentEnvironment(env)
        defer {
            setCurrentEnvironment(prevEnv)
            _androidNavContext = prevContext
        }

        let node = RenderNode(type: "navigationStack")

        // Every page renders, in order, though only the last one shows: a
        // page has the destinations of the links on it, and a covered page
        // keeps its state.
        let root = withViewPathComponent(.child(0)) { androidRenderView(content) }
        node.children = [root]
        node.props["title"] = root.props["navigationTitle"] ?? "Home"
        for (index, value) in (context.path?.wrappedValue.elements ?? []).enumerated() {
            guard let page = withViewPathComponent(.child(index + 1), {
                withViewPathComponent(.element(value)) { context.render(value) }
            }) else { break }
            node.children = [page]
            node.props["showBack"] = "true"
            node.props["destTitle"] = page.props["navigationTitle"] ?? "\(value)"
        }

        if node.props["showBack"] != nil {
            let backNodeId = androidPushChild(typeTag: "navBack")
            androidPopChild()
            node.props["backNodeId"] = "\(backNodeId)"
            androidButtonActions[backNodeId] = { context.pop() }
        }
        return node
    }
}

extension NavigationLink: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = RenderNode(type: "navigationLink")
        androidSetEnabled(node)
        node.props["title"] = title
        androidSetStyledLabel(labelView, of: node)

        guard let context = _androidNavContext else { return node }
        let value: AnyHashable
        if let pushValue {
            // Its page comes from `.navigationDestination(for:)`.
            value = pushValue
        } else {
            let destination = self.destination
            let render = { androidRenderView(destination()) }
            // Outside a host's pass a view has no identity.
            let link = AndroidViewHost.currentBuilding?.lifecycle.recorder.record(Self.self).map(AnyHashable.init)
                ?? AnyHashable(title)
            context.links[link] = render
            value = AnyHashable(AndroidLinkPage(link: link, description: title, render: render))
        }
        androidButtonActions[androidCurrentNodeId()] = { context.push(value) }
        return node
    }
}

extension TitledView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = androidRenderView(content)
        node.props["navigationTitle"] = navigationTitle
        return node
    }
}

extension NavigationDestinationModifier: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        // Register destination factory in current navigation context
        if let registry = _androidNavContext?.registry {
            registry.register(for: dataType) { value -> RenderNode? in
                androidRenderView(self.destination(value))
            }
        }
        return androidRenderView(content)
    }
}

// MARK: - Presentation modifier views

/// The node of a presented sheet. The sheet's own `dismiss` and Kotlin's
/// dismissal of it (a swipe, a tap outside) do the same: `close` resets the
/// binding, then `onDismiss` runs, in the environment of the presenting view.
/// Once per presentation: a sheet no longer presented isn't dismissed again.
private func androidSheetNode<V: View>(
    _ content: V, isPresented: @escaping () -> Bool,
    close: @escaping () -> Void, onDismiss: (() -> Void)?
) -> RenderNode {
    let dismiss = androidBindingRenderEnvironment {
        guard isPresented() else { return }
        close()
        onDismiss?()
    }
    let sheetNode = RenderNode(type: "sheet")
    let nodeId = androidPushChild(typeTag: "sheet")
    sheetNode.id = nodeId

    let previous = getCurrentEnvironment()
    var env = previous
    env.dismiss = DismissAction(handler: dismiss)
    setCurrentEnvironment(env)
    sheetNode.children = [androidRenderView(content)]
    setCurrentEnvironment(previous)
    androidPopChild()

    androidButtonActions[nodeId] = dismiss
    return sheetNode
}

extension SheetModifierView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = androidRenderView(content)
        if isPresented.wrappedValue {
            node.children.append(androidSheetNode(
                sheetContent, isPresented: { isPresented.wrappedValue },
                close: { isPresented.wrappedValue = false }, onDismiss: onDismiss))
        }
        return node
    }
}

extension ItemSheetModifierView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = androidRenderView(content)
        if let value = item.wrappedValue {
            node.children.append(androidSheetNode(
                sheetContent(value), isPresented: { item.wrappedValue != nil },
                close: { item.wrappedValue = nil }, onDismiss: onDismiss))
        }
        return node
    }
}

extension AlertModifierView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = androidRenderView(content)
        
        if isPresented.wrappedValue {
            let alertNode = RenderNode(type: "alert")
            let nodeId = androidPushChild(typeTag: "alert")
            alertNode.id = nodeId
            alertNode.props["title"] = title
            alertNode.props["message"] = message
            
            // Register dismissal action for clicking outside
            let binding = isPresented
            androidButtonActions[nodeId] = {
                binding.wrappedValue = false
            }
            
            // Serialize buttons
            for (index, button) in buttons.enumerated() {
                let btnNode = RenderNode(type: "alertButton")
                let btnId = androidPushChild(typeTag: "alertBtn\(index)")
                btnNode.id = btnId
                btnNode.props["label"] = button.label
                btnNode.props["role"] = "\(button.role)"
                
                // Register button action (includes dismissal)
                let action = androidBindingRenderEnvironment(button.action)
                androidButtonActions[btnId] = {
                    binding.wrappedValue = false
                    action()
                }
                
                alertNode.children.append(btnNode)
                androidPopChild()
            }
            
            androidPopChild()
            node.children.append(alertNode)
        }
        
        return node
    }
}

// MARK: - Gesture views

// MARK: - Shape rendering

private func androidRenderBareShape<S: Shape>(_ shape: S) -> RenderNode {
    let fg = androidGetCurrentForegroundColor()
    let node = RenderNode(type: "filledShape")
    node.props["r"] = "\(fg.red)"
    node.props["g"] = "\(fg.green)"
    node.props["b"] = "\(fg.blue)"
    node.props["a"] = "\(fg.alpha)"
    androidDescribeShape(shape, into: node)
    return node
}

private func androidDescribeShape<S: Shape>(_ shape: S, into node: RenderNode) {
    if shape is Circle {
        node.props["shapeType"] = "circle"
    } else if shape is Rectangle {
        node.props["shapeType"] = "rectangle"
    } else if let rr = shape as? RoundedRectangle {
        node.props["shapeType"] = "roundedRectangle"
        node.props["cornerRadius"] = "\(rr.cornerRadius)"
    } else if shape is Capsule {
        node.props["shapeType"] = "capsule"
    } else if shape is Ellipse {
        node.props["shapeType"] = "ellipse"
    }
}

extension Circle: AndroidRenderable {
    public func androidCreateNode() -> RenderNode { androidRenderBareShape(self) }
}

extension Rectangle: AndroidRenderable {
    public func androidCreateNode() -> RenderNode { androidRenderBareShape(self) }
}

extension RoundedRectangle: AndroidRenderable {
    public func androidCreateNode() -> RenderNode { androidRenderBareShape(self) }
}

extension Capsule: AndroidRenderable {
    public func androidCreateNode() -> RenderNode { androidRenderBareShape(self) }
}

extension Ellipse: AndroidRenderable {
    public func androidCreateNode() -> RenderNode { androidRenderBareShape(self) }
}

extension FilledShape: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = RenderNode(type: "filledShape")
        node.props["r"] = "\(color.red)"
        node.props["g"] = "\(color.green)"
        node.props["b"] = "\(color.blue)"
        node.props["a"] = "\(color.alpha)"
        androidDescribeShape(shape, into: node)
        return node
    }
}

extension StrokedShape: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = RenderNode(type: "strokedShape")
        node.props["r"] = "\(color.red)"
        node.props["g"] = "\(color.green)"
        node.props["b"] = "\(color.blue)"
        node.props["a"] = "\(color.alpha)"
        node.props["lineWidth"] = "\(style.lineWidth)"
        androidDescribeShape(shape, into: node)
        return node
    }
}

extension ClipShapeView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = RenderNode(type: "clipShape")
        androidDescribeShape(shape, into: node)
        node.children = [androidRenderView(content)]
        return node
    }
}

/// A tap or long press goes on its content's node, as `count:id` or
/// `seconds:id`, so that the content lays out as without it. The id is the
/// gesture's own: a button in there keeps its action. Of two alike, the
/// inner one wins, as in SwiftUI. `.disabled` turns them off.
extension TapGestureView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let id = androidCurrentNodeId()
        let node = androidRenderView(content)
        let taps = node.props["taps"].map { $0.split(separator: ",").map(String.init) } ?? []
        if getCurrentEnvironment().isEnabled, !taps.contains(where: { $0.hasPrefix("\(count):") }) {
            node.props["taps"] = (taps + ["\(count):\(id)"]).joined(separator: ",")
            androidButtonActions[id] = androidBindingRenderEnvironment(action)
        }
        return node
    }
}

extension LongPressGestureView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let id = androidCurrentNodeId()
        let node = androidRenderView(content)
        if getCurrentEnvironment().isEnabled, node.props["longPress"] == nil {
            node.props["longPress"] = "\(minimumDuration):\(id)"
            androidButtonActions[id] = androidBindingRenderEnvironment(action)
        }
        return node
    }
}

extension DragGestureView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = androidRenderView(content)
        guard getCurrentEnvironment().isEnabled else { return node }
        node.props["onDrag"] = "true"
        node.props["dragMinDist"] = "\(minimumDistance)"
        androidDragHandlers[node.id] = AndroidDragHandler(
            minimumDistance: minimumDistance,
            onChanged: onChanged.map { androidBindingRenderEnvironment($0) },
            onEnded: onEnded.map { androidBindingRenderEnvironment($0) }
        )
        return node
    }
}

// MARK: - Animation modifier views

extension OpacityView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = RenderNode(type: "opacity")
        node.props["value"] = "\(opacity)"
        node.children = [androidRenderView(content)]
        return node
    }
}

extension OffsetView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = RenderNode(type: "offset")
        node.props["x"] = "\(x)"
        node.props["y"] = "\(y)"
        node.children = [androidRenderView(content)]
        return node
    }
}

extension ScaleEffectView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = RenderNode(type: "scaleEffect")
        node.props["scaleX"] = "\(scaleX)"
        node.props["scaleY"] = "\(scaleY)"
        node.children = [androidRenderView(content)]
        return node
    }
}

extension AnimatedView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        androidRenderView(content)
    }
}

// MARK: - Type-erased / conditional views

extension AnyView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        androidRenderAnyView(wrapped)
    }
}

/// A custom modifier's `content`: the view it modifies.
extension _ViewModifierContent: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        androidRenderView(wrapped)
    }
}

extension _ConditionalView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        switch self {
        case .trueContent(let view): return withViewPathComponent(.branch(0)) { androidRenderView(view) }
        case .falseContent(let view): return withViewPathComponent(.branch(1)) { androidRenderView(view) }
        }
    }
}

extension Optional: AndroidRenderable where Wrapped: View {
    public func androidCreateNode() -> RenderNode {
        switch self {
        case .some(let view): return withViewPathComponent(.branch(0)) { androidRenderView(view) }
        case .none: return RenderNode(type: "empty")
        }
    }
}

// MARK: - Explicit identity and lifecycle

extension IdView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        withViewPathComponent(.explicit(AnyHashable(id))) { androidRenderView(content) }
    }
}

extension OnAppearView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = androidRenderView(content)
        // Inside a host's pass, run only when this view's identity is new
        // (#173), after the pass. Outside one, run once it's rendered.
        if let lifecycle = AndroidViewHost.currentBuilding?.lifecycle,
           lifecycle.appearance.registerAppear(action, for: lifecycle.recorder.record(Self.self)) {
            return node
        }
        action()
        return node
    }
}

extension OnDisappearView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let node = androidRenderView(content)
        // Inside a host's pass, run when this view's identity goes away
        // (#173). Outside one there's nothing to tell when it disappears.
        if let lifecycle = AndroidViewHost.currentBuilding?.lifecycle {
            _ = lifecycle.appearance.registerDisappear(action, for: lifecycle.recorder.record(Self.self))
        }
        return node
    }
}

// MARK: - Environment modifier views

extension EnvironmentObjectModifierView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let prev = getCurrentEnvironment()
        var env = prev
        env.setObject(object)
        setCurrentEnvironment(env)
        let node = androidRenderView(content)
        setCurrentEnvironment(prev)
        return node
    }
}

extension EnvironmentObservableModifierView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let prev = getCurrentEnvironment()
        var env = prev
        env.setObject(object)
        setCurrentEnvironment(env)
        let node = androidRenderView(content)
        setCurrentEnvironment(prev)
        return node
    }
}

extension EnvironmentModifierView: AndroidRenderable {
    public func androidCreateNode() -> RenderNode {
        let prev = getCurrentEnvironment()
        var env = prev
        env[keyPath: keyPath] = value
        setCurrentEnvironment(env)
        let node = androidRenderView(content)
        setCurrentEnvironment(prev)
        return node
    }
}
