import WinSDK
import CWin32
import SwiftOpenUI

/// Default body text size in logical points. Text is measured and drawn at
/// this size × DPI scale unless a font is given, so keep every use on it.
let defaultBodyFontSize: Double = 14

/// Ratio of `hwnd`'s DPI to the 96-DPI baseline (1.5 at 150%).
func dpiScaleFactor(for hwnd: HWND) -> Double {
    Double(win32_GetDpiForWindow(hwnd)) / 96.0
}

// MARK: - Points ↔ pixels (RFC #16 chokepoint)
//
// Every dimension in the core API is a logical point (1pt = 1px at 96 DPI).
// Win32 layout and the 96-DPI-pinned D2D targets work in physical pixels,
// so API values are converted once, where a view is created, with these
// helpers. At 100% they are the identity.

/// Logical points → physical pixels, rounded to the nearest pixel.
func px(_ points: Double, for hwnd: HWND) -> Int32 {
    Int32((points * dpiScaleFactor(for: hwnd)).rounded())
}

/// Logical points → physical pixels for a window that doesn't exist yet,
/// using the system DPI (what a new top-level window opens at).
func pxForNewWindow(_ points: Double) -> Int32 {
    Int32((points * Double(GetDpiForSystem()) / 96.0).rounded())
}

/// Logical points → physical pixels, unrounded (for layout math and D2D).
func pxExact(_ points: Double, for hwnd: HWND) -> Double {
    points * dpiScaleFactor(for: hwnd)
}

/// Physical pixels → logical points, for values handed back to user code
/// (gesture locations, GeometryReader sizes, Canvas sizes).
func pxToPoints(_ pixels: Double, for hwnd: HWND) -> Double {
    pixels / dpiScaleFactor(for: hwnd)
}

/// Measure a text string's size using DirectWrite (preferred) or GDI fallback.
/// DirectWrite provides more accurate sub-pixel measurement than GDI.
public func measureText(_ text: String, hwnd: HWND) -> (width: Int32, height: Int32) {
    // Text renders DPI-scaled, so measure with the scaled default size.
    let dpiScale = Float(dpiScaleFactor(for: hwnd))
    // Try DirectWrite first — more accurate and consistent with D2D rendering
    if let fmt = D2DRenderer.shared.textFormat(fontSize: Float(defaultBodyFontSize) * dpiScale) {
        let (w, h) = D2DRenderer.shared.measureText(text, format: fmt)
        if w > 0 || h > 0 {
            return (width: Int32(w) + px(4, for: hwnd), height: Int32(h) + px(2, for: hwnd))
        }
    }

    // GDI fallback
    let hdc = GetDC(hwnd)
    defer { ReleaseDC(hwnd, hdc) }

    var size = SIZE()
    text.withCString(encodedAs: UTF16.self) { wstr in
        let len = Int32(wcslen(wstr))
        win32_GetTextExtentPoint32W(hdc, wstr, len, &size)
    }

    return (width: Int32(Double(size.cx) * Double(dpiScale)), height: Int32(Double(size.cy) * Double(dpiScale)))
}

/// Measure text with a specific font family using DirectWrite.
public func measureText(_ text: String, fontFamily: String, hwnd: HWND) -> (width: Int32, height: Int32) {
    let dpiScale = Float(dpiScaleFactor(for: hwnd))
    if let fmt = D2DRenderer.shared.textFormat(fontFamily: fontFamily, fontSize: Float(defaultBodyFontSize) * dpiScale) {
        let (w, h) = D2DRenderer.shared.measureText(text, format: fmt)
        if w > 0 || h > 0 {
            return (width: Int32(w) + px(4, for: hwnd), height: Int32(h) + px(2, for: hwnd))
        }
    }
    return measureText(text, hwnd: hwnd)
}

/// Measure text with a specific font using DirectWrite.
public func measureTextWithFont(_ text: String, font: SwiftOpenUI.Font, hwnd: HWND) -> (width: Int32, height: Int32) {
    let (fontSize, bold, italic) = fontParameters(for: font, hwnd: hwnd)
    if let fmt = D2DRenderer.shared.textFormat(fontSize: fontSize, bold: bold, italic: italic) {
        let (w, h) = D2DRenderer.shared.measureText(text, format: fmt)
        return (width: Int32(w) + px(4, for: hwnd), height: Int32(h) + px(2, for: hwnd))
    }
    return measureText(text, hwnd: hwnd)
}

