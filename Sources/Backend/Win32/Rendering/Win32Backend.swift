import WinSDK
import CWin32
import CWin32Bridge
import SwiftOpenUI
import SwiftOpenUISymbols
import Foundation
#if canImport(Observation)
import Observation
#endif

/// Register the bundled Material Symbols Rounded font with GDI for this
/// process only. Called once during `Win32Backend.run()` so subsequent
/// HFONT creations (`CreateFontW` with `"Material Symbols Rounded"`)
/// find the font family. Process-private registration via
/// `AddFontResourceExW(FR_PRIVATE)` — no system font changes, no admin
/// rights needed, and the registration dies with the process.
///
/// Idempotent: calling again just re-adds the same file, which is a no-op
/// for a font already private-registered to this process.
/// Also called the first time a symbol is created, so one rendered before
/// `run()` (a test, an embedding host) gets its font, not a fallback.
private var materialSymbolsFontRegistered = false
func win32RegisterBundledIconFont() {
    guard !materialSymbolsFontRegistered else { return }
    // The outlined font and its filled companion (for SF `.fill` names).
    for url in [MaterialSymbolsResources.roundedRegularFontURL, MaterialSymbolsResources.roundedFilledFontURL] {
        let added = url.path.withCString(encodedAs: UTF16.self) { wstr -> Int32 in
            AddFontResourceExW(wstr, DWORD(FR_PRIVATE), nil)
        }
        if added == 0 {
            // Non-fatal: Material Symbols glyphs will render as missing-font
            // boxes. Flag it so a developer notices.
            debugPrint("SwiftOpenUI: AddFontResourceExW failed for \(url.path)")
        }
    }
    materialSymbolsFontRegistered = true
}

private final class MainWindowState {
    var contentHwnd: HWND
    let style: DWORD
    var minClientWidth: Int32?
    var minClientHeight: Int32?
    var maxClientWidth: Int32?
    var maxClientHeight: Int32?
    /// Whether the root content wants to expand on each axis.
    /// When false, the content is centered at its natural size (SwiftUI behavior).
    var expandsWidth: Bool
    var expandsHeight: Bool
    /// Natural (intrinsic) size of the root content, used for centering.
    var naturalContentW: Int32
    var naturalContentH: Int32

    // MARK: DPI change (RFC #16 D4)
    /// Re-renders the window's root view value at the window's current DPI.
    /// Uses the same view value as the first render, so @State storage it
    /// holds carries over.
    var rerenderContent: (() -> HWND?)?
    /// Window size constraints in logical points, re-converted on DPI change.
    var constraintPoints: (minW: Double?, minH: Double?, maxW: Double?, maxH: Double?) = (nil, nil, nil, nil)
    /// Whether the natural size and expansion above follow the content when
    /// it is rendered again (on a DPI change).
    var tracksContentSizing = false

    init(
        contentHwnd: HWND,
        style: DWORD,
        minClientWidth: Int32?,
        minClientHeight: Int32?,
        maxClientWidth: Int32?,
        maxClientHeight: Int32?,
        expandsWidth: Bool = true,
        expandsHeight: Bool = true,
        naturalContentW: Int32 = 0,
        naturalContentH: Int32 = 0
    ) {
        self.contentHwnd = contentHwnd
        self.style = style
        self.minClientWidth = minClientWidth
        self.minClientHeight = minClientHeight
        self.expandsWidth = expandsWidth
        self.expandsHeight = expandsHeight
        self.naturalContentW = naturalContentW
        self.naturalContentH = naturalContentH
        self.maxClientWidth = maxClientWidth
        self.maxClientHeight = maxClientHeight
    }
}

/// Places a window's root content in its client area, as SwiftUI does for a
/// window's root view: content that expands fills the area on that axis (up
/// to a finite maxWidth/maxHeight), other content keeps its natural size,
/// and the content is centered. WindowGroup and Window windows share it.
private func layoutRootContent(_ state: MainWindowState, in hwnd: HWND) {
    var clientRect = RECT()
    GetClientRect(hwnd, &clientRect)
    let clientW = clientRect.right - clientRect.left
    let clientH = clientRect.bottom - clientRect.top
    let content = state.contentHwnd
    let cw = state.expandsWidth
        ? min(clientW, expandMaxWidth(content) ?? clientW) : min(state.naturalContentW, clientW)
    // Its height at that width: text narrower than its line wraps onto more
    // lines (#342).
    let ch = state.expandsHeight
        ? min(clientH, expandMaxHeight(content) ?? clientH)
        : min(clientH, win32HeightForWidth(content, cw,
                                           natural: (state.naturalContentW, state.naturalContentH)))
    SetWindowPos(content, nil, (clientW - cw) / 2, (clientH - ch) / 2, cw, ch, UINT(SWP_NOZORDER))
}

/// Marks a WindowGroup or Window window, whose GWLP_USERDATA is its
/// MainWindowState (other windows keep other things there).
private let rootWindowPropName: [WCHAR] = Array("SwiftOpenUI.RootWindow".utf16) + [0]

/// Attaches `state` to a WindowGroup or Window window.
private func attachMainWindowState(_ state: MainWindowState, to hwnd: HWND) {
    let retained = Unmanaged.passRetained(state).toOpaque()
    win32_SetWindowLongPtrW(hwnd, GWLP_USERDATA, LONG_PTR(Int(bitPattern: retained)))
    _ = rootWindowPropName.withUnsafeBufferPointer { SetPropW(hwnd, $0.baseAddress!, HANDLE(bitPattern: 1)) }
}

/// The state behind a WindowGroup or Window window, if its content is set
/// up; nil for any other window.
private func mainWindowState(of hwnd: HWND) -> MainWindowState? {
    guard rootWindowPropName.withUnsafeBufferPointer({ GetPropW(hwnd, $0.baseAddress!) }) != nil else { return nil }
    let userData = win32_GetWindowLongPtrW(hwnd, GWLP_USERDATA)
    guard userData != 0 else { return nil }
    return Unmanaged<MainWindowState>.fromOpaque(UnsafeMutableRawPointer(bitPattern: Int(userData))!)
        .takeUnretainedValue()
}

/// A WindowGroup or Window window's root content was rebuilt with a new
/// natural size, or only starts or stops expanding (`natural` nil): keep
/// the size, follow its expansion, and place it again. Returns false when
/// `content` isn't such a window's root content.
@discardableResult
func win32RootContentChanged(_ content: HWND, in window: HWND, naturalSize natural: WinSize?) -> Bool {
    guard let state = mainWindowState(of: window), state.contentHwnd == content else { return false }
    if let natural {
        state.naturalContentW = natural.width
        state.naturalContentH = natural.height
    }
    state.expandsWidth = shouldExpandWidth(content)
    state.expandsHeight = shouldExpandHeight(content)
    layoutRootContent(state, in: window)
    return true
}

