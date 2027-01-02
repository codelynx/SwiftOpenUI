import SwiftOpenUI
import Foundation
import CGTK
import CGTKBridge
#if canImport(Observation)
import Observation
#endif

// MARK: - Descriptor kinds and property types

/// Leaf-first GTK4 descriptor kinds for the descriptor-first invalidation path.
public enum GTK4DescriptorKind: Equatable {
    case animated
    case background
    case border
    case button
    case canvas
    case composite
    case disabled
    case divider
    case offset
    case opacity
    case rotation
    case safeAreaInset
    case safeAreaPadding
    case scale
    case searchable
    case font
    case text
    case color
    case frame
    case foregroundColor
    case hStack
    case padding
    case slider
    case spacer
    case timeline
    case vStack
    case zStack
    /// A value-carrying passthrough modifier (`.textSelection` /
    /// `.accessibilityLabel` / `.accessibilityIdentifier` / `.buttonStyle`) whose effect is applied in `gtkCreateWidget`
    /// but must also be re-applied when its value changes on reconcile.
    case widgetProperty
}

public struct GTK4DisabledDescriptor: Equatable {
    public let isDisabled: Bool
}

/// The value carried by a `.widgetProperty` node — a passthrough modifier
/// effect. Making it visible in the descriptor tree means a *changed*
/// value plans an `.update` instead of a silent reuse, forcing a full
/// rebuild whose create path re-applies the effect.
public enum GTK4WidgetPropertyValue: Equatable {
    case textSelectable(Bool)
    case accessibilityLabel(String)
    case accessibilityIdentifier(String)
    /// `.buttonStyle()`: the style is applied when a button is created, so a
    /// change rebuilds; an unchanged one keeps the buttons inside (#58).
    case buttonStyle(ButtonStyleType)
    case layoutPriority(Double)
    case interactiveDismissDisabled(Bool)
}

public struct GTK4WidgetPropertyDescriptor: Equatable {
    public let value: GTK4WidgetPropertyValue
    public init(value: GTK4WidgetPropertyValue) { self.value = value }
}

/// A Spacer's own `minLength`, when set.
public struct GTK4SpacerDescriptor: Equatable {
    public let minLength: Int
}

public struct GTK4OpacityDescriptor: Equatable {
    public let opacity: Double
}

public struct GTK4OffsetDescriptor: Equatable {
    public let x: Double
    public let y: Double
}

public struct GTK4ScaleDescriptor: Equatable {
    public let scaleX: Double
    public let scaleY: Double
}

public struct GTK4RotationDescriptor: Equatable {
    public let angle: Double
}

public struct GTK4AnimatedDescriptor: Equatable {
    public let curve: String
    public let duration: Double
}

public struct GTK4TextDescriptor: Equatable {
    public let content: String
}

public struct GTK4ColorDescriptor: Equatable {
    public let red: Double
    public let green: Double
    public let blue: Double
    public let opacity: Double

    public init(red: Double, green: Double, blue: Double, opacity: Double) {
        self.red = red; self.green = green; self.blue = blue; self.opacity = opacity
    }
}

public struct GTK4SliderDescriptor: Equatable {
    public let value: Double
    public let range: ClosedRange<Double>
    public let step: Double
}

public enum GTK4AlignmentDescriptor: String, Equatable {
    case topLeading, top, topTrailing
    case leading, center, trailing
    case bottomLeading, bottom, bottomTrailing
}

public struct GTK4PaddingDescriptor: Equatable {
    public let top: Int
    public let bottom: Int
    public let leading: Int
    public let trailing: Int
}

public struct GTK4FrameDescriptor: Equatable {
    public let width: Double?
    public let height: Double?
    public let minWidth: Double?
    public let minHeight: Double?
    public let maxWidth: Double?
    public let maxHeight: Double?
    public let alignment: GTK4AlignmentDescriptor
}

public struct GTK4BorderDescriptor: Equatable {
    public let color: GTK4ColorDescriptor
    public let width: Int
}

public enum GTK4HorizontalAlignmentDescriptor: String, Equatable {
    case leading, center, trailing
}

public enum GTK4VerticalAlignmentDescriptor: String, Equatable {
    case top, center, bottom
}

public struct GTK4VStackDescriptor: Equatable {
    public let spacing: Int
    public let alignment: GTK4HorizontalAlignmentDescriptor
}

public struct GTK4HStackDescriptor: Equatable {
    public let spacing: Int
    public let alignment: GTK4VerticalAlignmentDescriptor
}

public struct GTK4ZStackDescriptor: Equatable {
    public let alignment: GTK4AlignmentDescriptor
}

public struct GTK4BackgroundLayoutDescriptor: Equatable {
    public let alignment: GTK4AlignmentDescriptor
}

public struct GTK4FontDescriptor: Equatable {
    public let font: Font
}

public struct GTK4SafeAreaInsetDescriptor: Equatable {
    public let edge: SafeAreaInsetEdge
    public let alignment: SafeAreaInsetAlignment
    public let spacing: Int
}

public struct GTK4SafeAreaPaddingDescriptor: Equatable {
    public let top: Int
    public let bottom: Int
    public let leading: Int
    public let trailing: Int
}

public struct GTK4SearchableDescriptor: Equatable {
    public let text: String
    public let prompt: String
    public let placement: SearchFieldPlacement
    public let isPresented: Bool?
    public let tokens: [SearchTokenValue]
    public let tokenMode: SearchTokenMode?
    public let suggestions: [SearchSuggestionValue]
    public let suggestionMode: SearchSuggestionMode?
    public let scopes: [SearchScopeValue]
    public let scopeMode: SearchScopeMode?
    public let selectedScopeID: String?
}

public struct GTK4CanvasDescriptor: Equatable {
    public let width: Int
    public let height: Int
}

public final class GTK4CanvasPayload {
    public let width: Int
    public let height: Int
    public let drawHandler: (DrawingContext, Int, Int) -> Void
    public let sizedDrawHandler: ((DrawingContext, CGSize) -> Void)?

    public init(
        width: Int,
        height: Int,
        drawHandler: @escaping (DrawingContext, Int, Int) -> Void,
        sizedDrawHandler: ((DrawingContext, CGSize) -> Void)? = nil
    ) {
        self.width = width
        self.height = height
        self.drawHandler = drawHandler
        self.sizedDrawHandler = sizedDrawHandler
    }
}

/// A button's title (nil for a custom label) and its action. Closures can't be
/// compared, so equality leaves the action out; it is refreshed on every
/// narrow pass.
public struct GTK4ButtonDescriptor: Equatable {
    public let title: String?
    /// The view structure of a custom label that isn't described. The label
    /// can't be refreshed, but a different view in it must be mounted.
    var omittedLabel: [String] = []
    /// The label's widgets are left out of slot matching: it is described by
    /// `omittedLabel`, or by `title`. Its widgets that have slots must then be
    /// of these kinds, in order; otherwise something in it isn't described
    /// (`Text("x").bold()`), and nothing gets a slot.
    var skipsLabelWidgets = false
    var labelHostedKinds: [GTK4HostedNodeKind] = []
    let action: () -> Void

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.title == rhs.title && lhs.omittedLabel == rhs.omittedLabel
    }
}

/// A TimelineView, for the timeline that shows it. Its content closure can't be
/// compared, so it is handed over on every narrow pass.
public struct GTK4TimelineDescriptor: Equatable {
    let replace: (GTKTimeline) -> Void

    public static func == (lhs: Self, rhs: Self) -> Bool { true }
}

/// Type names of a description's nodes, in order, with their child counts and
/// properties. A view with its own host counts as one node: what it shows
/// depends on its live state, which the fresh copy described here doesn't have.
func gtkStructure(of node: GTK4DescriptorNode) -> [String] {
    if let hostType = node.hostType { return ["host \(hostType)"] }
    return ["\(node.kind) \(node.typeName) \(node.children.count) \(node.props) \(node.leafValue ?? "")"]
        + node.children.flatMap(gtkStructure)
}

/// Whether everything a label that isn't described shows is compared through
/// `gtkStructure`, so its widgets can be left out of slot matching. Not when
/// it contains:
/// - a canvas's drawing, a slider's binding, a button's action or a
///   timeline's content, which aren't values;
/// - a node that leaves out what it shows (`leavesOutProperties`);
/// - a view with its own host, which needs new inputs from its parent.
/// Then the label's widgets stay in, and the host rebuilds on any change.
/// A leaf without a description counts only if its value is recorded
/// (`leafValue`); its widgets are also checked (`gtkHostedKinds`).
func gtkLabelIsComparedByValue(_ node: GTK4DescriptorNode) -> Bool {
    if node.hostType != nil || node.leavesOutProperties { return false }
    // A leaf without a description (a Toggle, a TextField, `Text(…).bold()`)
    // counts only with its value recorded.
    if !gtkKindIsFullyDescribed(node.kind), node.children.isEmpty, node.leafValue == nil {
        return false
    }
    switch node.kind {
    case .canvas, .slider, .button, .timeline: return false
    default: return node.children.allSatisfy(gtkLabelIsComparedByValue)
    }
}

/// The types of the views with hosts of their own in `node`, outermost only.
func gtkHostTypes(in node: GTK4DescriptorNode) -> [ObjectIdentifier] {
    node.hostType.map { [$0] } ?? node.children.flatMap(gtkHostTypes)
}

/// The kinds of the widgets a description has slots for, in order.
func gtkHostedKinds(of node: GTK4DescriptorNode) -> [GTK4HostedNodeKind] {
    (gtkHostedKindForDescriptor(node.kind).map { [$0] } ?? [])
        + node.children.flatMap(gtkHostedKinds)
}