/// Extract DirectWrite parameters from a Font enum.
func fontParameters(for font: SwiftOpenUI.Font, hwnd: HWND) -> (fontSize: Float, bold: Bool, italic: Bool) {
    let scale = Float(dpiScaleFactor(for: hwnd))

    switch font {
    case .largeTitle:  return (28 * scale, false, false)
    case .title:       return (24 * scale, false, false)
    case .title2:      return (20 * scale, false, false)
    case .title3:      return (18 * scale, false, false)
    case .headline:    return (14 * scale, true, false)
    case .subheadline: return (12 * scale, false, false)
    case .body:        return (Float(defaultBodyFontSize) * scale, false, false)
    case .callout:     return (12 * scale, false, false)
    case .footnote:    return (10 * scale, false, false)
    case .caption:     return (12 * scale, false, false)
    case .caption2:    return (10 * scale, false, false)
    case .custom(let size, let w, _):
        let bold = w == .bold || w == .semibold || w == .heavy || w == .black
        return (Float(size) * scale, bold, false)
    }
}

// MARK: - Stack layout

enum StackDirection {
    case vertical
    case horizontal
}

/// Layout metadata stored on stack container HWNDs.
class StackLayoutInfo {
    let direction: StackDirection
    let spacing: Int32
    let children: [HWND]
    let flexibleIndices: Set<Int>
    /// Cross-axis alignment: 0 = leading, 1 = center, 2 = trailing
    let crossAlignment: Int
    /// Each child's natural (intrinsic) size, captured at creation time and
    /// updated by `winPropagateNaturalSize` when a child's size changes.
    /// Used to avoid stretching leaf controls to fill the cross-axis.
    var naturalSizes: [(width: Int32, height: Int32)]
    /// False where the natural size can't be derived from this row alone
    /// (grid rows share column widths), so propagation stops below it.
    var tracksNaturalSize = true
    /// The stack was given no spacing, so each gap is SwiftUI's default
    /// for its two neighbors (`defaultStackSpacing`), not `spacing`.
    var usesDefaultSpacing = false

    init(direction: StackDirection, spacing: Int32, children: [HWND],
         flexibleIndices: Set<Int>, crossAlignment: Int = 1) {
        self.direction = direction
        self.spacing = spacing
        self.children = children
        self.flexibleIndices = flexibleIndices
        self.crossAlignment = crossAlignment
        // Capture natural sizes now, before any layout stretches them
        self.naturalSizes = children.map { child in
            var r = RECT()
            GetWindowRect(child, &r)
            return (width: r.right - r.left, height: r.bottom - r.top)
        }
    }
}

/// Compute the natural (intrinsic) size of a stack from its children's
/// current sizes.
func computeNaturalSize(info: StackLayoutInfo) -> (width: Int32, height: Int32) {
    let sizes = info.children.map { child -> (width: Int32, height: Int32) in
        var childRect = RECT()
        GetWindowRect(child, &childRect)
        return (childRect.right - childRect.left, childRect.bottom - childRect.top)
    }
    return stackNaturalSize(info: info, childSizes: sizes)
}

/// A stack's natural size from its children's sizes: their sum along the
/// axis, with a Spacer counted at its minLength and no spacing beside a
/// Spacer (#131), and the largest across it.
func stackNaturalSize(info: StackLayoutInfo,
                      childSizes: [(width: Int32, height: Int32)]) -> (width: Int32, height: Int32) {
    let spacers = info.children.map(isSpacerHwnd)
    var totalMain: Int32 = 0
    var maxCross: Int32 = 0
    for (i, size) in childSizes.enumerated() {
        let along = info.direction == .horizontal ? size.width : size.height
        let across = info.direction == .horizontal ? size.height : size.width
        totalMain += i < spacers.count && spacers[i] ? spacerMinLength(info.children[i]) : along
        maxCross = max(maxCross, across)
    }
    totalMain += stackGaps(info, isSpacer: spacers).reduce(0, +)
    switch info.direction {
    case .vertical:
        return (width: maxCross, height: totalMain)
    case .horizontal:
        return (width: totalMain, height: maxCross)
    }
}

func performVerticalLayout(container: HWND, info: StackLayoutInfo) {
    var rect = RECT()
    GetClientRect(container, &rect)
    let totalWidth = rect.right - rect.left
    let totalHeight = rect.bottom - rect.top

    guard !info.children.isEmpty else { return }

    // VStack: children keep their natural width unless they're a container
    // that should expand (stacks, viewhosts, etc.), and are as tall as they
    // are at that width: a wrapping text grows (#342).
    let placements = info.children.indices.map { vStackChildWidth(info: info, index: $0, totalWidth: totalWidth) }
    let lengths = info.children.indices.map { i in
        win32HeightForWidth(info.children[i], placements[i].width, natural: info.naturalSizes[i])
    }
    let (ys, heights) = stackMainAxisLayout(info: info, available: totalHeight, axis: .vertical,
                                            naturalLengths: lengths)

    for (i, child) in info.children.enumerated() {
        SetWindowPos(child, nil, placements[i].x, ys[i], placements[i].width, heights[i], UINT(SWP_NOZORDER))
    }
}

