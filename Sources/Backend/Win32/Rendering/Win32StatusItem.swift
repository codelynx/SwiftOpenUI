import WinSDK
import CWin32
import CWin32Bridge
import SwiftOpenUI
import Foundation

private let statusItemMessage = UINT(WM_APP) + 3
private let statusItemCloseSubclassID: UINT_PTR = 81
private let taskbarCreatedMessage = "TaskbarCreated".withCString(encodedAs: UTF16.self) {
    RegisterWindowMessageW($0)
}

final class Win32StatusItem {
    private static var items: [String: Win32StatusItem] = [:]

    private var data = NOTIFYICONDATAW()
    private let onClick: (HWND) -> Void
    private let onContextMenu: (HWND) -> Void

    static func install(
        id: String,
        title: String,
        imagePath: String,
        hInstance: HINSTANCE,
        onClick: @escaping (HWND) -> Void,
        onContextMenu: @escaping (HWND) -> Void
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

        let item = Win32StatusItem(onClick: onClick, onContextMenu: onContextMenu)
        item.add(window: window, id: UINT(items.count + 1), title: title, imagePath: imagePath)
        if items.isEmpty {
            atexit { Win32StatusItem.removeAll() }
        }
        items[id] = item
        Win32WindowRegistry.shared.hasStatusItem = true
    }

    private init(onClick: @escaping (HWND) -> Void, onContextMenu: @escaping (HWND) -> Void) {
        self.onClick = onClick
        self.onContextMenu = onContextMenu
    }

    private func add(window: HWND, id: UINT, title: String, imagePath: String) {
        data.cbSize = DWORD(MemoryLayout<NOTIFYICONDATAW>.size)
        data.hWnd = window
        data.uID = id
        data.uFlags = UINT(NIF_MESSAGE | NIF_ICON | NIF_TIP)
        data.uCallbackMessage = statusItemMessage
        data.hIcon = win32StatusIcon(path: imagePath)
        let tip = Array(title.utf16.prefix(127))
        withUnsafeMutableBytes(of: &data.szTip) { buffer in
            tip.withUnsafeBytes { buffer.copyBytes(from: $0) }
        }
        Shell_NotifyIconW(DWORD(NIM_ADD), &data)
    }

    static func handle(_ window: HWND, _ message: UINT, _ lParam: LPARAM) -> Bool {
        guard let item = items.values.first(where: { $0.data.hWnd == window }) else { return false }
        if message == taskbarCreatedMessage {
            Shell_NotifyIconW(DWORD(NIM_ADD), &item.data)
            return true
        }
        guard message == statusItemMessage else { return false }
        if lParam == LPARAM(WM_LBUTTONUP) {
            item.onClick(window)
        } else if lParam == LPARAM(WM_RBUTTONUP) {
            item.onContextMenu(window)
        }
        return true
    }

    private static func removeAll() {
        for item in items.values {
            Shell_NotifyIconW(DWORD(NIM_DELETE), &item.data)
        }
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

private let statusItemCloseProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, _) in
    switch uMsg {
    case UINT(WM_CLOSE):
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
    func win32Render(hInstance: HINSTANCE) {
        let scene = window(scenePath: win32ScenePath)
        if isWindowStyle {
            scene.win32Render(hInstance: hInstance)
            let toggle = { (_: HWND) in win32ToggleStatusWindow(id: scene.id, hInstance: hInstance) }
            Win32StatusItem.install(
                id: scene.id, title: title, imagePath: imagePath, hInstance: hInstance,
                onClick: toggle, onContextMenu: { _ in }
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
            id: scene.id, title: title, imagePath: imagePath, hInstance: hInstance,
            onClick: showMenu, onContextMenu: showMenu
        )
    }
}
