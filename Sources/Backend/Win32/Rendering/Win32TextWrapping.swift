import WinSDK
import CWin32
import SwiftOpenUI

// MARK: - Text wrapping (#342)
//
// A wrapping text's height depends on the width it gets, so one natural
// size per view isn't enough. Layout code that sets a child's height from
// its natural height asks `win32HeightForWidth` instead, at the width it is
// giving the child. Natural widths don't change: a text's natural width is
// still its single line. See docs/proposals/win32-text-wrapping.md.

typealias Win32NaturalPair = (width: Int32, height: Int32)

private func makeWrapPropName(_ name: String) -> UnsafePointer<WCHAR> {
    name.withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}

private let lineLimitPropName = makeWrapPropName("SwiftUI_LineLimit")
private let lineLimitSetPropName = makeWrapPropName("SwiftUI_LineLimitSet")
private let fixedSizePropName = makeWrapPropName("SwiftUI_FixedSizeH")
private let lineSpacingPropName = makeWrapPropName("SwiftUI_LineSpacing")
private let titleTextPropName = makeWrapPropName("SwiftUI_TitleText")
private let textWrapSubclassID: UINT_PTR = 0x57524150 // "WRAP"

/// `.lineSpacing(_:)` on a text label, in px (stored as px + 1).
func win32SetLineSpacing(_ label: HWND, _ spacing: Int32) {
    SetPropW(label, lineSpacingPropName, HANDLE(bitPattern: Int(max(0, spacing)) + 1))
}

func win32LineSpacing(_ label: HWND) -> Int32 {
    guard let raw = GetPropW(label, lineSpacingPropName) else { return 0 }
    return Int32(Int(bitPattern: raw) - 1)
}

/// `.lineLimit(n)` on a text label: at most `n` lines (stored as n + 1, so
/// 0 means "no prop"). `nil` removes the limit. Either way the label's
/// limit is decided: a `.lineLimit` further out doesn't change it, as the
/// limit is an environment value and the inner one wins (#637).
func win32SetLineLimit(_ label: HWND, _ limit: Int?) {
    SetPropW(label, lineLimitSetPropName, HANDLE(bitPattern: 1))
    if let limit, limit > 0 {
        SetPropW(label, lineLimitPropName, HANDLE(bitPattern: limit + 1))
    } else {
        RemovePropW(label, lineLimitPropName)
    }
}

/// Whether a `.lineLimit` was set on `label` (also `nil`).
func win32HasLineLimit(_ label: HWND) -> Bool {
    GetPropW(label, lineLimitSetPropName) != nil
}

func win32LineLimit(_ label: HWND) -> Int? {
    guard let raw = GetPropW(label, lineLimitPropName) else { return nil }
    return Int(bitPattern: raw) - 1
}

// MARK: - Titles (#626)
//
// A text in the view label of a bordered button stays on one line, cut
// short with "…" when the button is narrower, as a string title does and as
// in SwiftUI. A `.lineLimit` set on it wins.

/// Mark `label` as a text in a one-line button label.
func win32MarkTitleText(_ label: HWND) {
    SetPropW(label, titleTextPropName, HANDLE(bitPattern: 1))
}

/// Whether `label` is a text of a one-line button label, whatever its
/// limit: a `.lineLimit` around the button doesn't reach it (#637).
func win32IsMarkedTitleText(_ label: HWND) -> Bool {
    GetPropW(label, titleTextPropName) != nil
}

/// Whether `label` is drawn as a title: on one line, with "…". A
/// `.lineLimit` of more than one line wins; one line is a title.
func win32IsTitleText(_ label: HWND) -> Bool {
    guard GetPropW(label, titleTextPropName) != nil else { return false }
    let limit = win32LineLimit(label)
    return limit == nil || limit == 1
}

