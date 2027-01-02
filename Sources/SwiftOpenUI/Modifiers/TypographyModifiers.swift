/// `.monospacedDigit()` — tabular figures. GTK4 renders via Pango
/// font-feature-settings "tnum"; other backends currently pass through
/// (parity matrix note).
public struct MonospacedDigitView<Content: View>: View {
    public let content: Content
    public var body: some View { content }
}

public enum ControlSize: Sendable, Equatable {
    case mini, small, regular, large, extraLarge

    public var isCompact: Bool { self == .mini || self == .small }
}

struct ControlSizeKey: EnvironmentKey {
    static let defaultValue = ControlSize.regular
}

extension EnvironmentValues {
    public var controlSize: ControlSize {
        get { self[ControlSizeKey.self] }
        set { self[ControlSizeKey.self] = newValue }
    }
}

extension View {
    public func monospacedDigit() -> MonospacedDigitView<Self> {
        MonospacedDigitView(content: self)
    }

    public func controlSize(_ size: ControlSize) -> EnvironmentModifierView<Self, ControlSize> {
        environment(\.controlSize, size)
    }
}
