// MARK: - Button Style

/// Built-in button style variants.
public enum ButtonStyleType: Equatable {
    /// Platform default.
    case automatic
    /// No chrome — just the label.
    case plain
    /// Visible border around the button.
    case bordered
    /// Filled/prominent background.
    case borderedProminent
    /// No chrome, and a dimmed label unless it has a color.
    case borderless
}

struct ButtonStyleKey: EnvironmentKey {
    static let defaultValue: ButtonStyleType = .automatic
}

extension EnvironmentValues {
    public var buttonStyle: ButtonStyleType {
        get { self[ButtonStyleKey.self] }
        set { self[ButtonStyleKey.self] = newValue }
    }
}

// MARK: - Toggle Style

/// Built-in toggle style variants.
public enum ToggleStyleType: Equatable {
    /// Platform default.
    case automatic
    /// Checkbox appearance.
    case checkbox
    /// Switch appearance.
    case `switch`
}

struct ToggleStyleKey: EnvironmentKey {
    static let defaultValue: ToggleStyleType = .automatic
}

extension EnvironmentValues {
    public var toggleStyle: ToggleStyleType {
        get { self[ToggleStyleKey.self] }
        set { self[ToggleStyleKey.self] = newValue }
    }
}

// MARK: - TextField Style

/// Built-in text field style variants.
public enum TextFieldStyleType: Equatable {
    /// Platform default.
    case automatic
    /// No visible border.
    case plain
    /// Rounded border around the field.
    case roundedBorder
}

struct TextFieldStyleKey: EnvironmentKey {
    static let defaultValue: TextFieldStyleType = .automatic
}

extension EnvironmentValues {
    public var textFieldStyle: TextFieldStyleType {
        get { self[TextFieldStyleKey.self] }
        set { self[TextFieldStyleKey.self] = newValue }
    }
}

// MARK: - Menu Style

/// Built-in menu style variants.
public enum MenuStyleType: Equatable {
    /// Platform default.
    case automatic
    /// A borderless button trigger (no frame/chrome around the label).
    case borderlessButton
}

struct MenuStyleKey: EnvironmentKey {
    static let defaultValue: MenuStyleType = .automatic
}

extension EnvironmentValues {
    public var menuStyle: MenuStyleType {
        get { self[MenuStyleKey.self] }
        set { self[MenuStyleKey.self] = newValue }
    }
}

extension View {
    /// Sets the style for menus within this view.
    public func menuStyle(_ style: MenuStyleType) -> some View {
        environment(\.menuStyle, style)
    }
}

// MARK: - Style Modifier Views

/// Sets the button style for descendant buttons.
public struct ButtonStyleModifier<Content: View>: View, PrimitiveView {
    public typealias Body = Never
    public let content: Content
    public let style: ButtonStyleType
    public var body: Never { fatalError() }
}

/// Sets the toggle style for descendant toggles.
public struct ToggleStyleModifier<Content: View>: View, PrimitiveView {
    public typealias Body = Never
    public let content: Content
    public let style: ToggleStyleType
    public var body: Never { fatalError() }
}

/// Sets the text field style for descendant text fields.
public struct TextFieldStyleModifier<Content: View>: View, PrimitiveView {
    public typealias Body = Never
    public let content: Content
    public let style: TextFieldStyleType
    public var body: Never { fatalError() }
}

public enum ButtonSizing: Sendable, Equatable { case automatic, flexible, fitted }

// MARK: - View Extensions

extension View {
    /// Sets the style for buttons within this view.
    public func buttonStyle(_ style: ButtonStyleType) -> ButtonStyleModifier<Self> {
        ButtonStyleModifier(content: self, style: style)
    }

    public func buttonSizing(_ sizing: ButtonSizing) -> FrameView<Self> {
        frame(maxWidth: sizing == .flexible ? .infinity : nil, alignment: .leading)
    }

    /// Sets the style for toggles within this view.
    public func toggleStyle(_ style: ToggleStyleType) -> ToggleStyleModifier<Self> {
        ToggleStyleModifier(content: self, style: style)
    }

    /// Sets the style for text fields within this view.
    public func textFieldStyle(_ style: TextFieldStyleType) -> TextFieldStyleModifier<Self> {
        TextFieldStyleModifier(content: self, style: style)
    }
}