/// Mark the texts of a one-line button label as titles: not one with a
/// line break of its own (it keeps its lines), and not those of another
/// button in the label, which decides for its own.
func win32MarkTitleTexts(in hwnd: HWND, isButton: (HWND) -> Bool) {
    var child = GetWindow(hwnd, UINT(GW_CHILD))
    while let c = child {
        if hostedNodeKind(of: c) == .text {
            let length = GetWindowTextLengthW(c)
            var buffer = [WCHAR](repeating: 0, count: Int(length) + 1)
            GetWindowTextW(c, &buffer, length + 1)
            if !buffer.contains(10) && !buffer.contains(13) { win32MarkTitleText(c) }
        } else if !isButton(c) {
            win32MarkTitleTexts(in: c, isButton: isButton)
        }
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
}

/// `text` as a title shows it `width` px wide in `hdc`'s font: whole if it
/// fits, else its longest start that fits followed by "…" (GDI's
/// DT_END_ELLIPSIS would end with "...").
private func titleShown(_ text: String, width: Int32, hdc: HDC?) -> String {
    if measureLine(text, hdc: hdc).width <= width { return text }
    let chars = Array(text)
    var low = 0, high = chars.count
    while low < high {
        let mid = (low + high + 1) / 2
        if measureLine(String(chars[..<mid]) + "…", hdc: hdc).width <= width { low = mid } else { high = mid - 1 }
    }
    var kept = chars[..<low]
    while kept.last == " " { kept = kept.dropLast() }
    return String(kept) + "…"
}

/// The label's text and a DC with its font, for `body`.
private func withLabelFont<R>(_ label: HWND, hdc: HDC?, _ body: (String) -> R) -> R {
    let hfont = HFONT(bitPattern: UInt(bitPattern: Int(SendMessageW(label, UINT(WM_GETFONT), 0, 0))))
    let oldFont = hfont.map { SelectObject(hdc, $0) }
    defer { if let oldFont { SelectObject(hdc, oldFont) } }
    let length = GetWindowTextLengthW(label)
    var buffer = [WCHAR](repeating: 0, count: Int(length) + 1)
    GetWindowTextW(label, &buffer, length + 1)
    return body(String(decodingCString: buffer, as: UTF16.self))
}

/// What a title text shows at its current width: the whole text, or cut
/// short with "…". For tests.
func win32TitleTextShown(_ label: HWND) -> String {
    var rect = RECT()
    GetClientRect(label, &rect)
    let hdc = CreateCompatibleDC(nil)
    defer { DeleteDC(hdc) }
    return withLabelFont(label, hdc: hdc) { titleShown($0, width: rect.right - rect.left, hdc: hdc) }
}

/// Paint a title text: one line, vertically centered, with "…" when it
/// doesn't fit; faded when disabled, as a Static is.
private func paintTitleLabel(_ label: HWND) {
    var ps = PAINTSTRUCT()
    guard let hdc = BeginPaint(label, &ps) else { return }
    defer { EndPaint(label, &ps) }
    paintTitleLabel(label, into: hdc)
}

/// Paint a title text into `hdc`: also for WM_PRINTCLIENT, so a snapshot
/// (`.shadow`, `.blur`) shows the "…".
private func paintTitleLabel(_ label: HWND, into hdc: HDC) {
    var rect = RECT()
    GetClientRect(label, &rect)
    let brush = SendMessageW(GetParent(label), UINT(WM_CTLCOLORSTATIC),
                             WPARAM(UInt(bitPattern: Int(bitPattern: hdc))), LPARAM(Int(bitPattern: label)))
    if brush != 0, let hbrush = HBRUSH(bitPattern: Int(brush)) {
        FillRect(hdc, &rect, hbrush)
    }
    SetBkMode(hdc, TRANSPARENT)
    if !IsWindowEnabled(label) { SetTextColor(hdc, GetSysColor(COLOR_GRAYTEXT)) }
    let kind = win32_GetWindowLongPtrW(label, GWL_STYLE) & LONG_PTR(0xF)
    let align = kind == LONG_PTR(SS_CENTER) ? DT_CENTER : kind == LONG_PTR(SS_RIGHT) ? DT_RIGHT : DT_LEFT
    let shown = withLabelFont(label, hdc: hdc) { titleShown($0, width: rect.right - rect.left, hdc: hdc) }
    withLabelFont(label, hdc: hdc) { _ in
        DrawTextW(hdc, Array(shown.utf16) + [0], -1, &rect,
                  UINT(Int32(align) | DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX))
    }
}

/// `.fixedSize()` (horizontally): the subtree keeps its natural size and
/// doesn't wrap.
func win32MarkFixedSize(_ hwnd: HWND) {
    SetPropW(hwnd, fixedSizePropName, HANDLE(bitPattern: 1))
}

private func isFixedSize(_ hwnd: HWND) -> Bool {
    GetPropW(hwnd, fixedSizePropName) != nil
}

/// How tall `hwnd` is when it is `width` px wide. `natural` is its natural
/// size, as its parent recorded it. Views that can't wrap return their
/// natural height.
func win32HeightForWidth(_ hwnd: HWND, _ width: Int32, natural: Win32NaturalPair) -> Int32 {
    // Not only a text narrower than its line wraps: a container at its
    // natural width can still hold one (a `.frame(width:)` narrower than
    // its text), so containers always ask their children.
    guard width > 0, !isFixedSize(hwnd) else { return natural.height }

    var ref: DWORD_PTR = 0
    if GetWindowSubclass(hwnd, stackLayoutProc, 1, &ref), ref != 0 {
        let info = Unmanaged<StackLayoutInfo>
            .fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(ref))!).takeUnretainedValue()
        return stackHeightForWidth(info, width)
    }
    if GetWindowSubclass(hwnd, zStackLayoutProc, 1, &ref), ref != 0 {
        let info = Unmanaged<ZStackLayoutInfo>
            .fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(ref))!).takeUnretainedValue()
        var tallest: Int32 = 0
        for (i, child) in info.children.enumerated() where i < info.naturalSizes.count {
            let n = info.naturalSizes[i]
            tallest = max(tallest, win32HeightForWidth(child, min(n.width, width), natural: n))
        }
        return max(tallest, 0)
    }
    if GetWindowSubclass(hwnd, paddingLayoutProc, 2, &ref), ref != 0 {
        let info = Unmanaged<PaddingLayoutInfo>
            .fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(ref))!).takeUnretainedValue()
        let n = info.childNaturalSize
        let inner = win32HeightForWidth(info.child, max(0, width - info.leading - info.trailing),
                                        natural: (n.width, n.height))
        return inner + info.top + info.bottom
    }
    if GetWindowSubclass(hwnd, frameLayoutProc, 3, &ref), ref != 0 {
        let info = Unmanaged<FrameLayoutInfo>
            .fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(ref))!).takeUnretainedValue()
        // A fixed height stays.
        if info.frameHeight != nil { return natural.height }
        let n = (width: Int32(ceil(info.childNaturalSize.width)), height: Int32(ceil(info.childNaturalSize.height)))
        let childWidth = info.expandsToFillWidth ? width : min(n.width, width)
        var height = win32HeightForWidth(info.child, childWidth, natural: n)
        if let minH = info.frameMinHeight, minH.isFinite { height = max(height, Int32(ceil(minH))) }
        if let maxH = info.frameMaxHeight, maxH.isFinite { height = min(height, Int32(ceil(maxH))) }
        // An expanding frame is at least as tall as it was measured.
        return info.expandsToFillHeight ? max(height, natural.height) : height
    }
    if let host = win32ViewHost(ofContainer: hwnd) {
        guard let child = GetWindow(hwnd, UINT(GW_CHILD)) else { return natural.height }
        let n = host.childNaturalSize.map { (width: $0.width, height: $0.height) } ?? natural
        return win32HeightForWidth(child, width, natural: n)
    }
    if let height = win32FlatButtonHeight(hwnd, width: width, natural: natural.height) { return height }
    if let height = win32CustomLabelButtonHeight(hwnd, width: width) { return height }
    switch hostedNodeKind(of: hwnd) {
    case .text:
        return textHeightForWidth(hwnd, width, natural: natural)
    case .foregroundColor, .background, .border:
        // Fills its child into its client rect minus fixed insets.
        guard let child = GetWindow(hwnd, UINT(GW_CHILD)) else { return natural.height }
        let outer = windowSize(of: hwnd), inner = windowSize(of: child)
        let insetW = max(0, outer.width - inner.width), insetH = max(0, outer.height - inner.height)
        return win32HeightForWidth(child, width - insetW,
                                   natural: (natural.width - insetW, natural.height - insetH)) + insetH
    default:
        return natural.height
    }
}