// MARK: - Descriptor props and node

public enum GTK4DescriptorProps: Equatable {
    case none
    case disabled(GTK4DisabledDescriptor)
    case background(GTK4ColorDescriptor)
    case backgroundLayout(GTK4BackgroundLayoutDescriptor)
    case border(GTK4BorderDescriptor)
    case button(GTK4ButtonDescriptor)
    case canvas(GTK4CanvasDescriptor)
    case font(GTK4FontDescriptor)
    case animated(GTK4AnimatedDescriptor)
    case offset(GTK4OffsetDescriptor)
    case opacity(GTK4OpacityDescriptor)
    case rotation(GTK4RotationDescriptor)
    case scale(GTK4ScaleDescriptor)
    case text(GTK4TextDescriptor)
    case color(GTK4ColorDescriptor)
    case frame(GTK4FrameDescriptor)
    case foregroundColor(GTK4ColorDescriptor)
    case hStack(GTK4HStackDescriptor)
    case padding(GTK4PaddingDescriptor)
    case slider(GTK4SliderDescriptor)
    case spacer(GTK4SpacerDescriptor)
    case timeline(GTK4TimelineDescriptor)
    case vStack(GTK4VStackDescriptor)
    case safeAreaInset(GTK4SafeAreaInsetDescriptor)
    case safeAreaPadding(GTK4SafeAreaPaddingDescriptor)
    case searchable(GTK4SearchableDescriptor)
    case zStack(GTK4ZStackDescriptor)
    case widgetProperty(GTK4WidgetPropertyDescriptor)
}

public struct GTK4DescriptorNode: Equatable {
    public let kind: GTK4DescriptorKind
    public let typeName: String
    public let props: GTK4DescriptorProps
    public private(set) var children: [GTK4DescriptorNode]
    /// Nothing the subtree shows is missing from its description, and no view
    /// in it has a host of its own. Only then may the description stand in for
    /// a button's label.
    var isComplete: Bool
    /// The type of the outermost view described by this node that gets a host
    /// of its own; nil if there is none.
    var hostType: ObjectIdentifier?
    /// A view described by this node owns `@State` / `@StateObject`. Its
    /// description is of a fresh copy, with that state's initial values
    /// (#263).
    var holdsState = false
    /// The models given to the views described by this node that have hosts of
    /// their own, which observe them.
    var models = GTKModels()

    mutating func removeModels() {
        models = GTKModels()
        for i in children.indices { children[i].removeModels() }
    }

    /// Some of what the node shows isn't in its description and isn't in its
    /// children's either (ScrollView's axes, a gesture's callback). A leaf
    /// without a description (an icon) shows only what its widgets show.
    var leavesOutProperties: Bool
    /// The description misses something that can wait for the end of a drag
    /// (a menu's items and actions), when the host rebuilds. During a drag it
    /// may be updated in place, which keeps the drag going; at any other time
    /// it needs a full rebuild.
    var isEnoughOnlyDuringDrag = false
    /// For a leaf without a description: everything it shows, as a value, if
    /// known (`Image`). Without one, the leaf may show anything.
    var leafValue: String?
    /// The child's path below its container (RFC #37): `.element(id)` for a
    /// `ForEach` row, `.branch` for a conditional's. Part of the node's
    /// identity, so a reorder isn't taken for an in-place update (#330).
    public var elementPath: ViewPath?

    public init(kind: GTK4DescriptorKind,
                typeName: String,
                props: GTK4DescriptorProps = .none,
                children: [GTK4DescriptorNode] = []) {
        self.kind = kind
        self.typeName = typeName
        self.props = props
        self.children = children
        isComplete = gtkKindIsFullyDescribed(kind) && children.allSatisfy(\.isComplete)
        leavesOutProperties = !gtkKindIsFullyDescribed(kind) && !children.isEmpty
    }
}

/// Kinds whose properties cover everything the widget is created from. A new
/// kind starts out as incomplete. `.composite` is incomplete because it has no
/// properties (ScrollView's axes); `gtkDescribeView` exempts plain child lists.
private func gtkKindIsFullyDescribed(_ kind: GTK4DescriptorKind) -> Bool {
    switch kind {
    case .text, .color, .spacer, .divider, .hStack, .vStack, .zStack, .padding,
         .frame, .background, .border, .font, .foregroundColor, .opacity,
         .offset, .scale, .rotation, .disabled, .widgetProperty:
        return true
    default:
        return false
    }
}

// MARK: - Identity

/// Structural identity by position. Keyed identity is a later step.
public struct GTK4DescriptorIdentity: Equatable, Hashable {
    public let path: [Int]
    /// Each node's element path below its container along `path`, where
    /// known (#330): rows of a reordered `ForEach` keep their index path but
    /// not this, so they aren't reused in place for one another.
    public let elements: [ViewPath?]

    public init(path: [Int], elements: [ViewPath?] = []) {
        self.path = path
        self.elements = elements
    }
}

// MARK: - Identified + retained nodes

public struct GTK4IdentifiedDescriptorNode: Equatable {
    public let identity: GTK4DescriptorIdentity
    public let descriptor: GTK4DescriptorNode
    public let children: [GTK4IdentifiedDescriptorNode]

    public init(identity: GTK4DescriptorIdentity,
                descriptor: GTK4DescriptorNode,
                children: [GTK4IdentifiedDescriptorNode]) {
        self.identity = identity
        self.descriptor = descriptor
        self.children = children
    }
}

public struct GTK4RetainedDescriptorNode: Equatable {
    public let identity: GTK4DescriptorIdentity
    public let descriptor: GTK4DescriptorNode
    public let children: [GTK4RetainedDescriptorNode]

    public init(identity: GTK4DescriptorIdentity,
                descriptor: GTK4DescriptorNode,
                children: [GTK4RetainedDescriptorNode]) {
        self.identity = identity
        self.descriptor = descriptor
        self.children = children
    }
}

// MARK: - Retained executor node

public struct GTK4RetainedExecutorNode {
    public let identity: GTK4DescriptorIdentity
    public let kind: GTK4DescriptorKind
    public let lastDescriptor: GTK4DescriptorNode
    public let nativeSlotID: Int?
    public let canvasPayload: GTK4CanvasPayload?
    public let children: [GTK4RetainedExecutorNode]

    public init(identity: GTK4DescriptorIdentity,
                kind: GTK4DescriptorKind,
                lastDescriptor: GTK4DescriptorNode,
                nativeSlotID: Int? = nil,
                canvasPayload: GTK4CanvasPayload? = nil,
                children: [GTK4RetainedExecutorNode] = []) {
        self.identity = identity
        self.kind = kind
        self.lastDescriptor = lastDescriptor
        self.nativeSlotID = nativeSlotID
        self.canvasPayload = canvasPayload
        self.children = children
    }
}

// MARK: - Match

public enum GTK4DescriptorMatchKind: Equatable {
    case reuse
    case replace
}

public struct GTK4DescriptorMatch: Equatable {
    public let identity: GTK4DescriptorIdentity
    public let kind: GTK4DescriptorMatchKind
    public let oldDescriptor: GTK4DescriptorNode?
    public let newDescriptor: GTK4DescriptorNode
    public let children: [GTK4DescriptorMatch]

    public init(identity: GTK4DescriptorIdentity,
                kind: GTK4DescriptorMatchKind,
                oldDescriptor: GTK4DescriptorNode?,
                newDescriptor: GTK4DescriptorNode,
                children: [GTK4DescriptorMatch] = []) {
        self.identity = identity
        self.kind = kind
        self.oldDescriptor = oldDescriptor
        self.newDescriptor = newDescriptor
        self.children = children
    }
}

// MARK: - Plan

public enum GTK4DescriptorPlanKind: Equatable {
    case create
    case reuse
    case update
    case replace
}

public enum GTK4DescriptorUpdateIntent: Equatable {
    case buttonContent
    case none
    case animatedTiming
    case backgroundColor
    case borderStyle
    case canvasContent
    case timelineContent
    case colorFill
    case fontStyle
    case frameLayout
    case foregroundColor
    case hStackLayout
    case offsetTransform
    case opacityValue
    case paddingLayout
    case disabledState
    case rotationTransform
    case safeAreaInsetLayout
    case safeAreaPaddingLayout
    case scaleTransform
    case searchableLayout
    case sliderConfiguration
    case sliderValue
    case textContent
    case vStackLayout
    case zStackLayout
    case widgetPropertyUpdate
}

public struct GTK4DescriptorPlan: Equatable {
    public let identity: GTK4DescriptorIdentity
    public let kind: GTK4DescriptorPlanKind
    public let updateIntent: GTK4DescriptorUpdateIntent
    public let oldDescriptor: GTK4DescriptorNode?
    public let newDescriptor: GTK4DescriptorNode
    public let children: [GTK4DescriptorPlan]

    public init(identity: GTK4DescriptorIdentity,
                kind: GTK4DescriptorPlanKind,
                updateIntent: GTK4DescriptorUpdateIntent = .none,
                oldDescriptor: GTK4DescriptorNode?,
                newDescriptor: GTK4DescriptorNode,
                children: [GTK4DescriptorPlan] = []) {
        self.identity = identity
        self.kind = kind
        self.updateIntent = updateIntent
        self.oldDescriptor = oldDescriptor
        self.newDescriptor = newDescriptor
        self.children = children
    }
}

// MARK: - Executor actions

public enum GTK4ExecutorActionKind: Equatable {
    case create
    case keep
    case update
    case replace
}