func performHorizontalLayout(container: HWND, info: StackLayoutInfo) {
    var rect = RECT()
    GetClientRect(container, &rect)
    let totalWidth = rect.right - rect.left
    let totalHeight = rect.bottom - rect.top

    guard !info.children.isEmpty else { return }

    let (xs, widths) = stackMainAxisLayout(info: info, available: totalWidth, axis: .horizontal)

    for (i, child) in info.children.enumerated() {
        let x = xs[i]
        let childWidth = widths[i]

        // HStack: children keep their natural height unless they're a container
        let naturalH = info.naturalSizes[i].height
        let childHeight: Int32
        let childY: Int32

        if shouldExpandHeight(child) && expandMaxHeight(child).map({ $0 < totalHeight }) == true {
            // Bounded expansion: grow to the cap, aligned like a leaf
            childHeight = expandMaxHeight(child)!
            switch info.crossAlignment {
            case 0:  childY = 0
            case 2:  childY = totalHeight - childHeight
            default: childY = (totalHeight - childHeight) / 2
            }
        } else if shouldExpandHeight(child) || naturalH == 0 || info.flexibleIndices.contains(i) {
            childHeight = totalHeight
            childY = 0
        } else {
            // As tall as it is at its width: a wrapping text grows (#342).
            childHeight = min(win32HeightForWidth(child, childWidth, natural: info.naturalSizes[i]), totalHeight)
            switch info.crossAlignment {
            case 0:  childY = 0                                 // top
            case 2:  childY = totalHeight - childHeight         // bottom
            default: childY = (totalHeight - childHeight) / 2   // center
            }
        }

        SetWindowPos(child, nil, x, childY, childWidth, childHeight, UINT(SWP_NOZORDER))
    }
}

/// Each child's position and length along a stack's main axis, in pixels.
/// SwiftUI adds no spacing beside a Spacer; the length is split by
/// `distributeStackSpace` (#131): fixed children keep their natural size,
/// Spacers keep their minLength, other flexible children share the rest,
/// and Spacers take what's still left.
func stackMainAxisLayout(info: StackLayoutInfo, available: Int32,
                         axis: StackDirection,
                         naturalLengths: [Int32]? = nil) -> (positions: [Int32], lengths: [Int32]) {
    let children = info.children
    let spacers = children.map(isSpacerHwnd)
    let gaps = stackGaps(info, isSpacer: spacers)

    let flexChildren: [StackFlexChild] = children.indices.map { i in
        let child = children[i]
        if spacers[i] {
            return .spacer(minLength: Double(spacerMinLength(child)))
        }
        let expands = axis == .horizontal ? shouldExpandWidth(child) : shouldExpandHeight(child)
        if expands || info.flexibleIndices.contains(i) {
            let cap = axis == .horizontal ? expandMaxWidth(child) : expandMaxHeight(child)
            let floor = axis == .horizontal ? expandMinWidth(child) : expandMinHeight(child)
            return .flexible(min: Double(floor ?? 0), max: cap.map(Double.init),
                             priority: layoutPriority(child))
        }
        let natural = naturalLengths?[i]
            ?? (axis == .horizontal ? info.naturalSizes[i].width : info.naturalSizes[i].height)
        return .fixed(Double(natural))
    }
    var sizes = distributeStackSpace(
        Double(available - gaps.reduce(0, +)), children: flexChildren)
    // An HStack too narrow for its children squeezes the ones that can
    // wrap (#342 phase 2). A grid row shares its columns' widths; it isn't
    // squeezed on its own.
    if axis == .horizontal, info.tracksNaturalSize {
        let fixed = Set(flexChildren.indices.filter {
            if case .fixed = flexChildren[$0] { return true } else { return false }
        })
        sizes = win32CompressHStack(info: info, sizes: sizes, fixed: fixed,
                                    available: Double(available - gaps.reduce(0, +)))
    }

    // Round each edge rather than each length, so the rounding doesn't add up.
    var positions: [Int32] = []
    var lengths: [Int32] = []
    var edge = 0.0
    for (i, size) in sizes.enumerated() {
        let start = Int32(edge.rounded())
        edge += size
        let end = Int32(edge.rounded())
        positions.append(start)
        lengths.append(end - start)
        if i < gaps.count { edge += Double(gaps[i]) }
    }
    return (positions, lengths)
}

/// The spacing after each child but the last: `spacing`, or 0 when either
/// neighbor is a Spacer.
func stackGaps(isSpacer: [Bool], spacing: Int32) -> [Int32] {
    guard isSpacer.count > 1 else { return [] }
    return (0..<(isSpacer.count - 1)).map { i in
        isSpacer[i] || isSpacer[i + 1] ? 0 : spacing
    }
}

