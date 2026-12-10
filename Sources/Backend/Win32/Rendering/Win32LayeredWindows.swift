import WinSDK

// Layered child windows (WS_EX_LAYERED on a WS_CHILD) let a window and
// everything in it, native controls included, be drawn with an alpha.
// Windows allows them when the executable's PE header says subsystem
// version 6.2 (Windows 8) or later; SwiftPM's lld writes 6.0 unless the
// target links with `-Xlinker /SUBSYSTEM:CONSOLE,6.02` (Package.swift's
// `win32SubsystemLinkerSettings`). Effects that need them check
// `win32LayeredChildrenSupported` and fall back without them.
// See docs/proposals/win32-native-control-effects.md.

private var layeredChildrenProbe: Bool?

/// Whether this process can create layered child windows. Probed once,
/// by creating a hidden window with a layered child. UI thread only.
var win32LayeredChildrenSupported: Bool {
    if let known = layeredChildrenProbe { return known }
    let supported = probeLayeredChildren()
    layeredChildrenProbe = supported
    return supported
}

private func probeLayeredChildren() -> Bool {
    let hInstance = GetModuleHandleW(nil)
    let className = Array("SwiftUILayeredProbe".utf16) + [0]
    return className.withUnsafeBufferPointer { name -> Bool in
        var wc = WNDCLASSEXW()
        wc.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
        wc.lpfnWndProc = DefWindowProcW
        wc.hInstance = hInstance
        wc.lpszClassName = name.baseAddress
        RegisterClassExW(&wc)  // fails harmlessly if already registered
        guard let parent = CreateWindowExW(0, name.baseAddress, nil, DWORD(WS_POPUP),
                                           0, 0, 1, 1, nil, nil, hInstance, nil) else { return false }
        defer { DestroyWindow(parent) }
        guard let child = CreateWindowExW(DWORD(WS_EX_LAYERED), name.baseAddress, nil, DWORD(WS_CHILD),
                                          0, 0, 1, 1, parent, nil, hInstance, nil) else { return false }
        return SetLayeredWindowAttributes(child, 0, 255, DWORD(LWA_ALPHA))
    }
}