public struct GTK4ExecutorAction {
    public let identity: GTK4DescriptorIdentity
    public let kind: GTK4ExecutorActionKind
    public let updateIntent: GTK4DescriptorUpdateIntent
    public let previousDescriptor: GTK4DescriptorNode?
    public let currentDescriptor: GTK4DescriptorNode
    public let previousNode: GTK4RetainedExecutorNode?
    public let resultingNode: GTK4RetainedExecutorNode
    public let children: [GTK4ExecutorAction]

    public init(identity: GTK4DescriptorIdentity,
                kind: GTK4ExecutorActionKind,
                updateIntent: GTK4DescriptorUpdateIntent = .none,
                previousDescriptor: GTK4DescriptorNode?,
                currentDescriptor: GTK4DescriptorNode,
                previousNode: GTK4RetainedExecutorNode?,
                resultingNode: GTK4RetainedExecutorNode,
                children: [GTK4ExecutorAction] = []) {
        self.identity = identity
        self.kind = kind
        self.updateIntent = updateIntent
        self.previousDescriptor = previousDescriptor
        self.currentDescriptor = currentDescriptor
        self.previousNode = previousNode
        self.resultingNode = resultingNode
        self.children = children
    }
}

// MARK: - Hook results

public enum GTK4HookResultKind: Equatable {
    case created
    case updated
    case replaced
    case noOp
}

public struct GTK4HookResult: Equatable {
    public let identity: GTK4DescriptorIdentity
    public let kind: GTK4HookResultKind
    public let updateIntent: GTK4DescriptorUpdateIntent
    public let currentDescriptor: GTK4DescriptorNode
    public let previousDescriptor: GTK4DescriptorNode?
    public let mutationSucceeded: Bool
    public let children: [GTK4HookResult]

    public init(identity: GTK4DescriptorIdentity,
                kind: GTK4HookResultKind,
                updateIntent: GTK4DescriptorUpdateIntent = .none,
                currentDescriptor: GTK4DescriptorNode,
                previousDescriptor: GTK4DescriptorNode? = nil,
                mutationSucceeded: Bool = true,
                children: [GTK4HookResult] = []) {
        self.identity = identity
        self.kind = kind
        self.updateIntent = updateIntent
        self.currentDescriptor = currentDescriptor
        self.previousDescriptor = previousDescriptor
        self.mutationSucceeded = mutationSucceeded
        self.children = children
    }
}

// MARK: - Describe protocol

/// Protocol for GTK4 views that can produce a descriptor without creating widgets.
public protocol GTKDescribable {
    func gtkDescribeNode() -> GTK4DescriptorNode
}

private final class GTK4CanvasPayloadCollector {
    var payloads: [GTK4CanvasPayload] = []
}

private var gtkCanvasPayloadCollectorKey: pthread_key_t = {
    var key: pthread_key_t = 0
    pthread_key_create(&key, nil)
    return key
}()

public func gtkCollectCanvasPayload(_ payload: GTK4CanvasPayload) {
    guard let raw = pthread_getspecific(gtkCanvasPayloadCollectorKey) else { return }
    let collector = Unmanaged<GTK4CanvasPayloadCollector>.fromOpaque(raw).takeUnretainedValue()
    collector.payloads.append(payload)
}

public func gtkDescribeCapturingCanvasPayloads(
    _ describe: () -> GTK4DescriptorNode
) -> (descriptor: GTK4DescriptorNode, canvasPayloads: [GTK4CanvasPayload]) {
    let collector = GTK4CanvasPayloadCollector()
    let retained = Unmanaged.passRetained(collector)
    let previous = pthread_getspecific(gtkCanvasPayloadCollectorKey)
    pthread_setspecific(gtkCanvasPayloadCollectorKey, retained.toOpaque())
    let descriptor = describe()
    pthread_setspecific(gtkCanvasPayloadCollectorKey, previous)
    retained.release()
    return (descriptor, collector.payloads)
}

/// Build a GTK4-local descriptor tree without creating widgets.
public func gtkDescribeView<V: View>(_ view: V) -> GTK4DescriptorNode {
    // A modifier over list content describes as its modified elements, as
    // it renders (#5): a plain list of them, before the modifier's own
    // description.
    // Not a custom modifier: its body runs once, with the list as its
    // content.
    if view is any _DistributableModifierView, V.Body.self == Never.self,
       let elements = gtkDescribedElements(of: view) {
        var node = GTK4DescriptorNode(
            kind: .composite,
            typeName: String(describing: type(of: view)),
            children: gtkDescribeElements(elements)
        )
        node.isComplete = node.children.allSatisfy(\.isComplete)
        return node
    }
    if let describable = view as? GTKDescribable {
        return view is GTKRendersChildrenUntracked
            ? describable.gtkDescribeNode()
            : gtkTrackOwnReads { describable.gtkDescribeNode() }
    }
    if view is MultiChildView {
        var node = GTK4DescriptorNode(
            kind: .composite,
            typeName: String(describing: type(of: view)),
            children: gtkDescribeChildren(of: view)
        )
        // A plain child list, unlike GridRow or Form, has no properties.
        node.isComplete = view is any TransparentMultiChildView
            && node.children.allSatisfy(\.isComplete)
        node.leavesOutProperties = !(view is any TransparentMultiChildView)
        return node
    }
    if V.Body.self != Never.self {
        // A view with a host of its own tracks its own reads (#449).
        let hasHost = hasReactiveProperties(view)
        var node = hasHost
            ? GTKObservationScope.with(owner: nil) {
                GTKDescribing.insideOtherHost {
                    GTKModels.ignored(if: gtkViewMakesState(view)) { gtkDescribeAnyView(view.body) }
                }
            }
            : gtkDescribeAnyView(gtkTrackOwnReads { view.body })
        if hasHost {
            node.isComplete = false
            // Not the name, which two types may share.
            node.hostType = ObjectIdentifier(V.self)
            node.holdsState = node.holdsState || gtkViewHoldsState(view)
            if !GTKModels.areIgnored { node.models.objects += gtkModels(of: view) }
        }
        return node
    }
    if let erased = view as? AnyView {
        // The content isn't described, but a different type is a different view.
        return GTK4DescriptorNode(
            kind: .composite, typeName: "AnyView<\(gtkErasedTypeName(erased))>")
    }
    var leaf = GTK4DescriptorNode(
        kind: .composite,
        typeName: String(describing: type(of: view))
    )
    leaf.leafValue = gtkLeafValue(view)
    return leaf
}

/// Everything a leaf without a description shows, as a value, for the views
/// where that is known.
private func gtkLeafValue(_ view: some View) -> String? {
    // A file is recorded by its path: one changed on disk under the same
    // path isn't noticed (#67).
    if let label = view as? Label {
        // Rendered from its title and icon alone.
        return String(reflecting: (label.title, label.systemImage, label.imagePath))
    }
    guard let image = view as? Image else { return nil }
    switch image.source {
    case .systemName, .materialSymbol, .filePath:
        return String(reflecting: (image.source, image.scale, image.isResizable))
    case let .decoded(pixels, width, height, format):
        // Every pixel byte is hashed: `Data`'s own hash covers only its first
        // 80 bytes on Linux Foundation, so a change past them would be missed
        // (#90). About 1.2 ms per 4 MB with `-O`, on every describe.
        var hasher = Hasher()
        pixels.withUnsafeBytes { hasher.combine(bytes: $0) }
        return String(reflecting: ("decoded", width, height, format, pixels.count,
                                   hasher.finalize(), image.scale, image.isResizable))
    }
}

private func gtkErasedTypeName(_ view: AnyView) -> String {
    if let inner = view.wrapped as? AnyView { return gtkErasedTypeName(inner) }
    return String(reflecting: type(of: view.wrapped))
}

public func gtkDescribeAnyView(_ view: any View) -> GTK4DescriptorNode {
    func describe<V: View>(_ value: V) -> GTK4DescriptorNode { gtkDescribeView(value) }
    return describe(view)
}

// MARK: - Identify

public func gtkIdentifyDescriptorTree(_ descriptor: GTK4DescriptorNode) -> GTK4IdentifiedDescriptorNode {
    gtkIdentifyNode(descriptor, path: [], elements: [])
}

/// The descriptors of `elements`, each with its element path (#330).
func gtkDescribeElements(_ elements: [(path: ViewPath, view: any View)]) -> [GTK4DescriptorNode] {
    elements.map { element in
        var node = withViewPath(element.path) { gtkDescribeAnyView(element.view) }
        node.elementPath = element.path
        return node
    }
}

private func gtkIdentifyNode(_ descriptor: GTK4DescriptorNode,
                              path: [Int],
                              elements: [ViewPath?]) -> GTK4IdentifiedDescriptorNode {
    GTK4IdentifiedDescriptorNode(
        identity: GTK4DescriptorIdentity(path: path, elements: elements),
        descriptor: descriptor,
        children: descriptor.children.enumerated().map { index, child in
            // Without any element path on the way, the identity is the
            // index path alone, as before #330.
            let childElements = elements + [child.elementPath]
            return gtkIdentifyNode(child, path: path + [index],
                                   elements: childElements.allSatisfy { $0 == nil } ? [] : childElements)
        }
    )
}

// MARK: - Retain

public func gtkRetainDescriptorTree(_ node: GTK4IdentifiedDescriptorNode) -> GTK4RetainedDescriptorNode {
    GTK4RetainedDescriptorNode(
        identity: node.identity,
        descriptor: node.descriptor,
        children: node.children.map(gtkRetainDescriptorTree)
    )
}