/// The stack's gaps between its children: `spacing`, or with default
/// spacing in a VStack, SwiftUI's default for each pair of neighbors (0
/// between text-like ones). None beside a Spacer.
func stackGaps(_ info: StackLayoutInfo, isSpacer: [Bool]) -> [Int32] {
    var gaps = stackGaps(isSpacer: isSpacer, spacing: info.spacing)
    guard info.usesDefaultSpacing, info.direction == .vertical else { return gaps }
    let standard = resolveStackSpacing(stackDefaultSpacing)
    for i in gaps.indices where gaps[i] != 0 {
        let points = defaultStackSpacing(
            between: win32VerticalSpacingEdge(info.children[i], top: false),
            and: win32VerticalSpacingEdge(info.children[i + 1], top: true),
            axis: .vertical)
        // `spacing` is the standard gap in pixels; scale from it.
        gaps[i] = points == standard ? info.spacing
            : Int32((Double(info.spacing) * Double(points) / Double(standard)).rounded())
    }
    return gaps
}

// MARK: - ZStack layout

class ZStackLayoutInfo {
    let alignment: SwiftOpenUI.Alignment
    let children: [HWND]
    /// Each child's natural size, captured at creation time and updated by
    /// `winPropagateNaturalSize`. Layout still reads the children's rects.
    var naturalSizes: [(width: Int32, height: Int32)]

    init(alignment: SwiftOpenUI.Alignment, children: [HWND]) {
        self.alignment = alignment
        self.children = children
        self.naturalSizes = children.map { child in
            var r = RECT()
            GetWindowRect(child, &r)
            return (width: r.right - r.left, height: r.bottom - r.top)
        }
    }
}

func computeZStackNaturalSize(info: ZStackLayoutInfo) -> (width: Int32, height: Int32) {
    var maxW: Int32 = 0
    var maxH: Int32 = 0

    for child in info.children {
        var childRect = RECT()
        GetWindowRect(child, &childRect)
        maxW = max(maxW, childRect.right - childRect.left)
        maxH = max(maxH, childRect.bottom - childRect.top)
    }

    return (width: maxW, height: maxH)
}

func performZStackLayout(container: HWND, info: ZStackLayoutInfo) {
    var rect = RECT()
    GetClientRect(container, &rect)
    let containerW = rect.right - rect.left
    let containerH = rect.bottom - rect.top

    for (index, child) in info.children.enumerated() {
        if isSpacerHwnd(child) || isColorExpandHwnd(child) {
            // Spacers and Color views fill the entire container in ZStack
            SetWindowPos(child, nil, 0, 0, containerW, containerH, UINT(SWP_NOZORDER))
            continue
        }

        var childRect = RECT()
        GetWindowRect(child, &childRect)
        var naturalW = childRect.right - childRect.left
        var naturalH = childRect.bottom - childRect.top
        // A child narrower than its natural width, or one that would be,
        // is as wide as fits and as tall as it is then: a wrapping text
        // grows (#342), and gets its width back when there's room.
        if index < info.naturalSizes.count, !shouldExpandWidth(child) {
            let natural = info.naturalSizes[index]
            if natural.width > containerW || naturalW < natural.width {
                naturalW = min(natural.width, containerW)
                naturalH = win32HeightForWidth(child, naturalW, natural: natural)
            }
        }

        // Expand children that have expand flags (e.g. frame(maxWidth: .infinity))
        let childW = shouldExpandWidth(child) ? min(containerW, expandMaxWidth(child) ?? containerW) : naturalW
        let childH = shouldExpandHeight(child) ? min(containerH, expandMaxHeight(child) ?? containerH) : naturalH

        let x: Int32
        let y: Int32

        switch info.alignment {
        case .topLeading:
            x = 0; y = 0
        case .top:
            x = (containerW - childW) / 2; y = 0
        case .topTrailing:
            x = containerW - childW; y = 0
        case .leading:
            x = 0; y = (containerH - childH) / 2
        case .center:
            x = (containerW - childW) / 2; y = (containerH - childH) / 2
        case .trailing:
            x = containerW - childW; y = (containerH - childH) / 2
        case .bottomLeading:
            x = 0; y = containerH - childH
        case .bottom:
            x = (containerW - childW) / 2; y = containerH - childH
        case .bottomTrailing:
            x = containerW - childW; y = containerH - childH
        }

        SetWindowPos(child, nil, x, y, childW, childH, UINT(SWP_NOZORDER))
    }
}

// MARK: - Spacer detection

/// Property name used to mark an HWND as a Spacer.
let spacerPropName: UnsafePointer<WCHAR> = {
    "SwiftUISpacer".withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}()

let expandWidthPropName: UnsafePointer<WCHAR> = {
    "SwiftUIExpandWidth".withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}()

let expandHeightPropName: UnsafePointer<WCHAR> = {
    "SwiftUIExpandHeight".withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}()

/// Check if an HWND is a Spacer.
func isSpacerHwnd(_ hwnd: HWND) -> Bool {
    return GetPropW(hwnd, spacerPropName) != nil
}

/// Mark `hwnd` as a Spacer that keeps at least `minLength` pixels in a stack.
/// The property holds minLength + 1, so a minLength of 0 still marks it.
func markSpacer(_ hwnd: HWND, minLength: Int32) {
    SetPropW(hwnd, spacerPropName, HANDLE(bitPattern: Int(max(0, minLength)) + 1))
}

