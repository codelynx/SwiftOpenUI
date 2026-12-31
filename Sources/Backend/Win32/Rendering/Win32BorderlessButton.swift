import WinSDK
import CWin32
import SwiftOpenUI

// MARK: - The .borderless button style (#600)
//
// As in SwiftUI (measured on macOS): no border and no background; a long
// title wraps, as with .plain; the label is dimmed unless it has a color:
// half as strong as the text color, a quarter when disabled. A color set on
// the label, or outside the button, replaces the dimmed one and stays as
// strong when the button is disabled. Shapes in the label are dimmed as its
// text is.

extension ButtonStyleType {
    /// Just its label, with no border or background: its title wraps.
    var win32IsBare: Bool { self == .plain || self == .borderless }
}

struct Win32HasForegroundColorKey: EnvironmentKey { static let defaultValue = false }
struct Win32LabelDimmedKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// A `.foregroundColor` above sets the color of the text below
    /// (core doesn't put the color in the environment).
    var win32HasForegroundColor: Bool {
        get { self[Win32HasForegroundColorKey.self] }
        set { self[Win32HasForegroundColorKey.self] = newValue }
    }

    /// In a borderless button's label with no color: its bare shapes are
    /// dimmed, as its text is.
    var win32LabelDimmed: Bool {
        get { self[Win32LabelDimmedKey.self] }
        set { self[Win32LabelDimmedKey.self] = newValue }
    }
}

/// How strong a borderless button's label with no color is drawn.
func win32BorderlessStrength(enabled: Bool) -> Float { enabled ? 0.5 : 0.25 }

/// `color` at `strength`, over `background`.
func win32Blend(_ color: COLORREF, strength: Float, over background: (Float, Float, Float)) -> COLORREF {
    func mix(_ c: UInt32, _ bg: Float) -> UInt8 {
        UInt8(max(0, min(255, (Float(c) * strength + bg * 255 * (1 - strength)).rounded())))
    }
    let c = UInt32(color)
    return win32_RGB(mix(c & 0xFF, background.0), mix((c >> 8) & 0xFF, background.1), mix((c >> 16) & 0xFF, background.2))
}

/// The alpha of a bare shape in a borderless button's label: drawn as the
/// label's text is. Set with the shape's window once it exists.
final class Win32DimmedShape {
    var hwnd: HWND?
    /// Half, or a quarter when the button is disabled.
    var alpha: Float {
        guard let hwnd else { return win32BorderlessStrength(enabled: true) }
        var window: HWND? = hwnd
        while let w = window {
            if win32IsBorderlessLabelButton(w) { return win32BorderlessStrength(enabled: IsWindowEnabled(w)) }
            window = GetParent(w)
        }
        return win32BorderlessStrength(enabled: true)
    }
}

/// A `Win32DimmedShape` when a shape is rendered in a borderless label
/// with no color, else nil.
func win32DimmedShape() -> Win32DimmedShape? {
    getCurrentEnvironment().win32LabelDimmed ? Win32DimmedShape() : nil
}