public func gtkMakeExecutorTree(
    from node: GTK4IdentifiedDescriptorNode,
    nativeSlotID: Int? = nil,
    canvasPayloadsByIdentity: [GTK4DescriptorIdentity: GTK4CanvasPayload] = [:]
) -> GTK4RetainedExecutorNode {
    GTK4RetainedExecutorNode(
        identity: node.identity,
        kind: node.descriptor.kind,
        lastDescriptor: node.descriptor,
        nativeSlotID: nativeSlotID,
        canvasPayload: canvasPayloadsByIdentity[node.identity],
        children: node.children.map {
            gtkMakeExecutorTree(from: $0, canvasPayloadsByIdentity: canvasPayloadsByIdentity)
        }
    )
}

// MARK: - Match

public func gtkMatchDescriptorTree(old: GTK4RetainedDescriptorNode,
                                    new: GTK4IdentifiedDescriptorNode) -> GTK4DescriptorMatch {
    guard gtkCanReuseNode(old: old, new: new) else {
        return GTK4DescriptorMatch(
            identity: new.identity,
            kind: .replace,
            oldDescriptor: old.descriptor,
            newDescriptor: new.descriptor
        )
    }
    return GTK4DescriptorMatch(
        identity: new.identity,
        kind: .reuse,
        oldDescriptor: old.descriptor,
        newDescriptor: new.descriptor,
        children: zip(old.children, new.children).map(gtkMatchDescriptorTree)
    )
}

private func gtkCanReuseNode(old: GTK4RetainedDescriptorNode,
                              new: GTK4IdentifiedDescriptorNode) -> Bool {
    old.identity == new.identity
        && old.descriptor.kind == new.descriptor.kind
        && (old.children.count == new.children.count || gtkKeepsHostLabel(old: old.descriptor, new: new.descriptor))
}

/// Whether a button's label is drawn by the same views with hosts of their
/// own, and needed no slots before (an icon). It is then kept, whatever a new
/// copy of those views describes.
private func gtkKeepsHostLabel(old: GTK4DescriptorNode, new: GTK4DescriptorNode) -> Bool {
    old.kind == .button && old.children.isEmpty && new.isEnoughOnlyDuringDrag && old.props == new.props
}

// MARK: - Plan

public func gtkPlanDescriptorTree(old: GTK4RetainedDescriptorNode?,
                                   new: GTK4IdentifiedDescriptorNode) -> GTK4DescriptorPlan {
    guard let old else {
        return GTK4DescriptorPlan(
            identity: new.identity,
            kind: .create,
            oldDescriptor: nil,
            newDescriptor: new.descriptor,
            children: new.children.map { gtkPlanDescriptorTree(old: nil, new: $0) }
        )
    }

    guard gtkCanReuseNode(old: old, new: new) else {
        return GTK4DescriptorPlan(
            identity: new.identity,
            kind: .replace,
            oldDescriptor: old.descriptor,
            newDescriptor: new.descriptor,
            children: new.children.map { gtkPlanDescriptorTree(old: nil, new: $0) }
        )
    }

    let childPlans = zip(old.children, new.children).map { oldChild, newChild in
        gtkPlanDescriptorTree(old: oldChild, new: newChild)
    }
    let localKind: GTK4DescriptorPlanKind
    if [.canvas, .button, .timeline].contains(new.descriptor.kind) {
        // Closures can't be compared, so these are refreshed on every pass.
        localKind = .update
    } else {
        localKind = old.descriptor.props == new.descriptor.props ? .reuse : .update
    }
    let updateIntent: GTK4DescriptorUpdateIntent =
        localKind == .update ? gtkUpdateIntent(old: old.descriptor, new: new.descriptor) : .none

    return GTK4DescriptorPlan(
        identity: new.identity,
        kind: localKind,
        updateIntent: updateIntent,
        oldDescriptor: old.descriptor,
        newDescriptor: new.descriptor,
        children: childPlans
    )
}

private func gtkUpdateIntent(old: GTK4DescriptorNode,
                              new: GTK4DescriptorNode) -> GTK4DescriptorUpdateIntent {
    guard old.kind == new.kind else { return .none }
    switch new.kind {
    case .background:
        switch new.props {
        case .background:
            return .backgroundColor
        default:
            return .none
        }
    case .border:        return .borderStyle
    case .canvas:        return .canvasContent
    case .timeline:      return .timelineContent
    case .color:         return .colorFill
    case .frame:         return .frameLayout
    case .foregroundColor: return .foregroundColor
    case .hStack:        return .hStackLayout
    case .padding:       return .paddingLayout
    case .slider:
        guard case let .slider(oldSlider) = old.props,
              case let .slider(newSlider) = new.props else {
            return .sliderConfiguration
        }
        return oldSlider.range == newSlider.range && oldSlider.step == newSlider.step
            ? .sliderValue : .sliderConfiguration
    case .text:          return .textContent
    case .vStack:        return .vStackLayout
    case .zStack:        return .zStackLayout
    case .animated:      return .animatedTiming
    case .button:
        // These change the widget's structure: a title appearing or
        // disappearing, or a different view in a label that isn't described.
        guard case let .button(oldButton) = old.props,
              case let .button(newButton) = new.props,
              (oldButton.title == nil) == (newButton.title == nil),
              oldButton.omittedLabel == newButton.omittedLabel else { return .none }
        return .buttonContent
    case .divider:       return .none
    case .font:          return .fontStyle
    case .offset:        return .offsetTransform
    case .opacity:       return .opacityValue
    case .rotation:      return .rotationTransform
    case .scale:         return .scaleTransform
    case .spacer:        return .none
    case .composite:     return .none
    case .disabled:      return .disabledState
    case .safeAreaInset:   return .safeAreaInsetLayout
    case .safeAreaPadding: return .safeAreaPaddingLayout
    case .searchable:      return .searchableLayout
    case .widgetProperty:  return .widgetPropertyUpdate
    }
}

// MARK: - Execute

public func gtkExecuteDescriptorPlan(
    old: GTK4RetainedExecutorNode?,
    plan: GTK4DescriptorPlan,
    canvasPayloadsByIdentity: [GTK4DescriptorIdentity: GTK4CanvasPayload] = [:]
) -> GTK4ExecutorAction {
    switch plan.kind {
    case .create:
        let childActions = plan.children.map {
            gtkExecuteDescriptorPlan(old: nil, plan: $0, canvasPayloadsByIdentity: canvasPayloadsByIdentity)
        }
        let node = GTK4RetainedExecutorNode(
            identity: plan.identity, kind: plan.newDescriptor.kind,
            lastDescriptor: plan.newDescriptor,
            canvasPayload: canvasPayloadsByIdentity[plan.identity],
            children: childActions.map(\.resultingNode))
        return GTK4ExecutorAction(
            identity: plan.identity, kind: .create,
            previousDescriptor: nil, currentDescriptor: plan.newDescriptor,
            previousNode: nil, resultingNode: node, children: childActions)

    case .replace:
        let childActions = plan.children.map {
            gtkExecuteDescriptorPlan(old: nil, plan: $0, canvasPayloadsByIdentity: canvasPayloadsByIdentity)
        }
        let node = GTK4RetainedExecutorNode(
            identity: plan.identity, kind: plan.newDescriptor.kind,
            lastDescriptor: plan.newDescriptor,
            canvasPayload: canvasPayloadsByIdentity[plan.identity],
            children: childActions.map(\.resultingNode))
        return GTK4ExecutorAction(
            identity: plan.identity, kind: .replace,
            previousDescriptor: old?.lastDescriptor ?? plan.oldDescriptor,
            currentDescriptor: plan.newDescriptor,
            previousNode: old, resultingNode: node, children: childActions)

    case .reuse, .update:
        let childActions = zip(old?.children ?? [], plan.children).map { oldChild, childPlan in
            gtkExecuteDescriptorPlan(
                old: oldChild,
                plan: childPlan,
                canvasPayloadsByIdentity: canvasPayloadsByIdentity
            )
        }
        let node = GTK4RetainedExecutorNode(
            identity: plan.identity, kind: plan.newDescriptor.kind,
            lastDescriptor: plan.newDescriptor, nativeSlotID: old?.nativeSlotID,
            canvasPayload: canvasPayloadsByIdentity[plan.identity] ?? old?.canvasPayload,
            children: childActions.map(\.resultingNode))
        return GTK4ExecutorAction(
            identity: plan.identity, kind: plan.kind == .update ? .update : .keep,
            updateIntent: plan.updateIntent,
            previousDescriptor: old?.lastDescriptor ?? plan.oldDescriptor,
            currentDescriptor: plan.newDescriptor,
            previousNode: old, resultingNode: node, children: childActions)
    }
}

// MARK: - Hook (descriptive dispatch)

public func gtkApplyHook(action: GTK4ExecutorAction) -> GTK4HookResult {
    gtkApplyHookInternal(action: action, performMutation: false)
}

public func gtkApplyHookMutation(action: GTK4ExecutorAction) -> GTK4HookResult {
    gtkApplyHookInternal(action: action, performMutation: true)
}

public func gtkHookMutationSucceeded(_ result: GTK4HookResult) -> Bool {
    result.mutationSucceeded && result.children.allSatisfy(gtkHookMutationSucceeded)
}