/// The minimum length, in pixels, of a Spacer marked by `markSpacer`.
func spacerMinLength(_ hwnd: HWND) -> Int32 {
    guard let value = GetPropW(hwnd, spacerPropName) else { return 0 }
    return Int32(max(0, Int(bitPattern: value) - 1))
}

let dividerPropName: UnsafePointer<WCHAR> = {
    "SwiftUIDivider".withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}()

/// Check if an HWND is a Divider.
func isDividerHwnd(_ hwnd: HWND) -> Bool {
    return GetPropW(hwnd, dividerPropName) != nil
}

func markExpandWidth(_ hwnd: HWND) {
    SetPropW(hwnd, expandWidthPropName, HANDLE(bitPattern: 1))
}

func markExpandHeight(_ hwnd: HWND) {
    SetPropW(hwnd, expandHeightPropName, HANDLE(bitPattern: 1))
}

// MARK: - Bounded expansion
//
// A flexible frame with a finite max (`.frame(minWidth: 40, maxWidth: 100)`)
// expands like `.infinity` but stops at its max. The cap is stored next to
// the expand flag, carried up through single-child wrappers, and applied by
// the parent layout. Stacks propagate the flag without a cap.

private let expandMaxWidthPropName: UnsafePointer<WCHAR> = makePropName("SwiftUI_ExpandMaxW")
private let expandMaxHeightPropName: UnsafePointer<WCHAR> = makePropName("SwiftUI_ExpandMaxH")

private func makePropName(_ name: String) -> UnsafePointer<WCHAR> {
    name.withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}

// Stored as value + 1 so a 0 cap is distinguishable from "no prop".
func setExpandMaxWidth(_ hwnd: HWND, _ value: Int32) {
    SetPropW(hwnd, expandMaxWidthPropName, HANDLE(bitPattern: Int(max(0, value)) + 1))
}

func setExpandMaxHeight(_ hwnd: HWND, _ value: Int32) {
    SetPropW(hwnd, expandMaxHeightPropName, HANDLE(bitPattern: Int(max(0, value)) + 1))
}

/// A frame max as a pixel cap, or nil when it's effectively unbounded
/// (infinite, NaN, or too large for Int32; converting those would trap).
func pixelCap(_ value: Double) -> Int32? {
    guard value.isFinite, value < Double(Int32.max) else { return nil }
    return Int32(max(0, ceil(value)))
}

/// Remove expand flags and caps, e.g. before re-deriving them on rebuild.
func clearExpandFlags(_ hwnd: HWND) {
    RemovePropW(hwnd, expandWidthPropName)
    RemovePropW(hwnd, expandHeightPropName)
    RemovePropW(hwnd, expandMaxWidthPropName)
    RemovePropW(hwnd, expandMaxHeightPropName)
    RemovePropW(hwnd, expandMinWidthPropName)
    RemovePropW(hwnd, expandMinHeightPropName)
}

/// The max width an expanding view may take, or nil when it's unbounded.
func expandMaxWidth(_ hwnd: HWND) -> Int32? {
    guard let raw = GetPropW(hwnd, expandMaxWidthPropName) else { return nil }
    return Int32(Int(bitPattern: raw) - 1)
}

func expandMaxHeight(_ hwnd: HWND) -> Int32? {
    guard let raw = GetPropW(hwnd, expandMaxHeightPropName) else { return nil }
    return Int32(Int(bitPattern: raw) - 1)
}

// An expanding view's own minimum (`.frame(minWidth:maxWidth: .infinity)`),
// carried up like the cap; a stack won't squeeze it below this (#138).
private let expandMinWidthPropName: UnsafePointer<WCHAR> = makePropName("SwiftUI_ExpandMinW")
private let expandMinHeightPropName: UnsafePointer<WCHAR> = makePropName("SwiftUI_ExpandMinH")

func setExpandMinWidth(_ hwnd: HWND, _ value: Int32) {
    SetPropW(hwnd, expandMinWidthPropName, HANDLE(bitPattern: Int(max(0, value)) + 1))
}

func setExpandMinHeight(_ hwnd: HWND, _ value: Int32) {
    SetPropW(hwnd, expandMinHeightPropName, HANDLE(bitPattern: Int(max(0, value)) + 1))
}

func expandMinWidth(_ hwnd: HWND) -> Int32? {
    guard let raw = GetPropW(hwnd, expandMinWidthPropName) else { return nil }
    return Int32(Int(bitPattern: raw) - 1)
}

func expandMinHeight(_ hwnd: HWND) -> Int32? {
    guard let raw = GetPropW(hwnd, expandMinHeightPropName) else { return nil }
    return Int32(Int(bitPattern: raw) - 1)
}

