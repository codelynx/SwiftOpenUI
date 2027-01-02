import Foundation
import SwiftOpenUI
import CGTK

// MARK: - Custom views with several views in their body
//
// `HStack { Two(); c }`, with two views in Two's body, lays out three views
// (docs/proposals/multi-view-bodies.md). Such a view is split: it has no
// widget and no host of its own. Its state is kept by its identity in the
// pass of the host being built, which rebuilds when the state changes.

/// The views `view` contributes to a container; nil when it's a single view.
/// This evaluates the bodies of the views it splits, so call it once per
/// render, and render what it returns.
func gtkLayoutElements(of view: any View, keepingRows: Bool = false) -> [(path: ViewPath, view: any View)]? {
    gtkTrackOwnReads { layoutElements(of: view, keepingRows: keepingRows, bodies: gtkBody) }
}

/// Render each of `elements` inside its path, so its identity survives an
/// `if` above it showing or hiding (#173).
func gtkRenderElements(_ elements: [(path: ViewPath, view: any View)]) -> [OpaquePointer] {
    elements.map { element in gtkRenderElement(at: element.path) { gtkRenderAnyView(element.view) } }
}

/// The body of a custom view that is split, with its state restored; nil for
/// a view that GTK4 or the app draws, which is one view. Called at the view's
/// path, in the pass of the host whose content it joins.
func gtkBody(of view: any View) -> (any View)? {
    func body<V: View>(_ view: V) -> (any View)? {
        guard !gtkIsDrawn(view) else { return nil }
        if hasReactiveProperties(view) {
            // Without a host around it nothing would update it: it stays one
            // view, with a host of its own.
            guard let host = GTKViewHost.hostAround else { return nil }
            gtkCurrentPassLifecycle()?.adoptSplitChild(view)
            installState(view, host: host)
        }
        return view.body
    }
    return body(view)
}

private func gtkIsDrawn(_ view: any View) -> Bool {
    view is GTKRenderable || view is GTKMultiChildRenderable
}

/// Whether `view` contributes a list of views, by its type: evaluates no body.
func gtkIsList(_ view: any View) -> Bool {
    var isSplit = false
    let elements = layoutElements(of: view) { custom in
        if !gtkIsDrawn(custom) { isSplit = true }
        return nil
    }
    return elements != nil || isSplit
}

/// Whether what `view` is can't be told from its type: an `AnyView`, also
/// under modifiers.
func gtkIsErased(_ view: any View) -> Bool {
    if view is any TransparentMultiChildView { return false }
    if view is AnyView { return true }
    if let modifier = view as? any _DistributableModifierView { return gtkIsErased(modifier._distributableContent) }
    if let style = view as? any _DistributableStyleView { return gtkIsErased(style._styledContent) }
    return false
}

/// A view that stands for another one: `AnyView`, a custom modifier's
/// `content`.
protocol GTKWrapperView { var gtkWrappedView: any View { get } }
extension AnyView: GTKWrapperView { var gtkWrappedView: any View { wrapped } }
extension _ViewModifierContent: GTKWrapperView { var gtkWrappedView: any View { wrapped.wrapped } }

/// Render `view` as the content of a window or a pushed page: something to
/// render with no host around it. It gets a host, so that the views split
/// in it can update.
func gtkRenderRoot<V: View>(_ view: V) -> OpaquePointer {
    // A view with state gets its own.
    if GTKViewHost.hostAround != nil || (!gtkIsDrawn(view) && hasReactiveProperties(view)) {
        return gtkRenderView(view)
    }
    let host = GTKViewHost(buildBody: gtkWithStackAndColorAround { gtkRenderView(view) })
    host.tracksOwnReads = true
    host.describeBody = { gtkDescribeView(view) }
    return gtkBuildNewHost(host)
}

/// `build` for a host that rebuilds on its own, later: with the navigation
/// stack and the shapes' color that are around it now, so that its links still
/// open pages. Its host keeps the environment.
func gtkWithStackAndColorAround(_ build: @escaping () -> OpaquePointer) -> () -> OpaquePointer {
    let foreground = _gtkCurrentForegroundColor
    return { [weak navigation = getCurrentNavigationContext()] in
        let previousForeground = _gtkCurrentForegroundColor
        let previousNavigation = getCurrentNavigationContext()
        gtkSetCurrentForegroundColor(foreground)
        setCurrentNavigationContext(navigation)
        defer {
            gtkSetCurrentForegroundColor(previousForeground)
            setCurrentNavigationContext(previousNavigation)
        }
        return build()
    }
}