/// Check if a plan tree contains only reuse + supported in-place updates.
/// Opaque composites (Body = Never, no describable conformance) with no
/// described children are rejected — their child content is not captured
/// in the descriptor, so we can't prove nothing changed inside — unless the
/// leaf records everything it shows as a `leafValue` (`Image`, `Label`) and
/// that value is unchanged. Without that exception, one icon anywhere in a
/// host disabled the narrow path for the whole host, and a Canvas next to
/// it never redrew during a drag (#109).
public func gtkCanApplyTextColorHostMutation(plan: GTK4DescriptorPlan) -> Bool {
    gtkCanApplyTextColorHostMutation(plan: plan, duringDrag: false)
}

func gtkCanApplyTextColorHostMutation(plan: GTK4DescriptorPlan, duringDrag: Bool) -> Bool {
    if !duringDrag, plan.newDescriptor.isEnoughOnlyDuringDrag,
       !(plan.oldDescriptor.map { gtkKeepsHostLabel(old: $0, new: plan.newDescriptor) } ?? false) {
        return false
    }
    func childrenCanApply() -> Bool {
        plan.children.allSatisfy { gtkCanApplyTextColorHostMutation(plan: $0, duringDrag: duringDrag) }
    }
    switch plan.kind {
    case .create, .replace:
        return false
    case .reuse:
        if plan.newDescriptor.kind == .composite && plan.children.isEmpty {
            guard let newValue = plan.newDescriptor.leafValue,
                  newValue == plan.oldDescriptor?.leafValue else {
                return false
            }
            return true
        }
        return childrenCanApply()
    case .update:
        guard plan.updateIntent == .textContent || plan.updateIntent == .colorFill
                || plan.updateIntent == .canvasContent
                || plan.updateIntent == .timelineContent
                || plan.updateIntent == .buttonContent
                || plan.updateIntent == .sliderValue
                || plan.updateIntent == .paddingLayout else {
            // .widgetPropertyUpdate is deliberately NOT here: `.widgetProperty`
            // applies in-place to the content's (often already-hosted) widget
            // and has no slot of its own, so it can't ride the narrow path.
            // Rejecting here forces a full rebuild, whose create path
            // re-applies the effect with the new value.
            return false
        }
        return childrenCanApply()
    }
}

/// Whether the plan changes nothing inside a view that owns state (#263).
/// Such a view is described from a fresh copy, with its state's initial
/// values: a text or canvas updated from it would show those over the live
/// ones. While the copy describes the same as before, the narrow path
/// leaves the view's widgets alone. A button there is always planned as an
/// update (its action can't be compared), but isn't matched to a live
/// widget (`GTKButtonBox.foreignSlotID`), so with an unchanged title its
/// update writes nothing. A timeline there is the same.
func gtkPlanLeavesStatefulViewsAlone(_ plan: GTK4DescriptorPlan,
                                     insideStatefulView: Bool = false) -> Bool {
    let inside = insideStatefulView || plan.newDescriptor.holdsState
    if inside {
        switch plan.kind {
        case .create, .replace:
            return false
        case .update:
            guard plan.newDescriptor.kind == .button || plan.newDescriptor.kind == .timeline,
                  plan.oldDescriptor?.props == plan.newDescriptor.props else { return false }
        case .reuse:
            break
        }
    }
    return plan.children.allSatisfy {
        gtkPlanLeavesStatefulViewsAlone($0, insideStatefulView: inside)
    }
}

/// Whether a view with a host of its own gets another model than before.
func gtkPlanChangesModels(_ plan: GTK4DescriptorPlan) -> Bool {
    plan.oldDescriptor.map { $0.models != plan.newDescriptor.models } ?? false
        || plan.children.contains(where: gtkPlanChangesModels)
}

/// Models, the same if they are the same objects. Holds them: a new one could
/// get the address of one that went.
struct GTKModels: Equatable {
    var objects: [AnyObject] = []

    /// Inside a view with state of its own, described from a copy: a model it
    /// makes is a new one each time, and its own host sees to the views in it.
    private(set) static var areIgnored = false

    static func ignored<T>(if ignores: Bool, _ work: () -> T) -> T {
        let previous = areIgnored
        areIgnored = previous || ignores
        defer { areIgnored = previous }
        return work()
    }

    /// All those recorded in `node`.
    init(in node: GTK4DescriptorNode) {
        objects = node.models.objects + node.children.flatMap { GTKModels(in: $0).objects }
    }

    init() {}

    static func == (a: GTKModels, b: GTKModels) -> Bool {
        a.objects.elementsEqual(b.objects, by: ===)
    }
}

/// A property wrapper around a model from outside the view: given to it, or
/// nil if it finds that itself.
private protocol GTKTakesModel { var gtkModel: AnyObject? { get } }
extension ObservedObject: GTKTakesModel { var gtkModel: AnyObject? { storage.object } }
extension Bindable: GTKTakesModel { var gtkModel: AnyObject? { wrappedValue } }
extension EnvironmentObject: GTKTakesModel { var gtkModel: AnyObject? { nil } }

/// The models in `view`'s own properties, optional ones too.
private func gtkModels(of view: some View) -> [AnyObject] {
    func model(_ value: Any) -> AnyObject? {
        if let holder = value as? any GTKTakesModel { return holder.gtkModel }
        if let object = value as? any ObservableObject { return object }
        #if canImport(Observation)
        if type(of: value) is AnyClass, value is any Observable { return value as AnyObject }
        #endif
        let mirror = Mirror(reflecting: value)
        return mirror.displayStyle == .optional ? mirror.children.first.flatMap { model($0.value) } : nil
    }
    return Mirror(reflecting: view).children.compactMap { model($0.value) }
}

/// Whether a copy of `view` has state of its own, not only objects from
/// outside (`@ObservedObject`, `@EnvironmentObject`).
func gtkViewMakesState(_ view: some View) -> Bool {
    Mirror(reflecting: view).children.contains {
        $0.value is AnyStateStorageProvider && !($0.value is any GTKTakesModel)
    }
}

/// Whether `view` owns `@State` / `@StateObject` storage.
func gtkViewHoldsState<V: View>(_ view: V) -> Bool {
    Mirror(reflecting: view).children.contains { $0.value is AnyStateStorageProvider }
}

private func gtkApplyHookInternal(action: GTK4ExecutorAction,
                                   performMutation: Bool) -> GTK4HookResult {
    switch action.kind {
    case .create:
        return gtkCreateHook(action: action, performMutation: performMutation)
    case .keep:
        return gtkKeepHook(action: action, performMutation: performMutation)
    case .update:
        return gtkUpdateHook(action: action, performMutation: performMutation)
    case .replace:
        return gtkReplaceHook(action: action, performMutation: performMutation)
    }
}

private func gtkUpdateHook(action: GTK4ExecutorAction,
                            performMutation: Bool) -> GTK4HookResult {
    switch action.updateIntent {
    case .textContent:
        return gtkTextContentHook(action: action, performMutation: performMutation)
    case .colorFill:
        return gtkColorFillHook(action: action, performMutation: performMutation)
    case .canvasContent:
        return gtkCanvasContentHook(action: action, performMutation: performMutation)
    case .timelineContent:
        return gtkTimelineContentHook(action: action, performMutation: performMutation)
    case .buttonContent:
        return gtkButtonContentHook(action: action, performMutation: performMutation)
    case .sliderValue:
        return gtkSliderValueHook(action: action, performMutation: performMutation)
    case .paddingLayout:
        return gtkPaddingLayoutHook(action: action, performMutation: performMutation)
    case .animatedTiming, .backgroundColor, .borderStyle, .fontStyle, .frameLayout, .foregroundColor,
         .disabledState, .hStackLayout, .offsetTransform, .opacityValue, .rotationTransform, .scaleTransform,
         .safeAreaInsetLayout, .safeAreaPaddingLayout, .searchableLayout, .sliderConfiguration,
         .vStackLayout, .zStackLayout, .widgetPropertyUpdate, .none:
        // .widgetPropertyUpdate is descriptive only: it makes a value change
        // visible in the descriptor tree (so it isn't silently reused), but it
        // is rejected by the narrow-path gate and re-applied by full rebuild.
        // Descriptive only — no real mutation for these intents yet
        return gtkUpdatedHookResult(action: action, intent: action.updateIntent,
                                     performMutation: performMutation)
    }
}

private func gtkCanvasContentHook(action: GTK4ExecutorAction,
                                   performMutation: Bool) -> GTK4HookResult {
    var mutationSucceeded = true
    if performMutation,
       let slotID = action.resultingNode.nativeSlotID ?? action.previousNode?.nativeSlotID,
       let payload = action.resultingNode.canvasPayload ?? action.previousNode?.canvasPayload {
        mutationSucceeded = gtkSetCanvasContent(slotID: slotID, payload: payload)
    } else if performMutation {
        mutationSucceeded = false
    }
    return gtkUpdatedHookResult(action: action, intent: .canvasContent,
                                 performMutation: performMutation,
                                 mutationSucceeded: mutationSucceeded)
}

private func gtkButtonContentHook(action: GTK4ExecutorAction,
                                   performMutation: Bool) -> GTK4HookResult {
    var mutationSucceeded = true
    if performMutation,
       case let .button(buttonDesc) = action.currentDescriptor.props,
       let slotID = action.resultingNode.nativeSlotID ?? action.previousNode?.nativeSlotID {
        mutationSucceeded = gtkSetButtonContent(slotID: slotID, button: buttonDesc)
    } else if performMutation {
        mutationSucceeded = false
    }
    return gtkUpdatedHookResult(action: action, intent: .buttonContent,
                                 performMutation: performMutation,
                                 mutationSucceeded: mutationSucceeded)
}

