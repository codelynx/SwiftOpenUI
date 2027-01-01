import CGTK
import CGTKBridge
import Foundation
import SwiftOpenUI

// MARK: - The .borderless button style (#609)
//
// As in SwiftUI (measured on macOS): no border and no background, and a long
// title wraps, as with .plain. The label is dimmed unless it has a color: half
// as strong as the text around the button, a quarter when disabled. A color
// set on the label, or outside the button, replaces the dimmed one and stays
// as strong when the button is disabled.
//
// Whether a color is set comes from the environment, not from the widgets
// around the button: a popover on a button is a child of it, and a list has a
// text color of its own. The dimmed color is CSS, so it follows the theme and
// the place.

extension ButtonStyleType {
    /// Just its label, with no border or background: its title wraps.
    var gtkIsBare: Bool { self == .plain || self == .borderless }
}

private struct GTKForegroundColorKey: EnvironmentKey { static let defaultValue: Color? = nil }
private struct GTKBorderlessLabelKey: EnvironmentKey { static let defaultValue: Bool? = nil }

extension EnvironmentValues {
    /// The `.foregroundColor` set around this view, in the same window or
    /// popover (core doesn't put it in the environment).
    var gtkForegroundColor: Color? {
        get { self[GTKForegroundColorKey.self] }
        set { self[GTKForegroundColorKey.self] = newValue }
    }

    /// In a borderless button's label: whether that button is enabled.
    var gtkBorderlessLabelIsEnabled: Bool? {
        get { self[GTKBorderlessLabelKey.self] }
        set { self[GTKBorderlessLabelKey.self] = newValue }
    }
}

/// Render the label of a button with the environment's style.
func gtkRenderButtonLabel<V: View>(_ label: V) -> OpaquePointer {
    let previous = getCurrentEnvironment()
    var environment = previous
    environment.gtkBorderlessLabelIsEnabled = previous.buttonStyle == .borderless ? previous.isEnabled : nil
    let color = _gtkCurrentForegroundColor
    if previous.buttonStyle.gtkTitleTakesColor, !previous.isEnabled {
        environment.gtkFadesColors = previous.gtkFadesColors || previous.buttonStyle == .plain
        if !previous.gtkColorIsFaded, let faded = previous.gtkForegroundColor?.gtkFaded {
            environment.gtkForegroundColor = faded
            environment.gtkColorIsFaded = true
            gtkSetCurrentForegroundColor(faded) // shapes
        }
    }
    setCurrentEnvironment(environment)
    defer {
        setCurrentEnvironment(previous)
        gtkSetCurrentForegroundColor(color)
    }
    return gtkRenderView(label)
}

/// Render `body`, a title bar's item or a menu's content, whose texts don't
/// get the color or font set around the view it belongs to.
func gtkWithoutColorAround<R>(_ body: () -> R) -> R {
    let previous = getCurrentEnvironment()
    var environment = previous
    (environment.gtkForegroundColor, environment.gtkBorderlessLabelIsEnabled) = (nil, nil)
    (environment.gtkFadesColors, environment.gtkColorIsFaded) = (false, false)
    environment.gtkFontAround = GTKFontAround()
    setCurrentEnvironment(environment)
    defer { setCurrentEnvironment(previous) }
    return body()
}

/// Give `button` the borderless look.
func gtkMakeBorderless(_ button: UnsafeMutablePointer<GtkWidget>) {
    gtkEnsureBorderlessCSS(button)
    gtk_widget_add_css_class(button, "gtk-swift-borderless")
    gtkMarkIconsAsFaded(in: button)
    let environment = getCurrentEnvironment()
    var color = ""
    if let set = environment.gtkForegroundColor {
        color = "color: \(set.hex);"
        gtk_widget_add_css_class(button, gtkHasColorClass)
    } else if let outerIsEnabled = environment.gtkBorderlessLabelIsEnabled {
        // In a label that is dimmed already.
        gtk_widget_add_css_class(button, outerIsEnabled && !environment.isEnabled
                                 ? "gtk-swift-dimmed-again" : "gtk-swift-as-around")
    }
    applyCSSToWidget(button, properties: """
        border: none; background: none; box-shadow: none; padding: 0;
        min-height: 0; min-width: 0; \(color)
        """)
}

/// The text color in `widget` is already that of a disabled view, or stays as
/// strong: the theme doesn't fade its icons too.
func gtkMarkIconsAsFaded(in widget: UnsafeMutablePointer<GtkWidget>) {
    gtkEnsureBorderlessCSS(widget)
    gtk_widget_add_css_class(widget, "gtk-swift-faded")
}

/// The text color at `widget`.
func gtkTextColor(at widget: UnsafeMutablePointer<GtkWidget>) -> Color {
    var color = GdkRGBA()
    gtk_widget_get_color(widget, &color)
    return Color(red: Double(color.red), green: Double(color.green), blue: Double(color.blue), opacity: Double(color.alpha))
}

private var borderlessCSSDisplays: Set<OpaquePointer> = []

private func gtkEnsureBorderlessCSS(_ widget: UnsafeMutablePointer<GtkWidget>) {
    let display = gtk_widget_get_display(widget)!
    guard borderlessCSSDisplays.insert(display).inserted else { return }
    let button = "button.gtk-swift-borderless"
    let provider = gtk_css_provider_new()!
    // Below the priority of `applyCSSToWidget`: a color set wins. In `color`,
    // currentColor is the color around the button. The theme fades a disabled
    // icon by itself: kept in a popover on the widget.
    let faded = ".gtk-swift-faded"
    gtk_css_provider_load_from_string(provider, """
        \(button) { color: alpha(currentColor, 0.5); }
        \(button):disabled { color: alpha(currentColor, 0.25); -gtk-icon-filter: none; }
        \(button).gtk-swift-dimmed-again, \(button).gtk-swift-dimmed-again:disabled { color: alpha(currentColor, 0.5); }
        \(button).gtk-swift-as-around, \(button).gtk-swift-as-around:disabled { color: inherit; }
        \(faded) image:disabled, image\(faded):disabled { -gtk-icon-filter: none; }
        \(faded) popover image:disabled { -gtk-icon-filter: opacity(0.5); }
        \(faded) popover \(faded) image:disabled, \(faded) popover image\(faded):disabled { -gtk-icon-filter: none; }
        """)
    gtk_swift_add_css_provider_to_display(display, provider, UInt32(GTK_STYLE_PROVIDER_PRIORITY_APPLICATION))
    g_object_unref(gpointer(provider))
}