private func adjustedWindowSize(clientWidth: Int32, clientHeight: Int32, style: DWORD) -> (Int32, Int32) {
    var rect = RECT(left: 0, top: 0, right: LONG(clientWidth), bottom: LONG(clientHeight))
    AdjustWindowRectEx(&rect, style, false, 0)
    return (rect.right - rect.left, rect.bottom - rect.top)
}

/// Protocol for scenes that can render onto a Win32 window.
protocol Win32WindowRenderable {
    /// Set the scene up, and open its window if it opens at launch.
    func win32Render(hInstance: HINSTANCE, opensAtLaunch: Bool)
}

extension WindowGroup: Win32WindowRenderable {
    func win32Render(hInstance: HINSTANCE, opensAtLaunch: Bool) {
        // The app's environment: a window opened from a button doesn't take
        // that button's font, colour or disabled state.
        let environment = getCurrentEnvironment()
        if let id {
            // No live window is recorded for it, so each open makes a new one.
            Win32WindowRegistry.shared.register(id: id) { [self] in
                win32CreateWindow(hInstance: hInstance, environment: environment)
            }
        } else if !opensAtLaunch {
            print("SwiftOpenUI: the WindowGroup \"\(title)\" isn't shown; only the first scene opens at launch, and openWindow needs an id.")
        }
        if opensAtLaunch {
            win32CreateWindow(hInstance: hInstance, environment: environment)
        }
    }

    private func win32CreateWindow(hInstance: HINSTANCE, environment: EnvironmentValues) {
        // Register the main window class
        let className: [WCHAR] = Array("SwiftOpenUIMainWindow".utf16) + [0]

        var wc = WNDCLASSEXW()
        wc.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
        wc.style = UINT(CS_HREDRAW | CS_VREDRAW)
        wc.lpfnWndProc = mainWindowProc
        wc.hInstance = hInstance
        wc.hCursor = LoadCursorW(nil, win32_IDC_ARROW())
        wc.hbrBackground = GetSysColorBrush(COLOR_WINDOW)
        className.withUnsafeBufferPointer { ptr in
            wc.lpszClassName = ptr.baseAddress!
            RegisterClassExW(&wc)
        }

        var style = DWORD(WS_OVERLAPPEDWINDOW)
        switch windowResizeBehavior ?? .automatic {
        case .automatic:
            if case .contentFixed = windowSizing {
                style &= ~DWORD(WS_THICKFRAME | WS_MAXIMIZEBOX)
            }
        case .fixed:
            style &= ~DWORD(WS_THICKFRAME | WS_MAXIMIZEBOX)
        case .resizable:
            break
        }

        // SwiftUI-compatible .windowResizability() — takes precedence
        // over windowResizeBehavior when set.
        // Only remove WS_THICKFRAME (drag-to-resize); keep WS_MAXIMIZEBOX
        // to match GTK4 behavior where gtk_window_set_resizable(0) still
        // allows maximize via the window manager.
        switch windowResizability {
        case .contentSize:
            style &= ~DWORD(WS_THICKFRAME)
        case .contentMinSize, .automatic:
            break
        case nil:
            break
        }

        // Create with default size initially; we'll resize after rendering content
        let titleWide: [WCHAR] = Array(title.utf16) + [0]
        let hwnd = titleWide.withUnsafeBufferPointer { titlePtr in
            className.withUnsafeBufferPointer { classPtr in
                CreateWindowExW(
                    0,
                    classPtr.baseAddress!,
                    titlePtr.baseAddress!,
                    style,
                    Int32(CW_USEDEFAULT), Int32(CW_USEDEFAULT),
                    500, 600,
                    nil,
                    nil,
                    hInstance,
                    nil
                )
            }
        }!

        // Set window ID in environment for keyboard shortcut scoping
        let windowEnvironment = { var env = environment; env.windowID = Int(bitPattern: hwnd); return env }()
        setCurrentEnvironment(windowEnvironment)

        // Render the content view tree into the window. `content` is new
        // each time it is read: read it once, so this window keeps its state.
        let rootContent = content
        let context = RenderContext(parent: hwnd, hInstance: hInstance)
        if let contentHwnd = winRenderRootView(rootContent, in: context) {
            let contentRect: RECT = {
                var rect = RECT()
                GetWindowRect(contentHwnd, &rect)
                return rect
            }()
            let naturalContentW = contentRect.right - contentRect.left
            let naturalContentH = contentRect.bottom - contentRect.top

            let desiredClientSize: (Int32, Int32) = {
                switch windowSizing ?? .automatic {
                case .automatic, .content, .contentFixed:
                    return (naturalContentW + px(20, for: hwnd), naturalContentH + px(20, for: hwnd))
                case .size(let width, let height):
                    return (px(width, for: hwnd), px(height, for: hwnd))
                }
            }()

            let screenW = GetSystemMetrics(SM_CXSCREEN)
            let screenH = GetSystemMetrics(SM_CYSCREEN)
            // Shared cross-backend constants (800x600 automatic default, 300x200
            // fallback minimum) are expressed in logical points; scale them by
            // this window's DPI so they land at the intended physical size.
            let dpiScale = dpiScaleFactor(for: hwnd)
            let scaledFallbackMinW = Int32((300.0 * dpiScale).rounded())
            let scaledFallbackMinH = Int32((200.0 * dpiScale).rounded())
            // When explicit sizing is provided (defaultWindowSize or windowSizing(.size)),
            // don't enforce the 300x200 minimum — the developer chose the size.
            let hasExplicitSize = defaultWindowWidth != nil || defaultWindowHeight != nil || {
                if case .size = windowSizing ?? .automatic { return true }
                if case .contentFixed = windowSizing ?? .automatic { return true }
                return false
            }()
            let minClientW = minWindowWidth.map { px($0, for: hwnd) } ?? (hasExplicitSize ? 1 : scaledFallbackMinW)
            let minClientH = minWindowHeight.map { px($0, for: hwnd) } ?? (hasExplicitSize ? 1 : scaledFallbackMinH)
            let maxClientW = maxWindowWidth.map { px($0, for: hwnd) } ?? (screenW * 3 / 4)
            let maxClientH = maxWindowHeight.map { px($0, for: hwnd) } ?? (screenH * 3 / 4)

            let defaultClientW = defaultWindowWidth.map { px($0, for: hwnd) }
            let defaultClientH = defaultWindowHeight.map { px($0, for: hwnd) }
            let automaticDefaultClientSize: (Int32?, Int32?) = {
                if case .automatic = windowSizing ?? .automatic {
                    // Grow past the default when content is larger, like SwiftUI's
                    // WindowGroup, so tall content isn't clipped at first launch.
                    // The max clamp below still caps it to the screen.
                    let scaledW = Int32((defaultAutomaticWindowWidth * dpiScale).rounded())
                    let scaledH = Int32((defaultAutomaticWindowHeight * dpiScale).rounded())
                    return (max(scaledW, naturalContentW), max(scaledH, naturalContentH))
                }
                return (nil, nil)
            }()
            let unclampedW = defaultClientW ?? automaticDefaultClientSize.0 ?? desiredClientSize.0
            let unclampedH = defaultClientH ?? automaticDefaultClientSize.1 ?? desiredClientSize.1
            let clientW = max(minClientW, min(unclampedW, maxClientW))
            let clientH = max(minClientH, min(unclampedH, maxClientH))

            let windowSize = adjustedWindowSize(clientWidth: clientW, clientHeight: clientH, style: style)
            SetWindowPos(hwnd, nil,
                         Int32(CW_USEDEFAULT), Int32(CW_USEDEFAULT),
                         windowSize.0,
                         windowSize.1,
                         UINT(SWP_NOMOVE | SWP_NOZORDER))

            // SwiftUI's WindowGroup centers intrinsically-sized root content
            // (e.g. a plain Text) and stretches fill-semantic roots (e.g. a
            // VStack with Spacer). Mirror that by checking expand flags.
            let wantsFillW = shouldExpandWidth(contentHwnd)
            let wantsFillH = shouldExpandHeight(contentHwnd)
            let state = MainWindowState(
                contentHwnd: contentHwnd,
                style: style,
                minClientWidth: minWindowWidth.map { px($0, for: hwnd) },
                minClientHeight: minWindowHeight.map { px($0, for: hwnd) },
                maxClientWidth: maxWindowWidth.map { px($0, for: hwnd) },
                maxClientHeight: maxWindowHeight.map { px($0, for: hwnd) },
                expandsWidth: wantsFillW,
                expandsHeight: wantsFillH,
                naturalContentW: naturalContentW,
                naturalContentH: naturalContentH
            )
            state.tracksContentSizing = true
            state.constraintPoints = (minWindowWidth, minWindowHeight, maxWindowWidth, maxWindowHeight)
            state.rerenderContent = {
                setCurrentEnvironment(windowEnvironment)
                return winRenderRootView(rootContent, in: RenderContext(parent: hwnd, hInstance: hInstance))
            }
            attachMainWindowState(state, to: hwnd)
            layoutRootContent(state, in: hwnd)
        }

        // Set up menu bar from Commands if declared
        if let commandsFactory = globalCommandsFactory {
            let windowID = Int(bitPattern: hwnd)
            let host = Win32MenuBarHost(hwnd: hwnd, factory: commandsFactory, windowID: windowID)
            host.setup()

            // Store the host on the window so it stays alive and can be cleaned up
            let retained = Unmanaged.passRetained(host).toOpaque()
            _ = menuBarHostPropName.withUnsafeBufferPointer { ptr in
                SetPropW(hwnd, ptr.baseAddress!, HANDLE(retained))
            }
        }

        Win32WindowRegistry.shared.addGroupWindow(hwnd)
        ShowWindow(hwnd, SW_SHOWDEFAULT)
        UpdateWindow(hwnd)
    }
}