/// A stack's height at `width`: a VStack sums its children's heights at the
/// widths it gives them; an HStack takes the tallest.
private func stackHeightForWidth(_ info: StackLayoutInfo, _ width: Int32) -> Int32 {
    switch info.direction {
    case .vertical:
        let lengths = vStackChildLengths(info: info, width: width)
        let spacers = info.children.map(isSpacerHwnd)
        var total: Int32 = 0
        for i in info.children.indices {
            total += spacers[i] ? spacerMinLength(info.children[i]) : lengths[i]
        }
        return total + stackGaps(info, isSpacer: spacers).reduce(0, +)
    case .horizontal:
        let (_, widths) = stackMainAxisLayout(info: info, available: width, axis: .horizontal)
        var tallest: Int32 = 0
        for (i, child) in info.children.enumerated() where i < info.naturalSizes.count {
            let n = info.naturalSizes[i]
            tallest = max(tallest, win32HeightForWidth(child, widths[i], natural: n))
        }
        return tallest
    }
}

/// The width a VStack gives child `i` when it is `totalWidth` wide, and
/// where it puts it (as `performVerticalLayout` does).
func vStackChildWidth(info: StackLayoutInfo, index i: Int, totalWidth: Int32) -> (x: Int32, width: Int32) {
    let child = info.children[i]
    let naturalW = info.naturalSizes[i].width
    func aligned(_ w: Int32) -> Int32 {
        switch info.crossAlignment {
        case 0: return 0
        case 2: return totalWidth - w
        default: return (totalWidth - w) / 2
        }
    }
    if shouldExpandWidth(child), let cap = expandMaxWidth(child), cap < totalWidth {
        return (aligned(cap), cap)
    } else if shouldExpandWidth(child) || naturalW == 0 || info.flexibleIndices.contains(i) {
        return (0, totalWidth)
    } else {
        let w = min(naturalW, totalWidth)
        return (aligned(w), w)
    }
}

