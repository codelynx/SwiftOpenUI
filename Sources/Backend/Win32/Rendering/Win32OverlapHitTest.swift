import WinSDK
import CWin32
import CWin32Bridge

// Views drawn over each other are sibling windows: a ZStack's children, a
// `.background(view)` and its content, an `.overlay` and its content. Each
// is made after the one it's drawn over, so it paints last, but Win32 keeps
// the earliest sibling on top for the pointer. A click would go to the view
// beneath (#ZStack { Color.black; buttons } took every click).
//
// So a window in a lower layer answers WM_NCHITTEST with HTTRANSPARENT where
// a later layer has something to hit, and Windows tries the windows beneath
// it, down to that layer. Painting doesn't change. Where the later layers
// have nothing to hit (the empty part of a stack, a Spacer, a hidden view,
// the inside of an outline) the lower layer keeps the pointer, as in SwiftUI.

private let overlapPropName: UnsafePointer<WCHAR> = {
    "SwiftUIOverlappingChildren".withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}()

private let hitsByShapePropName: UnsafePointer<WCHAR> = {
    "SwiftUIHitsByShape".withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}()

private let givesWaySubclassID: UINT_PTR = 70

private let givesWayProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, _) in
    if uMsg == UINT(WM_NCHITTEST), let hwnd, win32LaterLayerTakesPointer(over: hwnd, lParam: lParam) {
        return LRESULT(HTTRANSPARENT)
    }
    if uMsg == UINT(WM_NCDESTROY) {
        RemoveWindowSubclass(hwnd, givesWayProc, uIdSubclass)
    }
    return DefSubclassProc(hwnd, uMsg, wParam, lParam)
}

/// For the windows a rebuild or a lazy row makes later, inside a lower layer.
let win32GivesWaySubclass = (proc: givesWayProc, id: givesWaySubclassID)

/// `container`'s children are drawn over each other, each over the ones
/// made before it: each but the last, and every window inside, gives the
/// pointer to the later ones where they have something to hit.
func win32MarkOverlappingChildren(_ container: HWND) {
    SetPropW(container, overlapPropName, HANDLE(bitPattern: 1))
    var layers: [HWND] = []
    var child = GetWindow(container, UINT(GW_CHILD))
    while let c = child {
        layers.append(c)
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
    for layer in layers.dropLast() { givePointerToLaterLayers(layer) }
}

private func givePointerToLaterLayers(_ hwnd: HWND) {
    var ref: DWORD_PTR = 0
    if !GetWindowSubclass(hwnd, givesWayProc, givesWaySubclassID, &ref) {
        SetWindowSubclass(hwnd, givesWayProc, givesWaySubclassID, 0)
    }
    for child in win32ViewChildren(of: hwnd) { givePointerToLaterLayers(child) }
}

/// A shape is hit only where it draws: not inside an outline, not in the
/// corners of a circle.
func win32MarkHitsByShape(_ hwnd: HWND?) {
    guard let hwnd else { return }
    SetPropW(hwnd, hitsByShapePropName, HANDLE(bitPattern: 1))
}

/// Whether a later layer than one holding `hwnd` has something to hit at
/// the WM_NCHITTEST point in `lParam`, at any level up to the window.
func win32LaterLayerTakesPointer(over hwnd: HWND, lParam: LPARAM) -> Bool {
    let point = POINT(x: Int32(Int16(truncatingIfNeeded: lParam & 0xFFFF)),
                      y: Int32(Int16(truncatingIfNeeded: (lParam >> 16) & 0xFFFF)))
    var layer = hwnd
    while true {
        // A lifted window stands where its placeholder is.
        if let lifted = win32LiftedLayer(lifted: layer) { layer = lifted.placeholder }
        guard win32_GetWindowLongPtrW(layer, GWL_STYLE) & LONG_PTR(WS_CHILD) != 0,
              let parent = GetParent(layer) else { return false }
        if GetPropW(parent, overlapPropName) != nil {
            var later = GetWindow(layer, UINT(GW_HWNDNEXT))
            while let sibling = later {
                if win32HasSomethingToHit(sibling, at: point, in: sibling) { return true }
                later = GetWindow(sibling, UINT(GW_HWNDNEXT))
            }
        }
        layer = parent
    }
}

/// Whether `hwnd` or a window inside it takes the pointer at `point`
/// (screen coordinates). `layer` holds `hwnd`: a gesture from around it
/// doesn't make its empty parts something to hit.
func win32HasSomethingToHit(_ hwnd: HWND, at point: POINT, in layer: HWND) -> Bool {
    guard IsWindowVisible(hwnd) else { return false }
    var rect = RECT()
    GetWindowRect(hwnd, &rect)
    guard point.x >= rect.left, point.x < rect.right, point.y >= rect.top, point.y < rect.bottom else {
        return false
    }
    if let region = CreateRectRgn(0, 0, 0, 0) {
        defer { DeleteObject(region) }
        if GetWindowRgn(hwnd, region) != ERROR,
           !PtInRegion(region, point.x - rect.left, point.y - rect.top) {
            return false
        }
    }
    if win32IsMouseTransparent(hwnd) { return false }
    for child in win32ViewChildren(of: hwnd) where win32HasSomethingToHit(child, at: point, in: layer) {
        return true
    }
    return takesPointerItself(hwnd, at: POINT(x: point.x - rect.left, y: point.y - rect.top),
                              size: (rect.right - rect.left, rect.bottom - rect.top), in: layer)
}

/// Whether `hwnd` itself, not a window inside it, takes the pointer at
/// `point` (window coordinates).
private func takesPointerItself(_ hwnd: HWND, at point: POINT, size: (Int32, Int32), in layer: HWND) -> Bool {
    // A shape is hit where it draws, with a gesture or without.
    if GetPropW(hwnd, hitsByShapePropName) != nil {
        guard let region = win32ShapeCoverageRegion(hwnd, width: size.0, height: size.1) else { return true }
        defer { DeleteObject(region) }
        return PtInRegion(region, point.x, point.y)
    }
    if win32HasPointerGesture(hwnd, from: layer) { return true }
    if isSpacerHwnd(hwnd) || win32IsClearColor(hwnd) { return false }
    switch windowClassName(hwnd) {
    case "SwiftUIStack", "SwiftUIContainer", "SwiftUILiftPlaceholder":
        // Layout only, unless it paints a background.
        return win32PaintsBackground(hwnd)
    default:
        return true
    }
}

private func windowClassName(_ hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 64)
    let length = GetClassNameW(hwnd, &buffer, Int32(buffer.count))
    return String(decoding: buffer[0..<Int(max(0, length))], as: UTF16.self)
}