/// WM_DPICHANGED (RFC #16 D4): the window moved to a monitor with a
/// different scale, or the scale changed. Everything was converted from
/// points at creation, so re-derive the pixel constraints, take the size
/// Windows suggests for the new monitor, then re-render the root content
/// at the new DPI.
private func handleDpiChanged(_ hwnd: HWND, lParam: LPARAM) {
    invalidateInheritedBackgrounds()
    let userData = win32_GetWindowLongPtrW(hwnd, GWLP_USERDATA)
    let state = userData == 0 ? nil
        : Unmanaged<MainWindowState>.fromOpaque(UnsafeMutableRawPointer(bitPattern: Int(userData))!).takeUnretainedValue()
    // Re-derive constraints BEFORE resizing: SetWindowPos queries
    // WM_GETMINMAXINFO, and old-DPI pixel limits would clamp the
    // suggested rect.
    if let state {
        let c = state.constraintPoints
        state.minClientWidth = c.minW.map { px($0, for: hwnd) } ?? state.minClientWidth
        state.minClientHeight = c.minH.map { px($0, for: hwnd) } ?? state.minClientHeight
        state.maxClientWidth = c.maxW.map { px($0, for: hwnd) } ?? state.maxClientWidth
        state.maxClientHeight = c.maxH.map { px($0, for: hwnd) } ?? state.maxClientHeight
    }
    // Resize to the suggested rect before re-rendering: views that read
    // their parent's size while rendering (GeometryReader) must see the
    // new client area.
    if let suggested = UnsafePointer<RECT>(bitPattern: Int(lParam))?.pointee {
        SetWindowPos(hwnd, nil, suggested.left, suggested.top,
                     suggested.right - suggested.left, suggested.bottom - suggested.top,
                     UINT(SWP_NOZORDER | SWP_NOACTIVATE))
    }
    if let state, let rerender = state.rerenderContent {
        // Outline trees keep expansion in a retained model, not @State;
        // carry it over like a host rebuild does.
        let outlineStates = saveOutlineTreeStates(in: state.contentHwnd)
        DestroyWindow(state.contentHwnd)
        if let newContent = rerender() {
            state.contentHwnd = newContent
            restoreOutlineTreeStates(outlineStates, in: newContent)
            if state.tracksContentSizing {
                var r = RECT()
                GetWindowRect(newContent, &r)
                state.naturalContentW = r.right - r.left
                state.naturalContentH = r.bottom - r.top
                state.expandsWidth = shouldExpandWidth(newContent)
                state.expandsHeight = shouldExpandHeight(newContent)
            }
        }
    }
    // Lay the new content out in the (already resized) client area.
    SendMessageW(hwnd, UINT(WM_SIZE), 0, 0)
    RedrawWindow(hwnd, nil, nil, UINT(RDW_ERASE | RDW_INVALIDATE | RDW_ALLCHILDREN))
}