/// Each VStack child's height at the width the stack gives it.
func vStackChildLengths(info: StackLayoutInfo, width: Int32) -> [Int32] {
    info.children.indices.map { i in
        let n = info.naturalSizes[i]
        return win32HeightForWidth(info.children[i], vStackChildWidth(info: info, index: i, totalWidth: width).width,
                                   natural: n)
    }
}

// MARK: - Text labels

/// The label's text and font, measured with GDI as the Static control
/// draws it: the height of one line, and of the text wrapped at `width`.
private func measureLabel(_ label: HWND, width: Int32) -> (lineHeight: Int32, wrappedHeight: Int32)? {
    let length = GetWindowTextLengthW(label)
    guard length > 0 else { return nil }
    var buffer = [WCHAR](repeating: 0, count: Int(length) + 1)
    GetWindowTextW(label, &buffer, length + 1)

    let hdc = GetDC(label)
    defer { ReleaseDC(label, hdc) }
    let hfont = HFONT(bitPattern: UInt(bitPattern: Int(SendMessageW(label, UINT(WM_GETFONT), 0, 0))))
    let oldFont = hfont.map { SelectObject(hdc, $0) }
    defer { if let oldFont { SelectObject(hdc, oldFont) } }

    var line = RECT(left: 0, top: 0, right: 100_000, bottom: 100_000)
    DrawTextW(hdc, buffer, -1, &line, UINT(DT_SINGLELINE | DT_CALCRECT | DT_NOPREFIX))
    var wrapped = RECT(left: 0, top: 0, right: max(1, width), bottom: 100_000)
    DrawTextW(hdc, buffer, -1, &wrapped, UINT(DT_WORDBREAK | DT_CALCRECT | DT_NOPREFIX))
    guard line.bottom > 0 else { return nil }
    return (line.bottom, wrapped.bottom)
}

