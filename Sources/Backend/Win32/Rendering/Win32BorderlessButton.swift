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

/// The color a shape with no fill is drawn in, at paint time, from the
/// windows above it (#610): the nearest `.foregroundColor`, else black. In a
/// borderless button's label with no color, black dimmed as the label's text
/// is (`dimmed`); a color set outside the button is at full strength.
///
/// A lifted layer (`.offset`, `.shadow`, …) is a child of its lift root, not
/// of its placeholder: the walk goes on from the placeholder.
func win32BareShapeColor(_ hwnd: HWND) -> (r: Float, g: Float, b: Float, a: Float, dimmed: Bool) {
    // A disabled borderless button in a dimmed label (nested) is drawn as
    // a disabled one.
    var disabledButton = false
    var window = win32ParentForColor(of: hwnd)
    while let w = window {
        if let c = win32ForegroundColor(of: w) { return (c.0, c.1, c.2, c.3, false) }
        if win32IsDimmedLabelButton(w) {
            let enabled = IsWindowEnabled(w) && !disabledButton
            return (0, 0, 0, win32BorderlessStrength(enabled: enabled), true)
        }
        if win32IsBorderlessLabelButton(w) && !IsWindowEnabled(w) { disabledButton = true }
        window = win32ParentForColor(of: w)
    }
    return (0, 0, 0, 1, false)
}

/// The color the nearest `.foregroundColor` above `hwnd` sets, nil if none.
func win32NearestForegroundColor(of hwnd: HWND) -> (Float, Float, Float, Float)? {
    var window = win32ParentForColor(of: hwnd)
    while let w = window {
        if let c = win32ForegroundColor(of: w) { return c }
        window = win32ParentForColor(of: w)
    }
    return nil
}

/// The window whose color `hwnd` takes: its parent, or for a lifted layer,
/// its placeholder.
private func win32ParentForColor(of hwnd: HWND) -> HWND? {
    win32LiftedLayer(lifted: hwnd)?.placeholder ?? GetParent(hwnd)
}