/// WndProc for the main application window.
private let mainWindowProc: WNDPROC = { (hwnd, uMsg, wParam, lParam) in
    switch uMsg {
    case UINT(WM_DPICHANGED):
        handleDpiChanged(hwnd!, lParam: lParam)
        return 0

    case UINT(WM_SYSCOLORCHANGE), UINT(WM_SETTINGCHANGE), UINT(WM_THEMECHANGED):
        // COLOR_WINDOW (the inherited-background fallback) may have changed.
        invalidateInheritedBackgrounds()
        RedrawWindow(hwnd, nil, nil, UINT(RDW_INVALIDATE | RDW_ALLCHILDREN))
        return DefWindowProcW(hwnd, uMsg, wParam, lParam)

    case UINT(WM_SIZE):
        if let state = mainWindowState(of: hwnd!) {
            layoutRootContent(state, in: hwnd!)
        }
        return 0

    case UINT(WM_GETMINMAXINFO):
        let userData = win32_GetWindowLongPtrW(hwnd!, GWLP_USERDATA)
        if userData != 0, let info = UnsafeMutablePointer<MINMAXINFO>(bitPattern: Int(lParam)) {
            let state = Unmanaged<MainWindowState>.fromOpaque(UnsafeMutableRawPointer(bitPattern: Int(userData))!).takeUnretainedValue()
            if let minW = state.minClientWidth, let minH = state.minClientHeight {
                let adjusted = adjustedWindowSize(clientWidth: minW, clientHeight: minH, style: state.style)
                info.pointee.ptMinTrackSize.x = LONG(adjusted.0)
                info.pointee.ptMinTrackSize.y = LONG(adjusted.1)
            }
            if let maxW = state.maxClientWidth, let maxH = state.maxClientHeight {
                let adjusted = adjustedWindowSize(clientWidth: maxW, clientHeight: maxH, style: state.style)
                info.pointee.ptMaxTrackSize.x = LONG(adjusted.0)
                info.pointee.ptMaxTrackSize.y = LONG(adjusted.1)
            }
            return 0
        }
        return DefWindowProcW(hwnd, uMsg, wParam, lParam)

    case UINT(WM_CTLCOLORSTATIC), UINT(WM_CTLCOLORBTN):
        let hdc = HDC(bitPattern: Int(bitPattern: UInt(wParam)))
        SetBkMode(hdc, TRANSPARENT)
        return LRESULT(Int(bitPattern: GetSysColorBrush(COLOR_WINDOW)))

    case UINT(WM_COMMAND):
        // Reflect WM_COMMAND back to the child control for EN_CHANGE etc.
        if lParam != 0, let childHwnd = HWND(bitPattern: Int(lParam)) {
            SendMessageW(childHwnd, uMsg, wParam, lParam)
        }
        if dispatchCommand(wParam: wParam) {
            return 0
        }
        return DefWindowProcW(hwnd, uMsg, wParam, lParam)

    case UINT(WM_HSCROLL), UINT(WM_VSCROLL):
        if lParam != 0, let childHwnd = HWND(bitPattern: Int(lParam)) {
            return SendMessageW(childHwnd, uMsg, wParam, lParam)
        }
        return DefWindowProcW(hwnd, uMsg, wParam, lParam)

    case UINT(WM_NOTIFY):
        let nmhdr = UnsafePointer<NMHDR>(bitPattern: Int(lParam))
        if let nmhdr = nmhdr, let controlParent = GetParent(nmhdr.pointee.hwndFrom),
           controlParent != hwnd {
            return SendMessageW(controlParent, uMsg, wParam, lParam)
        }
        return DefWindowProcW(hwnd, uMsg, wParam, lParam)

    case WM_SWIFTUI_REBUILD:
        let ptr = UnsafeMutableRawPointer(bitPattern: Int(lParam))!
        let host = Unmanaged<Win32ViewHost>.fromOpaque(ptr).takeRetainedValue()
        host.rebuild()
        return 0

    case WM_SWIFTUI_INVOKE:
        dispatchInvoke(lParam: lParam)
        return 0

    case UINT(WM_DESTROY):
        // Clean up menu bar host if present
        menuBarHostPropName.withUnsafeBufferPointer { ptr in
            if let hostPtr = GetPropW(hwnd!, ptr.baseAddress!) {
                let host = Unmanaged<Win32MenuBarHost>.fromOpaque(UnsafeMutableRawPointer(hostPtr)).takeRetainedValue()
                host.destroy()
                RemovePropW(hwnd!, ptr.baseAddress!)
            }
        }
        let userData = win32_GetWindowLongPtrW(hwnd!, GWLP_USERDATA)
        if userData != 0 {
            _ = Unmanaged<MainWindowState>.fromOpaque(UnsafeMutableRawPointer(bitPattern: Int(userData))!).takeRetainedValue()
            win32_SetWindowLongPtrW(hwnd!, GWLP_USERDATA, 0)
            _ = rootWindowPropName.withUnsafeBufferPointer { RemovePropW(hwnd!, $0.baseAddress!) }
        }
        Win32WindowRegistry.shared.removeGroupWindow(hwnd!)
        // Quit with the last window, as a Window scene's window does: other
        // windows, or a tray icon, keep the app running.
        if Win32WindowRegistry.shared.hasNoLiveWindows {
            PostQuitMessage(0)
        }
        return 0

    case UINT(WM_ACTIVATE):
        let activateState = Int32(win32_LOWORD(DWORD_PTR(wParam)))
        if activateState != 0 {  // WA_ACTIVE=1 or WA_CLICKACTIVE=2
            FocusedValuesStore.shared.setActiveWindow(Int(bitPattern: hwnd!))
        }
        return DefWindowProcW(hwnd, uMsg, wParam, lParam)

    case UINT(WM_KEYDOWN), UINT(WM_SYSKEYDOWN):
        if win32DispatchKeyboardShortcut(wParam: wParam, hwnd: hwnd!) {
            return 0
        }
        return DefWindowProcW(hwnd, uMsg, wParam, lParam)

    default:
        return DefWindowProcW(hwnd, uMsg, wParam, lParam)
    }
}

/// Checks if the current key press matches a registered keyboard shortcut.
/// Walks up from the message HWND to find the top-level window for scoping.
func win32DispatchKeyboardShortcut(wParam: WPARAM, hwnd: HWND) -> Bool {
    guard let key = win32KeyEquivalentFromVK(DWORD(wParam)) else { return false }

    var modifiers: EventModifiers = []
    if GetKeyState(Int32(VK_CONTROL)) < 0 { modifiers.insert(.command) }
    if GetKeyState(Int32(VK_SHIFT)) < 0 { modifiers.insert(.shift) }
    if GetKeyState(Int32(VK_MENU)) < 0 { modifiers.insert(.option) }

    // Resolve top-level window for scoping
    var topHwnd = hwnd
    while let parent = GetParent(topHwnd) {
        topHwnd = parent
    }
    let windowID = Int(bitPattern: topHwnd)

    let shortcut = KeyboardShortcut(key, modifiers: modifiers)
    if KeyboardShortcutRegistry.shared.dispatch(shortcut, windowID: windowID) { return true }
    // Escape that no .cancelAction button or .onExitCommand took closes
    // the sheet it was pressed in.
    if key == .escape, modifiers.isEmpty { return win32CloseSheetOnEscape(from: hwnd) }
    return false
}

