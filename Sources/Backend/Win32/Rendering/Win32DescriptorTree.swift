import SwiftOpenUI
import WinSDK
import CWin32

/// Leaf-first Win32 descriptor kinds for the descriptor-first invalidation path.
/// This intentionally starts small and does not attempt to model every Win32
/// wrapper yet.
public enum Win32DescriptorKind: Equatable {
    case background
    case border
    case button
    case buttonStyle
    case childHost
    case composite
    case disabled
    case divider
    case font
    case spacer
    case text
    case color
    case frame
    case foregroundColor
    case hStack
    case padding
    case slider
    case vStack
    case zStack
}

public struct Win32TextDescriptor: Equatable {
    public let content: String
}

/// A `Button`. `title` is set for a plain `Text` label (a flat button). A
/// custom label is described as the node's children if it is fully
/// described, or else by `labelSignature` when it can be compared by value.
public struct Win32ButtonDescriptor: Equatable {
    public let title: String?
    /// The structure and recorded values of a custom label that isn't fully
    /// described (`winStructure`); empty otherwise. The label can't be
    /// updated in place, so a different signature rebuilds the host, and an
    /// equal one keeps the button with its action refreshed.
    public let labelSignature: [String]
    /// The action, bound to the environment it was described in. Not
    /// compared: closures have no identity, so every narrow pass installs
    /// the latest one on the kept button (#72).
    public let action: () -> Void

    public init(title: String?, labelSignature: [String] = [], action: @escaping () -> Void) {
        self.title = title
        self.labelSignature = labelSignature
        self.action = action
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.title == rhs.title && lhs.labelSignature == rhs.labelSignature
    }
}

public struct Win32ColorDescriptor: Equatable {
    public let red: Double
    public let green: Double
    public let blue: Double
    public let opacity: Double
}

public struct Win32SliderDescriptor: Equatable {
    public let value: Double
    public let range: ClosedRange<Double>
    public let step: Double
    /// The binding, installed on a kept slider by every narrow pass. Not
    /// compared: bindings have no identity.
    public let binding: Binding<Double>?
    public let onEditingChanged: ((Bool) -> Void)?

    public init(value: Double, range: ClosedRange<Double>, step: Double,
                binding: Binding<Double>? = nil, onEditingChanged: ((Bool) -> Void)? = nil) {
        self.value = value
        self.range = range
        self.step = step
        self.binding = binding
        self.onEditingChanged = onEditingChanged
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.value == rhs.value && lhs.range == rhs.range && lhs.step == rhs.step
    }
}

public enum Win32AlignmentDescriptor: String, Equatable {
    case topLeading
    case top
    case topTrailing
    case leading
    case center
    case trailing
    case bottomLeading
    case bottom
    case bottomTrailing
}

public struct Win32PaddingDescriptor: Equatable {
    public let top: Int
    public let bottom: Int
    public let leading: Int
    public let trailing: Int
}

public struct Win32FrameDescriptor: Equatable {
    public let width: Double?
    public let height: Double?
    public let minWidth: Double?
    public let minHeight: Double?
    public let maxWidth: Double?
    public let maxHeight: Double?
    public let alignment: Win32AlignmentDescriptor
}

public struct Win32BorderDescriptor: Equatable {
    public let color: Win32ColorDescriptor
    public let width: Int
}

public struct Win32FontDescriptor: Equatable {
    public let font: Font
}

public enum Win32HorizontalAlignmentDescriptor: String, Equatable {
    case leading
    case center
    case trailing
}

public enum Win32VerticalAlignmentDescriptor: String, Equatable {
    case top
    case center
    case bottom
}

public struct Win32VStackDescriptor: Equatable {
    public let spacing: Int
    public let alignment: Win32HorizontalAlignmentDescriptor
}

public struct Win32HStackDescriptor: Equatable {
    public let spacing: Int
    public let alignment: Win32VerticalAlignmentDescriptor
}

public struct Win32ZStackDescriptor: Equatable {
    public let alignment: Win32AlignmentDescriptor
}

public enum Win32DescriptorProps: Equatable {
    case none
    case background(Win32ColorDescriptor)
    case border(Win32BorderDescriptor)
    case button(Win32ButtonDescriptor)
    /// `.buttonStyle()`: a change rebuilds, as styles are applied at creation.
    case buttonStyle(ButtonStyleType)
    /// A view with its own host: the signature of what its parent passes in.
    case childHost(String)
    /// `.disabled()`: a change rebuilds, as the subtree is disabled at creation.
    case disabled(Bool)
    case font(Win32FontDescriptor)
    case text(Win32TextDescriptor)
    case color(Win32ColorDescriptor)
    case frame(Win32FrameDescriptor)
    case foregroundColor(Win32ColorDescriptor)
    case hStack(Win32HStackDescriptor)
    case padding(Win32PaddingDescriptor)
    case slider(Win32SliderDescriptor)
    case vStack(Win32VStackDescriptor)
    case zStack(Win32ZStackDescriptor)
    /// `.accessibilityLabel(_:)` over its content (a composite node: it has
    /// no window of its own). The label can't be updated in place: a
    /// different one has no update intent, so the host rebuilds and the
    /// create path sets the new one.
    case accessibilityLabel(String)
    /// `.accessibilityIdentifier(_:)`, the same way.
    case accessibilityIdentifier(String)
    /// `.textSelection(_:)`: whether each Text below is selectable.
    case textSelection(Bool)
    /// `.interactiveDismissDisabled(_:)`: a changed value marks the content
    /// again, which an in-place update wouldn't.
    case interactiveDismissDisabled(Bool)
}

