import WinSDK
import SwiftOpenUI

// MARK: - What a ScrollViewProxy can reach
//
// As in SwiftUI, a proxy reaches only its own reader's content, readers
// nested in it included: never a view outside it, or in a sheet opened from
// it (another top-level window). The first match in the content wins. A
// target is a view rendered with `.id(_:)`, or a `ForEach` row by its
// element's id. The core registry (`registerViewID`) is one for the whole
// app, where the last view drawn with an id wins, so Win32 doesn't use it.

/// A window's scroll target ids live in this table, under a token kept in a
/// property of the window: a property goes with its window, so a reused
/// window handle never carries another window's ids. The entry is removed
/// when its window is destroyed (`scrollTargetCleanupProc`), so rows that a
/// lazy list or a rebuild destroys leave nothing behind.
private let scrollTargetPropName: UnsafePointer<WCHAR> = {
    "SwiftUIScrollTarget".withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}()

private var scrollTargetIDs: [Int: (hwnd: HWND, ids: [AnyHashable])] = [:]
private var nextScrollTargetToken = 1
private let scrollTargetSubclassID: UINT_PTR = 0x5354 // "ST"

/// How many windows are marked: for tests.
var win32ScrollTargetCount: Int { scrollTargetIDs.count }

/// Removes a window's entry, and its property, when it is destroyed.
private let scrollTargetCleanupProc: SUBCLASSPROC = { hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData in
    if uMsg == UINT(WM_NCDESTROY), let hwnd {
        scrollTargetIDs[Int(dwRefData)] = nil
        RemovePropW(hwnd, scrollTargetPropName)
        RemoveWindowSubclass(hwnd, scrollTargetCleanupProc, uIdSubclass)
    }
    return DefSubclassProc(hwnd, uMsg, wParam, lParam)
}

/// The ids `hwnd` is marked with, if any.
private func scrollTargetIDs(of hwnd: HWND) -> [AnyHashable]? {
    guard let raw = GetPropW(hwnd, scrollTargetPropName),
          let entry = scrollTargetIDs[Int(bitPattern: raw)], entry.hwnd == hwnd else { return nil }
    return entry.ids
}

/// Mark `hwnd` as the view with id `id`. A window can have several: a view
/// with `.id` in a `ForEach` row, or two `.id`s.
func win32MarkScrollTarget(_ hwnd: HWND, id: AnyHashable) {
    if let raw = GetPropW(hwnd, scrollTargetPropName) {
        let token = Int(bitPattern: raw)
        if let entry = scrollTargetIDs[token], entry.hwnd == hwnd {
            if !entry.ids.contains(id) { scrollTargetIDs[token]?.ids.append(id) }
            return
        }
    }
    let token = nextScrollTargetToken
    nextScrollTargetToken += 1
    SetPropW(hwnd, scrollTargetPropName, HANDLE(bitPattern: token))
    scrollTargetIDs[token] = (hwnd, [id])
    SetWindowSubclass(hwnd, scrollTargetCleanupProc, scrollTargetSubclassID, DWORD_PTR(token))
}

/// Mark a `ForEach` row's window with its element's id, when `path` (the
/// row's) ends in one. Returns `hwnd`.
@discardableResult
func win32MarkElementRow(_ hwnd: HWND?, path: ViewPath) -> HWND? {
    if let hwnd, case .element(let id)? = path.components.last {
        win32MarkScrollTarget(hwnd, id: id)
    }
    return hwnd
}

/// The first window under `root` (itself included), in the content's order,
/// marked with `id`.
func win32ScrollTarget(withID id: AnyHashable, under root: HWND) -> HWND? {
    if scrollTargetIDs(of: root)?.contains(id) == true { return root }
    var child = GetWindow(root, UINT(GW_CHILD))
    while let c = child {
        if let found = win32ScrollTarget(withID: id, under: c) { return found }
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
    return nil
}

/// A reader's content window, kept under the reader's identity: a proxy
/// from an earlier build (kept in a Task, say) finds the content that
/// replaced it.
final class Win32ScrollReaderTarget {
    var root: HWND?
}
