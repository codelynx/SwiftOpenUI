import Foundation

/// A view that recognizes tap gestures on its content.
public struct TapGestureView<Content: View>: View {
    public typealias Body = Never

    public let content: Content
    public let count: Int
    public let action: () -> Void

    public var body: Never { fatalError("TapGestureView is a primitive view") }
}

/// A view that recognizes long-press gestures on its content.
public struct LongPressGestureView<Content: View>: View {
    public typealias Body = Never

    public let content: Content
    public let minimumDuration: Double
    public let action: () -> Void

    public var body: Never { fatalError("LongPressGestureView is a primitive view") }
}

/// Value describing a drag gesture's current state.
/// Values are logical points (1pt = 1px at 100% scale); see docs/architecture/logical-coordinates.md.
public struct DragGestureValue {
    /// The location where the drag started.
    public let startLocation: (x: Double, y: Double)
    /// The current location of the drag.
    public let location: (x: Double, y: Double)
    /// The total translation from the start.
    public let translation: (width: Double, height: Double)

    /// Convenience: translation width (matches SwiftUI CGSize.width).
    public var width: Double { translation.width }
    /// Convenience: translation height (matches SwiftUI CGSize.height).
    public var height: Double { translation.height }

    public init(startLocation: (x: Double, y: Double), location: (x: Double, y: Double), translation: (width: Double, height: Double)) {
        self.startLocation = startLocation
        self.location = location
        self.translation = translation
    }
}

/// A view that recognizes drag gestures on its content.
public struct DragGestureView<Content: View>: View {
    public typealias Body = Never

    public let content: Content
    public let minimumDistance: Double
    public let onChanged: ((DragGestureValue) -> Void)?
    public let onEnded: ((DragGestureValue) -> Void)?

    public var body: Never { fatalError("DragGestureView is a primitive view") }
}

extension View {
    /// Attach a tap gesture recognizer to this view.
    public func onTapGesture(count: Int = 1, perform action: @escaping () -> Void) -> TapGestureView<Self> {
        TapGestureView(content: self, count: count, action: action)
    }

    /// Attach a long-press gesture recognizer to this view.
    public func onLongPressGesture(minimumDuration: Double = 0.5, perform action: @escaping () -> Void) -> LongPressGestureView<Self> {
        LongPressGestureView(content: self, minimumDuration: minimumDuration, action: action)
    }

    /// Attach a drag gesture recognizer to this view.
    public func onDrag(
        minimumDistance: Double = 10,
        onChanged: ((DragGestureValue) -> Void)? = nil,
        onEnded: ((DragGestureValue) -> Void)? = nil
    ) -> DragGestureView<Self> {
        DragGestureView(content: self, minimumDistance: minimumDistance, onChanged: onChanged, onEnded: onEnded)
    }

    /// Trailing-closure convenience: attach a drag gesture with an onChanged handler.
    public func onDrag(
        minimumDistance: Double = 10,
        _ handler: @escaping (DragGestureValue) -> Void
    ) -> DragGestureView<Self> {
        DragGestureView(content: self, minimumDistance: minimumDistance, onChanged: handler, onEnded: nil)
    }
}

/// A drag, for `.gesture(_:)`. With a minimum distance of zero it begins with
/// the press, so a click without a movement calls both handlers.
///
/// It goes on when the pointer leaves the view and when the view is rendered
/// again, and then calls the newest handlers.
public struct DragGesture {
    /// A drag's state, in logical points in the view's own coordinates.
    public struct Value {
        public var startLocation: CGPoint
        public var location: CGPoint
        public var translation: CGSize {
            CGSize(width: location.x - startLocation.x, height: location.y - startLocation.y)
        }
    }

    public var minimumDistance: CGFloat
    var changed: ((Value) -> Void)?
    var ended: ((Value) -> Void)?

    public init(minimumDistance: CGFloat = 10) {
        self.minimumDistance = minimumDistance
    }

    /// Call `action` when the drag begins and at each movement.
    public func onChanged(_ action: @escaping (Value) -> Void) -> DragGesture {
        var gesture = self
        gesture.changed = Self.both(changed, action)
        return gesture
    }

    /// Call `action` when the pointer is released; not if the system cancels
    /// the drag.
    public func onEnded(_ action: @escaping (Value) -> Void) -> DragGesture {
        var gesture = self
        gesture.ended = Self.both(ended, action)
        return gesture
    }

    private static func both(_ first: ((Value) -> Void)?,
                             _ second: @escaping (Value) -> Void) -> (Value) -> Void {
        guard let first else { return second }
        return { first($0); second($0) }
    }
}

extension DragGesture.Value {
    init(_ value: DragGestureValue) {
        self.init(startLocation: CGPoint(x: value.startLocation.x, y: value.startLocation.y),
                  location: CGPoint(x: value.location.x, y: value.location.y))
    }
}

extension View {
    /// Attach a drag gesture to this view. SwiftUI takes any `Gesture`;
    /// here it's a `DragGesture`.
    public func gesture(_ gesture: DragGesture) -> DragGestureView<Self> {
        DragGestureView(
            content: self, minimumDistance: Double(gesture.minimumDistance),
            onChanged: gesture.changed.map { action in { action(.init($0)) } },
            onEnded: gesture.ended.map { action in { action(.init($0)) } })
    }

    /// The area that reacts to gestures. In SwiftUI the empty parts of a stack
    /// need this; here a view's whole rectangle always reacts.
    public func contentShape(_ shape: Rectangle) -> Self { self }
}