// `.layoutPriority`, carried up through single-child wrappers so a stack
// sees it on its own child (#138). Stored as the Double's bit pattern; 0.0's
// pattern is 0, so "no prop" reads as priority 0.
private let layoutPriorityPropName: UnsafePointer<WCHAR> = makePropName("SwiftUI_LayoutPriority")

func setLayoutPriority(_ hwnd: HWND, _ priority: Double) {
    if priority == 0 {
        RemovePropW(hwnd, layoutPriorityPropName)
    } else {
        SetPropW(hwnd, layoutPriorityPropName, HANDLE(bitPattern: Int(Int64(bitPattern: priority.bitPattern))))
    }
}

func layoutPriority(_ hwnd: HWND) -> Double {
    guard let raw = GetPropW(hwnd, layoutPriorityPropName) else { return 0 }
    return Double(bitPattern: UInt64(bitPattern: Int64(Int(bitPattern: raw))))
}

/// Give `container` its child's layoutPriority, unless it has its own.
func inheritLayoutPriority(from child: HWND, to container: HWND) {
    let priority = layoutPriority(child)
    if priority != 0 && GetPropW(container, layoutPriorityPropName) == nil {
        setLayoutPriority(container, priority)
    }
}

/// Copy a single child's expand flags (and caps) onto its wrapper. By
/// default the size the wrapper adds around the child (padding, border) is
/// measured and added to the cap, so call it right after sizing the
/// container to fit the child. Pass `extraWidth`/`extraHeight` when the
/// container's current size isn't child + insets (e.g. a ViewHost that the
/// parent has already stretched).
func propagateExpandFlags(from child: HWND, to container: HWND,
                          extraWidth: Int32? = nil, extraHeight: Int32? = nil) {
    var childRect = RECT(), containerRect = RECT()
    GetWindowRect(child, &childRect)
    GetWindowRect(container, &containerRect)
    if shouldExpandWidth(child) {
        markExpandWidth(container)
        if let cap = expandMaxWidth(child) {
            let extra = extraWidth
                ?? (containerRect.right - containerRect.left) - (childRect.right - childRect.left)
            setExpandMaxWidth(container, cap + max(0, extra))
        }
    }
    if shouldExpandHeight(child) {
        markExpandHeight(container)
        if let cap = expandMaxHeight(child) {
            let extra = extraHeight
                ?? (containerRect.bottom - containerRect.top) - (childRect.bottom - childRect.top)
            setExpandMaxHeight(container, cap + max(0, extra))
        }
    }
    if shouldExpandWidth(child), let floor = expandMinWidth(child) {
        let extra = extraWidth
            ?? (containerRect.right - containerRect.left) - (childRect.right - childRect.left)
        setExpandMinWidth(container, floor + max(0, extra))
    }
    if shouldExpandHeight(child), let floor = expandMinHeight(child) {
        let extra = extraHeight
            ?? (containerRect.bottom - containerRect.top) - (childRect.bottom - childRect.top)
        setExpandMinHeight(container, floor + max(0, extra))
    }
    inheritLayoutPriority(from: child, to: container)
}

func shouldExpandWidth(_ hwnd: HWND) -> Bool {
    GetPropW(hwnd, expandWidthPropName) != nil
}

func shouldExpandHeight(_ hwnd: HWND) -> Bool {
    GetPropW(hwnd, expandHeightPropName) != nil
}

/// Erase a wrapper/container HWND using the brush provided by its parent
/// chain, falling back to the system window brush when no custom background
/// is active. This keeps stretched layout wrappers visually transparent.
func eraseWithInheritedBackground(hwnd: HWND, wParam: WPARAM) -> LRESULT {
    let hdc = HDC(bitPattern: Int(bitPattern: UInt(wParam)))
    var rect = RECT()
    GetClientRect(hwnd, &rect)

    if let parent = GetParent(hwnd) {
        let brushResult = SendMessageW(parent, UINT(WM_CTLCOLORSTATIC), wParam, LPARAM(Int(bitPattern: hwnd)))
        if let brush = HBRUSH(bitPattern: Int(brushResult)) {
            // Hollow (in a ZStack): a view beneath shows through, so paint
            // nothing. With nothing beneath, nothing would paint there:
            // paint what is behind.
            var logBrush = LOGBRUSH()
            if GetObjectW(brush, Int32(MemoryLayout<LOGBRUSH>.size), &logBrush) > 0,
               logBrush.lbStyle == UINT(BS_NULL), !win32HasViewBeneath(hwnd) {
                let c = inheritedBackgroundColor(for: hwnd)
                let solid = CreateSolidBrush(win32_RGB(UInt8((c.r * 255).rounded()), UInt8((c.g * 255).rounded()),
                                                       UInt8((c.b * 255).rounded())))
                FillRect(hdc, &rect, solid)
                DeleteObject(solid)
                return 1
            }
            FillRect(hdc, &rect, brush)
            return 1
        }
    }

    FillRect(hdc, &rect, GetSysColorBrush(COLOR_WINDOW))
    return 1
}

