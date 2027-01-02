import WinSDK
import CWin32
import CWin32Bridge
import SwiftOpenUI
import SwiftOpenUISymbols
import Foundation

private let statusItemMessage = UINT(WM_APP) + 3
private let statusItemCloseSubclassID: UINT_PTR = 81
private let taskbarCreatedMessage = "TaskbarCreated".withCString(encodedAs: UTF16.self) {
    RegisterWindowMessageW($0)
}

final class Win32StatusItem {
    private static var items: [String: Win32StatusItem] = [:]

    /// `Shell_NotifyIconW`, replaced in tests.
    static var notifyShell: (Int32, inout NOTIFYICONDATAW) -> Bool = { Shell_NotifyIconW(DWORD($0), &$1) }

    private var data = NOTIFYICONDATAW()
    private var isShown = false
    private let makeIcon: () -> HICON?
    private let onClick: (HWND) -> Void
    private let onContextMenu: (HWND) -> Void
    private let onUnavailable: () -> Void

    /// `onUnavailable` runs when the icon can't be added to the tray.
    static func install(
        id: String,
        title: String,
        icon: @escaping () -> HICON?,
        hInstance: HINSTANCE,
        onClick: @escaping (HWND) -> Void,
        onContextMenu: @escaping (HWND) -> Void,
        onUnavailable: @escaping () -> Void
    ) {
        guard items[id] == nil else { return }
        let className: [WCHAR] = Array("SwiftOpenUIStatusItem".utf16) + [0]
        var windowClass = WNDCLASSEXW()
        windowClass.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
        windowClass.lpfnWndProc = statusItemWndProc
        windowClass.hInstance = hInstance
        let window = className.withUnsafeBufferPointer { name in
            windowClass.lpszClassName = name.baseAddress!
            RegisterClassExW(&windowClass)
            return title.withCString(encodedAs: UTF16.self) {
                CreateWindowExW(
                    0, name.baseAddress!, $0, DWORD(WS_OVERLAPPED),
                    0, 0, 0, 0, nil, nil, hInstance, nil
                )
            }
        }
        guard let window else { return }

        let item = Win32StatusItem(icon: icon, onClick: onClick, onContextMenu: onContextMenu,
                                   onUnavailable: onUnavailable)
        if items.isEmpty {
            atexit { Win32StatusItem.removeAll() }
        }
        items[id] = item
        item.prepare(window: window, id: UINT(items.count), title: title)
        item.add()
    }

    private init(
        icon: @escaping () -> HICON?,
        onClick: @escaping (HWND) -> Void,
        onContextMenu: @escaping (HWND) -> Void,
        onUnavailable: @escaping () -> Void
    ) {
        self.makeIcon = icon
        self.onClick = onClick
        self.onContextMenu = onContextMenu
        self.onUnavailable = onUnavailable
    }

    private func prepare(window: HWND, id: UINT, title: String) {
        data.cbSize = DWORD(MemoryLayout<NOTIFYICONDATAW>.size)
        data.hWnd = window
        data.uID = id
        data.uFlags = UINT(NIF_MESSAGE | NIF_ICON | NIF_TIP)
        data.uCallbackMessage = statusItemMessage
        data.hIcon = makeIcon()
        let tip = Array(title.utf16.prefix(127))
        withUnsafeMutableBytes(of: &data.szTip) { buffer in
            tip.withUnsafeBytes { buffer.copyBytes(from: $0) }
        }
    }

    /// Windows may call the item's window while the shell answers, so it gets
    /// a copy: `data` stays readable.
    private func tellShell(_ message: Int32) -> Bool {
        var copy = data
        return Self.notifyShell(message, &copy)
    }

    /// Adds the icon. Without one, the app must not stay alive with nothing
    /// on screen: it falls back to a window, and quits when that closes.
    private func add() {
        isShown = tellShell(NIM_ADD)
        Win32WindowRegistry.shared.hasStatusItem = Self.items.values.contains { $0.isShown }
        if !isShown { onUnavailable() }
    }

    /// Draws the icon again, for a taskbar that became light or dark.
    private func updateIcon() {
        guard let icon = makeIcon() else { return }
        let previous = data.hIcon
        data.hIcon = icon
        if isShown { _ = tellShell(NIM_MODIFY) }
        if let previous { DestroyIcon(previous) }
    }

