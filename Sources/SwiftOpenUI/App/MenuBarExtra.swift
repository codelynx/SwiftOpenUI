public protocol MenuBarExtraStyle {}

public struct DefaultMenuBarExtraStyle: MenuBarExtraStyle {
    public init() {}
}

public struct PullDownMenuBarExtraStyle: MenuBarExtraStyle {
    public init() {}
}

public struct WindowMenuBarExtraStyle: MenuBarExtraStyle {
    public init() {}
}

extension MenuBarExtraStyle where Self == DefaultMenuBarExtraStyle {
    public static var automatic: DefaultMenuBarExtraStyle { DefaultMenuBarExtraStyle() }
}

extension MenuBarExtraStyle where Self == PullDownMenuBarExtraStyle {
    public static var menu: PullDownMenuBarExtraStyle { PullDownMenuBarExtraStyle() }
}

extension MenuBarExtraStyle where Self == WindowMenuBarExtraStyle {
    public static var window: WindowMenuBarExtraStyle { WindowMenuBarExtraStyle() }
}

public struct MenuBarExtra<Content: View>: Scene {
    public typealias Body = Never

    public let title: String
    /// A PNG in `Resources/`, or a path to one. Empty with a `systemImage`.
    public let image: String
    /// The SF Symbol shown as the icon, if it isn't an `image`.
    public let systemImage: String?
    public let content: Content
    public let isWindowStyle: Bool
    public let defaultWindowWidth: Double?
    public let defaultWindowHeight: Double?

    public init(_ title: String, image: String, @ViewBuilder content: () -> Content) {
        self.init(title: title, image: image, systemImage: nil, content: content(), isWindowStyle: false)
    }

    public init(_ title: String, systemImage: String, @ViewBuilder content: () -> Content) {
        self.init(title: title, image: "", systemImage: systemImage, content: content(), isWindowStyle: false)
    }

    private init(
        title: String,
        image: String,
        systemImage: String?,
        content: Content,
        isWindowStyle: Bool,
        defaultWindowWidth: Double? = nil,
        defaultWindowHeight: Double? = nil
    ) {
        self.title = title
        self.image = image
        self.systemImage = systemImage
        self.content = content
        self.isWindowStyle = isWindowStyle
        self.defaultWindowWidth = defaultWindowWidth
        self.defaultWindowHeight = defaultWindowHeight
    }

    public var body: Never { fatalError("MenuBarExtra is a primitive scene") }

    public func menuBarExtraStyle<S: MenuBarExtraStyle>(_ style: S) -> MenuBarExtra<Content> {
        MenuBarExtra(
            title: title, image: image, systemImage: systemImage, content: content,
            isWindowStyle: style is WindowMenuBarExtraStyle,
            defaultWindowWidth: defaultWindowWidth, defaultWindowHeight: defaultWindowHeight
        )
    }

    public func defaultWindowSize(width: Double, height: Double) -> MenuBarExtra<Content> {
        MenuBarExtra(
            title: title, image: image, systemImage: systemImage, content: content,
            isWindowStyle: isWindowStyle,
            defaultWindowWidth: width, defaultWindowHeight: height
        )
    }

    public var imagePath: String {
        AppBundle.main?.path(forResource: image)
            ?? AppBundle.main?.path(forResource: image, ofType: "png")
            ?? image
    }

    /// The window that shows `content`. `scenePath` is the extra's place in the
    /// app's scene tree, which tells apart extras that share a title.
    public func window(scenePath: String) -> Window<Content> {
        Window(
            title: title, id: "MenuBarExtra.\(scenePath)", content: content,
            defaultWindowWidth: defaultWindowWidth, defaultWindowHeight: defaultWindowHeight,
            minWindowWidth: nil, minWindowHeight: nil,
            launchBehavior: .suppressed
        )
    }
}