/// Whether a visible view overlaps `hwnd` as a sibling of it or of one of
/// its ancestors, up to its top-level window: one that may show through
/// where `hwnd` doesn't paint. Windows with an empty region (a lifted
/// layer's placeholder) draw nothing and don't count, nor do lifted
/// layers and their halos, which are above.
func win32HasViewBeneath(_ hwnd: HWND) -> Bool {
    var rect = RECT()
    GetWindowRect(hwnd, &rect)
    var node = hwnd
    while win32_GetWindowLongPtrW(node, GWL_STYLE) & LONG_PTR(WS_CHILD) != 0, let parent = GetParent(node) {
        var sibling = GetWindow(parent, UINT(GW_CHILD))
        while let other = sibling {
            defer { sibling = GetWindow(other, UINT(GW_HWNDNEXT)) }
            // Lifted layers are raised above everything in their root.
            guard other != node, IsWindowVisible(other), !win32IsLiftedOverlay(other) else { continue }
            var r = RECT(), overlap = RECT()
            GetWindowRect(other, &r)
            guard IntersectRect(&overlap, &rect, &r) else { continue }
            if let region = CreateRectRgn(0, 0, 0, 0) {
                let kind = GetWindowRgn(other, region)
                DeleteObject(region)
                if kind == NULLREGION { continue }
            }
            return true
        }
        node = parent
    }
    return false
}

/// The background color inherited from `hwnd`'s parent chain (as 0...1 RGB),
/// for D2D surfaces that must clear to whatever is behind them. Falls back
/// to the system window color when no ancestor supplies a solid brush.
/// A hollow brush (e.g. from a ZStack) has no color, so keep looking above it.
func inheritedBackgroundColor(for hwnd: HWND) -> (r: Float, g: Float, b: Float) {
    var color = GetSysColor(COLOR_WINDOW)
    if let parent = GetParent(hwnd) {
        let hdc = GetDC(hwnd)
        let brushResult = SendMessageW(parent, UINT(WM_CTLCOLORSTATIC),
                                       WPARAM(UInt(bitPattern: hdc)), LPARAM(Int(bitPattern: hwnd)))
        ReleaseDC(hwnd, hdc)
        if brushResult != 0, let brush = HBRUSH(bitPattern: Int(brushResult)) {
            var logBrush = LOGBRUSH()
            GetObjectW(brush, Int32(MemoryLayout<LOGBRUSH>.size), &logBrush)
            if logBrush.lbStyle == UINT(BS_NULL) {
                return inheritedBackgroundColor(for: parent)
            }
            color = logBrush.lbColor
        }
    }
    return (Float(win32_GetRValue(color)) / 255.0,
            Float(win32_GetGValue(color)) / 255.0,
            Float(win32_GetBValue(color)) / 255.0)
}

/// Bumped whenever the background behind existing windows may change in
/// place (reparenting, a custom button's pressed state, ViewHost rebuilds,
/// system colors). Otherwise backgrounds only appear on newly created
/// windows, whose own caches start empty.
private(set) var inheritedBackgroundGeneration = 0

func invalidateInheritedBackgrounds() {
    inheritedBackgroundGeneration &+= 1
}

/// Per-control cache for `inheritedBackgroundColor(for:)`, which walks the
/// whole WM_CTLCOLORSTATIC chain (and restarts above every ZStack) and costs
/// ~0.15–2 ms in deep trees. Keep one on each D2D control's state object
/// so it dies with the window.
struct InheritedBackgroundCache {
    private var generation = -1
    private var cached: (r: Float, g: Float, b: Float) = (1, 1, 1)

    mutating func color(for hwnd: HWND) -> (r: Float, g: Float, b: Float) {
        if generation != inheritedBackgroundGeneration {
            cached = inheritedBackgroundColor(for: hwnd)
            generation = inheritedBackgroundGeneration
        }
        return cached
    }
}

// MARK: - Stack container class

let stackContainerClassName: UnsafePointer<WCHAR> = {
    "SwiftUIStack".withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}()

private var stackClassRegistered = false

func registerStackClassIfNeeded(hInstance: HINSTANCE) {
    guard !stackClassRegistered else { return }
    stackClassRegistered = true

    var wc = WNDCLASSEXW()
    wc.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
    wc.style = UINT(CS_HREDRAW | CS_VREDRAW)
    wc.lpfnWndProc = DefWindowProcW
    wc.hInstance = hInstance
    wc.hbrBackground = GetSysColorBrush(COLOR_WINDOW)
    wc.lpszClassName = stackContainerClassName

    RegisterClassExW(&wc)
}

// MARK: - Subclass proc for stack containers