/// The number of lines a label shows at `width`, within its line limit,
/// and the height of one line plus the spacing between lines.
private func labelLines(_ label: HWND, width: Int32) -> (lines: Int32, lineHeight: Int32)? {
    let spacing = win32LineSpacing(label)
    var lines: Int32
    let lineHeight: Int32
    if spacing > 0 {
        // Spaced text is drawn by `paintSpacedLabel`; count its lines.
        guard let layout = spacedLayout(label, width: width) else { return nil }
        lines = Int32(layout.lines.count)
        lineHeight = layout.lineHeight
    } else {
        guard let m = measureLabel(label, width: width) else { return nil }
        lines = max(1, (m.wrappedHeight + m.lineHeight - 1) / m.lineHeight)
        lineHeight = m.lineHeight
    }
    if let limit = win32LineLimit(label) { lines = min(lines, Int32(limit)) }
    return (lines, lineHeight)
}

private func textHeightForWidth(_ label: HWND, _ width: Int32, natural: Win32NaturalPair) -> Int32 {
    // At its natural width or wider, it's one line; so is a title.
    guard width < natural.width, !win32IsTitleText(label) else { return natural.height }
    guard let (lines, lineHeight) = labelLines(label, width: width), lines > 1 else { return natural.height }
    return natural.height + (lines - 1) * (lineHeight + win32LineSpacing(label))
}

// MARK: - Line spacing (phase 3)

/// The label's text broken into lines at `width` (words kept whole, as
/// `DT_WORDBREAK` does), in its own font.
private func spacedLayout(_ label: HWND, width: Int32) -> (lines: [String], lineHeight: Int32)? {
    let length = GetWindowTextLengthW(label)
    guard length > 0 else { return nil }
    var buffer = [WCHAR](repeating: 0, count: Int(length) + 1)
    GetWindowTextW(label, &buffer, length + 1)
    let text = String(decodingCString: buffer, as: UTF16.self)

    let hdc = GetDC(label)
    defer { ReleaseDC(label, hdc) }
    let hfont = HFONT(bitPattern: UInt(bitPattern: Int(SendMessageW(label, UINT(WM_GETFONT), 0, 0))))
    let oldFont = hfont.map { SelectObject(hdc, $0) }
    defer { if let oldFont { SelectObject(hdc, oldFont) } }
    return (wrapText(text, width: width, hdc: hdc), measureLine("Ag", hdc: hdc).height)
}

private func measureLine(_ s: String, hdc: HDC?) -> (width: Int32, height: Int32) {
    let w = Array(s.utf16) + [0]
    var r = RECT(left: 0, top: 0, right: 100_000, bottom: 100_000)
    DrawTextW(hdc, w, -1, &r, UINT(DT_SINGLELINE | DT_CALCRECT | DT_NOPREFIX))
    return (r.right, r.bottom)
}

/// Greedy word wrap: each line takes as many words as fit; a word wider
/// than the line gets a line of its own.
private func wrapText(_ text: String, width: Int32, hdc: HDC?) -> [String] {
    var lines: [String] = []
    for paragraph in text.split(separator: "\n", omittingEmptySubsequences: false) {
        var current = ""
        for word in paragraph.split(separator: " ") {
            let candidate = current.isEmpty ? String(word) : current + " " + word
            if current.isEmpty || measureLine(candidate, hdc: hdc).width <= width {
                current = candidate
            } else {
                lines.append(current)
                current = String(word)
            }
        }
        lines.append(current)
    }
    return lines
}

