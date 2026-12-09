/// A container for grouping controls in a settings-like layout.
public struct Form<Content: View>: View, MultiChildView {
    public typealias Body = Never

    public let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var children: [any View] {
        // List content contributes its elements; a real container is one
        // row (#311).
        if let elements = stackElements(of: content) {
            return elements.map(\.view)
        }
        if content is any MultiChildView {
            return [content]
        }
        let mirror = Mirror(reflecting: content)
        if mirror.children.isEmpty {
            return [content]
        }
        return mirror.children.compactMap { $0.value as? any View }
    }

    public var body: Never { fatalError("Form is a primitive view") }
}