/// Maps a Win32 virtual key code to a KeyEquivalent.
private func win32KeyEquivalentFromVK(_ vk: DWORD) -> KeyEquivalent? {
    switch Int32(vk) {
    case VK_RETURN:  return .return
    case VK_ESCAPE:  return .escape
    case VK_DELETE:  return .delete
    case VK_BACK:    return .delete
    case VK_TAB:     return .tab
    case VK_UP:      return .upArrow
    case VK_DOWN:    return .downArrow
    case VK_LEFT:    return .leftArrow
    case VK_RIGHT:   return .rightArrow
    case VK_SPACE:   return .space
    default:
        // A-Z: VK_A (0x41) through VK_Z (0x5A) → lowercase
        if vk >= 0x41 && vk <= 0x5A {
            return KeyEquivalent(Character(Unicode.Scalar(vk - 0x41 + 0x61)!))
        }
        // 0-9
        if vk >= 0x30 && vk <= 0x39 {
            return KeyEquivalent(Character(Unicode.Scalar(vk)!))
        }
        return nil
    }
}

// MARK: - Win32 menu bar host

/// Property name for storing the menu bar host on a window.
private let menuBarHostPropName: [WCHAR] = Array("SwiftOpenUI-MenuBarHost".utf16) + [0]

/// Manages a native HMENU menu bar on a Win32 window.
/// Handles command dispatch, keyboard shortcut registration,
/// and observation-based re-evaluation of Commands.
final class Win32MenuBarHost {
    let hwnd: HWND
    let factory: AnyCommandsFactory
    let windowID: Int
    private var hMenu: HMENU?
    private var renderedCommands: [RenderedMenuCommand] = []
    private var focusedValuesObserverID: FocusedValuesObserverID?

    struct RenderedMenuCommand {
        let controlID: WORD
        let label: String
        var isDisabled: Bool
        var action: () -> Void
        var shortcutRegID: ShortcutRegistrationID?
    }

    init(hwnd: HWND, factory: @escaping AnyCommandsFactory, windowID: Int) {
        self.hwnd = hwnd
        self.factory = factory
        self.windowID = windowID
    }

    /// Build the initial menu bar and start observation.
    func setup() {
        // Register for focused-value changes (per-window + global)
        focusedValuesObserverID = FocusedValuesStore.shared.addObserver(windowID: nil) { [weak self] in
            guard let self else { return }
            runOnMainThread(hwnd: self.hwnd) { [weak self] in
                self?.evaluateWithTracking()
            }
        }
        evaluateWithTracking()
    }

    /// Evaluate Commands with observation tracking and re-arm on change.
    func evaluateWithTracking() {
        #if canImport(Observation)
        if #available(macOS 14.0, iOS 17.0, *) {
            withObservationTracking {
                let groups = self.factory()
                self.updateMenu(groups)
            } onChange: { [weak self] in
                guard let self else { return }
                // Re-arm: schedule another tracked evaluation
                runOnMainThread(hwnd: self.hwnd) { [weak self] in
                    self?.evaluateWithTracking()
                }
            }
            return
        }
        #endif
        // Fallback without observation
        let groups = factory()
        updateMenu(groups)
    }

    /// Update the native menu bar from evaluated command groups.
    private func updateMenu(_ groups: [CommandGroupPlacement: [CommandMenuItem]]) {
        // Flatten all items (for now, single "File" menu containing all items)
        let allItems = groups.sorted(by: { $0.key.hashValue < $1.key.hashValue })
            .flatMap { $0.value }

        if hMenu == nil {
            // First build — create the menu bar
            buildMenu(allItems)
        } else {
            // Incremental update — check for structural changes
            if allItems.count == renderedCommands.count &&
               zip(allItems, renderedCommands).allSatisfy({ $0.label == $1.label }) {
                // Same structure — update in place
                updateInPlace(allItems)
            } else {
                // Structure changed — full rebuild
                teardownShortcuts()
                if let oldMenu = hMenu {
                    DestroyMenu(oldMenu)
                }
                renderedCommands.removeAll()
                buildMenu(allItems)
            }
        }
    }

    /// Build the HMENU from scratch.
    private func buildMenu(_ items: [CommandMenuItem]) {
        let menuBar = CreateMenu()!
        let fileMenu = CreatePopupMenu()!

        for item in items {
            let controlID = nextControlID()
            var labelText = item.label

            // Append shortcut text to label
            if let shortcut = item.shortcut {
                labelText += "\t" + shortcutDisplayText(shortcut)
            }

            let flags: UINT = item.isDisabled
                ? UINT(MF_STRING | MF_GRAYED)
                : UINT(MF_STRING)
            let labelWide: [WCHAR] = Array(labelText.utf16) + [0]
            _ = labelWide.withUnsafeBufferPointer { ptr in
                AppendMenuW(fileMenu, flags, UINT_PTR(controlID), ptr.baseAddress!)
            }

            // Register command handler
            let action = item.action
            registerCommandHandler(controlID: controlID, action: action)

            // Register keyboard shortcut
            var shortcutRegID: ShortcutRegistrationID?
            if let shortcut = item.shortcut, !item.isDisabled {
                shortcutRegID = KeyboardShortcutRegistry.shared.register(
                    shortcut, windowID: windowID, action: action
                )
            }

            renderedCommands.append(RenderedMenuCommand(
                controlID: controlID,
                label: item.label,
                isDisabled: item.isDisabled,
                action: action,
                shortcutRegID: shortcutRegID
            ))
        }

        let fileLabel: [WCHAR] = Array("File".utf16) + [0]
        _ = fileLabel.withUnsafeBufferPointer { ptr in
            AppendMenuW(menuBar, UINT(MF_POPUP), UINT_PTR(Int(bitPattern: fileMenu)), ptr.baseAddress!)
        }

        hMenu = menuBar
        SetMenu(hwnd, menuBar)
        DrawMenuBar(hwnd)
    }

    /// Update enabled/disabled state and actions in place.
    private func updateInPlace(_ items: [CommandMenuItem]) {
        guard let menuBar = hMenu else { return }

        for (i, item) in items.enumerated() {
            var cmd = renderedCommands[i]
            let stateChanged = cmd.isDisabled != item.isDisabled

            // Always update the action closure
            let action = item.action
            registerCommandHandler(controlID: cmd.controlID, action: action)
            cmd.action = action

            if stateChanged {
                cmd.isDisabled = item.isDisabled
                // Update native menu item
                let enableFlag: UINT = item.isDisabled
                    ? UINT(MF_GRAYED | MF_BYCOMMAND)
                    : UINT(MF_ENABLED | MF_BYCOMMAND)
                EnableMenuItem(menuBar, UINT(cmd.controlID), enableFlag)

                // Update shortcut registration
                if let oldRegID = cmd.shortcutRegID {
                    KeyboardShortcutRegistry.shared.unregister(id: oldRegID)
                    cmd.shortcutRegID = nil
                }
                if let shortcut = item.shortcut, !item.isDisabled {
                    cmd.shortcutRegID = KeyboardShortcutRegistry.shared.register(
                        shortcut, windowID: windowID, action: action
                    )
                }
            } else if let shortcut = item.shortcut, !item.isDisabled {
                // Action may have changed — re-register shortcut with new closure
                if let oldRegID = cmd.shortcutRegID {
                    KeyboardShortcutRegistry.shared.unregister(id: oldRegID)
                }
                cmd.shortcutRegID = KeyboardShortcutRegistry.shared.register(
                    shortcut, windowID: windowID, action: action
                )
            }

            renderedCommands[i] = cmd
        }
        DrawMenuBar(hwnd)
    }

    /// Unregister all shortcuts owned by this menu.
    private func teardownShortcuts() {
        for cmd in renderedCommands {
            if let regID = cmd.shortcutRegID {
                KeyboardShortcutRegistry.shared.unregister(id: regID)
            }
            unregisterCommandHandler(controlID: cmd.controlID)
        }
    }

    /// Full cleanup on window destruction.
    func destroy() {
        teardownShortcuts()
        if let observerID = focusedValuesObserverID {
            FocusedValuesStore.shared.removeObserver(id: observerID)
        }
        if let menu = hMenu {
            SetMenu(hwnd, nil)
            DestroyMenu(menu)
        }
        renderedCommands.removeAll()
    }

    /// Format a shortcut for display in a menu item label.
    private func shortcutDisplayText(_ shortcut: KeyboardShortcut) -> String {
        var parts: [String] = []
        if shortcut.modifiers.contains(.command) { parts.append("Ctrl") }
        if shortcut.modifiers.contains(.shift) { parts.append("Shift") }
        if shortcut.modifiers.contains(.option) { parts.append("Alt") }

        let keyText: String
        switch shortcut.key {
        case .return: keyText = "Enter"
        case .escape: keyText = "Esc"
        case .delete: keyText = "Del"
        case .tab: keyText = "Tab"
        case .space: keyText = "Space"
        case .upArrow: keyText = "Up"
        case .downArrow: keyText = "Down"
        case .leftArrow: keyText = "Left"
        case .rightArrow: keyText = "Right"
        default: keyText = String(shortcut.key.character).uppercased()
        }
        parts.append(keyText)
        return parts.joined(separator: "+")
    }
}