    static func handle(_ window: HWND, _ message: UINT, _ lParam: LPARAM) -> Bool {
        guard let item = items.values.first(where: { $0.data.hWnd == window }) else { return false }
        if message == taskbarCreatedMessage {
            item.add()
            return true
        }
        if message == UINT(WM_SETTINGCHANGE) {
            item.updateIcon()
            return false
        }
        guard message == statusItemMessage else { return false }
        if lParam == LPARAM(WM_LBUTTONUP) {
            item.onClick(window)
        } else if lParam == LPARAM(WM_RBUTTONUP) {
            item.onContextMenu(window)
        }
        return true
    }

    static func removeAll() {
        for item in items.values where item.isShown {
            _ = item.tellShell(NIM_DELETE)
        }
        items = [:]
        Win32WindowRegistry.shared.hasStatusItem = false
    }
}

private let statusItemWndProc: WNDPROC = { (hwnd, uMsg, wParam, lParam) in
    if Win32StatusItem.handle(hwnd!, uMsg, lParam) { return 0 }
    return DefWindowProcW(hwnd, uMsg, wParam, lParam)
}

private func win32StatusIcon(path: String) -> HICON? {
    guard var bytes = FileManager.default.contents(atPath: path).map([UInt8].init) else { return nil }
    return CreateIconFromResourceEx(
        &bytes, DWORD(bytes.count), true, 0x0003_0000,
        GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON), 0
    )
}

/// A symbol as an icon, `size` px square: dark on a light taskbar, white on
/// a dark one.
func win32StatusSymbolIcon(systemImage: String, size: Int32, isLight: Bool) -> HICON? {
    let materialName = SFSymbolCompatibility.materialName(for: systemImage)
    let codepoint = materialName.flatMap(MaterialSymbolsCodepoints.codepoint(for:))
    guard let scalar = Unicode.Scalar(codepoint ?? MaterialSymbolsCodepoints.missingGlyphCodepoint) else { return nil }
    win32RegisterBundledIconFont()
    guard let font = createMaterialSymbolsFont(
        pixelHeight: size, filled: codepoint != nil && SFSymbolCompatibility.isFilled(systemImage),
        quality: Int32(ANTIALIASED_QUALITY)) else { return nil }
    defer { DeleteObject(font) }

    guard let memory = CreateCompatibleDC(nil) else { return nil }
    defer { DeleteDC(memory) }
    var info = BITMAPINFO()
    info.bmiHeader.biSize = DWORD(MemoryLayout<BITMAPINFOHEADER>.size)
    info.bmiHeader.biWidth = LONG(size)
    info.bmiHeader.biHeight = -LONG(size)
    info.bmiHeader.biPlanes = 1
    info.bmiHeader.biBitCount = 32
    info.bmiHeader.biCompression = DWORD(BI_RGB)
    var bits: UnsafeMutableRawPointer?
    guard let color = CreateDIBSection(memory, &info, UINT(DIB_RGB_COLORS), &bits, nil, 0), let bits else { return nil }
    defer { DeleteObject(color) }

    // White on black: how bright a pixel gets is how much the glyph covers it.
    let previousBitmap = SelectObject(memory, color)
    let previousFont = SelectObject(memory, font)
    SetBkMode(memory, TRANSPARENT)
    SetTextColor(memory, win32_RGB(255, 255, 255))
    var rect = RECT(left: 0, top: 0, right: LONG(size), bottom: LONG(size))
    DrawTextW(memory, Array(String(scalar).utf16) + [0], -1, &rect,
              UINT(DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX | DT_NOCLIP))
    GdiFlush()
    SelectObject(memory, previousFont)
    SelectObject(memory, previousBitmap)

    let count = Int(size) * Int(size)
    let pixels = bits.bindMemory(to: UInt32.self, capacity: count)
    for i in 0..<count {
        pixels[i] = (pixels[i] & 0xFF) << 24 | (isLight ? 0 : 0xFFFFFF)
    }
    // The alpha decides what shows; the mask is still required.
    let maskBits = [UInt8](repeating: 0, count: Int((size + 15) / 16 * 2) * Int(size))
    guard let mask = CreateBitmap(size, size, 1, 1, maskBits) else { return nil }
    defer { DeleteObject(mask) }
    var icon = ICONINFO()
    icon.fIcon = true
    icon.hbmMask = mask
    icon.hbmColor = color
    return CreateIconIndirect(&icon)
}

