import Foundation
import WinSDK
import CWin32
import SwiftOpenUI

// Drags (`.gesture(DragGesture(...))` and `.onDrag`), with SwiftUI's rules
// as measured (docs/proposals/canvas-gradients-drag-gesture.md).
//
// A drag belongs to its place in the view tree, not to one window: a full
// rebuild may destroy the dragged view's windows while the drag goes on. So
// the press holds the mouse capture on the top-level window, which a
// rebuild keeps, and the view rendered again at the same place gives the
// press its newest handlers.

// MARK: - One press
//
// The rules are the core's `DragPress`, in screen pixels: its `scale` is the
// window's DPI scale, and each drag's `view` is its HWND.

/// The place of the view of `type` being rendered; nil outside a pass.
func win32CurrentDragPlace(_ type: Any.Type) -> DragPlace? {
    win32CurrentPassLifecycle().map {
        DragPlace(lifecycle: $0, identity: ViewIdentity(path: currentViewPath, type: type))
    }
}

// MARK: - Drag views

/// A `DragGestureView` rendered on a window.
final class Win32DragRegistration {
    let minimumDistance: Double
    let handlers: DragHandlers
    let place: DragPlace?
    /// When it was rendered, to tell a tap gesture inside it (rendered
    /// before) from one around it.
    let sequence: Int

    init(minimumDistance: Double, handlers: DragHandlers, place: DragPlace?) {
        self.minimumDistance = minimumDistance
        self.handlers = handlers
        self.place = place
        self.sequence = win32NextGestureSequence()
    }
}

/// The drags on each window, innermost first; a view and the drags around
/// it may share one window.
private var win32DragRegistrations: [HWND: [Win32DragRegistration]] = [:]

/// The press in progress, and its top-level window, which holds the
/// capture once nothing inside takes the click.
private var win32DragPressState: (press: DragPress, window: HWND, target: HWND)?
/// The capture moves to the top-level window on purpose: not a cancel.
private var win32TakingDragCapture = false

/// For tests: the press in progress.
var win32CurrentDragPress: DragPress? { win32DragPressState?.press }

private let dragSubclassID: UINT_PTR = 62
/// For windows made later inside a drag view (`win32InheritPointerSubclasses`).
let win32DragSubclass = (proc: win32DragProc, id: dragSubclassID)
private let dragCaptureSubclassID: UINT_PTR = 63

/// Make `hwnd`, the window of a drag view, and the windows below it start
/// and follow presses for `registration`.
func win32InstallDrag(_ registration: Win32DragRegistration, on hwnd: HWND) {
    if let place = registration.place, let press = win32DragPressState?.press {
        press.update(place, with: registration.handlers, view: hwnd)
    }
    win32DragRegistrations[hwnd, default: []].append(registration)
    win32MarkGestureRoot(hwnd)
    func install(_ window: HWND) {
        SetWindowSubclass(window, win32DragProc, dragSubclassID, 0)
        for child in win32ViewChildren(of: window) { install(child) }
    }
    install(hwnd)
}

// MARK: - Messages

private func screenPoint(_ hwnd: HWND, _ lParam: LPARAM) -> (x: Double, y: Double) {
    var point = POINT(x: LONG(win32_GET_X_LPARAM(lParam)), y: LONG(win32_GET_Y_LPARAM(lParam)))
    ClientToScreen(hwnd, &point)
    return (Double(point.x), Double(point.y))
}

/// What a press on `hwnd` means to the drags around it.
private enum Win32InnerControl {
    /// It takes clicks: a button, a toggle, a picker's trigger.
    case click
    /// It takes the whole press: a text field, a slider.
    case press
}

private func win32InnerControl(_ hwnd: HWND) -> Win32InnerControl? {
    if win32TakesClicks(hwnd) { return .click }
    var buffer = [WCHAR](repeating: 0, count: 64)
    GetClassNameW(hwnd, &buffer, Int32(buffer.count))
    switch String(decodingCString: buffer, as: UTF16.self).lowercased() {
    case "button", "swiftuidropdowntrigger", "syslink":
        return .click
    case "edit", "msctls_trackbar32", "msctls_updown32", "scrollbar", "combobox", "sysdatetimepick32",
         "richedit20w", "richedit50w":
        return .press
    default:
        return nil
    }
}

