import WinSDK
import CWin32
import CWin32Bridge
import SwiftOpenUI

// MARK: - Native Win32 Menu
//
// SwiftUI's `Menu` takes views for its items (`Button`, `Divider`, nested
// `Menu`, `Section`, …), but Win32's native popup menu takes strings. At
// render time the content view tree is walked into a small entry model, the
// label view is rendered as the trigger, and a click anywhere on the trigger
// opens a native `TrackPopupMenu` below it. Choosing an item runs that
// `Button`'s action.
//
// Item labels are text only: an item's title is the first `Text` or `Label`
// title found in its label view. Icons in item labels are dropped.

typealias WinMenuEntry = MenuEntry

func winMenuEntries(from content: any View) -> [WinMenuEntry] {
    menuEntries(from: content)
}

// MARK: Popup

/// Fills `hmenu` with `entries`; returns the action for each command id.
func winBuildPopupMenu(_ hmenu: HMENU, entries: [WinMenuEntry],
                       nextID: inout UINT, actions: inout [UINT: () -> Void]) {
    for entry in entries {
        switch entry {
        case .item(let title, let isDisabled, let action):
            let id = nextID
            nextID += 1
            actions[id] = action
            let flags = UINT(MF_STRING) | (isDisabled ? UINT(MF_GRAYED) : 0)
            _ = title.withCString(encodedAs: UTF16.self) { AppendMenuW(hmenu, flags, UINT_PTR(id), $0) }
        case .divider:
            AppendMenuW(hmenu, UINT(MF_SEPARATOR), 0, nil)
        case .submenu(let title, let isDisabled, let children):
            guard let sub = CreatePopupMenu() else { continue }
            winBuildPopupMenu(sub, entries: children, nextID: &nextID, actions: &actions)
            let flags = UINT(MF_POPUP) | (isDisabled ? UINT(MF_GRAYED) : 0)
            _ = title.withCString(encodedAs: UTF16.self) {
                AppendMenuW(hmenu, flags, UINT_PTR(Int(bitPattern: sub)), $0)
            }
        }
    }
}

/// Click state shared by every HWND of one trigger.
private final class MenuTriggerHandler {
    let entries: [WinMenuEntry]
    /// The trigger the popup anchors to. Set once the trigger is created
    /// (the bordered trigger's button action needs the handler first).
    var trigger: HWND?
    /// Set on button-down inside the trigger, so a stray button-up (e.g.
    /// the release that dismissed the previous popup) doesn't reopen it.
    var armed = false

    init(entries: [WinMenuEntry]) {
        self.entries = entries
    }

    func showPopup() {
        guard let trigger, !entries.isEmpty, let hmenu = CreatePopupMenu() else { return }
        defer { DestroyMenu(hmenu) }
        var nextID: UINT = 1
        var actions: [UINT: () -> Void] = [:]
        winBuildPopupMenu(hmenu, entries: entries, nextID: &nextID, actions: &actions)

        // Below the trigger, left-aligned, like SwiftUI's menu button.
        var r = RECT()
        GetWindowRect(trigger, &r)
        let chosen = win32_TrackPopupMenuReturnCmd(
            hmenu, UINT(TPM_LEFTALIGN | TPM_TOPALIGN | TPM_NONOTIFY),
            r.left, r.bottom, trigger
        )
        // TPM_RETURNCMD: the action runs here rather than via WM_COMMAND,
        // after the menu has closed.
        if chosen > 0 { actions[UINT(chosen)]?() }
    }
}

private let menuTriggerSubclassID: UINT_PTR = 80

private let menuTriggerProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    guard dwRefData != 0 else { return DefSubclassProc(hwnd, uMsg, wParam, lParam) }
    let handler = Unmanaged<MenuTriggerHandler>
        .fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!)
        .takeUnretainedValue()

    switch uMsg {
    case UINT(WM_LBUTTONDOWN), UINT(WM_LBUTTONDBLCLK):
        handler.armed = true
        return 0
    case UINT(WM_LBUTTONUP):
        guard handler.armed else { return DefSubclassProc(hwnd, uMsg, wParam, lParam) }
        handler.armed = false
        handler.showPopup()
        return 0
    case UINT(WM_NCHITTEST):
        // Static text answers HTTRANSPARENT, which would send the click to
        // whatever is behind the trigger; claim it instead.
        return LRESULT(HTCLIENT)
    case UINT(WM_NCDESTROY):
        Unmanaged<MenuTriggerHandler>
            .fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!)
            .release()
        RemoveWindowSubclass(hwnd, menuTriggerProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

/// Subclasses `hwnd` and every descendant, so a click anywhere on the
/// label opens the menu. Each HWND holds its own retain on the handler.
private func installMenuTrigger(on hwnd: HWND, handler: MenuTriggerHandler) {
    let ptr = Unmanaged.passRetained(handler).toOpaque()
    SetWindowSubclass(hwnd, menuTriggerProc, menuTriggerSubclassID, DWORD_PTR(UInt(bitPattern: ptr)))
    var child = GetWindow(hwnd, UINT(GW_CHILD))
    while let c = child {
        installMenuTrigger(on: c, handler: handler)
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
}

extension Menu: WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        let handler = MenuTriggerHandler(entries: winMenuEntries(from: content))

        guard getCurrentEnvironment().menuStyle == .automatic else {
            // .borderlessButton: the label itself is the trigger.
            guard let trigger = winRenderView(label, in: context) else { return nil }
            handler.trigger = trigger
            installMenuTrigger(on: trigger, handler: handler)
            return trigger
        }

        // .automatic: a button, like SwiftUI's pull-down menu button, whose
        // action opens the popup. Rendering it as a real Button gives the
        // same chrome, hover/pressed states, focus and Space/Enter as any
        // other button. A chevron marks it as a menu.
        let open = { handler.showPopup() }
        let trigger: HWND?
        if let text = label as? Text {
            trigger = winRenderView(Button("\(text.content) \u{25BE}", action: open), in: context)
        } else {
            trigger = winRenderView(Button(action: open) {
                HStack(spacing: 4) {
                    label
                    Image(systemName: "chevron.down").imageScale(.small)
                }
            }, in: context)
        }
        handler.trigger = trigger
        return trigger
    }
}