private func gtkTimelineContentHook(action: GTK4ExecutorAction,
                                     performMutation: Bool) -> GTK4HookResult {
    var mutationSucceeded = true
    if performMutation,
       case let .timeline(timeline) = action.currentDescriptor.props,
       let slotID = action.resultingNode.nativeSlotID ?? action.previousNode?.nativeSlotID {
        mutationSucceeded = gtkSetTimelineContent(slotID: slotID, timeline: timeline)
    } else if performMutation {
        mutationSucceeded = false
    }
    return gtkUpdatedHookResult(action: action, intent: .timelineContent,
                                 performMutation: performMutation,
                                 mutationSucceeded: mutationSucceeded)
}

private func gtkTextContentHook(action: GTK4ExecutorAction,
                                 performMutation: Bool) -> GTK4HookResult {
    var mutationSucceeded = true
    if performMutation,
       case let .text(textDesc) = action.currentDescriptor.props,
       let slotID = action.resultingNode.nativeSlotID ?? action.previousNode?.nativeSlotID {
        mutationSucceeded = gtkSetTextContent(slotID: slotID, text: textDesc.content)
    } else if performMutation {
        mutationSucceeded = false
    }
    return gtkUpdatedHookResult(action: action, intent: .textContent,
                                 performMutation: performMutation,
                                 mutationSucceeded: mutationSucceeded)
}

private func gtkColorFillHook(action: GTK4ExecutorAction,
                               performMutation: Bool) -> GTK4HookResult {
    var mutationSucceeded = true
    if performMutation,
       case let .color(colorDesc) = action.currentDescriptor.props,
       let slotID = action.resultingNode.nativeSlotID ?? action.previousNode?.nativeSlotID {
        mutationSucceeded = gtkSetColorFill(slotID: slotID, color: colorDesc)
    } else if performMutation {
        mutationSucceeded = false
    }
    return gtkUpdatedHookResult(action: action, intent: .colorFill,
                                 performMutation: performMutation,
                                 mutationSucceeded: mutationSucceeded)
}

private func gtkSliderValueHook(action: GTK4ExecutorAction,
                                 performMutation: Bool) -> GTK4HookResult {
    var mutationSucceeded = true
    if performMutation,
       case let .slider(sliderDesc) = action.currentDescriptor.props,
       let slotID = action.resultingNode.nativeSlotID ?? action.previousNode?.nativeSlotID {
        mutationSucceeded = gtkSetSliderValue(slotID: slotID, value: sliderDesc.value)
    } else if performMutation {
        mutationSucceeded = false
    }
    return gtkUpdatedHookResult(action: action, intent: .sliderValue,
                                 performMutation: performMutation,
                                 mutationSucceeded: mutationSucceeded)
}

private func gtkPaddingLayoutHook(action: GTK4ExecutorAction,
                                   performMutation: Bool) -> GTK4HookResult {
    var mutationSucceeded = true
    if performMutation,
       case let .padding(paddingDesc) = action.currentDescriptor.props,
       let slotID = action.resultingNode.nativeSlotID ?? action.previousNode?.nativeSlotID {
        mutationSucceeded = gtkSetPadding(slotID: slotID, padding: paddingDesc)
    } else if performMutation {
        mutationSucceeded = false
    }
    let childResults = action.children.map { gtkApplyHookInternal(action: $0, performMutation: performMutation) }
    return GTK4HookResult(
        identity: action.identity, kind: .updated,
        updateIntent: .paddingLayout,
        currentDescriptor: action.currentDescriptor,
        previousDescriptor: action.previousDescriptor,
        mutationSucceeded: mutationSucceeded && childResults.allSatisfy(gtkHookMutationSucceeded),
        children: childResults)
}

private func gtkCreateHook(action: GTK4ExecutorAction,
                            performMutation: Bool) -> GTK4HookResult {
    let childResults = action.children.map { gtkApplyHookInternal(action: $0, performMutation: performMutation) }
    return GTK4HookResult(
        identity: action.identity, kind: .created,
        currentDescriptor: action.currentDescriptor,
        mutationSucceeded: childResults.allSatisfy(gtkHookMutationSucceeded),
        children: childResults)
}

private func gtkKeepHook(action: GTK4ExecutorAction,
                          performMutation: Bool) -> GTK4HookResult {
    let childResults = action.children.map { gtkApplyHookInternal(action: $0, performMutation: performMutation) }
    return GTK4HookResult(
        identity: action.identity, kind: .noOp,
        currentDescriptor: action.currentDescriptor,
        previousDescriptor: action.previousDescriptor,
        mutationSucceeded: childResults.allSatisfy(gtkHookMutationSucceeded),
        children: childResults)
}

private func gtkReplaceHook(action: GTK4ExecutorAction,
                             performMutation: Bool) -> GTK4HookResult {
    let childResults = action.children.map { gtkApplyHookInternal(action: $0, performMutation: performMutation) }
    return GTK4HookResult(
        identity: action.identity, kind: .replaced,
        currentDescriptor: action.currentDescriptor,
        previousDescriptor: action.previousDescriptor,
        mutationSucceeded: childResults.allSatisfy(gtkHookMutationSucceeded),
        children: childResults)
}

private func gtkUpdatedHookResult(action: GTK4ExecutorAction,
                                   intent: GTK4DescriptorUpdateIntent,
                                   performMutation: Bool,
                                   mutationSucceeded: Bool = true) -> GTK4HookResult {
    let childResults = action.children.map { gtkApplyHookInternal(action: $0, performMutation: performMutation) }
    return GTK4HookResult(
        identity: action.identity, kind: .updated,
        updateIntent: intent,
        currentDescriptor: action.currentDescriptor,
        previousDescriptor: action.previousDescriptor,
        mutationSucceeded: mutationSucceeded && childResults.allSatisfy(gtkHookMutationSucceeded),
        children: childResults)
}

// MARK: - Alignment helpers

public func gtkAlignmentDescriptor(_ alignment: Alignment) -> GTK4AlignmentDescriptor {
    switch alignment {
    case .topLeading: return .topLeading
    case .top: return .top
    case .topTrailing: return .topTrailing
    case .leading: return .leading
    case .center: return .center
    case .trailing: return .trailing
    case .bottomLeading: return .bottomLeading
    case .bottom: return .bottom
    case .bottomTrailing: return .bottomTrailing
    }
}

public func gtkHorizontalAlignmentDescriptor(_ alignment: HorizontalAlignment) -> GTK4HorizontalAlignmentDescriptor {
    switch alignment {
    case .leading: return .leading
    case .center: return .center
    case .trailing: return .trailing
    }
}

public func gtkVerticalAlignmentDescriptor(_ alignment: VerticalAlignment) -> GTK4VerticalAlignmentDescriptor {
    switch alignment {
    case .top: return .top
    case .center: return .center
    case .bottom: return .bottom
    }
}

public func gtkColorDescriptor(_ color: Color) -> GTK4ColorDescriptor {
    GTK4ColorDescriptor(red: color.red, green: color.green, blue: color.blue, opacity: color.alpha)
}

// MARK: - Hosted-node kind tagging

/// Kinds of hosted native widgets that support in-place mutation.
public enum GTK4HostedNodeKind: String {
    case text
    case color
    case canvas
    case slider
    case padding
    case button
    case timeline
    case unknown
}

private let gtkHostedKindKey = "gtk-swift-hosted-kind"

/// Tag a GTK widget with its hosted kind during render.
public func gtkMarkHostedNodeKind(_ widget: UnsafeMutablePointer<GtkWidget>,
                                   kind: GTK4HostedNodeKind) {
    let gobject = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
    // Store the kind string as a static pointer (no allocation needed)
    switch kind {
    case .text:
        g_object_set_data(gobject, gtkHostedKindKey, UnsafeMutableRawPointer(mutating: gtkHostedKindTextPtr))
    case .color:
        g_object_set_data(gobject, gtkHostedKindKey, UnsafeMutableRawPointer(mutating: gtkHostedKindColorPtr))
    case .canvas:
        g_object_set_data(gobject, gtkHostedKindKey, UnsafeMutableRawPointer(mutating: gtkHostedKindCanvasPtr))
    case .slider:
        g_object_set_data(gobject, gtkHostedKindKey, UnsafeMutableRawPointer(mutating: gtkHostedKindSliderPtr))
    case .padding:
        g_object_set_data(gobject, gtkHostedKindKey, UnsafeMutableRawPointer(mutating: gtkHostedKindPaddingPtr))
    case .button:
        g_object_set_data(gobject, gtkHostedKindKey, UnsafeMutableRawPointer(mutating: gtkHostedKindButtonPtr))
    case .timeline:
        g_object_set_data(gobject, gtkHostedKindKey, UnsafeMutableRawPointer(mutating: gtkHostedKindTimelinePtr))
    case .unknown:
        break
    }
}

/// Read the hosted kind from a tagged GTK widget.
public func gtkHostedNodeKind(of widget: UnsafeMutablePointer<GtkWidget>) -> GTK4HostedNodeKind {
    let gobject = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
    guard let raw = g_object_get_data(gobject, gtkHostedKindKey) else { return .unknown }
    if raw == UnsafeMutableRawPointer(mutating: gtkHostedKindTextPtr) { return .text }
    if raw == UnsafeMutableRawPointer(mutating: gtkHostedKindColorPtr) { return .color }
    if raw == UnsafeMutableRawPointer(mutating: gtkHostedKindCanvasPtr) { return .canvas }
    if raw == UnsafeMutableRawPointer(mutating: gtkHostedKindSliderPtr) { return .slider }
    if raw == UnsafeMutableRawPointer(mutating: gtkHostedKindPaddingPtr) { return .padding }
    if raw == UnsafeMutableRawPointer(mutating: gtkHostedKindButtonPtr) { return .button }
    if raw == UnsafeMutableRawPointer(mutating: gtkHostedKindTimelinePtr) { return .timeline }
    return .unknown
}

