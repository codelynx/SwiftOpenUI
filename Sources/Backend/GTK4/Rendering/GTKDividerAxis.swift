import CGTK
import SwiftOpenUI

// A Divider in an HStack is a vertical line, also inside a frame or a padding.
// The stack says so in the environment as it renders its children, so the
// wrappers between lay out a line that is tall from the start. Everything that
// isn't such a wrapper, like another stack or a menu, takes it back.

private struct GTKDividerIsVerticalKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var gtkDividerIsVertical: Bool {
        get { self[GTKDividerIsVerticalKey.self] }
        set { self[GTKDividerIsVerticalKey.self] = newValue }
    }
}

/// A view around a single one, which has the axis of the stack around both.
protocol GTKKeepsDividerAxis {}
extension Divider: GTKKeepsDividerAxis {}
extension AnyView: GTKKeepsDividerAxis {}
extension _ConditionalView: GTKKeepsDividerAxis {}
extension Optional: GTKKeepsDividerAxis where Wrapped: View {}
extension BackgroundView: GTKKeepsDividerAxis {}
extension FrameView: GTKKeepsDividerAxis {}
extension PaddedView: GTKKeepsDividerAxis {}
extension ForegroundColorView: GTKKeepsDividerAxis {}
extension OpacityView: GTKKeepsDividerAxis {}
extension OffsetView: GTKKeepsDividerAxis {}
extension IdView: GTKKeepsDividerAxis {}
extension LayoutPriorityView: GTKKeepsDividerAxis {}
extension EnvironmentModifierView: GTKKeepsDividerAxis {}
extension AccessibilityLabelView: GTKKeepsDividerAxis {}
extension AccessibilityIdentifierView: GTKKeepsDividerAxis {}

func gtkWithDividerAxis<R>(vertical: Bool, _ body: () -> R) -> R {
    let previous = getCurrentEnvironment()
    guard previous.gtkDividerIsVertical != vertical else { return body() }
    var environment = previous
    environment.gtkDividerIsVertical = vertical
    setCurrentEnvironment(environment)
    defer { setCurrentEnvironment(previous) }
    return body()
}
