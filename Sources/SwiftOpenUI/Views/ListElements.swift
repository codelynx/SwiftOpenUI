// MARK: - Modifiers on list content apply to each element (#5)
//
// `ForEach`, `Group`, a builder block and `if`/`else` aren't views in
// layout: they're lists of views. In SwiftUI a modifier on such a list
// applies to each element, and the result is again a list:
// `ForEach(1..<5) { Text("\($0)") }.border(.red)` draws four borders.
// See docs/proposals/modifier-distribution.md.

/// A modifier view that applies to each element of list content
/// (`ForEach`, `Group`, a builder block, `if`/`else`) rather than to the
/// list as one view.
///
/// Adopted by layout and decoration modifiers, gestures and
/// `ModifiedContent`. Not adopted by environment modifiers (the same
/// either way), lifecycle modifiers (not yet), or presentations, `.id`
/// and `.tag`, which keep applying to the list as one unit.
public protocol _DistributableModifierView {
    associatedtype Content: View
    /// The modified content.
    var _distributableContent: any View { get }
    /// This modifier, with the same parameters, around `child`.
    func _applied(to child: any View) -> any View
}

/// The elements `view` contributes to an enclosing container, each with
/// its path, when `view` is list content: a transparent aggregate
/// (`TransparentMultiChildView`), or distributable modifiers (any number)
/// over one. Each element of a modified list is the element wrapped in the
/// modifiers, at the element's own path: a modifier adds no path
/// component, so identity and state are those of the unmodified element.
///
/// Nil when `view` is a single view, including a modifier over one.
public func listElements(of view: any View) -> [(path: ViewPath, view: any View)]? {
    if view is any TransparentMultiChildView {
        return identifiedChildren(of: view)
    }
    if let modifier = view as? any _DistributableModifierView,
       let elements = listElements(of: modifier._distributableContent) {
        return elements.map { ($0.path, modifier._applied(to: $0.view)) }
    }
    return nil
}

/// A `GridRow`, whatever its content. Grids collect their rows by this, and
/// a stack sees through a GridRow that isn't in a Grid (#261).
public protocol _GridRowMarker {}
extension GridRow: _GridRowMarker {}

/// Whether `view` is a `GridRow`.
public func isGridRow(_ view: any View) -> Bool {
    view is any _GridRowMarker
}

/// The views a STACK lays out for `view`: a `GridRow`'s cells, each at its
/// own path, since outside a Grid a GridRow acts like a Group, as in
/// SwiftUI (#261); else list content's elements (`listElements`); else nil.
///
/// GridRow isn't `TransparentMultiChildView`: ViewBuilder splices list
/// content when it builds a block, and it would splice a Grid's rows into
/// loose cells (docs/proposals/gridrow-outside-grid.md). So stacks call this
/// at render time, and Grid renderers, which collect their rows themselves,
/// never do.
public func stackElements(of view: any View) -> [(path: ViewPath, view: any View)]? {
    if isGridRow(view) {
        return identifiedChildren(of: view)
    }
    return listElements(of: view)
}

/// The views a container (a stack, `Group`, `Form`) lays out for its
/// `content`: its elements when it's list content (`TupleView`, `ViewList`,
/// `ForEach`, `Group`, a conditional, or a modifier over one, #5), a loose
/// GridRow's cells (#261), else the content itself as one child.
///
/// A real container is one child, whatever it holds: `VStack { HStack { a;
/// b } }` lays out one HStack, not `a` above `b` (#311). Its children are
/// its own, laid out by it. Backends splice a container's content by the
/// same rule (`stackElements`).
public func containerChildren(of content: any View) -> [any View] {
    stackElements(of: content)?.map(\.view) ?? [content]
}

/// Whether `view` is a distributable modifier over list content: a view
/// that a backend must lay out as its elements, not render as one view.
public func isDistributedList(_ view: any View) -> Bool {
    view is any _DistributableModifierView && listElements(of: view) != nil
}

// MARK: - Conformances (phase 1: layout, decoration, gestures)

extension BorderView: _DistributableModifierView {
    public var _distributableContent: any View { content }
    public func _applied(to child: any View) -> any View {
        func wrap<C: View>(_ c: C) -> any View { BorderView<C>(content: c, color: color, width: width) }
        return wrap(child)
    }
}

extension PaddedView: _DistributableModifierView {
    public var _distributableContent: any View { content }
    public func _applied(to child: any View) -> any View {
        func wrap<C: View>(_ c: C) -> any View {
            PaddedView<C>(content: c, top: top, bottom: bottom, leading: leading, trailing: trailing)
        }
        return wrap(child)
    }
}

extension FrameView: _DistributableModifierView {
    public var _distributableContent: any View { content }
    public func _applied(to child: any View) -> any View {
        func wrap<C: View>(_ c: C) -> any View {
            FrameView<C>(content: c, width: width, height: height, minWidth: minWidth, minHeight: minHeight,
                         maxWidth: maxWidth, maxHeight: maxHeight, alignment: alignment)
        }
        return wrap(child)
    }
}

