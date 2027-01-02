/// A type that represents the structure and behavior of an app.
///
/// Platform backends provide the concrete app lifecycle (GTK application,
/// Win32 message loop, etc.).
public protocol App {
    associatedtype Body: Scene
    @SceneBuilder var body: Body { get }

    init()
}

/// A part of an app's user interface with a lifecycle managed by the system.
public protocol Scene {
    associatedtype Body: Scene
    @SceneBuilder var body: Body { get }
}

extension Never: Scene {}

/// A scene that presents any number of windows with the same content.
///
/// With an `id`, `openWindow(id:)` opens a new window each time, as in
/// SwiftUI. Each window has its own state.
public struct WindowGroup<Content: View>: Scene {
    public typealias Body = Never

    public let title: String
    public let id: String?
    /// The content of a new window: made anew each time it is read, so that
    /// windows don't share their `@State`. Read it once for each window.
    public var content: Content { makeContent() }
    let makeContent: () -> Content
    public let defaultWindowWidth: Double?
    public let defaultWindowHeight: Double?
    public let minWindowWidth: Double?
    public let minWindowHeight: Double?
    public let maxWindowWidth: Double?
    public let maxWindowHeight: Double?
    public let windowSizing: WindowSizing?
    public let windowResizeBehavior: WindowResizeBehavior?
    public let windowResizability: WindowResizability?

    public init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, id: nil, makeContent: content)
    }

    public init(_ title: String, id: String, @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, id: id, makeContent: content)
    }

    init(
        title: String,
        id: String?,
        makeContent: @escaping () -> Content,
        defaultWindowWidth: Double? = nil,
        defaultWindowHeight: Double? = nil,
        minWindowWidth: Double? = nil,
        minWindowHeight: Double? = nil,
        maxWindowWidth: Double? = nil,
        maxWindowHeight: Double? = nil,
        windowSizing: WindowSizing? = nil,
        windowResizeBehavior: WindowResizeBehavior? = nil,
        windowResizability: WindowResizability? = nil
    ) {
        self.title = title
        self.id = id
        self.makeContent = makeContent
        self.defaultWindowWidth = defaultWindowWidth
        self.defaultWindowHeight = defaultWindowHeight
        self.minWindowWidth = minWindowWidth
        self.minWindowHeight = minWindowHeight
        self.maxWindowWidth = maxWindowWidth
        self.maxWindowHeight = maxWindowHeight
        self.windowSizing = windowSizing
        self.windowResizeBehavior = windowResizeBehavior
        self.windowResizability = windowResizability
    }

    public var body: Never { fatalError("WindowGroup is a primitive scene") }
}

/// A composite scene that holds two child scenes.
public struct TupleScene<S0: Scene, S1: Scene>: Scene {
    public typealias Body = Never

    public let scene0: S0
    public let scene1: S1

    public init(_ s0: S0, _ s1: S1) {
        self.scene0 = s0
        self.scene1 = s1
    }

    public var body: Never { fatalError("TupleScene is a primitive scene") }
}

/// Result builder for composing scenes.
@resultBuilder
public struct SceneBuilder {
    public static func buildBlock<Content: Scene>(_ content: Content) -> Content {
        content
    }

    public static func buildBlock<S0: Scene, S1: Scene>(_ s0: S0, _ s1: S1) -> TupleScene<S0, S1> {
        TupleScene(s0, s1)
    }
}