// MARK: - Describing

/// Whose split views are described now.
///
/// A description is made from a new copy of the host's body, outside a pass.
/// A split view with state is described from the view the last pass kept, not
/// from the copy: so its description shows its current state, and a button in
/// it changes that state.
final class GTKDescribing {
    /// The described host's; nil inside a view with a host of its own, which
    /// is described from a copy as a whole (`GTK4DescriptorNode.holdsState`).
    let lifecycle: GTKLifecycle?
    /// A split view was described with its initial state.
    private(set) var usedInitialState = false
    /// That state was made for the copy, and so may be a model in it.
    private var madeState = false
    private static var current: GTKDescribing?

    private init(_ lifecycle: GTKLifecycle?) { self.lifecycle = lifecycle }

    /// Whether the view described now is in another host than the described
    /// one: a view of a new copy, not of the one shown.
    static var isInsideOtherHost: Bool { current.map { $0.lifecycle == nil } ?? false }

    /// Describe a host's content.
    static func content(of lifecycle: GTKLifecycle, _ describe: () -> GTK4DescriptorNode) -> GTK4DescriptorNode {
        // For the paths, as in the host's pass. Nothing is recorded in it.
        let paths = ViewPassRecorder()
        paths.beginPass()
        defer { paths.cancelPass() }
        return with(GTKDescribing(lifecycle), describe)
    }

    /// Describe what is in a view with a host of its own.
    static func insideOtherHost(_ describe: () -> GTK4DescriptorNode) -> GTK4DescriptorNode {
        let describing = GTKDescribing(nil)
        var node = with(describing, describe)
        if describing.usedInitialState { node.holdsState = true }
        if describing.madeState { node.removeModels() }
        return node
    }

    private static func with(_ describing: GTKDescribing, _ describe: () -> GTK4DescriptorNode) -> GTK4DescriptorNode {
        let previous = current
        current = describing
        defer { current = previous }
        return describe()
    }

    /// The body to describe for a split view. See `gtkBody(of:)`.
    static func body(of view: any View) -> (any View)? {
        func body<V: View>(_ view: V) -> (any View)? {
            guard !gtkIsDrawn(view) else { return nil }
            guard gtkViewHoldsState(view) else { return view.body }
            guard let lifecycle = current?.lifecycle else {
                current?.usedInitialState = true
                if gtkViewMakesState(view) { current?.madeState = true }
                return view.body
            }
            let identity = ViewIdentity(path: currentViewPath, type: V.self)
            guard let kept = lifecycle.children[identity]?.splitView as? V, gtkHaveSameInputs(kept, view) else {
                return GTKUndescribedView()
            }
            return kept.body
        }
        return body(view)
    }
}

/// Stands for views whose description isn't known, so that the host
/// rebuilds: a split view with state that got new inputs, or inputs that
/// can't be compared (a closure, a `Binding`).
private struct GTKUndescribedView: View, PrimitiveView {
    typealias Body = Never
    var body: Never { fatalError("never rendered") }
}

/// The views `view` contributes to a container's description.
func gtkDescribedElements(of view: any View) -> [(path: ViewPath, view: any View)]? {
    gtkTrackOwnReads { layoutElements(of: view, bodies: GTKDescribing.body) }
}

// MARK: - Comparing inputs

/// Whether two views of one type were given the same values. False when that
/// isn't known. What a view owns or finds itself, its `@State` or its
/// environment, isn't an input.
func gtkHaveSameInputs<V: View>(_ a: V, _ b: V) -> Bool {
    gtkSameChildren(a, b)
}

private func gtkSameChildren(_ a: Any, _ b: Any) -> Bool {
    let a = Array(Mirror(reflecting: a).children), b = Array(Mirror(reflecting: b).children)
    return a.count == b.count && zip(a, b).allSatisfy { $0.label == $1.label && gtkIsSame($0.value, $1.value) }
}

