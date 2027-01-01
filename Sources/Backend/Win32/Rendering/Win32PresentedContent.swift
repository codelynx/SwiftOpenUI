import WinSDK
import CWin32
import CWin32Bridge
import SwiftOpenUI

/// What an open sheet, cover or popover shows. It has a host of its own and
/// follows its presenting view: each rebuild of that view hands over the new
/// content, which the host rebuilds, in place where that's enough, keeping
/// the state of the views in it. It used to keep the values it was opened
/// with. As GTK4's `GTKPresentedContent` (#495).
final class Win32PresentedContent {
    private(set) var view: any View
    /// `dismiss()` in the content; nil leaves the presenting view's.
    var dismiss: DismissAction?
    private var environment: EnvironmentValues
    /// Held by its container, whose build closure holds this.
    private weak var host: Win32ViewHost?
    /// The host the presenting view is in.
    private weak var presenter: Win32ViewHost?
    /// The color around the presenting view, which the content's window
    /// answers its texts and shapes with (#699).
    private let color = Win32PresentedColorBox()

    /// In the presenting view's render.
    init(_ view: any View) {
        self.view = view
        environment = getCurrentEnvironment()
        presenter = Win32ViewHost.current
        color.set(environment.win32ColorAround)
    }

    /// The presenting view was rebuilt, with this content.
    func update(_ view: any View) {
        self.view = view
        let settingsBefore = win32TextSettingsAround(environment)
        let hadColor = environment.win32HasForegroundColor
        environment = getCurrentEnvironment()
        presenter = Win32ViewHost.current
        host?.presenter = presenter
        host?.contentReplaced(environment: contentEnvironment)
        // A new color is drawn in place: the content keeps its windows, and
        // a drag in it goes on (#699).
        if color.set(environment.win32ColorAround), let container = host?.container {
            RedrawWindow(container, nil, nil, UINT(RDW_ERASE | RDW_INVALIDATE | RDW_ALLCHILDREN))
        }
        // New text settings around reach the texts when they're built
        // again, as does a color where there was none (a borderless
        // button's label is dimmed only without one): a full rebuild, which
        // waits for a drag to end.
        if win32TextSettingsAround(environment) != settingsBefore
            || environment.win32HasForegroundColor != hadColor {
            host?.scheduleFullRebuild()
        }
    }

    private var contentEnvironment: EnvironmentValues {
        var result = environment
        if let dismiss { result.dismiss = dismiss }
        // In a window of its own: a dimmed button label around the
        // presenter doesn't dim the content (#699).
        result.win32LabelDimmed = false
        return result
    }

    /// Build the content, once: the host's container, in `context.parent`.
    func makeWindow(in context: RenderContext) -> HWND {
        let host = Win32ViewHost(
            context: context,
            buildBody: { [self] ctx in winRenderAnyView(view, in: ctx) },
            describeBody: { [self] in winDescribeAnyView(view) },
            lifecycle: nil
        )
        let previous = getCurrentEnvironment()
        setCurrentEnvironment(contentEnvironment)
        defer { setCurrentEnvironment(previous) }
        host.captureEnvironment()
        host.captureAnimation()
        win32AttachPresentedColor(color, to: host.container)
        host.installEffectiveEnvironment()
        let containerContext = RenderContext(parent: host.container, hInstance: context.hInstance)
        beginDependencyTracking()
        let child = host.buildBodyWithTracking(containerContext)
        if let tracking = endDependencyTracking() {
            host.lastReadSet = tracking.readSet
            host.lastInputSnapshot = tracking.snapshots
        }
        if let child { host.addChild(child) }
        // State the presenting view owns, read here through a binding,
        // rebuilds this host too.
        host.presenter = presenter
        self.host = host
        return host.container
    }
}

// MARK: - The color around the presenter (#699)

/// The color the content of a sheet, cover or popover is drawn in: the one
/// set around the view that presents it. The content is a window of its
/// own, so its texts and shapes, which look for their color in the windows
/// above them, would not find it there.
final class Win32PresentedColorBox {
    private(set) var color: (Float, Float, Float, Float)?

    /// Set it; true if it changed.
    @discardableResult
    func set(_ new: Color?) -> Bool {
        let value = new.map { (Float($0.red), Float($0.green), Float($0.blue), Float($0.alpha)) }
        let changed = value.map { v in color.map { $0 != v } ?? true } ?? (color != nil)
        color = value
        return changed
    }
}

private let presentedColorSubclassID: UINT_PTR = 0x5043_4F4C  // "PCOL"

/// Answers the texts in the content with the color, after the windows
/// around have given their background, as a `.foregroundColor` container
/// does; one inside the content, nearer, still wins.
private let presentedColorProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    switch uMsg {
    case UINT(WM_CTLCOLORSTATIC), UINT(WM_CTLCOLORBTN):
        let brush = DefSubclassProc(hwnd, uMsg, wParam, lParam)
        if dwRefData != 0,
           let c = Unmanaged<Win32PresentedColorBox>.fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!)
            .takeUnretainedValue().color {
            let hdc = HDC(bitPattern: Int(bitPattern: UInt(wParam)))
            SetTextColor(hdc, win32_RGB(UInt8(max(0, min(1, c.0)) * 255), UInt8(max(0, min(1, c.1)) * 255),
                                        UInt8(max(0, min(1, c.2)) * 255)))
            SetBkMode(hdc, TRANSPARENT)
        }
        return brush
    case UINT(WM_NCDESTROY):
        if dwRefData != 0 {
            Unmanaged<Win32PresentedColorBox>.fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!).release()
        }
        RemoveWindowSubclass(hwnd, presentedColorProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

func win32AttachPresentedColor(_ box: Win32PresentedColorBox, to window: HWND) {
    SetWindowSubclass(window, presentedColorProc, presentedColorSubclassID,
                      DWORD_PTR(UInt(bitPattern: Unmanaged.passRetained(box).toOpaque())))
}

/// The color around the presenter, if `hwnd` is the window of presented
/// content and one is set.
func win32PresentedColor(of hwnd: HWND) -> (Float, Float, Float, Float)? {
    var ref: DWORD_PTR = 0
    guard GetWindowSubclass(hwnd, presentedColorProc, presentedColorSubclassID, &ref), ref != 0 else { return nil }
    return Unmanaged<Win32PresentedColorBox>.fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(ref))!)
        .takeUnretainedValue().color
}