/// Win32 rendering backend for SwiftOpenUI.
public struct Win32Backend: RenderBackend {
    public init() {}

    public func run<A: App>(_ appType: A.Type) {
        let hInstance = GetModuleHandleW(nil)!

        // Enable per-monitor DPI awareness
        win32_SetProcessDpiAwarenessContextPerMonitorV2()

        // Runtime workaround: enable ComCtl32 v6 visual styles via activation context.
        // Required for EM_SETCUEBANNER (TextField placeholder text).
        // Uses undocumented shell32.dll resource 124 — see shim.h for details.
        if !win32_EnableVisualStyles() {
            // Non-fatal: controls render in classic style, placeholders won't show.
            debugPrint("SwiftOpenUI: ComCtl32 v6 visual styles activation failed")
        }

        // Initialize common controls (for modern visual styles)
        win32_InitCommonControlsEx(DWORD(ICC_STANDARD_CLASSES | ICC_WIN95_CLASSES))

        // Register the bundled Material Symbols Rounded font privately
        // with GDI so Image(material:) / Image(systemName:) can render
        // icon glyphs via CreateFontW("Material Symbols Rounded").
        win32RegisterBundledIconFont()

        // Inject openWindow action into the environment so views
        // can programmatically open Window scenes by id.
        var env = getCurrentEnvironment()
        env.openWindow = OpenWindowAction { id in
            Win32WindowRegistry.shared.open(id: id, hInstance: hInstance)
        }
        setCurrentEnvironment(env)

        let instance = A()
        win32RenderScenes(of: instance.body, hInstance: hInstance)
        // The tray icon is added (or its fallback window opened) while its
        // scene renders, so nothing else can keep the app alive later.
        if win32NothingOpenedAtLaunch {
            print("SwiftOpenUI: no window opened at launch and there is no tray icon; quitting.")
            return
        }

        // Hybrid Win32 + Foundation run loop.
        // Swift/Foundation timers (e.g. Timer.scheduledTimer) need the main
        // RunLoop to spin, while Win32 UI needs its message queue dispatched.
        var msg = MSG()
        while true {
            while PeekMessageW(&msg, nil, 0, 0, UINT(PM_REMOVE)) {
                if msg.message == UINT(WM_QUIT) {
                    return
                }
                // Intercept keyboard shortcuts at the message pump level
                // so they fire regardless of which control has focus.
                if msg.message == UINT(WM_KEYDOWN) || msg.message == UINT(WM_SYSKEYDOWN) {
                    if win32DispatchKeyboardShortcut(wParam: msg.wParam, hwnd: msg.hwnd!) {
                        continue // swallow the message
                    }
                }
                TranslateMessage(&msg)
                DispatchMessageW(&msg)
            }

            // Pump Foundation sources (Timer, etc.) on the main RunLoop.
            // Use RunLoop.main explicitly and pump both .default and .common modes
            // so Timer.scheduledTimer callbacks fire reliably on Windows.
            let limit = Date(timeIntervalSinceNow: 0.005)
            _ = RunLoop.main.run(mode: .default, before: limit)
            _ = RunLoop.main.run(mode: .common, before: limit)
        }
    }
}

/// Render the scenes an app's body is made of. Core decides which of them
/// open their window at launch.
func win32RenderScenes(of root: some Scene, hInstance: HINSTANCE) {
    defer { win32ScenePath = "0" }
    for appScene in appScenes(in: root) {
        win32ScenePath = appScene.path
        (appScene.scene as? Win32WindowRenderable)?.win32Render(
            hInstance: hInstance, opensAtLaunch: appScene.opensAtLaunch)
    }
}

/// No window is open and no tray icon is there: the app would run with
/// nothing on screen, as with a single suppressed `Window`.
var win32NothingOpenedAtLaunch: Bool {
    Win32WindowRegistry.shared.hasNoLiveWindows
}