private func gtkIsSame(_ a: Any, _ b: Any) -> Bool {
    let type = type(of: a)
    guard type == Swift.type(of: b) else { return false }
    // Key paths are the only objects compared by value: two models may be
    // equal, but only one is observed.
    if let a = a as? AnyKeyPath, let b = b as? AnyKeyPath { return a == b }
    if type is AnyClass { return a as AnyObject === b as AnyObject }
    if let a = a as? AnyStateStorageProvider, let b = b as? AnyStateStorageProvider {
        guard let object = a.anyStorage as? GTKObjectInput else { return true }
        return object.gtkObject === (b.anyStorage as? GTKObjectInput)?.gtkObject
    }
    if a is GTKEnvironmentInput {
        // By key path. An object is looked up by its type, the same in both.
        let a = Mirror(reflecting: a).children.first?.value, b = Mirror(reflecting: b).children.first?.value
        guard let a, let b else { return false }
        return Mirror(reflecting: a).children.first?.label == "injectedObject" || gtkSameChildren(a, b)
    }
    // An app's own `==`, description or mirror isn't used: it may leave out
    // something that the view shows, as an `==` by id does.
    if let a = a as? any GTKPlainValue {
        func equals<T: Equatable>(_ a: T) -> Bool { (b as? T) == a }
        return equals(a)
    }
    if let a = a as? GTKCollectionInput { return a.gtkHasSameElements(as: b) }
    if a is CustomReflectable { return false }
    let mirror = Mirror(reflecting: a)
    switch mirror.displayStyle {
    case .tuple: return gtkSameChildren(a, b)
    case .struct, .enum:
        // Without members to compare, such as an enum's case without a value.
        if mirror.children.isEmpty, Mirror(reflecting: b).children.isEmpty { return gtkHaveSameBytes(a, b) }
        return gtkSameChildren(a, b)
    default: return false
    }
}

/// Whether two values of one type are the same bit by bit.
private func gtkHaveSameBytes(_ a: Any, _ b: Any) -> Bool {
    func compare<T>(_ a: T) -> Bool {
        guard let b = b as? T else { return false }
        return withUnsafeBytes(of: a) { a in withUnsafeBytes(of: b) { a.elementsEqual($0) } }
    }
    return _openExistential(a, do: compare)
}

/// Values whose `==` compares all there is to see.
private protocol GTKPlainValue: Equatable {}
extension Bool: GTKPlainValue {}
extension Int: GTKPlainValue {}
extension Int8: GTKPlainValue {}
extension Int16: GTKPlainValue {}
extension Int32: GTKPlainValue {}
extension Int64: GTKPlainValue {}
extension UInt: GTKPlainValue {}
extension UInt8: GTKPlainValue {}
extension UInt16: GTKPlainValue {}
extension UInt32: GTKPlainValue {}
extension UInt64: GTKPlainValue {}
extension Float: GTKPlainValue {}
extension Double: GTKPlainValue {}
extension CGFloat: GTKPlainValue {}
extension String: GTKPlainValue {}
extension Substring: GTKPlainValue {}
extension Character: GTKPlainValue {}
extension Date: GTKPlainValue {}
extension UUID: GTKPlainValue {}
extension URL: GTKPlainValue {}
extension Data: GTKPlainValue {}
extension Decimal: GTKPlainValue {}

private protocol GTKCollectionInput { func gtkHasSameElements(as other: Any) -> Bool }
extension Optional: GTKCollectionInput {
    fileprivate func gtkHasSameElements(as other: Any) -> Bool {
        guard let other = other as? Self else { return false }
        switch (self, other) {
        case (nil, nil): return true
        case let (a?, b?): return gtkIsSame(a, b)
        default: return false
        }
    }
}
extension Array: GTKCollectionInput {
    fileprivate func gtkHasSameElements(as other: Any) -> Bool {
        guard let other = other as? Self, count == other.count else { return false }
        return zip(self, other).allSatisfy { gtkIsSame($0, $1) }
    }
}
// An element or key is found by its own `==`, so only plain ones are known
// to be the same.
extension Set: GTKCollectionInput {
    fileprivate func gtkHasSameElements(as other: Any) -> Bool {
        Element.self is any GTKPlainValue.Type && other as? Self == self
    }
}
extension Dictionary: GTKCollectionInput {
    fileprivate func gtkHasSameElements(as other: Any) -> Bool {
        guard Key.self is any GTKPlainValue.Type, let other = other as? Self, count == other.count else { return false }
        return allSatisfy { key, value in other[key].map { gtkIsSame(value, $0) } ?? false }
    }
}

/// `@ObservedObject`'s object, which the view is given.
private protocol GTKObjectInput { var gtkObject: AnyObject { get } }
extension ObservedObjectStorage: GTKObjectInput { fileprivate var gtkObject: AnyObject { object as AnyObject } }
private protocol GTKEnvironmentInput {}
extension Environment: GTKEnvironmentInput {}