private let statusItemCloseProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, _) in
    switch uMsg {
    case UINT(WM_CLOSE) where Win32WindowRegistry.shared.hasStatusItem:
        ShowWindow(hwnd, SW_HIDE)
        return 0
    case UINT(WM_NCDESTROY):
        RemoveWindowSubclass(hwnd, statusItemCloseProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

private func win32ToggleStatusWindow(id: String, hInstance: HINSTANCE) {
    let registry = Win32WindowRegistry.shared
    if let window = registry.liveWindow(id: id), IsWindowVisible(window), !IsIconic(window) {
        ShowWindow(window, SW_HIDE)
        return
    }
    win32OpenStatusWindow(id: id, hInstance: hInstance)
    if let window = registry.liveWindow(id: id) { win32MoveNextToPointer(window) }
}

private func win32MoveNextToPointer(_ window: HWND) {
    var point = POINT()
    GetCursorPos(&point)
    var info = MONITORINFO()
    info.cbSize = DWORD(MemoryLayout<MONITORINFO>.size)
    GetMonitorInfoW(MonitorFromPoint(point, DWORD(MONITOR_DEFAULTTONEAREST)), &info)
    var frame = RECT()
    GetWindowRect(window, &frame)
    let placed = win32Frame(
        nextTo: point, width: frame.right - frame.left, height: frame.bottom - frame.top, in: info.rcWork)
    SetWindowPos(window, nil, placed.left, placed.top,
                 placed.right - placed.left, placed.bottom - placed.top, UINT(SWP_NOZORDER))
}

func win32Frame(nextTo point: POINT, width: LONG, height: LONG, in work: RECT) -> RECT {
    let width = min(width, work.right - work.left)
    let height = min(height, work.bottom - work.top)
    let x = max(work.left, min(point.x - width / 2, work.right - width))
    let y = max(work.top, min(point.y - height / 2, work.bottom - height))
    return RECT(left: x, top: y, right: x + width, bottom: y + height)
}

/// Opens the extra's window. Closing it hides it while there is an icon to
/// bring it back.
private func win32OpenStatusWindow(id: String, hInstance: HINSTANCE) {
    let registry = Win32WindowRegistry.shared
    registry.open(id: id, hInstance: hInstance)
    guard let window = registry.liveWindow(id: id) else { return }
    SetWindowSubclass(window, statusItemCloseProc, statusItemCloseSubclassID, 0)
    if !IsWindowVisible(window) {
        ShowWindow(window, SW_SHOW)
    }
    SetForegroundWindow(window)
}

private func win32ShowStatusMenu(_ entries: [WinMenuEntry], owner: HWND) {
    guard !entries.isEmpty, let menu = CreatePopupMenu() else { return }
    var nextID: UINT = 1
    var actions: [UINT: () -> Void] = [:]
    winBuildPopupMenu(menu, entries: entries, nextID: &nextID, actions: &actions)

    var point = POINT()
    GetCursorPos(&point)
    SetForegroundWindow(owner)
    let chosen = win32_TrackPopupMenuReturnCmd(
        menu, UINT(TPM_RIGHTBUTTON | TPM_NONOTIFY), point.x, point.y, owner
    )
    PostMessageW(owner, UINT(WM_NULL), 0, 0)
    DestroyMenu(menu)
    if chosen > 0 { actions[UINT(chosen)]?() }
}

extension MenuBarExtra: Win32WindowRenderable {
    func win32Render(hInstance: HINSTANCE, opensAtLaunch: Bool) {
        // Registered for the menu style too, for the fallback window. It
        // doesn't open as a launch scene: only onUnavailable opens it, when
        // the tray won't take the icon.
        let scene = window(scenePath: win32ScenePath)
        scene.win32Render(hInstance: hInstance, opensAtLaunch: false)
        let icon = { () -> HICON? in
            guard let systemImage else { return win32StatusIcon(path: imagePath) }
            return win32StatusSymbolIcon(
                systemImage: systemImage, size: GetSystemMetrics(SM_CXSMICON), isLight: win32_TaskbarIsLight())
        }
        let openWindow = { win32OpenStatusWindow(id: scene.id, hInstance: hInstance) }
        if isWindowStyle {
            let toggle = { (_: HWND) in win32ToggleStatusWindow(id: scene.id, hInstance: hInstance) }
            Win32StatusItem.install(
                id: scene.id, title: title, icon: icon, hInstance: hInstance,
                onClick: toggle, onContextMenu: { _ in }, onUnavailable: openWindow
            )
            return
        }
        let environment = getCurrentEnvironment()
        let showMenu = { (owner: HWND) in
            let previous = getCurrentEnvironment()
            setCurrentEnvironment(environment)
            defer { setCurrentEnvironment(previous) }
            win32ShowStatusMenu(winMenuEntries(from: content), owner: owner)
        }
        Win32StatusItem.install(
            id: scene.id, title: title, icon: icon, hInstance: hInstance,
            onClick: showMenu, onContextMenu: showMenu, onUnavailable: openWindow
        )
    }
}