/// Draw a wrapped label with spacing between its lines, in the colors its
/// parent gives a Static control.
private func paintSpacedLabel(_ label: HWND) {
    var ps = PAINTSTRUCT()
    guard let hdc = BeginPaint(label, &ps) else { return }
    defer { EndPaint(label, &ps) }
    var rect = RECT()
    GetClientRect(label, &rect)

    // The parent sets the text color and returns the background brush.
    let brush = SendMessageW(GetParent(label), UINT(WM_CTLCOLORSTATIC),
                             WPARAM(UInt(bitPattern: Int(bitPattern: hdc))), LPARAM(Int(bitPattern: label)))
    if brush != 0, let hbrush = HBRUSH(bitPattern: Int(brush)) {
        FillRect(hdc, &rect, hbrush)
    }
    SetBkMode(hdc, TRANSPARENT)
    let hfont = HFONT(bitPattern: UInt(bitPattern: Int(SendMessageW(label, UINT(WM_GETFONT), 0, 0))))
    let oldFont = hfont.map { SelectObject(hdc, $0) }
    defer { if let oldFont { SelectObject(hdc, oldFont) } }

    let width = rect.right - rect.left
    let length = GetWindowTextLengthW(label)
    var buffer = [WCHAR](repeating: 0, count: Int(length) + 1)
    GetWindowTextW(label, &buffer, length + 1)
    var lines = wrapText(String(decodingCString: buffer, as: UTF16.self), width: width, hdc: hdc)
    if let limit = win32LineLimit(label), lines.count > limit { lines = Array(lines.prefix(limit)) }
    let lineHeight = measureLine("Ag", hdc: hdc).height
    let spacing = win32LineSpacing(label)
    let kind = win32_GetWindowLongPtrW(label, GWL_STYLE) & LONG_PTR(0xF)
    let align = kind == LONG_PTR(SS_CENTER) ? DT_CENTER : kind == LONG_PTR(SS_RIGHT) ? DT_RIGHT : DT_LEFT
    var y: Int32 = 0
    for line in lines {
        var lineRect = RECT(left: 0, top: y, right: width, bottom: y + lineHeight)
        DrawTextW(hdc, Array(line.utf16) + [0], -1, &lineRect, UINT(Int32(align) | DT_SINGLELINE | DT_NOPREFIX))
        y += lineHeight + spacing
    }
}

/// Make a text label wrap when it gets less width than its line and room
/// for more than one line; it keeps the single-line style otherwise.
func win32EnableTextWrapping(_ label: HWND) {
    SetWindowSubclass(label, textWrapProc, textWrapSubclassID, 0)
}

/// Pick the label's style for its current size: wrapping (`SS_LEFT`, no
/// `SS_CENTERIMAGE`, which draws one line) or a single centered line.
func win32UpdateTextWrapStyle(_ label: HWND) {
    var rect = RECT()
    GetClientRect(label, &rect)
    let width = rect.right - rect.left, height = rect.bottom - rect.top
    var wraps = false
    if !win32IsTitleText(label), let (lines, lineHeight) = labelLines(label, width: width), lines > 1 {
        wraps = height >= 2 * lineHeight
    }
    let style = win32_GetWindowLongPtrW(label, GWL_STYLE)
    let kind = style & LONG_PTR(0xF)
    var newStyle = style
    if wraps {
        newStyle &= ~LONG_PTR(SS_CENTERIMAGE)
        if kind == LONG_PTR(SS_LEFTNOWORDWRAP) { newStyle = (newStyle & ~LONG_PTR(0xF)) | LONG_PTR(SS_LEFT) }
    } else {
        newStyle |= LONG_PTR(SS_CENTERIMAGE)
        if kind == LONG_PTR(SS_LEFT) { newStyle = (newStyle & ~LONG_PTR(0xF)) | LONG_PTR(SS_LEFTNOWORDWRAP) }
    }
    if newStyle != style {
        win32_SetWindowLongPtrW(label, GWL_STYLE, newStyle)
        InvalidateRect(label, nil, true)
    }
}

private let textWrapProc: SUBCLASSPROC = { hwnd, uMsg, wParam, lParam, _, _ in
    if uMsg == UINT(WM_SIZE), let hwnd {
        win32UpdateTextWrapStyle(hwnd)
    } else if uMsg == UINT(WM_PAINT), let hwnd, win32IsTitleText(hwnd) {
        // A Static clips a line that doesn't fit; a title ends with "…".
        paintTitleLabel(hwnd)
        return 0
    } else if uMsg == UINT(WM_PRINTCLIENT), let hwnd, win32IsTitleText(hwnd),
              let hdc = HDC(bitPattern: Int(bitPattern: UInt(wParam))) {
        paintTitleLabel(hwnd, into: hdc)
        return 0
    } else if uMsg == UINT(WM_PAINT), let hwnd, win32LineSpacing(hwnd) > 0,
              win32_GetWindowLongPtrW(hwnd, GWL_STYLE) & LONG_PTR(SS_CENTERIMAGE) == 0 {
        // Wrapped (one line keeps SS_CENTERIMAGE) with spacing: a Static
        // control can't space its lines.
        paintSpacedLabel(hwnd)
        return 0
    } else if uMsg == UINT(WM_NCDESTROY), let hwnd {
        RemoveWindowSubclass(hwnd, textWrapProc, textWrapSubclassID)
    }
    return DefSubclassProc(hwnd, uMsg, wParam, lParam)
}