// MARK: - Window scene (single-instance, identified windows)

extension Window: Win32WindowRenderable {
    func win32Render(hInstance: HINSTANCE, opensAtLaunch: Bool) {
        // Register a factory so openWindow(id:) can create or refocus later,
        // whether or not it opens now. It gets the app's environment, not
        // that of the button that opens it.
        let environment = getCurrentEnvironment()
        Win32WindowRegistry.shared.register(id: id) { [self] in
            self.win32CreateWindow(hInstance: hInstance, environment: environment)
        }

        if opensAtLaunch {
            Win32WindowRegistry.shared.open(id: id, hInstance: hInstance)
        }
    }

    func win32CreateWindow(hInstance: HINSTANCE, environment: EnvironmentValues) {
        // Use a per-id window class name to avoid collisions with the main window.
        let className = "SwiftOpenUIWindow_\(id)"
        let classNameWide: [WCHAR] = Array(className.utf16) + [0]

        var wc = WNDCLASSEXW()
        wc.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
        wc.style = UINT(CS_HREDRAW | CS_VREDRAW)
        wc.lpfnWndProc = windowSceneWndProc
        wc.hInstance = hInstance
        wc.hCursor = LoadCursorW(nil, win32_IDC_ARROW())
        wc.hbrBackground = GetSysColorBrush(COLOR_WINDOW)
        classNameWide.withUnsafeBufferPointer { ptr in
            wc.lpszClassName = ptr.baseAddress!
            RegisterClassExW(&wc)
        }

        let style = DWORD(WS_OVERLAPPEDWINDOW)
        let clientW = pxForNewWindow(defaultWindowWidth ?? 400)
        let clientH = pxForNewWindow(defaultWindowHeight ?? 300)
        let windowSize = adjustedWindowSize(
            clientWidth: clientW, clientHeight: clientH, style: style)

        let titleWide: [WCHAR] = Array(title.utf16) + [0]
        let hwnd = titleWide.withUnsafeBufferPointer { titlePtr in
            classNameWide.withUnsafeBufferPointer { classPtr in
                CreateWindowExW(
                    0,
                    classPtr.baseAddress!,
                    titlePtr.baseAddress!,
                    style,
                    Int32(CW_USEDEFAULT), Int32(CW_USEDEFAULT),
                    windowSize.0, windowSize.1,
                    nil, nil, hInstance, nil
                )
            }
        }!

        // Set window ID in environment for keyboard shortcut scoping
        let sceneEnv = { var env = environment; env.windowID = Int(bitPattern: hwnd); return env }()
        setCurrentEnvironment(sceneEnv)

        // Render the content view tree
        let context = RenderContext(parent: hwnd, hInstance: hInstance)
        if let contentHwnd = winRenderRootView(content, in: context) {
            // Like a WindowGroup window: content that expands fills the
            // window, other content keeps its natural size, centered.
            var contentRect = RECT()
            GetWindowRect(contentHwnd, &contentRect)
            let state = MainWindowState(
                contentHwnd: contentHwnd,
                style: style,
                minClientWidth: minWindowWidth.map { px($0, for: hwnd) },
                minClientHeight: minWindowHeight.map { px($0, for: hwnd) },
                maxClientWidth: nil,
                maxClientHeight: nil,
                expandsWidth: shouldExpandWidth(contentHwnd),
                expandsHeight: shouldExpandHeight(contentHwnd),
                naturalContentW: contentRect.right - contentRect.left,
                naturalContentH: contentRect.bottom - contentRect.top
            )
            state.tracksContentSizing = true
            state.constraintPoints = (minWindowWidth, minWindowHeight, nil, nil)
            let rootContent = content
            state.rerenderContent = {
                setCurrentEnvironment(sceneEnv)
                return winRenderRootView(rootContent, in: RenderContext(parent: hwnd, hInstance: hInstance))
            }
            attachMainWindowState(state, to: hwnd)
            layoutRootContent(state, in: hwnd)
            if id.hasPrefix("MenuBarExtra."), defaultWindowWidth == nil, defaultWindowHeight == nil {
                winFitToContent(hwnd, inset: 0)
                winFitWindow(hwnd, toContent: contentHwnd,
                             natural: WinSize(width: state.naturalContentW, height: state.naturalContentH))
            }
        }

        // Set up menu bar from Commands if declared (shared app-wide)
        if let commandsFactory = globalCommandsFactory {
            let winID = Int(bitPattern: hwnd)
            let host = Win32MenuBarHost(hwnd: hwnd, factory: commandsFactory, windowID: winID)
            host.setup()
            let retained = Unmanaged.passRetained(host).toOpaque()
            _ = menuBarHostPropName.withUnsafeBufferPointer { ptr in
                SetPropW(hwnd, ptr.baseAddress!, HANDLE(retained))
            }
        }

        // Store the window id in a property so WM_DESTROY can clear it
        let windowId = id
        Win32WindowRegistry.shared.setLiveWindow(id: windowId, hwnd: hwnd)

        ShowWindow(hwnd, SW_SHOWDEFAULT)
        UpdateWindow(hwnd)
    }
}