extension BackgroundView: _DistributableModifierView {
    public var _distributableContent: any View { content }
    public func _applied(to child: any View) -> any View {
        func wrap<C: View>(_ c: C) -> any View {
            BackgroundView<C, Background>(content: c, background: background, alignment: alignment)
        }
        return wrap(child)
    }
}

extension OverlayView: _DistributableModifierView {
    public var _distributableContent: any View { content }
    public func _applied(to child: any View) -> any View {
        func wrap<C: View>(_ c: C) -> any View {
            OverlayView<C, Overlay>(content: c, overlay: overlay, alignment: alignment)
        }
        return wrap(child)
    }
}

extension CornerRadiusView: _DistributableModifierView {
    public var _distributableContent: any View { content }
    public func _applied(to child: any View) -> any View {
        func wrap<C: View>(_ c: C) -> any View { CornerRadiusView<C>(content: c, radius: radius) }
        return wrap(child)
    }
}

extension ClipShapeView: _DistributableModifierView {
    public var _distributableContent: any View { content }
    public func _applied(to child: any View) -> any View {
        func wrap<C: View>(_ c: C) -> any View { ClipShapeView<C, S>(content: c, shape: shape) }
        return wrap(child)
    }
}

extension ClippedView: _DistributableModifierView {
    public var _distributableContent: any View { content }
    public func _applied(to child: any View) -> any View {
        func wrap<C: View>(_ c: C) -> any View { ClippedView<C>(content: c) }
        return wrap(child)
    }
}

extension OpacityView: _DistributableModifierView {
    public var _distributableContent: any View { content }
    public func _applied(to child: any View) -> any View {
        func wrap<C: View>(_ c: C) -> any View { OpacityView<C>(content: c, opacity: opacity) }
        return wrap(child)
    }
}

extension OffsetView: _DistributableModifierView {
    public var _distributableContent: any View { content }
    public func _applied(to child: any View) -> any View {
        func wrap<C: View>(_ c: C) -> any View { OffsetView<C>(content: c, x: x, y: y) }
        return wrap(child)
    }
}

extension ShadowView: _DistributableModifierView {
    public var _distributableContent: any View { content }
    public func _applied(to child: any View) -> any View {
        func wrap<C: View>(_ c: C) -> any View { ShadowView<C>(content: c, color: color, radius: radius, x: x, y: y) }
        return wrap(child)
    }
}

extension ScaleEffectView: _DistributableModifierView {
    public var _distributableContent: any View { content }
    public func _applied(to child: any View) -> any View {
        func wrap<C: View>(_ c: C) -> any View { ScaleEffectView<C>(content: c, scaleX: scaleX, scaleY: scaleY) }
        return wrap(child)
    }
}

extension RotationView: _DistributableModifierView {
    public var _distributableContent: any View { content }
    public func _applied(to child: any View) -> any View {
        func wrap<C: View>(_ c: C) -> any View { RotationView<C>(content: c, angle: angle) }
        return wrap(child)
    }
}

extension FixedSizeView: _DistributableModifierView {
    public var _distributableContent: any View { content }
    public func _applied(to child: any View) -> any View {
        func wrap<C: View>(_ c: C) -> any View { FixedSizeView<C>(content: c, horizontal: horizontal, vertical: vertical) }
        return wrap(child)
    }
}

extension LayoutPriorityView: _DistributableModifierView {
    public var _distributableContent: any View { content }
    public func _applied(to child: any View) -> any View {
        func wrap<C: View>(_ c: C) -> any View { LayoutPriorityView<C>(content: c, priority: priority) }
        return wrap(child)
    }
}

extension HiddenView: _DistributableModifierView {
    public var _distributableContent: any View { content }
    public func _applied(to child: any View) -> any View {
        func wrap<C: View>(_ c: C) -> any View { HiddenView<C>(content: c) }
        return wrap(child)
    }
}

extension TapGestureView: _DistributableModifierView {
    public var _distributableContent: any View { content }
    public func _applied(to child: any View) -> any View {
        func wrap<C: View>(_ c: C) -> any View { TapGestureView<C>(content: c, count: count, action: action) }
        return wrap(child)
    }
}

extension LongPressGestureView: _DistributableModifierView {
    public var _distributableContent: any View { content }
    public func _applied(to child: any View) -> any View {
        func wrap<C: View>(_ c: C) -> any View {
            LongPressGestureView<C>(content: c, minimumDuration: minimumDuration, action: action)
        }
        return wrap(child)
    }
}

/// A custom `ViewModifier` applies to each element: its `body` runs once
/// per element, as in SwiftUI.
extension ModifiedContent: _DistributableModifierView {
    public var _distributableContent: any View { content }
    public func _applied(to child: any View) -> any View {
        func wrap<C: View>(_ c: C) -> any View { ModifiedContent<C, Modifier>(content: c, modifier: modifier) }
        return wrap(child)
    }
}