// Static pointers for kind comparison (avoids string allocation per check)
private let gtkHostedKindTextPtr: UnsafePointer<CChar> = {
    let p = UnsafeMutablePointer<CChar>.allocate(capacity: 1)
    p.pointee = 1
    return UnsafePointer(p)
}()

private let gtkHostedKindColorPtr: UnsafePointer<CChar> = {
    let p = UnsafeMutablePointer<CChar>.allocate(capacity: 1)
    p.pointee = 2
    return UnsafePointer(p)
}()

private let gtkHostedKindCanvasPtr: UnsafePointer<CChar> = {
    let p = UnsafeMutablePointer<CChar>.allocate(capacity: 1)
    p.pointee = 5
    return UnsafePointer(p)
}()

private let gtkHostedKindSliderPtr: UnsafePointer<CChar> = {
    let p = UnsafeMutablePointer<CChar>.allocate(capacity: 1)
    p.pointee = 3
    return UnsafePointer(p)
}()

private let gtkHostedKindPaddingPtr: UnsafePointer<CChar> = {
    let p = UnsafeMutablePointer<CChar>.allocate(capacity: 1)
    p.pointee = 4
    return UnsafePointer(p)
}()

private let gtkHostedKindButtonPtr: UnsafePointer<CChar> = {
    let p = UnsafeMutablePointer<CChar>.allocate(capacity: 1)
    p.pointee = 6
    return UnsafePointer(p)
}()

private let gtkHostedKindTimelinePtr: UnsafePointer<CChar> = {
    let p = UnsafeMutablePointer<CChar>.allocate(capacity: 1)
    p.pointee = 7
    return UnsafePointer(p)
}()

/// Map descriptor kind to hosted kind (nil = not supported for mutation).
public func gtkHostedKindForDescriptor(_ kind: GTK4DescriptorKind) -> GTK4HostedNodeKind? {
    switch kind {
    case .text: return .text
    case .color: return .color
    case .canvas: return .canvas
    case .slider: return .slider
    case .padding: return .padding
    case .button: return .button
    case .timeline: return .timeline
    default: return nil
    }
}

// MARK: - Native slot ID

/// Convert a GTK widget pointer to an integer slot ID for storage.
public func gtkNativeSlotID(for widget: UnsafeMutablePointer<GtkWidget>) -> Int {
    Int(bitPattern: UnsafeRawPointer(widget))
}

/// Convert a slot ID back to a GTK widget pointer. Caller must verify liveness.
public func gtkWidgetFromSlotID(_ slotID: Int) -> UnsafeMutablePointer<GtkWidget>? {
    guard slotID != 0 else { return nil }
    return UnsafeMutablePointer<GtkWidget>(bitPattern: slotID)
}

// MARK: - Native slot capture

/// Walk the rebuilt GTK widget tree (DFS), collecting hosted text/color widgets.
/// Matches against descriptor tree leaves by validating hosted kind == descriptor kind.
public func gtkCaptureSupportedNativeSlots(
    from widgetRoot: UnsafeMutablePointer<GtkWidget>,
    descriptorRoot: GTK4IdentifiedDescriptorNode,
    executorRoot: GTK4RetainedExecutorNode
) -> GTK4RetainedExecutorNode {
    let (slots, _) = gtkMatchNativeSlots(from: widgetRoot, descriptorRoot: descriptorRoot)
    return slots.map { gtkAssignNativeSlots(executorRoot, slotsByIdentity: $0) } ?? executorRoot
}

/// Bring the slots up to date before an in-place update. A nested host
/// replaces its widgets when it rebuilds, which its ancestors aren't told:
/// their slots for them then point to freed widgets.
///
/// If the widgets no longer line up with `descriptorRoot` (a nested host
/// changed shape), only slots for this host's own widgets are kept. Those
/// live until its next full rebuild, which captures all slots again.
func gtkRefreshNativeSlots(
    from widgetRoot: UnsafeMutablePointer<GtkWidget>,
    descriptorRoot: GTK4IdentifiedDescriptorNode,
    executorRoot: GTK4RetainedExecutorNode
) -> GTK4RetainedExecutorNode {
    let (slots, widgets) = gtkMatchNativeSlots(from: widgetRoot, descriptorRoot: descriptorRoot)
    if let slots { return gtkAssignNativeSlots(executorRoot, slotsByIdentity: slots) }
    let own = Set(widgets.lazy.filter { !$0.isUnderHost }.map(\.slotID))
    return gtkKeepNativeSlots(executorRoot, in: own)
}

/// Drop the slots not in `kept`. A button's isn't a pointer but an ID that is
/// never reused, checked when it is used.
private func gtkKeepNativeSlots(_ node: GTK4RetainedExecutorNode, in kept: Set<Int>) -> GTK4RetainedExecutorNode {
    GTK4RetainedExecutorNode(
        identity: node.identity,
        kind: node.kind,
        lastDescriptor: node.lastDescriptor,
        nativeSlotID: node.nativeSlotID.flatMap { node.kind == .button || kept.contains($0) ? $0 : nil },
        canvasPayload: node.canvasPayload,
        children: node.children.map { gtkKeepNativeSlots($0, in: kept) }
    )
}

/// The slot of each described leaf, or nil if the widgets don't line up with
/// the description; and the hosted widgets found.
private func gtkMatchNativeSlots(
    from widgetRoot: UnsafeMutablePointer<GtkWidget>,
    descriptorRoot: GTK4IdentifiedDescriptorNode
) -> (slots: [GTK4DescriptorIdentity: Int]?, widgets: [GTK4HostedWidget]) {
    let descriptors = gtkCollectSupportedLeafDescriptors(from: descriptorRoot)
    // For each button, in order: the kinds its skipped label must have, or nil.
    var skippedLabels = descriptors.compactMap { $0.skippedLabel }[...]
    var widgets: [GTK4HostedWidget] = []
    var labelsMatch = true
    gtkCollectSupportedHostedWidgets(
        from: widgetRoot, underHost: false, underStatefulHost: false,
        insideLabel: false, skippedLabels: &skippedLabels, labelsMatch: &labelsMatch,
        into: &widgets)

    // No slots means every change takes the full rebuild. That covers labels
    // that aren't described and contain something not compared by value (the
    // counts differ), and labels below a nested host: a description of it
    // made here holds fresh state.
    guard labelsMatch, descriptors.count == widgets.count,
          zip(descriptors, widgets).allSatisfy({ $0.kind == $1.kind }),
          !widgets.contains(where: \.isNestedLabelPart) else {
        return (nil, widgets)
    }
    var slotsByIdentity: [GTK4DescriptorIdentity: Int] = [:]
    for (descriptor, widget) in zip(descriptors, widgets) {
        slotsByIdentity[descriptor.identity] = widget.slotID
    }
    return (slotsByIdentity, widgets)
}

private struct GTK4HostedWidget {
    let kind: GTK4HostedNodeKind
    let slotID: Int
    /// Below a nested host, which replaces it when it rebuilds.
    let isUnderHost: Bool
    /// In the label of a button below a nested host, which refreshes it.
    let isNestedLabelPart: Bool
}

private func gtkCollectSupportedLeafDescriptors(
    from node: GTK4IdentifiedDescriptorNode
) -> [(kind: GTK4HostedNodeKind, identity: GTK4DescriptorIdentity, skippedLabel: [GTK4HostedNodeKind]??)] {
    var result: [(kind: GTK4HostedNodeKind, identity: GTK4DescriptorIdentity, skippedLabel: [GTK4HostedNodeKind]??)] = []
    if let kind = gtkHostedKindForDescriptor(node.descriptor.kind) {
        // For a button: the kinds its skipped label must have, or nil if
        // its label isn't skipped.
        var skipped: [GTK4HostedNodeKind]??
        if case let .button(button) = node.descriptor.props {
            skipped = .some(button.skipsLabelWidgets ? button.labelHostedKinds : nil)
        }
        result.append((kind: kind, identity: node.identity, skippedLabel: skipped))
    }
    for child in node.children {
        result.append(contentsOf: gtkCollectSupportedLeafDescriptors(from: child))
    }
    return result
}