// MARK: - Compression (#342 phase 2)
//
// An HStack that can't give every child its natural width squeezes the
// ones that can wrap, down to their longest word, lowest `layoutPriority`
// first, as SwiftUI does. Everything else keeps its natural width.

/// The narrowest `hwnd` can be: a text's longest word, a container's from
/// its children. Views that can't wrap return their natural width.
func win32MinWidth(_ hwnd: HWND, natural: Win32NaturalPair) -> Int32 {
    guard !isFixedSize(hwnd) else { return natural.width }
    var ref: DWORD_PTR = 0
    if GetWindowSubclass(hwnd, stackLayoutProc, 1, &ref), ref != 0 {
        let info = Unmanaged<StackLayoutInfo>
            .fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(ref))!).takeUnretainedValue()
        let spacers = info.children.map(isSpacerHwnd)
        var widest: Int32 = 0, sum: Int32 = 0
        for (i, child) in info.children.enumerated() where i < info.naturalSizes.count {
            let n = info.naturalSizes[i]
            let w: Int32
            if spacers[i] {
                w = info.direction == .horizontal ? spacerMinLength(child) : 0
            } else if info.direction == .vertical && (shouldExpandWidth(child) || n.width == 0) {
                w = 0
            } else {
                w = win32MinWidth(child, natural: n)
            }
            widest = max(widest, w)
            sum += w
        }
        guard info.direction == .horizontal else { return min(widest, natural.width) }
        return min(sum + stackGaps(info, isSpacer: spacers).reduce(0, +), natural.width)
    }
    if GetWindowSubclass(hwnd, zStackLayoutProc, 1, &ref), ref != 0 {
        let info = Unmanaged<ZStackLayoutInfo>
            .fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(ref))!).takeUnretainedValue()
        var widest: Int32 = 0
        for (i, child) in info.children.enumerated() where i < info.naturalSizes.count && !shouldExpandWidth(child) {
            widest = max(widest, win32MinWidth(child, natural: info.naturalSizes[i]))
        }
        return min(widest, natural.width)
    }
    if GetWindowSubclass(hwnd, paddingLayoutProc, 2, &ref), ref != 0 {
        let info = Unmanaged<PaddingLayoutInfo>
            .fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(ref))!).takeUnretainedValue()
        let n = info.childNaturalSize
        return min(win32MinWidth(info.child, natural: (n.width, n.height)) + info.leading + info.trailing,
                   natural.width)
    }
    if GetWindowSubclass(hwnd, frameLayoutProc, 3, &ref), ref != 0 {
        let info = Unmanaged<FrameLayoutInfo>
            .fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(ref))!).takeUnretainedValue()
        // A fixed width stays.
        if info.frameWidth != nil { return natural.width }
        let n = (width: Int32(ceil(info.childNaturalSize.width)), height: Int32(ceil(info.childNaturalSize.height)))
        var w = win32MinWidth(info.child, natural: n)
        if let minW = info.frameMinWidth, minW.isFinite { w = max(w, Int32(ceil(minW))) }
        return min(w, natural.width)
    }
    if let host = win32ViewHost(ofContainer: hwnd) {
        guard let child = GetWindow(hwnd, UINT(GW_CHILD)) else { return natural.width }
        let n = host.childNaturalSize.map { (width: $0.width, height: $0.height) } ?? natural
        return min(win32MinWidth(child, natural: n), natural.width)
    }
    if let width = win32FlatButtonMinWidth(hwnd, natural: natural.width) { return width }
    if let width = win32CustomLabelButtonMinWidth(hwnd) { return width }
    switch hostedNodeKind(of: hwnd) {
    case .text:
        return textMinWidth(hwnd, natural: natural)
    case .foregroundColor, .background, .border:
        guard let child = GetWindow(hwnd, UINT(GW_CHILD)) else { return natural.width }
        let outer = windowSize(of: hwnd), inner = windowSize(of: child)
        let insetW = max(0, outer.width - inner.width), insetH = max(0, outer.height - inner.height)
        return min(win32MinWidth(child, natural: (natural.width - insetW, natural.height - insetH)) + insetW,
                   natural.width)
    default:
        return natural.width
    }
}

