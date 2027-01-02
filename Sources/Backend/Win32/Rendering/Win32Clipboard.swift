import SwiftOpenUI
import WinSDK

// MARK: - Clipboard (Clipboard.copy)

/// Put `text` on the clipboard as Unicode text. When another program
/// holds the clipboard, tries a few times briefly, then gives up quietly.
/// Returns whether the text is there.
@discardableResult
func win32CopyToClipboard(_ text: String, owner: HWND? = nil) -> Bool {
    var opened = false
    for attempt in 0..<5 {
        if OpenClipboard(owner) { opened = true; break }
        if attempt < 4 { Sleep(10) }
    }
    guard opened else { return false }
    defer { CloseClipboard() }
    guard EmptyClipboard() else { return false }
    let units = Array(text.utf16) + [0]
    let bytes = units.count * MemoryLayout<UInt16>.size
    guard let memory = GlobalAlloc(UINT(GMEM_MOVEABLE), SIZE_T(bytes)) else { return false }
    guard let pointer = GlobalLock(memory) else {
        GlobalFree(memory)
        return false
    }
    units.withUnsafeBytes { pointer.copyMemory(from: $0.baseAddress!, byteCount: bytes) }
    GlobalUnlock(memory)
    // The system owns the memory once SetClipboardData takes it.
    guard SetClipboardData(UINT(CF_UNICODETEXT), memory) != nil else {
        GlobalFree(memory)
        return false
    }
    return true
}

/// The Unicode text on the clipboard, if any.
func win32ClipboardText() -> String? {
    guard OpenClipboard(nil) else { return nil }
    defer { CloseClipboard() }
    guard let memory = GetClipboardData(UINT(CF_UNICODETEXT)),
          let pointer = GlobalLock(memory) else { return nil }
    defer { GlobalUnlock(memory) }
    return String(decodingCString: pointer.assumingMemoryBound(to: UInt16.self), as: UTF16.self)
}
