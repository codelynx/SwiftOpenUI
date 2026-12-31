import SwiftOpenUI
import WinSDK
import CWin32

// MARK: - interactiveDismissDisabled
//
// The modifier marks its content's window. A sheet, cover or popover looks
// for the first mark in its content when the user asks to close it (Escape,
// the close button, a click outside a popover), so a value that changed
// while it's open, also in a view with a host of its own, is the one that
// counts. Closing it from the app (isPresented, dismiss()) doesn't ask.

private let interactiveDismissPropName: UnsafePointer<WCHAR> = {
    "SwiftUIInteractiveDismiss".withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}()

extension InteractiveDismissDisabledView: WinRendersChildrenUntracked, WinRenderable, WinDescribable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        let hwnd = winRenderView(content, in: context)
        // 2 disabled, 1 not: a `false` counts as the first too. An outer one
        // replaces an inner one's on the same window.
        if let hwnd { SetPropW(hwnd, interactiveDismissPropName, HANDLE(bitPattern: isDisabled ? 2 : 1)) }
        return hwnd
    }

    /// With its value: a changed one isn't an in-place update of the
    /// content (the narrow path), which would keep the old mark.
    public func winDescribeNode() -> Win32DescriptorNode {
        Win32DescriptorNode(kind: .composite, typeName: "InteractiveDismissDisabledView",
                            props: .interactiveDismissDisabled(isDisabled), children: [winDescribeView(content)])
    }
}

/// Whether the user can't close the presentation whose window is `window`,
/// as its content is now: the first mark in it decides, the outermost, then
/// in the order of the views. Another presentation opened from it is a
/// window of its own, not a child, so its marks aren't met.
func win32InteractiveDismissDisabled(in window: HWND) -> Bool {
    func first(_ hwnd: HWND) -> Bool? {
        if let raw = GetPropW(hwnd, interactiveDismissPropName) { return Int(bitPattern: raw) == 2 }
        var child = GetWindow(hwnd, UINT(GW_CHILD))
        while let c = child {
            if let found = first(c) { return found }
            child = GetWindow(c, UINT(GW_HWNDNEXT))
        }
        return nil
    }
    return first(window) ?? false
}
