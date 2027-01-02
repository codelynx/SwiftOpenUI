/// Accessibility modifiers accepted for SwiftUI API parity.
///
/// Wrapper produced by `.accessibilityIdentifier(_:)`, which names a view
/// for UI-test automation. It has no visual effect and renders its content
/// unchanged; a backend may attach the identifier to the content's
/// automation element.
///
/// - Win32: the content window's UI Automation `AutomationId`, by Dynamic
///   Annotation.
/// - GTK4: the content widget's accessible ID (AT-SPI `AccessibleId` on
///   GTK 4.22+; the GtkBuildable ID, shown in GTK Inspector, before that).
/// - Web / Android: pass through via `body` (parity matrix note).
public struct AccessibilityIdentifierView<Content: View>: View {
    public let content: Content
    public let identifier: String

    public var body: some View { content }
}

extension View {
    public func accessibilityIdentifier(_ identifier: String) -> AccessibilityIdentifierView<Self> {
        AccessibilityIdentifierView(content: self, identifier: identifier)
    }
}

/// Wrapper produced by `.accessibilityLabel(_:)`. Renders its content
/// unchanged; a backend may attach the label to the content's
/// accessibility element.
///
/// - GTK4: sets `GTK_ACCESSIBLE_PROPERTY_LABEL` on the content's widget
///   so screen readers announce the label instead of the raw contents
///   (e.g. an icon's symbol name).
/// - Win32: sets the content window's accessible name by Dynamic
///   Annotation (`PROPID_ACC_NAME`), which MSAA and UI Automation report
///   (and so Narrator announces); the text shown is unchanged.
/// - Web / Android: currently pass through via `body` (parity matrix
///   note) — inert until a backend implements it.
///
/// Reconcile-safe: the label is represented in the GTK4 descriptor tree
/// (kind `.widgetProperty`), so a *changed* label is not silently reused —
/// it forces a full rebuild whose create path re-applies the new label.
public struct AccessibilityLabelView<Content: View>: View {
    public let content: Content
    public let label: String

    public var body: some View { content }
}

extension View {
    /// Sets a label a screen reader uses to describe this view.
    public func accessibilityLabel(_ label: String) -> AccessibilityLabelView<Self> {
        AccessibilityLabelView(content: self, label: label)
    }
}

public struct AccessibilityHiddenView<Content: View>: View {
    public let content: Content
    public let isHidden: Bool

    public var body: some View { content }
}

extension View {
    public func accessibilityHidden(_ hidden: Bool) -> AccessibilityHiddenView<Self> {
        AccessibilityHiddenView(content: self, isHidden: hidden)
    }
}
