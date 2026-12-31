/// A control that initiates an action.
public struct Button<Label: View>: View {
    public typealias Body = Never

    public let action: () -> Void
    public let label: Label
    /// What the button does, as in SwiftUI: `.destructive`, `.cancel`, … or
    /// `nil`. Alerts and confirmation dialogs place and style buttons by it.
    public let role: ButtonRole?

    public var body: Never { fatalError("Button is a primitive view") }
}

/// The purpose of a button, matching SwiftUI's `ButtonRole`.
public struct ButtonRole: Equatable, Hashable, Sendable {
    private enum Kind: Hashable, Sendable {
        case destructive, cancel, confirm, close
    }

    private let kind: Kind

    /// Deletes data or performs another action that can't be undone.
    public static let destructive = ButtonRole(kind: .destructive)
    /// Cancels the current operation.
    public static let cancel = ButtonRole(kind: .cancel)
    /// Confirms the current operation.
    public static let confirm = ButtonRole(kind: .confirm)
    /// Closes the current view or window.
    public static let close = ButtonRole(kind: .close)
}

extension Button where Label == Text {
    public init(_ title: String, action: @escaping () -> Void) {
        self.init(title, role: nil, action: action)
    }

    public init(_ title: String, role: ButtonRole?, action: @escaping () -> Void) {
        self.action = action
        self.label = Text(title)
        self.role = role
    }
}

extension Button {
    public init(action: @escaping () -> Void, @ViewBuilder label: () -> Label) {
        self.init(role: nil, action: action, label: label)
    }

    public init(role: ButtonRole?, action: @escaping () -> Void, @ViewBuilder label: () -> Label) {
        self.action = action
        self.label = label()
        self.role = role
    }
}