public struct Win32DescriptorNode: Equatable {
    public let kind: Win32DescriptorKind
    public let typeName: String
    public let props: Win32DescriptorProps
    public let children: [Win32DescriptorNode]
    /// Everything an undescribed leaf shows, as a value, where that is known
    /// (an `Image`'s source, a `Label`'s title and icon). See `winLeafValue`.
    public var leafValue: String?
    /// The child's path below its container (RFC #37): `.element(id)` for a
    /// `ForEach` row, `.branch` for a conditional's. Part of the node's
    /// identity, so a reorder isn't taken for an in-place update (#330).
    public var elementPath: ViewPath?

    public init(kind: Win32DescriptorKind,
                typeName: String,
                props: Win32DescriptorProps = .none,
                children: [Win32DescriptorNode] = []) {
        self.kind = kind
        self.typeName = typeName
        self.props = props
        self.children = children
    }
}

// MARK: - Child host boundaries

/// A view with its own host is described as one `.childHost` node, not by
/// its body: describing evaluates a fresh copy whose `@State` is detached
/// from the live one, so anything taken from it (a text, a button's
/// action, a slider's binding) would be wrong to apply to the child's
/// widgets. The child host updates itself when its own state changes.
///
/// What the parent passes in is compared instead (`winInputSignature`): a
/// different input has no update intent, so the parent takes a full
/// rebuild, which recreates the child with it. Inputs that can't be
/// compared make the node an opaque leaf, which rejects the narrow path.
func winDescribeChildHost<V: View>(_ view: V) -> Win32DescriptorNode {
    let typeName = String(reflecting: V.self)
    guard let inputs = winInputSignature(view) else {
        return Win32DescriptorNode(kind: .composite, typeName: typeName)
    }
    return Win32DescriptorNode(kind: .childHost, typeName: typeName, props: .childHost(inputs))
}

/// The stored properties a parent passes to a view, as a value, or nil if
/// one can't be compared: a closure (anywhere inside it), or an
/// `ObservedObject`. The view's own state is left out; an object is
/// recorded by identity.
func winInputSignature<V>(_ view: V) -> String? {
    var parts: [String] = []
    for child in Mirror(reflecting: view).children {
        let value = child.value
        // Its own state, and environment lookups, aren't inputs. A binding
        // reads and writes the parent's storage, which a narrow pass of the
        // parent keeps.
        if value is AnyStateStorageProvider || value is AnyObjectInjectionEnvironment { continue }
        let valueType = String(describing: type(of: value))
        if ["State<", "StateObject<", "FocusState<", "Environment<", "EnvironmentObject<", "Binding<"]
            .contains(where: valueType.hasPrefix) { continue }
        if valueType.hasPrefix("ObservedObject<") { return nil }
        if type(of: value) is AnyObject.Type {
            parts.append("\(child.label ?? "") \(valueType) @\(ObjectIdentifier(value as AnyObject))")
            continue
        }
        let described = String(reflecting: value)
        if valueType.contains("->") || described.contains("(Function)") { return nil }
        parts.append("\(child.label ?? "") \(described)")
    }
    return parts.joined(separator: "\n")
}

// MARK: - Button labels compared by value

/// Type names of a description's nodes, in order, with their child counts,
/// properties and recorded leaf values. A view with its own host is one
/// node (`.childHost`).
func winStructure(of node: Win32DescriptorNode) -> [String] {
    ["\(node.kind) \(node.typeName) \(node.children.count) \(node.props) \(node.leafValue ?? "")"]
        + node.children.flatMap(winStructure)
}

/// Whether every node can be updated in place or compared: no undescribed
/// leaf. Such a label stays a child of its button.
func winIsFullyDescribed(_ node: Win32DescriptorNode) -> Bool {
    if node.kind == .composite && node.children.isEmpty { return false }
    return node.children.allSatisfy(winIsFullyDescribed)
}

/// Whether everything a label shows is captured by `winStructure`, so it can
/// be compared by value and its HWNDs left out of slot capture. Not when it
/// contains a slider's binding or a button's action (not values), or an
/// undescribed leaf without a recorded value.
///
/// A view with its own host (`.childHost`) is compared by its inputs, which
/// its props record: what it shows also depends on its live state, but it
/// keeps that current itself (#78).
func winLabelIsComparedByValue(_ node: Win32DescriptorNode) -> Bool {
    if node.kind == .childHost { return true }
    if node.kind == .composite && node.children.isEmpty && node.leafValue == nil { return false }
    switch node.kind {
    case .slider, .button: return false
    default: return node.children.allSatisfy(winLabelIsComparedByValue)
    }
}

/// Everything an undescribed leaf shows, as a value, for the views where
/// that is known. A file is recorded by its path, so one changed on disk
/// under the same path isn't noticed.
func winLeafValue(_ view: some View) -> String? {
    if let label = view as? Label {
        return String(reflecting: (label.title, label.systemImage, label.imagePath))
    }
    guard let image = view as? Image else { return nil }
    switch image.source {
    case .systemName, .materialSymbol, .filePath:
        return String(reflecting: (image.source, image.scale, image.isResizable))
    case let .decoded(pixels, width, height, format):
        // Pixels by a hash of every byte: `Data.hashValue` covers only a
        // prefix. About 1 ms per 4 MB, on every describe (#78).
        var hasher = Hasher()
        pixels.withUnsafeBytes { hasher.combine(bytes: $0) }
        return String(reflecting: ("decoded", width, height, format, pixels.count,
                                   hasher.finalize(), image.scale, image.isResizable))
    }
}

/// Marks a custom-label button whose label is described by signature: its
/// HWNDs are left out of slot capture.
let buttonLabelBySignaturePropName: UnsafePointer<WCHAR> = {
    "SwiftUIButtonLabelBySignature".withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}()

/// How a custom button label is described: as children when fully
/// described, by signature when it can be compared by value, else as
/// children anyway, so an undescribed leaf rejects the narrow path.
func winDescribeButtonLabel<L: View>(_ label: L) -> (children: [Win32DescriptorNode], signature: [String]) {
    let described = winDescribeView(label)
    if !winIsFullyDescribed(described), winLabelIsComparedByValue(described) {
        return ([], winStructure(of: described))
    }
    return ([described], [])
}

