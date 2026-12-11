import WinSDK
import CWin32
import CWin32Bridge
import SwiftOpenUI

// SwiftUI's default stack spacing between kinds of views
// (`defaultStackSpacing`): text-like neighbors in a VStack touch, every
// other pair is 8. A stack with default spacing decides each gap from
// its two neighbors' edges, read from the windows it holds.

private let textSpacingEdgePropName: UnsafePointer<WCHAR> = {
    "SwiftUITextSpacingEdge".withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}()

/// Mark a window that isn't a Text but spaces like one in a stack: an
/// `Image(systemName:)`, which SwiftUI treats as text.
func win32MarkTextSpacingEdge(_ hwnd: HWND) {
    SetPropW(hwnd, textSpacingEdgePropName, HANDLE(bitPattern: 1))
}

/// The stack layout of a VStack or HStack container.
func win32StackLayoutInfo(of hwnd: HWND) -> StackLayoutInfo? {
    var ref: DWORD_PTR = 0
    guard GetWindowSubclass(hwnd, stackLayoutProc, 1, &ref), ref != 0,
          let raw = UnsafeMutableRawPointer(bitPattern: UInt(ref)) else { return nil }
    return Unmanaged<StackLayoutInfo>.fromOpaque(raw).takeUnretainedValue()
}

private func childWindows(of hwnd: HWND) -> [HWND] {
    var result: [HWND] = []
    var child = GetWindow(hwnd, UINT(GW_CHILD))
    while let c = child {
        result.append(c)
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
    return result
}

/// What `hwnd` shows at its top (`top`) or bottom edge, for the default
/// spacing in a VStack.
func win32VerticalSpacingEdge(_ hwnd: HWND, top: Bool, depth: Int = 0) -> StackSpacingEdge {
    guard depth < 32 else { return .other }
    if GetPropW(hwnd, textSpacingEdgePropName) != nil { return .text }
    switch hostedNodeKind(of: hwnd) {
    case .text:
        return .text
    case .frame, .foregroundColor, .background, .border, .hostContainer:
        // These keep their content's edge. A `.background(view)` holds
        // the background beside the content; the content decides.
        return childWindows(of: hwnd).contains {
            win32VerticalSpacingEdge($0, top: top, depth: depth + 1) == .text
        } ? .text : .other
    case .vStack:
        guard let info = win32StackLayoutInfo(of: hwnd),
              let edge = top ? info.children.first : info.children.last,
              !isSpacerHwnd(edge) else { return .other }
        return win32VerticalSpacingEdge(edge, top: top, depth: depth + 1)
    case .hStack:
        // A row's top or bottom is text when everything in it is.
        guard let info = win32StackLayoutInfo(of: hwnd) else { return .other }
        let items = info.children.filter { !isSpacerHwnd($0) }
        guard !items.isEmpty else { return .other }
        return items.allSatisfy { win32VerticalSpacingEdge($0, top: top, depth: depth + 1) == .text }
            ? .text : .other
    default:
        return .other
    }
}
