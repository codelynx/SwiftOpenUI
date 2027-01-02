import SwiftOpenUI
import WinSDK

// MARK: - Clipboard (Clipboard.copy)

/// The app's window that owns what it puts on the clipboard: a hidden
/// message-only window, made on first use (on the UI thread, where copies
/// are made). Opened without a window, the clipboard can't be set after
/// EmptyClipboard (Microsoft's documentation of SetClipboardData).
private var clipboardOwner: HWND?

func win32ClipboardOwner() -> HWND? {
    if let clipboardOwner, IsWindow(clipboardOwner) { return clipboardOwner }
    clipboardOwner = "STATIC".withCString(encodedAs: UTF16.self) { className in
        CreateWindowExW(0, className, nil, 0, 0, 0, 0, 0,
                        HWND(bitPattern: -3),  // HWND_MESSAGE
                        nil, GetModuleHandleW(nil), nil)
    }
    return clipboardOwner
}

/// Put `text` on the clipboard as Unicode text, owned by `owner` (by
/// default the app's clipboard window). When another program holds the
/// clipboard, tries a few times briefly, then gives up quietly. Returns
/// whether the text is there.
@discardableResult
func win32CopyToClipboard(_ text: String, owner: HWND? = win32ClipboardOwner()) -> Bool {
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