/// Structural identity for the current descriptor-first scaffold.
/// This is intentionally position-based for now; keyed identity is a later step.
public struct Win32DescriptorIdentity: Equatable, Hashable {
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

public struct Win32IdentifiedDescriptorNode: Equatable {
    public let identity: Win32DescriptorIdentity
    public let descriptor: Win32DescriptorNode
    public let children: [Win32IdentifiedDescriptorNode]

    public init(identity: Win32DescriptorIdentity,
                descriptor: Win32DescriptorNode,
                children: [Win32IdentifiedDescriptorNode]) {
        self.identity = identity
        self.descriptor = descriptor
        self.children = children
    }
}

public struct Win32RetainedDescriptorNode: Equatable {
    public let identity: Win32DescriptorIdentity
    public let descriptor: Win32DescriptorNode
    public let children: [Win32RetainedDescriptorNode]

    public init(identity: Win32DescriptorIdentity,
                descriptor: Win32DescriptorNode,
                children: [Win32RetainedDescriptorNode]) {
        self.identity = identity
        self.descriptor = descriptor
        self.children = children
    }
}

public struct Win32RetainedExecutorNode: Equatable {
    public let identity: Win32DescriptorIdentity
    public let kind: Win32DescriptorKind
    public let lastDescriptor: Win32DescriptorNode
    public let nativeSlotID: Int?
    public let children: [Win32RetainedExecutorNode]

    public init(identity: Win32DescriptorIdentity,
                kind: Win32DescriptorKind,
                lastDescriptor: Win32DescriptorNode,
                nativeSlotID: Int? = nil,
                children: [Win32RetainedExecutorNode] = []) {
        self.identity = identity
        self.kind = kind
        self.lastDescriptor = lastDescriptor
        self.nativeSlotID = nativeSlotID
        self.children = children
    }
}

public enum Win32DescriptorMatchKind: Equatable {
    case reuse
    case replace
}

public struct Win32DescriptorMatch: Equatable {
    public let identity: Win32DescriptorIdentity
    public let kind: Win32DescriptorMatchKind
    public let oldDescriptor: Win32DescriptorNode?
    public let newDescriptor: Win32DescriptorNode
    public let children: [Win32DescriptorMatch]

    public init(identity: Win32DescriptorIdentity,
                kind: Win32DescriptorMatchKind,
                oldDescriptor: Win32DescriptorNode?,
                newDescriptor: Win32DescriptorNode,
                children: [Win32DescriptorMatch] = []) {
        self.identity = identity
        self.kind = kind
        self.oldDescriptor = oldDescriptor
        self.newDescriptor = newDescriptor
        self.children = children
    }
}

public enum Win32DescriptorPlanKind: Equatable {
    case create
    case reuse
    case update
    case replace
}

public enum Win32DescriptorUpdateIntent: Equatable {
    case none
    case backgroundColor
    case borderStyle
    case buttonTitle
    case colorFill
    case fontStyle
    case frameLayout
    case foregroundColor
    case hStackLayout
    case paddingLayout
    case sliderConfiguration
    case sliderValue
    case textContent
    case vStackLayout
    case zStackLayout
}

public struct Win32DescriptorPlan: Equatable {
    public let identity: Win32DescriptorIdentity
    public let kind: Win32DescriptorPlanKind
    public let updateIntent: Win32DescriptorUpdateIntent
    public let oldDescriptor: Win32DescriptorNode?
    public let newDescriptor: Win32DescriptorNode
    public let children: [Win32DescriptorPlan]

    public init(identity: Win32DescriptorIdentity,
                kind: Win32DescriptorPlanKind,
                updateIntent: Win32DescriptorUpdateIntent = .none,
                oldDescriptor: Win32DescriptorNode?,
                newDescriptor: Win32DescriptorNode,
                children: [Win32DescriptorPlan] = []) {
        self.identity = identity
        self.kind = kind
        self.updateIntent = updateIntent
        self.oldDescriptor = oldDescriptor
        self.newDescriptor = newDescriptor
        self.children = children
    }
}

public enum Win32ExecutorActionKind: Equatable {
    case create
    case keep
    case update
    case replace
}

public struct Win32ExecutorAction: Equatable {
    public let identity: Win32DescriptorIdentity
    public let kind: Win32ExecutorActionKind
    public let updateIntent: Win32DescriptorUpdateIntent
    public let previousDescriptor: Win32DescriptorNode?
    public let currentDescriptor: Win32DescriptorNode
    public let previousNode: Win32RetainedExecutorNode?
    public let resultingNode: Win32RetainedExecutorNode
    public let children: [Win32ExecutorAction]