/// WndProc for Window scene windows (not the main WindowGroup window).
/// On WM_DESTROY, clears the registry entry but does NOT PostQuitMessage —
/// only the main window's destruction should quit the app.
private let windowSceneWndProc: WNDPROC = { (hwnd, uMsg, wParam, lParam) in
    switch uMsg {
    case UINT(WM_DPICHANGED):
        handleDpiChanged(hwnd!, lParam: lParam)
        return 0

    case UINT(WM_SYSCOLORCHANGE), UINT(WM_SETTINGCHANGE), UINT(WM_THEMECHANGED):
        // COLOR_WINDOW (the inherited-background fallback) may have changed.
        invalidateInheritedBackgrounds()
        RedrawWindow(hwnd, nil, nil, UINT(RDW_INVALIDATE | RDW_ALLCHILDREN))
        return DefWindowProcW(hwnd, uMsg, wParam, lParam)

    case UINT(WM_SIZE):
        // Lay the content out like a WindowGroup window's.
        if let state = mainWindowState(of: hwnd!) {
            layoutRootContent(state, in: hwnd!)
        }
        return 0

    case UINT(WM_GETMINMAXINFO):
        let userData = win32_GetWindowLongPtrW(hwnd!, GWLP_USERDATA)
        if userData != 0, let info = UnsafeMutablePointer<MINMAXINFO>(bitPattern: Int(lParam)) {
            let state = Unmanaged<MainWindowState>.fromOpaque(
                UnsafeMutableRawPointer(bitPattern: Int(userData))!
            ).takeUnretainedValue()
            if let minW = state.minClientWidth, let minH = state.minClientHeight {
                let adjusted = adjustedWindowSize(
                    clientWidth: minW, clientHeight: minH, style: state.style)
                info.pointee.ptMinTrackSize.x = LONG(adjusted.0)
                info.pointee.ptMinTrackSize.y = LONG(adjusted.1)
            }
        }
        return DefWindowProcW(hwnd, uMsg, wParam, lParam)

    case UINT(WM_CTLCOLORSTATIC), UINT(WM_CTLCOLORBTN):
        let hdc = HDC(bitPattern: Int(bitPattern: UInt(wParam)))
        SetBkMode(hdc, TRANSPARENT)
        return LRESULT(Int(bitPattern: GetSysColorBrush(COLOR_WINDOW)))

    case UINT(WM_COMMAND):
        if lParam != 0, let childHwnd = HWND(bitPattern: Int(lParam)) {
            SendMessageW(childHwnd, uMsg, wParam, lParam)
        }
        if dispatchCommand(wParam: wParam) {
            return 0
        }
        return DefWindowProcW(hwnd, uMsg, wParam, lParam)

    case UINT(WM_HSCROLL), UINT(WM_VSCROLL):
        if lParam != 0, let childHwnd = HWND(bitPattern: Int(lParam)) {
            return SendMessageW(childHwnd, uMsg, wParam, lParam)
        }
        return DefWindowProcW(hwnd, uMsg, wParam, lParam)

    case UINT(WM_NOTIFY):
        let nmhdr = UnsafePointer<NMHDR>(bitPattern: Int(lParam))
        if let nmhdr = nmhdr, let controlParent = GetParent(nmhdr.pointee.hwndFrom),
           controlParent != hwnd {
            return SendMessageW(controlParent, uMsg, wParam, lParam)
        }
        return DefWindowProcW(hwnd, uMsg, wParam, lParam)

    case WM_SWIFTUI_REBUILD:
        let ptr = UnsafeMutableRawPointer(bitPattern: Int(lParam))!
        let host = Unmanaged<Win32ViewHost>.fromOpaque(ptr).takeRetainedValue()
        host.rebuild()
        return 0

    case WM_SWIFTUI_INVOKE:
        dispatchInvoke(lParam: lParam)
        return 0

    case UINT(WM_DESTROY):
        // Clean up menu bar host if present
        menuBarHostPropName.withUnsafeBufferPointer { ptr in
            if let hostPtr = GetPropW(hwnd!, ptr.baseAddress!) {
                let menuHost = Unmanaged<Win32MenuBarHost>.fromOpaque(UnsafeMutableRawPointer(hostPtr)).takeRetainedValue()
                menuHost.destroy()
                RemovePropW(hwnd!, ptr.baseAddress!)
            }
        }
        // Release MainWindowState
        let userData = win32_GetWindowLongPtrW(hwnd!, GWLP_USERDATA)
        if userData != 0 {
            _ = Unmanaged<MainWindowState>.fromOpaque(
                UnsafeMutableRawPointer(bitPattern: Int(userData))!
            ).takeRetainedValue()
            win32_SetWindowLongPtrW(hwnd!, GWLP_USERDATA, 0)
            _ = rootWindowPropName.withUnsafeBufferPointer { RemovePropW(hwnd!, $0.baseAddress!) }
        }
        // Clear registry entry for this window
        Win32WindowRegistry.shared.clearLiveWindow(for: hwnd!)
        // If no windows remain (no live Window scenes and no main WindowGroup),
        // quit the application so the process doesn't spin headless.
        if Win32WindowRegistry.shared.hasNoLiveWindows {
            PostQuitMessage(0)
        }
        return 0

    case UINT(WM_ACTIVATE):
        let activateState = Int32(win32_LOWORD(DWORD_PTR(wParam)))
        if activateState != 0 {  // WA_ACTIVE=1 or WA_CLICKACTIVE=2
            FocusedValuesStore.shared.setActiveWindow(Int(bitPattern: hwnd!))
        }
        return DefWindowProcW(hwnd, uMsg, wParam, lParam)

    case UINT(WM_KEYDOWN), UINT(WM_SYSKEYDOWN):
        if win32DispatchKeyboardShortcut(wParam: wParam, hwnd: hwnd!) {
            return 0
        }
        return DefWindowProcW(hwnd, uMsg, wParam, lParam)

    default:
        return DefWindowProcW(hwnd, uMsg, wParam, lParam)
    }
}

// MARK: - Scene path

/// Where the scene being rendered sits in the app's scene tree.
private(set) var win32ScenePath = "0"

// MARK: - Win32 Window Registry

/// What `openWindow(id:)` can open. For a `Window` it also tracks the live
/// window, as there is only one; a `WindowGroup` opens a new one each time.
class Win32WindowRegistry {
    static let shared = Win32WindowRegistry()

    private var factories: [String: () -> Void] = [:]
    private var liveWindows: [String: HWND] = [:]

    func register(id: String, factory: @escaping () -> Void) {
        factories[id] = factory
    }

    func setLiveWindow(id: String, hwnd: HWND) {
        liveWindows[id] = hwnd
    }

    func clearLiveWindow(id: String) {
        liveWindows.removeValue(forKey: id)
    }

    /// Clear the live window entry matching the given HWND (called from WM_DESTROY).
    func clearLiveWindow(for hwnd: HWND) {
        for (id, h) in liveWindows where h == hwnd {
            liveWindows.removeValue(forKey: id)
            return
        }
    }

    /// The open windows of `WindowGroup`s: several can be open at once.
    private var groupWindows: Set<HWND> = []

    func addGroupWindow(_ hwnd: HWND) { groupWindows.insert(hwnd) }

    func removeGroupWindow(_ hwnd: HWND) { groupWindows.remove(hwnd) }

    /// Whether a window of a `WindowGroup` is open.
    var hasMainWindow: Bool { !groupWindows.isEmpty }

    /// A `MenuBarExtra` whose icon is in the tray keeps the app running with
    /// no window open.
    var hasStatusItem = false

    func liveWindow(id: String) -> HWND? {
        liveWindows[id]
    }

    /// True when no windows remain at all — no Window scenes and no main
    /// WindowGroup. Used to decide whether closing the last Window should
    /// quit the app.
    var hasNoLiveWindows: Bool {
        liveWindows.isEmpty && !hasMainWindow && !hasStatusItem
    }

    /// Open or refocus the window with the given id.
    func open(id: String, hInstance: HINSTANCE) {
        if let existing = liveWindows[id] {
            // Refocus existing window
            ShowWindow(existing, SW_RESTORE)
            SetForegroundWindow(existing)
            return
        }
        factories[id]?()
    }
}