/// A press began on `target`: the drags around it, innermost first.
private func win32BeginPress(on target: HWND, at point: (x: Double, y: Double)) {
    win32EndPress()
    guard let window = GetAncestor(target, UINT(GA_ROOT)) else { return }
    var found: [(registration: Win32DragRegistration, view: HWND, clickInside: Bool)] = []
    var clickInside = false
    var firstTap: Int?
    var node: HWND? = target
    while let current = node {
        switch win32InnerControl(current) {
        case .press: return
        case .click: clickInside = true
        case nil: break
        }
        let tap = win32TapGestureSequence(of: current)
        // A tap rendered before a drag is inside it.
        if let tap { firstTap = min(firstTap ?? tap, tap) }
        for registration in win32DragRegistrations[current] ?? [] {
            let tapInside = firstTap.map { $0 < registration.sequence } ?? false
            found.append((registration, current, clickInside || tapInside))
        }
        if current == window { break }
        // A lifted window (a handle moved by an offset) is inside the view
        // its placeholder is in.
        node = win32ViewParent(of: current)
    }
    guard let first = found.first else { return }
    let press = DragPress(start: point, scale: dpiScaleFactor(for: first.view))
    win32DragPressState = (press, window, target)
    for entry in found {
        var rect = RECT()
        GetWindowRect(entry.view, &rect)
        press.add(.init(minimumDistance: entry.registration.minimumDistance, hasClickInside: entry.clickInside,
                        origin: (Double(rect.left), Double(rect.top)), place: entry.registration.place,
                        handlers: entry.registration.handlers, view: entry.view))
        guard win32DragPressState?.press === press else { return }
    }
    SetWindowSubclass(window, win32DragCaptureProc, dragCaptureSubclassID, 0)
    // A real press: watch the button, in case its release never comes.
    if win32LeftButtonIsDown() {
        win32DragReleaseWatch = SetTimer(nil, 0, 50, win32DragReleaseWatchProc)
    }
    // Nothing inside takes the click: the press is the drags' from here.
    if press.active != nil || !(press.drags.first?.hasClickInside ?? false) {
        win32TakeDragCapture(window)
    }
    win32RepaintDrag(press)
}

private func win32TakeDragCapture(_ window: HWND) {
    // Rebuilds held for the press (a click that moved focus) run now.
    winEndMouseReleaseHold()
    guard GetCapture() != window else { return }
    win32TakingDragCapture = true
    SetCapture(window)
    win32TakingDragCapture = false
}

private func win32RepaintDrag(_ press: DragPress) {
    if let view = press.active?.view as? HWND, IsWindow(view) {
        RedrawWindow(view, nil, nil, UINT(RDW_INVALIDATE | RDW_ALLCHILDREN))
    }
}

private func win32MovePress(to point: (x: Double, y: Double)) {
    guard let (press, window, _) = win32DragPressState else { return }
    press.move(to: point)
    // A drag began from a button or a tap inside: they don't get the click.
    if press.active != nil { win32TakeDragCapture(window) }
    win32RepaintDrag(press)
}

/// Returns whether a drag took the press, and the window the press began on.
private func win32ReleasePress(at point: (x: Double, y: Double)) -> (took: Bool, target: HWND)? {
    guard let (press, _, target) = win32DragPressState else { return nil }
    win32EndPress()
    let took = press.release(at: point)
    if let view = (press.active?.view ?? press.drags.first?.view) as? HWND, IsWindow(view) {
        RedrawWindow(view, nil, nil, UINT(RDW_INVALIDATE | RDW_ALLCHILDREN))
    }
    return (took, target)
}

/// End the press, calling nothing.
private func win32EndPress() {
    if win32DragReleaseWatch != 0 {
        KillTimer(nil, win32DragReleaseWatch)
        win32DragReleaseWatch = 0
    }
    guard let (_, window, _) = win32DragPressState else { return }
    win32DragPressState = nil
    RemoveWindowSubclass(window, win32DragCaptureProc, dragCaptureSubclassID)
    if GetCapture() == window { ReleaseCapture() }
}

private func hasLeftButton(_ wParam: WPARAM) -> Bool { (UInt(wParam) & UInt(MK_LBUTTON)) != 0 }