    public init(identity: Win32DescriptorIdentity,
                kind: Win32ExecutorActionKind,
                updateIntent: Win32DescriptorUpdateIntent = .none,
                previousDescriptor: Win32DescriptorNode?,
                currentDescriptor: Win32DescriptorNode,
                previousNode: Win32RetainedExecutorNode?,
                resultingNode: Win32RetainedExecutorNode,
                children: [Win32ExecutorAction] = []) {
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

public enum Win32HookResultKind: Equatable {
    case created
    case updated
    case replaced
    case noOp
}

public struct Win32HookResult: Equatable {
    public let identity: Win32DescriptorIdentity
    public let kind: Win32HookResultKind
    public let updateIntent: Win32DescriptorUpdateIntent
    public let currentDescriptor: Win32DescriptorNode
    public let previousDescriptor: Win32DescriptorNode?
    public let mutationSucceeded: Bool
    public let children: [Win32HookResult]

    public init(identity: Win32DescriptorIdentity,
                kind: Win32HookResultKind,
                updateIntent: Win32DescriptorUpdateIntent = .none,
                currentDescriptor: Win32DescriptorNode,
                previousDescriptor: Win32DescriptorNode? = nil,
                mutationSucceeded: Bool = true,
                children: [Win32HookResult] = []) {
        self.identity = identity
        self.kind = kind
        self.updateIntent = updateIntent
        self.currentDescriptor = currentDescriptor
        self.previousDescriptor = previousDescriptor
        self.mutationSucceeded = mutationSucceeded
        self.children = children
    }
}

public protocol WinDescribable {
    func winDescribeNode() -> Win32DescriptorNode
}

/// Build a Win32-local descriptor tree without creating HWNDs.
public func winDescribeView<V: View>(_ view: V) -> Win32DescriptorNode {
    // A modifier over list content describes as its modified elements, as
    // it renders (#5).
    if isDistributedList(view) {
        return Win32DescriptorNode(
            kind: .composite,
            typeName: String(describing: type(of: view)),
            children: winDescribeElements(identifiedChildren(of: view))
        )
    }
    if let describable = view as? WinDescribable {
        return describable.winDescribeNode()
    }

    if view is MultiChildView {
        return Win32DescriptorNode(
            kind: .composite,
            typeName: String(describing: type(of: view)),
            children: winDescribeElements(identifiedChildren(of: view))
        )
    }

    if V.Body.self != Never.self {
        if hasReactiveProperties(view) {
            return winDescribeChildHost(view)
        }
        return winDescribeAnyView(view.body)
    }

    var leaf = Win32DescriptorNode(
        kind: .composite,
        typeName: String(describing: type(of: view))
    )
    leaf.leafValue = winLeafValue(view)
    return leaf
}

public func winDescribeAnyView(_ view: any View) -> Win32DescriptorNode {
    func describe<V: View>(_ value: V) -> Win32DescriptorNode { winDescribeView(value) }
    return describe(view)
}

public func winIdentifyDescriptorTree(_ descriptor: Win32DescriptorNode) -> Win32IdentifiedDescriptorNode {
    identifyDescriptorTree(descriptor, path: [], elements: [])
}

/// The descriptors of `elements`, each with its element path (#330).
func winDescribeElements(_ elements: [(path: ViewPath, view: any View)]) -> [Win32DescriptorNode] {
    elements.map { element in
        var node = winDescribeAnyView(element.view)
        node.elementPath = element.path
        return node
    }
}

/// The descriptors of a container's `content`, as `winRenderChildren`
/// renders it (`layoutElements(of:)`), each with its element path (#330).
func winDescribeContainerContent(_ content: any View) -> [Win32DescriptorNode] {
    winDescribeElements(layoutElements(of: content) ?? [(ViewPath([.child(0)]), content)])
}

public func winRetainDescriptorTree(_ node: Win32IdentifiedDescriptorNode) -> Win32RetainedDescriptorNode {
    Win32RetainedDescriptorNode(
        identity: node.identity,
        descriptor: node.descriptor,
        children: node.children.map(winRetainDescriptorTree)
    )
}

public func winMakeExecutorTree(from node: Win32IdentifiedDescriptorNode,
                                nativeSlotID: Int? = nil) -> Win32RetainedExecutorNode {
    Win32RetainedExecutorNode(
        identity: node.identity,
        kind: node.descriptor.kind,
        lastDescriptor: node.descriptor,
        nativeSlotID: nativeSlotID,
        children: node.children.map { winMakeExecutorTree(from: $0, nativeSlotID: nil) }
    )
}

public func winCaptureSupportedNativeSlots(from hwndRoot: HWND,
                                           descriptorRoot: Win32IdentifiedDescriptorNode,
                                           executorRoot: Win32RetainedExecutorNode) -> Win32RetainedExecutorNode {
    let supportedDescriptors = winCollectSupportedLeafDescriptors(from: descriptorRoot)
    var supportedWindows: [HWND] = []
    winCollectSupportedHostedWindows(from: hwndRoot, into: &supportedWindows)

    guard supportedDescriptors.count == supportedWindows.count else {
        return executorRoot
    }

    var slotsByIdentity: [Win32DescriptorIdentity: Int] = [:]
    for (descriptorEntry, hwnd) in zip(supportedDescriptors, supportedWindows) {
        guard winHostedNodeKind(for: descriptorEntry.kind) == hostedNodeKind(of: hwnd) else {
            return executorRoot
        }
        slotsByIdentity[descriptorEntry.identity] = winNativeSlotID(for: hwnd)
    }

    return winAssignNativeSlots(executorRoot, slotsByIdentity: slotsByIdentity)
}

public func winCanApplyTextColorHostMutation(plan: Win32DescriptorPlan) -> Bool {
    switch plan.kind {
    case .create, .replace:
        return false
    case .reuse:
        // Reject opaque composites with no described children — can't prove
        // nothing changed inside them (matching GTK4 pattern)
        if plan.newDescriptor.kind == .composite && plan.children.isEmpty {
            return false
        }
        return plan.children.allSatisfy(winCanApplyTextColorHostMutation)
    case .update:
        // Host gate stays narrow: textContent, colorFill, buttonTitle and
        // sliderValue only. Other intents (sliderConfiguration, paddingLayout,
        // fontStyle) are recognized by the descriptor layer but NOT eligible
        // for the narrow mutation path until real Win32 mutation hooks exist
        // for them.
        guard plan.updateIntent == .textContent || plan.updateIntent == .colorFill
                || plan.updateIntent == .buttonTitle || plan.updateIntent == .sliderValue else {
            return false
        }
        return plan.children.allSatisfy(winCanApplyTextColorHostMutation)
    }
}

/// Compare a retained descriptor tree against a newly described tree.
/// Current rule: reuse requires the same structural position, kind, type,
/// and child count. This is intentionally strict until keyed identity exists.
public func winMatchDescriptorTree(old: Win32RetainedDescriptorNode,
                                   new: Win32IdentifiedDescriptorNode) -> Win32DescriptorMatch {
    guard canReuseDescriptorNode(old: old, new: new) else {
        return Win32DescriptorMatch(
            identity: new.identity,
            kind: .replace,
            oldDescriptor: old.descriptor,
            newDescriptor: new.descriptor
        )
    }

    return Win32DescriptorMatch(
        identity: new.identity,
        kind: .reuse,
        oldDescriptor: old.descriptor,
        newDescriptor: new.descriptor,
        children: zip(old.children, new.children).map(winMatchDescriptorTree)
    )
}

/// Convert retained/new descriptor trees into explicit create/update/reuse/replace
/// decisions without touching runtime Win32 rebuild behavior yet.
public func winPlanDescriptorTree(old: Win32RetainedDescriptorNode?,
                                  new: Win32IdentifiedDescriptorNode) -> Win32DescriptorPlan {
    guard let old else {
        return Win32DescriptorPlan(
            identity: new.identity,
            kind: .create,
            updateIntent: .none,
            oldDescriptor: nil,
            newDescriptor: new.descriptor,
            children: new.children.map { winPlanDescriptorTree(old: nil, new: $0) }
        )
    }

    guard canReuseDescriptorNode(old: old, new: new) else {
        return Win32DescriptorPlan(
            identity: new.identity,
            kind: .replace,
            updateIntent: .none,
            oldDescriptor: old.descriptor,
            newDescriptor: new.descriptor,
            children: new.children.map { winPlanDescriptorTree(old: nil, new: $0) }
        )
    }

    let childPlans = zip(old.children, new.children).map { oldChild, newChild in
        winPlanDescriptorTree(old: oldChild, new: newChild)
    }
    let localKind: Win32DescriptorPlanKind = old.descriptor.props == new.descriptor.props ? .reuse : .update
    let updateIntent: Win32DescriptorUpdateIntent =
        localKind == .update ? winUpdateIntent(old: old.descriptor, new: new.descriptor) : .none

    return Win32DescriptorPlan(
        identity: new.identity,
        kind: localKind,
        updateIntent: updateIntent,
        oldDescriptor: old.descriptor,
        newDescriptor: new.descriptor,
        children: childPlans
    )
}

/// Convert a descriptor plan into backend-local executor actions and an updated
/// retained executor tree. This remains pure data; no HWND work happens here.
public func winExecuteDescriptorPlan(old: Win32RetainedExecutorNode?,
                                     plan: Win32DescriptorPlan) -> Win32ExecutorAction {
    switch plan.kind {
    case .create:
        let childActions = plan.children.map { childPlan in
            winExecuteDescriptorPlan(old: nil, plan: childPlan)
        }
        let resultingNode = Win32RetainedExecutorNode(
            identity: plan.identity,
            kind: plan.newDescriptor.kind,
            lastDescriptor: plan.newDescriptor,
            nativeSlotID: nil,
            children: childActions.map(\.resultingNode)
        )
        return Win32ExecutorAction(
            identity: plan.identity,
            kind: .create,
            previousDescriptor: nil,
            currentDescriptor: plan.newDescriptor,
            previousNode: nil,
            resultingNode: resultingNode,
            children: childActions
        )

    case .replace:
        let childActions = plan.children.map { childPlan in
            winExecuteDescriptorPlan(old: nil, plan: childPlan)
        }
        let resultingNode = Win32RetainedExecutorNode(
            identity: plan.identity,
            kind: plan.newDescriptor.kind,
            lastDescriptor: plan.newDescriptor,
            nativeSlotID: nil,
            children: childActions.map(\.resultingNode)
        )
        return Win32ExecutorAction(
            identity: plan.identity,
            kind: .replace,
            previousDescriptor: old?.lastDescriptor ?? plan.oldDescriptor,
            currentDescriptor: plan.newDescriptor,
            previousNode: old,
            resultingNode: resultingNode,
            children: childActions
        )

    case .reuse, .update:
        let childActions = zip(old?.children ?? [], plan.children).map { oldChild, childPlan in
            winExecuteDescriptorPlan(old: oldChild, plan: childPlan)
        }
        let resultingNode = Win32RetainedExecutorNode(
            identity: plan.identity,
            kind: plan.newDescriptor.kind,
            lastDescriptor: plan.newDescriptor,
            nativeSlotID: old?.nativeSlotID,
            children: childActions.map(\.resultingNode)
        )
        return Win32ExecutorAction(
            identity: plan.identity,
            kind: plan.kind == .update ? .update : .keep,
            updateIntent: plan.updateIntent,
            previousDescriptor: old?.lastDescriptor ?? plan.oldDescriptor,
            currentDescriptor: plan.newDescriptor,
            previousNode: old,
            resultingNode: resultingNode,
            children: childActions
        )
    }
}

/// Dispatch backend-local executor actions into Win32-specific hook results.
/// This remains detached from live HWND mutation; the hook layer is descriptive.
public func winApplyHook(action: Win32ExecutorAction) -> Win32HookResult {
    winApplyHook(action: action, performMutation: false)
}

/// Apply hook dispatch and perform the narrow set of real Win32 mutations that
/// are explicitly implemented for this isolated slice.
/// Validate that all update actions have live native HWNDs before mutation.
/// Mirrors GTK4's gtkAllSlotsValid — prevents writing to destroyed HWNDs.
public func winAllSlotsValid(action: Win32ExecutorAction) -> Bool {
    // A kept button or slider always needs its slot: its action or binding
    // is refreshed on every narrow pass, and without the slot it would keep
    // a stale one.
    let refreshesInPlace = action.currentDescriptor.kind == .button
        || action.currentDescriptor.kind == .slider
    let needsSlot: Bool
    switch action.kind {
    case .update:
        needsSlot = action.updateIntent == .textContent || action.updateIntent == .colorFill
            || refreshesInPlace
    case .keep:
        needsSlot = refreshesInPlace
    case .create, .replace:
        needsSlot = false
    }
    if needsSlot {
        guard let slotID = action.resultingNode.nativeSlotID ?? action.previousNode?.nativeSlotID,
              let hwnd = HWND(bitPattern: slotID),
              IsWindow(hwnd) else {
            return false
        }
    }
    return action.children.allSatisfy(winAllSlotsValid)
}

public func winApplyHookMutation(action: Win32ExecutorAction) -> Win32HookResult {
    winApplyHook(action: action, performMutation: true)
}

public func winHookMutationSucceeded(_ result: Win32HookResult) -> Bool {
    result.mutationSucceeded && result.children.allSatisfy(winHookMutationSucceeded)
}

public func winNativeSlotID(for hwnd: HWND) -> Int {
    Int(bitPattern: hwnd)
}

public func winSetTextContent(hwnd: HWND, text: String) -> Bool {
    let wideText = Array(text.utf16) + [0]
    let result = wideText.withUnsafeBufferPointer { buffer in
        SetWindowTextW(hwnd, buffer.baseAddress)
    }
    return result
}

public func winSetTextContent(nativeSlotID: Int, text: String) -> Bool {
    guard let hwnd = HWND(bitPattern: nativeSlotID) else { return false }
    return winSetTextContent(hwnd: hwnd, text: text)
}

/// Set a `Text` control's content in place and, when that changes its
/// natural size, resize it and lay out the containers above it again (#71).
func winUpdateTextContent(nativeSlotID: Int, text: String) -> Bool {
    guard let hwnd = HWND(bitPattern: nativeSlotID) else { return false }
    guard hostedNodeKind(of: hwnd) == .text else {
        return winSetTextContent(hwnd: hwnd, text: text)
    }
    var buffer = [WCHAR](repeating: 0, count: 512)
    GetWindowTextW(hwnd, &buffer, Int32(buffer.count))
    let oldNatural = winTextControlNaturalSize(hwnd, text: String(decodingCString: buffer, as: UTF16.self))
    guard winSetTextContent(hwnd: hwnd, text: text) else { return false }
    let newNatural = winTextControlNaturalSize(hwnd, text: text)
    if newNatural != oldNatural {
        winPropagateNaturalSize(of: hwnd, to: newNatural)
    }
    return true
}

private func winApplyHook(action: Win32ExecutorAction,
                          performMutation: Bool) -> Win32HookResult {
    switch action.kind {
    case .create:
        return winApplyCreateHook(action: action, performMutation: performMutation)
    case .keep:
        return winApplyKeepHook(action: action, performMutation: performMutation)
    case .update:
        switch action.updateIntent {
        case .backgroundColor:
            return winApplyBackgroundColorHook(action: action, performMutation: performMutation)
        case .borderStyle:
            return winApplyBorderStyleHook(action: action, performMutation: performMutation)
        case .colorFill:
            return winApplyColorFillHook(action: action, performMutation: performMutation)
        case .frameLayout:
            return winApplyFrameLayoutHook(action: action, performMutation: performMutation)
        case .foregroundColor:
            return winApplyForegroundColorHook(action: action, performMutation: performMutation)
        case .hStackLayout:
            return winApplyHStackLayoutHook(action: action, performMutation: performMutation)
        case .paddingLayout:
            return winApplyPaddingLayoutHook(action: action, performMutation: performMutation)
        case .sliderConfiguration:
            return winApplySliderConfigurationHook(action: action, performMutation: performMutation)
        case .sliderValue:
            return winApplySliderValueHook(action: action, performMutation: performMutation)
        case .textContent:
            return winApplyTextContentHook(action: action, performMutation: performMutation)
        case .buttonTitle:
            return winApplyKeepHook(action: action, performMutation: performMutation)
        case .vStackLayout:
            return winApplyVStackLayoutHook(action: action, performMutation: performMutation)
        case .zStackLayout:
            return winApplyZStackLayoutHook(action: action, performMutation: performMutation)
        case .fontStyle:
            return winApplyFontStyleHook(action: action, performMutation: performMutation)
        case .none:
            return winApplyKeepHook(action: action, performMutation: performMutation)
        }
    case .replace:
        return winApplyReplaceHook(action: action, performMutation: performMutation)
    }
}

public func winColorDescriptor(_ color: Color) -> Win32ColorDescriptor {
    Win32ColorDescriptor(
        red: color.red,
        green: color.green,
        blue: color.blue,
        opacity: color.alpha
    )
}

public func winAlignmentDescriptor(_ alignment: Alignment) -> Win32AlignmentDescriptor {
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

public func winHorizontalAlignmentDescriptor(_ alignment: HorizontalAlignment) -> Win32HorizontalAlignmentDescriptor {
    switch alignment {
    case .leading: return .leading
    case .center: return .center
    case .trailing: return .trailing
    }
}

public func winVerticalAlignmentDescriptor(_ alignment: VerticalAlignment) -> Win32VerticalAlignmentDescriptor {
    switch alignment {
    case .top: return .top
    case .center: return .center
    case .bottom: return .bottom
    }
}

private func identifyDescriptorTree(_ descriptor: Win32DescriptorNode,
                                    path: [Int],
                                    elements: [ViewPath?]) -> Win32IdentifiedDescriptorNode {
    Win32IdentifiedDescriptorNode(
        identity: Win32DescriptorIdentity(path: path, elements: elements),
        descriptor: descriptor,
        children: descriptor.children.enumerated().map { index, child in
            identifyDescriptorTree(child, path: path + [index], elements: elements + [child.elementPath])
        }
    )
}

private func winCollectSupportedLeafDescriptors(
    from node: Win32IdentifiedDescriptorNode
) -> [(identity: Win32DescriptorIdentity, kind: Win32DescriptorKind)] {
    var result: [(identity: Win32DescriptorIdentity, kind: Win32DescriptorKind)] = []
    if winHostedNodeKind(for: node.descriptor.kind) != nil {
        result.append((identity: node.identity, kind: node.descriptor.kind))
    }
    for child in node.children {
        result.append(contentsOf: winCollectSupportedLeafDescriptors(from: child))
    }
    return result
}

private func winCollectSupportedHostedWindows(from hwnd: HWND, into result: inout [HWND]) {
    if winSupportsNativeSlotCapture(hostedNodeKind(of: hwnd)) {
        result.append(hwnd)
    }
    // A label described by signature has no descriptors for its HWNDs, and
    // neither does a child host (`.childHost`), which updates itself.
    if GetPropW(hwnd, buttonLabelBySignaturePropName) != nil { return }
    if hostedNodeKind(of: hwnd) == .hostContainer { return }

    var child = GetWindow(hwnd, UINT(GW_CHILD))
    while let current = child {
        winCollectSupportedHostedWindows(from: current, into: &result)
        child = GetWindow(current, UINT(GW_HWNDNEXT))
    }
}

private func winAssignNativeSlots(_ node: Win32RetainedExecutorNode,
                                  slotsByIdentity: [Win32DescriptorIdentity: Int]) -> Win32RetainedExecutorNode {
    Win32RetainedExecutorNode(
        identity: node.identity,
        kind: node.kind,
        lastDescriptor: node.lastDescriptor,
        nativeSlotID: slotsByIdentity[node.identity],
        children: node.children.map { winAssignNativeSlots($0, slotsByIdentity: slotsByIdentity) }
    )
}

private func winHostedNodeKind(for descriptorKind: Win32DescriptorKind) -> Win32HostedNodeKind? {
    switch descriptorKind {
    case .text:
        return .text
    case .color:
        return .color
    case .button:
        return .button
    case .slider:
        return .slider
    default:
        return nil
    }
}

private func winSupportsNativeSlotCapture(_ kind: Win32HostedNodeKind) -> Bool {
    switch kind {
    case .text, .color, .button, .slider:
        return true
    default:
        return false
    }
}

private func canReuseDescriptorNode(old: Win32RetainedDescriptorNode,
                                    new: Win32IdentifiedDescriptorNode) -> Bool {
    let sameIdentity = old.identity == new.identity
    let sameNodeType = old.descriptor.kind == new.descriptor.kind
    let sameChildCount = old.children.count == new.children.count
    return sameIdentity && sameNodeType && sameChildCount
}

private func winUpdateIntent(old: Win32DescriptorNode,
                             new: Win32DescriptorNode) -> Win32DescriptorUpdateIntent {
    guard old.kind == new.kind else { return .none }

    switch new.kind {
    case .background:
        return .backgroundColor
    case .border:
        return .borderStyle
    case .button:
        // A label described by signature can't be updated in place: a
        // different one has no intent, which the host gate rejects.
        guard case let .button(oldButton) = old.props,
              case let .button(newButton) = new.props,
              oldButton.labelSignature == newButton.labelSignature else { return .none }
        return .buttonTitle
    case .buttonStyle, .disabled:
        // Applied when the content is created; no in-place update yet.
        return .none
    case .childHost:
        // New inputs can't be handed to the live child host; the parent
        // rebuilds, recreating it with them.
        return .none
    case .color:
        return .colorFill
    case .frame:
        return .frameLayout
    case .foregroundColor:
        return .foregroundColor
    case .hStack:
        return .hStackLayout
    case .padding:
        return .paddingLayout
    case .slider:
        guard case let .slider(oldSlider) = old.props,
              case let .slider(newSlider) = new.props else {
            return .sliderConfiguration
        }
        return oldSlider.range == newSlider.range && oldSlider.step == newSlider.step
            ? .sliderValue
            : .sliderConfiguration
    case .text:
        return .textContent
    case .vStack:
        return .vStackLayout
    case .zStack:
        return .zStackLayout
    case .composite:
        return .none
    case .divider:
        return .none
    case .font:
        return .fontStyle
    case .spacer:
        return .none
    }
}

private func winApplyCreateHook(action: Win32ExecutorAction,
                                performMutation: Bool) -> Win32HookResult {
    let childResults = action.children.map { winApplyHook(action: $0, performMutation: performMutation) }
    return Win32HookResult(
        identity: action.identity,
        kind: .created,
        currentDescriptor: action.currentDescriptor,
        mutationSucceeded: childResults.allSatisfy(winHookMutationSucceeded),
        children: childResults
    )
}

private func winApplyKeepHook(action: Win32ExecutorAction,
                              performMutation: Bool) -> Win32HookResult {
    // A kept button gets its current title and action (#72); a kept slider
    // its binding and, unless it's being dragged, its value.
    var refreshed = true
    let slot = action.resultingNode.nativeSlotID.flatMap { HWND(bitPattern: $0) }
    if performMutation, case let .button(button) = action.currentDescriptor.props {
        refreshed = slot.map { winRefreshButton($0, title: button.title, action: button.action) } ?? false
    }
    if performMutation, case let .slider(slider) = action.currentDescriptor.props {
        refreshed = slot.map { winRefreshSlider($0, value: slider.value, binding: slider.binding, onEditingChanged: slider.onEditingChanged) } ?? false
    }
    let childResults = action.children.map { winApplyHook(action: $0, performMutation: performMutation) }
    let isButtonTitleUpdate = action.kind == .update && action.updateIntent == .buttonTitle
    return Win32HookResult(
        identity: action.identity,
        kind: isButtonTitleUpdate ? .updated : .noOp,
        updateIntent: isButtonTitleUpdate ? .buttonTitle : .none,
        currentDescriptor: action.currentDescriptor,
        previousDescriptor: action.previousDescriptor,
        mutationSucceeded: refreshed && childResults.allSatisfy(winHookMutationSucceeded),
        children: childResults
    )
}

private func winApplyReplaceHook(action: Win32ExecutorAction,
                                 performMutation: Bool) -> Win32HookResult {
    let childResults = action.children.map { winApplyHook(action: $0, performMutation: performMutation) }
    return Win32HookResult(
        identity: action.identity,
        kind: .replaced,
        currentDescriptor: action.currentDescriptor,
        previousDescriptor: action.previousDescriptor,
        mutationSucceeded: childResults.allSatisfy(winHookMutationSucceeded),
        children: childResults
    )
}

private func winApplyTextContentHook(action: Win32ExecutorAction,
                                     performMutation: Bool) -> Win32HookResult {
    var mutationSucceeded = true
    if performMutation,
       case let .text(textDescriptor) = action.currentDescriptor.props,
       let nativeSlotID = action.resultingNode.nativeSlotID ?? action.previousNode?.nativeSlotID {
        mutationSucceeded = winUpdateTextContent(nativeSlotID: nativeSlotID, text: textDescriptor.content)
    } else if performMutation {
        mutationSucceeded = false
    }
    return winUpdatedHookResult(
        action: action,
        intent: .textContent,
        performMutation: performMutation,
        mutationSucceeded: mutationSucceeded
    )
}

private func winApplyColorFillHook(action: Win32ExecutorAction,
                                   performMutation: Bool) -> Win32HookResult {
    var mutationSucceeded = true
    if performMutation,
       case let .color(colorDescriptor) = action.currentDescriptor.props,
       let nativeSlotID = action.resultingNode.nativeSlotID ?? action.previousNode?.nativeSlotID {
        mutationSucceeded = winSetColorFill(nativeSlotID: nativeSlotID, color: colorDescriptor)
    } else if performMutation {
        mutationSucceeded = false
    }
    return winUpdatedHookResult(
        action: action,
        intent: .colorFill,
        performMutation: performMutation,
        mutationSucceeded: mutationSucceeded
    )
}

private func winApplySliderValueHook(action: Win32ExecutorAction,
                                     performMutation: Bool) -> Win32HookResult {
    var mutationSucceeded = true
    if performMutation {
        if case let .slider(slider) = action.currentDescriptor.props,
           let slotID = action.resultingNode.nativeSlotID ?? action.previousNode?.nativeSlotID,
           let hwnd = HWND(bitPattern: slotID) {
            mutationSucceeded = winRefreshSlider(hwnd, value: slider.value, binding: slider.binding,
                                             onEditingChanged: slider.onEditingChanged)
        } else {
            mutationSucceeded = false
        }
    }
    return winUpdatedHookResult(
        action: action,
        intent: .sliderValue,
        performMutation: performMutation,
        mutationSucceeded: mutationSucceeded
    )
}

private func winApplySliderConfigurationHook(action: Win32ExecutorAction,
                                             performMutation: Bool) -> Win32HookResult {
    winUpdatedHookResult(action: action, intent: .sliderConfiguration, performMutation: performMutation)
}

private func winApplyFrameLayoutHook(action: Win32ExecutorAction,
                                     performMutation: Bool) -> Win32HookResult {
    winUpdatedHookResult(action: action, intent: .frameLayout, performMutation: performMutation)
}

private func winApplyHStackLayoutHook(action: Win32ExecutorAction,
                                      performMutation: Bool) -> Win32HookResult {
    winUpdatedHookResult(action: action, intent: .hStackLayout, performMutation: performMutation)
}

private func winApplyVStackLayoutHook(action: Win32ExecutorAction,
                                      performMutation: Bool) -> Win32HookResult {
    winUpdatedHookResult(action: action, intent: .vStackLayout, performMutation: performMutation)
}

private func winApplyZStackLayoutHook(action: Win32ExecutorAction,
                                      performMutation: Bool) -> Win32HookResult {
    winUpdatedHookResult(action: action, intent: .zStackLayout, performMutation: performMutation)
}

private func winApplyPaddingLayoutHook(action: Win32ExecutorAction,
                                       performMutation: Bool) -> Win32HookResult {
    winUpdatedHookResult(action: action, intent: .paddingLayout, performMutation: performMutation)
}

private func winApplyFontStyleHook(action: Win32ExecutorAction,
                                    performMutation: Bool) -> Win32HookResult {
    winUpdatedHookResult(action: action, intent: .fontStyle, performMutation: performMutation)
}

private func winApplyBackgroundColorHook(action: Win32ExecutorAction,
                                         performMutation: Bool) -> Win32HookResult {
    winUpdatedHookResult(action: action, intent: .backgroundColor, performMutation: performMutation)
}

private func winApplyForegroundColorHook(action: Win32ExecutorAction,
                                         performMutation: Bool) -> Win32HookResult {
    winUpdatedHookResult(action: action, intent: .foregroundColor, performMutation: performMutation)
}

private func winApplyBorderStyleHook(action: Win32ExecutorAction,
                                     performMutation: Bool) -> Win32HookResult {
    winUpdatedHookResult(action: action, intent: .borderStyle, performMutation: performMutation)
}

private func winUpdatedHookResult(action: Win32ExecutorAction,
                                  intent: Win32DescriptorUpdateIntent,
                                  performMutation: Bool,
                                  mutationSucceeded: Bool = true) -> Win32HookResult {
    let childResults = action.children.map { winApplyHook(action: $0, performMutation: performMutation) }
    return Win32HookResult(
        identity: action.identity,
        kind: .updated,
        updateIntent: intent,
        currentDescriptor: action.currentDescriptor,
        previousDescriptor: action.previousDescriptor,
        mutationSucceeded: mutationSucceeded && childResults.allSatisfy(winHookMutationSucceeded),
        children: childResults
    )
}