/// Subclass proc for stack containers — handles WM_SIZE to re-layout children.
let stackLayoutProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    switch uMsg {
    case UINT(WM_SIZE):
        if win32DefersLayout(hwnd) { return 0 }
        if dwRefData != 0 {
            let info = Unmanaged<StackLayoutInfo>.fromOpaque(
                UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
            ).takeUnretainedValue()

            switch info.direction {
            case .vertical:
                performVerticalLayout(container: hwnd!, info: info)
            case .horizontal:
                performHorizontalLayout(container: hwnd!, info: info)
            }
        }
        return 0

    case UINT(WM_COMMAND):
        if lParam != 0, let childHwnd = HWND(bitPattern: Int(lParam)) {
            SendMessageW(childHwnd, uMsg, wParam, lParam)
        }
        if let root = findRootWindow(from: hwnd!) as HWND? {
            return SendMessageW(root, uMsg, wParam, lParam)
        }
        return 0

    case UINT(WM_HSCROLL), UINT(WM_VSCROLL):
        if lParam != 0, let childHwnd = HWND(bitPattern: Int(lParam)) {
            return SendMessageW(childHwnd, uMsg, wParam, lParam)
        }
        return 0

    case UINT(WM_ERASEBKGND):
        return eraseWithInheritedBackground(hwnd: hwnd!, wParam: wParam)

    case UINT(WM_CTLCOLORSTATIC), UINT(WM_CTLCOLORBTN):
        // Forward to parent so BackgroundView ancestors can set their brush.
        if let parent = GetParent(hwnd!) {
            return SendMessageW(parent, uMsg, wParam, lParam)
        }
        let hdc = HDC(bitPattern: Int(bitPattern: UInt(wParam)))
        SetBkMode(hdc, TRANSPARENT)
        return LRESULT(Int(bitPattern: GetSysColorBrush(COLOR_WINDOW)))

    case UINT(WM_NCDESTROY):
        if dwRefData != 0 {
            Unmanaged<StackLayoutInfo>.fromOpaque(
                UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
            ).release()
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

/// Subclass proc for ZStack containers.
let zStackLayoutProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    switch uMsg {
    case UINT(WM_SIZE):
        if win32DefersLayout(hwnd) { return 0 }
        if dwRefData != 0 {
            let info = Unmanaged<ZStackLayoutInfo>.fromOpaque(
                UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
            ).takeUnretainedValue()
            performZStackLayout(container: hwnd!, info: info)
        }
        return 0

    case UINT(WM_COMMAND):
        if lParam != 0, let childHwnd = HWND(bitPattern: Int(lParam)) {
            SendMessageW(childHwnd, uMsg, wParam, lParam)
        }
        if let root = findRootWindow(from: hwnd!) as HWND? {
            return SendMessageW(root, uMsg, wParam, lParam)
        }
        return 0

    case UINT(WM_ERASEBKGND):
        return eraseWithInheritedBackground(hwnd: hwnd!, wParam: wParam)

    case UINT(WM_CTLCOLORSTATIC):
        // ZStack children overlap — STATIC controls must have transparent
        // backgrounds so underlying Color/Image views show through.
        // Forward first (ignoring the brush) so an outer .foregroundColor()
        // still sets the text color.
        if let parent = GetParent(hwnd!) {
            _ = SendMessageW(parent, uMsg, wParam, lParam)
        }
        let hdc = HDC(bitPattern: Int(bitPattern: UInt(wParam)))
        SetBkMode(hdc, TRANSPARENT)
        return LRESULT(Int(bitPattern: GetStockObject(HOLLOW_BRUSH)))

    case UINT(WM_CTLCOLORBTN):
        // Buttons keep normal background; forward to parent for BackgroundView.
        if let parent = GetParent(hwnd!) {
            return SendMessageW(parent, uMsg, wParam, lParam)
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    case UINT(WM_NCDESTROY):
        if dwRefData != 0 {
            Unmanaged<ZStackLayoutInfo>.fromOpaque(
                UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
            ).release()
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

/// Walk the HWND parent chain to find the top-level window.
func findRootWindow(from hwnd: HWND) -> HWND {
    var current = hwnd
    while let parent = GetParent(current) {
        current = parent
    }
    return current
}

/// Solid brushes by color, keeping only the few used last: a background
/// that keeps changing color mustn't use up the process's GDI objects. A
/// brush answered to WM_CTLCOLOR* is used while that control paints, so
/// it's deleted only on a later request. UI thread only.
final class Win32RecentBrushes {
    private var brushes: [(color: COLORREF, brush: HBRUSH)] = []
    let capacity: Int

    init(capacity: Int = 8) { self.capacity = capacity }

    func brush(_ color: COLORREF) -> HBRUSH? {
        if let i = brushes.firstIndex(where: { $0.color == color }) {
            let entry = brushes.remove(at: i)
            brushes.append(entry)
            return entry.brush
        }
        guard let brush = CreateSolidBrush(color) else { return nil }
        brushes.append((color, brush))
        while brushes.count > capacity { DeleteObject(brushes.removeFirst().brush) }
        return brush
    }

    var count: Int { brushes.count }
}