private func gtkCollectSupportedHostedWidgets(
    from widget: UnsafeMutablePointer<GtkWidget>,
    underHost: Bool,
    underStatefulHost: Bool,
    insideLabel: Bool,
    skippedLabels: inout ArraySlice<[GTK4HostedNodeKind]?>,
    labelsMatch: inout Bool,
    into result: inout [GTK4HostedWidget]
) {
    let kind = gtkHostedNodeKind(of: widget)
    if kind == .timeline {
        // The container of the timeline's own host, which stays when the host
        // rebuilds. What is in it isn't described. In a stateful view, as for a
        // button, a described copy's content must not replace the live one.
        result.append(GTK4HostedWidget(
            kind: kind, slotID: underStatefulHost ? GTKButtonBox.foreignSlotID : gtkNativeSlotID(for: widget),
            isUnderHost: underHost, isNestedLabelPart: insideLabel && underHost))
        return
    }
    let nested = GTKViewHost.owner(ofContainer: widget)
    let underHost = underHost || nested != nil
    let underStatefulHost = underStatefulHost || nested?.holdsState == true
    switch kind {
    case .unknown:
        break
    case .button:
        // A described copy of a stateful view holds fresh state, so its action
        // must not replace the live button's; that host refreshes it itself.
        let slotID = underStatefulHost
            ? GTKButtonBox.foreignSlotID : GTKButtonBox.id(of: widget) ?? 0
        result.append(GTK4HostedWidget(kind: kind, slotID: slotID, isUnderHost: underHost,
                                       isNestedLabelPart: insideLabel && underHost))
        // The matching descriptor says whether this label is left out. If
        // the buttons don't line up, the counts won't either.
        if case let .some(.some(expected)) = skippedLabels.popFirst() {
            var found: [GTK4HostedNodeKind] = []
            var child = gtk_widget_get_first_child(widget)
            while let c = child {
                gtkCollectHostedKinds(from: c, into: &found)
                child = gtk_widget_get_next_sibling(c)
            }
            if found != expected { labelsMatch = false }
            return
        }
    default:
        result.append(GTK4HostedWidget(kind: kind, slotID: gtkNativeSlotID(for: widget), isUnderHost: underHost,
                                       isNestedLabelPart: insideLabel && underHost))
    }
    var child = gtk_widget_get_first_child(widget)
    while let c = child {
        gtkCollectSupportedHostedWidgets(
            from: c, underHost: underHost, underStatefulHost: underStatefulHost,
            insideLabel: insideLabel || (kind == .button && underHost), skippedLabels: &skippedLabels,
            labelsMatch: &labelsMatch, into: &result)
        child = gtk_widget_get_next_sibling(c)
    }
}

private func gtkCollectHostedKinds(
    from widget: UnsafeMutablePointer<GtkWidget>,
    into result: inout [GTK4HostedNodeKind]
) {
    let kind = gtkHostedNodeKind(of: widget)
    if kind != .unknown { result.append(kind) }
    if kind == .timeline { return }
    var child = gtk_widget_get_first_child(widget)
    while let c = child {
        gtkCollectHostedKinds(from: c, into: &result)
        child = gtk_widget_get_next_sibling(c)
    }
}

public func gtkAssignNativeSlots(
    _ node: GTK4RetainedExecutorNode,
    slotsByIdentity: [GTK4DescriptorIdentity: Int]
) -> GTK4RetainedExecutorNode {
    GTK4RetainedExecutorNode(
        identity: node.identity,
        kind: node.kind,
        lastDescriptor: node.lastDescriptor,
        nativeSlotID: slotsByIdentity[node.identity] ?? node.nativeSlotID,
        canvasPayload: node.canvasPayload,
        children: node.children.map { gtkAssignNativeSlots($0, slotsByIdentity: slotsByIdentity) }
    )
}

// MARK: - Slot validation

/// Check that all update/keep actions in the tree have valid native slots
/// for supported kinds (text/color/slider). Returns false if any supported leaf
/// has a nil or dead slot.
public func gtkAllSlotsValid(action: GTK4ExecutorAction) -> Bool {
    switch action.kind {
    case .update:
        if action.updateIntent == .buttonContent {
            guard let slotID = action.resultingNode.nativeSlotID ?? action.previousNode?.nativeSlotID,
                  slotID == GTKButtonBox.foreignSlotID || GTKButtonBox.live(slotID) != nil else {
                return false
            }
        }
        if action.updateIntent == .timelineContent,
           (action.resultingNode.nativeSlotID ?? action.previousNode?.nativeSlotID) == GTKButtonBox.foreignSlotID {
            break
        }
        if action.updateIntent == .textContent || action.updateIntent == .colorFill
            || action.updateIntent == .canvasContent
            || action.updateIntent == .timelineContent
            || action.updateIntent == .sliderValue
            || action.updateIntent == .paddingLayout {
            guard let slotID = action.resultingNode.nativeSlotID ?? action.previousNode?.nativeSlotID,
                  let widget = gtkWidgetFromSlotID(slotID),
                  gtk_swift_is_widget(widget) != 0 else {
                return false
            }
        }
    case .keep, .create, .replace:
        break
    }
    return action.children.allSatisfy(gtkAllSlotsValid)
}

// MARK: - GTK mutation helpers

/// Set text content on a hosted GtkLabel widget in place.
public func gtkSetTextContent(slotID: Int, text: String) -> Bool {
    guard let widget = gtkWidgetFromSlotID(slotID) else { return false }
    guard gtk_swift_is_widget(widget) != 0 else { return false }
    gtk_swift_label_set_text(widget, gtkInCase(of: widget, text))
    return true
}

/// Replace background color CSS on a hosted Color widget in place.
/// Uses a single replaceable CSS provider stored on the widget,
/// avoiding CSS provider accumulation from repeated applyCSSToWidget calls.
private let gtkColorProviderKey = "gtk-swift-color-provider"

public func gtkSetColorFill(slotID: Int, color: GTK4ColorDescriptor) -> Bool {
    guard let widget = gtkWidgetFromSlotID(slotID) else { return false }
    guard gtk_swift_is_widget(widget) != 0 else { return false }

    let gobject = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
    let className = "gtk-swift-color-\(gtkNativeSlotID(for: widget))"
    let css = String(format: ".%@ { background-color: rgba(%d, %d, %d, %.3f); }",
                     className,
                     Int(color.red * 255), Int(color.green * 255),
                     Int(color.blue * 255), color.opacity)

    // Reuse or create a single CSS provider scoped to this widget's class
    if let existingRaw = g_object_get_data(gobject, gtkColorProviderKey) {
        let provider = UnsafeMutableRawPointer(existingRaw)
            .assumingMemoryBound(to: GtkCssProvider.self)
        gtk_css_provider_load_from_string(provider, css)
    } else {
        gtk_widget_add_css_class(widget, className)

        let provider = gtk_css_provider_new()!
        gtk_css_provider_load_from_string(provider, css)
        let display = gtk_widget_get_display(widget)!
        gtk_swift_add_css_provider_to_display(display, provider, UInt32(GTK_STYLE_PROVIDER_PRIORITY_USER))

        g_object_set_data_full(gobject, gtkColorProviderKey, gpointer(provider), { userData in
            g_object_unref(userData)
        })
    }

    return true
}

/// Refresh a button's action, and its title if it has one, in place.
func gtkSetButtonContent(slotID: Int, button: GTK4ButtonDescriptor) -> Bool {
    if slotID == GTKButtonBox.foreignSlotID { return true }
    guard let box = GTKButtonBox.live(slotID) else { return false }
    box.action = button.action
    if let title = button.title { box.setTitle(title) }
    return true
}

/// Set slider value on a hosted GtkScale widget in place.
public func gtkSetSliderValue(slotID: Int, value: Double) -> Bool {
    guard let widget = gtkWidgetFromSlotID(slotID) else { return false }
    guard gtk_swift_is_widget(widget) != 0 else { return false }
    let range = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GtkRange.self)
    gtk_range_set_value(range, value)
    return true
}

private let gtkCanvasDrawBoxKey = "gtk-swift-canvas-draw-box"

public func gtkSetCanvasContent(slotID: Int, payload: GTK4CanvasPayload) -> Bool {
    guard let widget = gtkWidgetFromSlotID(slotID) else { return false }
    guard gtk_swift_is_widget(widget) != 0 else { return false }
    let gobject = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
    guard let raw = g_object_get_data(gobject, gtkCanvasDrawBoxKey) else { return false }

    let box = Unmanaged<SizedDrawClosureBox>.fromOpaque(raw).takeUnretainedValue()
    box.closure = payload.drawHandler
    box.sizedClosure = payload.sizedDrawHandler

    if payload.width > 0 {
        gtk_swift_drawing_area_set_content_width(widget, gint(payload.width))
    }
    if payload.height > 0 {
        gtk_swift_drawing_area_set_content_height(widget, gint(payload.height))
    }
    gtk_widget_set_hexpand(widget, payload.width <= 0 ? 1 : 0)
    gtk_widget_set_vexpand(widget, payload.height <= 0 ? 1 : 0)
    gtk_widget_queue_draw(widget)
    return true
}

public func gtkCanvasPayloadsByIdentity(
    descriptorRoot: GTK4IdentifiedDescriptorNode,
    payloads: [GTK4CanvasPayload]
) -> [GTK4DescriptorIdentity: GTK4CanvasPayload] {
    let identities = gtkCollectCanvasDescriptorIdentities(from: descriptorRoot)
    guard identities.count == payloads.count else { return [:] }

    var result: [GTK4DescriptorIdentity: GTK4CanvasPayload] = [:]
    for (identity, payload) in zip(identities, payloads) {
        result[identity] = payload
    }
    return result
}

private func gtkCollectCanvasDescriptorIdentities(
    from node: GTK4IdentifiedDescriptorNode
) -> [GTK4DescriptorIdentity] {
    var result: [GTK4DescriptorIdentity] = []
    if node.descriptor.kind == .canvas {
        result.append(node.identity)
    }
    for child in node.children {
        result.append(contentsOf: gtkCollectCanvasDescriptorIdentities(from: child))
    }
    return result
}

/// Set the padding of a `PaddedView` wrapper in place. It is rendered as
/// margins on the wrapper's child, so it is updated there.
public func gtkSetPadding(slotID: Int, padding: GTK4PaddingDescriptor) -> Bool {
    guard let widget = gtkWidgetFromSlotID(slotID),
          gtk_swift_is_widget(widget) != 0,
          let child = gtk_widget_get_first_child(widget) else { return false }
    gtk_widget_set_margin_top(child, gint(padding.top))
    gtk_widget_set_margin_bottom(child, gint(padding.bottom))
    gtk_widget_set_margin_start(child, gint(padding.leading))
    gtk_widget_set_margin_end(child, gint(padding.trailing))
    return true
}
