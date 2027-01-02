/// A view that displays an icon alongside a text label.
public struct Label: View {
    public typealias Body = Never

    public let title: String
    public let systemImage: String?
    public let imagePath: String?
    public let customContent: AnyView?

    /// Create a label with a system icon name.
    public init(_ title: String, systemImage: String) {
        self.title = title
        self.systemImage = systemImage
        self.imagePath = nil
        self.customContent = nil
    }

    /// Create a label with an image file path.
    public init(_ title: String, image: String) {
        self.title = title
        self.systemImage = nil
        self.imagePath = image
        self.customContent = nil
    }

    public init<Title: View, Icon: View>(
        @ViewBuilder title: () -> Title, @ViewBuilder icon: () -> Icon
    ) {
        let titleView = title()
        let iconView = icon()
        self.title = (titleView as? Text)?.content ?? ""
        self.systemImage = nil
        self.imagePath = nil
        self.customContent = AnyView(
            HStack(alignment: .top, spacing: 6) {
                iconView
                titleView
            }
        )
    }

    public var body: Never { fatalError("Label is a primitive view") }
}