/// A text's longest word, plus the room around its line. A text kept to
/// one line keeps its natural width.
private func textMinWidth(_ label: HWND, natural: Win32NaturalPair) -> Int32 {
    // A title can be as narrow as "…": it is cut short.
    if win32IsTitleText(label) {
        let hdc = GetDC(label)
        defer { ReleaseDC(label, hdc) }
        let hfont = HFONT(bitPattern: UInt(bitPattern: Int(SendMessageW(label, UINT(WM_GETFONT), 0, 0))))
        let oldFont = hfont.map { SelectObject(hdc, $0) }
        defer { if let oldFont { SelectObject(hdc, oldFont) } }
        return min(natural.width, measureLine("…", hdc: hdc).width)
    }
    if win32LineLimit(label) == 1 { return natural.width }
    let length = GetWindowTextLengthW(label)
    guard length > 0 else { return natural.width }
    var buffer = [WCHAR](repeating: 0, count: Int(length) + 1)
    GetWindowTextW(label, &buffer, length + 1)
    let text = String(decodingCString: buffer, as: UTF16.self)
    let words = text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" })
    guard words.count > 1 else { return natural.width }

    let hdc = GetDC(label)
    defer { ReleaseDC(label, hdc) }
    let hfont = HFONT(bitPattern: UInt(bitPattern: Int(SendMessageW(label, UINT(WM_GETFONT), 0, 0))))
    let oldFont = hfont.map { SelectObject(hdc, $0) }
    defer { if let oldFont { SelectObject(hdc, oldFont) } }
    func measure(_ s: String) -> Int32 {
        let w = Array(s.utf16) + [0]
        var r = RECT(left: 0, top: 0, right: 100_000, bottom: 100_000)
        DrawTextW(hdc, w, -1, &r, UINT(DT_SINGLELINE | DT_CALCRECT | DT_NOPREFIX))
        return r.right
    }
    let line = measure(text)
    let longest = words.map { measure(String($0)) }.max() ?? line
    // The label's room around its text, as at its natural width.
    let room = max(0, natural.width - line)
    return min(natural.width, longest + room)
}

/// Fit `sizes` (along an HStack) into `available` by squeezing the children
/// that can wrap, lowest `layoutPriority` first; each group shrinks its
/// widest members first, down to their minimum widths.
func win32CompressHStack(info: StackLayoutInfo, sizes: [Double], fixed: Set<Int>,
                         available: Double) -> [Double] {
    var sizes = sizes
    var deficit = sizes.reduce(0, +) - available
    guard deficit > 0.5 else { return sizes }
    let candidates: [(index: Int, min: Double, priority: Double)] = fixed.sorted().compactMap { i in
        let natural = info.naturalSizes[i]
        let minimum = Double(win32MinWidth(info.children[i], natural: natural))
        guard minimum < sizes[i] else { return nil }
        return (i, minimum, layoutPriority(info.children[i]))
    }
    for priority in Set(candidates.map(\.priority)).sorted() where deficit > 0.5 {
        let group = candidates.filter { $0.priority == priority }
        let slack = group.reduce(0) { $0 + sizes[$1.index] - $1.min }
        let target = group.reduce(0) { $0 + sizes[$1.index] } - min(deficit, slack)
        // The level L where Σ clamp(size, min, L) = target.
        var low = 0.0, high = group.map { sizes[$0.index] }.max() ?? 0
        for _ in 0..<40 {
            let mid = (low + high) / 2
            let total = group.reduce(0) { $0 + max($1.min, min(sizes[$1.index], mid)) }
            if total > target { high = mid } else { low = mid }
        }
        var removed = 0.0
        for member in group {
            let new = max(member.min, min(sizes[member.index], high))
            removed += sizes[member.index] - new
            sizes[member.index] = new
        }
        deficit -= removed
    }
    return sizes
}
