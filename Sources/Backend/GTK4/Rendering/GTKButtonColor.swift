import CGTK
import CGTKBridge
import SwiftOpenUI

// MARK: - A color around a button colors its title (#622)
//
// As in SwiftUI. The theme gives buttons a text color of their own, so the one
// set around the button is set on it again. It comes from the environment, as
// for .borderless (GTKBorderlessButton.swift): the nearest one, and none from
// outside a menu or title bar. When the button is disabled the
// color is half as strong; with .plain a color set in the label is too.

private struct GTKFadesColorsKey: EnvironmentKey { static let defaultValue = false }
private struct GTKColorIsFadedKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// In the label of a disabled .plain button: a color set there is faded.
    var gtkFadesColors: Bool {
        get { self[GTKFadesColorsKey.self] }
        set { self[GTKFadesColorsKey.self] = newValue }
    }

    /// In the label of a disabled button: `gtkForegroundColor` is faded, and
    /// a button in the label doesn't fade it again.
    var gtkColorIsFaded: Bool {
        get { self[GTKColorIsFadedKey.self] }
        set { self[GTKColorIsFadedKey.self] = newValue }
    }
}

extension ButtonStyleType {
    /// .borderedProminent has its own color, .borderless its own rules.
    var gtkTitleTakesColor: Bool { self == .automatic || self == .plain || self == .bordered }
}

extension Color {
    /// As on a disabled button.
    var gtkFaded: Color { Color(red: red, green: green, blue: blue, opacity: alpha / 2) }

    /// The color that `gtkFaded` made this one from.
    var gtkUnfaded: Color { Color(red: red, green: green, blue: blue, opacity: alpha * 2) }
}

/// Give the title of `button` the color set around the button.
func gtkColorTitle(of button: UnsafeMutablePointer<GtkWidget>) {
    let environment = getCurrentEnvironment()
    guard environment.buttonStyle.gtkTitleTakesColor, let color = environment.gtkForegroundColor else { return }
    let shown = environment.isEnabled || environment.gtkColorIsFaded ? color : color.gtkFaded
    applyCSSToWidget(button, properties: "color: \(shown.hex);")
    if !environment.isEnabled { gtkMarkIconsAsFaded(in: button) }
    gtk_widget_add_css_class(button, gtkHasColorClass)
}

/// On a widget that has a color: from a `.foregroundColor` directly on it, or a
/// button with the one around it. An outer `.foregroundColor` on the same
/// widget leaves it alone (#634): its CSS is added later and would win over the
/// nearer color, and over that of a disabled button.
let gtkHasColorClass = "gtk-swift-has-color"
