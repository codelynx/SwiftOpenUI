import WinSDK
import CWin32
import SwiftOpenUI

// MARK: - Presentations of hidden views
//
// As SwiftUI does (measured on macOS 27.3.1), a view that isn't shown (in an
// unselected tab, or on a navigation page under a pushed one) presents
// nothing:
// - What it asks for waits until it's shown: a sheet, a popover, an alert or
//   a confirmation dialog opens then.
// - Hiding it closes what it presents. A sheet's onDismiss runs and its
//   isPresented stays true, so it opens again, with new state, when the view
//   is shown. A popover, an alert or a dialog sets isPresented to false and
//   doesn't come back.
//
// A TabView's unselected pages are built only to be measured
// (`win32AppearanceSuppression`). A navigation page under a pushed one is
// hidden and marked as covered; a stack that will push pages over its root
// builds the root covered (`win32RenderingCovered`).

/// While above zero, the views being rendered are covered: a navigation
/// stack's root, built before the pages that go over it. Render thread only.
private var win32CoveredRendering = 0

/// Render `body` covered when `covered` is true.
func win32RenderingCovered<R>(_ covered: Bool, _ body: () -> R) -> R {
    guard covered else { return body() }
    win32CoveredRendering += 1
    defer { win32CoveredRendering -= 1 }
    return body()
}

private let coveredPagePropName: UnsafePointer<WCHAR> = {
    "SwiftUICoveredPage".withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}()

/// The hosts whose views asked to present something while their page was
/// covered, by page. Render thread only.
private var win32WaitingHosts: [HWND: [WeakWin32Host]] = [:]

private struct WeakWin32Host {
    weak var host: Win32ViewHost?
}

/// Mark `page` covered, as a navigation page under a pushed one, closing
/// what the views in it present; or shown again, rebuilding the hosts whose
/// views asked to present something meanwhile.
func win32SetPageCovered(_ page: HWND, _ covered: Bool) {
    if covered {
        SetPropW(page, coveredPagePropName, HANDLE(bitPattern: 1))
        win32ClosePresentations(in: page)
    } else {
        RemovePropW(page, coveredPagePropName)
        let waiting = win32WaitingHosts.removeValue(forKey: page) ?? []
        for entry in waiting { entry.host?.scheduleFullRebuild() }
    }
}

/// Forget `page`'s waiting hosts; it's going.
func win32ForgetPage(_ page: HWND) {
    win32WaitingHosts[page] = nil
    RemovePropW(page, coveredPagePropName)
}

/// Whether a view rendered in `parent` is hidden, so what it asks to present
/// waits. On a covered page, the host being built is remembered, to be
/// rebuilt when the page is shown.
func win32PresenterIsHidden(_ parent: HWND?) -> Bool {
    if win32AppearanceSuppression > 0 || win32CoveredRendering > 0 { return true }
    var current = parent
    while let window = current {
        if GetPropW(window, coveredPagePropName) != nil {
            if let host = Win32ViewHost.current,
               !(win32WaitingHosts[window] ?? []).contains(where: { $0.host === host }) {
                win32WaitingHosts[window, default: []].append(WeakWin32Host(host: host))
            }
            return true
        }
        // Up through child windows only: a presentation's window is owned,
        // not a child, and its owner's state doesn't hide it.
        guard GetWindowLongW(window, GWL_STYLE) & Int32(bitPattern: UInt32(WS_CHILD)) != 0 else { break }
        current = GetParent(window)
    }
    return false
}

/// An open presentation, by the window of the view presenting it.
private final class Win32OpenPresentation {
    var anchor: HWND
    let close: () -> Void
    init(anchor: HWND, close: @escaping () -> Void) {
        self.anchor = anchor
        self.close = close
    }
}

/// Open presentations, by their own object (a sheet's dismiss info, a
/// popover's state). Render thread only.
private var win32OpenPresentations: [ObjectIdentifier: Win32OpenPresentation] = [:]

/// `key`'s presentation is open, presented by the view whose window is
/// `anchor`; `close` closes it when that view is hidden. Called again on
/// each render of the view, whose window is new.
func win32NotePresentation(_ key: AnyObject, anchor: HWND, close: @escaping () -> Void) {
    if let open = win32OpenPresentations[ObjectIdentifier(key)] {
        open.anchor = anchor
    } else {
        win32OpenPresentations[ObjectIdentifier(key)] = Win32OpenPresentation(anchor: anchor, close: close)
    }
}

/// `key`'s presentation closed.
func win32PresentationClosed(_ key: AnyObject) {
    win32OpenPresentations[ObjectIdentifier(key)] = nil
}

/// Close what the views in `page` present: the page is hidden.
func win32ClosePresentations(in page: HWND) {
    let inPage = win32OpenPresentations.filter { _, open in
        open.anchor == page || IsChild(page, open.anchor)
    }
    for (key, open) in inPage {
        win32OpenPresentations[key] = nil
        open.close()
    }
}