/// On a drag view's windows: presses begin here, and moves and the release
/// come here while a button inside holds the capture.
private let win32DragProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, _) in
    guard let hwnd else { return 0 }
    switch uMsg {
    case UINT(WM_LBUTTONDOWN):
        let result = DefSubclassProc(hwnd, uMsg, wParam, lParam)
        win32BeginPress(on: hwnd, at: screenPoint(hwnd, lParam))
        return result

    case UINT(WM_MOUSEMOVE):
        // Only moves with the left button down are drag steps. Taking the
        // capture makes Windows send a move at the real cursor, which may
        // be anywhere (and, in tests, carries no button) (#392).
        if win32DragPressState != nil, hasLeftButton(wParam) {
            win32MovePress(to: screenPoint(hwnd, lParam))
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    case UINT(WM_LBUTTONUP):
        guard let (took, _) = win32ReleasePress(at: screenPoint(hwnd, lParam)) else { break }
        if took {
            // The drag took it: the button or tap here gets no click.
            if GetCapture() == hwnd { ReleaseCapture() }
            return 0
        }

    case UINT(WM_CAPTURECHANGED):
        // The button inside that held the press lost it to another window:
        // the system canceled the press.
        if let state = win32DragPressState, !win32TakingDragCapture, GetCapture() != state.window {
            win32EndPress()
        }

    case UINT(WM_NCDESTROY):
        win32DragRegistrations[hwnd] = nil
        RemoveWindowSubclass(hwnd, win32DragProc, uIdSubclass)

    default:
        break
    }
    return DefSubclassProc(hwnd, uMsg, wParam, lParam)
}

/// The release of the press, at `point` on the screen, as the window
/// with the capture got it.
private func win32FinishPress(at point: (x: Double, y: Double), window: HWND, wParam: WPARAM) {
    guard let (took, target) = win32ReleasePress(at: point) else { return }
    // No drag took it: the window it began on gets its release, for a
    // tap around the drags.
    if !took, target != window, IsWindow(target) {
        var client = POINT(x: LONG(point.x), y: LONG(point.y))
        ScreenToClient(target, &client)
        let lp = LPARAM(UInt16(bitPattern: Int16(truncatingIfNeeded: client.x)))
            | (LPARAM(UInt16(bitPattern: Int16(truncatingIfNeeded: client.y))) << 16)
        SendMessageW(target, UINT(WM_LBUTTONUP), wParam, lp)
    }
}

/// Whether the left mouse button is down now, on the device. Tests, whose
/// presses are messages, replace it.
var win32LeftButtonIsDown: () -> Bool = { GetAsyncKeyState(Int32(VK_LBUTTON)) < 0 }

/// Watches the button during a real press.
private var win32DragReleaseWatch: UINT_PTR = 0

/// The button is up and no release came (it may not, as when it's let go
/// outside the window): the press ends there, as a release at the
/// cursor. Otherwise the drag would go on with the next press anywhere.
/// A timer runs only when the queue is empty, so a release on its way is
/// handled first.
private let win32DragReleaseWatchProc: TIMERPROC = { _, _, _, _ in
    guard let (_, window, _) = win32DragPressState else {
        if win32DragReleaseWatch != 0 { KillTimer(nil, win32DragReleaseWatch); win32DragReleaseWatch = 0 }
        return
    }
    guard !win32LeftButtonIsDown() else { return }
    var cursor = POINT()
    GetCursorPos(&cursor)
    win32FinishPress(at: (Double(cursor.x), Double(cursor.y)), window: window, wParam: 0)
}

/// On the top-level window during a press: it holds the capture, so the
/// moves and the release come here, wherever the pointer is and whatever
/// a rebuild did to the views.
private let win32DragCaptureProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, _) in
    guard let hwnd, let state = win32DragPressState, state.window == hwnd else {
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
    switch uMsg {
    case UINT(WM_MOUSEMOVE):
        if hasLeftButton(wParam) { win32MovePress(to: screenPoint(hwnd, lParam)) }
        return 0

    case UINT(WM_LBUTTONUP):
        win32FinishPress(at: screenPoint(hwnd, lParam), window: hwnd, wParam: wParam)
        return 0

    case UINT(WM_CAPTURECHANGED):
        // Another window took the pointer: the drag ends without onEnded.
        if !win32TakingDragCapture, GetCapture() != hwnd { win32EndPress() }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    case UINT(WM_NCDESTROY):
        win32EndPress()
        RemoveWindowSubclass(hwnd, win32DragCaptureProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

// MARK: - Gesture order

private var win32GestureSequence = 0

/// A number that grows with each gesture view rendered: inner ones render
/// before the ones around them.
func win32NextGestureSequence() -> Int {
    win32GestureSequence += 1
    return win32GestureSequence
}
