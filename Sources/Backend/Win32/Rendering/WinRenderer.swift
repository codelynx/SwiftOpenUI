// Window placement: `SetWindowPos` / `DeferWindowPos` here are Win32TallScrollContent.swift's (#292), not WinSDK's; don't call WinSDK's or `MoveWindow` directly.
import WinSDK
import CWin32
import CWin32Bridge
import SwiftOpenUI
import SwiftOpenUISymbols
import Foundation

// MARK: - Win32 rendering protocol

/// Context passed through the render tree.
public struct RenderContext {
    public let parent: HWND
    public let hInstance: HINSTANCE

    public init(parent: HWND, hInstance: HINSTANCE) {
        self.parent = parent
        self.hInstance = hInstance
    }
}

/// Protocol that views implement (via extensions) to provide Win32 HWND creation.
public protocol WinRenderable {
    func winCreateWidget(in context: RenderContext) -> HWND?
}

/// Protocol for views that provide multiple Win32 child widgets.
public protocol WinMultiChildRenderable {
    func winRenderChildren(in context: RenderContext) -> [HWND]
}

// MARK: - Rendering dispatch

/// Render any SwiftOpenUI View into a Win32 HWND.
public func winRenderView<V: View>(_ view: V, in context: RenderContext) -> HWND? {
    // A modifier over list content (`ForEach { … }.border()`), or over a
    // custom view whose body is a list (`Two().padding()`), is its modified
    // views, laid out as a bare list is (#5, multi-view-bodies.md). Asked
    // once: it evaluates bodies. A custom modifier isn't: its body runs
    // once, with the list as its content.
    if V.Body.self == Never.self, view is any _DistributableModifierView,
       let elements = win32LayoutElements(of: view) {
        return winRenderDistributedList(elements, in: context)
    }
    if let renderable = view as? WinRenderable {
        // Only plain wrappers keep the axis of the stack around: anything
        // else (another stack, a ZStack, a list, a button) takes it back,
        // and an HStack sets it again for its own children. As on GTK
        // (GTKDividerAxis.swift), so the platforms agree.
        if !(view is Win32KeepsDividerAxis), getCurrentEnvironment().win32InHStack {
            return win32InStack(horizontal: false) { winRenderView(view, in: context) }
        }
        // A marked primitive tracks its own reads piece by piece, so child
        // hosts inside it keep their reads to themselves (#463).
        return view is WinRendersChildrenUntracked
            ? renderable.winCreateWidget(in: context)
            : win32TrackOwnReads { renderable.winCreateWidget(in: context) }
    }

    // Composite view with reactive state — wrap in ViewHost
    if hasReactiveProperties(view) {
        return winRenderStatefulView(view, in: context)
    }

    // Stateless composite view — recurse through body
    return winRenderView(win32TrackOwnReads { view.body }, in: context)
}

/// Render children from a view.
public func winRenderChildren<V: View>(_ view: V, in context: RenderContext) -> [HWND] {
    if let multi = view as? WinMultiChildRenderable {
        return multi.winRenderChildren(in: context)
    }
    // List content contributes its views, however its lists are nested,
    // a modifier or a style over it its modified ones (#5, #503), a GridRow
    // outside a Grid its cells (#261): `HStack { ForEach(items) { a; b } }`
    // puts every a and b side by side, with the stack's spacing. A real
    // container (a stack, a Form) is one child, laid out by itself (#311).
    if let elements = win32LayoutElements(of: view) {
        // Each child inside its path, so its identity survives an `if`
        // above it showing or hiding (#173).
        // A ForEach row is a scroll target by its element's id.
        return elements.compactMap { child in
            win32MarkElementRow(withViewPath(child.path) { winRenderAnyView(child.view, in: context) },
                                path: child.path)
        }
    }
    if let hwnd = winRenderView(view, in: context) {
        return [hwnd]
    }
    return []
}

/// A modifier over list content rendered on its own (not as a container's
/// child): its modified elements in a vertical box, as a bare `ForEach` or
/// `Group` renders (#5). A GridRow on its own renders this way too (#261).
private func winRenderDistributedList(_ elements: [(path: ViewPath, view: any View)],
                                      in context: RenderContext) -> HWND? {
    registerStackClassIfNeeded(hInstance: context.hInstance)
    let container = CreateWindowExW(
        0, stackContainerClassName, nil,
        DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
        0, 0, 0, 0,
        context.parent, nil, context.hInstance, nil
    )!
    let childContext = RenderContext(parent: container, hInstance: context.hInstance)
    let childHwnds = elements.compactMap { child in
        win32MarkElementRow(withViewPath(child.path) { winRenderAnyView(child.view, in: childContext) },
                            path: child.path)
    }
    let info = StackLayoutInfo(direction: .vertical, spacing: 0, children: childHwnds, flexibleIndices: [])
    let infoPtr = Unmanaged.passRetained(info).toOpaque()
    SetWindowSubclass(container, stackLayoutProc, 1, DWORD_PTR(UInt(bitPattern: infoPtr)))
    let naturalSize = computeNaturalSize(info: info)
    SetWindowPos(container, nil, 0, 0, naturalSize.width, naturalSize.height,
                 UINT(SWP_NOZORDER | SWP_NOMOVE))
    performVerticalLayout(container: container, info: info)
    return container
}

/// The views a container lays out for `view`: also each view in the body
/// of a custom view, stateful or not (docs/proposals/multi-view-bodies.md):
/// `HStack { Two(); c }` lays out three. The bodies are evaluated here, for
/// the host being built, so call this once per render and use the result.
func win32LayoutElements(of view: any View, keepingRows: Bool = false) -> [(path: ViewPath, view: any View)]? {
    win32TrackOwnReads { layoutElements(of: view, keepingRows: keepingRows, bodies: win32Body) }
}

/// A Grid child's cells when it's a GridRow, custom views in it split as in
/// `win32LayoutElements(of:)`. Once per render.
func win32GridRowCells(of view: any View) -> [(path: ViewPath, view: any View)]? {
    win32TrackOwnReads { gridRowCells(of: view, bodies: win32Body) }
}

/// How many custom views have been split so far, for a caller to see
/// whether a build split one (a lazy row: `winCreateVirtualizedLines`).
var win32SplitViewCount = 0

/// A custom view's body, for a container that lays out its views: its state
/// restored by identity and wired to the host being built, which a change
/// rebuilds, and its reads that host's. Nil for a view Win32 draws itself,
/// and outside a host's build, where the view keeps a host of its own.
func win32Body(of view: any View) -> (any View)? {
    func body<V: View>(_ view: V) -> (any View)? {
        // The host whose full rebuild renders this again: the one being
        // built, or a lazy row's or tab page's owner when the row is built
        // later (it scrolled in, the tab was picked).
        guard !(view is WinRenderable), !(view is WinMultiChildRenderable),
              let host = win32CurrentPassHost() else { return nil }
        if hasReactiveProperties(view) {
            _ = win32CurrentPassLifecycle()?.adoptChild(view)
            installState(view, host: host)
        }
        host.containsSplitViews = true
        win32SplitViewCount += 1
        return view.body
    }
    return body(view)
}

/// Render an existential (any View).
public func winRenderAnyView(_ view: any View, in context: RenderContext) -> HWND? {
    func render<V: View>(_ v: V) -> HWND? { winRenderView(v, in: context) }
    return render(view)
}

// MARK: - Stateful view rendering

/// A window's root, in a host of its own even when it has no state: a
/// custom view split into its body's views (multi-view-bodies.md) has no
/// host, and its state changes rebuild the host around it.
func winRenderRootView<V: View>(_ view: V, in context: RenderContext) -> HWND? {
    winRenderStatefulView(Win32RootView(content: view), in: context)
}

/// What a window shows, as a view with a body, for its host.
private struct Win32RootView<Content: View>: View {
    let content: Content
    var body: Content { content }
}

private func winRenderStatefulView<V: View>(_ view: V, in context: RenderContext) -> HWND? {
    // Inside a parent's pass, take over this view's lifecycle from the
    // host the parent's last pass built, so a parent rebuild doesn't make
    // this view's contents appear again (#173), and restore this view's
    // @State / @StateObject from the view it replaces (RFC #37).
    let lifecycle = win32CurrentPassLifecycle()?.adoptChild(view)
    let host = Win32ViewHost(
        context: context,
        buildBody: { ctx in
            winRenderView(win32TrackOwnReads { view.body }, in: ctx)
        },
        describeBody: {
            winDescribeAnyView(view.body)
        },
        lifecycle: lifecycle
    )
    host.tracksOwnReads = true

    host.captureEnvironment()
    host.captureAnimation()
    installState(view, host: host)

    // Use the container as parent so the initial render matches rebuild behavior.
    // This is critical for parent-routed messages like WM_CTLCOLORSTATIC.
    let containerContext = RenderContext(parent: host.container, hInstance: context.hInstance)

    // Initial render should use the same effective environment as rebuilds.
    // On Win32, child HWND creation can synchronously dispatch messages back
    // through common-control/window-proc paths before `winRenderStatefulView`
    // returns, so relying on an outer modifier's temporary TLS push is not
    // stable enough for the host's full initial lifecycle.
    let previousEnv = getCurrentEnvironment()
    host.installEffectiveEnvironment()

    // Phase 6+7: track which storages are read during initial body evaluation
    beginDependencyTracking()
    let childHwnd = host.buildBodyWithTracking(containerContext)
    if let tracking = endDependencyTracking() {
        host.lastReadSet = tracking.readSet
        host.lastInputSnapshot = tracking.snapshots
    }

    if let child = childHwnd {
        host.addChild(child)
    }
    setCurrentEnvironment(previousEnv)
    return host.container
}

// MARK: - Emoji detection

/// Check if a string contains emoji characters that need the Segoe UI Emoji font.
func containsEmoji(_ text: String) -> Bool {
    for scalar in text.unicodeScalars {
        let v = scalar.value
        // Common emoji ranges
        if v >= 0x1F300 && v <= 0x1FAFF { return true }  // Misc Symbols, Emoticons, etc.
        if v >= 0x2600 && v <= 0x27BF { return true }    // Misc Symbols, Dingbats
        if v >= 0x2300 && v <= 0x23FF { return true }    // Misc Technical (⌛, ⏰, etc.)
        if v >= 0xFE00 && v <= 0xFE0F { return true }    // Variation selectors (emoji style)
        if v >= 0x200D && v <= 0x200D { return true }    // ZWJ
    }
    return false
}

// MARK: - View Win32 extensions

/// `text` in the case `.textCase(_:)` set above it, if any.
func win32CasedText(_ text: String) -> String {
    getCurrentEnvironment().textCase?.apply(to: text) ?? text
}

extension Text: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        // In the case `.textCase(_:)` gives it, measured as shown.
        let content = win32CasedText(self.content)
        let useEmoji = containsEmoji(content)
        let fontFamily = useEmoji ? "Segoe UI Emoji" : "Segoe UI"
        let measured = measureText(content, fontFamily: fontFamily, hwnd: context.parent)

        // SS_LEFTNOWORDWRAP prevents wrapping (matches single-line measurement).
        // SS_NOTIFY enables WM_LBUTTONDOWN/UP delivery so gesture subclasses work.
        // SS_NOPREFIX prevents & from being interpreted as accelerator prefix.
        // SS_CENTERIMAGE vertically centers the single line of text within the
        // control's client rect. Without it, when a fixed `.frame(height:)`
        // (e.g. a 20×20 badge) is shorter than the measured line box, the
        // glyph is clamped and drawn top-aligned, sitting visibly high. It is
        // vertical-only for text, so horizontal alignment of normal labels is
        // unaffected.
        // `.textSelection(.enabled)` above: a read-only multi-line Edit,
        // which the user can select in and copy from (a Static can't). It
        // wraps by itself, and asks its parent for colors as a Static does.
        let selectable = getCurrentEnvironment().win32TextSelectable
        let hwnd = content.withCString(encodedAs: UTF16.self) { wstr in
            win32_CreateChildWindow(
                selectable ? win32_WC_EDIT() : win32_WC_STATIC(),
                wstr,
                selectable
                    ? DWORD(ES_MULTILINE | ES_READONLY | ES_LEFT)
                    : DWORD(SS_LEFTNOWORDWRAP | SS_NOTIFY | SS_NOPREFIX | SS_CENTERIMAGE),
                0, 0, measured.width + px(4, for: context.parent), measured.height + px(2, for: context.parent),
                context.parent,
                nil,
                context.hInstance
            )
        }

        if let hwnd {
            markHostedNodeKind(hwnd, .text)
            if selectable {
                win32MakeSelectableText(hwnd)
            } else {
                win32EnableTextWrapping(hwnd)
                let spacing = getCurrentEnvironment().lineSpacing
                if spacing > 0 { win32SetLineSpacing(hwnd, px(spacing, for: hwnd)) }
            }
            // Always assign a font: without WM_SETFONT a Static control draws
            // with the legacy bitmap System font (aliased, not the face we
            // measured with). Emoji text gets Segoe UI Emoji for color glyphs.
            // In the font and style set around it (#681): a text built
            // after its text modifiers ran (a row scrolled into view, a child
            // rebuilding itself) gets them too.
            assignOwnedFont(useEmoji ? createEmojiHFont(hwnd: hwnd) : win32CreateFontAround(hwnd: hwnd), to: hwnd)
            // A Static sized to its line as it draws it, in that font; it was
            // DirectWrite's measure padded twice (+8 × +4 px), so text
            // backgrounds overran their text and centered text sat left.
            if !selectable, let hfont = HFONT(bitPattern: UInt(bitPattern: Int(SendMessageW(hwnd, UINT(WM_GETFONT), 0, 0)))) {
                let size = winTextLineSize(hwnd, text: content, hfont: hfont)
                SetWindowPos(hwnd, nil, 0, 0, size.width, size.height, UINT(SWP_NOZORDER | SWP_NOMOVE | SWP_NOACTIVATE))
            } else if selectable, !useEmoji, getCurrentEnvironment().win32TextAround.setsAnything,
                      let hfont = HFONT(bitPattern: UInt(bitPattern: Int(SendMessageW(hwnd, UINT(WM_GETFONT), 0, 0)))) {
                // Sized for the font around, as a text modifier sizes it when
                // it's there at the first build (#681).
                remeasureControlIfNeeded(hwnd: hwnd, hfont: hfont)
            }
            win32ApplyTextLayoutAround(to: hwnd, selectable: selectable)
        }

        return hwnd
    }
}

extension Text: WinDescribable {
    public func winDescribeNode() -> Win32DescriptorNode {
        Win32DescriptorNode(
            kind: .text,
            typeName: String(describing: Self.self),
            // As shown: an in-place update writes this text.
            props: .text(Win32TextDescriptor(content: win32CasedText(content)))
        )
    }
}

extension EmptyView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        win32_CreateChildWindow(
            win32_WC_STATIC(), nil, 0,
            0, 0, 0, 0,
            context.parent, nil, context.hInstance
        )
    }
}

extension Spacer: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        let hwnd = win32_CreateChildWindow(
            win32_WC_STATIC(), nil, 0,
            0, 0, 0, 0,
            context.parent, nil, context.hInstance
        )

        if let hwnd = hwnd {
            // SwiftUI keeps 8pt for a nil minLength, whatever the stack's spacing.
            markSpacer(hwnd, minLength: px(minLength.map(Double.init) ?? defaultSpacerMinLength, for: context.parent))
        }

        return hwnd
    }
}

/// Property name for retaining a TextFieldState on the HWND.
private let textFieldStatePropName: UnsafePointer<WCHAR> = {
    "SwiftUITextFieldState".withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}()

/// Retains the SubclassHandler so it lives as long as the HWND.
/// SubclassHandler.init passRetains itself for the C callback, but Swift's
/// ARC will release the local variable when winCreateWidget returns.
/// Storing the handler here prevents premature dealloc.
private class TextFieldState {
    let handler: SubclassHandler
    init(handler: SubclassHandler) { self.handler = handler }
}

/// A new Edit control showing `text` (#547). The text is set once the control
/// exists: a window's initial title can't be longer than 65,535 characters,
/// and creating one with a longer title fails. Its limit is raised first, to
/// the most an Edit holds: the default 30,000 stopped the user typing past
/// it, and SwiftUI's text fields have no limit.
func win32CreateEdit(text: String, style: DWORD, width: Int32, height: Int32,
                     in context: RenderContext) -> HWND? {
    guard let hwnd = win32_CreateChildWindow(win32_WC_EDIT(), nil, style, 0, 0, width, height,
                                             context.parent, nil, context.hInstance) else { return nil }
    SendMessageW(hwnd, UINT(EM_SETLIMITTEXT), 0, 0)
    if !text.isEmpty {
        _ = text.withCString(encodedAs: UTF16.self) { SetWindowTextW(hwnd, $0) }
    }
    return hwnd
}

extension TextField: WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        let currentText = text.wrappedValue
        let measured = measureText(currentText.isEmpty ? title : currentText, hwnd: context.parent)

        let tfStyle = getCurrentEnvironment().textFieldStyle
        let borderStyle: Int32 = (tfStyle == .plain) ? 0 : WS_BORDER
        // `.multilineTextAlignment` around it: a single-line Edit takes its
        // alignment when it's created.
        let alignment: Int32
        switch getCurrentEnvironment().win32TextLayoutAround.alignment {
        case .center?: alignment = ES_CENTER
        case .trailing?: alignment = ES_RIGHT
        default: alignment = ES_LEFT
        }

        let hwnd = win32CreateEdit(
            text: currentText, style: DWORD(ES_AUTOHSCROLL | borderStyle | alignment | WS_TABSTOP),
            width: max(measured.width + px(16, for: context.parent), px(150, for: context.parent)),
            height: measured.height + px(8, for: context.parent), in: context)

        guard let hwnd = hwnd else { return nil }
        // Focus and selection find it again by identity (#291).
        win32KeyInput(hwnd, Self.self)
        // The font set around it, as a text's, but not a line through or
        // under its input: that decorates texts.
        assignOwnedFont(win32WithTextAround({ $0.underline = nil; $0.strikeout = nil }) {
            win32CreateFontAround(hwnd: hwnd)
        }, to: hwnd)
        // A plain field has no box: what is behind it and the color around.
        if tfStyle == .plain { win32MakePlainEdit(hwnd) }
        // SwiftUI text fields take the available width.
        markExpandWidth(hwnd)

        // Set placeholder text (cue banner) shown when field is empty
        if !title.isEmpty {
            title.withCString(encodedAs: UTF16.self) { placeholderPtr in
                _ = SendMessageW(hwnd, UINT(EM_SETCUEBANNER), 1,
                                 LPARAM(Int(bitPattern: placeholderPtr)))
            }
        }

        // Wire up @Binding: SubclassHandler routes EN_CHANGE → text.wrappedValue
        let binding = text
        let handler = SubclassHandler(hwnd: hwnd)
        handler.onTextChanged = { newValue in
            if newValue != binding.wrappedValue {
                binding.wrappedValue = newValue
            }
        }

        // Wire up .onSubmit: intercept VK_RETURN and fire submitAction
        if let submitAction = getCurrentEnvironment().submitAction {
            let boundAction = bindActionToCurrentEnvironment(submitAction.handler)
            handler.onMessage = { uMsg, wParam, _ in
                if uMsg == UINT(WM_KEYDOWN), wParam == WPARAM(VK_RETURN) {
                    boundAction()
                    return 0
                }
                return nil
            }
        }

        // Retain the handler so it lives as long as the HWND.
        // SubclassHandler.init already passRetained itself for the C callback,
        // but ARC would release the local `handler` variable when this function
        // returns, triggering deinit → remove() and unregistering the subclass.
        let state = TextFieldState(handler: handler)
        let statePtr = Unmanaged.passRetained(state).toOpaque()
        SetWindowSubclass(hwnd, textFieldCleanupProc, 41, DWORD_PTR(UInt(bitPattern: statePtr)))
        installIMECompositionGuard(on: hwnd)

        return hwnd
    }
}

private let plainEditPropName: UnsafePointer<WCHAR> = {
    "SwiftUIPlainEdit".withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}()

/// A plain text field draws on what is behind it, in the color set around
/// it: its parent answers its WM_CTLCOLOREDIT as it answers a Static's.
func win32MakePlainEdit(_ edit: HWND) {
    SetPropW(edit, plainEditPropName, HANDLE(bitPattern: 1))
    SetWindowSubclass(edit, plainEditProc, 66, 0)
}

/// The Edit may be moved into a frame's container after it's created: it
/// puts the hook on the parent it has when it paints.
private let plainEditProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, _) in
    switch uMsg {
    case UINT(WM_PAINT), UINT(WM_ERASEBKGND):
        if let hwnd, let parent = GetParent(hwnd) { SetWindowSubclass(parent, plainEditParentProc, 65, 0) }
    case UINT(WM_NCDESTROY):
        RemovePropW(hwnd, plainEditPropName)
        RemoveWindowSubclass(hwnd, plainEditProc, uIdSubclass)
    default:
        break
    }
    return DefSubclassProc(hwnd, uMsg, wParam, lParam)
}

/// Solid brushes for plain fields over a see-through parent, by color.
let win32PlainEditBrushes = Win32RecentBrushes()

private let plainEditParentProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, _) in
    switch uMsg {
    case UINT(WM_CTLCOLOREDIT):
        guard let edit = HWND(bitPattern: Int(lParam)), GetPropW(edit, plainEditPropName) != nil,
              let hdc = HDC(bitPattern: Int(bitPattern: UInt(wParam))) else { break }
        // The chain sets the text color (.foregroundColor) and gives the
        // brush behind; an Edit needs a solid one, and opaque text.
        let answer = DefSubclassProc(hwnd, UINT(WM_CTLCOLORSTATIC), wParam, lParam)
        var color = GetSysColor(COLOR_WINDOW)
        var brush = HBRUSH(bitPattern: Int(answer))
        var logBrush = LOGBRUSH()
        if let brush, GetObjectW(brush, Int32(MemoryLayout<LOGBRUSH>.size), &logBrush) > 0,
           logBrush.lbStyle == UINT(BS_SOLID) {
            color = logBrush.lbColor
        } else {
            let c = inheritedBackgroundColor(for: edit)
            color = win32_RGB(UInt8(c.r * 255), UInt8(c.g * 255), UInt8(c.b * 255))
            brush = win32PlainEditBrushes.brush(color)
        }
        SetBkMode(hdc, OPAQUE)
        SetBkColor(hdc, color)
        return LRESULT(Int(bitPattern: brush))
    case UINT(WM_NCDESTROY):
        RemoveWindowSubclass(hwnd, plainEditParentProc, uIdSubclass)
    default:
        break
    }
    return DefSubclassProc(hwnd, uMsg, wParam, lParam)
}

/// Releases the TextFieldState (and thus the SubclassHandler) on WM_NCDESTROY.
private let textFieldCleanupProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    if uMsg == UINT(WM_NCDESTROY), dwRefData != 0 {
        Unmanaged<TextFieldState>.fromOpaque(
            UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
        ).release()
        RemoveWindowSubclass(hwnd, textFieldCleanupProc, uIdSubclass)
    }
    return DefSubclassProc(hwnd, uMsg, wParam, lParam)
}

extension FocusedView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        guard let hwnd = winRenderView(content, in: context) else { return nil }

        // Install focus tracking: WM_SETFOCUS/WM_KILLFOCUS update the @FocusState<Bool>
        let storage = focusState.storage
        let hwndKey = AnyHashable(Int(bitPattern: hwnd))
        let focusInfo = FocusTrackingInfo(
            onGainFocus: { winApplyFocusEvent(storage, true) },
            onLoseFocus: { winApplyFocusEvent(storage, false) },
            onDestroy: { storage.removePlatformFocusCallback(key: hwndKey) }
        )
        let infoPtr = Unmanaged.passRetained(focusInfo).toOpaque()
        SetWindowSubclass(hwnd, focusTrackingProc, 40, DWORD_PTR(UInt(bitPattern: infoPtr)))

        // Register keyed callback so programmatic @FocusState changes drive SetFocus
        storage.addPlatformFocusCallback(key: hwndKey) { (newValue: Bool?) in
            if newValue == true {
                SetFocus(hwnd)
            }
        }

        return hwnd
    }
}

extension FocusedEqualsView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        guard let hwnd = winRenderView(content, in: context) else { return nil }

        // Install focus tracking: WM_SETFOCUS sets @FocusState to this value,
        // WM_KILLFOCUS sets it to nil (unless another FocusedEqualsView takes over)
        let storage = focusState.storage
        let matchValue = value
        let hwndKey = AnyHashable(Int(bitPattern: hwnd))
        let focusInfo = FocusTrackingInfo(
            onGainFocus: { winApplyFocusEvent(storage, matchValue) },
            onLoseFocus: {
                // Only clear if we're still the focused value
                if storage.value == matchValue {
                    winApplyFocusEvent(storage, nil)
                }
            },
            onDestroy: { storage.removePlatformFocusCallback(key: hwndKey) }
        )
        let infoPtr = Unmanaged.passRetained(focusInfo).toOpaque()
        SetWindowSubclass(hwnd, focusTrackingProc, 40, DWORD_PTR(UInt(bitPattern: infoPtr)))

        // Register keyed callback: only this field responds when storage matches its value
        storage.addPlatformFocusCallback(key: hwndKey) { (newValue: Value??) in
            if let nv = newValue, nv == matchValue {
                SetFocus(hwnd)
            }
        }

        return hwnd
    }
}

// MARK: - Focus tracking infrastructure

/// Info for WM_SETFOCUS/WM_KILLFOCUS subclass that bridges Win32 focus events
/// to @FocusState storage.
private class FocusTrackingInfo {
    let onGainFocus: () -> Void
    let onLoseFocus: () -> Void
    let onDestroy: () -> Void

    init(onGainFocus: @escaping () -> Void,
         onLoseFocus: @escaping () -> Void,
         onDestroy: @escaping () -> Void) {
        self.onGainFocus = onGainFocus
        self.onLoseFocus = onLoseFocus
        self.onDestroy = onDestroy
    }
}

// MARK: - Focus loss during a rebuild (#276)

/// Nonzero while a host destroys its old content during a rebuild.
///
/// Destroying the focused control sends it WM_KILLFOCUS. That isn't a real
/// focus loss when the rebuild puts focus back on the control's replacement,
/// and acting on it would clear @FocusState while the new body is built, so
/// the view would show no focus. The loss is held until the body is built,
/// then applied just before the rebuild restores focus: a restored control's
/// WM_SETFOCUS sets the state again, and a control that is gone stays lost.
var winRebuildTeardownDepth = 0
var winHeldFocusLosses: [() -> Void] = []

/// Runs `body` (destroying a host's old content) with focus losses held.
func winWithFocusLossesHeld(_ body: () -> Void) {
    winRebuildTeardownDepth += 1
    defer { winRebuildTeardownDepth -= 1 }
    body()
}

/// Applies the losses held during a rebuild. Call after the new body is
/// built and before focus is restored.
func winApplyHeldFocusLosses() {
    guard winRebuildTeardownDepth == 0, !winHeldFocusLosses.isEmpty else { return }
    let losses = winHeldFocusLosses
    winHeldFocusLosses = []
    for loss in losses { loss() }
}

// MARK: - Focus events update the view (#276)

/// Nonzero while a rebuild applies held losses and restores focus. Focus
/// events in that window are the rebuild's own: they rebuild again only if
/// they leave a storage with a different value than before.
var winFocusSettleDepth = 0
private var winFocusSettleChecks: [ObjectIdentifier: () -> Void] = [:]

/// Runs `body` (applying held losses, restoring focus) as one settle step.
func winSettlingFocus(_ body: () -> Void) {
    winFocusSettleDepth += 1
    body()
    winFocusSettleDepth -= 1
    guard winFocusSettleDepth == 0, !winFocusSettleChecks.isEmpty else { return }
    let checks = winFocusSettleChecks
    winFocusSettleChecks = [:]
    for check in checks.values { check() }
}

/// Store a focus change from a platform event (a click, Tab, a control
/// taking focus); rebuild the host that owns the state if the value changed,
/// so the view shows it, as SwiftUI does.
func winApplyFocusEvent<Value>(_ storage: FocusStateStorage<Value>, _ newValue: Value?) {
    let before = storage.value
    storage.setValue(newValue)
    guard storage.value != before else { return }
    if winFocusSettleDepth > 0 {
        let id = ObjectIdentifier(storage)
        if winFocusSettleChecks[id] == nil {
            winFocusSettleChecks[id] = {
                if storage.value != before { winRebuildForFocusEvent(storage.host) }
            }
        }
        return
    }
    winRebuildForFocusEvent(storage.host)
}

/// Hosts waiting for the mouse button to be released before they rebuild.
private var winHostsWaitingForMouseRelease: [Win32ViewHost] = []
private var winMouseReleaseTimer: UINT_PTR = 0

/// Rebuild `host` for a focus event. A press that moved focus (onto a
/// button, into a field) is still in progress: a rebuild now would destroy
/// the pressed control before the release, and a button would lose its
/// click. So while the left button is down the host treats it as an
/// interaction, and the rebuild runs once the button is released.
private func winRebuildForFocusEvent(_ anyHost: AnyViewHost?) {
    guard let host = anyHost as? Win32ViewHost else {
        anyHost?.scheduleRebuild()
        return
    }
    // A drag that has the press redraws the window at every step.
    guard GetKeyState(Int32(VK_LBUTTON)) < 0, win32CurrentDragPress?.active == nil else {
        host.scheduleRebuild()
        return
    }
    winHoldFullRebuildsUntilMouseRelease(host)
    host.scheduleRebuild()
}

/// Holds `host`'s full rebuilds until the left button is released, or
/// until a drag takes the press (`winEndMouseReleaseHold`). Tests pass
/// `watchingTheButton: false`, since their button is never down.
func winHoldFullRebuildsUntilMouseRelease(_ host: Win32ViewHost, watchingTheButton: Bool = true) {
    if !winHostsWaitingForMouseRelease.contains(where: { $0 === host }) {
        host.beginInteractiveUpdate()
        winHostsWaitingForMouseRelease.append(host)
    }
    if watchingTheButton, winMouseReleaseTimer == 0 {
        winMouseReleaseTimer = SetTimer(nil, 0, 30, winMouseReleaseTimerProc)
    }
}

private let winMouseReleaseTimerProc: TIMERPROC = { _, _, _, _ in
    guard GetKeyState(Int32(VK_LBUTTON)) >= 0 else { return }
    winEndMouseReleaseHold()
}

/// Runs the rebuilds held for a press. A drag that takes the press calls
/// this: no control is pressed any more, and the window must show each
/// step of the drag.
func winEndMouseReleaseHold() {
    if winMouseReleaseTimer != 0 {
        KillTimer(nil, winMouseReleaseTimer)
        winMouseReleaseTimer = 0
    }
    let hosts = winHostsWaitingForMouseRelease
    winHostsWaitingForMouseRelease = []
    hosts.forEach { $0.endInteractiveUpdate() }
}

/// Subclass proc that bridges Win32 focus events to @FocusState.
private let focusTrackingProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    guard dwRefData != 0 else { return DefSubclassProc(hwnd, uMsg, wParam, lParam) }

    let info = Unmanaged<FocusTrackingInfo>.fromOpaque(
        UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
    ).takeUnretainedValue()

    switch uMsg {
    case UINT(WM_SETFOCUS):
        info.onGainFocus()
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    case UINT(WM_KILLFOCUS):
        if winRebuildTeardownDepth > 0 {
            winHeldFocusLosses.append(info.onLoseFocus)
        } else {
            info.onLoseFocus()
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    case UINT(WM_NCDESTROY):
        let destroyInfo = Unmanaged<FocusTrackingInfo>.fromOpaque(
            UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
        )
        destroyInfo.takeUnretainedValue().onDestroy()
        destroyInfo.release()
        RemoveWindowSubclass(hwnd, focusTrackingProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

/// The Divider line's opacity over its background: black at 10%, macOS's
/// light separator color.
let win32DividerAlpha: Float = 0.1

/// Whether the nearest stack around is an HStack: a Divider in it is
/// vertical, also inside a frame or another wrapper.
struct Win32InHStackKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var win32InHStack: Bool {
        get { self[Win32InHStackKey.self] }
        set { self[Win32InHStackKey.self] = newValue }
    }
}

/// A view around a single one, which has the axis of the stack around
/// both. The same list as GTK's GTKKeepsDividerAxis.
protocol Win32KeepsDividerAxis {}
extension Divider: Win32KeepsDividerAxis {}
extension AnyView: Win32KeepsDividerAxis {}
extension _ConditionalView: Win32KeepsDividerAxis {}
extension Optional: Win32KeepsDividerAxis where Wrapped: View {}
extension BackgroundView: Win32KeepsDividerAxis {}
extension FrameView: Win32KeepsDividerAxis {}
extension PaddedView: Win32KeepsDividerAxis {}
extension ForegroundColorView: Win32KeepsDividerAxis {}
extension OpacityView: Win32KeepsDividerAxis {}
extension OffsetView: Win32KeepsDividerAxis {}
extension IdView: Win32KeepsDividerAxis {}
extension LayoutPriorityView: Win32KeepsDividerAxis {}
extension EnvironmentModifierView: Win32KeepsDividerAxis {}
extension AccessibilityLabelView: Win32KeepsDividerAxis {}
extension AccessibilityIdentifierView: Win32KeepsDividerAxis {}

/// Run `body`, rendering a stack's children, as in a stack of that axis.
func win32InStack<T>(horizontal: Bool, _ body: () -> T) -> T {
    let previous = getCurrentEnvironment()
    guard previous.win32InHStack != horizontal else { return body() }
    var environment = previous
    environment.win32InHStack = horizontal
    setCurrentEnvironment(environment)
    defer { setCurrentEnvironment(previous) }
    return body()
}

extension Divider: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        registerD2DViewClassIfNeeded(hInstance: context.hInstance)

        // 2px across, stretched along by stack layout: a line across a
        // VStack, or down an HStack.
        let vertical = getCurrentEnvironment().win32InHStack
        let hwnd = CreateWindowExW(
            0, d2dViewClassName, nil,
            DWORD(WS_CHILD | WS_VISIBLE),
            0, 0, vertical ? 2 : 100, vertical ? 100 : 2,
            context.parent, nil, context.hInstance, nil
        )

        guard let hwnd = hwnd else { return nil }

        SetPropW(hwnd, dividerPropName, HANDLE(bitPattern: 1))

        let state = D2DViewState(hwnd: hwnd, r: 0, g: 0, b: 0)
        state.drawCallback = { rt, brush, w, h in
            // A 1px separator centered in the area, in the light separator
            // color (black at 10%, as macOS draws it), over the inherited
            // background. It was a dark-theme gray, near-black on white.
            d2d1_SolidColorBrush_SetColor(brush, 0, 0, 0, win32DividerAlpha)
            if w >= h {
                let lineY = h / 2
                d2d1_RenderTarget_FillRectangle(rt, brush, 0, lineY, w, 1)
            } else {
                let lineX = w / 2
                d2d1_RenderTarget_FillRectangle(rt, brush, lineX, 0, 1, h)
            }
        }
        let ptr = Unmanaged.passRetained(state).toOpaque()
        SetWindowSubclass(hwnd, d2dViewProc, 50, DWORD_PTR(UInt(bitPattern: ptr)))
        if vertical { markExpandHeight(hwnd) } else { markExpandWidth(hwnd) }

        return hwnd
    }
}

/// Property name used to mark an HWND as an expandable Color view.
private let colorExpandPropName: UnsafePointer<WCHAR> = {
    "SwiftUIColorExpand".withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}()

/// Check if an HWND is a Color view that should expand to fill its container.
func isColorExpandHwnd(_ hwnd: HWND) -> Bool {
    return GetPropW(hwnd, colorExpandPropName) != nil
}

extension Color: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        registerD2DViewClassIfNeeded(hInstance: context.hInstance)

        let container = CreateWindowExW(
            0, d2dViewClassName, nil,
            DWORD(WS_CHILD | WS_VISIBLE),
            0, 0, px(20, for: context.parent), px(20, for: context.parent),
            context.parent, nil, context.hInstance, nil
        )

        guard let container = container else { return nil }

        // Mark as expandable so ZStack and other containers know to fill
        SetPropW(container, colorExpandPropName, HANDLE(bitPattern: 1))
        // Also register with the generic expand system so VStack/HStack
        // flex distribution detects Color as flexible alongside Spacers.
        markExpandWidth(container)
        markExpandHeight(container)

        // Fully transparent color (e.g. Color.clear, common as an alignment
        // placeholder): do NOT paint a filled rect. The D2D fill runs on an
        // opaque render target, so filling at alpha 0 leaves the target's
        // white clear color showing — a white box. Instead erase with the
        // inherited parent background so the color is genuinely see-through.
        if self.alpha == 0 {
            SetWindowSubclass(container, colorClearProc, 51, 0)
            return container
        }

        let cr = Float(self.red)
        let cg = Float(self.green)
        let cb = Float(self.blue)
        let ca = Float(self.alpha)
        let state = D2DViewState(hwnd: container, r: cr, g: cg, b: cb)
        state.currentFillColor = Win32ColorDescriptor(
            red: self.red,
            green: self.green,
            blue: self.blue,
            opacity: self.alpha
        )
        // Translucent over another view (a checkerboard behind a swatch):
        // a layered window with the color's alpha, drawn at full strength,
        // so Windows blends it with what is beneath. Decided when it
        // paints, once it's laid out.
        let see = Win32TranslucentColor(alpha: ca, red: cr, green: cg, blue: cb)
        state.drawCallback = { rt, brush, w, h in
            d2d1_SolidColorBrush_SetColor(brush, cr, cg, cb, see.layered ? 1 : ca)
            d2d1_RenderTarget_FillRectangle(rt, brush, 0, 0, w, h)
        }
        let ptr = Unmanaged.passRetained(state).toOpaque()
        SetPropW(container, d2dViewStatePropName, HANDLE(ptr))
        SetWindowSubclass(container, d2dViewProc, 50, DWORD_PTR(UInt(bitPattern: ptr)))
        if ca < 1 {
            SetWindowSubclass(container, translucentColorProc, 52,
                              DWORD_PTR(UInt(bitPattern: Unmanaged.passRetained(see).toOpaque())))
        }
        markHostedNodeKind(container, .color)

        return container
    }
}

/// Make `hwnd` a layered child window drawn with `alpha`. Returns whether
/// it is one now: layered children must be supported, and both calls work.
func win32MakeTranslucent(_ hwnd: HWND, alpha: Float) -> Bool {
    guard win32LayeredChildrenSupported else { return false }
    let ex = win32_GetWindowLongPtrW(hwnd, GWL_EXSTYLE)
    win32_SetWindowLongPtrW(hwnd, GWL_EXSTYLE, ex | LONG_PTR(WS_EX_LAYERED))
    guard win32_GetWindowLongPtrW(hwnd, GWL_EXSTYLE) & LONG_PTR(WS_EX_LAYERED) != 0,
          SetLayeredWindowAttributes(hwnd, 0, BYTE((alpha * 255).rounded()), DWORD(LWA_ALPHA)) else {
        win32_SetWindowLongPtrW(hwnd, GWL_EXSTYLE, ex)
        return false
    }
    return true
}

final class Win32TranslucentColor {
    let alpha: Float
    /// The color at full strength, for GDI.
    let solid: COLORREF
    var layered = false
    /// Tried once, when it first painted over a view.
    var tried = false
    init(alpha: Float, red: Float, green: Float, blue: Float) {
        self.alpha = alpha
        solid = win32_RGB(UInt8((red * 255).rounded()), UInt8((green * 255).rounded()), UInt8((blue * 255).rounded()))
    }
}

/// Before a translucent color paints: with a view beneath it, it becomes
/// a layered window with its alpha.
private let translucentColorProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uId, ref) in
    guard let hwnd, ref != 0 else { return DefSubclassProc(hwnd, uMsg, wParam, lParam) }
    let see = Unmanaged<Win32TranslucentColor>.fromOpaque(UnsafeRawPointer(bitPattern: UInt(ref))!)
    switch uMsg {
    case UINT(WM_PAINT):
        let see = see.takeUnretainedValue()
        // Layered child windows need the Windows 8 subsystem in the
        // executable; without them, or if a call fails, it keeps drawing
        // blended over the backdrop.
        if !see.tried, win32HasViewBeneath(hwnd) {
            see.tried = true
            see.layered = win32MakeTranslucent(hwnd, alpha: see.alpha)
        }
        // Layered, it's one flat fill: GDI, not a Direct2D window target.
        if see.layered {
            var ps = PAINTSTRUCT()
            let hdc = BeginPaint(hwnd, &ps)
            var rect = RECT()
            GetClientRect(hwnd, &rect)
            let brush = CreateSolidBrush(see.solid)
            FillRect(hdc, &rect, brush)
            DeleteObject(brush)
            EndPaint(hwnd, &ps)
            return 0
        }
    case UINT(WM_ERASEBKGND):
        if see.takeUnretainedValue().layered { return 1 }
    case UINT(WM_NCDESTROY):
        see.release()
        RemoveWindowSubclass(hwnd, translucentColorProc, uId)
    default:
        break
    }
    return DefSubclassProc(hwnd, uMsg, wParam, lParam)
}

/// Subclass proc for `Color.clear` placeholders: paints nothing, erasing
/// with the inherited parent background so the view is genuinely
/// transparent instead of showing the D2D target's white clear color.
private let colorClearProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uId, _) in
    switch uMsg {
    case UINT(WM_ERASEBKGND):
        return eraseWithInheritedBackground(hwnd: hwnd!, wParam: wParam)
    case UINT(WM_NCDESTROY):
        RemoveWindowSubclass(hwnd, colorClearProc, uId)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

extension Color: WinDescribable {
    public func winDescribeNode() -> Win32DescriptorNode {
        Win32DescriptorNode(
            kind: .color,
            typeName: String(describing: Self.self),
            props: .color(winColorDescriptor(self))
        )
    }
}

// MARK: - D2D view infrastructure

/// Shared window class for D2D-rendered views (Color, Divider, etc.)
private let d2dViewClassName: UnsafePointer<WCHAR> = {
    "SwiftUID2DView".withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}()

private let d2dViewStatePropName: UnsafePointer<WCHAR> = {
    "SwiftUID2DViewState".withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}()

private var d2dViewClassRegistered = false

private func registerD2DViewClassIfNeeded(hInstance: HINSTANCE) {
    guard !d2dViewClassRegistered else { return }
    d2dViewClassRegistered = true

    var wc = WNDCLASSEXW()
    wc.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
    wc.style = UINT(CS_HREDRAW | CS_VREDRAW)
    wc.lpfnWndProc = DefWindowProcW
    wc.hInstance = hInstance
    wc.hbrBackground = nil
    wc.lpszClassName = d2dViewClassName
    RegisterClassExW(&wc)
}

/// Per-HWND D2D state for custom-rendered views.
private class D2DViewState: Win32D2DPrintable {
    var backgroundCache = InheritedBackgroundCache()
    let hwnd: HWND
    var renderTarget: D2DRenderTarget?
    var brush: D2DBrush?
    var drawCallback: ((D2DRenderTarget, D2DBrush, Float, Float) -> Void)?
    var currentFillColor: Win32ColorDescriptor?

    init(hwnd: HWND, r: Float, g: Float, b: Float) {
        self.hwnd = hwnd
        // Defer render target creation until first WM_SIZE/WM_PAINT
        // when the window has a non-zero size.
    }

    func ensureRenderTarget(width: UInt32, height: UInt32) {
        if renderTarget == nil && width > 0 && height > 0 {
            renderTarget = D2DRenderer.shared.createRenderTarget(for: hwnd, width: width, height: height)
            if let rt = renderTarget {
                brush = D2DRenderer.shared.createBrush(rt, r: 0, g: 0, b: 0)
            }
        }
    }

    func resize(width: UInt32, height: UInt32) {
        if let rt = renderTarget, width > 0, height > 0 {
            D2DRenderer.shared.resize(rt, width: width, height: height)
        }
    }

    func paint() {
        if renderTarget == nil {
            var r = RECT()
            GetClientRect(hwnd, &r)
            ensureRenderTarget(width: UInt32(r.right), height: UInt32(r.bottom))
        }
        guard let rt = renderTarget, let brush = brush else { return }

        var rect = RECT()
        GetClientRect(hwnd, &rect)
        let w = Float(rect.right - rect.left)
        let h = Float(rect.bottom - rect.top)
        guard w > 0, h > 0 else { return }

        d2d1_RenderTarget_BeginDraw(rt)
        // Clear to the inherited background so thin views (e.g. Divider)
        // don't show a window-colored strip on custom backgrounds.
        let bg = backgroundCache.color(for: hwnd)
        d2d1_RenderTarget_Clear(rt, bg.r, bg.g, bg.b, 1.0)

        drawCallback?(rt, brush, w, h)

        let hr = d2d1_RenderTarget_EndDraw(rt)
        if hr < 0 { cleanup() }
    }

    func cleanup() {
        if let b = brush { D2DRenderer.shared.releaseBrush(b); brush = nil }
        if let rt = renderTarget { D2DRenderer.shared.releaseRenderTarget(rt); renderTarget = nil }
    }

    deinit { cleanup() }
}

/// Subclass proc for D2D-rendered views — handles WM_PAINT, WM_SIZE, WM_ERASEBKGND.
let d2dViewProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    guard dwRefData != 0 else { return DefSubclassProc(hwnd, uMsg, wParam, lParam) }

    let state = Unmanaged<D2DViewState>.fromOpaque(
        UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
    ).takeUnretainedValue()

    switch uMsg {
    case UINT(WM_PRINTCLIENT):
        if let hwnd, let hdc = HDC(bitPattern: UInt(wParam)) {
            win32PrintSwappingTarget(state, hwnd: hwnd, hdc: hdc) { state.paint() }
        }
        return 0
    case UINT(WM_SIZE):
        var rect = RECT()
        GetClientRect(hwnd, &rect)
        state.ensureRenderTarget(width: UInt32(rect.right), height: UInt32(rect.bottom))
        state.resize(width: UInt32(rect.right), height: UInt32(rect.bottom))
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    case UINT(WM_PAINT):
        // BeginPaint, not just ValidateRect: under a layered ancestor in a
        // hidden window, a window validated without it gets WM_PAINT again
        // without end (Win32NativeEffect.swift).
        var ps = PAINTSTRUCT()
        BeginPaint(hwnd, &ps)
        state.paint()
        EndPaint(hwnd, &ps)
        return 0
    case UINT(WM_ERASEBKGND):
        return 1
    case UINT(WM_NCDESTROY):
        RemovePropW(hwnd, d2dViewStatePropName)
        Unmanaged<D2DViewState>.fromOpaque(
            UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
        ).release()
        RemoveWindowSubclass(hwnd, d2dViewProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

func winSetColorFill(nativeSlotID: Int, color: Win32ColorDescriptor) -> Bool {
    guard let hwnd = HWND(bitPattern: nativeSlotID) else { return false }
    guard hostedNodeKind(of: hwnd) == .color else { return false }
    guard getWindowClassName(hwnd) == "SwiftUID2DView" else { return false }
    guard let rawState = GetPropW(hwnd, d2dViewStatePropName) else { return false }

    let state = Unmanaged<D2DViewState>.fromOpaque(UnsafeMutableRawPointer(rawState)).takeUnretainedValue()
    state.currentFillColor = color

    let cr = Float(color.red)
    let cg = Float(color.green)
    let cb = Float(color.blue)
    let ca = Float(color.opacity)
    state.drawCallback = { rt, brush, w, h in
        d2d1_SolidColorBrush_SetColor(brush, cr, cg, cb, ca)
        d2d1_RenderTarget_FillRectangle(rt, brush, 0, 0, w, h)
    }

    InvalidateRect(hwnd, nil, false)
    return true
}

func winCurrentColorFill(nativeSlotID: Int) -> Win32ColorDescriptor? {
    guard let hwnd = HWND(bitPattern: nativeSlotID) else { return nil }
    guard let rawState = GetPropW(hwnd, d2dViewStatePropName) else { return nil }
    let state = Unmanaged<D2DViewState>.fromOpaque(UnsafeMutableRawPointer(rawState)).takeUnretainedValue()
    return state.currentFillColor
}

func bindActionToCurrentEnvironment(_ action: @escaping () -> Void) -> () -> Void {
    let capturedEnvironment = getCurrentEnvironment()
    return {
        let previousEnvironment = getCurrentEnvironment()
        setCurrentEnvironment(capturedEnvironment)
        defer { setCurrentEnvironment(previousEnvironment) }
        action()
    }
}

func bindActionToCurrentEnvironment<T>(_ action: @escaping (T) -> Void) -> (T) -> Void {
    let capturedEnvironment = getCurrentEnvironment()
    return { value in
        let previousEnvironment = getCurrentEnvironment()
        setCurrentEnvironment(capturedEnvironment)
        defer { setCurrentEnvironment(previousEnvironment) }
        action(value)
    }
}

extension Button: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        let style = getCurrentEnvironment().buttonStyle
        let action = bindActionToCurrentEnvironment(action)
        let hwnd: HWND?
        if let textLabel = label as? Text {
            hwnd = createNativeButton(title: textLabel.content, action: action,
                                      style: style, context: context)
        } else {
            // Custom-label buttons: the container uses native HWND painting,
            // not D2D. .plain and .borderless have no background; a
            // borderless label with no color is dimmed
            // (Win32BorderlessButton.swift). The other styles keep the
            // button face, so white text in the label stays readable.
            hwnd = createCustomLabelButton(label: label, action: action, style: style, context: context)
        }
        // Lets the narrow path find this button and refresh it in place (#72).
        if let hwnd {
            markHostedNodeKind(hwnd, .button)
            // Focus finds it again by identity (#291).
            win32KeyControl(hwnd, Self.self)
            // Matches winDescribeNode: a label described by signature has no
            // descriptors for its HWNDs, so slot capture must skip them.
            if !(label is Text), !winDescribeButtonLabel(label).signature.isEmpty {
                SetPropW(hwnd, buttonLabelBySignaturePropName, HANDLE(bitPattern: 1))
            }
        }

        // Register keyboard shortcut if present in environment.
        // Guard the action with IsWindowEnabled so disabled buttons
        // don't fire when their shortcut key is pressed. Run the button's
        // current action, which a narrow pass may have replaced.
        if let hwnd = hwnd, let ks = getCurrentEnvironment().keyboardShortcut {
            let windowID = getCurrentEnvironment().windowID
            let buttonHwnd = hwnd
            let guardedAction: () -> Void = {
                if IsWindowEnabled(buttonHwnd) {
                    winCurrentButtonAction(buttonHwnd)?()
                }
            }
            let regID = KeyboardShortcutRegistry.shared.register(ks, windowID: windowID, action: guardedAction)

            let cleanup = Win32ShortcutCleanup(registrationID: regID)
            let ptr = Unmanaged.passRetained(cleanup).toOpaque()
            SetWindowSubclass(hwnd, win32ShortcutCleanupProc, 98, DWORD_PTR(UInt(bitPattern: ptr)))
        }

        return hwnd
    }
}

extension Button: WinDescribable {
    /// A plain `Text` label is the flat button's title. Any other label is a
    /// child, so a change inside it is planned like any other view, unless
    /// it isn't fully described: then it is compared by signature when it
    /// can be (`winDescribeButtonLabel`), else an undescribed leaf in it
    /// rejects the narrow path.
    public func winDescribeNode() -> Win32DescriptorNode {
        let action = bindActionToCurrentEnvironment(action)
        if let textLabel = label as? Text {
            return Win32DescriptorNode(
                kind: .button,
                typeName: String(describing: Self.self),
                props: .button(Win32ButtonDescriptor(title: textLabel.content, action: action))
            )
        }
        let described = winDescribeButtonLabel(label)
        return Win32DescriptorNode(
            kind: .button,
            typeName: String(describing: Self.self),
            props: .button(Win32ButtonDescriptor(title: nil, labelSignature: described.signature,
                                                 action: action)),
            children: described.children
        )
    }
}

private class Win32ShortcutCleanup {
    let registrationID: ShortcutRegistrationID
    init(registrationID: ShortcutRegistrationID) { self.registrationID = registrationID }
}

private let win32ShortcutCleanupProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    if uMsg == UINT(WM_NCDESTROY) {
        let cleanup = Unmanaged<Win32ShortcutCleanup>.fromOpaque(
            UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
        ).takeRetainedValue()
        KeyboardShortcutRegistry.shared.unregister(id: cleanup.registrationID)
        RemoveWindowSubclass(hwnd, win32ShortcutCleanupProc, uIdSubclass)
    }
    return DefSubclassProc(hwnd, uMsg, wParam, lParam)
}

// MARK: - textSelection Win32 extension

struct Win32TextSelectableKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// `.textSelection(.enabled)` above: each Text is created selectable.
    var win32TextSelectable: Bool {
        get { self[Win32TextSelectableKey.self] }
        set { self[Win32TextSelectableKey.self] = newValue }
    }
}

extension TextSelectionView: WinRendersChildrenUntracked, WinRenderable, WinDescribable {
    /// Down in the environment, as in SwiftUI: each Text below is created
    /// as a read-only Edit, which the user can select in and copy from,
    /// also when a stateful child rebuilds it.
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        var env = getCurrentEnvironment()
        env.win32TextSelectable = selectability == .enabled
        let previous = getCurrentEnvironment()
        setCurrentEnvironment(env)
        defer { setCurrentEnvironment(previous) }
        return winRenderView(content, in: context)
    }

    /// A changed selectability rebuilds the host: a Text is a different
    /// control then.
    public func winDescribeNode() -> Win32DescriptorNode {
        Win32DescriptorNode(
            kind: .composite,
            typeName: "TextSelectionView",
            props: .textSelection(selectability == .enabled),
            children: [winDescribeView(content)]
        )
    }
}

private let selectableTextSubclassID: UINT_PTR = 0x53454C31 // "SEL1"

/// A selectable Text: no margins, so its text sits where a Static's does,
/// and no caret (selectable text shows none in SwiftUI).
func win32MakeSelectableText(_ edit: HWND) {
    SendMessageW(edit, UINT(EM_SETMARGINS), WPARAM(EC_LEFTMARGIN | EC_RIGHTMARGIN), 0)
    SetWindowSubclass(edit, selectableTextProc, selectableTextSubclassID, 0)
}

/// Whether `hwnd` is a selectable Text (an Edit made by `Text`).
func win32IsSelectableText(_ hwnd: HWND) -> Bool {
    hostedNodeKind(of: hwnd) == .text && className(of: hwnd) == "Edit"
}

/// The selectable Texts in `root`'s subtree, `root` included.
func win32SelectableTextLabels(in root: HWND) -> [HWND] {
    var result: [HWND] = []
    func walk(_ hwnd: HWND) {
        if win32IsSelectableText(hwnd) { result.append(hwnd); return }
        var child = GetWindow(hwnd, UINT(GW_CHILD))
        while let c = child {
            walk(c)
            child = GetWindow(c, UINT(GW_HWNDNEXT))
        }
    }
    walk(root)
    return result
}

private let selectableTextProc: SUBCLASSPROC = { hwnd, uMsg, wParam, lParam, uIdSubclass, _ in
    switch uMsg {
    case UINT(WM_SETFOCUS):
        let result = DefSubclassProc(hwnd, uMsg, wParam, lParam)
        HideCaret(hwnd)
        return result
    case UINT(WM_SETFONT):
        // An Edit sets its margins from a new font; keep them at zero.
        let result = DefSubclassProc(hwnd, uMsg, wParam, lParam)
        SendMessageW(hwnd, UINT(EM_SETMARGINS), WPARAM(EC_LEFTMARGIN | EC_RIGHTMARGIN), 0)
        return result
    case UINT(WM_NCDESTROY):
        RemoveWindowSubclass(hwnd, selectableTextProc, uIdSubclass)
    default:
        break
    }
    return DefSubclassProc(hwnd, uMsg, wParam, lParam)
}

// MARK: - accessibilityLabel Win32 extension

private let accessibilityNameSubclassID: UINT_PTR = 0x41434331 // "ACC1"

extension AccessibilityLabelView: WinRendersChildrenUntracked, WinRenderable, WinDescribable {
    /// The label is the accessible name screen readers announce for the
    /// content's window (Dynamic Annotation, which UI Automation reads
    /// too), in place of its text or an icon's name. It's cleared when the
    /// window goes, as Microsoft recommends.
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        guard let hwnd = winRenderView(content, in: context) else { return nil }
        win32SetAccessibleLabel(hwnd, label)
        return hwnd
    }

    public func winDescribeNode() -> Win32DescriptorNode {
        Win32DescriptorNode(
            kind: .composite,
            typeName: "AccessibilityLabelView",
            props: .accessibilityLabel(label),
            children: [winDescribeView(content)]
        )
    }
}

/// Set `label` as `hwnd`'s accessible name, cleared when it's destroyed.
func win32SetAccessibleLabel(_ hwnd: HWND, _ label: String) {
    _ = label.withCString(encodedAs: UTF16.self) { win32_SetAccessibleName(hwnd, $0) }
    SetWindowSubclass(hwnd, accessibilityNameProc, accessibilityNameSubclassID, 0)
}

// MARK: - accessibilityIdentifier Win32 extension

extension AccessibilityIdentifierView: WinRendersChildrenUntracked, WinRenderable, WinDescribable {
    /// The identifier is the content window's UI Automation AutomationId
    /// (Dynamic Annotation), which test tools find it by.
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        guard let hwnd = winRenderView(content, in: context) else { return nil }
        _ = identifier.withCString(encodedAs: UTF16.self) { win32_SetAutomationId(hwnd, $0) }
        SetWindowSubclass(hwnd, accessibilityNameProc, accessibilityNameSubclassID, 0)
        return hwnd
    }

    /// As `.accessibilityLabel`: a changed identifier rebuilds the host.
    public func winDescribeNode() -> Win32DescriptorNode {
        Win32DescriptorNode(
            kind: .composite,
            typeName: "AccessibilityIdentifierView",
            props: .accessibilityIdentifier(identifier),
            children: [winDescribeView(content)]
        )
    }
}

/// `hwnd`'s AutomationId as UI Automation reports it, or nil.
func win32AutomationId(_ hwnd: HWND) -> String? {
    var buffer = [WCHAR](repeating: 0, count: 512)
    guard win32_GetAutomationId(hwnd, &buffer, Int32(buffer.count)) >= 0 else { return nil }
    return String(decodingCString: buffer, as: UTF16.self)
}

/// The accessible name a screen reader gets for `hwnd`, or nil.
func win32AccessibleName(_ hwnd: HWND) -> String? {
    var buffer = [WCHAR](repeating: 0, count: 512)
    guard win32_GetAccessibleName(hwnd, &buffer, Int32(buffer.count)) >= 0 else { return nil }
    return String(decodingCString: buffer, as: UTF16.self)
}

private let accessibilityNameProc: SUBCLASSPROC = { hwnd, uMsg, wParam, lParam, uIdSubclass, _ in
    if uMsg == UINT(WM_NCDESTROY), let hwnd {
        win32_ClearAccessibilityProps(hwnd)
        RemoveWindowSubclass(hwnd, accessibilityNameProc, uIdSubclass)
    }
    return DefSubclassProc(hwnd, uMsg, wParam, lParam)
}

// MARK: - onExitCommand Win32 extension

extension OnExitCommandView: WinRendersChildrenUntracked, WinRenderable {
    /// `.onExitCommand` is an Escape handler: an Escape shortcut in the
    /// window's registry, which the message pump dispatches whichever
    /// control has the focus (as GTK4 does). The innermost, most recent one
    /// wins. It goes when its view's window does.
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        let windowID = getCurrentEnvironment().windowID
        let regID = KeyboardShortcutRegistry.shared.register(
            KeyboardShortcut(.escape, modifiers: []),
            windowID: windowID,
            action: bindActionToCurrentEnvironment(action)
        )
        guard let hwnd = winRenderView(content, in: context) else {
            KeyboardShortcutRegistry.shared.unregister(id: regID)
            return nil
        }
        let cleanup = Win32ShortcutCleanup(registrationID: regID)
        // Its own subclass ID: a button's `.keyboardShortcut` uses 98 on
        // the same proc, and the content may be that button.
        SetWindowSubclass(hwnd, win32ShortcutCleanupProc, onExitCommandSubclassID,
                          DWORD_PTR(UInt(bitPattern: Unmanaged.passRetained(cleanup).toOpaque())))
        return hwnd
    }
}

private let onExitCommandSubclassID: UINT_PTR = 0x45534301 // "ESC"

// MARK: - focusedValue Win32 extension

extension FocusedValueView: WinRendersChildrenUntracked, WinRenderable {
	public func winCreateWidget(in context: RenderContext) -> HWND? {
		let windowID = getCurrentEnvironment().windowID
		let providerID = FocusedValuesStore.shared.register(
			windowID: windowID, key: keyType, value: value
		)

		let hwnd = winRenderView(content, in: context)

		// Unregister provider when the widget is destroyed
		if let hwnd = hwnd {
			let cleanup = Win32FocusedValueCleanup(providerID: providerID)
			let ptr = Unmanaged.passRetained(cleanup).toOpaque()
			SetWindowSubclass(hwnd, win32FocusedValueCleanupProc, 97, DWORD_PTR(UInt(bitPattern: ptr)))
		}

		return hwnd
	}
}

private class Win32FocusedValueCleanup {
	let providerID: FocusedValueProviderID
	init(providerID: FocusedValueProviderID) { self.providerID = providerID }
}

private let win32FocusedValueCleanupProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
	if uMsg == UINT(WM_NCDESTROY) {
		let cleanup = Unmanaged<Win32FocusedValueCleanup>.fromOpaque(
			UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
		).takeRetainedValue()
		FocusedValuesStore.shared.unregister(id: cleanup.providerID)
		RemoveWindowSubclass(hwnd, win32FocusedValueCleanupProc, uIdSubclass)
	}
	return DefSubclassProc(hwnd, uMsg, wParam, lParam)
}

// MARK: - dropDestination Win32 extension (OLE IDropTarget)

/// OLE must be initialized once per thread for RegisterDragDrop to work.
private var oleInitialized = false
private func ensureOleInitialized() {
	guard !oleInitialized else { return }
	OleInitialize(nil)
	oleInitialized = true
}

extension DropDestinationView: WinRenderable {
	public func winCreateWidget(in context: RenderContext) -> HWND? {
		ensureOleInitialized()

		// Create a stable wrapper container for the drop target.
		// The content inside may be rebuilt (destroyed + recreated) when
		// isTargeted triggers a state change, but the wrapper survives
		// so the OLE drag session is not interrupted.
		let staticClass: [WCHAR] = Array("STATIC".utf16) + [0]
		let wrapper = staticClass.withUnsafeBufferPointer { classPtr in
			CreateWindowExW(
				0,
				classPtr.baseAddress!,
				nil,
				DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
				0, 0, 0, 0,
				context.parent,
				nil,
				context.hInstance,
				nil
			)
		}!

		// Render content into the wrapper
		let childContext = RenderContext(parent: wrapper, hInstance: context.hInstance)
		guard let contentHwnd = winRenderView(content, in: childContext) else {
			return wrapper
		}

		// Create a stable overlay HWND above the composed child subtree.
		// OLE hit-testing resolves the window directly under the cursor;
		// if only the wrapper is registered, moving over nested child HWNDs
		// can cause DragLeave/DragEnter oscillation and visible hover flicker.
		let overlay = staticClass.withUnsafeBufferPointer { classPtr in
			CreateWindowExW(
				0,
				classPtr.baseAddress!,
				nil,
				DWORD(WS_CHILD | WS_VISIBLE),
				0, 0, 0, 0,
				wrapper,
				nil,
				context.hInstance,
				nil
			)
		}!

		// Size wrapper to match content and stretch both content and overlay.
		var rect = RECT()
		GetWindowRect(contentHwnd, &rect)
		let w = rect.right - rect.left
		let h = rect.bottom - rect.top
		SetWindowPos(wrapper, nil, 0, 0, w, h, UINT(SWP_NOMOVE | SWP_NOZORDER))
		SetWindowPos(contentHwnd, nil, 0, 0, w, h, UINT(SWP_NOZORDER))
		SetWindowPos(overlay, nil, 0, 0, w, h, 0)

		let layoutInfo = Win32DropDestinationLayoutInfo(content: contentHwnd, overlay: overlay)
		let layoutPtr = Unmanaged.passRetained(layoutInfo).toOpaque()
		SetWindowSubclass(wrapper, win32DropDestinationLayoutProc, 95, DWORD_PTR(UInt(bitPattern: layoutPtr)))

		// Register OLE drop target on the stable overlay.
		let target = SwiftDropTarget(
			hwnd: overlay, action: action, isTargeted: isTargeted
		)
		let hr = RegisterDragDrop(overlay, target.pDropTarget)
		if hr != S_OK {
			DragAcceptFiles(overlay, true)
		}

		// Store target for lifecycle management
		let retained = Unmanaged.passRetained(target).toOpaque()
		SetWindowSubclass(overlay, win32DropTargetCleanupProc, 96, DWORD_PTR(UInt(bitPattern: retained)))
		SetWindowSubclass(overlay, win32DropOverlayProc, 94, 0)

		return wrapper
	}
}

private final class Win32DropDestinationLayoutInfo {
	let content: HWND
	let overlay: HWND

	init(content: HWND, overlay: HWND) {
		self.content = content
		self.overlay = overlay
	}
}

private let win32DropDestinationLayoutProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
	guard dwRefData != 0 else { return DefSubclassProc(hwnd, uMsg, wParam, lParam) }
	let info = Unmanaged<Win32DropDestinationLayoutInfo>.fromOpaque(
		UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
	).takeUnretainedValue()

	switch uMsg {
	case UINT(WM_SIZE):
		var rect = RECT()
		GetClientRect(hwnd, &rect)
		let w = rect.right - rect.left
		let h = rect.bottom - rect.top
		SetWindowPos(info.content, nil, 0, 0, w, h, UINT(SWP_NOZORDER))
		SetWindowPos(info.overlay, nil, 0, 0, w, h, 0)
		return 0

	case UINT(WM_NCDESTROY):
		Unmanaged<Win32DropDestinationLayoutInfo>.fromOpaque(
			UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
		).release()
		RemoveWindowSubclass(hwnd, win32DropDestinationLayoutProc, uIdSubclass)
		return DefSubclassProc(hwnd, uMsg, wParam, lParam)

	default:
		return DefSubclassProc(hwnd, uMsg, wParam, lParam)
	}
}

// Keep the overlay visually transparent and forward clicks to the wrapper so
// tap-to-pick and other pointer interactions still reach the underlying view.
private let win32DropOverlayProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
	switch uMsg {
	case UINT(WM_ERASEBKGND):
		return 1

	case UINT(WM_LBUTTONDOWN), UINT(WM_LBUTTONUP), UINT(WM_LBUTTONDBLCLK), UINT(WM_MOUSEMOVE):
		if let parent = GetParent(hwnd) {
			return SendMessageW(parent, uMsg, wParam, lParam)
		}
		return 0

	case UINT(WM_NCDESTROY):
		RemoveWindowSubclass(hwnd, win32DropOverlayProc, uIdSubclass)
		return DefSubclassProc(hwnd, uMsg, wParam, lParam)

	default:
		return DefSubclassProc(hwnd, uMsg, wParam, lParam)
	}
}

/// Cleanup subclass — revokes drag/drop registration on window destroy.
/// Defers cleanup if a drag session is in progress.
private let win32DropTargetCleanupProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
	if uMsg == UINT(WM_NCDESTROY) {
		let target = Unmanaged<SwiftDropTarget>.fromOpaque(
			UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
		)
		if target.takeUnretainedValue().isDragging {
			// Drag in progress — don't revoke yet. The Drop or DragLeave
			// handler will clean up when the drag session ends.
			// Don't release — the target must stay alive.
		} else {
			RevokeDragDrop(hwnd)
			_ = target.takeRetainedValue()
		}
		RemoveWindowSubclass(hwnd, win32DropTargetCleanupProc, uIdSubclass)
	}
	return DefSubclassProc(hwnd, uMsg, wParam, lParam)
}

// MARK: - OLE IDropTarget COM implementation

/// A Swift class that implements the COM IDropTarget interface via a manual vtable.
/// This enables full OLE drag/drop with DragEnter/DragLeave/DragOver/Drop
/// callbacks, providing hover feedback (isTargeted) and proper cursor badges.
private final class SwiftDropTarget {
	let action: ([URL], CGPoint) -> Bool
	let isTargeted: ((Bool) -> Void)?
	let hwnd: HWND
	let rootHwnd: HWND  // top-level window for posting messages
	var refCount: ULONG = 1
	/// True while an OLE drag session is over this target.
	/// This still guards cleanup during rebuilds, but Win32 currently avoids
	/// calling `isTargeted` while OLE drag is active because Swift state
	/// changes can rebuild away the drop-target subtree before `Drop`.
	var isDragging = false

	/// The COM vtable — must be heap-allocated and stable for the object's lifetime.
	let vtbl: UnsafeMutablePointer<IDropTargetVtbl>

	/// The COM object struct pointing to our vtable.
	/// This is what we pass to RegisterDragDrop.
	let comObject: UnsafeMutablePointer<IDropTarget>

	/// Convenience pointer for RegisterDragDrop.
	var pDropTarget: UnsafeMutablePointer<IDropTarget> { comObject }

	init(hwnd: HWND, action: @escaping ([URL], CGPoint) -> Bool, isTargeted: ((Bool) -> Void)?) {
		self.hwnd = hwnd
		self.rootHwnd = findRootWindow(from: hwnd)
		self.action = action
		self.isTargeted = isTargeted

		// Allocate vtable
		self.vtbl = .allocate(capacity: 1)
		self.vtbl.pointee = IDropTargetVtbl(
			QueryInterface: swiftDropTarget_QueryInterface,
			AddRef: swiftDropTarget_AddRef,
			Release: swiftDropTarget_Release,
			DragEnter: swiftDropTarget_DragEnter,
			DragOver: swiftDropTarget_DragOver,
			DragLeave: swiftDropTarget_DragLeave,
			Drop: swiftDropTarget_Drop
		)

		// Allocate COM object struct
		self.comObject = .allocate(capacity: 1)
		self.comObject.pointee.lpVtbl = UnsafeMutablePointer(vtbl)

		// Register in global map so vtable functions can find us
		win32_dropTargetMap[UInt(bitPattern: comObject)] = self
	}

	deinit {
		win32_dropTargetMap.removeValue(forKey: UInt(bitPattern: comObject))
		vtbl.deallocate()
		comObject.deallocate()
	}

	/// Extract file URLs from an IDataObject.
	static func extractURLs(from pDataObj: UnsafeMutablePointer<IDataObject>?) -> [URL] {
		guard let pDataObj else { return [] }

		var fmt = FORMATETC(
			cfFormat: CLIPFORMAT(CF_HDROP),
			ptd: nil,
			dwAspect: DWORD(DVASPECT_CONTENT.rawValue),
			lindex: -1,
			tymed: DWORD(TYMED_HGLOBAL.rawValue)
		)
		var medium = STGMEDIUM()

		let hr = pDataObj.pointee.lpVtbl.pointee.GetData(pDataObj, &fmt, &medium)
		guard hr == S_OK else { return [] }
		defer { ReleaseStgMedium(&medium) }

		guard let hGlobal = medium.hGlobal else { return [] }
		let hDrop = hGlobal.assumingMemoryBound(to: HDROP__.self) as HDROP

		let fileCount = DragQueryFileW(hDrop, 0xFFFFFFFF, nil, 0)
		var urls: [URL] = []
		for i in 0..<fileCount {
			let bufLen = DragQueryFileW(hDrop, i, nil, 0) + 1
			var buffer = [WCHAR](repeating: 0, count: Int(bufLen))
			DragQueryFileW(hDrop, i, &buffer, bufLen)
			let path = String(decodingCString: buffer, as: UTF16.self)
			urls.append(URL(fileURLWithPath: path))
		}
		return urls
	}
}

/// Global map from COM object pointer to SwiftDropTarget.
private var win32_dropTargetMap: [UInt: SwiftDropTarget] = [:]

// MARK: - IDropTarget vtable function implementations

private func swiftDropTarget_QueryInterface(
	_ pThis: UnsafeMutablePointer<IDropTarget>?,
	_ riid: UnsafePointer<IID>?,
	_ ppvObject: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
) -> HRESULT {
	guard let ppvObject, let _ = riid else { return HRESULT(bitPattern: 0x80070057) } // E_INVALIDARG
	// Accept IUnknown and IDropTarget
	ppvObject.pointee = UnsafeMutableRawPointer(pThis)
	_ = pThis?.pointee.lpVtbl.pointee.AddRef(pThis)
	return S_OK
}

private func swiftDropTarget_AddRef(
	_ pThis: UnsafeMutablePointer<IDropTarget>?
) -> ULONG {
	guard let target = win32_dropTargetMap[UInt(bitPattern: pThis)] else { return 1 }
	target.refCount += 1
	return target.refCount
}

private func swiftDropTarget_Release(
	_ pThis: UnsafeMutablePointer<IDropTarget>?
) -> ULONG {
	guard let target = win32_dropTargetMap[UInt(bitPattern: pThis)] else { return 0 }
	target.refCount -= 1
	if target.refCount == 0 {
		win32_dropTargetMap.removeValue(forKey: UInt(bitPattern: pThis))
	}
	return target.refCount
}

private func swiftDropTarget_DragEnter(
	_ pThis: UnsafeMutablePointer<IDropTarget>?,
	_ pDataObj: UnsafeMutablePointer<IDataObject>?,
	_ grfKeyState: DWORD,
	_ pt: POINTL,
	_ pdwEffect: UnsafeMutablePointer<DWORD>?
) -> HRESULT {
	guard let target = win32_dropTargetMap[UInt(bitPattern: pThis)] else {
		pdwEffect?.pointee = DWORD(DROPEFFECT_NONE)
		return S_OK
	}
	target.isDragging = true
	// Win32 degrades `isTargeted` to a no-op for now. SwiftOpenUI rebuilds
	// destroy the drop-target subtree, so toggling Swift state during an
	// active OLE drag can invalidate the target before Drop fires.
	// Future fix: keep hover visuals entirely in native Win32 state for the
	// lifetime of the drag session, or otherwise preserve the registered
	// drop-target subtree without a Swift rebuild.
	pdwEffect?.pointee = DWORD(DROPEFFECT_COPY)
	return S_OK
}

private func swiftDropTarget_DragOver(
	_ pThis: UnsafeMutablePointer<IDropTarget>?,
	_ grfKeyState: DWORD,
	_ pt: POINTL,
	_ pdwEffect: UnsafeMutablePointer<DWORD>?
) -> HRESULT {
	pdwEffect?.pointee = DWORD(DROPEFFECT_COPY)
	return S_OK
}

private func swiftDropTarget_DragLeave(
	_ pThis: UnsafeMutablePointer<IDropTarget>?
) -> HRESULT {
	if let target = win32_dropTargetMap[UInt(bitPattern: pThis)] {
		target.isDragging = false
	}
	return S_OK
}

private func swiftDropTarget_Drop(
	_ pThis: UnsafeMutablePointer<IDropTarget>?,
	_ pDataObj: UnsafeMutablePointer<IDataObject>?,
	_ grfKeyState: DWORD,
	_ pt: POINTL,
	_ pdwEffect: UnsafeMutablePointer<DWORD>?
) -> HRESULT {
	guard let target = win32_dropTargetMap[UInt(bitPattern: pThis)] else {
		pdwEffect?.pointee = DWORD(DROPEFFECT_NONE)
		return S_OK
	}

	let urls = SwiftDropTarget.extractURLs(from: pDataObj)

	// Convert POINTL (screen coords) to client coords
	var clientPt = POINT(x: pt.x, y: pt.y)
	ScreenToClient(target.hwnd, &clientPt)
	// Drop location is handed to user code in logical points.
	let location = CGPoint(x: pxToPoints(Double(clientPt.x), for: target.hwnd),
	                       y: pxToPoints(Double(clientPt.y), for: target.hwnd))

	target.isDragging = false
	let accepted = target.action(urls, location)

	pdwEffect?.pointee = accepted ? DWORD(DROPEFFECT_COPY) : DWORD(DROPEFFECT_NONE)
	return S_OK
}

/// Create a flat D2D-rendered button with a text label.
func createNativeButton(title: String, action: @escaping () -> Void,
                        style: ButtonStyleType = .automatic, wrapsInListRow: Bool = false,
                        context: RenderContext) -> HWND? {
    registerD2DSurfaceClassIfNeeded(hInstance: context.hInstance)

    let measured = measureText(title, hwnd: context.parent)
    let buttonWidth = measured.width + px(24, for: context.parent)
    let buttonHeight = measured.height + px(12, for: context.parent)

    let hwnd = CreateWindowExW(
        0, d2dSurfaceClassName, nil,
        DWORD(WS_CHILD | WS_VISIBLE | WS_TABSTOP),
        0, 0, buttonWidth, buttonHeight,
        context.parent, nil, context.hInstance, nil
    )

    guard let hwnd = hwnd else { return nil }

    let state = FlatButtonState(hwnd: hwnd, title: title, action: action, buttonStyle: style)
    state.wrapsInListRow = wrapsInListRow
    let ptr = Unmanaged.passRetained(state).toOpaque()
    SetWindowSubclass(hwnd, flatButtonProc, 48, DWORD_PTR(UInt(bitPattern: ptr)))

    return hwnd
}

// MARK: - Flat D2D Button

class FlatButtonState {
    var backgroundCache = InheritedBackgroundCache()
    let hwnd: HWND
    var title: String
    var action: () -> Void
    let buttonStyle: ButtonStyleType
    /// A NavigationLink's title wraps in a List row, in any style, as in
    /// SwiftUI (#616).
    var wrapsInListRow = false
    /// The font last set (WM_SETFONT), answered to WM_GETFONT: a style
    /// modifier adds to it instead of starting from the body font (#646).
    var font: HFONT?
    /// Whether the title wraps, as with .plain, or stays on one line with
    /// "…", as with .bordered. A wrapping title takes a `.lineLimit` around
    /// it: one line is one line with "…" (#637).
    var wrapsTitle: Bool {
        (buttonStyle.win32IsBare || (wrapsInListRow && win32IsInListRow(hwnd))) && win32LineLimit(hwnd) != 1
    }
    var pressed: Bool = false
    var hovered: Bool = false
    var tracking: Bool = false
    var renderTarget: D2DRenderTarget?
    var brush: D2DBrush?
    /// Custom text color set by .foregroundColor(), nil = default dark text
    var textColorR: Float?
    var textColorG: Float?
    var textColorB: Float?
    /// The title's color from a `.foregroundColor` above: the nearest one,
    /// looked up when it paints, so a button in a row a lazy stack builds
    /// later has it too (#619); else the one set on it.
    var foregroundColor: (Float, Float, Float)? {
        if let c = win32NearestForegroundColor(of: hwnd) { return (c.0, c.1, c.2) }
        if let r = textColorR, let g = textColorG, let b = textColorB { return (r, g, b) }
        return nil
    }
    /// The color the title was last drawn in (r, g, b, alpha): for tests.
    var titleColor: (Float, Float, Float, Float)?
    /// Custom DirectWrite text format set by .font(), nil = default
    var customTextFormat: DWriteTextFormat?

    init(hwnd: HWND, title: String, action: @escaping () -> Void,
         buttonStyle: ButtonStyleType = .automatic) {
        self.hwnd = hwnd
        self.title = title
        self.action = action
        self.buttonStyle = buttonStyle
    }

    func ensureTarget(width: UInt32, height: UInt32) {
        guard width > 0, height > 0 else { return }
        if let old = renderTarget { D2DRenderer.shared.releaseRenderTarget(old) }
        if let old = brush { D2DRenderer.shared.releaseBrush(old) }
        renderTarget = D2DRenderer.shared.createRenderTarget(for: hwnd, width: width, height: height)
        if let rt = renderTarget { brush = D2DRenderer.shared.createBrush(rt, r: 0, g: 0, b: 0) }
    }

    func paint() {
        if renderTarget == nil {
            var r = RECT()
            GetClientRect(hwnd, &r)
            ensureTarget(width: UInt32(r.right), height: UInt32(r.bottom))
        }
        guard let rt = renderTarget, let brush = brush else { return }

        var rect = RECT()
        GetClientRect(hwnd, &rect)
        let w = Float(rect.right)
        let h = Float(rect.bottom)
        guard w > 0, h > 0 else { return }
        d2d1_RenderTarget_BeginDraw(rt)
        draw(rt, brush, w, h)
        _ = d2d1_RenderTarget_EndDraw(rt)
    }

    /// Draws into `hdc` for WM_PRINTCLIENT: a snapshot of a native subtree
    /// (Win32NativeEffect.swift) can't read the window's own target.
    func print(_ hdc: HDC) {
        var rect = RECT()
        GetClientRect(hwnd, &rect)
        win32DrawIntoDC(hdc, width: Int(rect.right), height: Int(rect.bottom)) { rt, brush in
            draw(rt, brush, Float(rect.right), Float(rect.bottom))
        }
    }

    private func draw(_ rt: D2DRenderTarget, _ brush: D2DBrush, _ w: Float, _ h: Float) {
        // Clear with parent background
        let (bgR, bgG, bgB) = backgroundCache.color(for: hwnd)
        d2d1_RenderTarget_Clear(rt, bgR, bgG, bgB, 1.0)

        // Radius is 5pt; the 0.5/1px insets and hairline strokes below stay
        // physical pixels so borders remain crisp at any scale.
        let cornerRadius = Float(pxExact(5, for: hwnd))
        let enabled = IsWindowEnabled(hwnd)

        switch buttonStyle {
        case .plain, .borderless:
            // No background or border — just the label
            break

        case .borderedProminent:
            // Filled accent background
            if !enabled {
                d2d1_SolidColorBrush_SetColor(brush, 0.75, 0.82, 0.92, 1)
            } else if pressed {
                d2d1_SolidColorBrush_SetColor(brush, 0.0, 0.35, 0.85, 1)
            } else if hovered {
                d2d1_SolidColorBrush_SetColor(brush, 0.0, 0.42, 0.95, 1)
            } else {
                d2d1_SolidColorBrush_SetColor(brush, 0.0, 0.48, 1.0, 1)
            }
            d2d1_RenderTarget_FillRoundedRectangle(rt, brush,
                1, 1, w - 2, h - 2, cornerRadius, cornerRadius)

        case .automatic, .bordered:
            // Default bordered button
            if !enabled {
                d2d1_SolidColorBrush_SetColor(brush, 0.94, 0.94, 0.94, 1)
            } else if pressed {
                d2d1_SolidColorBrush_SetColor(brush, 0.78, 0.78, 0.80, 1)
            } else if hovered {
                d2d1_SolidColorBrush_SetColor(brush, 0.88, 0.88, 0.90, 1)
            } else {
                d2d1_SolidColorBrush_SetColor(brush, 0.92, 0.92, 0.94, 1)
            }
            d2d1_RenderTarget_FillRoundedRectangle(rt, brush,
                1, 1, w - 2, h - 2, cornerRadius, cornerRadius)

            // Border
            if !enabled {
                d2d1_SolidColorBrush_SetColor(brush, 0.85, 0.85, 0.85, 1)
            } else {
                d2d1_SolidColorBrush_SetColor(brush, 0.75, 0.75, 0.78, 1)
            }
            d2d1_RenderTarget_DrawRoundedRectangle(rt, brush,
                0.5, 0.5, w - 1, h - 1, cornerRadius, cornerRadius, 1)
        }

        // Text — centered, with optional custom color/font
        let tr: Float, tg: Float, tb: Float
        var ta: Float = 1
        let foreground = foregroundColor
        if buttonStyle == .borderless {
            // A color set outside the button stays as strong when it is
            // disabled; else the text color, half as strong (a quarter
            // disabled).
            if let (r, g, b) = foreground {
                tr = r; tg = g; tb = b
            } else {
                tr = 0.1; tg = 0.1; tb = 0.1
                ta = win32BorderlessStrength(enabled: enabled)
            }
        } else if !enabled {
            // Faded text for disabled state
            tr = 0.6; tg = 0.6; tb = 0.6
        } else if buttonStyle == .borderedProminent {
            (tr, tg, tb) = foreground ?? (1, 1, 1)
        } else {
            (tr, tg, tb) = foreground ?? (0.1, 0.1, 0.1)
        }
        titleColor = (tr, tg, tb, ta)
        d2d1_SolidColorBrush_SetColor(brush, tr, tg, tb, ta)
        if let fmt = titleFormat() {
            dwrite_TextFormat_SetTextAlignment(fmt, 2) // center
            // As in SwiftUI: a bordered button keeps its title on one line,
            // cut short with "…"; a plain one wraps it, and is as tall as
            // its lines (win32FlatButtonHeight), and so does a borderless one.
            if wrapsTitle {
                D2DRenderer.shared.drawText(limitedTitle(width: w, format: fmt), target: rt, format: fmt,
                                             brush: brush, x: 0, y: 0, width: w, height: h)
            } else {
                let box = singleLineTitleBox(width: w, format: fmt)
                D2DRenderer.shared.setSingleLine(fmt, true)
                D2DRenderer.shared.drawText(box.text, target: rt, format: fmt,
                                             brush: brush, x: box.x, y: 0, width: box.width, height: h)
                D2DRenderer.shared.setSingleLine(fmt, false)
            }
            dwrite_TextFormat_SetTextAlignment(fmt, 0) // restore to leading
        }

        // Focus ring (only when enabled)
        if enabled && GetFocus() == hwnd {
            d2d1_SolidColorBrush_SetColor(brush, 0.0, 0.48, 1.0, 0.6)
            d2d1_RenderTarget_DrawRoundedRectangle(rt, brush,
                1.5, 1.5, w - 3, h - 3, cornerRadius - 1, cornerRadius - 1, 1.5)
        }
    }

    func cleanup() {
        if let b = brush { D2DRenderer.shared.releaseBrush(b); brush = nil }
        if let rt = renderTarget { D2DRenderer.shared.releaseRenderTarget(rt); renderTarget = nil }
    }

    deinit { cleanup() }
}

let flatButtonProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    guard dwRefData != 0 else { return DefSubclassProc(hwnd, uMsg, wParam, lParam) }
    let state = Unmanaged<FlatButtonState>.fromOpaque(
        UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
    ).takeUnretainedValue()

    switch uMsg {
    case UINT(WM_PAINT):
        var ps = PAINTSTRUCT()
        BeginPaint(hwnd, &ps)
        state.paint()
        EndPaint(hwnd, &ps)
        return 0
    case UINT(WM_PRINTCLIENT):
        if let hdc = HDC(bitPattern: UInt(wParam)) { state.print(hdc) }
        return 0

    case UINT(WM_SIZE):
        var r = RECT()
        GetClientRect(hwnd!, &r)
        state.ensureTarget(width: UInt32(r.right), height: UInt32(r.bottom))
        return 0

    case UINT(WM_ENABLE):
        // Clear stale interaction state and repaint
        if wParam == 0 {
            state.pressed = false
            state.hovered = false
            state.tracking = false
            if GetCapture() == hwnd { ReleaseCapture() }
        }
        InvalidateRect(hwnd, nil, false)
        return 0

    case UINT(WM_LBUTTONDOWN):
        guard IsWindowEnabled(hwnd) else { return 0 }
        SetCapture(hwnd)
        SetFocus(hwnd)
        state.pressed = true
        InvalidateRect(hwnd, nil, false)
        return 0

    case UINT(WM_LBUTTONUP):
        let wasPressed = state.pressed
        state.pressed = false
        ReleaseCapture()
        InvalidateRect(hwnd, nil, false)
        if wasPressed && IsWindowEnabled(hwnd) {
            var rect = RECT()
            GetClientRect(hwnd, &rect)
            let x = Int32(win32_GET_X_LPARAM(lParam))
            let y = Int32(win32_GET_Y_LPARAM(lParam))
            if x >= 0 && x < rect.right && y >= 0 && y < rect.bottom {
                state.action()
            }
        }
        return 0

    case UINT(WM_CAPTURECHANGED):
        // Another window took the press, such as a drag around the button:
        // no click.
        if state.pressed, HWND(bitPattern: Int(lParam)) != hwnd {
            state.pressed = false
            InvalidateRect(hwnd, nil, false)
        }
        return 0

    case UINT(WM_MOUSEMOVE):
        guard IsWindowEnabled(hwnd) else { return 0 }
        if !state.tracking {
            var tme = TRACKMOUSEEVENT()
            tme.cbSize = DWORD(MemoryLayout<TRACKMOUSEEVENT>.size)
            tme.dwFlags = DWORD(TME_LEAVE)
            tme.hwndTrack = hwnd
            TrackMouseEvent(&tme)
            state.tracking = true
        }
        if !state.hovered {
            state.hovered = true
            InvalidateRect(hwnd, nil, false)
        }
        return 0

    case UINT(WM_MOUSELEAVE):
        state.hovered = false
        state.tracking = false
        InvalidateRect(hwnd, nil, false)
        return 0

    case UINT(WM_KEYDOWN):
        if wParam == WPARAM(VK_SPACE) || wParam == WPARAM(VK_RETURN) {
            guard IsWindowEnabled(hwnd) else { return 0 }
            state.pressed = true
            InvalidateRect(hwnd, nil, false)
            return 0
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    case UINT(WM_KEYUP):
        if wParam == WPARAM(VK_SPACE) || wParam == WPARAM(VK_RETURN) {
            if state.pressed {
                state.pressed = false
                InvalidateRect(hwnd, nil, false)
                if IsWindowEnabled(hwnd) {
                    state.action()
                }
            }
            return 0
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    case UINT(WM_GETFONT):
        return state.font.map { LRESULT(Int(bitPattern: $0)) } ?? 0

    case UINT(WM_SETFONT):
        // Font modifier sends WM_SETFONT — extract HFONT metrics and create
        // a matching DirectWrite format for D2D text rendering.
        if wParam != 0, let hfont = HFONT(bitPattern: UInt(wParam)) {
            state.font = hfont
            var lf = LOGFONTW()
            if GetObjectW(hfont, Int32(MemoryLayout<LOGFONTW>.size), &lf) != 0 {
                // HFONT was created with -height where height = pointSize * scale.
                // DirectWrite textFormat expects the same pointSize * scale value.
                let fontSize = abs(Float(lf.lfHeight))
                let bold = lf.lfWeight >= FW_SEMIBOLD
                let italic = lf.lfItalic != 0
                let fmt = D2DRenderer.shared.textFormat(
                    fontSize: max(fontSize, 8), bold: bold, italic: italic)
                state.customTextFormat = fmt
                // Re-measure with the new font and resize button
                let (tw, th): (Int32, Int32) = {
                    if let fmt = fmt {
                        let (w, h) = D2DRenderer.shared.measureText(state.title, format: fmt)
                        return (Int32(w) + px(4, for: hwnd!), Int32(h) + px(2, for: hwnd!))
                    }
                    return (measureText(state.title, hwnd: hwnd!).width,
                            measureText(state.title, hwnd: hwnd!).height)
                }()
                let bw = tw + px(24, for: hwnd!)
                let bh = th + px(12, for: hwnd!)
                SetWindowPos(hwnd, nil, 0, 0, bw, bh, UINT(SWP_NOZORDER | SWP_NOMOVE))
                InvalidateRect(hwnd, nil, false)
            }
        }
        return 0

    case UINT(WM_GETDLGCODE):
        return LRESULT(DLGC_BUTTON | DLGC_WANTALLKEYS)

    case UINT(WM_SETFOCUS), UINT(WM_KILLFOCUS):
        InvalidateRect(hwnd, nil, false)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    case UINT(WM_NCDESTROY):
        state.cleanup()
        Unmanaged<FlatButtonState>.fromOpaque(
            UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
        ).release()
        RemoveWindowSubclass(hwnd, flatButtonProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

/// Create a clickable container that renders a custom label view inside.
/// This handles Button(action:) { HStack { Text("★").foregroundColor(.yellow); Text("Star") } }
func createCustomLabelButton<Label: View>(label: Label, action: @escaping () -> Void,
                                         style: ButtonStyleType = .automatic, isLink: Bool = false,
                                         context: RenderContext) -> HWND? {
    registerCustomButtonClassIfNeeded(hInstance: context.hInstance)

    // Create a clickable container with WS_TABSTOP for keyboard focus
    let container = CreateWindowExW(
        0, customButtonClassName, nil,
        DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN | WS_TABSTOP),
        0, 0, 0, 0,
        context.parent, nil, context.hInstance, nil
    )

    guard let container = container else { return nil }

    // Render the label view inside the container. A borderless button's
    // label with no color set outside it is dimmed: its texts here (in
    // WM_CTLCOLORSTATIC), its bare shapes through the environment.
    // Not again in a label that is dimmed already (a button in a
    // borderless button's label).
    let borderless = style == .borderless
    let env = getCurrentEnvironment()
    let dimmed = borderless && !env.win32HasForegroundColor && !env.win32LabelDimmed
    let childContext = RenderContext(parent: container, hInstance: context.hInstance)
    // As in SwiftUI, its texts stay on one line with "…", as a string title
    // does, unless the button is .plain or .borderless, or is a link in a
    // List row (#626, #616). A .lineLimit in the label wins; one around the
    // button doesn't reach it (#637), so its texts aren't created with it
    // (#699).
    let wraps = style.win32IsBare || (isLink && win32IsInListRow(container))
    let childHwnd: HWND? = win32WithTextLayoutAround({ if !wraps { $0.lineLimit = nil } }) {
        if dimmed {
            let previous = getCurrentEnvironment()
            var env = previous
            env.win32LabelDimmed = true
            setCurrentEnvironment(env)
            defer { setCurrentEnvironment(previous) }
            return winRenderView(label, in: childContext)
        }
        return winRenderView(label, in: childContext)
    }

    if !wraps, let child = childHwnd {
        let isButton: (HWND) -> Bool = {
            win32CustomLabelButtonChildNatural($0) != nil || win32FlatButtonTitleColor($0) != nil
        }
        if hostedNodeKind(of: child) == .text { win32MarkTitleTexts(in: container, isButton: isButton) }
        else { win32MarkTitleTexts(in: child, isButton: isButton) }
    }

    // Size the container to fit the label + button padding
    var naturalW: Int32 = 24
    var naturalH: Int32 = 12
    if let child = childHwnd {
        var childRect = RECT()
        GetWindowRect(child, &childRect)
        naturalW = childRect.right - childRect.left
        naturalH = childRect.bottom - childRect.top
    }
    SetWindowPos(container, nil, 0, 0, naturalW, naturalH, UINT(SWP_NOZORDER | SWP_NOMOVE))
    // A label that stretches (a Color, a frame with only a height) makes
    // the button stretch, as in SwiftUI: a row of such buttons shares the
    // width.
    if let child = childHwnd { propagateExpandFlags(from: child, to: container) }

    // Center the label inside the container
    if let child = childHwnd {
        var childRect = RECT()
        GetWindowRect(child, &childRect)
        let cw = childRect.right - childRect.left
        let ch = childRect.bottom - childRect.top
        let x = (naturalW - cw) / 2
        let y = (naturalH - ch) / 2
        SetWindowPos(child, nil, x, y, cw, ch, UINT(SWP_NOZORDER))
    }

    // Make all descendant HWNDs mouse-transparent so clicks pass through to
    // this container. Without this, Win32 hit-testing delivers mouse events
    // to the deepest child HWND under the cursor, bypassing the container.
    if let child = childHwnd {
        makeMouseTransparent(child)
    }

    // Install click handler
    let btnInfo = CustomButtonInfo(action: action, child: childHwnd)
    btnInfo.childNatural = (naturalW, naturalH)
    btnInfo.borderless = borderless
    btnInfo.bare = style.win32IsBare
    btnInfo.dimmed = dimmed
    let infoPtr = Unmanaged.passRetained(btnInfo).toOpaque()
    SetWindowSubclass(container, customButtonProc, 30, DWORD_PTR(UInt(bitPattern: infoPtr)))

    return container
}

extension FlatButtonState {
    /// What a bordered button draws as its one-line title, `width` wide,
    /// and where:
    /// - the whole title, centered, when it fits with 6pt on each side;
    /// - if not, the title cut short with "…" inside the button's 12pt
    ///   padding, in a box never narrower than "…" itself;
    /// - "…" alone when that box can't hold the first character and "…":
    ///   DirectWrite keeps the first character, which would spill out.
    /// Matches SwiftUI on macOS: "+" is whole down to 20pt; "OK" is whole at
    /// 40pt and "…" at 28pt and 24pt.
    func singleLineTitleBox(width w: Float, format: DWriteTextFormat) -> (x: Float, width: Float, text: String) {
        let measure = { (s: String) in D2DRenderer.shared.measureText(s, format: format).0 }
        if measure(title) + 2 * Float(pxExact(6, for: hwnd)) <= w { return (0, w, title) }
        let boxWidth = max(w - 2 * Float(px(12, for: hwnd)), measure("…"))
        let x = (w - boxWidth) / 2
        guard let first = title.first, measure(title) > boxWidth else { return (x, boxWidth, title) }
        return (x, boxWidth, measure(String(first) + "…") > boxWidth ? "…" : title)
    }

    /// The format the title is drawn with.
    func titleFormat() -> DWriteTextFormat? {
        customTextFormat ?? D2DRenderer.shared.textFormat(
            fontSize: Float(defaultBodyFontSize) * Float(dpiScaleFactor(for: hwnd)))
    }
}

extension FlatButtonState {
    /// A wrapping title as drawn at `width`: cut short with "…" to the
    /// lines a `.lineLimit` around it allows (#637).
    func limitedTitle(width: Float, format fmt: DWriteTextFormat) -> String {
        guard let limit = win32LineLimit(hwnd), limit > 1 else { return title }
        let r = D2DRenderer.shared
        let oneLine = r.measureText(title, format: fmt).1
        let most = oneLine * Float(limit) + 0.5
        func fits(_ s: String) -> Bool { r.measureText(s, format: fmt, maxWidth: max(1, width)).1 <= most }
        if fits(title) { return title }
        let chars = Array(title)
        var low = 0, high = chars.count
        while low < high {
            let mid = (low + high + 1) / 2
            if fits(String(chars[..<mid]) + "…") { low = mid } else { high = mid - 1 }
        }
        var end = low
        while end > 0, chars[end - 1] == " " { end -= 1 }
        return String(chars[..<end]) + "…"
    }
}

/// The title a flat button draws, nil if `hwnd` isn't one. For tests.
func win32FlatButtonShownTitle(_ hwnd: HWND) -> String? {
    guard let state = flatButtonState(hwnd), let fmt = state.titleFormat() else { return nil }
    var r = RECT()
    GetClientRect(hwnd, &r)
    return state.wrapsTitle ? state.limitedTitle(width: Float(r.right), format: fmt) : state.title
}

/// Where a bordered flat button draws its title at its current width, and
/// the title's whole width: nil if `hwnd` isn't one. For tests.
func win32FlatButtonTitleBox(_ hwnd: HWND) -> (x: Float, width: Float, text: String, titleWidth: Float)? {
    guard let state = flatButtonState(hwnd), !state.wrapsTitle, let fmt = state.titleFormat() else { return nil }
    var r = RECT()
    GetClientRect(hwnd, &r)
    let box = state.singleLineTitleBox(width: Float(r.right), format: fmt)
    return (box.x, box.width, box.text, D2DRenderer.shared.measureText(state.title, format: fmt).0)
}

/// The color a flat button draws its title in (r, g, b, alpha), painting
/// it first: nil if `hwnd` isn't one. For tests.
func win32FlatButtonTitleColor(_ hwnd: HWND) -> (Float, Float, Float, Float)? {
    guard let state = flatButtonState(hwnd) else { return nil }
    state.paint()
    return state.titleColor
}

/// A flat button's height at `width`, nil if `hwnd` isn't one. A plain
/// button wraps its title (as in SwiftUI), so it grows by the lines it
/// adds; a bordered one keeps one line.
func win32FlatButtonHeight(_ hwnd: HWND, width: Int32, natural: Int32) -> Int32? {
    guard let state = flatButtonState(hwnd) else { return nil }
    guard state.wrapsTitle, let fmt = state.titleFormat() else { return natural }
    let oneLine = D2DRenderer.shared.measureText(state.title, format: fmt).1
    var wrapped = D2DRenderer.shared.measureText(state.title, format: fmt, maxWidth: Float(max(1, width))).1
    // At most as many lines as a .lineLimit around it allows (#637).
    if let limit = win32LineLimit(hwnd), oneLine > 0 { wrapped = min(wrapped, oneLine * Float(limit)) }
    return natural + Int32(max(0, wrapped - oneLine))
}

/// A flat button's narrowest width, nil if `hwnd` isn't one: a bordered
/// button can shrink to its padding and "…"; a plain one to its longest
/// word.
func win32FlatButtonMinWidth(_ hwnd: HWND, natural: Int32) -> Int32? {
    guard let state = flatButtonState(hwnd), let fmt = state.titleFormat() else { return nil }
    if state.wrapsTitle {
        let longest = state.title.split(whereSeparator: \.isWhitespace)
            .map { D2DRenderer.shared.measureText(String($0), format: fmt).0 }.max() ?? 0
        return min(natural, Int32(longest.rounded(.up)) + 1)
    }
    let ellipsis = D2DRenderer.shared.measureText("…", format: fmt).0
    return min(natural, Int32(ellipsis.rounded(.up)) + 2 * px(12, for: hwnd))
}

private func flatButtonState(_ hwnd: HWND) -> FlatButtonState? {
    var ref: DWORD_PTR = 0
    guard GetWindowSubclass(hwnd, flatButtonProc, 48, &ref), ref != 0 else { return nil }
    return Unmanaged<FlatButtonState>
        .fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(ref))!).takeUnretainedValue()
}

/// What a button shows as text: a flat button's title, or the texts of the
/// Statics in a custom label, in order. Nil if `hwnd` isn't a button. Used
/// to find a focused button again after a full rebuild (#81).
func winButtonLabelText(_ hwnd: HWND) -> String? {
    if let state = flatButtonState(hwnd) { return state.title }
    guard customButtonInfo(hwnd) != nil else { return nil }
    var texts: [String] = []
    func collect(_ parent: HWND) {
        var child = GetWindow(parent, UINT(GW_CHILD))
        while let c = child {
            var className = [WCHAR](repeating: 0, count: 64)
            if GetClassNameW(c, &className, Int32(className.count)) > 0,
               String(decodingCString: className, as: UTF16.self) == "Static" {
                var text = [WCHAR](repeating: 0, count: 256)
                GetWindowTextW(c, &text, Int32(text.count))
                texts.append(String(decodingCString: text, as: UTF16.self))
            }
            collect(c)
            child = GetWindow(c, UINT(GW_HWNDNEXT))
        }
    }
    collect(hwnd)
    return texts.joined(separator: "\n")
}

private func customButtonInfo(_ hwnd: HWND) -> CustomButtonInfo? {
    var ref: DWORD_PTR = 0
    guard GetWindowSubclass(hwnd, customButtonProc, 30, &ref), ref != 0 else { return nil }
    return Unmanaged<CustomButtonInfo>
        .fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(ref))!).takeUnretainedValue()
}

/// The action a button runs now; a narrow pass may have replaced it.
func winCurrentButtonAction(_ hwnd: HWND) -> (() -> Void)? {
    flatButtonState(hwnd)?.action ?? customButtonInfo(hwnd)?.action
}

/// Refresh a kept button in place (#72): install the latest action, and for
/// a flat button the latest title, resizing it and the layouts above it when
/// the title's size changes. The HWND, its press state and capture are kept.
/// Returns false if `hwnd` isn't a button, so the host falls back to a full
/// rebuild rather than keep a stale action.
func winRefreshButton(_ hwnd: HWND, title: String?, action: @escaping () -> Void) -> Bool {
    if let state = flatButtonState(hwnd) {
        state.action = action
        guard let title, title != state.title else { return true }
        let parent = GetParent(hwnd) ?? hwnd
        let oldSize = winFlatButtonSize(state.title, against: parent)
        state.title = title
        InvalidateRect(hwnd, nil, false)
        let newSize = winFlatButtonSize(title, against: parent)
        if newSize != oldSize {
            winPropagateNaturalSize(of: hwnd, to: newSize)
        }
        return true
    }
    if let info = customButtonInfo(hwnd), title == nil {
        info.action = action
        return true
    }
    return false
}

/// A flat button's natural size for `title`, as `createNativeButton` sizes it.
private func winFlatButtonSize(_ title: String, against parent: HWND) -> WinSize {
    let measured = measureText(title, hwnd: parent)
    return WinSize(width: measured.width + px(24, for: parent), height: measured.height + px(12, for: parent))
}

/// Subclass proc that returns HTTRANSPARENT for WM_NCHITTEST,
/// making the HWND pass mouse events through to the parent.
/// Unlike WS_EX_TRANSPARENT, this does NOT affect painting.
private let mouseTransparentProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    if uMsg == UINT(WM_NCHITTEST) {
        return LRESULT(HTTRANSPARENT)
    }
    if uMsg == UINT(WM_NCDESTROY) {
        RemoveWindowSubclass(hwnd, mouseTransparentProc, uIdSubclass)
    }
    return DefSubclassProc(hwnd, uMsg, wParam, lParam)
}

/// Recursively make an HWND and all its descendants pass mouse events
/// through to the parent container, without affecting painting.
private let mouseTransparentSubclassID: UINT_PTR = 31

private func makeMouseTransparent(_ hwnd: HWND) {
    SetWindowSubclass(hwnd, mouseTransparentProc, mouseTransparentSubclassID, 0)

    for child in win32ViewChildren(of: hwnd) { makeMouseTransparent(child) }
}

private class CustomButtonInfo {
    var action: () -> Void
    let child: HWND?
    var pressed: Bool = false
    /// `.borderless`: its label keeps its colors when disabled, and may be
    /// dimmed.
    var borderless = false
    /// `.plain` or `.borderless`: no background, what is behind it (#611).
    var bare = false
    /// `.borderless` with no color set outside: texts with no color of
    /// their own are dimmed.
    var dimmed = false
    var backgroundCache = InheritedBackgroundCache()
    /// The label's natural size.
    var childNatural: Win32NaturalPair = (0, 0)
    init(action: @escaping () -> Void, child: HWND?) {
        self.action = action
        self.child = child
    }
}

/// A button with a view as its label: its height at `width`, from its
/// label's. Nil if `hwnd` isn't one.
func win32CustomLabelButtonHeight(_ hwnd: HWND, width: Int32) -> Int32? {
    var ref: DWORD_PTR = 0
    guard GetWindowSubclass(hwnd, customButtonProc, 30, &ref), ref != 0 else { return nil }
    let info = Unmanaged<CustomButtonInfo>.fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(ref))!)
        .takeUnretainedValue()
    guard let child = info.child else { return nil }
    return win32HeightForWidth(child, min(width, info.childNatural.width), natural: info.childNatural)
}

/// A button with a view as its label: its label's natural size, which is
/// its own. Nil if `hwnd` isn't one.
func win32CustomLabelButtonChildNatural(_ hwnd: HWND) -> Win32NaturalPair? {
    var ref: DWORD_PTR = 0
    guard GetWindowSubclass(hwnd, customButtonProc, 30, &ref), ref != 0 else { return nil }
    return Unmanaged<CustomButtonInfo>.fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(ref))!)
        .takeUnretainedValue().childNatural
}

/// Record a new natural size of a button's label (its state changed).
/// False if `hwnd` isn't a button with a view as its label.
func win32SetCustomLabelButtonChildNatural(_ hwnd: HWND, _ natural: Win32NaturalPair) -> Bool {
    var ref: DWORD_PTR = 0
    guard GetWindowSubclass(hwnd, customButtonProc, 30, &ref), ref != 0 else { return false }
    Unmanaged<CustomButtonInfo>.fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(ref))!)
        .takeUnretainedValue().childNatural = natural
    return true
}

/// A button with a view as its label: as narrow as its label can be. Nil
/// if `hwnd` isn't one.
func win32CustomLabelButtonMinWidth(_ hwnd: HWND) -> Int32? {
    var ref: DWORD_PTR = 0
    guard GetWindowSubclass(hwnd, customButtonProc, 30, &ref), ref != 0 else { return nil }
    let info = Unmanaged<CustomButtonInfo>.fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(ref))!)
        .takeUnretainedValue()
    guard let child = info.child else { return nil }
    return win32MinWidth(child, natural: info.childNatural)
}

/// Whether `hwnd` is a borderless button with a view as its label.
func win32IsBorderlessLabelButton(_ hwnd: HWND) -> Bool {
    var ref: DWORD_PTR = 0
    guard GetWindowSubclass(hwnd, customButtonProc, 30, &ref), ref != 0 else { return false }
    return Unmanaged<CustomButtonInfo>.fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(ref))!)
        .takeUnretainedValue().borderless
}

/// Whether `hwnd` is a borderless button whose label is dimmed: it has no
/// color set outside it.
func win32IsDimmedLabelButton(_ hwnd: HWND) -> Bool {
    var ref: DWORD_PTR = 0
    guard GetWindowSubclass(hwnd, customButtonProc, 30, &ref), ref != 0 else { return false }
    return Unmanaged<CustomButtonInfo>.fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(ref))!)
        .takeUnretainedValue().dimmed
}

private let customButtonClassName: UnsafePointer<WCHAR> = {
    "SwiftUICustomButton".withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}()

private var customButtonClassRegistered = false

private func registerCustomButtonClassIfNeeded(hInstance: HINSTANCE) {
    guard !customButtonClassRegistered else { return }
    customButtonClassRegistered = true

    var wc = WNDCLASSEXW()
    wc.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
    wc.style = UINT(CS_HREDRAW | CS_VREDRAW)
    wc.lpfnWndProc = DefWindowProcW
    wc.hInstance = hInstance
    wc.hCursor = LoadCursorW(nil, win32_IDC_ARROW())
    wc.hbrBackground = GetSysColorBrush(COLOR_WINDOW)
    wc.lpszClassName = customButtonClassName
    RegisterClassExW(&wc)
}

/// Subclass proc for custom-label buttons.
/// Handles mouse clicks, keyboard activation (Space/Enter), focus cues,
/// and tab navigation to match native BUTTON behavior.
private let customButtonProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    guard dwRefData != 0 else { return DefSubclassProc(hwnd, uMsg, wParam, lParam) }

    let info = Unmanaged<CustomButtonInfo>.fromOpaque(
        UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
    ).takeUnretainedValue()

    switch uMsg {
    // --- Enabled/disabled state change ---
    case UINT(WM_ENABLE):
        if wParam == 0 {
            info.pressed = false
            if GetCapture() == hwnd { ReleaseCapture() }
        }
        invalidateInheritedBackgrounds()  // children's backdrop changed
        InvalidateRect(hwnd, nil, true)
        // What is behind a bare button, and a borderless label's dimmed
        // color, depend on it.
        if info.bare { RedrawWindow(hwnd, nil, nil, UINT(RDW_INVALIDATE | RDW_ERASE | RDW_ALLCHILDREN)) }
        return 0

    // --- Mouse activation ---
    case UINT(WM_LBUTTONDOWN):
        guard IsWindowEnabled(hwnd) else { return 0 }
        SetCapture(hwnd)
        SetFocus(hwnd)
        info.pressed = true
        invalidateInheritedBackgrounds()  // children's backdrop changed
        InvalidateRect(hwnd, nil, true)
        return 0

    case UINT(WM_LBUTTONUP):
        let wasPressed = info.pressed
        info.pressed = false
        ReleaseCapture()
        invalidateInheritedBackgrounds()  // children's backdrop changed
        InvalidateRect(hwnd, nil, true)
        if wasPressed && IsWindowEnabled(hwnd) {
            var rect = RECT()
            GetClientRect(hwnd, &rect)
            let x = Int32(win32_GET_X_LPARAM(lParam))
            let y = Int32(win32_GET_Y_LPARAM(lParam))
            if x >= 0 && x < rect.right && y >= 0 && y < rect.bottom {
                info.action()
            }
        }
        return 0

    // Another window took the press, such as a drag around the button:
    // no click.
    case UINT(WM_CAPTURECHANGED):
        if info.pressed, HWND(bitPattern: Int(lParam)) != hwnd {
            info.pressed = false
            invalidateInheritedBackgrounds()
            InvalidateRect(hwnd, nil, true)
        }
        return 0

    // --- Keyboard activation (Space / Enter) ---
    case UINT(WM_KEYDOWN):
        if wParam == WPARAM(VK_SPACE) || wParam == WPARAM(VK_RETURN) {
            guard IsWindowEnabled(hwnd) else { return 0 }
            info.pressed = true
            invalidateInheritedBackgrounds()  // children's backdrop changed
            InvalidateRect(hwnd, nil, true)
            return 0
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    case UINT(WM_KEYUP):
        if wParam == WPARAM(VK_SPACE) || wParam == WPARAM(VK_RETURN) {
            if info.pressed {
                info.pressed = false
                invalidateInheritedBackgrounds()  // children's backdrop changed
                InvalidateRect(hwnd, nil, true)
                if IsWindowEnabled(hwnd) {
                    info.action()
                }
            }
            return 0
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    // --- Tab-stop and dialog code ---
    case UINT(WM_GETDLGCODE):
        // Tell the dialog manager we want Tab stops and arrow keys
        return LRESULT(DLGC_BUTTON | DLGC_WANTALLKEYS)

    // --- Focus cues ---
    case UINT(WM_SETFOCUS), UINT(WM_KILLFOCUS):
        InvalidateRect(hwnd, nil, true)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    // --- Paint: draw button frame + focus rectangle ---
    case UINT(WM_PAINT):
        var ps = PAINTSTRUCT()
        let hdc = BeginPaint(hwnd, &ps)

        var rect = RECT()
        GetClientRect(hwnd, &rect)

        if GetFocus() == hwnd {
            var focusRect = rect
            focusRect.left += 2; focusRect.top += 2
            focusRect.right -= 2; focusRect.bottom -= 2
            DrawFocusRect(hdc, &focusRect)
        }

        EndPaint(hwnd, &ps)
        return 0

    case UINT(WM_ERASEBKGND) where info.bare:
        // No background: what is behind it.
        return eraseWithInheritedBackground(hwnd: hwnd!, wParam: wParam)

    case UINT(WM_CTLCOLORSTATIC) where info.bare, UINT(WM_CTLCOLORBTN) where info.bare:
        // The background behind it, and an outer .foregroundColor; a
        // label's own color is set after this, by the container below.
        var brush = LRESULT(Int(bitPattern: GetSysColorBrush(COLOR_WINDOW)))
        if let parent = GetParent(hwnd!) {
            brush = SendMessageW(parent, uMsg, wParam, lParam)
        }
        let ctlDC = HDC(bitPattern: Int(bitPattern: UInt(wParam)))
        SetBkMode(ctlDC, TRANSPARENT)
        if info.dimmed {
            let background = info.backgroundCache.color(for: hwnd!)
            SetTextColor(ctlDC, win32Blend(GetTextColor(ctlDC),
                                           strength: win32BorderlessStrength(enabled: IsWindowEnabled(hwnd!)),
                                           over: background))
        }
        return brush

    case UINT(WM_ERASEBKGND):
        // Paint button-face background so child text with .foregroundColor(.white)
        // is visible (white text on white background is invisible otherwise)
        let eraseDC = HDC(bitPattern: Int(bitPattern: UInt(wParam)))
        var eraseRect = RECT()
        GetClientRect(hwnd, &eraseRect)
        FillRect(eraseDC, &eraseRect, GetSysColorBrush(info.pressed ? COLOR_BTNSHADOW : COLOR_BTNFACE))
        return 1

    // --- Layout ---
    case UINT(WM_SIZE):
        if let child = info.child {
            var containerRect = RECT()
            GetClientRect(hwnd, &containerRect)
            // The label gets the width the button has, up to its own: its
            // texts wrap, or are cut short with "…" (#626).
            let containerW = containerRect.right - containerRect.left
            let containerH = containerRect.bottom - containerRect.top
            // A label that stretches fills the button along that axis.
            let cw = shouldExpandWidth(child) ? max(0, containerW) : min(info.childNatural.width, max(0, containerW))
            let ch = shouldExpandHeight(child) ? max(0, containerH)
                : win32HeightForWidth(child, cw, natural: info.childNatural)
            let x = (containerW - cw) / 2
            let y = (containerH - ch) / 2
            SetWindowPos(child, nil, x, y, cw, ch, UINT(SWP_NOZORDER))
        }
        return 0

    case UINT(WM_CTLCOLORSTATIC), UINT(WM_CTLCOLORBTN):
        // Provide button-face background for child STATIC controls; forward
        // first so an outer .foregroundColor() still sets the text color.
        if let parent = GetParent(hwnd!) {
            _ = SendMessageW(parent, uMsg, wParam, lParam)
        }
        let ctlDC = HDC(bitPattern: Int(bitPattern: UInt(wParam)))
        SetBkMode(ctlDC, TRANSPARENT)
        return LRESULT(Int(bitPattern: GetSysColorBrush(info.pressed ? COLOR_BTNSHADOW : COLOR_BTNFACE)))

    case UINT(WM_NCDESTROY):
        Unmanaged<CustomButtonInfo>.fromOpaque(
            UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
        ).release()
        RemoveWindowSubclass(hwnd, customButtonProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

/// Button cleanup subclass proc — removes command handler on WM_NCDESTROY.
private let buttonCleanupProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    if uMsg == UINT(WM_NCDESTROY) {
        let controlID = WORD(dwRefData)
        unregisterCommandHandler(controlID: controlID)
        RemoveWindowSubclass(hwnd, buttonCleanupProc, uIdSubclass)
    }
    return DefSubclassProc(hwnd, uMsg, wParam, lParam)
}

// MARK: - Global command dispatch

private var commandHandlers: [WORD: () -> Void] = [:]
private var controlIDCounter: WORD = 100
private let commandLock = NSLock()

func nextControlID() -> WORD {
    commandLock.lock()
    defer { commandLock.unlock() }
    controlIDCounter &+= 1
    if controlIDCounter == 0 { controlIDCounter = 100 }
    return controlIDCounter
}

func registerCommandHandler(controlID: WORD, action: @escaping () -> Void) {
    commandLock.lock()
    commandHandlers[controlID] = action
    commandLock.unlock()
}

public func unregisterCommandHandler(controlID: WORD) {
    commandLock.lock()
    commandHandlers.removeValue(forKey: controlID)
    commandLock.unlock()
}

public func dispatchCommand(wParam: WPARAM) -> Bool {
    let controlID = win32_LOWORD(DWORD_PTR(wParam))
    let notifyCode = win32_HIWORD(DWORD_PTR(wParam))
    commandLock.lock()
    let handler = (notifyCode == 0 || notifyCode == 1) ? commandHandlers[controlID] : nil
    commandLock.unlock()
    if let handler = handler {
        handler()
        return true
    }
    return false
}

// MARK: - Container Win32 extensions

extension VStack: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        // Spacing is in logical points; convert once.
        let spacing = px(Double(resolveStackSpacing(spacing)), for: context.parent)
        registerStackClassIfNeeded(hInstance: context.hInstance)

        let container = CreateWindowExW(
            0,
            stackContainerClassName,
            nil,
            DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
            0, 0, 0, 0,
            context.parent,
            nil,
            context.hInstance,
            nil
        )!
        markHostedNodeKind(container, .vStack)

        let childContext = RenderContext(parent: container, hInstance: context.hInstance)
        let childHwnds = win32InStack(horizontal: false) { winRenderChildren(content, in: childContext) }

        var flexibleIndices = Set<Int>()
        for (i, child) in childHwnds.enumerated() {
            if isSpacerHwnd(child) {
                flexibleIndices.insert(i)
            }
        }

        // Map SwiftOpenUI HorizontalAlignment to cross-axis int
        let crossAlign: Int
        switch alignment {
        case .leading:  crossAlign = 0
        case .center:   crossAlign = 1
        case .trailing: crossAlign = 2
        }

        let info = StackLayoutInfo(
            direction: .vertical,
            spacing: Int32(spacing),
            children: childHwnds,
            flexibleIndices: flexibleIndices,
            crossAlignment: crossAlign
        )
        info.usesDefaultSpacing = self.spacing < 0
        let infoPtr = Unmanaged.passRetained(info).toOpaque()
        win32_SetWindowLongPtrW(container, GWLP_USERDATA, LONG_PTR(Int(bitPattern: infoPtr)))
        SetWindowSubclass(container, stackLayoutProc, 1, DWORD_PTR(UInt(bitPattern: infoPtr)))
        if !flexibleIndices.isEmpty {
            markExpandHeight(container)
        }

        // Use shared layout only when no children need flex expansion
        // (matches GTK4 eligibility: no Spacers AND no expanding widgets)
        let hasExpandingChild = childHwnds.contains { shouldExpandWidth($0) || shouldExpandHeight($0) }

        // Propagate expansion from children: if any child wants to expand
        // in either axis, the VStack container should too.
        if childHwnds.contains(where: { shouldExpandHeight($0) }) {
            markExpandHeight(container)
        }
        if childHwnds.contains(where: { shouldExpandWidth($0) }) {
            markExpandWidth(container)
        }

        if flexibleIndices.isEmpty && !hasExpandingChild {
            let childSizes = info.naturalSizes.map { ViewSize(width: Double($0.width), height: Double($0.height)) }
            let gaps = stackGaps(info, isSpacer: childHwnds.map { _ in false }).map(Double.init)
            let result = computeVStackLayout(childSizes: childSizes, gaps: gaps, alignment: alignment)
            SetWindowPos(container, nil, 0, 0,
                         Int32(result.containerSize.width), Int32(result.containerSize.height),
                         UINT(SWP_NOZORDER | SWP_NOMOVE))
            for (i, child) in childHwnds.enumerated() {
                let p = result.childPlacements[i]
                SetWindowPos(child, nil, Int32(p.origin.x), Int32(p.origin.y),
                             Int32(p.size.width), Int32(p.size.height), UINT(SWP_NOZORDER))
            }
        } else {
            // Has Spacers or expanding children — native Win32 layout
            let naturalSize = computeNaturalSize(info: info)
            SetWindowPos(container, nil, 0, 0, naturalSize.width, naturalSize.height,
                         UINT(SWP_NOZORDER | SWP_NOMOVE))
            performVerticalLayout(container: container, info: info)
        }

        return container
    }
}

extension HStack: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        // Spacing is in logical points; convert once.
        let spacing = px(Double(resolveStackSpacing(spacing)), for: context.parent)
        registerStackClassIfNeeded(hInstance: context.hInstance)

        let container = CreateWindowExW(
            0,
            stackContainerClassName,
            nil,
            DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
            0, 0, 0, 0,
            context.parent,
            nil,
            context.hInstance,
            nil
        )!
        markHostedNodeKind(container, .hStack)

        let childContext = RenderContext(parent: container, hInstance: context.hInstance)
        let childHwnds = win32InStack(horizontal: true) { winRenderChildren(content, in: childContext) }

        var flexibleIndices = Set<Int>()
        for (i, child) in childHwnds.enumerated() {
            if isSpacerHwnd(child) {
                flexibleIndices.insert(i)
            }
            // Flip Divider orientation: in HStack, dividers are vertical
            if isDividerHwnd(child) {
                SetWindowPos(child, nil, 0, 0, 2, 100, UINT(SWP_NOZORDER | SWP_NOMOVE))
                RemovePropW(child, expandWidthPropName)
                markExpandHeight(child)
            }
        }

        // Map SwiftOpenUI VerticalAlignment to cross-axis int
        let crossAlign: Int
        switch alignment {
        case .top:    crossAlign = 0
        case .center: crossAlign = 1
        case .bottom: crossAlign = 2
        }

        let info = StackLayoutInfo(
            direction: .horizontal,
            spacing: Int32(spacing),
            children: childHwnds,
            flexibleIndices: flexibleIndices,
            crossAlignment: crossAlign
        )
        let infoPtr = Unmanaged.passRetained(info).toOpaque()
        win32_SetWindowLongPtrW(container, GWLP_USERDATA, LONG_PTR(Int(bitPattern: infoPtr)))
        SetWindowSubclass(container, stackLayoutProc, 1, DWORD_PTR(UInt(bitPattern: infoPtr)))
        if !flexibleIndices.isEmpty {
            markExpandWidth(container)
        }

        // Propagate expansion from children: if any child wants to expand
        // in either axis, the HStack container should too.
        if childHwnds.contains(where: { shouldExpandWidth($0) }) {
            markExpandWidth(container)
        }
        if childHwnds.contains(where: { shouldExpandHeight($0) }) {
            markExpandHeight(container)
        }

        // Use shared layout only when no children need flex expansion
        let hasExpandingChild = childHwnds.contains { shouldExpandWidth($0) || shouldExpandHeight($0) }
        if flexibleIndices.isEmpty && !hasExpandingChild {
            let childSizes = info.naturalSizes.map { ViewSize(width: Double($0.width), height: Double($0.height)) }
            let result = computeHStackLayout(childSizes: childSizes, spacing: Double(spacing), alignment: alignment)
            SetWindowPos(container, nil, 0, 0,
                         Int32(result.containerSize.width), Int32(result.containerSize.height),
                         UINT(SWP_NOZORDER | SWP_NOMOVE))
            for (i, child) in childHwnds.enumerated() {
                let p = result.childPlacements[i]
                SetWindowPos(child, nil, Int32(p.origin.x), Int32(p.origin.y),
                             Int32(p.size.width), Int32(p.size.height), UINT(SWP_NOZORDER))
            }
        } else {
            // Has Spacers or expanding children — native Win32 layout
            let naturalSize = computeNaturalSize(info: info)
            SetWindowPos(container, nil, 0, 0, naturalSize.width, naturalSize.height,
                         UINT(SWP_NOZORDER | SWP_NOMOVE))
            performHorizontalLayout(container: container, info: info)
        }

        return container
    }
}

extension ZStack: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        registerStackClassIfNeeded(hInstance: context.hInstance)

        let container = CreateWindowExW(
            0,
            stackContainerClassName,
            nil,
            DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN | WS_CLIPSIBLINGS),
            0, 0, 0, 0,
            context.parent,
            nil,
            context.hInstance,
            nil
        )!
        markHostedNodeKind(container, .zStack)

        let childContext = RenderContext(parent: container, hInstance: context.hInstance)
        let childHwnds = winRenderChildren(content, in: childContext)

        // Propagate expansion from children
        if childHwnds.contains(where: { shouldExpandWidth($0) }) {
            markExpandWidth(container)
        }
        if childHwnds.contains(where: { shouldExpandHeight($0) }) {
            markExpandHeight(container)
        }

        let info = ZStackLayoutInfo(
            alignment: alignment,
            children: childHwnds
        )
        let infoPtr = Unmanaged.passRetained(info).toOpaque()
        SetWindowSubclass(container, zStackLayoutProc, 1, DWORD_PTR(UInt(bitPattern: infoPtr)))
        // The view drawn on top gets the pointer.
        win32MarkOverlappingChildren(container)

        // Use shared layout only when no children need expansion
        let hasExpandingChild = childHwnds.contains { shouldExpandWidth($0) || shouldExpandHeight($0) }
        if !hasExpandingChild {
            let childSizes = childHwnds.map { child -> ViewSize in
                var r = RECT()
                GetWindowRect(child, &r)
                return ViewSize(width: Double(r.right - r.left), height: Double(r.bottom - r.top))
            }
            let result = computeZStackLayout(childSizes: childSizes, alignment: alignment)
            SetWindowPos(container, nil, 0, 0,
                         Int32(result.containerSize.width), Int32(result.containerSize.height),
                         UINT(SWP_NOZORDER | SWP_NOMOVE))
            for (i, child) in childHwnds.enumerated() {
                let p = result.childPlacements[i]
                SetWindowPos(child, nil, Int32(p.origin.x), Int32(p.origin.y),
                             Int32(p.size.width), Int32(p.size.height), UINT(SWP_NOZORDER))
            }
        } else {
            // Has expanding children — fall back to native ZStack layout
            let naturalSize = computeZStackNaturalSize(info: info)
            SetWindowPos(container, nil, 0, 0, naturalSize.width, naturalSize.height,
                         UINT(SWP_NOZORDER | SWP_NOMOVE))
            performZStackLayout(container: container, info: info)
        }

        return container
    }
}

extension Group: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        registerStackClassIfNeeded(hInstance: context.hInstance)

        let container = CreateWindowExW(
            0, stackContainerClassName, nil,
            DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
            0, 0, 0, 0,
            context.parent, nil, context.hInstance, nil
        )!

        let childContext = RenderContext(parent: container, hInstance: context.hInstance)
        let childHwnds = winRenderChildren(content, in: childContext)

        let info = StackLayoutInfo(direction: .vertical, spacing: 0, children: childHwnds, flexibleIndices: [])
        let infoPtr = Unmanaged.passRetained(info).toOpaque()
        SetWindowSubclass(container, stackLayoutProc, 1, DWORD_PTR(UInt(bitPattern: infoPtr)))

        let naturalSize = computeNaturalSize(info: info)
        SetWindowPos(container, nil, 0, 0, naturalSize.width, naturalSize.height,
                     UINT(SWP_NOZORDER | SWP_NOMOVE))

        return container
    }
}

extension ForEach: WinRendersChildrenUntracked, WinRenderable, WinMultiChildRenderable {
    public func winRenderChildren(in context: RenderContext) -> [HWND] {
        data.compactMap { item in
            let element = AnyHashable(item[keyPath: id])
            let hwnd = withViewPathComponent(.element(element)) {
                winRenderView(win32TrackOwnReads { content(item) }, in: context)
            }
            // A scroll target by its element's id.
            if let hwnd { win32MarkScrollTarget(hwnd, id: element) }
            return hwnd
        }
    }

    public func winCreateWidget(in context: RenderContext) -> HWND? {
        registerStackClassIfNeeded(hInstance: context.hInstance)

        let container = CreateWindowExW(
            0, stackContainerClassName, nil,
            DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
            0, 0, 0, 0,
            context.parent, nil, context.hInstance, nil
        )!

        let childContext = RenderContext(parent: container, hInstance: context.hInstance)
        let childHwnds = winRenderChildren(in: childContext)

        let info = StackLayoutInfo(direction: .vertical, spacing: 0, children: childHwnds, flexibleIndices: [])
        let infoPtr = Unmanaged.passRetained(info).toOpaque()
        SetWindowSubclass(container, stackLayoutProc, 1, DWORD_PTR(UInt(bitPattern: infoPtr)))

        let naturalSize = computeNaturalSize(info: info)
        SetWindowPos(container, nil, 0, 0, naturalSize.width, naturalSize.height,
                     UINT(SWP_NOZORDER | SWP_NOMOVE))

        performVerticalLayout(container: container, info: info)

        return container
    }
}

extension AnyView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        winRenderAnyView(wrapped, in: context)
    }
}

/// Described as the wrapped view, which is rendered with no HWND of its own:
/// a different wrapped type gives a different structure (#78).
extension AnyView: WinDescribable {
    public func winDescribeNode() -> Win32DescriptorNode {
        winDescribeAnyView(wrapped)
    }
}

extension _ConditionalView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        switch self {
        case .trueContent(let view):
            return withViewPathComponent(.branch(0)) { winRenderView(view, in: context) }
        case .falseContent(let view):
            return withViewPathComponent(.branch(1)) { winRenderView(view, in: context) }
        }
    }
}

extension Optional: WinRendersChildrenUntracked, WinRenderable where Wrapped: View {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        switch self {
        case .some(let view):
            return withViewPathComponent(.branch(0)) { winRenderView(view, in: context) }
        case .none: return nil
        }
    }
}

// MARK: - Modifier Win32 extensions

extension PaddedView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        registerStackClassIfNeeded(hInstance: context.hInstance)

        let container = CreateWindowExW(
            0, stackContainerClassName, nil,
            DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
            0, 0, 0, 0,
            context.parent, nil, context.hInstance, nil
        )!
        markHostedNodeKind(container, .padding)

        let childContext = RenderContext(parent: container, hInstance: context.hInstance)
        guard let child = winRenderView(content, in: childContext) else { return container }

        // Insets are logical points; convert to pixels once.
        let padInfo = PaddingLayoutInfo(
            child: child,
            top: px(Double(top), for: context.parent), bottom: px(Double(bottom), for: context.parent),
            leading: px(Double(leading), for: context.parent), trailing: px(Double(trailing), for: context.parent)
        )
        let infoPtr = Unmanaged.passRetained(padInfo).toOpaque()
        SetWindowSubclass(container, paddingLayoutProc, 2, DWORD_PTR(UInt(bitPattern: infoPtr)))

        // Natural size = child size + padding
        var childRect = RECT()
        GetWindowRect(child, &childRect)
        let childW = childRect.right - childRect.left
        let childH = childRect.bottom - childRect.top
        let totalW = childW + padInfo.leading + padInfo.trailing
        let totalH = childH + padInfo.top + padInfo.bottom
        SetWindowPos(container, nil, 0, 0, totalW, totalH, UINT(SWP_NOZORDER | SWP_NOMOVE))

        // Propagate expand flags from child
        propagateExpandFlags(from: child, to: container)

        // Initial layout
        performPaddingLayout(container: container, info: padInfo)

        return container
    }
}

extension SafeAreaPaddingView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        // Batch A: lower to padding with synthetic default of 16 when length is nil.
        // Negative lengths are clamped to 0 (cross-platform Batch A rule).
        // No native/measured safe-area insets in this batch.
        let amount = max(0, px(Double(length ?? 16), for: context.parent))
        let padTop     = edges.contains(.top)      ? amount : 0
        let padBottom  = edges.contains(.bottom)   ? amount : 0
        let padLeading = edges.contains(.leading)  ? amount : 0
        let padTrailing = edges.contains(.trailing) ? amount : 0

        // Reuse existing padding container plumbing
        registerStackClassIfNeeded(hInstance: context.hInstance)

        let container = CreateWindowExW(
            0, stackContainerClassName, nil,
            DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
            0, 0, 0, 0,
            context.parent, nil, context.hInstance, nil
        )!
        markHostedNodeKind(container, .padding)

        let childContext = RenderContext(parent: container, hInstance: context.hInstance)
        guard let child = winRenderView(content, in: childContext) else { return container }

        let padInfo = PaddingLayoutInfo(
            child: child,
            top: padTop, bottom: padBottom,
            leading: padLeading, trailing: padTrailing
        )
        let infoPtr = Unmanaged.passRetained(padInfo).toOpaque()
        SetWindowSubclass(container, paddingLayoutProc, 2, DWORD_PTR(UInt(bitPattern: infoPtr)))

        var childRect = RECT()
        GetWindowRect(child, &childRect)
        let childW = childRect.right - childRect.left
        let childH = childRect.bottom - childRect.top
        let totalW = childW + padLeading + padTrailing
        let totalH = childH + padTop + padBottom
        SetWindowPos(container, nil, 0, 0, totalW, totalH, UINT(SWP_NOZORDER | SWP_NOMOVE))

        propagateExpandFlags(from: child, to: container)

        performPaddingLayout(container: container, info: padInfo)

        return container
    }
}

class PaddingLayoutInfo {
    let child: HWND
    let top: Int32, bottom: Int32, leading: Int32, trailing: Int32
    /// The child's natural size, captured at creation time and updated by
    /// `winPropagateNaturalSize`.
    var childNaturalSize: WinSize

    init(child: HWND, top: Int32, bottom: Int32, leading: Int32, trailing: Int32) {
        self.child = child
        self.top = top; self.bottom = bottom
        self.leading = leading; self.trailing = trailing
        self.childNaturalSize = windowSize(of: child)
    }
}

func performPaddingLayout(container: HWND, info: PaddingLayoutInfo) {
    var rect = RECT()
    GetClientRect(container, &rect)
    let containerW = rect.right - rect.left
    let containerH = rect.bottom - rect.top

    let childW = max(0, containerW - info.leading - info.trailing)
    let childH = max(0, containerH - info.top - info.bottom)
    SetWindowPos(info.child, nil, info.leading, info.top, childW, childH, UINT(SWP_NOZORDER))
}

let paddingLayoutProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    switch uMsg {
    case UINT(WM_SIZE):
        if win32DefersLayout(hwnd) { return 0 }
        if dwRefData != 0 {
            let info = Unmanaged<PaddingLayoutInfo>.fromOpaque(
                UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
            ).takeUnretainedValue()
            performPaddingLayout(container: hwnd!, info: info)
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

    case UINT(WM_COMMAND):
        if lParam != 0, let childHwnd = HWND(bitPattern: Int(lParam)) {
            SendMessageW(childHwnd, uMsg, wParam, lParam)
        }
        if let root = findRootWindow(from: hwnd!) as HWND? {
            return SendMessageW(root, uMsg, wParam, lParam)
        }
        return 0

    case UINT(WM_NCDESTROY):
        if dwRefData != 0 {
            Unmanaged<PaddingLayoutInfo>.fromOpaque(
                UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
            ).release()
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

extension FrameView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        registerStackClassIfNeeded(hInstance: context.hInstance)

        let container = CreateWindowExW(
            0, stackContainerClassName, nil,
            DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
            0, 0, 0, 0,
            context.parent, nil, context.hInstance, nil
        )!
        markHostedNodeKind(container, .frame)

        let childContext = RenderContext(parent: container, hInstance: context.hInstance)
        guard let child = winRenderView(content, in: childContext) else { return container }

        // Measure child natural size
        var childRect = RECT()
        GetWindowRect(child, &childRect)
        let naturalW = Double(childRect.right - childRect.left)
        let naturalH = Double(childRect.bottom - childRect.top)

        // Space-filling views (Color) expand to fill the frame
        let expandsWidth = GetPropW(child, colorExpandPropName) != nil || shouldExpandWidth(child)
        let expandsHeight = GetPropW(child, colorExpandPropName) != nil || shouldExpandHeight(child)

        // Frame constraints are logical points; the child's natural size is
        // pixels. Convert once here so everything below (layout, caps, the
        // stored info the resize clamp reads) is in pixels.
        let width = self.width.map { pxExact($0, for: context.parent) }
        let height = self.height.map { pxExact($0, for: context.parent) }
        let minWidth = self.minWidth.map { pxExact($0, for: context.parent) }
        let minHeight = self.minHeight.map { pxExact($0, for: context.parent) }
        let maxWidth = self.maxWidth.map { pxExact($0, for: context.parent) }
        let maxHeight = self.maxHeight.map { pxExact($0, for: context.parent) }

        // Use shared layout computation for initial sizing
        let result = computeFrameLayout(
            childNaturalSize: ViewSize(width: naturalW, height: naturalH),
            width: width, height: height,
            minWidth: minWidth, minHeight: minHeight,
            maxWidth: maxWidth, maxHeight: maxHeight,
            alignment: alignment,
            expandsToFillWidth: expandsWidth,
            expandsToFillHeight: expandsHeight
        )

        // Use ceil so sub-pixel frame dimensions (e.g. frame(height: 0.5)
        // for thin dividers) round up to at least 1 pixel instead of
        // truncating to 0 and becoming invisible.
        let w = Int32(ceil(result.containerSize.width))
        let h = Int32(ceil(result.containerSize.height))
        SetWindowPos(container, nil, 0, 0, w, h, UINT(SWP_NOZORDER | SWP_NOMOVE))

        // Propagate expand flags to the FrameView container.
        // When maxWidth/maxHeight is .infinity, the frame itself should expand
        // to fill available space — the child stays at natural size but the
        // container grows. Also propagate when the child already expands and
        // the frame doesn't cap that axis. A `minWidth`/`minHeight` sets only a
        // floor and must NOT cancel the child's expansion (e.g. the common root
        // `.frame(maxWidth: .infinity).frame(minWidth: 600)` — the outer min
        // frame must still report as expanding, or the window won't fill). Only
        // a fixed `width`/`height` or a finite `maxWidth`/`maxHeight` caps it.
        if maxWidth == .infinity || (expandsWidth && width == nil && maxWidth == nil) {
            markExpandWidth(container)
        }
        if maxHeight == .infinity || (expandsHeight && height == nil && maxHeight == nil) {
            markExpandHeight(container)
        }
        // A finite max above the frame's own size makes it a bounded
        // expander: SwiftUI gives it the offered space, up to the max. A max
        // too large for a pixel cap (e.g. .greatestFiniteMagnitude, a common
        // "fill" idiom) is treated like .infinity rather than trapping.
        if width == nil, let maxWidth, maxWidth > Double(w) {
            markExpandWidth(container)
            if let cap = pixelCap(maxWidth) { setExpandMaxWidth(container, cap) }
        }
        if height == nil, let maxHeight, maxHeight > Double(h) {
            markExpandHeight(container)
            if let cap = pixelCap(maxHeight) { setExpandMaxHeight(container, cap) }
        }
        // An expanding frame keeps its own min in a stack (#138).
        if shouldExpandWidth(container), let minWidth, let floor = pixelCap(minWidth) {
            setExpandMinWidth(container, floor)
        }
        if shouldExpandHeight(container), let minHeight, let floor = pixelCap(minHeight) {
            setExpandMinHeight(container, floor)
        }
        inheritLayoutPriority(from: child, to: container)

        // Store info for resize-time recomputation via shared layout
        // (includes original constraints so resize reapplies min/max clamping)
        let frameInfo = FrameLayoutInfo(
            child: child,
            alignment: alignment,
            childNaturalSize: ViewSize(width: naturalW, height: naturalH),
            expandsToFillWidth: expandsWidth,
            expandsToFillHeight: expandsHeight,
            frameWidth: width, frameHeight: height,
            frameMinWidth: minWidth, frameMinHeight: minHeight,
            frameMaxWidth: maxWidth, frameMaxHeight: maxHeight
        )
        let infoPtr = Unmanaged.passRetained(frameInfo).toOpaque()
        SetWindowSubclass(container, frameLayoutProc, 3, DWORD_PTR(UInt(bitPattern: infoPtr)))

        // Initial placement
        let p = result.childPlacement
        SetWindowPos(child, nil, Int32(p.origin.x), Int32(p.origin.y),
                     Int32(p.size.width), Int32(p.size.height), UINT(SWP_NOZORDER))

        return container
    }
}

class FrameLayoutInfo {
    let child: HWND
    let alignment: Alignment
    var childNaturalSize: ViewSize
    let expandsToFillWidth: Bool
    let expandsToFillHeight: Bool
    // Original constraints for resize-time recomputation
    let frameWidth: Double?
    let frameHeight: Double?
    let frameMinWidth: Double?
    let frameMinHeight: Double?
    let frameMaxWidth: Double?
    let frameMaxHeight: Double?

    init(child: HWND, alignment: Alignment, childNaturalSize: ViewSize,
         expandsToFillWidth: Bool, expandsToFillHeight: Bool,
         frameWidth: Double? = nil, frameHeight: Double? = nil,
         frameMinWidth: Double? = nil, frameMinHeight: Double? = nil,
         frameMaxWidth: Double? = nil, frameMaxHeight: Double? = nil) {
        self.child = child
        self.alignment = alignment
        self.childNaturalSize = childNaturalSize
        self.expandsToFillWidth = expandsToFillWidth
        self.expandsToFillHeight = expandsToFillHeight
        self.frameWidth = frameWidth
        self.frameHeight = frameHeight
        self.frameMinWidth = frameMinWidth
        self.frameMinHeight = frameMinHeight
        self.frameMaxWidth = frameMaxWidth
        self.frameMaxHeight = frameMaxHeight
    }
}

/// Recompute frame child placement on resize using shared layout.
/// On resize, the parent has already decided the container's actual size.
/// We place the child within that actual size, using the shared placement
/// math (alignment + expand flags). The original min/max constraints were
/// applied during initial sizing — they don't re-clamp on parent-driven resize.
func layoutFrameChild(in container: HWND, info: FrameLayoutInfo) {
    var rect = RECT()
    GetClientRect(container, &rect)
    let containerW = Double(rect.right - rect.left)
    let containerH = Double(rect.bottom - rect.top)

    // Place child within the actual container size.
    // Use the actual container as the frame (width/height) so placement
    // is always relative to the real HWND, not a phantom clamped size.
    // The child is as tall as it is at the width it gets: a wrapping text
    // grows (#342).
    var childNatural = info.childNaturalSize
    let naturalPair = (width: Int32(ceil(childNatural.width)), height: Int32(ceil(childNatural.height)))
    let childWidth = info.expandsToFillWidth ? Int32(containerW) : min(naturalPair.width, Int32(containerW))
    childNatural.height = Double(win32HeightForWidth(info.child, childWidth, natural: naturalPair))
    let result = computeFrameLayout(
        childNaturalSize: childNatural,
        width: containerW,
        height: containerH,
        alignment: info.alignment,
        expandsToFillWidth: info.expandsToFillWidth,
        expandsToFillHeight: info.expandsToFillHeight
    )

    let p = result.childPlacement
    SetWindowPos(info.child, nil, Int32(p.origin.x), Int32(p.origin.y),
                 Int32(p.size.width), Int32(p.size.height), UINT(SWP_NOZORDER))
}

let frameLayoutProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    switch uMsg {
    case UINT(WM_SIZE):
        if win32DefersLayout(hwnd) { return 0 }
        if dwRefData != 0 {
            let info = Unmanaged<FrameLayoutInfo>.fromOpaque(
                UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
            ).takeUnretainedValue()

            // Enforce maxWidth/maxHeight constraints. A parent layout
            // (HStack/VStack) may resize us beyond our frame constraints
            // if expand flags propagated through a wrapper (e.g.
            // BackgroundView ZStack). SwiftUI and GTK4 prevent this
            // via size proposals / gtk_widget_set_size_request; Win32
            // requires explicit clamping here.
            var rect = RECT()
            GetClientRect(hwnd!, &rect)
            var w = rect.right - rect.left
            var h = rect.bottom - rect.top
            var needsClamp = false
            if let maxW = info.frameMaxWidth, maxW != .infinity, Double(w) > ceil(maxW) {
                w = Int32(ceil(maxW)); needsClamp = true
            }
            if let maxH = info.frameMaxHeight, maxH != .infinity, Double(h) > ceil(maxH) {
                h = Int32(ceil(maxH)); needsClamp = true
            }
            if needsClamp {
                // Clamp triggers another WM_SIZE at the constrained
                // size, which will call layoutFrameChild below.
                SetWindowPos(hwnd!, nil, 0, 0, w, h, UINT(SWP_NOZORDER | SWP_NOMOVE))
                return 0
            }

            layoutFrameChild(in: hwnd!, info: info)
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

    case UINT(WM_COMMAND):
        if lParam != 0, let childHwnd = HWND(bitPattern: Int(lParam)) {
            SendMessageW(childHwnd, uMsg, wParam, lParam)
        }
        if let root = findRootWindow(from: hwnd!) as HWND? {
            return SendMessageW(root, uMsg, wParam, lParam)
        }
        return 0

    case UINT(WM_NCDESTROY):
        if dwRefData != 0 {
            Unmanaged<FrameLayoutInfo>.fromOpaque(
                UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
            ).release()
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

extension ForegroundColorView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        registerStackClassIfNeeded(hInstance: context.hInstance)

        // Wrap the child in a container that intercepts WM_CTLCOLORSTATIC
        // to set the text color. Win32 sends WM_CTLCOLORSTATIC to the parent,
        // not the control itself, so we must be the parent.
        let container = CreateWindowExW(
            0, stackContainerClassName, nil,
            DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
            0, 0, 0, 0,
            context.parent, nil, context.hInstance, nil
        )!
        markHostedNodeKind(container, .foregroundColor)

        let childContext = RenderContext(parent: container, hInstance: context.hInstance)
        // Below, the text has a color: a borderless button doesn't dim it.
        let previousEnv = getCurrentEnvironment()
        var env = previousEnv
        env.win32HasForegroundColor = true
        env.win32LabelDimmed = false
        env.win32ColorAround = color
        setCurrentEnvironment(env)
        let rendered = winRenderView(content, in: childContext)
        setCurrentEnvironment(previousEnv)
        guard let child = rendered else { return container }

        // Size container to child
        var childRect = RECT()
        GetWindowRect(child, &childRect)
        let w = childRect.right - childRect.left
        let h = childRect.bottom - childRect.top
        SetWindowPos(container, nil, 0, 0, w, h, UINT(SWP_NOZORDER | SWP_NOMOVE))

        // Propagate expand flags from child
        propagateExpandFlags(from: child, to: container)

        let r = UInt8(color.red * 255)
        let g = UInt8(color.green * 255)
        let b = UInt8(color.blue * 255)
        let colorRef = win32_RGB(r, g, b)

        let fgInfo = ForegroundColorInfo(child: child, colorRef: colorRef)
        fgInfo.color = (Float(color.red), Float(color.green), Float(color.blue), Float(color.alpha))
        let infoPtr = Unmanaged.passRetained(fgInfo).toOpaque()
        configureForegroundColorChild(child)
        configureFlatButtonForegroundColor(child, r: color.red, g: color.green, b: color.blue)
        SetWindowSubclass(container, foregroundColorProc, 10, DWORD_PTR(UInt(bitPattern: infoPtr)))

        // Initial layout
        SetWindowPos(child, nil, 0, 0, w, h, UINT(SWP_NOZORDER))

        return container
    }
}

class ForegroundColorInfo {
    let child: HWND
    let colorRef: COLORREF
    /// The color as set (r, g, b, opacity): for shapes, which have alpha.
    var color: (Float, Float, Float, Float) = (0, 0, 0, 1)

    init(child: HWND, colorRef: COLORREF) {
        self.child = child
        self.colorRef = colorRef
    }
}

private func getWindowClassName(_ hwnd: HWND) -> String {
    let buffer = UnsafeMutablePointer<WCHAR>.allocate(capacity: 64)
    defer { buffer.deallocate() }
    let length = GetClassNameW(hwnd, buffer, 64)
    guard length > 0 else { return "" }
    return String(decodingCString: buffer, as: UTF16.self)
}

/// The color a `.foregroundColor` container sets, nil if `hwnd` isn't one.
func win32ForegroundColor(of hwnd: HWND) -> (Float, Float, Float, Float)? {
    // The content of a sheet or popover: the color around its presenter.
    if let presented = win32PresentedColor(of: hwnd) { return presented }
    var ref: DWORD_PTR = 0
    guard GetWindowSubclass(hwnd, foregroundColorProc, 10, &ref), ref != 0 else { return nil }
    return Unmanaged<ForegroundColorInfo>.fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(ref))!)
        .takeUnretainedValue().color
}

/// Set foreground text color on D2D flat buttons (recursively).
func configureFlatButtonForegroundColor(_ hwnd: HWND, r: Double, g: Double, b: Double) {
    // Check this HWND for a FlatButtonState subclass
    var refData: DWORD_PTR = 0
    if GetWindowSubclass(hwnd, flatButtonProc, 48, &refData), refData != 0 {
        let state = Unmanaged<FlatButtonState>.fromOpaque(
            UnsafeMutableRawPointer(bitPattern: UInt(refData))!
        ).takeUnretainedValue()
        state.textColorR = Float(r)
        state.textColorG = Float(g)
        state.textColorB = Float(b)
        InvalidateRect(hwnd, nil, false)
    }
    // Recurse into children
    var child = GetWindow(hwnd, UINT(GW_CHILD))
    while let c = child {
        configureFlatButtonForegroundColor(c, r: r, g: g, b: b)
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
}

func configureForegroundColorChild(_ child: HWND) {
    guard getWindowClassName(child) == "Button" else { return }

    let style = win32_GetWindowLongPtrW(child, GWL_STYLE)
    let ownerDrawStyle = style | LONG_PTR(BS_OWNERDRAW)
    if ownerDrawStyle != style {
        win32_SetWindowLongPtrW(child, GWL_STYLE, ownerDrawStyle)
        SetWindowPos(child, nil, 0, 0, 0, 0,
                     UINT(SWP_NOZORDER | SWP_NOMOVE | SWP_NOSIZE | SWP_FRAMECHANGED))
    }
}

private func drawOwnerDrawButton(_ drawInfo: UnsafePointer<DRAWITEMSTRUCT>, colorRef: COLORREF) {
    let info = drawInfo.pointee
    let hdc = info.hDC
    var rect = info.rcItem

    let pushed = (info.itemState & UINT(ODS_SELECTED)) != 0
    let disabled = (info.itemState & UINT(ODS_DISABLED)) != 0
    let focused = (info.itemState & UINT(ODS_FOCUS)) != 0

    FillRect(hdc, &rect, GetSysColorBrush(COLOR_BTNFACE))
    DrawFrameControl(
        hdc,
        &rect,
        UINT(DFC_BUTTON),
        UINT(DFCS_BUTTONPUSH | (pushed ? DFCS_PUSHED : 0) | (disabled ? DFCS_INACTIVE : 0))
    )

    let buffer = UnsafeMutablePointer<WCHAR>.allocate(capacity: 256)
    defer { buffer.deallocate() }
    let length = GetWindowTextW(info.hwndItem, buffer, 256)
    guard length > 0 else { return }

    let oldBkMode = SetBkMode(hdc, TRANSPARENT)
    let oldTextColor = SetTextColor(hdc, disabled ? GetSysColor(COLOR_GRAYTEXT) : colorRef)
    defer {
        SetTextColor(hdc, oldTextColor)
        SetBkMode(hdc, oldBkMode)
    }

    var textRect = rect
    if pushed {
        textRect.left += 1
        textRect.top += 1
        textRect.right += 1
        textRect.bottom += 1
    }

    DrawTextW(hdc, buffer, length, &textRect, UINT(DT_CENTER | DT_VCENTER | DT_SINGLELINE))

    if focused {
        var focusRect = rect
        focusRect.left += 3
        focusRect.top += 3
        focusRect.right -= 3
        focusRect.bottom -= 3
        DrawFocusRect(hdc, &focusRect)
    }
}

/// Subclass on the wrapper container — intercepts WM_CTLCOLORSTATIC and WM_CTLCOLORBTN
/// to set text color. Both messages are sent by child controls to their parent.
let foregroundColorProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    guard dwRefData != 0 else { return DefSubclassProc(hwnd, uMsg, wParam, lParam) }

    let info = Unmanaged<ForegroundColorInfo>.fromOpaque(
        UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
    ).takeUnretainedValue()

    switch uMsg {
    case UINT(WM_SIZE):
        if win32DefersLayout(hwnd) { return 0 }
        var rect = RECT()
        GetClientRect(hwnd, &rect)
        SetWindowPos(info.child, nil, 0, 0,
                     rect.right - rect.left, rect.bottom - rect.top, UINT(SWP_NOZORDER))
        return 0

    case UINT(WM_ERASEBKGND):
        // Use inherited parent background instead of default COLOR_WINDOW,
        // which would show as a visible white line on dark backgrounds.
        return eraseWithInheritedBackground(hwnd: hwnd!, wParam: wParam)

    case UINT(WM_CTLCOLORSTATIC), UINT(WM_CTLCOLORBTN):
        // Forward first so BackgroundView ancestors provide their brush, then
        // set our color after any outer foregroundColor so the innermost wins.
        let hdc = HDC(bitPattern: Int(bitPattern: UInt(wParam)))
        var brush = LRESULT(Int(bitPattern: GetSysColorBrush(COLOR_WINDOW)))
        if let parent = GetParent(hwnd!) {
            brush = SendMessageW(parent, uMsg, wParam, lParam)
        }
        SetTextColor(hdc, info.colorRef)
        SetBkMode(hdc, TRANSPARENT)
        return brush

    case UINT(WM_DRAWITEM):
        let drawInfo = UnsafePointer<DRAWITEMSTRUCT>(bitPattern: Int(lParam))
        if let drawInfo = drawInfo, drawInfo.pointee.hwndItem == info.child {
            drawOwnerDrawButton(drawInfo, colorRef: info.colorRef)
            return 1
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    case UINT(WM_COMMAND):
        if lParam != 0, let childHwnd = HWND(bitPattern: Int(lParam)) {
            SendMessageW(childHwnd, uMsg, wParam, lParam)
        }
        if let root = findRootWindow(from: hwnd!) as HWND? {
            return SendMessageW(root, uMsg, wParam, lParam)
        }
        return 0

    case UINT(WM_NCDESTROY):
        Unmanaged<ForegroundColorInfo>.fromOpaque(
            UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
        ).release()
        RemoveWindowSubclass(hwnd, foregroundColorProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

extension BackgroundView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        // Solid-fill backgrounds — a plain Color, or a Shape filled with a color
        // (the overwhelmingly common case, e.g. `RoundedRectangle().fill(...)`) —
        // are painted directly on the container which then hands its brush to
        // descendants. This is resize-safe: unlike a separate D2D shape child
        // (which the opaque content occludes, so it never repaints and loses its
        // fill on resize), the container always repaints its own erase.
        if let color = background as? Color {
            return solidFillBackground(content: content, color: color, in: context)
        }
        if let filled = background as? FilledShape<RoundedRectangle> {
            return solidFillBackground(content: content, color: filled.color, in: context)
        }
        if let filled = background as? FilledShape<Rectangle> {
            return solidFillBackground(content: content, color: filled.color, in: context)
        }

        // Fallback for other backgrounds (gradients, images, arbitrary views):
        // compose the background behind the content, content-driven so only the
        // content's expand flags propagate (a `.background` must be sized to its
        // primary content and must not make the composite flexible; shapes carry
        // an expand flag that would otherwise leak up through the layout).
        registerStackClassIfNeeded(hInstance: context.hInstance)

        let container = CreateWindowExW(
            0, stackContainerClassName, nil,
            DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN | WS_CLIPSIBLINGS),
            0, 0, 0, 0,
            context.parent, nil, context.hInstance, nil
        )!
        markHostedNodeKind(container, .background)

        let childContext = RenderContext(parent: container, hInstance: context.hInstance)

        // Background first so it sits behind the content (Win32 places each
        // newly created child at the top of the Z-order).
        // Each child at its own path (#478).
        let bgHwnd = withViewPathComponent(.child(1)) { winRenderView(background, in: childContext) }

        guard let child = withViewPathComponent(.child(0), { winRenderView(content, in: childContext) })
        else { return container }

        var childRect = RECT()
        GetWindowRect(child, &childRect)
        let w = childRect.right - childRect.left
        let h = childRect.bottom - childRect.top
        SetWindowPos(container, nil, 0, 0, w, h, UINT(SWP_NOZORDER | SWP_NOMOVE))

        // Propagate expand flags from the CONTENT only, not the background.
        propagateExpandFlags(from: child, to: container)

        var bgNatural = ViewSize(width: 0, height: 0)
        if let bgHwnd {
            var bgRect = RECT()
            GetWindowRect(bgHwnd, &bgRect)
            bgNatural = ViewSize(width: Double(bgRect.right - bgRect.left),
                                 height: Double(bgRect.bottom - bgRect.top))
        }
        // Track each axis independently: a background that fills only one axis
        // (e.g. a horizontal rule) must not be stretched on the other.
        let bgExpandsW = bgHwnd.map { shouldExpandWidth($0) } ?? false
        let bgExpandsH = bgHwnd.map { shouldExpandHeight($0) } ?? false

        if let bgHwnd {
            placeBackgroundLayer(bgHwnd, in: (w, h), natural: bgNatural,
                                 expandsWidth: bgExpandsW, expandsHeight: bgExpandsH,
                                 alignment: alignment)
        }
        SetWindowPos(child, nil, 0, 0, w, h, UINT(SWP_NOZORDER))

        let info = BackgroundShapeInfo(content: child, background: bgHwnd,
                                       backgroundNatural: bgNatural,
                                       backgroundExpandsWidth: bgExpandsW,
                                       backgroundExpandsHeight: bgExpandsH,
                                       alignment: alignment)
        let infoPtr = Unmanaged.passRetained(info).toOpaque()
        SetWindowSubclass(container, backgroundShapeProc, 13, DWORD_PTR(UInt(bitPattern: infoPtr)))
        // The content, drawn over the background, gets the pointer.
        win32MarkOverlappingChildren(container)

        return container
    }
}

/// Paint a solid-color fill (optionally with rounded corners) behind `content`
/// by filling the container and handing its brush to descendants — the same
/// proven, resize-safe path as a plain `Color` background. The fill is square:
/// a shape's corner radius is not applied as a clip here (see the note in the
/// body), matching `.background`'s non-clipping semantics.
private func solidFillBackground<C: View>(content: C, color: Color,
                                          in context: RenderContext) -> HWND? {
    registerStackClassIfNeeded(hInstance: context.hInstance)

    let container = CreateWindowExW(
        0, stackContainerClassName, nil,
        DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
        0, 0, 0, 0,
        context.parent, nil, context.hInstance, nil
    )!
    markHostedNodeKind(container, .background)

    let childContext = RenderContext(parent: container, hInstance: context.hInstance)
    guard let child = winRenderView(content, in: childContext) else { return container }

    var childRect = RECT()
    GetWindowRect(child, &childRect)
    let w = childRect.right - childRect.left
    let h = childRect.bottom - childRect.top
    SetWindowPos(container, nil, 0, 0, w, h, UINT(SWP_NOZORDER | SWP_NOMOVE))

    propagateExpandFlags(from: child, to: container)

    // NB: a filled Shape's corner radius is intentionally NOT applied here as a
    // window region. Clipping the container would also clip the foreground
    // content's paint and hit-testing in the corners, which `.background` must
    // not do (unlike `.clipShape`). The fill is therefore square; callers that
    // want a rounded, clipped card should compose `.clipShape`.

    // Color.clear (alpha 0): no brush — inherit the parent background.
    guard color.alpha > 0 else {
        let bgInfo = BackgroundInfo(child: child, colorRef: 0, brush: nil)
        let infoPtr = Unmanaged.passRetained(bgInfo).toOpaque()
        SetWindowSubclass(container, backgroundProc, 11, DWORD_PTR(UInt(bitPattern: infoPtr)))
        SetWindowPos(child, nil, 0, 0, w, h, UINT(SWP_NOZORDER))
        return container
    }

    // GDI brushes are opaque: a translucent color is blended over what is
    // behind the container, when it's asked (the chain above is complete
    // then, and may change).
    let a = color.alpha
    let colorRef = win32_RGB(UInt8(color.red * 255), UInt8(color.green * 255), UInt8(color.blue * 255))

    let bgInfo = BackgroundInfo(child: child, colorRef: colorRef,
                                brush: a < 1 ? nil : CreateSolidBrush(colorRef),
                                translucent: a < 1 ? color : nil)
    let infoPtr = Unmanaged.passRetained(bgInfo).toOpaque()
    SetWindowSubclass(container, backgroundProc, 11, DWORD_PTR(UInt(bitPattern: infoPtr)))

    SetWindowPos(child, nil, 0, 0, w, h, UINT(SWP_NOZORDER))

    return container
}

class BackgroundInfo {
    let child: HWND
    let colorRef: COLORREF
    private let solid: HBRUSH?
    /// A color with some alpha, blended over what is behind.
    let translucent: Color?
    private var blended: (brush: HBRUSH, color: COLORREF)?
    private var behind = InheritedBackgroundCache()

    init(child: HWND, colorRef: COLORREF, brush: HBRUSH?, translucent: Color? = nil) {
        self.child = child
        self.colorRef = colorRef
        self.solid = brush
        self.translucent = translucent
    }

    /// The brush to paint with: nil for Color.clear, which shows what is
    /// behind.
    func brush(for hwnd: HWND) -> HBRUSH? {
        guard let color = translucent else { return solid }
        let under = behind.color(for: hwnd)
        let a = Float(color.alpha)
        func mix(_ c: Double, _ u: Float) -> UInt8 { UInt8(((Float(c) * a + u * (1 - a)) * 255).rounded()) }
        let ref = win32_RGB(mix(color.red, under.r), mix(color.green, under.g), mix(color.blue, under.b))
        if let blended, blended.color == ref { return blended.brush }
        if let old = blended?.brush { DeleteObject(old) }
        let brush = CreateSolidBrush(ref)!
        blended = (brush, ref)
        return brush
    }

    deinit {
        if let b = solid { DeleteObject(b) }
        if let b = blended?.brush { DeleteObject(b) }
    }
}

let backgroundProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    guard dwRefData != 0 else { return DefSubclassProc(hwnd, uMsg, wParam, lParam) }

    let info = Unmanaged<BackgroundInfo>.fromOpaque(
        UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
    ).takeUnretainedValue()

    switch uMsg {
    case UINT(WM_SIZE):
        if win32DefersLayout(hwnd) { return 0 }
        var rect = RECT()
        GetClientRect(hwnd, &rect)
        SetWindowPos(info.child, nil, 0, 0,
                     rect.right - rect.left, rect.bottom - rect.top, UINT(SWP_NOZORDER))
        return 0

    case UINT(WM_ERASEBKGND):
        if let brush = info.brush(for: hwnd!) {
            let hdc = HDC(bitPattern: Int(bitPattern: UInt(wParam)))
            var rect = RECT()
            GetClientRect(hwnd, &rect)
            FillRect(hdc, &rect, brush)
            return 1
        }
        // No brush (Color.clear) — use inherited parent background
        return eraseWithInheritedBackground(hwnd: hwnd!, wParam: wParam)

    case UINT(WM_CTLCOLORSTATIC), UINT(WM_CTLCOLORBTN):
        let hdc = HDC(bitPattern: Int(bitPattern: UInt(wParam)))
        SetBkMode(hdc, TRANSPARENT)
        if let brush = info.brush(for: hwnd!) {
            // Still let ancestors see the message so an outer
            // .foregroundColor() sets the text color; keep our own brush.
            if let parent = GetParent(hwnd!) {
                _ = SendMessageW(parent, uMsg, wParam, lParam)
            }
            return LRESULT(Int(bitPattern: brush))
        }
        // No brush (Color.clear) — forward to parent for inherited background
        if let parent = GetParent(hwnd!) {
            return SendMessageW(parent, uMsg, wParam, lParam)
        }
        return LRESULT(Int(bitPattern: GetSysColorBrush(COLOR_WINDOW)))

    case UINT(WM_COMMAND):
        if lParam != 0, let childHwnd = HWND(bitPattern: Int(lParam)) {
            SendMessageW(childHwnd, uMsg, wParam, lParam)
        }
        if let root = findRootWindow(from: hwnd!) as HWND? {
            return SendMessageW(root, uMsg, wParam, lParam)
        }
        return 0

    case UINT(WM_NCDESTROY):
        Unmanaged<BackgroundInfo>.fromOpaque(
            UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
        ).release()
        RemoveWindowSubclass(hwnd, backgroundProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

/// Holds the two layers of a Shape-backed `.background` so the container
/// subclass can keep them matched to its size on resize.
final class BackgroundShapeInfo {
    let content: HWND
    let background: HWND?
    let backgroundNatural: ViewSize
    let backgroundExpandsWidth: Bool
    let backgroundExpandsHeight: Bool
    let alignment: SwiftOpenUI.Alignment

    init(content: HWND, background: HWND?, backgroundNatural: ViewSize,
         backgroundExpandsWidth: Bool, backgroundExpandsHeight: Bool,
         alignment: SwiftOpenUI.Alignment) {
        self.content = content
        self.background = background
        self.backgroundNatural = backgroundNatural
        self.backgroundExpandsWidth = backgroundExpandsWidth
        self.backgroundExpandsHeight = backgroundExpandsHeight
        self.alignment = alignment
    }
}

/// Place a `.background` layer within `(w, h)` content bounds. Each axis is
/// handled independently: a space-filling axis stretches to fill; otherwise the
/// layer keeps its natural size on that axis and is aligned per SwiftUI's
/// `.background(alignment:)` rules.
func placeBackgroundLayer(_ bg: HWND, in size: (Int32, Int32), natural: ViewSize,
                          expandsWidth: Bool, expandsHeight: Bool,
                          alignment: SwiftOpenUI.Alignment) {
    let (w, h) = size
    let bw = expandsWidth ? w : Int32(natural.width)
    let bh = expandsHeight ? h : Int32(natural.height)
    let x: Int32
    let y: Int32
    switch alignment {
    case .topLeading:     x = 0;           y = 0
    case .top:            x = (w - bw) / 2; y = 0
    case .topTrailing:    x = w - bw;       y = 0
    case .leading:        x = 0;           y = (h - bh) / 2
    case .center:         x = (w - bw) / 2; y = (h - bh) / 2
    case .trailing:       x = w - bw;       y = (h - bh) / 2
    case .bottomLeading:  x = 0;           y = h - bh
    case .bottom:         x = (w - bw) / 2; y = h - bh
    case .bottomTrailing: x = w - bw;       y = h - bh
    }
    SetWindowPos(bg, nil, x, y, bw, bh, UINT(SWP_NOZORDER))
}

/// Subclass proc for a Shape-backed `.background` container. Keeps the (behind)
/// background and (front) content matched to the container's size on resize and
/// routes wrapper messages like the other stack containers.
let backgroundShapeProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    guard dwRefData != 0 else { return DefSubclassProc(hwnd, uMsg, wParam, lParam) }

    let info = Unmanaged<BackgroundShapeInfo>.fromOpaque(
        UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
    ).takeUnretainedValue()

    switch uMsg {
    case UINT(WM_SIZE):
        if win32DefersLayout(hwnd) { return 0 }
        var rect = RECT()
        GetClientRect(hwnd, &rect)
        let w = rect.right - rect.left
        let h = rect.bottom - rect.top
        if let bg = info.background {
            placeBackgroundLayer(bg, in: (w, h), natural: info.backgroundNatural,
                                 expandsWidth: info.backgroundExpandsWidth,
                                 expandsHeight: info.backgroundExpandsHeight,
                                 alignment: info.alignment)
        }
        SetWindowPos(info.content, nil, 0, 0, w, h, UINT(SWP_NOZORDER))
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

    case UINT(WM_COMMAND):
        if lParam != 0, let childHwnd = HWND(bitPattern: Int(lParam)) {
            SendMessageW(childHwnd, uMsg, wParam, lParam)
        }
        if let root = findRootWindow(from: hwnd!) as HWND? {
            return SendMessageW(root, uMsg, wParam, lParam)
        }
        return 0

    case UINT(WM_NCDESTROY):
        Unmanaged<BackgroundShapeInfo>.fromOpaque(
            UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
        ).release()
        RemoveWindowSubclass(hwnd, backgroundShapeProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

// MARK: - Two text modifiers of one kind (#646)
//
// A text modifier sets its attribute on the windows its content built,
// after they are built, so the outer one would win. In SwiftUI these are
// environment values and the inner one wins. So the text modifiers of one
// build share a scope: each records which attribute of which window it set,
// and one further out leaves those alone.

enum Win32TextAttribute: Hashable {
    case font, weight, italic, underline, strikeout, alignment, truncation
}

/// What the text modifiers of the outermost one's build set; nil outside
/// it. Rendering is on the UI thread.
nonisolated(unsafe) private var textAttributesDecided: [HWND: Set<Win32TextAttribute>]?

/// Build a text modifier's content and apply it in one scope.
func win32WithTextModifierScope<T>(_ body: () -> T) -> T {
    let outermost = textAttributesDecided == nil
    if outermost { textAttributesDecided = [:] }
    defer { if outermost { textAttributesDecided = nil } }
    return body()
}

/// Set `attribute` of `hwnd` here: false if a modifier further in did.
func win32DecideText(_ hwnd: HWND, _ attribute: Win32TextAttribute) -> Bool {
    guard textAttributesDecided != nil else { return true }
    return textAttributesDecided![hwnd, default: []].insert(attribute).inserted
}

/// Whether a modifier further in set `attribute` of `hwnd`.
private func isTextDecided(_ hwnd: HWND, _ attribute: Win32TextAttribute) -> Bool {
    textAttributesDecided?[hwnd]?.contains(attribute) == true
}

/// Fonts made from a LOGFONT, shared and kept: a style added to a font
/// (`.bold()`, `.underline()`) is one of few.
nonisolated(unsafe) private var styledFonts: [[UInt8]: HFONT] = [:]

private func styledFont(_ lf: LOGFONTW) -> HFONT? {
    var lf = lf
    let key = withUnsafeBytes(of: &lf) { Array($0) }
    if let font = styledFonts[key] { return font }
    guard let font = CreateFontIndirectW(&lf) else { return nil }
    styledFonts[key] = font
    return font
}

extension FontModifiedView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        win32WithTextModifierScope { createWithFont(in: context) }
    }

    private func createWithFont(in context: RenderContext) -> HWND? {
        let font = self.font
        guard let hwnd = win32WithTextAround({ $0.font = font }, { winRenderView(content, in: context) }) else { return nil }

        // Create and apply HFONT
        let hfont = createHFont(for: font, hwnd: context.parent)
        if let hfont = hfont {
            // Apply font to all descendant controls, not just the root HWND.
            // The root may be a wrapper container (from padding, foregroundColor, etc.)
            // and the actual text/button controls are nested inside it. The
            // containers between take the texts' new sizes (#654).
            winChangeKeepingNaturalSizes(in: hwnd) { applyFontRecursively(hwnd: hwnd, hfont: hfont) }

            // Track the font so it's deleted when the root HWND is destroyed
            let fontInfo = FontCleanupInfo(hfont: hfont)
            let infoPtr = Unmanaged.passRetained(fontInfo).toOpaque()
            SetWindowSubclass(hwnd, fontCleanupProc, 20, DWORD_PTR(UInt(bitPattern: infoPtr)))
        }

        return hwnd
    }
}

/// Marks a Material Symbols glyph control, whose font must stay in the
/// bundled icon family: pushing an ancestor `.font()`'s Segoe UI font onto
/// it would render the icon codepoint as `notdef` (a stray dot/box).
/// `applyFontRecursively` instead takes only the font's *size* for these
/// controls (`applyFontSizeToIcon`). The prop's value is the icon's
/// `.imageScale` relative to `.medium`, in permille.
let iconFontLockedPropName: UnsafePointer<WCHAR> = {
    "SwiftUIIconFontLocked".withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}()

/// Apply WM_SETFONT to an HWND and all its descendants.
/// Re-measures text-bearing controls so layout picks up the new size.
private func applyFontRecursively(hwnd: HWND, hfont: HFONT) {
    // A .font further in won (#646).
    if !win32DecideText(hwnd, .font) {
    } else if let ratio = GetPropW(hwnd, iconFontLockedPropName) {
        // Icon controls keep their Material Symbols font (else the glyph
        // becomes a notdef dot) and take only the size.
        applyFontSizeToIcon(hwnd, hfont: hfont,
                            scaleRatio: Double(Int(bitPattern: ratio)) / 1000)
    } else {
        let font = keepingDecidedStyle(of: hwnd, in: hfont)
        SendMessageW(hwnd, UINT(WM_SETFONT), WPARAM(UInt(bitPattern: font)), 1)
        remeasureControlIfNeeded(hwnd: hwnd, hfont: font)
    }

    var child = GetWindow(hwnd, UINT(GW_CHILD))
    while let c = child {
        applyFontRecursively(hwnd: c, hfont: hfont)
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
}

/// `hfont`, with the weight, italic, underline and strikeout of `hwnd`'s
/// font that a modifier further in set: `.bold().font(.title)` is a bold
/// title (#646).
private func keepingDecidedStyle(of hwnd: HWND, in hfont: HFONT) -> HFONT {
    let kept: [Win32TextAttribute] = [.weight, .italic, .underline, .strikeout].filter { isTextDecided(hwnd, $0) }
    guard !kept.isEmpty else { return hfont }
    let current = SendMessageW(hwnd, UINT(WM_GETFONT), 0, 0)
    guard current != 0 else { return hfont }
    var now = LOGFONTW(), lf = LOGFONTW()
    GetObjectW(HFONT(bitPattern: Int(current)), Int32(MemoryLayout<LOGFONTW>.size), &now)
    GetObjectW(hfont, Int32(MemoryLayout<LOGFONTW>.size), &lf)
    for attribute in kept {
        switch attribute {
        case .weight: lf.lfWeight = now.lfWeight
        case .italic: lf.lfItalic = now.lfItalic
        case .underline: lf.lfUnderline = now.lfUnderline
        case .strikeout: lf.lfStrikeOut = now.lfStrikeOut
        default: break
        }
    }
    return styledFont(lf) ?? hfont
}

/// Subclass id of the icon font's `FontCleanupInfo` on a glyph control.
private let iconFontCleanupSubclassID: UINT_PTR = 21

/// Creates the bundled Material Symbols font at `pixelHeight`.
func createMaterialSymbolsFont(pixelHeight: Int32, filled: Bool = false,
                               quality: Int32 = Int32(CLEARTYPE_QUALITY)) -> HFONT? {
    MaterialSymbolsResources.familyName(filled: filled).withCString(encodedAs: UTF16.self) { namePtr in
        CreateFontW(
            -pixelHeight, 0, 0, 0,
            FW_REGULAR,
            0, 0, 0,
            DWORD(DEFAULT_CHARSET),
            DWORD(OUT_DEFAULT_PRECIS),
            DWORD(CLIP_DEFAULT_PRECIS),
            DWORD(quality),
            DWORD(DEFAULT_PITCH) | DWORD(FF_DONTCARE),
            namePtr
        )
    }
}

/// Glyph box for a Material Symbols font of `pixelHeight`, before the
/// glyph is measured: the font height plus a little room.
private func materialSymbolBoxSize(pixelHeight: Int32, for hwnd: HWND) -> Int32 {
    pixelHeight + px(4, for: hwnd)
}

/// Size a symbol's Static to its glyph's ink, as SwiftUI sizes a symbol
/// image to its drawing (a body-size star is about 14.5 × 14 pt on macOS;
/// the font-height box was 24 × 24 px). The Static centers its line
/// (`SS_CENTER | SS_CENTERIMAGE`), so the box is the smallest one around
/// that center that holds all the ink, which keeps an off-center glyph
/// whole. Leaves the box alone if the glyph can't be measured.
func win32FitSymbolBoxToGlyph(_ hwnd: HWND) {
    var buffer = [WCHAR](repeating: 0, count: 8)
    guard GetWindowTextW(hwnd, &buffer, Int32(buffer.count)) > 0,
          let hfont = HFONT(bitPattern: UInt(bitPattern: Int(SendMessageW(hwnd, UINT(WM_GETFONT), 0, 0)))),
          let unit = UnicodeScalar(UInt32(buffer[0])) else { return }
    let hdc = GetDC(hwnd)
    defer { ReleaseDC(hwnd, hdc) }
    let old = SelectObject(hdc, hfont)
    defer { SelectObject(hdc, old) }
    var tm = TEXTMETRICW()
    GetTextMetricsW(hdc, &tm)
    var gm = GLYPHMETRICS()
    var identity = MAT2(eM11: FIXED(fract: 0, value: 1), eM12: FIXED(), eM21: FIXED(), eM22: FIXED(fract: 0, value: 1))
    guard GetGlyphOutlineW(hdc, UINT(unit.value), UINT(GGO_METRICS), &gm, 0, nil, &identity) != GDI_ERROR,
          gm.gmBlackBoxX > 0, gm.gmBlackBoxY > 0 else { return }
    // Ink relative to the cell: x from the advance's start, y from its top.
    let inkLeft = Double(gm.gmptGlyphOrigin.x), inkRight = inkLeft + Double(gm.gmBlackBoxX)
    let inkTop = Double(tm.tmAscent - gm.gmptGlyphOrigin.y), inkBottom = inkTop + Double(gm.gmBlackBoxY)
    let centerX = Double(gm.gmCellIncX) / 2, centerY = Double(tm.tmHeight) / 2
    let width = Int32((2 * max(centerX - inkLeft, inkRight - centerX)).rounded(.up))
    let height = Int32((2 * max(centerY - inkTop, inkBottom - centerY)).rounded(.up))
    SetWindowPos(hwnd, nil, 0, 0, width, height, UINT(SWP_NOZORDER | SWP_NOMOVE | SWP_NOACTIVATE))
}

/// Sizes an icon glyph to an enclosing `.font()`: as in SwiftUI, the font
/// sets the symbol size and `.imageScale` scales relative to it. The glyph
/// font is re-created in the Material Symbols family at that size, the
/// control is resized to fit, and the previous icon font is freed.
/// Whether a symbol's Static draws in the filled companion family.
func win32SymbolIsFilled(_ hwnd: HWND) -> Bool {
    guard let current = HFONT(bitPattern: UInt(bitPattern: Int(SendMessageW(hwnd, UINT(WM_GETFONT), 0, 0)))) else {
        return false
    }
    var logFont = LOGFONTW()
    guard GetObjectW(current, Int32(MemoryLayout<LOGFONTW>.size), &logFont) != 0 else { return false }
    let face = withUnsafeBytes(of: logFont.lfFaceName) { raw in
        String(decoding: raw.bindMemory(to: WCHAR.self).prefix { $0 != 0 }, as: UTF16.self)
    }
    return face == MaterialSymbolsResources.roundedFilledFamilyName
}

/// A Material Symbol's em for text of a given size: a symbol under
/// `.font(.body)` is the same as one with no font (`ImageScale.medium`'s
/// em at body size). Its ink is about 0.7 of the em, an SF Symbol's about
/// 1.1× the font size, so the em is larger than the text's.
let win32SymbolEmPerFontSize = Double(ImageScale.medium.pointSize) / defaultBodyFontSize

private func applyFontSizeToIcon(_ hwnd: HWND, hfont: HFONT, scaleRatio: Double) {
    var logFont = LOGFONTW()
    guard GetObjectW(hfont, Int32(MemoryLayout<LOGFONTW>.size), &logFont) != 0 else { return }
    let pixelHeight = Int32((Double(abs(logFont.lfHeight)) * win32SymbolEmPerFontSize * scaleRatio).rounded())
    // Keep the symbol's family, filled or outlined.
    guard pixelHeight > 0,
          let iconFont = createMaterialSymbolsFont(pixelHeight: pixelHeight, filled: win32SymbolIsFilled(hwnd))
    else { return }

    SendMessageW(hwnd, UINT(WM_SETFONT), WPARAM(UInt(bitPattern: iconFont)), 1)

    // Swap the cleanup refdata to the new font, then release the old one
    // (its deinit deletes the previous HFONT, no longer selected anywhere).
    var oldRef: DWORD_PTR = 0
    let hadOld = GetWindowSubclass(hwnd, fontCleanupProc, iconFontCleanupSubclassID, &oldRef)
    let info = FontCleanupInfo(hfont: iconFont)
    SetWindowSubclass(hwnd, fontCleanupProc, iconFontCleanupSubclassID,
                      DWORD_PTR(UInt(bitPattern: Unmanaged.passRetained(info).toOpaque())))
    if hadOld, oldRef != 0 {
        Unmanaged<FontCleanupInfo>.fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(oldRef))!).release()
    }

    let size = materialSymbolBoxSize(pixelHeight: pixelHeight, for: hwnd)
    SetWindowPos(hwnd, nil, 0, 0, size, size, UINT(SWP_NOZORDER | SWP_NOMOVE))
    win32FitSymbolBoxToGlyph(hwnd)
}

/// Prevents HFONT leak — DeleteObject on WM_NCDESTROY.
private class FontCleanupInfo {
    let hfont: HFONT
    init(hfont: HFONT) { self.hfont = hfont }
    deinit { DeleteObject(hfont) }
}

private let fontCleanupProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    if uMsg == UINT(WM_NCDESTROY), dwRefData != 0 {
        Unmanaged<FontCleanupInfo>.fromOpaque(
            UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
        ).release()
        RemoveWindowSubclass(hwnd, fontCleanupProc, uIdSubclass)
    }
    return DefSubclassProc(hwnd, uMsg, wParam, lParam)
}

// MARK: - The font around a text built later (#681)
//
// A text modifier sets up the windows its content built, when it is built.
// A text built later, in a lazy stack's row that scrolls into view or in a
// child that rebuilds itself, is built in the environment captured then
// (Win32LazyStack, Win32ViewHost), so the modifiers also record what they
// set there, and a text is created in it. Of two, the inner one is set last.

/// The font and style set around a view by text modifiers.
struct Win32TextAround {
    var font: Font?
    var weight: Int32?
    var italic: Bool?
    var underline: Bool?
    var strikeout: Bool?

    var setsAnything: Bool {
        font != nil || weight != nil || italic != nil || underline != nil || strikeout != nil
    }
}

private struct Win32TextAroundKey: EnvironmentKey {
    static let defaultValue = Win32TextAround()
}

extension EnvironmentValues {
    var win32TextAround: Win32TextAround {
        get { self[Win32TextAroundKey.self] }
        set { self[Win32TextAroundKey.self] = newValue }
    }
}

/// The line limit, truncation and alignment set around a view by text
/// modifiers (#699): a text built later, as the content of a sheet or
/// popover is, takes them when it is created, as it does its font.
struct Win32TextLayoutAround {
    var lineLimit: Int??
    var truncation: TruncationMode?
    var alignment: TextAlignment?
}

struct Win32TextLayoutAroundKey: EnvironmentKey {
    static let defaultValue = Win32TextLayoutAround()
}

/// The color a `.foregroundColor` sets around a view: what the content of a
/// sheet or popover, in a window of its own, is drawn in (#699).
struct Win32ColorAroundKey: EnvironmentKey {
    static let defaultValue: Color? = nil
}

extension EnvironmentValues {
    var win32TextLayoutAround: Win32TextLayoutAround {
        get { self[Win32TextLayoutAroundKey.self] }
        set { self[Win32TextLayoutAroundKey.self] = newValue }
    }

    var win32ColorAround: Color? {
        get { self[Win32ColorAroundKey.self] }
        set { self[Win32ColorAroundKey.self] = newValue }
    }
}

/// What a text takes from around it that a window of its own doesn't pass
/// on: compared to see whether presented content must be built again.
func win32TextSettingsAround(_ environment: EnvironmentValues) -> String {
    let font = environment.win32TextAround, layout = environment.win32TextLayoutAround
    return "\(String(describing: font.font)) \(String(describing: font.weight)) \(String(describing: font.italic)) "
        + "\(String(describing: font.underline)) \(String(describing: font.strikeout)) "
        + "\(String(describing: layout.lineLimit)) \(String(describing: layout.truncation)) "
        + "\(String(describing: layout.alignment)) \(String(describing: environment.textCase)) \(environment.lineSpacing)"
}

/// Run `body` with `change` made to the line limit, truncation and
/// alignment around.
func win32WithTextLayoutAround<T>(_ change: (inout Win32TextLayoutAround) -> Void, _ body: () -> T) -> T {
    let previous = getCurrentEnvironment()
    var environment = previous
    change(&environment.win32TextLayoutAround)
    setCurrentEnvironment(environment)
    defer { setCurrentEnvironment(previous) }
    return body()
}

/// Give a text just created the line limit, truncation and alignment set
/// around it (#699), as the modifiers do to the texts there when they're
/// built; they do so again then, in their order.
func win32ApplyTextLayoutAround(to text: HWND, selectable: Bool) {
    let around = getCurrentEnvironment().win32TextLayoutAround
    if let limit = around.lineLimit {
        win32SetLineLimit(text, limit)
        if !selectable { win32UpdateTextWrapStyle(text) }
    }
    if let mode = around.truncation, !selectable { win32ApplyTruncation(to: text, mode) }
    if let alignment = around.alignment {
        if selectable { win32ApplyEditAlignment(to: text, alignment) } else { win32ApplyAlignment(to: text, alignment) }
    }
}

/// Run `body` with `change` made to the font and style around.
func win32WithTextAround<T>(_ change: (inout Win32TextAround) -> Void, _ body: () -> T) -> T {
    let previous = getCurrentEnvironment()
    var environment = previous
    change(&environment.win32TextAround)
    setCurrentEnvironment(environment)
    defer { setCurrentEnvironment(previous) }
    return body()
}

/// A new font for a text built here, owned by the caller: the font set
/// around it (the body font if none) with the style set around it.
private func win32CreateFontAround(hwnd: HWND) -> HFONT? {
    let around = getCurrentEnvironment().win32TextAround
    guard let base = createHFont(for: around.font ?? .body, hwnd: hwnd) else { return nil }
    guard around.weight != nil || around.italic != nil || around.underline != nil || around.strikeout != nil
    else { return base }  // only a font, or nothing
    var lf = LOGFONTW()
    GetObjectW(base, Int32(MemoryLayout<LOGFONTW>.size), &lf)
    DeleteObject(base)
    if let weight = around.weight { lf.lfWeight = weight }
    if let italic = around.italic { lf.lfItalic = italic ? 1 : 0 }
    if let underline = around.underline { lf.lfUnderline = underline ? 1 : 0 }
    if let strikeout = around.strikeout { lf.lfStrikeOut = strikeout ? 1 : 0 }
    return CreateFontIndirectW(&lf)
}

/// Create a Win32 HFONT for the given Font enum.
private func createHFont(for font: Font, hwnd: HWND) -> HFONT? {
    let scale = dpiScaleFactor(for: hwnd)

    let height: Int32
    let weight: Int32
    let italic: Bool

    switch font {
    case .largeTitle:  height = Int32(28 * scale); weight = FW_REGULAR; italic = false
    case .title:       height = Int32(24 * scale); weight = FW_REGULAR; italic = false
    case .title2:      height = Int32(20 * scale); weight = FW_REGULAR; italic = false
    case .title3:      height = Int32(18 * scale); weight = FW_REGULAR; italic = false
    case .headline:    height = Int32(14 * scale); weight = FW_BOLD; italic = false
    case .subheadline: height = Int32(12 * scale); weight = FW_REGULAR; italic = false
    case .body:        height = Int32(defaultBodyFontSize * scale); weight = FW_REGULAR; italic = false
    case .callout:     height = Int32(12 * scale); weight = FW_REGULAR; italic = false
    case .footnote:    height = Int32(10 * scale); weight = FW_REGULAR; italic = false
    case .caption:     height = Int32(12 * scale); weight = FW_REGULAR; italic = false
    case .caption2:    height = Int32(10 * scale); weight = FW_REGULAR; italic = false
    case .custom(let size, let w, _):
        height = Int32(size * scale)
        switch w {
        case .ultraLight: weight = FW_ULTRALIGHT
        case .thin:       weight = FW_THIN
        case .light:      weight = FW_LIGHT
        case .regular:    weight = FW_REGULAR
        case .medium:     weight = FW_MEDIUM
        case .semibold:   weight = FW_SEMIBOLD
        case .bold:       weight = FW_BOLD
        case .heavy:      weight = FW_HEAVY
        case .black:      weight = FW_BLACK
        }
        italic = false
    }

    let fontName = "Segoe UI"
    return fontName.withCString(encodedAs: UTF16.self) { namePtr in
        CreateFontW(
            -height, 0, 0, 0,
            weight,
            italic ? 1 : 0, 0, 0,
            DWORD(DEFAULT_CHARSET),
            DWORD(OUT_DEFAULT_PRECIS),
            DWORD(CLIP_DEFAULT_PRECIS),
            DWORD(CLEARTYPE_QUALITY),
            DWORD(DEFAULT_PITCH) | DWORD(FF_DONTCARE),
            namePtr
        )
    }
}

/// Set `hfont` on a control and delete it when the control is destroyed.
/// Static and EDIT controls without WM_SETFONT fall back to the legacy bitmap
/// System font, so every text-bearing control should get one.
private func assignOwnedFont(_ hfont: HFONT?, to hwnd: HWND) {
    guard let hfont else { return }
    SendMessageW(hwnd, UINT(WM_SETFONT), WPARAM(UInt(bitPattern: hfont)), 1)
    let cleanup = FontCleanupInfo(hfont: hfont)
    let ptr = Unmanaged.passRetained(cleanup).toOpaque()
    SetWindowSubclass(hwnd, fontCleanupProc, 99, DWORD_PTR(UInt(bitPattern: ptr)))
}

/// Give a freshly created text control the DPI-scaled body font that
/// `measureText` sized it with, and return it.
private func withBodyFont(_ hwnd: HWND?) -> HWND? {
    if let hwnd { assignOwnedFont(createHFont(for: .body, hwnd: hwnd), to: hwnd) }
    return hwnd
}

/// Create an HFONT using Segoe UI Emoji at the default body size.
private func createEmojiHFont(hwnd: HWND) -> HFONT? {
    let scale = dpiScaleFactor(for: hwnd)
    let height = Int32(defaultBodyFontSize * scale)
    let fontName = "Segoe UI Emoji"
    return fontName.withCString(encodedAs: UTF16.self) { namePtr in
        CreateFontW(
            -height, 0, 0, 0,
            FW_REGULAR,
            0, 0, 0,
            DWORD(DEFAULT_CHARSET),
            DWORD(OUT_DEFAULT_PRECIS),
            DWORD(CLIP_DEFAULT_PRECIS),
            DWORD(CLEARTYPE_QUALITY),
            DWORD(DEFAULT_PITCH) | DWORD(FF_DONTCARE),
            namePtr
        )
    }
}

/// If the HWND is a text-bearing control, re-measure and resize it for the new font.
private func remeasureControlIfNeeded(hwnd: HWND, hfont: HFONT) {
    // A selectable Text (an Edit) is measured as the Static it stands in for.
    let className = win32IsSelectableText(hwnd) ? "Static" : getWindowClassName(hwnd)
    guard className == "Static" || className == "Button" else { return }

    let buffer = UnsafeMutablePointer<WCHAR>.allocate(capacity: 256)
    defer { buffer.deallocate() }
    let length = GetWindowTextW(hwnd, buffer, 256)
    guard length > 0 else { return }

    let size = winGDITextControlSize(hwnd, text: String(decodingCString: buffer, as: UTF16.self),
                                     hfont: hfont, className: className)
    SetWindowPos(hwnd, nil, 0, 0, size.width, size.height, UINT(SWP_NOZORDER | SWP_NOMOVE))
    // A later in-place text change must be measured the same way.
    SetPropW(hwnd, gdiMeasuredTextPropName, HANDLE(bitPattern: 1))
}

extension BorderView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        registerStackClassIfNeeded(hInstance: context.hInstance)

        // Wrap the child in a container that paints a flat 1px border
        let container = CreateWindowExW(
            0, stackContainerClassName, nil,
            DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
            0, 0, 0, 0,
            context.parent, nil, context.hInstance, nil
        )!
        markHostedNodeKind(container, .border)

        let childContext = RenderContext(parent: container, hInstance: context.hInstance)
        guard let child = winRenderView(content, in: childContext) else { return container }

        // Border width is in logical points; at least 1px so it stays visible.
        let bw = width > 0 ? max(1, px(Double(width), for: context.parent)) : 0
        // Size container to child + border on each side
        var childRect = RECT()
        GetWindowRect(child, &childRect)
        let w = childRect.right - childRect.left + bw * 2
        let h = childRect.bottom - childRect.top + bw * 2
        SetWindowPos(container, nil, 0, 0, w, h, UINT(SWP_NOZORDER | SWP_NOMOVE))
        SetWindowPos(child, nil, bw, bw, w - bw * 2, h - bw * 2, UINT(SWP_NOZORDER))

        // Propagate expand flags from child
        propagateExpandFlags(from: child, to: container)
        // Pre-multiply alpha against white for GDI compatibility
        let a = color.alpha
        let r = UInt8((color.red * a + 1.0 * (1.0 - a)) * 255)
        let g = UInt8((color.green * a + 1.0 * (1.0 - a)) * 255)
        let b = UInt8((color.blue * a + 1.0 * (1.0 - a)) * 255)

        let borderInfo = FlatBorderInfo(child: child, colorRef: win32_RGB(r, g, b), borderWidth: bw)
        let infoPtr = Unmanaged.passRetained(borderInfo).toOpaque()
        SetWindowSubclass(container, flatBorderProc, 12, DWORD_PTR(UInt(bitPattern: infoPtr)))

        return container
    }
}

private class FlatBorderInfo {
    let child: HWND
    let colorRef: COLORREF
    let borderWidth: Int32

    init(child: HWND, colorRef: COLORREF, borderWidth: Int32 = 1) {
        self.child = child
        self.colorRef = colorRef
        self.borderWidth = borderWidth
    }
}

private let flatBorderProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    guard dwRefData != 0 else { return DefSubclassProc(hwnd, uMsg, wParam, lParam) }
    let info = Unmanaged<FlatBorderInfo>.fromOpaque(
        UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
    ).takeUnretainedValue()

    switch uMsg {
    case UINT(WM_SIZE):
        var rect = RECT()
        GetClientRect(hwnd, &rect)
        let cw = rect.right - rect.left
        let ch = rect.bottom - rect.top
        let bw = info.borderWidth
        SetWindowPos(info.child, nil, bw, bw, max(0, cw - bw * 2), max(0, ch - bw * 2), UINT(SWP_NOZORDER))
        return 0

    case UINT(WM_PAINT):
        var ps = PAINTSTRUCT()
        let hdc = BeginPaint(hwnd, &ps)
        var rect = RECT()
        GetClientRect(hwnd, &rect)

        // Inherit background from parent chain
        if let parent = GetParent(hwnd) {
            let brushResult = SendMessageW(parent, UINT(WM_CTLCOLORSTATIC),
                                            WPARAM(UInt(bitPattern: hdc)), LPARAM(Int(bitPattern: hwnd)))
            if brushResult != 0, let bgBrush = HBRUSH(bitPattern: Int(brushResult)) {
                FillRect(hdc, &rect, bgBrush)
            } else {
                FillRect(hdc, &rect, GetSysColorBrush(COLOR_WINDOW))
            }
        } else {
            FillRect(hdc, &rect, GetSysColorBrush(COLOR_WINDOW))
        }

        // Draw flat border with specified width
        let bw = info.borderWidth
        let pen = CreatePen(PS_SOLID, bw, info.colorRef)
        let oldPen = SelectObject(hdc, pen)
        let oldBrush = SelectObject(hdc, GetStockObject(NULL_BRUSH))
        Rectangle(hdc, rect.left, rect.top, rect.right, rect.bottom)
        SelectObject(hdc, oldBrush)
        SelectObject(hdc, oldPen)
        DeleteObject(pen)

        EndPaint(hwnd, &ps)
        return 0

    case UINT(WM_ERASEBKGND):
        return eraseWithInheritedBackground(hwnd: hwnd!, wParam: wParam)

    case UINT(WM_CTLCOLORSTATIC), UINT(WM_CTLCOLORBTN):
        // Pass the request up so the content inside the border sees the
        // background behind it; the window class's DefWindowProcW would hand
        // back the grey button-face brush (#145).
        if let parent = GetParent(hwnd!) {
            return SendMessageW(parent, uMsg, wParam, lParam)
        }
        let hdc = HDC(bitPattern: Int(bitPattern: UInt(wParam)))
        SetBkMode(hdc, TRANSPARENT)
        return LRESULT(Int(bitPattern: GetSysColorBrush(COLOR_WINDOW)))

    case UINT(WM_NCDESTROY):
        Unmanaged<FlatBorderInfo>.fromOpaque(
            UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
        ).release()
        RemoveWindowSubclass(hwnd, flatBorderProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

extension EnvironmentObjectModifierView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        var env = getCurrentEnvironment()
        env.setObject(object)
        let prev = getCurrentEnvironment()
        setCurrentEnvironment(env)
        let widget = winRenderView(content, in: context)
        setCurrentEnvironment(prev)
        return widget
    }
}

extension EnvironmentObservableModifierView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        var env = getCurrentEnvironment()
        env.setObject(object)
        let prev = getCurrentEnvironment()
        setCurrentEnvironment(env)
        let widget = winRenderView(content, in: context)
        setCurrentEnvironment(prev)
        return widget
    }
}

extension EnvironmentModifierView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        var env = getCurrentEnvironment()
        env[keyPath: keyPath] = value
        let prev = getCurrentEnvironment()
        setCurrentEnvironment(env)
        let widget = winRenderView(content, in: context)
        setCurrentEnvironment(prev)
        return widget
    }
}

extension _ViewModifierContent: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        winRenderAnyView(wrapped.wrapped, in: context)
    }
}

// MARK: - Helpers

/// Recursively walk a view tree to extract the first Text's content string.
/// Used by Button when the label is a non-Text view (e.g., HStack { Image; Text }).
private func extractTextFromView<V: View>(_ view: V) -> String? {
    if let text = view as? Text {
        return text.content
    }
    if let multi = view as? MultiChildView {
        for child in multi.children {
            func extract<C: View>(_ c: C) -> String? { extractTextFromView(c) }
            if let found = extract(child) {
                return found
            }
        }
    }
    // Recurse into body for composite views
    if V.Body.self != Never.self {
        return extractTextFromView(view.body)
    }
    return nil
}

// MARK: - Phase 3 views

extension Toggle: WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        let toggleStyle = getCurrentEnvironment().toggleStyle
        let text = label.isEmpty ? "Toggle" : label
        let measured = measureText(text, hwnd: context.parent)
        let checkWidth = measured.width + px(24, for: context.parent)  // space for checkbox
        let checkHeight = max(measured.height + px(4, for: context.parent), px(20, for: context.parent))

        // Both .checkbox and .switch use BS_AUTOCHECKBOX on Win32 —
        // no native switch control. .switch falls back to checkbox.
        _ = toggleStyle  // consumed — both styles produce checkbox
        let hwnd = text.withCString(encodedAs: UTF16.self) { wstr in
            win32_CreateChildWindow(
                win32_WC_BUTTON(),
                wstr,
                DWORD(BS_AUTOCHECKBOX | WS_TABSTOP),
                0, 0, checkWidth, checkHeight,
                context.parent,
                nil,
                context.hInstance
            )
        }

        guard let hwnd = hwnd else { return nil }
        win32KeyControl(hwnd, Self.self)  // #291
        // Draw with the font the size was measured with; a BUTTON without
        // WM_SETFONT uses its class default font, which ignores the DPI.
        assignOwnedFont(createHFont(for: .body, hwnd: hwnd), to: hwnd)

        // Set initial check state from binding
        if isOn.wrappedValue {
            SendMessageW(hwnd, UINT(BM_SETCHECK), WPARAM(BST_CHECKED), 0)
        }

        // Subclass to route BN_CLICKED → binding update
        let binding = isOn
        let controlID = nextControlID()
        win32_SetWindowLongPtrW(hwnd, GWL_ID, LONG_PTR(Int(controlID)))
        registerCommandHandler(controlID: WORD(controlID)) {
            let checked = SendMessageW(hwnd, UINT(BM_GETCHECK), 0, 0) == LRESULT(BST_CHECKED)
            if checked != binding.wrappedValue {
                binding.wrappedValue = checked
            }
        }
        SetWindowSubclass(hwnd, buttonCleanupProc, 0, DWORD_PTR(controlID))

        return hwnd
    }
}

// MARK: - D2D Custom Slider

/// State for a D2D-rendered slider.
private class D2DSliderState: Win32D2DPrintable {
    var backgroundCache = InheritedBackgroundCache()
    let hwnd: HWND
    var binding: Binding<Double>
    let rangeMin: Double
    let rangeMax: Double
    let step: Double
    var currentValue: Double
    var dragging: Bool = false
    /// The hosts whose full rebuild is held back while this slider is
    /// dragged: every host from the slider up to the root (#80). A parent
    /// host's full rebuild would destroy the slider just as its own would.
    var interactionHosts: [Win32ViewHost] = []

    var renderTarget: D2DRenderTarget?
    var brush: D2DBrush?

    // Layout constants: 4/8/10pt, in this window's pixels
    let trackHeight: Float
    let thumbRadius: Float
    let trackInset: Float  // horizontal padding for thumb overhang

    init(hwnd: HWND, binding: Binding<Double>, range: ClosedRange<Double>, step: Double) {
        self.hwnd = hwnd
        self.trackHeight = Float(pxExact(4, for: hwnd))
        self.thumbRadius = Float(pxExact(8, for: hwnd))
        self.trackInset = Float(pxExact(10, for: hwnd))
        self.binding = binding
        self.rangeMin = range.lowerBound
        self.rangeMax = range.upperBound
        self.step = step
        self.currentValue = binding.wrappedValue
    }

    /// End the interaction on exactly the hosts it was begun on.
    func endInteraction() {
        let hosts = interactionHosts
        interactionHosts = []
        hosts.forEach { $0.endInteractiveUpdate() }
    }

    func ensureTarget(width: UInt32, height: UInt32) {
        if renderTarget == nil && width > 0 && height > 0 {
            renderTarget = D2DRenderer.shared.createRenderTarget(for: hwnd, width: width, height: height)
            if let rt = renderTarget {
                brush = D2DRenderer.shared.createBrush(rt, r: 0, g: 0, b: 0)
            }
        }
    }

    func resize(width: UInt32, height: UInt32) {
        if let rt = renderTarget, width > 0, height > 0 {
            D2DRenderer.shared.resize(rt, width: width, height: height)
        }
    }

    /// Fraction of the slider position (0.0 to 1.0).
    var fraction: Float {
        guard rangeMax > rangeMin else { return 0 }
        return Float((currentValue - rangeMin) / (rangeMax - rangeMin))
    }

    /// X position of the thumb center.
    func thumbX(trackWidth: Float) -> Float {
        let usable = trackWidth - trackInset * 2
        return trackInset + fraction * usable
    }

    /// Convert an x position to a value, snapped to step.
    func valueFromX(_ x: Float, trackWidth: Float) -> Double {
        let usable = trackWidth - trackInset * 2
        let frac = Double(max(0, min(1, (x - trackInset) / usable)))
        let raw = rangeMin + frac * (rangeMax - rangeMin)
        // Snap to step
        let stepped = (raw / step).rounded() * step
        return max(rangeMin, min(rangeMax, stepped))
    }

    func paint() {
        if renderTarget == nil {
            var r = RECT()
            GetClientRect(hwnd, &r)
            ensureTarget(width: UInt32(r.right), height: UInt32(r.bottom))
        }
        guard let rt = renderTarget, let brush = brush else { return }

        var rect = RECT()
        GetClientRect(hwnd, &rect)
        let w = Float(rect.right)
        let h = Float(rect.bottom)
        guard w > 0, h > 0 else { return }

        d2d1_RenderTarget_BeginDraw(rt)

        // Clear with inherited background from parent chain
        let (bgR, bgG, bgB) = backgroundCache.color(for: hwnd)
        d2d1_RenderTarget_Clear(rt, bgR, bgG, bgB, 1.0)

        let centerY = h / 2
        let tx = thumbX(trackWidth: w)

        // Track background (inactive portion) — dark gray
        d2d1_SolidColorBrush_SetColor(brush, 0.35, 0.35, 0.38, 1)
        d2d1_RenderTarget_FillRoundedRectangle(rt, brush,
            trackInset, centerY - trackHeight / 2,
            w - trackInset * 2, trackHeight,
            trackHeight / 2, trackHeight / 2)

        // Track active portion (left of thumb) — accent blue
        if tx > trackInset {
            d2d1_SolidColorBrush_SetColor(brush, 0.0, 0.48, 1.0, 1)
            d2d1_RenderTarget_FillRoundedRectangle(rt, brush,
                trackInset, centerY - trackHeight / 2,
                tx - trackInset, trackHeight,
                trackHeight / 2, trackHeight / 2)
        }

        // Thumb — white circle with subtle shadow
        d2d1_SolidColorBrush_SetColor(brush, 0.2, 0.2, 0.2, 0.3)
        d2d1_RenderTarget_FillEllipse(rt, brush,
            tx, centerY + 1, thumbRadius, thumbRadius)
        d2d1_SolidColorBrush_SetColor(brush, 1.0, 1.0, 1.0, 1.0)
        d2d1_RenderTarget_FillEllipse(rt, brush,
            tx, centerY, thumbRadius, thumbRadius)

        _ = d2d1_RenderTarget_EndDraw(rt)
    }

    func cleanup() {
        if let b = brush { D2DRenderer.shared.releaseBrush(b); brush = nil }
        if let rt = renderTarget { D2DRenderer.shared.releaseRenderTarget(rt); renderTarget = nil }
    }

    deinit { cleanup() }
}

/// Subclass proc for the D2D slider HWND.
private let d2dSliderProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    guard dwRefData != 0 else { return DefSubclassProc(hwnd, uMsg, wParam, lParam) }

    let state = Unmanaged<D2DSliderState>.fromOpaque(
        UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
    ).takeUnretainedValue()

    switch uMsg {
    case UINT(WM_PRINTCLIENT):
        if let hwnd, let hdc = HDC(bitPattern: UInt(wParam)) {
            win32PrintSwappingTarget(state, hwnd: hwnd, hdc: hdc) { state.paint() }
        }
        return 0
    case UINT(WM_PAINT):
        // BeginPaint, not just ValidateRect: under a layered ancestor in a
        // hidden window, a window validated without it gets WM_PAINT again
        // without end (Win32NativeEffect.swift).
        var ps = PAINTSTRUCT()
        BeginPaint(hwnd, &ps)
        state.paint()
        EndPaint(hwnd, &ps)
        return 0

    case UINT(WM_SIZE):
        var rect = RECT()
        GetClientRect(hwnd, &rect)
        state.ensureTarget(width: UInt32(rect.right), height: UInt32(rect.bottom))
        state.resize(width: UInt32(rect.right), height: UInt32(rect.bottom))
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    case UINT(WM_ERASEBKGND):
        return 1

    case UINT(WM_LBUTTONDOWN):
        var rect = RECT()
        GetClientRect(hwnd, &rect)
        let x = Float(Int16(truncatingIfNeeded: win32_LOWORD(DWORD_PTR(truncatingIfNeeded: lParam))))
        let newValue = state.valueFromX(x, trackWidth: Float(rect.right))
        if !state.dragging {
            state.interactionHosts = winContainingViewHosts(from: hwnd!)
            state.interactionHosts.forEach { $0.beginInteractiveUpdate() }
        }
        state.currentValue = newValue
        state.binding.wrappedValue = newValue
        state.dragging = true
        SetCapture(hwnd)
        InvalidateRect(hwnd, nil, false)
        return 0

    case UINT(WM_MOUSEMOVE):
        if state.dragging {
            var rect = RECT()
            GetClientRect(hwnd, &rect)
            let x = Float(Int16(truncatingIfNeeded: win32_LOWORD(DWORD_PTR(truncatingIfNeeded: lParam))))
            let newValue = state.valueFromX(x, trackWidth: Float(rect.right))
            if newValue != state.currentValue {
                state.currentValue = newValue
                state.binding.wrappedValue = newValue
                InvalidateRect(hwnd, nil, false)
            }
        }
        return 0

    case UINT(WM_LBUTTONUP):
        if state.dragging {
            state.dragging = false
            ReleaseCapture()
            state.endInteraction()
        }
        return 0

    case UINT(WM_NCDESTROY):
        if state.dragging {
            state.endInteraction()
        }
        Unmanaged<D2DSliderState>.fromOpaque(
            UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
        ).release()
        RemoveWindowSubclass(hwnd, d2dSliderProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

extension Slider: WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        registerD2DSurfaceClassIfNeeded(hInstance: context.hInstance)

        let hwnd = CreateWindowExW(
            0, d2dSurfaceClassName, nil,
            DWORD(WS_CHILD | WS_VISIBLE),
            0, 0, px(200, for: context.parent), px(24, for: context.parent),
            context.parent, nil, context.hInstance, nil
        )

        guard let hwnd = hwnd else { return nil }
        win32KeyControl(hwnd, Self.self)  // #291
        markHostedNodeKind(hwnd, .slider)
        // As in SwiftUI, a slider takes the width it's offered (in an
        // HStack, the room its fixed-size siblings leave); 200 is its width
        // where nothing offers one.
        markExpandWidth(hwnd)

        let state = D2DSliderState(hwnd: hwnd, binding: value, range: range, step: step)
        let ptr = Unmanaged.passRetained(state).toOpaque()
        SetWindowSubclass(hwnd, d2dSliderProc, 47, DWORD_PTR(UInt(bitPattern: ptr)))

        return hwnd
    }
}

extension Slider: WinDescribable {
    public func winDescribeNode() -> Win32DescriptorNode {
        Win32DescriptorNode(
            kind: .slider,
            typeName: String(describing: Self.self),
            props: .slider(
                Win32SliderDescriptor(
                    value: value.wrappedValue,
                    range: range,
                    step: step,
                    binding: value
                )
            )
        )
    }
}

/// Refresh a kept slider in place: install the latest binding, and show
/// `value` unless the user is dragging it (the drag already shows its own
/// value, and is what wrote it). Returns false if `hwnd` isn't a slider,
/// so the host falls back to a full rebuild.
func winRefreshSlider(_ hwnd: HWND, value: Double, binding: Binding<Double>?) -> Bool {
    var ref: DWORD_PTR = 0
    guard GetWindowSubclass(hwnd, d2dSliderProc, 47, &ref), ref != 0 else { return false }
    let state = Unmanaged<D2DSliderState>
        .fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(ref))!).takeUnretainedValue()
    if let binding { state.binding = binding }
    if !state.dragging, state.currentValue != value {
        state.currentValue = value
        InvalidateRect(hwnd, nil, false)
    }
    return true
}

/// The value a slider shows, or nil if `hwnd` isn't a slider.
func winSliderValue(_ hwnd: HWND) -> Double? {
    var ref: DWORD_PTR = 0
    guard GetWindowSubclass(hwnd, d2dSliderProc, 47, &ref), ref != 0 else { return nil }
    return Unmanaged<D2DSliderState>
        .fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(ref))!).takeUnretainedValue().currentValue
}

extension VStack: WinDescribable {
    public func winDescribeNode() -> Win32DescriptorNode {
        Win32DescriptorNode(
            kind: .vStack,
            typeName: String(describing: Self.self),
            props: .vStack(
                Win32VStackDescriptor(
                    spacing: resolveStackSpacing(spacing),
                    alignment: winHorizontalAlignmentDescriptor(alignment)
                )
            ),
            children: winDescribeContainerContent(content)
        )
    }
}

extension HStack: WinDescribable {
    public func winDescribeNode() -> Win32DescriptorNode {
        Win32DescriptorNode(
            kind: .hStack,
            typeName: String(describing: Self.self),
            props: .hStack(
                Win32HStackDescriptor(
                    spacing: resolveStackSpacing(spacing),
                    alignment: winVerticalAlignmentDescriptor(alignment)
                )
            ),
            children: winDescribeContainerContent(content)
        )
    }
}

extension ZStack: WinDescribable {
    public func winDescribeNode() -> Win32DescriptorNode {
        Win32DescriptorNode(
            kind: .zStack,
            typeName: String(describing: Self.self),
            props: .zStack(
                Win32ZStackDescriptor(
                    alignment: winAlignmentDescriptor(alignment)
                )
            ),
            children: winDescribeContainerContent(content)
        )
    }
}

extension PaddedView: WinDescribable {
    public func winDescribeNode() -> Win32DescriptorNode {
        Win32DescriptorNode(
            kind: .padding,
            typeName: String(describing: Self.self),
            props: .padding(
                Win32PaddingDescriptor(
                    top: top,
                    bottom: bottom,
                    leading: leading,
                    trailing: trailing
                )
            ),
            children: [winDescribeView(content)]
        )
    }
}

extension SafeAreaPaddingView: WinDescribable {
    public func winDescribeNode() -> Win32DescriptorNode {
        let amount = max(0, Int32(length ?? 16))
        let padTop     = edges.contains(.top)      ? Int(amount) : 0
        let padBottom  = edges.contains(.bottom)   ? Int(amount) : 0
        let padLeading = edges.contains(.leading)  ? Int(amount) : 0
        let padTrailing = edges.contains(.trailing) ? Int(amount) : 0
        return Win32DescriptorNode(
            kind: .padding,
            typeName: String(describing: Self.self),
            props: .padding(
                Win32PaddingDescriptor(
                    top: padTop,
                    bottom: padBottom,
                    leading: padLeading,
                    trailing: padTrailing
                )
            ),
            children: [winDescribeView(content)]
        )
    }
}

extension FrameView: WinDescribable {
    public func winDescribeNode() -> Win32DescriptorNode {
        Win32DescriptorNode(
            kind: .frame,
            typeName: String(describing: Self.self),
            props: .frame(
                Win32FrameDescriptor(
                    width: width,
                    height: height,
                    minWidth: minWidth,
                    minHeight: minHeight,
                    maxWidth: maxWidth,
                    maxHeight: maxHeight,
                    alignment: winAlignmentDescriptor(alignment)
                )
            ),
            children: [winDescribeView(content)]
        )
    }
}

extension ForegroundColorView: WinDescribable {
    public func winDescribeNode() -> Win32DescriptorNode {
        Win32DescriptorNode(
            kind: .foregroundColor,
            typeName: String(describing: Self.self),
            props: .foregroundColor(winColorDescriptor(color)),
            children: [winDescribeView(content)]
        )
    }
}

extension BackgroundView: WinDescribable {
    public func winDescribeNode() -> Win32DescriptorNode {
        if let color = background as? Color {
            return Win32DescriptorNode(
                kind: .background,
                typeName: String(describing: Self.self),
                props: .background(winColorDescriptor(color)),
                children: [winDescribeView(content)]
            )
        }

        return winDescribeView(ZStack(alignment: alignment) {
            self.background
            content
        })
    }
}

extension BorderView: WinDescribable {
    public func winDescribeNode() -> Win32DescriptorNode {
        Win32DescriptorNode(
            kind: .border,
            typeName: String(describing: Self.self),
            props: .border(
                Win32BorderDescriptor(
                    color: winColorDescriptor(color),
                    width: width
                )
            ),
            children: [winDescribeView(content)]
        )
    }
}


extension FontModifiedView: WinDescribable {
    public func winDescribeNode() -> Win32DescriptorNode {
        Win32DescriptorNode(
            kind: .font,
            typeName: String(describing: Self.self),
            props: .font(Win32FontDescriptor(font: font)),
            children: [winDescribeView(content)]
        )
    }
}

extension Divider: WinDescribable {
    public func winDescribeNode() -> Win32DescriptorNode {
        Win32DescriptorNode(kind: .divider, typeName: "Divider")
    }
}

extension Spacer: WinDescribable {
    public func winDescribeNode() -> Win32DescriptorNode {
        Win32DescriptorNode(kind: .spacer, typeName: "Spacer")
    }
}

extension ScrollView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        registerScrollViewClassIfNeeded(hInstance: context.hInstance)

        // The offset the user scrolled to, kept by identity in the host's
        // pass, so a rebuild that recreates this window keeps it (#220).
        // A new identity is a new scroll view, starting at the top.
        var keptOffset: (store: RestorableStateStore, identity: ViewIdentity)?
        if let lifecycle = win32CurrentPassLifecycle(),
           let identity = lifecycle.recorder.record(Self.self) {
            keptOffset = (lifecycle.restorable, identity)
        }
        // The horizontal offset, kept the same way under its own identity.
        var keptOffsetX: (store: RestorableStateStore, identity: ViewIdentity)?
        if axes.contains(.horizontal), let lifecycle = win32CurrentPassLifecycle(),
           let identity = lifecycle.recorder.record(Win32ScrollOffsetXMarker.self) {
            keptOffsetX = (lifecycle.restorable, identity)
        }

        var style = DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN)
        if axes.contains(.vertical) { style |= DWORD(WS_VSCROLL) }
        if axes.contains(.horizontal) { style |= DWORD(WS_HSCROLL) }

        let container = CreateWindowExW(
            0, scrollViewClassName, nil,
            style,
            0, 0, 0, 0,
            context.parent, nil, context.hInstance, nil
        )!

        // The state exists before the content is rendered, so a lazy stack
        // in the content can register for viewport updates (#287).
        let scrollState = ScrollViewState(scrollsHorizontally: axes.contains(.horizontal),
                                          scrollsVertically: axes.contains(.vertical))
        let statePtr = Unmanaged.passRetained(scrollState).toOpaque()
        win32_SetWindowLongPtrW(container, GWLP_USERDATA, LONG_PTR(Int(bitPattern: statePtr)))

        // Render content into the scroll container
        let childContext = RenderContext(parent: container, hInstance: context.hInstance)
        // Content that is exactly a lazy stack or grid along the one axis
        // it scrolls on is rendered as is, so the stack can be this window's
        // direct child in virtual mode (#287).
        let virtualCandidate = axes.contains(.vertical) && !axes.contains(.horizontal)
            ? content is Win32VirtualScrollContent
            : axes.contains(.horizontal) && !axes.contains(.vertical)
                && content is Win32HorizontalVirtualScrollContent
        let rendered = virtualCandidate
            ? winRenderView(content, in: childContext)
            : winRenderView(VStack(spacing: 0) { content }, in: childContext)
        guard let child = rendered else { return container }

        // Get content natural size
        var childRect = RECT()
        GetWindowRect(child, &childRect)
        var contentW = childRect.right - childRect.left
        var contentH = childRect.bottom - childRect.top
        if virtualCandidate, let lazy = winLazyStackState(of: child), lazy.scrollView == container {
            scrollState.virtualContent = lazy
            // The window can't be as long as a long list: take the stack's
            // own size.
            contentW = lazy.naturalSize.width
            contentH = lazy.naturalSize.height
        }

        // Set container natural size (clamped for layout)
        // A vertical ScrollView shows at most 200pt before scrolling. A
        // horizontal-only one is as tall as its content, plus room for its
        // scroll bar, which would otherwise cover the content's bottom.
        let displayH = axes.contains(.vertical)
            ? min(contentH, px(200, for: context.parent))
            : contentH + GetSystemMetricsForDpi(SM_CYHSCROLL, win32_GetDpiForWindow(context.parent))
        // The ScrollView's own window is at most as large as Windows allows
        // (#436): only the windows in its content keep a larger logical
        // size. Before layout sizes it, a lazy stack in it builds the items
        // its visible area covers.
        let displayW = min(contentW, win32MaxWindowExtent)
        SetWindowPos(container, nil, 0, 0, displayW, displayH, UINT(SWP_NOZORDER | SWP_NOMOVE))

        scrollState.child = child
        scrollState.contentWidth = contentW
        scrollState.contentHeight = contentH
        scrollState.updateTallMode()
        if let (store, identity) = keptOffset {
            if let points = store.value(Double.self, for: identity), points > 0 {
                scrollState.requestedY = px(points, for: container)
            }
            // Called only from this window's own WM_VSCROLL, so it's alive.
            scrollState.onUserScroll = { y in
                store.set(Double(y) / dpiScaleFactor(for: container), for: identity)
            }
        }
        if let (store, identity) = keptOffsetX {
            if let points = store.value(Double.self, for: identity), points > 0 {
                scrollState.requestedX = px(points, for: container)
            }
            scrollState.onUserScrollX = { x in
                store.set(Double(x) / dpiScaleFactor(for: container), for: identity)
            }
        }
        // A lazy stack adopted in the content keeps its visible rows in
        // place: restore the offset moved by as much as they did (#287).
        if scrollState.anchorShift != 0 {
            let shifted = max(0, (scrollState.requestedY ?? 0) + scrollState.anchorShift)
            scrollState.requestedY = shifted
            scrollState.anchorShift = 0
            // Kept as the offset, so the next rebuild starts from it.
            scrollState.onUserScroll?(shifted)
        }
        if scrollState.anchorShiftX != 0 {
            let shifted = max(0, (scrollState.requestedX ?? 0) + scrollState.anchorShiftX)
            scrollState.requestedX = shifted
            scrollState.anchorShiftX = 0
            scrollState.onUserScrollX?(shifted)
        }

        // Size child to its natural width, full content height (in virtual
        // mode, the visible area; the first resize sets it exactly).
        SetWindowPos(child, nil, 0, 0,
                     scrollState.isVirtual ? displayW : contentW,
                     scrollState.isVirtual ? min(contentH, displayH) : contentH, UINT(SWP_NOZORDER))

        // Set initial scroll range
        updateScrollRange(container, state: scrollState)
        // Apply a kept offset now, in case layout never resizes the window.
        if scrollState.requestedY != nil || scrollState.requestedX != nil {
            SendMessageW(container, UINT(WM_SIZE), 0, 0)
        }

        // A visible scrollbar takes its width from the client area. Add it to
        // the natural width so content the ScrollView hugs isn't squeezed.
        // (The bar only shows when the content is taller than the view.)
        var windowRect = RECT(), clientRect = RECT()
        GetWindowRect(container, &windowRect)
        GetClientRect(container, &clientRect)
        let scrollbarW = (windowRect.right - windowRect.left) - (clientRect.right - clientRect.left)
        if scrollbarW > 0, axes.contains(.vertical) {
            SetWindowPos(container, nil, 0, 0, min(contentW + scrollbarW, win32MaxWindowExtent), displayH,
                         UINT(SWP_NOZORDER | SWP_NOMOVE))
        }

        // A ScrollView is flexible along the axes it scrolls on. On the other
        // axis it sizes like its content, as in SwiftUI: a vertical ScrollView
        // of narrow text hugs the text beside a flexible sibling.
        if axes.contains(.horizontal) || shouldExpandWidth(child) { markExpandWidth(container) }
        if axes.contains(.vertical) || shouldExpandHeight(child) { markExpandHeight(container) }

        return container
    }
}

/// The type a horizontal ScrollView keeps its horizontal offset under.
enum Win32ScrollOffsetXMarker {}

/// A view a vertical `ScrollView` can show in virtual mode when it is the
/// whole content (#287): a `LazyVStack` or a `LazyVGrid`.
protocol Win32VirtualScrollContent {}
extension LazyVStack: Win32VirtualScrollContent {}
extension LazyVGrid: Win32VirtualScrollContent {}

/// A view a horizontal `ScrollView` can show in virtual mode when it is the
/// whole content (#287): a `LazyHStack` or a `LazyHGrid`.
protocol Win32HorizontalVirtualScrollContent {}
extension LazyHStack: Win32HorizontalVirtualScrollContent {}
extension LazyHGrid: Win32HorizontalVirtualScrollContent {}

/// Told by an enclosing `ScrollView` when its visible area may have moved
/// over the content (#287): after a scroll, a resize or a layout.
protocol Win32ViewportObserver: AnyObject {
    func viewportChanged()
}

private struct WeakViewportObserver {
    weak var observer: Win32ViewportObserver?
}

final class ScrollViewState {
    /// The content; nil while it is being rendered.
    var child: HWND?
    var contentWidth: Int32 = 0
    /// The content's height. A lazy stack in the content changes it as its
    /// rows are measured (through natural-size propagation).
    var contentHeight: Int32 = 0
    /// The content's natural height; `contentHeight` is its height at the
    /// visible width, taller when text in it wraps (#342).
    var naturalContentHeight: Int32?
    /// Along a scrolling axis the content keeps its own size, at the leading
    /// edge; otherwise it fills the visible width.
    let scrollsHorizontally: Bool
    /// False for a horizontal-only ScrollView: it never scrolls vertically.
    let scrollsVertically: Bool
    var scrollY: Int32 = 0
    /// The horizontal offset, when it scrolls horizontally.
    var scrollX: Int32 = 0
    /// A horizontal offset to restore, as `requestedY`.
    var requestedX: Int32?
    /// Called with the new horizontal offset when the user scrolls.
    var onUserScrollX: ((Int32) -> Void)?
    /// An offset to restore (#220): applied, clamped to the content, on
    /// every resize until the user scrolls, so an early small layout
    /// doesn't cut it short.
    var requestedY: Int32?
    /// Called with the new offset, in pixels, when the user scrolls.
    var onUserScroll: ((Int32) -> Void)?
    /// Lazy stacks in the content (#287), told about the viewport.
    private var viewportObservers: [WeakViewportObserver] = []
    /// Virtual mode (#287): the content is exactly a lazy stack. Its window
    /// fills the visible area and never moves; `scrollY` is only a number,
    /// and the stack places its rows relative to it. A window can't sit
    /// more than 32,767 px from its parent, so a long list can't be one
    /// window scrolled by moving it.
    weak var virtualContent: Win32LazyStackState?
    /// How far a lazy stack adopted in the content moved its visible rows
    /// (#287): added to the offset this new scroll view restores, so the
    /// rows stay in place.
    var anchorShift: Int32 = 0
    /// The same along x, for a horizontal lazy stack.
    var anchorShiftX: Int32 = 0
    var isVirtual: Bool { virtualContent != nil }
    /// Tall mode (#292): non-virtual content taller than
    /// `win32MaxScrollContentHeight`. Windows in it keep logical positions
    /// apart from actual ones (`Win32TallScrollContent.swift`). Once on, it
    /// stays on: the placement is right at any height.
    private(set) var isTall = false
    /// Wide mode (#435): the same along x, for non-virtual content wider
    /// than `win32MaxScrollContentHeight` in a horizontal ScrollView.
    private(set) var isWide = false
    /// Where the content's windows are in tall or wide mode.
    let tallTable = Win32TallTable()

    /// Turn tall or wide mode on once the content is past the limit.
    func updateTallMode() {
        guard !isVirtual else { return }
        let wasLarge = isTall || isWide
        if !isTall, contentHeight > win32MaxScrollContentHeight { isTall = true }
        if !isWide, scrollsHorizontally, contentWidth > win32MaxScrollContentHeight { isWide = true }
        if !wasLarge, isTall || isWide { win32TallScrollViewCount += 1 }
    }

    /// Called when the ScrollView's window is destroyed.
    func endTallMode() {
        guard isTall || isWide else { return }
        isTall = false
        isWide = false
        win32TallScrollViewCount -= 1
    }

    init(scrollsHorizontally: Bool, scrollsVertically: Bool = true) {
        self.scrollsHorizontally = scrollsHorizontally
        self.scrollsVertically = scrollsVertically
    }

    func addViewportObserver(_ observer: Win32ViewportObserver) {
        viewportObservers.removeAll { $0.observer == nil }
        viewportObservers.append(WeakViewportObserver(observer: observer))
    }

    func notifyViewport() {
        viewportObservers.removeAll { $0.observer == nil }
        for entry in viewportObservers { entry.observer?.viewportChanged() }
    }
}

/// The tallest content a ScrollView scrolls by moving one window: Windows
/// keeps a child window's position within 16 bits of its parent's origin
/// (-32768...32767 px). Taller non-virtual content scrolls in tall mode
/// (#292, `Win32TallScrollContent.swift`), also past the 65,535 px Windows
/// allows a window (#436). Virtual mode (a lazy stack or grid
/// as the whole content, and `List`) has no such limit.
let win32MaxScrollContentHeight: Int32 = 32767

/// The state of `hwnd` when it is a ScrollView's window.
func winScrollViewState(of hwnd: HWND) -> ScrollViewState? {
    var cls = [WCHAR](repeating: 0, count: 64)
    GetClassNameW(hwnd, &cls, 64)
    guard String(decodingCString: cls, as: UTF16.self) == "SwiftUIScrollView" else { return nil }
    let userData = win32_GetWindowLongPtrW(hwnd, GWLP_USERDATA)
    guard userData != 0 else { return nil }
    return Unmanaged<ScrollViewState>.fromOpaque(
        UnsafeMutableRawPointer(bitPattern: Int(userData))!
    ).takeUnretainedValue()
}

/// Move a ScrollView's content by `delta` pixels without the user
/// scrolling: a lazy stack keeps the first visible row in place when rows
/// above it are measured (#287). Not while a kept offset is being restored.
func winScrollViewShiftOffset(_ hwnd: HWND, by delta: Int32, along axis: Axis = .vertical) {
    guard delta != 0, let state = winScrollViewState(of: hwnd) else { return }
    // The stack that asked lays its rows out again itself.
    if axis == .vertical {
        guard state.requestedY == nil else { return }
        winScrollViewScroll(hwnd, state: state, to: state.scrollY + delta, notify: false)
    } else {
        guard state.requestedX == nil else { return }
        winScrollViewScrollX(hwnd, state: state, to: state.scrollX + delta, notify: false)
    }
}

/// Scroll a ScrollView to `y` pixels of its content, clamped: move the
/// content (or, in virtual mode, only the number), update the scroll bar
/// and the kept offset, and tell the lazy stacks in it. `y` is 32-bit:
/// not limited to the 16 bits a scroll message carries.
func winScrollViewScroll(_ hwnd: HWND, state: ScrollViewState, to y: Int32, notify: Bool = true) {
    guard let child = state.child else { return }
    var rect = RECT()
    GetClientRect(hwnd, &rect)
    let maxScroll = max(0, state.contentHeight - (rect.bottom - rect.top))
    let newPos = min(max(y, 0), maxScroll)
    guard newPos != state.scrollY else { return }
    state.scrollY = newPos
    state.onUserScroll?(newPos)
    if !state.isVirtual {
        SetWindowPos(child, nil, -state.scrollX, -newPos, 0, 0, UINT(SWP_NOZORDER | SWP_NOSIZE | SWP_NOACTIVATE))
    }
    var si = SCROLLINFO()
    si.cbSize = UINT(MemoryLayout<SCROLLINFO>.size)
    si.fMask = UINT(SIF_POS)
    si.nPos = newPos
    SetScrollInfo(hwnd, INT(SB_VERT), &si, true)
    if notify { state.notifyViewport() }
}

private func updateScrollRange(_ hwnd: HWND, state: ScrollViewState) {
    var rect = RECT()
    GetClientRect(hwnd, &rect)
    let visibleH = rect.bottom - rect.top

    // Only the axes it scrolls on: setting a range on the other would add
    // a scroll bar the window doesn't have.
    if state.scrollsVertically {
        var si = SCROLLINFO()
        si.cbSize = UINT(MemoryLayout<SCROLLINFO>.size)
        si.fMask = UINT(SIF_RANGE | SIF_PAGE)
        si.nMin = 0
        si.nMax = state.contentHeight - 1
        si.nPage = UINT(visibleH)
        SetScrollInfo(hwnd, INT(SB_VERT), &si, true)
    }
    if state.scrollsHorizontally {
        var si = SCROLLINFO()
        si.cbSize = UINT(MemoryLayout<SCROLLINFO>.size)
        si.fMask = UINT(SIF_RANGE | SIF_PAGE)
        si.nMin = 0
        si.nMax = state.contentWidth - 1
        si.nPage = UINT(rect.right - rect.left)
        SetScrollInfo(hwnd, INT(SB_HORZ), &si, true)
    }
}

/// Scroll a ScrollView horizontally to `x` pixels of its content, clamped:
/// move the content, update the scroll bar and the kept offset.
func winScrollViewScrollX(_ hwnd: HWND, state: ScrollViewState, to x: Int32, notify: Bool = true) {
    guard state.scrollsHorizontally, let child = state.child else { return }
    var rect = RECT()
    GetClientRect(hwnd, &rect)
    let maxScroll = max(0, state.contentWidth - (rect.right - rect.left))
    let newPos = min(max(x, 0), maxScroll)
    state.requestedX = nil
    guard newPos != state.scrollX else { return }
    state.scrollX = newPos
    state.onUserScrollX?(newPos)
    if !state.isVirtual {
        SetWindowPos(child, nil, -newPos, -state.scrollY, 0, 0, UINT(SWP_NOZORDER | SWP_NOSIZE | SWP_NOACTIVATE))
    }
    var si = SCROLLINFO()
    si.cbSize = UINT(MemoryLayout<SCROLLINFO>.size)
    si.fMask = UINT(SIF_POS)
    si.nPos = newPos
    SetScrollInfo(hwnd, INT(SB_HORZ), &si, true)
    if notify { state.notifyViewport() }
}

private let scrollViewClassName: UnsafePointer<WCHAR> = {
    "SwiftUIScrollView".withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}()

private var scrollViewClassRegistered = false

private func registerScrollViewClassIfNeeded(hInstance: HINSTANCE) {
    guard !scrollViewClassRegistered else { return }
    scrollViewClassRegistered = true

    var wc = WNDCLASSEXW()
    wc.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
    wc.style = UINT(CS_HREDRAW | CS_VREDRAW)
    wc.lpfnWndProc = scrollViewWndProc
    wc.hInstance = hInstance
    wc.hbrBackground = GetSysColorBrush(COLOR_WINDOW)
    wc.lpszClassName = scrollViewClassName
    win32ScrollViewClassAtom = RegisterClassExW(&wc)
}

private let scrollViewWndProc: WNDPROC = { (hwnd, uMsg, wParam, lParam) in
    switch uMsg {
    case UINT(WM_SIZE):
        let userData = win32_GetWindowLongPtrW(hwnd!, GWLP_USERDATA)
        if userData != 0 {
            let state = Unmanaged<ScrollViewState>.fromOpaque(
                UnsafeMutableRawPointer(bitPattern: Int(userData))!
            ).takeUnretainedValue()
            guard let child = state.child else { return 0 }
            var rect = RECT()
            GetClientRect(hwnd, &rect)
            let visibleW = rect.right - rect.left
            // The child keeps its natural height. It fills the visible width
            // unless the view also scrolls horizontally, where it keeps its
            // natural width at the leading edge, as in SwiftUI.
            let childW = state.scrollsHorizontally ? state.contentWidth : visibleW
            // Content as tall as it is at that width: wrapping text grows
            // it (#342).
            if !state.isVirtual, !state.scrollsHorizontally {
                let natural = state.naturalContentHeight ?? state.contentHeight
                state.naturalContentHeight = natural
                state.contentHeight = win32HeightForWidth(child, childW,
                                                          natural: (state.contentWidth, natural))
                state.updateTallMode()
            }
            let maxScroll = state.scrollsVertically
                ? max(0, state.contentHeight - (rect.bottom - rect.top)) : 0
            var setPosition = state.requestedY != nil
            if let requested = state.requestedY {
                state.scrollY = min(max(requested, 0), maxScroll)
            } else if state.scrollY > maxScroll {
                // The content got shorter (a lazy stack's rows measured).
                state.scrollY = maxScroll
                setPosition = true
            }
            // The horizontal offset, the same way.
            let maxScrollX = state.scrollsHorizontally ? max(0, state.contentWidth - visibleW) : 0
            var setPositionX = state.requestedX != nil
            if let requested = state.requestedX {
                state.scrollX = min(max(requested, 0), maxScrollX)
            } else if state.scrollX > maxScrollX {
                state.scrollX = maxScrollX
                setPositionX = true
            }
            if state.isVirtual {
                // The stack fills the visible area and places its rows
                // relative to `scrollY` itself.
                SetWindowPos(child, nil, 0, 0, visibleW, rect.bottom - rect.top, UINT(SWP_NOZORDER))
            } else {
                SetWindowPos(child, nil, -state.scrollX, -state.scrollY, childW, state.contentHeight, UINT(SWP_NOZORDER))
            }
            updateScrollRange(hwnd!, state: state)
            if setPositionX {
                var si = SCROLLINFO()
                si.cbSize = UINT(MemoryLayout<SCROLLINFO>.size)
                si.fMask = UINT(SIF_POS)
                si.nPos = state.scrollX
                SetScrollInfo(hwnd, INT(SB_HORZ), &si, true)
            }
            if setPosition {
                var si = SCROLLINFO()
                si.cbSize = UINT(MemoryLayout<SCROLLINFO>.size)
                si.fMask = UINT(SIF_POS)
                si.nPos = state.scrollY
                SetScrollInfo(hwnd, INT(SB_VERT), &si, true)
            }
            state.notifyViewport()
        }
        return 0

    case UINT(WM_VSCROLL):
        let userData = win32_GetWindowLongPtrW(hwnd!, GWLP_USERDATA)
        guard userData != 0 else { return DefWindowProcW(hwnd, uMsg, wParam, lParam) }
        let state = Unmanaged<ScrollViewState>.fromOpaque(
            UnsafeMutableRawPointer(bitPattern: Int(userData))!
        ).takeUnretainedValue()
        guard let child = state.child else { return 0 }

        var rect = RECT()
        GetClientRect(hwnd, &rect)
        let visibleH = rect.bottom - rect.top
        let maxScroll = max(0, state.contentHeight - visibleH)

        let action = Int32(win32_LOWORD(DWORD_PTR(wParam)))
        var newPos = state.scrollY
        switch action {
        case SB_LINEUP:    newPos -= px(20, for: hwnd!)
        case SB_LINEDOWN:  newPos += px(20, for: hwnd!)
        case SB_PAGEUP:    newPos -= visibleH
        case SB_PAGEDOWN:  newPos += visibleH
        case SB_TOP:       newPos = 0
        case SB_BOTTOM:    newPos = maxScroll
        case SB_THUMBTRACK, SB_THUMBPOSITION:
            newPos = Int32(win32_HIWORD(DWORD_PTR(wParam)))
            // HIWORD holds only 16 bits: a drag past 65535 px (a long lazy
            // stack) reads the 32-bit track position it truncates.
            var si = SCROLLINFO()
            si.cbSize = UINT(MemoryLayout<SCROLLINFO>.size)
            si.fMask = UINT(SIF_TRACKPOS)
            if GetScrollInfo(hwnd, INT(SB_VERT), &si), si.nTrackPos > 0xFFFF,
               si.nTrackPos & 0xFFFF == newPos {
                newPos = si.nTrackPos
            }
        default: break
        }

        newPos = min(max(newPos, 0), maxScroll)
        state.requestedY = nil
        if newPos != state.scrollY {
            state.scrollY = newPos
            state.onUserScroll?(newPos)
            if !state.isVirtual {
                SetWindowPos(child, nil, -state.scrollX, -newPos, 0, 0,
                             UINT(SWP_NOZORDER | SWP_NOSIZE | SWP_NOACTIVATE))
            }
            var si = SCROLLINFO()
            si.cbSize = UINT(MemoryLayout<SCROLLINFO>.size)
            si.fMask = UINT(SIF_POS)
            si.nPos = newPos
            SetScrollInfo(hwnd, INT(SB_VERT), &si, true)
            state.notifyViewport()
        }
        return 0
    case UINT(WM_MOUSEWHEEL):
        // Forward mouse wheel to scroll
        let userData = win32_GetWindowLongPtrW(hwnd!, GWLP_USERDATA)
        guard userData != 0 else { return DefWindowProcW(hwnd, uMsg, wParam, lParam) }
        let state = Unmanaged<ScrollViewState>.fromOpaque(
            UnsafeMutableRawPointer(bitPattern: Int(userData))!
        ).takeUnretainedValue()
        let delta = Int16(bitPattern: UInt16(win32_HIWORD(DWORD_PTR(wParam))))
        let steps = abs(Int32(delta)) / 120
        // Shift+wheel, or the wheel over a horizontal-only ScrollView,
        // scrolls horizontally.
        let shift = Int32(win32_LOWORD(DWORD_PTR(wParam))) & Int32(MK_SHIFT) != 0
        if state.scrollsHorizontally && (shift || !state.scrollsVertically) {
            let amount: WPARAM = delta > 0 ? WPARAM(SB_LINELEFT) : WPARAM(SB_LINERIGHT)
            for _ in 0..<max(steps, 1) { SendMessageW(hwnd, UINT(WM_HSCROLL), amount, 0) }
            return 0
        }
        guard state.scrollsVertically else { return 0 }
        let scrollAmount: WPARAM = delta > 0 ? WPARAM(SB_LINEUP) : WPARAM(SB_LINEDOWN)
        for _ in 0..<max(steps, 1) {
            SendMessageW(hwnd, UINT(WM_VSCROLL), scrollAmount, 0)
        }
        return 0

    case UINT(WM_MOUSEHWHEEL):
        // A tilt wheel or a touchpad's sideways swipe.
        let userData = win32_GetWindowLongPtrW(hwnd!, GWLP_USERDATA)
        guard userData != 0 else { return DefWindowProcW(hwnd, uMsg, wParam, lParam) }
        let delta = Int16(bitPattern: UInt16(win32_HIWORD(DWORD_PTR(wParam))))
        let amount: WPARAM = delta > 0 ? WPARAM(SB_LINERIGHT) : WPARAM(SB_LINELEFT)
        for _ in 0..<max(abs(Int32(delta)) / 120, 1) {
            SendMessageW(hwnd, UINT(WM_HSCROLL), amount, 0)
        }
        return 0

    case UINT(WM_HSCROLL):
        let userData = win32_GetWindowLongPtrW(hwnd!, GWLP_USERDATA)
        guard userData != 0 else { return DefWindowProcW(hwnd, uMsg, wParam, lParam) }
        let state = Unmanaged<ScrollViewState>.fromOpaque(
            UnsafeMutableRawPointer(bitPattern: Int(userData))!
        ).takeUnretainedValue()
        guard state.scrollsHorizontally else { return 0 }
        var rect = RECT()
        GetClientRect(hwnd, &rect)
        let visibleW = rect.right - rect.left
        var newPos = state.scrollX
        switch Int32(win32_LOWORD(DWORD_PTR(wParam))) {
        case SB_LINELEFT:  newPos -= px(20, for: hwnd!)
        case SB_LINERIGHT: newPos += px(20, for: hwnd!)
        case SB_PAGELEFT:  newPos -= visibleW
        case SB_PAGERIGHT: newPos += visibleW
        case SB_LEFT:      newPos = 0
        case SB_RIGHT:     newPos = state.contentWidth
        case SB_THUMBTRACK, SB_THUMBPOSITION:
            // The 32-bit track position: HIWORD holds only 16 bits.
            var si = SCROLLINFO()
            si.cbSize = UINT(MemoryLayout<SCROLLINFO>.size)
            si.fMask = UINT(SIF_TRACKPOS)
            newPos = GetScrollInfo(hwnd, INT(SB_HORZ), &si)
                ? si.nTrackPos : Int32(win32_HIWORD(DWORD_PTR(wParam)))
        default: break
        }
        winScrollViewScrollX(hwnd!, state: state, to: newPos)
        return 0

    case UINT(WM_COMMAND):
        if lParam != 0, let childHwnd = HWND(bitPattern: Int(lParam)) {
            SendMessageW(childHwnd, uMsg, wParam, lParam)
        }
        if let root = findRootWindow(from: hwnd!) as HWND? {
            return SendMessageW(root, uMsg, wParam, lParam)
        }
        return 0

    case UINT(WM_CTLCOLORSTATIC), UINT(WM_CTLCOLORBTN):
        if let parent = GetParent(hwnd!) {
            return SendMessageW(parent, uMsg, wParam, lParam)
        }
        let hdc = HDC(bitPattern: Int(bitPattern: UInt(wParam)))
        SetBkMode(hdc, TRANSPARENT)
        return LRESULT(Int(bitPattern: GetSysColorBrush(COLOR_WINDOW)))

    // The viewport past short content shows what is behind the ScrollView
    // (an ancestor's `.background`), not the class's window brush (#310).
    case UINT(WM_ERASEBKGND):
        return eraseWithInheritedBackground(hwnd: hwnd!, wParam: wParam)

    case UINT(WM_NCDESTROY):
        let userData = win32_GetWindowLongPtrW(hwnd!, GWLP_USERDATA)
        if userData != 0 {
            let state = Unmanaged<ScrollViewState>.fromOpaque(
                UnsafeMutableRawPointer(bitPattern: Int(userData))!
            )
            state.takeUnretainedValue().endTallMode()
            state.release()
        }
        return DefWindowProcW(hwnd, uMsg, wParam, lParam)

    default:
        return DefWindowProcW(hwnd, uMsg, wParam, lParam)
    }
}

extension List: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        // Content that scrolls itself (e.g. OutlineGroup's native tree
        // control) is rendered directly — wrapping it in another
        // ScrollView would double-scroll it and collapse it to its
        // content width. Everything else gets the default scroll wrapper.
        if let selfScrolling = content as? WinSelfScrollingContent {
            // An OutlineGroup's tree reads its data and calls its closures.
            return win32TrackOwnReads { selfScrolling.winSelfScrollingWidget(in: context) }
        }
        // A List is always lazy, as in SwiftUI: it renders as a LazyVStack
        // that is a ScrollView's whole content, so rows are built as they
        // scroll into view (#287). Rows are leading-aligned across the full
        // width, unlike plain ScrollView content (centered).
        let scrollView = ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 0) { content }
        }
        // As SwiftUI's List, it keeps its scroll offset when rows are
        // inserted above the visible ones (#287).
        return win32RenderingListStack { winRenderView(scrollView, in: context) }
    }
}

/// Map SF Symbol names to Win32 stock icon resource IDs.
/// Returns nil for unknown names so the caller can fall back to text.
private func winSystemIconID(_ name: String) -> LPCWSTR? {
    switch name {
    case "info.circle", "info", "info.circle.fill":
        return win32_MAKEINTRESOURCEW(32516) // OIC_INFORMATION
    case "exclamationmark.triangle", "exclamationmark.triangle.fill", "warning":
        return win32_MAKEINTRESOURCEW(32515) // OIC_WARNING
    case "xmark.circle", "xmark.circle.fill", "xmark.octagon", "error":
        return win32_MAKEINTRESOURCEW(32513) // OIC_ERROR
    case "questionmark.circle", "questionmark.circle.fill", "questionmark":
        return win32_MAKEINTRESOURCEW(32514) // OIC_QUES
    case "shield", "shield.fill", "lock", "lock.fill":
        return win32_MAKEINTRESOURCEW(32518) // OIC_SHIELD
    case "app", "app.fill", "macwindow":
        return win32_MAKEINTRESOURCEW(32512) // IDI_APPLICATION
    default:
        return nil
    }
}

/// Subclass proc that frees an owned HBITMAP on window destruction.
private let imageBitmapCleanupProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    if uMsg == UINT(WM_NCDESTROY) {
        if dwRefData != 0, let handle = UnsafeMutableRawPointer(bitPattern: UInt(dwRefData)) {
            DeleteObject(handle.assumingMemoryBound(to: HBITMAP__.self))
        }
        RemoveWindowSubclass(hwnd, imageBitmapCleanupProc, uIdSubclass)
    }
    return DefSubclassProc(hwnd, uMsg, wParam, lParam)
}

/// Subclass proc for `.resizable()` file images.  Paints the stored HBITMAP
/// stretched to the control's client rect on each `WM_PAINT`, so the image
/// scales as `FrameView` resizes its child HWND via `SetWindowPos`.  Frees
/// the HBITMAP on destruction (same ownership model as
/// `imageBitmapCleanupProc`, but we own the bitmap via `dwRefData` rather
/// than via `STM_SETIMAGE`).
private let stretchBitmapPaintProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    switch uMsg {
    case UINT(WM_PAINT):
        guard dwRefData != 0,
              let hbPtr = UnsafeMutableRawPointer(bitPattern: UInt(dwRefData)) else {
            return DefSubclassProc(hwnd, uMsg, wParam, lParam)
        }
        let hBitmap = hbPtr.assumingMemoryBound(to: HBITMAP__.self)

        var ps = PAINTSTRUCT()
        let hdc = BeginPaint(hwnd, &ps)
        defer { EndPaint(hwnd, &ps) }

        var clientRect = RECT()
        GetClientRect(hwnd, &clientRect)
        let destW = clientRect.right - clientRect.left
        let destH = clientRect.bottom - clientRect.top

        var bm = BITMAP()
        GetObjectW(hBitmap, Int32(MemoryLayout<BITMAP>.size), &bm)

        let memDC = CreateCompatibleDC(hdc)
        defer { DeleteDC(memDC) }
        let oldBmp = SelectObject(memDC, hBitmap)
        defer { _ = SelectObject(memDC, oldBmp) }

        // HALFTONE gives smoother downscaling for photos than COLORONCOLOR.
        // Per the Win32 docs, HALFTONE requires SetBrushOrgEx after
        // SetStretchBltMode to define the brush origin for dithering.
        SetStretchBltMode(hdc, HALFTONE)
        SetBrushOrgEx(hdc, 0, 0, nil)
        StretchBlt(hdc, 0, 0, destW, destH,
                   memDC, 0, 0, bm.bmWidth, bm.bmHeight, DWORD(SRCCOPY))
        return 0

    case UINT(WM_ERASEBKGND):
        // Suppress default erase — StretchBlt covers the full client rect.
        return 1

    case UINT(WM_SIZE):
        // FrameView's SetWindowPos sends WM_SIZE; force a repaint so the
        // bitmap stretches to the new allocation.
        InvalidateRect(hwnd, nil, false)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    case UINT(WM_NCDESTROY):
        if dwRefData != 0, let handle = UnsafeMutableRawPointer(bitPattern: UInt(dwRefData)) {
            DeleteObject(handle.assumingMemoryBound(to: HBITMAP__.self))
        }
        RemoveWindowSubclass(hwnd, stretchBitmapPaintProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

extension Image: WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        switch source {
        case .systemName(let name):
            // SF→Material compatibility: if the SF name maps to a Material
            // Symbol, render via the bundled Material Symbols Rounded font
            // so cross-platform code using `Image(systemName:)` sees real
            // icons on Windows. Otherwise fall back to stock icons / text.
            // A symbol spaces like text in a stack, as in SwiftUI.
            let hwnd: HWND?
            if let materialName = SFSymbolCompatibility.materialName(for: name) {
                // A `.fill` name draws in the filled companion font.
                hwnd = winCreateMaterialSymbol(name: materialName, scale: scale,
                                               filled: SFSymbolCompatibility.isFilled(name), in: context)
            } else {
                hwnd = winCreateSystemIcon(name: name, in: context)
            }
            if let hwnd { win32MarkTextSpacingEdge(hwnd) }
            return hwnd
        case .filePath(let path):
            return winCreateFileImage(path: path, in: context)
        case .materialSymbol(let name):
            return winCreateMaterialSymbol(name: name, scale: scale, in: context)
        case .decoded:
            // TODO(Image-decoded, Win32): build a WIC/DIB bitmap from the pixel
            // buffer and paint it (see winCreateFileImage). Placeholder glyph
            // until the Win32 backend gets a platform pass; GTK4 is the verified
            // reference.
            return winCreateMaterialSymbol(name: "broken_image", scale: scale, in: context)
        }
    }

    /// Render a Material Symbols glyph as a STATIC control containing the
    /// icon's PUA Unicode character, drawn with the bundled "Material
    /// Symbols Rounded" font. GDI doesn't apply OpenType ligatures, so we
    /// look the name up in `MaterialSymbolsCodepoints` and emit the raw
    /// codepoint — a missing name renders as the `help_outline` glyph.
    private func winCreateMaterialSymbol(name: String,
                                         scale: ImageScale,
                                         filled: Bool = false,
                                         in context: RenderContext) -> HWND? {
        let codepoint = MaterialSymbolsCodepoints.codepoint(for: name)
            ?? MaterialSymbolsCodepoints.missingGlyphCodepoint
        guard let scalar = Unicode.Scalar(codepoint) else {
            return winCreateSystemIcon(name: name, in: context)
        }
        let glyph = String(scalar)

        // Use the image scale's point size as the glyph size; matches
        // GTK4's `gtkRenderMaterialSymbolLabel` sizing so cross-platform
        // `.imageScale(.large)` produces visually comparable glyphs.
        let dpiScale = dpiScaleFactor(for: context.parent)
        let pixelHeight = Int32(Double(scale.pointSize) * dpiScale)
        win32RegisterBundledIconFont()
        let hfont = createMaterialSymbolsFont(pixelHeight: pixelHeight, filled: filled)

        // Box must track the DPI-scaled font height or the glyph is cropped.
        let size = materialSymbolBoxSize(pixelHeight: pixelHeight, for: context.parent)
        // SS_CENTER | SS_CENTERIMAGE center the glyph within its box so the
        // icon sits centered rather than top-left.
        let hwnd = glyph.withCString(encodedAs: UTF16.self) { wstr in
            win32_CreateChildWindow(
                win32_WC_STATIC(), wstr,
                DWORD(SS_CENTER | SS_CENTERIMAGE | SS_NOTIFY | SS_NOPREFIX),
                0, 0, size, size,
                context.parent, nil, context.hInstance
            )
        }

        if let hwnd = hwnd, let hfont = hfont {
            SendMessageW(hwnd, UINT(WM_SETFONT),
                         WPARAM(UInt(bitPattern: hfont)), 1)
            // Keep this icon in the Material Symbols family under an
            // enclosing `.font()`, which then sets only its size; record the
            // image scale relative to .medium (see applyFontRecursively).
            let ratio = Double(scale.pointSize) / Double(ImageScale.medium.pointSize)
            SetPropW(hwnd, iconFontLockedPropName, HANDLE(bitPattern: Int((ratio * 1000).rounded())))
            let info = FontCleanupInfo(hfont: hfont)
            let ptr = Unmanaged.passRetained(info).toOpaque()
            SetWindowSubclass(hwnd, fontCleanupProc, iconFontCleanupSubclassID,
                              DWORD_PTR(UInt(bitPattern: ptr)))
            win32FitSymbolBoxToGlyph(hwnd)
        }
        return hwnd
    }

    private func winCreateSystemIcon(name: String, in context: RenderContext) -> HWND? {
        // Icon size is in points; load the stock icon at the scaled size so it stays crisp.
        let size = px(Double(scale.pointSize), for: context.parent)

        // Try to load a known stock icon; unknown names get text fallback
        var hIcon: UnsafeMutableRawPointer? = nil
        if let iconID = winSystemIconID(name) {
            hIcon = LoadImageW(
                nil, iconID,
                UINT(IMAGE_ICON),
                size, size,
                UINT(LR_SHARED)
            )
        }

        guard let hIcon = hIcon else {
            // Fallback to text label showing the requested symbol name
            let fallback = "[\(name)]"
            let measured = measureText(fallback, hwnd: context.parent)
            return withBodyFont(fallback.withCString(encodedAs: UTF16.self) { wstr in
                win32_CreateChildWindow(
                    win32_WC_STATIC(), wstr,
                    DWORD(SS_LEFTNOWORDWRAP | SS_NOTIFY | SS_NOPREFIX),
                    0, 0, measured.width + px(4, for: context.parent), measured.height + px(2, for: context.parent),
                    context.parent, nil, context.hInstance
                )
            })
        }

        // Wrap in fixed-size container to prevent layout stretch
        registerStackClassIfNeeded(hInstance: context.hInstance)
        let container = CreateWindowExW(
            0, stackContainerClassName, nil,
            DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
            0, 0, size, size,
            context.parent, nil, context.hInstance, nil
        )
        guard let container = container else { return nil }

        let iconHwnd = win32_CreateChildWindow(
            win32_WC_STATIC(), nil,
            DWORD(SS_ICON | SS_REALSIZECONTROL | SS_NOTIFY),
            0, 0, size, size,
            container, nil, context.hInstance
        )

        if let iconHwnd = iconHwnd {
            SendMessageW(iconHwnd, UINT(STM_SETICON),
                         WPARAM(UInt(bitPattern: hIcon.assumingMemoryBound(to: HICON__.self))), 0)
        }

        return container
    }

    private func winCreateFileImage(path: String, in context: RenderContext) -> HWND? {
        // Try WIC first (supports PNG, JPEG, BMP, GIF, TIFF)
        if let imageData = D2DRenderer.shared.loadImageFile(path),
           let hBitmap = D2DRenderer.shared.createHBitmap(
               pixels: imageData.pixels, width: imageData.width, height: imageData.height) {
            free(imageData.pixels)

            let displayW = Int32(imageData.width)
            let displayH = Int32(imageData.height)
            return createBitmapHWND(hBitmap, width: displayW, height: displayH, in: context)
        }

        // Fallback: try Win32 LoadImageW for BMP/ICO
        let loadedHandle = path.withCString(encodedAs: UTF16.self) { wstr in
            LoadImageW(nil, wstr, UINT(IMAGE_BITMAP), 0, 0, UINT(LR_LOADFROMFILE))
        }

        if let loadedHandle = loadedHandle {
            let hBitmap = loadedHandle.assumingMemoryBound(to: HBITMAP__.self)
            var bm = BITMAP()
            GetObjectW(hBitmap, Int32(MemoryLayout<BITMAP>.size), &bm)
            return createBitmapHWND(hBitmap, width: bm.bmWidth, height: bm.bmHeight, in: context)
        }

        // Final fallback: text label
        let fallback = "[img: \(path)]"
        let measured = measureText(fallback, hwnd: context.parent)
        return withBodyFont(fallback.withCString(encodedAs: UTF16.self) { wstr in
            win32_CreateChildWindow(
                win32_WC_STATIC(), wstr,
                DWORD(SS_LEFTNOWORDWRAP | SS_NOTIFY | SS_NOPREFIX),
                0, 0, measured.width + px(4, for: context.parent), measured.height + px(2, for: context.parent),
                context.parent, nil, context.hInstance
            )
        })
    }

    /// Create the STATIC control that hosts a loaded bitmap.  Branches on
    /// `isResizable`: non-resizable uses `SS_BITMAP | SS_REALSIZECONTROL`
    /// for natural-size rendering; resizable uses a custom subclass that
    /// `StretchBlt`s the bitmap to the client rect on each paint, so the
    /// image scales as `FrameView` resizes its allocation.
    private func createBitmapHWND(_ hBitmap: UnsafeMutablePointer<HBITMAP__>,
                                  width: Int32, height: Int32,
                                  in context: RenderContext) -> HWND? {
        let bitmapHandle = OpaquePointer(hBitmap)
        let refData = DWORD_PTR(UInt(bitPattern: bitmapHandle))

        if isResizable {
            // Plain STATIC (no SS_BITMAP).  The subclass owns the HBITMAP
            // via dwRefData and paints it via StretchBlt each frame.
            let hwnd = win32_CreateChildWindow(
                win32_WC_STATIC(), nil,
                DWORD(SS_NOTIFY),
                0, 0, width, height,
                context.parent, nil, context.hInstance
            )
            if let hwnd = hwnd {
                SetWindowSubclass(hwnd, stretchBitmapPaintProc, 46, refData)
            }
            return hwnd
        } else {
            // SS_BITMAP + SS_REALSIZECONTROL keeps the bitmap at natural size.
            let hwnd = win32_CreateChildWindow(
                win32_WC_STATIC(), nil,
                DWORD(SS_BITMAP | SS_REALSIZECONTROL | SS_NOTIFY),
                0, 0, width, height,
                context.parent, nil, context.hInstance
            )
            if let hwnd = hwnd {
                SendMessageW(hwnd, UINT(STM_SETIMAGE), WPARAM(IMAGE_BITMAP),
                             LPARAM(Int(bitPattern: bitmapHandle)))
                SetWindowSubclass(hwnd, imageBitmapCleanupProc, 46, refData)
            }
            return hwnd
        }
    }
}

// MARK: - Phase 4A views

extension SecureField: WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        let currentText = text.wrappedValue
        let measured = measureText(currentText.isEmpty ? placeholder : currentText, hwnd: context.parent)

        let tfStyle = getCurrentEnvironment().textFieldStyle
        let borderStyle: Int32 = (tfStyle == .plain) ? 0 : WS_BORDER

        let hwnd = win32CreateEdit(
            text: currentText, style: DWORD(ES_PASSWORD | ES_AUTOHSCROLL | borderStyle | WS_TABSTOP),
            width: max(measured.width + px(16, for: context.parent), px(150, for: context.parent)),
            height: measured.height + px(8, for: context.parent), in: context)

        guard let hwnd = hwnd else { return nil }
        // Focus and selection find it again by identity (#291).
        win32KeyInput(hwnd, Self.self)
        assignOwnedFont(createHFont(for: .body, hwnd: hwnd), to: hwnd)
        markExpandWidth(hwnd)

        if !placeholder.isEmpty {
            placeholder.withCString(encodedAs: UTF16.self) { ptr in
                _ = SendMessageW(hwnd, UINT(EM_SETCUEBANNER), 1, LPARAM(Int(bitPattern: ptr)))
            }
        }

        let binding = text
        let handler = SubclassHandler(hwnd: hwnd)
        handler.onTextChanged = { (newValue: String) in
            if newValue != binding.wrappedValue { binding.wrappedValue = newValue }
        }

        // Wire up .onSubmit: intercept VK_RETURN and fire submitAction
        if let submitAction = getCurrentEnvironment().submitAction {
            let boundAction = bindActionToCurrentEnvironment(submitAction.handler)
            handler.onMessage = { uMsg, wParam, _ in
                if uMsg == UINT(WM_KEYDOWN), wParam == WPARAM(VK_RETURN) {
                    boundAction()
                    return 0
                }
                return nil
            }
        }

        let state = TextFieldState(handler: handler)
        let statePtr = Unmanaged.passRetained(state).toOpaque()
        SetWindowSubclass(hwnd, textFieldCleanupProc, 41, DWORD_PTR(UInt(bitPattern: statePtr)))
        installIMECompositionGuard(on: hwnd)

        return hwnd
    }
}

extension TextEditor: WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        let currentText = text.wrappedValue

        let tfStyle = getCurrentEnvironment().textFieldStyle
        let borderStyle: Int32 = (tfStyle == .plain) ? 0 : WS_BORDER

        let hwnd = win32CreateEdit(
            text: currentText,
            style: DWORD(ES_MULTILINE | ES_WANTRETURN | ES_AUTOVSCROLL | borderStyle | WS_VSCROLL | WS_TABSTOP),
            width: px(200, for: context.parent), height: px(100, for: context.parent), in: context)

        guard let hwnd = hwnd else { return nil }
        // Focus and selection find it again by identity (#291).
        win32KeyInput(hwnd, Self.self)
        assignOwnedFont(createHFont(for: .body, hwnd: hwnd), to: hwnd)

        let binding = text
        let handler = SubclassHandler(hwnd: hwnd)
        handler.onTextChanged = { newValue in
            if newValue != binding.wrappedValue { binding.wrappedValue = newValue }
        }
        let state = TextFieldState(handler: handler)
        let statePtr = Unmanaged.passRetained(state).toOpaque()
        SetWindowSubclass(hwnd, textFieldCleanupProc, 41, DWORD_PTR(UInt(bitPattern: statePtr)))
        installIMECompositionGuard(on: hwnd)

        return hwnd
    }
}

extension Stepper: WinRenderable {
    /// SwiftUI's `Stepper(_:value:in:step:)`: the label and a −/+ pair, with
    /// no value readout (RFC `docs/proposals/stepper-value-display.md`,
    /// option C). The button that can't move the value is disabled.
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        registerStackClassIfNeeded(hInstance: context.hInstance)

        let rowH = px(24, for: context.parent)
        let buttonW = px(24, for: context.parent)
        let container = CreateWindowExW(
            0, stackContainerClassName, nil,
            DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
            0, 0, px(200, for: context.parent), rowH,
            context.parent, nil, context.hInstance, nil
        )!

        // Label (omitted when empty, so the row is just the −/+ pair)
        var buttonsX: Int32 = 0
        if !label.isEmpty {
            let labelMeasured = measureText(label, hwnd: context.parent)
            _ = withBodyFont(label.withCString(encodedAs: UTF16.self) { wstr in
                win32_CreateChildWindow(
                    win32_WC_STATIC(), wstr, DWORD(SS_LEFTNOWORDWRAP | SS_NOTIFY | SS_NOPREFIX | SS_CENTERIMAGE),
                    0, 0, labelMeasured.width + px(4, for: context.parent), rowH,
                    container, nil, context.hInstance
                )
            })
            buttonsX = labelMeasured.width + px(8, for: context.parent)
        }

        func makeButton(_ title: String, x: Int32, id: WORD) -> HWND? {
            let hwnd = title.withCString(encodedAs: UTF16.self) { wstr in
                win32_CreateChildWindow(
                    win32_WC_BUTTON(), wstr, DWORD(BS_PUSHBUTTON),
                    x, 0, buttonW, rowH,
                    container, HMENU(bitPattern: UInt(id)), context.hInstance
                )
            }
            if let hwnd {
                SetWindowSubclass(hwnd, buttonCleanupProc, 0, DWORD_PTR(id))
                assignOwnedFont(createHFont(for: .body, hwnd: hwnd), to: hwnd)
            }
            return hwnd
        }
        let minusID = nextControlID()
        let minusHwnd = makeButton("-", x: buttonsX, id: minusID)
        let plusID = nextControlID()
        let plusHwnd = makeButton("+", x: buttonsX + buttonW + px(2, for: context.parent), id: plusID)

        let binding = value
        let stepVal = step
        let lo = range.lowerBound
        let hi = range.upperBound
        // Disable the direction that can't change the value. Only ever
        // disables here; a disabled ancestor (`.disabled`) is applied to the
        // whole tree after creation and can't be undone by a click, since a
        // disabled button can't be clicked.
        let updateEnabled = {
            let v = binding.wrappedValue
            if let minusHwnd { EnableWindow(minusHwnd, v > lo) }
            if let plusHwnd { EnableWindow(plusHwnd, v < hi) }
        }
        updateEnabled()
        registerCommandHandler(controlID: minusID) {
            let newVal = max(binding.wrappedValue - stepVal, lo)
            if newVal != binding.wrappedValue { binding.wrappedValue = newVal }
            updateEnabled()
        }
        registerCommandHandler(controlID: plusID) {
            let newVal = min(binding.wrappedValue + stepVal, hi)
            if newVal != binding.wrappedValue { binding.wrappedValue = newVal }
            updateEnabled()
        }

        let totalW = buttonsX + 2 * buttonW + px(2, for: context.parent)
        SetWindowPos(container, nil, 0, 0, totalW, rowH, UINT(SWP_NOZORDER | SWP_NOMOVE))
        // Its label is a static control, which paints the dialog gray unless
        // its parent answers WM_CTLCOLORSTATIC; this container's class
        // doesn't, so it takes the background around it like a stack's.
        SetWindowSubclass(container, inheritedBackgroundProc, 0, 0)

        win32KeyControl(container, Self.self)  // #291
        return container
    }
}

/// A plain container that shows the background around it: erases with
/// it, and passes its static and button children's color requests up, so
/// a BackgroundView ancestor's brush (or the window's) paints them.
private let inheritedBackgroundProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
    switch uMsg {
    case UINT(WM_ERASEBKGND):
        return eraseWithInheritedBackground(hwnd: hwnd!, wParam: wParam)
    case UINT(WM_CTLCOLORSTATIC), UINT(WM_CTLCOLORBTN):
        if let parent = GetParent(hwnd!) {
            return SendMessageW(parent, uMsg, wParam, lParam)
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    case UINT(WM_NCDESTROY):
        RemoveWindowSubclass(hwnd, inheritedBackgroundProc, 0)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

/// The unfilled part of a tinted bar. Without its visual style a bar paints it
/// in the window's color, which hides how full the bar is: mix in some of the
/// text's color, so it shows in every color scheme.
func win32TintedBarTrackColor() -> COLORREF {
    let face = GetSysColor(COLOR_BTNFACE), text = GetSysColor(COLOR_BTNTEXT)
    func mix(_ channel: (COLORREF) -> BYTE) -> BYTE {
        BYTE(Double(channel(face)) * 0.9 + Double(channel(text)) * 0.1)
    }
    return win32_RGB(mix(win32_GetRValue), mix(win32_GetGValue), mix(win32_GetBValue))
}

extension ProgressView: WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        let progressClass: [WCHAR] = Array("msctls_progress32".utf16) + [0]
        let hwnd = progressClass.withUnsafeBufferPointer { ptr in
            CreateWindowExW(0, ptr.baseAddress!, nil, DWORD(WS_CHILD | WS_VISIBLE),
                0, 0, px(200, for: context.parent), px(20, for: context.parent), context.parent, nil, context.hInstance, nil)
        }
        guard let hwnd = hwnd else { return nil }
        if let tint = getCurrentEnvironment().tint {
            // COLORREF has no alpha: blend a translucent tint with the track.
            let track = win32TintedBarTrackColor()
            func blend(_ channel: Double, over under: BYTE) -> BYTE {
                BYTE(channel * 255 * tint.alpha + Double(under) * (1 - tint.alpha))
            }
            win32_SetProgressBarColors(
                hwnd,
                win32_RGB(
                    blend(tint.red, over: win32_GetRValue(track)),
                    blend(tint.green, over: win32_GetGValue(track)),
                    blend(tint.blue, over: win32_GetBValue(track))),
                track)
        }
        if let val = value {
            SendMessageW(hwnd, UINT(PBM_SETRANGE32), 0, 1000)
            SendMessageW(hwnd, UINT(PBM_SETPOS), WPARAM(Int32((val / total) * 1000)), 0)
        } else {
            let style = win32_GetWindowLongPtrW(hwnd, GWL_STYLE)
            win32_SetWindowLongPtrW(hwnd, GWL_STYLE, style | LONG_PTR(PBS_MARQUEE))
            SendMessageW(hwnd, UINT(PBM_SETMARQUEE), 1, 30)
        }
        return hwnd
    }
}

extension Label: WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        let displayText: String
        if let icon = systemImage {
            displayText = "[\(icon)] \(title)"
        } else {
            displayText = title
        }
        let measured = measureText(displayText, hwnd: context.parent)
        return withBodyFont(displayText.withCString(encodedAs: UTF16.self) { wstr in
            win32_CreateChildWindow(
                win32_WC_STATIC(), wstr, DWORD(SS_LEFTNOWORDWRAP | SS_NOTIFY | SS_NOPREFIX),
                0, 0, measured.width + px(4, for: context.parent), measured.height + px(2, for: context.parent),
                context.parent, nil, context.hInstance
            )
        })
    }
}

extension Link: WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        let url = destination
        let hwnd = createNativeButton(title: title, action: {
            url.withCString(encodedAs: UTF16.self) { urlPtr in
                "open".withCString(encodedAs: UTF16.self) { verbPtr in
                    _ = ShellExecuteW(nil, verbPtr, urlPtr, nil, nil, SW_SHOWNORMAL)
                }
            }
        }, context: context)
        if let hwnd { win32KeyControl(hwnd, Self.self) }  // #291
        return hwnd
    }
}

// MARK: - Phase 4B: Lifecycle & container modifiers

extension OnAppearView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        guard let hwnd = winRenderView(content, in: context) else { return nil }
        let appearAction = bindActionToCurrentEnvironment(action)
        // Inside a host's pass, fire only when this view's identity is new
        // (#173); the host runs it once the pass's tree is in place.
        if let lifecycle = win32CurrentPassLifecycle(),
           lifecycle.appearance.registerAppear(appearAction, for: lifecycle.recorder.record(Self.self)) {
            return hwnd
        }
        // Outside a pass: fire after the view is rendered (deferred to
        // the next message loop cycle).
        let root = findRootWindow(from: context.parent)
        runOnMainThread(hwnd: root) { appearAction() }
        return hwnd
    }
}

extension OnDisappearView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        guard let hwnd = winRenderView(content, in: context) else { return nil }
        let disappearAction = bindActionToCurrentEnvironment(action)
        // Inside a host's pass, fire when this view's identity goes away
        // or its host does (#173), not when a rebuild destroys the HWND.
        if let lifecycle = win32CurrentPassLifecycle(),
           lifecycle.appearance.registerDisappear(disappearAction, for: lifecycle.recorder.record(Self.self)) {
            return hwnd
        }
        // Outside a pass: fire when the HWND is destroyed.
        let box = Unmanaged.passRetained(ClosureBox(disappearAction)).toOpaque()
        SetWindowSubclass(hwnd, onDisappearProc, 90, DWORD_PTR(UInt(bitPattern: box)))
        return hwnd
    }
}

private let onDisappearProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    if uMsg == UINT(WM_NCDESTROY), dwRefData != 0 {
        let box = Unmanaged<ClosureBox>.fromOpaque(
            UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
        ).takeRetainedValue()
        box.closure()
        RemoveWindowSubclass(hwnd, onDisappearProc, uIdSubclass)
    }
    return DefSubclassProc(hwnd, uMsg, wParam, lParam)
}

/// Sheet HWND stored on the root window (stable across rebuilds).
private let sheetPropName: UnsafePointer<WCHAR> = {
    "SwiftUISheet".withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}()

private let sheetInfoPropName: UnsafePointer<WCHAR> = {
    "SwiftUISheetInfo".withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}()

/// The sheet opened last in `root`'s window, if it's still open. Each
/// `.sheet` tracks its own (`Win32SheetSlot`); this is for the tests, and for
/// a sheet modifier rendered outside any host's pass.
func win32ActiveSheetWindow(for root: HWND) -> HWND? {
    guard let existing = GetPropW(root, sheetPropName),
          let sheet = HWND(bitPattern: Int(bitPattern: existing)), IsWindow(sheet) else { return nil }
    return sheet
}

/// The sheet one `.sheet` modifier presented, kept by that view's identity
/// in its host's pass (#467). Every sheet modifier in a window used to share
/// one slot on the root window, so one closed, replaced or blocked another's
/// sheet, and took over its onDismiss.
private final class Win32SheetSlot: Win32Presentation {
    /// Cleared when the sheet is destroyed: Windows can give its handle to
    /// another window.
    var window: HWND?
    var open: HWND? {
        guard let window, IsWindow(window), GetPropW(window, sheetInfoPropName) != nil else { return nil }
        return window
    }

    /// Close the sheet, from the message loop (a pass may be in progress).
    /// onDismiss runs; the binding stays, so a view that comes back
    /// presents again.
    func presenterGone() {
        guard let window = open, let info = win32SheetDismissInfo(for: window) else { return }
        runOnMainThread(hwnd: info.root) { [self] in
            guard self.window == window, IsWindow(window) else { return }
            info.keepsBinding = true
            DestroyWindow(window)
        }
    }
}

/// The slot of the sheet modifier of `type` being rendered, or nil outside a
/// host's pass.
private func win32SheetSlot(_ type: Any.Type) -> Win32SheetSlot? {
    guard let lifecycle = win32CurrentPassLifecycle(), let identity = lifecycle.recorder.record(type) else {
        return nil
    }
    if let slot = lifecycle.presentations[identity] as? Win32SheetSlot { return slot }
    let slot = Win32SheetSlot()
    lifecycle.presentations[identity] = slot
    return slot
}

private func win32SheetDismissInfo(for sheet: HWND) -> SheetDismissInfo? {
    guard let infoHandle = GetPropW(sheet, sheetInfoPropName) else { return nil }
    let infoPtr = UnsafeMutableRawPointer(bitPattern: Int(bitPattern: infoHandle))
    return infoPtr.map { Unmanaged<SheetDismissInfo>.fromOpaque($0).takeUnretainedValue() }
}

private func win32RefreshSheetOnDismiss(for sheet: HWND?, onDismiss: (() -> Void)?) {
    guard let sheet, let dismissInfo = win32SheetDismissInfo(for: sheet) else { return }
    dismissInfo.onDismiss = onDismiss
}

/// The sheet or cover `hwnd` is in, if any. A sheet or cover opened from
/// inside it is owned by it, so it closes with it.
private func win32ContainingPresentationWindow(from hwnd: HWND?) -> HWND? {
    var current = hwnd
    while let window = current {
        if GetPropW(window, sheetInfoPropName) != nil || GetPropW(window, fullScreenCoverInfoPropName) != nil {
            return window
        }
        current = GetParent(window)
    }
    return nil
}

/// The sheet `hwnd` is in, if any.
private func win32ContainingSheetWindow(from hwnd: HWND?) -> HWND? {
    var current = hwnd
    while let window = current {
        if GetPropW(window, sheetInfoPropName) != nil {
            return window
        }
        current = GetParent(window)
    }
    return nil
}

private func win32ExtractDismissalConfirmationConfiguration(from view: any View)
-> DismissalConfirmationConfiguration? {
    func extract<V: View>(_ current: V) -> DismissalConfirmationConfiguration? {
        if let provider = current as? DismissalConfirmationProvider,
           let config = provider.dismissalConfirmationConfiguration {
            return config
        }
        if let multi = current as? MultiChildView {
            for child in multi.children {
                if let found = win32ExtractDismissalConfirmationConfiguration(from: child) {
                    return found
                }
            }
        }
        // Primitive wrappers like PaddedView store child content directly, so
        // walk stored view properties before falling back to computed body.
        for child in Mirror(reflecting: current).children {
            if let nested = child.value as? any View,
               let found = win32ExtractDismissalConfirmationConfiguration(from: nested) {
                return found
            }
            if let nestedViews = child.value as? [any View] {
                for nested in nestedViews {
                    if let found = win32ExtractDismissalConfirmationConfiguration(from: nested) {
                        return found
                    }
                }
            }
        }
        if V.Body.self != Never.self {
            return extract(current.body)
        }
        return nil
    }

    return extract(view)
}

/// An alert or a confirmation dialog to show: a task dialog with a button
/// for each of `buttons`, the cancel one last.
struct Win32DialogRequest {
    /// The bold first line.
    let title: String
    /// Below it; may be empty.
    let message: String
    /// In the order shown, the cancel one last.
    let buttons: [AlertButton]
    /// Escape and the close button close it.
    let allowsCancel: Bool
    /// The button Return presses.
    let defaultIndex: Int?

    /// A dialog's buttons as SwiftUI on macOS builds them, by core's
    /// DialogButtons: shown in this order, Escape closes it only when there
    /// is a cancel button, and Return presses `defaultIndex`. When Return
    /// presses nothing, a task dialog still needs a default: the Cancel.
    init(title: String, message: String, buttons given: [AlertButton], isAlert: Bool) {
        let built = DialogButtons(given, isConfirmationDialog: !isAlert)
        self.title = title
        self.message = message
        buttons = built.buttons
        allowsCancel = built.cancelIndex != nil
        defaultIndex = built.defaultIndex ?? built.cancelIndex
    }
}

/// Answers a dialog in tests instead of showing it: the index in
/// `buttons` of the one pressed, or nil for Escape.
var win32DialogTestHook: ((Win32DialogRequest) -> Int?)?

/// Show `request` modal to `root`. Returns the index of the button pressed,
/// or nil when Escape or the close button closed it.
func win32RunDialog(root: HWND, _ request: Win32DialogRequest) -> Int? {
    if let hook = win32DialogTestHook { return hook(request) }
    let buttons = request.buttons
    let order = Array(buttons.indices)
    let firstID: Int32 = 100
    let defaultID = request.defaultIndex.map { firstID + Int32($0) } ?? 0
    func wide(_ text: String) -> UnsafeMutablePointer<WCHAR> {
        let units = Array(text.utf16) + [0]
        let pointer = UnsafeMutablePointer<WCHAR>.allocate(capacity: units.count)
        pointer.initialize(from: units, count: units.count)
        return pointer
    }
    // "&" would be a mnemonic.
    let labels = order.map { wide(buttons[$0].label.replacingOccurrences(of: "&", with: "&&")) }
    let ids = order.map { firstID + Int32($0) }
    let windowTitle = wide(windowText(root))
    let instruction = wide(request.title)
    let content = request.message.isEmpty ? nil : wide(request.message)
    defer { (labels + [windowTitle, instruction] + (content.map { [$0] } ?? [])).forEach { $0.deallocate() } }
    var pressed: Int32 = 0
    let shown = labels.map { UnsafePointer<WCHAR>?(UnsafePointer($0)) }.withUnsafeBufferPointer { labelPtr in
        ids.withUnsafeBufferPointer { idPtr in
            win32_TaskDialog(root, windowTitle, instruction, content, Int32(order.count),
                             labelPtr.baseAddress, idPtr.baseAddress, defaultID,
                             request.allowsCancel ? 1 : 0, &pressed)
        }
    }
    if shown == 1 {
        let index = Int(pressed - firstID)
        return buttons.indices.contains(index) ? index : nil
    }
    // No task dialogs (comctl32 v5): OK for the first button, Cancel for
    // Escape.
    let text = request.message.isEmpty ? request.title : request.message
    let flags = UINT(request.allowsCancel ? MB_OKCANCEL : MB_OK)
    let result = text.withCString(encodedAs: UTF16.self) { textPtr in
        request.title.withCString(encodedAs: UTF16.self) { MessageBoxW(root, textPtr, $0, flags) }
    }
    return result == IDOK ? (request.defaultIndex ?? order.first) : nil
}

private func windowText(_ hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 256)
    GetWindowTextW(hwnd, &buffer, Int32(buffer.count))
    return String(decodingCString: buffer, as: UTF16.self)
}

func win32PumpInvokeMessages(for hwnd: HWND) {
    var msg = MSG()
    while PeekMessageW(&msg, hwnd, WM_SWIFTUI_INVOKE, WM_SWIFTUI_INVOKE, UINT(PM_REMOVE)) {
        dispatchInvoke(lParam: msg.lParam)
    }
}

private func win32PresentSheet<Sheet: View>(
    sheet: Sheet,
    root: HWND,
    hInstance: HINSTANCE,
    owner: HWND,
    dismissInfo: SheetDismissInfo,
    slot: Win32SheetSlot?
) {
    // Without a slot (outside a host's pass), one sheet per window as before.
    if slot == nil, win32ActiveSheetWindow(for: root) != nil { return }

    registerStackClassIfNeeded(hInstance: hInstance)
    let sheetHwnd = CreateWindowExW(
        DWORD(WS_EX_TOOLWINDOW),
        stackContainerClassName, nil,
        DWORD(WS_POPUP) | DWORD(WS_VISIBLE) | DWORD(WS_CAPTION) | DWORD(WS_SYSMENU),
        Int32(CW_USEDEFAULT), Int32(CW_USEDEFAULT), px(400, for: root), px(300, for: root),
        owner, nil, hInstance, nil
    )

    guard let sheetHwnd else { return }

    slot?.window = sheetHwnd
    dismissInfo.slot = slot
    SetPropW(root, sheetPropName, HANDLE(bitPattern: Int(bitPattern: sheetHwnd)))
    // Before its content renders, so a sheet the content opens finds this
    // one to be owned by.
    let infoPtr = Unmanaged.passRetained(dismissInfo).toOpaque()
    SetPropW(sheetHwnd, sheetInfoPropName, HANDLE(bitPattern: UInt(bitPattern: infoPtr)))
    SetWindowSubclass(
        sheetHwnd,
        sheetDismissProc,
        91,
        DWORD_PTR(UInt(bitPattern: infoPtr))
    )

    let sheetContext = RenderContext(parent: sheetHwnd, hInstance: hInstance)
    let content = Win32PresentedContent(sheet)
    content.dismiss = DismissAction { [weak dismissInfo] in
        if let config = dismissInfo?.dismissalConfig {
            // Intercepted: ask instead of closing.
            config.isPresented.wrappedValue = true
        } else {
            DestroyWindow(sheetHwnd)
        }
    }
    dismissInfo.content = content
    let sheetChild = content.makeWindow(in: sheetContext)
    var rect = RECT()
    GetClientRect(sheetHwnd, &rect)
    SetWindowPos(sheetChild, nil, 0, 0, rect.right, rect.bottom, UINT(SWP_NOZORDER))
}

/// An open sheet's presenting view was rebuilt: the sheet shows its new
/// content, and closes with its new binding and confirmation.
private func win32UpdateOpenSheet(_ sheet: HWND, with view: any View, dismiss: @escaping () -> Void) {
    guard let info = win32SheetDismissInfo(for: sheet) else { return }
    info.dismiss = dismiss
    info.content?.update(view)
}

extension SheetModifierView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        // The anchor and the sheet's content at paths of their own (#478).
        guard let hwnd = withViewPathComponent(.child(0), { winRenderView(content, in: context) })
        else { return nil }
        // Its binding is the host's read. The sheet's content has a host of
        // its own, which tracks itself.
        let isPresented = win32TrackOwnReads { self.isPresented.wrappedValue }

        let root = findRootWindow(from: context.parent)
        let slot = win32SheetSlot(Self.self)
        let existingSheet = slot.map(\.open) ?? win32ActiveSheetWindow(for: root)
        win32RefreshSheetOnDismiss(for: existingSheet, onDismiss: onDismiss)

        if isPresented, win32HoldSheetWhileHidden(slot, in: context) {
            return hwnd
        }
        defer { win32NoteOpenSheet(slot, presentedBy: hwnd) }
        if isPresented, let existingSheet {
            // Only this modifier's own: outside a pass it may be another's.
            if slot != nil {
                let binding = self.isPresented
                win32UpdateOpenSheet(existingSheet, with: sheetContent, dismiss: { binding.wrappedValue = false })
            }
        } else if isPresented {
            let binding = self.isPresented
            let dismissInfo = SheetDismissInfo(
                root: root,
                dismiss: { binding.wrappedValue = false },
                onDismiss: onDismiss
            )
            do {
                win32PresentSheet(
                    sheet: sheetContent,
                    root: root,
                    hInstance: context.hInstance,
                    owner: win32ContainingPresentationWindow(from: context.parent) ?? root,
                    dismissInfo: dismissInfo,
                    slot: slot
                )
            }
        } else if !isPresented, let existing = existingSheet {
            // Programmatic dismiss: isPresented set to false while sheet is open
            DestroyWindow(existing)
        }

        return hwnd
    }
}

/// The presenting view is hidden (an unselected tab, a covered navigation
/// page): its open sheet closes, running onDismiss but keeping isPresented,
/// and none opens. It opens, with new state, when the view is shown.
private func win32HoldSheetWhileHidden(_ slot: Win32SheetSlot?, in context: RenderContext) -> Bool {
    guard win32PresenterIsHidden(context.parent) else { return false }
    if let open = slot?.open { win32CloseSheetKeepingBinding(open) }
    return true
}

private func win32CloseSheetKeepingBinding(_ sheet: HWND) {
    guard IsWindow(sheet), let info = win32SheetDismissInfo(for: sheet) else { return }
    info.keepsBinding = true
    DestroyWindow(sheet)
}

/// The slot's sheet, if open, is presented by the view whose window is
/// `anchor`: hiding that view closes it.
private func win32NoteOpenSheet(_ slot: Win32SheetSlot?, presentedBy anchor: HWND) {
    guard let sheet = slot?.open, let info = win32SheetDismissInfo(for: sheet) else { return }
    win32NotePresentation(info, anchor: anchor) { win32CloseSheetKeepingBinding(sheet) }
}

/// Escape pressed in `hwnd`, and no shortcut took it: the innermost popover
/// or sheet it's in closes, a sheet as its close button closes it (asking
/// first when its content has a dismissal confirmation). As SwiftUI on
/// macOS. An open picker list takes the key itself.
func win32CloseSheetOnEscape(from hwnd: HWND) -> Bool {
    if win32DropdownListIsOpen(hwnd) { return false }
    // Up through parents and owners: a popover opened from a sheet is
    // owned by a window above it, so the popover is met first.
    var current: HWND? = hwnd
    while let window = current {
        if let popover = win32PopoverState(of: window) {
            // Taken either way: it doesn't reach the sheet below.
            if let popup = popover.popoverWindow, win32InteractiveDismissDisabled(in: popup) { return true }
            win32ClosePopover(popover)
            return true
        }
        if GetPropW(window, sheetInfoPropName) != nil {
            PostMessageW(window, UINT(WM_CLOSE), 0, 0)
            return true
        }
        current = GetParent(window)
    }
    return false
}

private class SheetDismissInfo {
    /// Sets the presenting view's binding: its last rebuild's.
    var dismiss: () -> Void
    /// What the sheet shows; its window holds it.
    weak var content: Win32PresentedContent?
    var onDismiss: (() -> Void)?
    let root: HWND
    var dismissed = false
    /// The content's dismissal confirmation, looked up when the sheet is
    /// asked to close: the content of now, which follows its presenting
    /// view. Not on each update, which would evaluate its bodies again.
    var dismissalConfig: DismissalConfirmationConfiguration? {
        content.flatMap { win32ExtractDismissalConfirmationConfiguration(from: $0.view) }
    }
    /// The slot that holds this sheet, cleared when the sheet is destroyed.
    weak var slot: Win32SheetSlot?
    /// Its presenting view went: onDismiss runs, the binding stays.
    var keepsBinding = false
    init(root: HWND, dismiss: @escaping () -> Void, onDismiss: (() -> Void)?) {
        self.root = root
        self.dismiss = dismiss
        self.onDismiss = onDismiss
    }

    func dismissOnce() {
        guard !dismissed else { return }
        dismissed = true
        if !keepsBinding { dismiss() }
        onDismiss?()
    }
}

private let sheetDismissProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    switch uMsg {
    case UINT(WM_CLOSE):
        if dwRefData != 0 {
            let info = Unmanaged<SheetDismissInfo>.fromOpaque(
                UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
            ).takeUnretainedValue()
            // Escape or the close button, which .interactiveDismissDisabled()
            // turns off: no close and no confirmation.
            if let hwnd, win32InteractiveDismissDisabled(in: hwnd) { return 0 }
            // Dismissal interception: keep sheet open and show confirmation dialog
            if let config = info.dismissalConfig {
                config.isPresented.wrappedValue = true
                return 0
            }
            info.dismissOnce()
        }
        DestroyWindow(hwnd)
        return 0

    case UINT(WM_DESTROY):
        // Before the content's windows go: as in SwiftUI, onDismiss runs
        // before the content's onDisappear.
        if dwRefData != 0 {
            Unmanaged<SheetDismissInfo>.fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!)
                .takeUnretainedValue().dismissOnce()
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    case UINT(WM_NCDESTROY):
        if dwRefData != 0 {
            let info = Unmanaged<SheetDismissInfo>.fromOpaque(
                UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
            )
            let val = info.takeUnretainedValue()
            win32PresentationClosed(val)
            if let last = GetPropW(val.root, sheetPropName),
               HWND(bitPattern: Int(bitPattern: last)) == hwnd {
                RemovePropW(val.root, sheetPropName)
            }
            RemovePropW(hwnd, sheetInfoPropName)
            if let slot = val.slot, slot.window == hwnd { slot.window = nil }
            val.dismissOnce()
            info.release()
        }
        RemoveWindowSubclass(hwnd, sheetDismissProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

extension ItemSheetModifierView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        // The anchor and the sheet's content at paths of their own (#478).
        guard let hwnd = withViewPathComponent(.child(0), { winRenderView(content, in: context) })
        else { return nil }
        // Its binding and content closure are the host's reads; the sheet's
        // content has a host of its own.
        let current = win32TrackOwnReads { item.wrappedValue }

        let root = findRootWindow(from: context.parent)
        let slot = win32SheetSlot(Self.self)
        let existingSheet = slot.map(\.open) ?? win32ActiveSheetWindow(for: root)
        win32RefreshSheetOnDismiss(for: existingSheet, onDismiss: onDismiss)

        if current != nil, win32HoldSheetWhileHidden(slot, in: context) {
            return hwnd
        }
        defer { win32NoteOpenSheet(slot, presentedBy: hwnd) }
        if let item = current {
            // Open already, for this item or another: the same sheet shows it,
            // its content keeping its state, as SwiftUI on macOS does. Nothing
            // is dismissed, and the content's views don't appear again.
            if let existingSheet,
               win32SheetDismissInfo(for: existingSheet) != nil {
                let binding = self.item
                win32UpdateOpenSheet(existingSheet, with: win32TrackOwnReads { sheetContent(item) },
                                     dismiss: { binding.wrappedValue = nil })
                return hwnd
            }
            let binding = self.item
            let dismissInfo = SheetDismissInfo(
                root: root,
                dismiss: { binding.wrappedValue = nil },
                onDismiss: onDismiss
            )
            let sheet = win32TrackOwnReads { sheetContent(item) }
            do {
                win32PresentSheet(
                    sheet: sheet,
                    root: root,
                    hInstance: context.hInstance,
                    owner: win32ContainingPresentationWindow(from: context.parent) ?? root,
                    dismissInfo: dismissInfo,
                    slot: slot
                )
            }
        } else if let existingSheet {
            DestroyWindow(existingSheet)
        }

        return hwnd
    }
}

extension AlertModifierView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        guard let hwnd = winRenderView(content, in: context) else { return nil }
        // Its binding is the host's read.
        let isPresentedNow = win32TrackOwnReads { isPresented.wrappedValue }
        // A hidden view's alert waits until it's shown.
        if isPresentedNow, !win32PresenterIsHidden(context.parent) {
            let binding = isPresented
            let request = Win32DialogRequest(title: title, message: message, buttons: buttons, isAlert: true)
            let buttons = request.buttons
            let actions = buttons.map { bindActionToCurrentEnvironment($0.action) }
            let root = findRootWindow(from: context.parent)
            // Shown once rendering completes. The binding goes false first:
            // the dialog's modal loop runs rebuilds, which would ask again.
            runOnMainThread(hwnd: root) {
                guard binding.wrappedValue else { return }
                binding.wrappedValue = false
                // A button runs its action; Escape runs the cancel one's.
                if let chosen = win32RunDialog(root: root, request)
                    ?? buttons.firstIndex(where: { $0.role == .cancel }) {
                    actions[chosen]()
                }
            }
        }
        return hwnd
    }
}

extension OverlayView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        registerStackClassIfNeeded(hInstance: context.hInstance)

        // Container sized to content (overlay does NOT affect size)
        let container = CreateWindowExW(
            0, stackContainerClassName, nil,
            DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN | WS_CLIPSIBLINGS),
            0, 0, 0, 0,
            context.parent, nil, context.hInstance, nil
        )!

        let childContext = RenderContext(parent: container, hInstance: context.hInstance)
        // Each child at its own path, so two of one type keep their state
        // apart (#478).
        guard let contentHwnd = withViewPathComponent(.child(0), { winRenderView(content, in: childContext) })
        else { return container }

        // Size container from content's natural size (not overlay)
        var contentRect = RECT()
        GetWindowRect(contentHwnd, &contentRect)
        let w = contentRect.right - contentRect.left
        let h = contentRect.bottom - contentRect.top
        SetWindowPos(container, nil, 0, 0, w, h, UINT(SWP_NOZORDER | SWP_NOMOVE))
        SetWindowPos(contentHwnd, nil, 0, 0, w, h, UINT(SWP_NOZORDER))

        // Propagate expand flags from content so parent layouts
        // (VStack/HStack/FrameView) know this container should fill.
        propagateExpandFlags(from: contentHwnd, to: container)

        // Render overlay on top, positioned by alignment.
        if let overlayHwnd = withViewPathComponent(.child(1), { winRenderView(overlay, in: childContext) }) {
            var overlayRect = RECT()
            GetWindowRect(overlayHwnd, &overlayRect)
            let naturalW = overlayRect.right - overlayRect.left
            let naturalH = overlayRect.bottom - overlayRect.top

            // Determine if the overlay is a zero-natural-size shape
            // (stroke border, filled shape, etc.) that should fill
            // the content bounds. Shapes have no inherent size in
            // SwiftUI — they fill their parent. Overlays with real
            // natural size (badges, text, hidden buttons) use the
            // alignment-based positioning path instead.
            let isShapeFill = (naturalW <= 0 && naturalH <= 0)
                           || shouldExpandWidth(overlayHwnd)
                           || shouldExpandHeight(overlayHwnd)

            if isShapeFill {
                // Stretch to fill and apply a hollow border region so
                // the content behind shows through. Win32 child HWNDs
                // are opaque — without the region cut-out the overlay
                // D2D surface covers the content entirely.
                SetWindowPos(overlayHwnd, nil, 0, 0, w, h, UINT(SWP_NOZORDER))
                // While a rebuild holds layout, the region waits for the
                // size the overlay ends up at (overlayProc's WM_SIZE).
                if win32LayoutIsHeld {
                    win32LayOutLater(container)
                } else {
                    applyHollowBorderRegion(overlayHwnd, w: w, h: h)
                }
            } else {
                // Alignment-based positioning for overlays with real
                // natural size (badges, labels, hidden hooks, etc.)
                let ow = naturalW
                let oh = naturalH
                let ox: Int32
                let oy: Int32
                switch alignment {
                case .topLeading:     ox = 0;           oy = 0
                case .top:            ox = (w - ow) / 2; oy = 0
                case .topTrailing:    ox = w - ow;       oy = 0
                case .leading:        ox = 0;           oy = (h - oh) / 2
                case .center:         ox = (w - ow) / 2; oy = (h - oh) / 2
                case .trailing:       ox = w - ow;       oy = (h - oh) / 2
                case .bottomLeading:  ox = 0;           oy = h - oh
                case .bottom:         ox = (w - ow) / 2; oy = h - oh
                case .bottomTrailing: ox = w - ow;       oy = h - oh
                }
                SetWindowPos(overlayHwnd, nil, ox, oy, ow, oh, UINT(SWP_NOZORDER))
            }

            // Install WM_SIZE handler so both content and overlay
            // resize when a parent (e.g. FrameView) resizes us.
            let overlayInfo = OverlayInfo(content: contentHwnd, overlay: overlayHwnd,
                                          isShapeFill: isShapeFill)
            let infoPtr = Unmanaged.passRetained(overlayInfo).toOpaque()
            // The overlay, drawn over the content, gets the pointer.
            win32MarkOverlappingChildren(container)
            if !SetWindowSubclass(container, overlayProc, 12,
                                  DWORD_PTR(UInt(bitPattern: infoPtr))) {
                // Subclass failed — release to avoid leak
                Unmanaged<OverlayInfo>.fromOpaque(infoPtr).release()
            }
        }

        return container
    }
}

class OverlayInfo {
    let content: HWND
    let overlay: HWND
    let isShapeFill: Bool

    init(content: HWND, overlay: HWND, isShapeFill: Bool) {
        self.content = content
        self.overlay = overlay
        self.isShapeFill = isShapeFill
    }
}

/// Creates a hollow border region on `hwnd`: the full (w × h) rect
/// minus an inset interior. The interior pixels "don't exist," so
/// the content behind the overlay shows through. Used only for
/// shape-fill overlays (stroke borders, filled shapes) where the
/// overlay HWND is stretched to fill the content bounds.
private func applyHollowBorderRegion(_ hwnd: HWND, w: Int32, h: Int32) {
    // A shape: exactly what it draws, so the content under it shows
    // everywhere else, up to the outline.
    if let region = win32ShapeCoverageRegion(hwnd, width: w, height: h) {
        SetWindowRgn(hwnd, region, true)
        return
    }
    let margin = px(6, for: hwnd)
    guard w > margin * 2, h > margin * 2 else {
        // Too small for a meaningful border — hide overlay entirely
        // rather than leaving it opaque over the content.
        SetWindowRgn(hwnd, CreateRectRgn(0, 0, 0, 0), true)
        return
    }
    guard let outer = CreateRectRgn(0, 0, w, h),
          let inner = CreateRectRgn(margin, margin, w - margin, h - margin)
    else { return }
    CombineRgn(outer, outer, inner, Int32(RGN_DIFF))
    SetWindowRgn(hwnd, outer, true)
    DeleteObject(inner)
    // outer is now owned by the window — don't delete
}

let overlayProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    guard dwRefData != 0 else { return DefSubclassProc(hwnd, uMsg, wParam, lParam) }

    let info = Unmanaged<OverlayInfo>.fromOpaque(
        UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
    ).takeUnretainedValue()

    switch uMsg {
    case UINT(WM_SIZE):
        if win32DefersLayout(hwnd) { return 0 }
        var rect = RECT()
        GetClientRect(hwnd, &rect)
        let w = rect.right - rect.left
        let h = rect.bottom - rect.top
        SetWindowPos(info.content, nil, 0, 0, w, h, UINT(SWP_NOZORDER))
        if info.isShapeFill {
            SetWindowPos(info.overlay, nil, 0, 0, w, h, UINT(SWP_NOZORDER))
            applyHollowBorderRegion(info.overlay, w: w, h: h)
        }
        // Non-shape overlays keep their creation-time position/size
        return 0

    case UINT(WM_ERASEBKGND):
        return eraseWithInheritedBackground(hwnd: hwnd!, wParam: wParam)

    case UINT(WM_CTLCOLORSTATIC), UINT(WM_CTLCOLORBTN):
        // What is behind the overlay, from an ancestor's `.background`; not
        // the system's face color.
        if let parent = GetParent(hwnd!) {
            return SendMessageW(parent, uMsg, wParam, lParam)
        }
        return LRESULT(Int(bitPattern: GetSysColorBrush(COLOR_WINDOW)))

    case UINT(WM_NCDESTROY):
        Unmanaged<OverlayInfo>.fromOpaque(
            UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
        ).release()
        RemoveWindowSubclass(hwnd, overlayProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

extension Section: WinRendersChildrenUntracked, WinRenderable {
    /// [Header (a view, or bold text)] [Divider] [Content] [Footer (a view,
    /// or small dimmed text)]. With neither header nor footer, the content
    /// alone.
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        let headerView: AnyView? = self.headerView
            ?? header.flatMap { $0.isEmpty ? nil : AnyView(Text($0).font(.headline)) }
        let footerView: AnyView? = self.footerView
            ?? footer.flatMap { $0.isEmpty ? nil : AnyView(Text($0).font(.caption).foregroundColor(.gray)) }
        guard headerView != nil || footerView != nil else {
            return winRenderView(content, in: context)
        }
        let section = VStack(alignment: .leading, spacing: 4) {
            if let headerView {
                headerView
                Divider()
            }
            content
            if let footerView { footerView }
        }
        return winRenderView(section, in: context)
    }
}

// MARK: - Phase 4A/4B remaining

extension ConfirmationDialogView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        guard let hwnd = winRenderView(content, in: context) else { return nil }
        // Its binding is the host's read.
        let isPresentedNow = win32TrackOwnReads { isPresented.wrappedValue }
        // A hidden view's dialog waits until it's shown.
        if isPresentedNow, !win32PresenterIsHidden(context.parent) {
            let binding = isPresented
            let shownTitle = titleVisibility == .hidden ? "" : title
            let request = Win32DialogRequest(
                title: shownTitle.isEmpty ? message : shownTitle,
                message: shownTitle.isEmpty ? "" : message,
                buttons: buttons,
                isAlert: false)
            let dlgButtons = request.buttons
            let actions = dlgButtons.map { bindActionToCurrentEnvironment($0.action) }
            let root = findRootWindow(from: context.parent)
            let interceptedSheet = participatesInDismissalInterception
                ? win32ContainingSheetWindow(from: context.parent)
                : nil
            runOnMainThread(hwnd: root) {
                guard binding.wrappedValue else { return }
                binding.wrappedValue = false
                // A button other than the cancel one runs its action and,
                // for a dismissal confirmation, closes the sheet. The cancel
                // button, or Escape (no button), runs the cancel action.
                let cancel = dlgButtons.firstIndex(where: { $0.role == .cancel })
                let chosen = win32RunDialog(root: root, request)
                if let chosen, chosen != cancel {
                    actions[chosen]()
                    if let interceptedSheet, IsWindow(interceptedSheet) {
                        DestroyWindow(interceptedSheet)
                    }
                } else if let cancel {
                    actions[cancel]()
                }
            }
        }
        return hwnd
    }
}

extension Form: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        // Form renders as a VStack with padding — visual grouping for controls
        let formView = VStack(alignment: .leading, spacing: 8) { content }.padding(8)
        return winRenderView(formView, in: context)
    }
}

/// A TabView's pages across tab switches (#290). Each page has a lifecycle
/// of its own, as a lazy row does (`Win32LazyRows`, kept in the host's pass
/// by the TabView's identity): building a page is a pass of it.
///
/// - Only the selected page has windows, and only its views appear. The
///   TabView is as large as its largest page, so every other page is built
///   too, to be measured, then destroyed: its appearance actions don't run
///   (`win32WithoutAppearance`), and its appearance ends at once.
/// - Switching tabs destroys the old page and ends its appearance (its
///   `onDisappear`s run, its state stays), and builds the new page as a
///   pass, so its `onAppear`s run.
/// - A host rebuild builds the selected page as a pass of the same
///   lifecycle, so nothing appears again.
private final class Win32TabPages {
    /// The selected page's window.
    var hwnd: HWND
    let lifecycles: [Win32Lifecycle]
    var selected: Int

    init(hwnd: HWND, lifecycles: [Win32Lifecycle], selected: Int) {
        self.hwnd = hwnd
        self.lifecycles = lifecycles
        self.selected = selected
    }
}

/// Its tabs' titles and pages are resolved in the host's body; it reads
/// nothing of its own while rendering.
extension TabView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        registerStackClassIfNeeded(hInstance: context.hInstance)

        let container = CreateWindowExW(
            0, stackContainerClassName, nil,
            DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
            0, 0, 0, 0,
            context.parent, nil, context.hInstance, nil
        )!

        // The selected tab, without a selection binding: kept by identity in
        // the host's pass, so a rebuild that recreates the TabView shows the
        // tab the user picked (#223). `initialTab` applies when nothing is
        // kept: on first show, or with a new identity.
        var keptSelection: (store: RestorableStateStore, identity: ViewIdentity)?
        if let lifecycle = win32CurrentPassLifecycle(),
           let identity = lifecycle.recorder.record(Self.self) {
            keptSelection = (lifecycle.restorable, identity)
        }

        let validTabs = tabs.indices
        guard !validTabs.isEmpty else { return container }
        var shownTab = 0
        if let initialTab, validTabs.contains(initialTab) { shownTab = initialTab }
        if let (store, identity) = keptSelection,
           let kept = store.value(Int.self, for: identity), validTabs.contains(kept) {
            shownTab = kept
        }

        // Each page has a lifecycle, by its path (each tab at its own path,
        // so tabs of one type are distinct views). Outside a host's pass the
        // lifecycles are this TabView's own.
        let paths = validTabs.map { ViewPath([.child($0)]) }
        let rows = win32CurrentPassLifecycle()?.lazyRows() ?? Win32LazyRows()
        win32PostAppearanceActions(rows.beginGeneration(rows: paths), from: container)
        let lifecycles = validTabs.map { rows.row(at: paths[$0], index: $0) ?? Win32Lifecycle() }
        let deferred = Win32DeferredRenderContext()
        let owner = deferred.host

        let childContext = RenderContext(parent: container, hInstance: context.hInstance)
        let pageViews = tabs.map(\.wrapped)
        func buildPage(_ index: Int) -> (HWND, ViewAppearanceActions) {
            let (hwnd, actions) = win32BuildLazyRow(lifecycles[index], owner: owner) {
                winRenderAnyView(pageViews[index], in: childContext)
            }
            // A page that renders nothing still needs a window to show.
            return (hwnd ?? CreateWindowExW(0, stackContainerClassName, nil, DWORD(WS_CHILD),
                                            0, 0, 0, 0, container, nil, context.hInstance, nil)!,
                    actions)
        }

        // The largest page's size; the hidden pages are measured, then go.
        var pageW: Int32 = 0
        var pageH: Int32 = 0
        func measure(_ hwnd: HWND) {
            var r = RECT()
            GetWindowRect(hwnd, &r)
            pageW = max(pageW, r.right - r.left)
            pageH = max(pageH, r.bottom - r.top)
        }
        var shownHwnd: HWND?
        for index in validTabs {
            let lifecycle = lifecycles[index]
            if index == shownTab {
                let (hwnd, actions) = buildPage(index)
                measure(hwnd)
                shownHwnd = hwnd
                win32PostAppearanceActions(actions, from: container)
            } else {
                // A page that was shown, now hidden without a click (the
                // selection moved another way): its views go.
                if lifecycle.lazyRowAlive {
                    win32PostAppearanceActions(lifecycle.endAppearance(), from: container)
                }
                win32WithoutAppearance {
                    let (hwnd, _) = buildPage(index)
                    measure(hwnd)
                    DestroyWindow(hwnd)
                    _ = lifecycle.endAppearance()
                }
                lifecycle.lazyRowAlive = false
            }
        }
        let pages = Win32TabPages(hwnd: shownHwnd!, lifecycles: lifecycles, selected: shownTab)

        // Create tab buttons at the top
        // Tab bar is 28pt with a 2pt gap above the page.
        let tabBarHeight = px(28, for: context.parent)
        let barGap = px(2, for: context.parent)
        var buttonX: Int32 = 0
        var tabButtonIDs: [(id: WORD, index: Int)] = []

        for (i, tab) in tabs.enumerated() {
            let measured = measureText(tab.title, hwnd: context.parent)
            let btnW = measured.width + px(16, for: context.parent)
            let controlID = nextControlID()

            let btn = tab.title.withCString(encodedAs: UTF16.self) { wstr in
                win32_CreateChildWindow(
                    win32_WC_BUTTON(), wstr, DWORD(BS_PUSHBUTTON),
                    buttonX, 0, btnW, tabBarHeight,
                    container, HMENU(bitPattern: UInt(controlID)), context.hInstance
                )
            }
            // Cleanup handler on WM_NCDESTROY to prevent command handler leak
            if let btn = btn {
                SetWindowSubclass(btn, buttonCleanupProc, 0, DWORD_PTR(controlID))
                assignOwnedFont(createHFont(for: .body, hwnd: btn), to: btn)
            }
            tabButtonIDs.append((id: controlID, index: i))
            buttonX += btnW + 2
        }

        // The page below the buttons, as large as the largest page, so
        // switching doesn't resize the TabView.
        let maxW = max(buttonX, pageW)
        let maxH = pageH
        SetWindowPos(pages.hwnd, nil, 0, tabBarHeight + barGap, maxW, maxH, UINT(SWP_NOZORDER))
        ShowWindow(pages.hwnd, SW_SHOW)

        SetWindowPos(container, nil, 0, 0, maxW, tabBarHeight + barGap + maxH,
                     UINT(SWP_NOZORDER | SWP_NOMOVE))

        // Wire tab buttons: the old page's views disappear, the new page is
        // built again as a pass of its lifecycle, so its views appear.
        let pageAreaW = maxW
        let pageAreaH = maxH
        let barH = tabBarHeight
        let kept = keptSelection
        for entry in tabButtonIDs {
            let selectedIndex = entry.index
            registerCommandHandler(controlID: entry.id) {
                if let (store, identity) = kept { store.set(selectedIndex, for: identity) }
                guard selectedIndex != pages.selected, IsWindow(container) else { return }
                let old = pages.selected
                // Leaving the tab closes what its views present.
                win32ClosePresentations(in: pages.hwnd)
                DestroyWindow(pages.hwnd)
                pages.lifecycles[old].lazyRowAlive = false
                win32PostAppearanceActions(pages.lifecycles[old].endAppearance(), from: container)

                let (hwnd, actions) = deferred.render { buildPage(selectedIndex) }
                SetWindowPos(hwnd, nil, 0, barH + barGap, pageAreaW, pageAreaH,
                             UINT(SWP_NOZORDER | SWP_NOACTIVATE))
                ShowWindow(hwnd, SW_SHOW)
                pages.hwnd = hwnd
                pages.selected = selectedIndex
                win32PostAppearanceActions(actions, from: container)
            }
        }

        return container
    }
}

// MARK: - D2D Segmented Control

/// State for a D2D-rendered segmented control (replaces radio buttons).
private class SegmentedControlState: Win32D2DPrintable {
    var backgroundCache = InheritedBackgroundCache()
    let hwnd: HWND
    let segments: [String]
    /// Widths of each segment in pixels (computed from text measurement).
    let segmentWidths: [Int32]
    let segmentHeight: Int32
    var selected: Int
    var hovered: Int = -1
    var pressed: Int = -1
    var tracking: Bool = false
    let onChanged: ((Int) -> Void)?
    var renderTarget: D2DRenderTarget?
    var brush: D2DBrush?

    init(hwnd: HWND, segments: [String], segmentWidths: [Int32],
         segmentHeight: Int32, selected: Int, onChanged: ((Int) -> Void)?) {
        self.hwnd = hwnd
        self.segments = segments
        self.segmentWidths = segmentWidths
        self.segmentHeight = segmentHeight
        self.selected = selected
        self.onChanged = onChanged
    }

    /// Total width of all segments combined.
    var totalWidth: Int32 { segmentWidths.reduce(0, +) }

    /// Returns which segment index contains the given x coordinate, or -1.
    func hitTest(x: Int32) -> Int {
        var offset: Int32 = 0
        for (i, w) in segmentWidths.enumerated() {
            if x >= offset && x < offset + w { return i }
            offset += w
        }
        return -1
    }

    func ensureTarget(width: UInt32, height: UInt32) {
        guard width > 0, height > 0 else { return }
        if let old = renderTarget { D2DRenderer.shared.releaseRenderTarget(old) }
        if let old = brush { D2DRenderer.shared.releaseBrush(old) }
        renderTarget = D2DRenderer.shared.createRenderTarget(for: hwnd, width: width, height: height)
        if let rt = renderTarget { brush = D2DRenderer.shared.createBrush(rt, r: 0, g: 0, b: 0) }
    }

    func paint() {
        if renderTarget == nil {
            var r = RECT()
            GetClientRect(hwnd, &r)
            ensureTarget(width: UInt32(r.right), height: UInt32(r.bottom))
        }
        guard let rt = renderTarget, let brush = brush else { return }

        var rect = RECT()
        GetClientRect(hwnd, &rect)
        let w = Float(rect.right)
        let h = Float(rect.bottom)
        guard w > 0, h > 0 else { return }

        let enabled = IsWindowEnabled(hwnd)
        let cornerRadius = Float(pxExact(5, for: hwnd))  // 5pt

        d2d1_RenderTarget_BeginDraw(rt)

        // Clear with parent background
        let (bgR, bgG, bgB) = backgroundCache.color(for: hwnd)
        d2d1_RenderTarget_Clear(rt, bgR, bgG, bgB, 1.0)

        // Outer border — rounded rect around the entire control
        if enabled {
            d2d1_SolidColorBrush_SetColor(brush, 0.78, 0.78, 0.80, 1)
        } else {
            d2d1_SolidColorBrush_SetColor(brush, 0.88, 0.88, 0.88, 1)
        }
        d2d1_RenderTarget_DrawRoundedRectangle(rt, brush,
            0.5, 0.5, w - 1, h - 1, cornerRadius, cornerRadius, 1)

        // Draw each segment
        var xOffset: Float = 0
        for i in 0..<segments.count {
            let segW = Float(segmentWidths[i])
            let isSelected = (i == selected)
            let isHovered = (i == hovered && enabled)
            let isPressed = (i == pressed && enabled)

            // Segment fill
            if isSelected {
                if !enabled {
                    d2d1_SolidColorBrush_SetColor(brush, 0.88, 0.88, 0.90, 1)
                } else if isPressed {
                    d2d1_SolidColorBrush_SetColor(brush, 0.78, 0.78, 0.82, 1)
                } else {
                    d2d1_SolidColorBrush_SetColor(brush, 0.85, 0.85, 0.88, 1)
                }
                // Clip the fill to the outer rounded rect by using a slightly
                // inset rect; first/last segments get rounded corners.
                let inset: Float = 1.5
                let fillX = xOffset + inset
                let fillW = segW - inset * (i == 0 || i == segments.count - 1 ? 1 : 2)
                let cr: Float = (i == 0 || i == segments.count - 1) ? cornerRadius - 1 : 0
                if cr > 0 {
                    d2d1_RenderTarget_FillRoundedRectangle(rt, brush,
                        fillX, inset, fillX + fillW, h - inset, cr, cr)
                } else {
                    d2d1_RenderTarget_FillRectangle(rt, brush,
                        fillX, inset, fillX + fillW, h - inset)
                }
            } else if isHovered || isPressed {
                d2d1_SolidColorBrush_SetColor(brush, 0.94, 0.94, 0.96, 1)
                let inset: Float = 1.5
                d2d1_RenderTarget_FillRectangle(rt, brush,
                    xOffset + inset, inset, xOffset + segW - inset, h - inset)
            }

            // Divider line between segments (skip before first, after last)
            if i > 0 {
                if enabled {
                    d2d1_SolidColorBrush_SetColor(brush, 0.78, 0.78, 0.80, 1)
                } else {
                    d2d1_SolidColorBrush_SetColor(brush, 0.88, 0.88, 0.88, 1)
                }
                d2d1_RenderTarget_DrawLine(rt, brush,
                    xOffset, Float(pxExact(4, for: hwnd)), xOffset, h - Float(pxExact(4, for: hwnd)), 1)
            }

            // Text — centered in segment; selected uses semibold weight
            let fmt = isSelected
                ? D2DRenderer.shared.textFormat(for: hwnd, bold: true)
                : D2DRenderer.shared.textFormat(for: hwnd)
            if let fmt = fmt {
                if !enabled {
                    d2d1_SolidColorBrush_SetColor(brush, 0.6, 0.6, 0.6, 1)
                } else if isSelected {
                    d2d1_SolidColorBrush_SetColor(brush, 0.05, 0.05, 0.05, 1)
                } else {
                    d2d1_SolidColorBrush_SetColor(brush, 0.35, 0.35, 0.35, 1)
                }
                dwrite_TextFormat_SetTextAlignment(fmt, 2) // center
                D2DRenderer.shared.drawText(segments[i], target: rt, format: fmt,
                                             brush: brush, x: xOffset, y: 0,
                                             width: segW, height: h)
                dwrite_TextFormat_SetTextAlignment(fmt, 0) // restore
            }

            xOffset += segW
        }

        // Focus ring around entire control
        if enabled && GetFocus() == hwnd {
            d2d1_SolidColorBrush_SetColor(brush, 0.0, 0.48, 1.0, 0.6)
            d2d1_RenderTarget_DrawRoundedRectangle(rt, brush,
                1.5, 1.5, w - 3, h - 3, cornerRadius - 1, cornerRadius - 1, 1.5)
        }

        _ = d2d1_RenderTarget_EndDraw(rt)
    }

    func cleanup() {
        if let b = brush { D2DRenderer.shared.releaseBrush(b); brush = nil }
        if let rt = renderTarget { D2DRenderer.shared.releaseRenderTarget(rt); renderTarget = nil }
    }

    deinit { cleanup() }
}

/// Subclass proc for the D2D segmented control.
private let segmentedControlProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    guard dwRefData != 0 else { return DefSubclassProc(hwnd, uMsg, wParam, lParam) }
    let state = Unmanaged<SegmentedControlState>.fromOpaque(
        UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
    ).takeUnretainedValue()

    switch uMsg {
    case UINT(WM_PRINTCLIENT):
        if let hwnd, let hdc = HDC(bitPattern: UInt(wParam)) {
            win32PrintSwappingTarget(state, hwnd: hwnd, hdc: hdc) { state.paint() }
        }
        return 0
    case UINT(WM_PAINT):
        var ps = PAINTSTRUCT()
        BeginPaint(hwnd, &ps)
        state.paint()
        EndPaint(hwnd, &ps)
        return 0

    case UINT(WM_SIZE):
        var r = RECT()
        GetClientRect(hwnd!, &r)
        state.ensureTarget(width: UInt32(r.right), height: UInt32(r.bottom))
        return 0

    case UINT(WM_ENABLE):
        if wParam == 0 {
            state.pressed = -1
            state.hovered = -1
            state.tracking = false
            if GetCapture() == hwnd { ReleaseCapture() }
        }
        InvalidateRect(hwnd, nil, false)
        return 0

    case UINT(WM_LBUTTONDOWN):
        guard IsWindowEnabled(hwnd) else { return 0 }
        SetCapture(hwnd)
        SetFocus(hwnd)
        let x = Int32(win32_GET_X_LPARAM(lParam))
        state.pressed = state.hitTest(x: x)
        InvalidateRect(hwnd, nil, false)
        return 0

    case UINT(WM_LBUTTONUP):
        ReleaseCapture()
        let wasPressed = state.pressed
        state.pressed = -1
        InvalidateRect(hwnd, nil, false)
        if wasPressed >= 0 && IsWindowEnabled(hwnd) {
            let x = Int32(win32_GET_X_LPARAM(lParam))
            let hit = state.hitTest(x: x)
            if hit == wasPressed && hit != state.selected {
                state.selected = hit
                state.onChanged?(hit)
                InvalidateRect(hwnd, nil, false)
            }
        }
        return 0

    case UINT(WM_MOUSEMOVE):
        guard IsWindowEnabled(hwnd) else { return 0 }
        if !state.tracking {
            var tme = TRACKMOUSEEVENT()
            tme.cbSize = DWORD(MemoryLayout<TRACKMOUSEEVENT>.size)
            tme.dwFlags = DWORD(TME_LEAVE)
            tme.hwndTrack = hwnd
            TrackMouseEvent(&tme)
            state.tracking = true
        }
        let x = Int32(win32_GET_X_LPARAM(lParam))
        let hit = state.hitTest(x: x)
        if hit != state.hovered {
            state.hovered = hit
            InvalidateRect(hwnd, nil, false)
        }
        return 0

    case UINT(WM_MOUSELEAVE):
        state.hovered = -1
        state.tracking = false
        InvalidateRect(hwnd, nil, false)
        return 0

    case UINT(WM_KEYDOWN):
        guard IsWindowEnabled(hwnd) else { return 0 }
        // Arrow keys navigate between segments
        if wParam == WPARAM(VK_LEFT) || wParam == WPARAM(VK_UP) {
            if state.selected > 0 {
                state.selected -= 1
                state.onChanged?(state.selected)
                InvalidateRect(hwnd, nil, false)
            }
            return 0
        }
        if wParam == WPARAM(VK_RIGHT) || wParam == WPARAM(VK_DOWN) {
            if state.selected < state.segments.count - 1 {
                state.selected += 1
                state.onChanged?(state.selected)
                InvalidateRect(hwnd, nil, false)
            }
            return 0
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    case UINT(WM_GETDLGCODE):
        return LRESULT(DLGC_WANTARROWS)

    case UINT(WM_SETFOCUS), UINT(WM_KILLFOCUS):
        InvalidateRect(hwnd, nil, false)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    case UINT(WM_ERASEBKGND):
        return 1

    case UINT(WM_NCDESTROY):
        state.cleanup()
        Unmanaged<SegmentedControlState>.fromOpaque(
            UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
        ).release()
        RemoveWindowSubclass(hwnd, segmentedControlProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

// MARK: - Picker intrinsic sizing (WinMeasurable)

extension Picker: WinMeasurable {
    public func winIntrinsicSize(_ proposal: WinSizeProposal, measuringAgainst hwnd: HWND) -> WinSize {
        switch style {
        case .segmented, .palette:
            return segmentedIntrinsicSize(against: hwnd)
        case .automatic:
            let m = dropdownMetrics(against: hwnd)
            return WinSize(width: m.comboX + m.triggerW, height: m.rowH)
        }
    }

    /// Single source of truth for the dropdown control's geometry — the
    /// label offset, the measured trigger width, and the font-derived row
    /// height. Used by both `winIntrinsicSize` and `winCreateDropdownWidget`
    /// so the intrinsic report and the actual layout can't drift.
    func dropdownMetrics(against hwnd: HWND) -> (comboX: Int32, triggerW: Int32, rowH: Int32) {
        let rowH = dropdownRowHeight(hwnd)
        let label = getCurrentEnvironment().labelsHidden ? "" : self.label
        let comboX: Int32 = label.isEmpty ? 0 : measureText(label, hwnd: hwnd).width + px(8, for: hwnd)

        // Size to the widest option. Take the max of GDI and DirectWrite
        // measurements (the trigger draws with DirectWrite but the two
        // engines disagree by several px), then add a generous buffer so the
        // leading-aligned value can't clip — the same tolerance the segmented
        // control relies on.
        let fmt = D2DRenderer.shared.textFormat(for: hwnd)
        var widest: Int32 = 0
        for option in options {
            let gdi = measureText(option, hwnd: hwnd).width
            let dw = fmt.map { Int32(D2DRenderer.shared.measureText(option, format: $0).0.rounded(.up)) } ?? 0
            widest = max(widest, max(gdi, dw))
        }
        // Text region in the trigger = triggerW - leftPad(12) - chevronSlot(28).
        // Reserve widest + a small buffer there.
        let triggerW = max(px(120, for: hwnd), widest + px(12, for: hwnd) + px(28, for: hwnd) + px(12, for: hwnd))
        return (comboX, triggerW, rowH)
    }

    private func segmentedIntrinsicSize(against hwnd: HWND) -> WinSize {
        let segmentPadding = px(24, for: hwnd)
        let segmentHeight = px(28, for: hwnd)
        let label = getCurrentEnvironment().labelsHidden ? "" : self.label
        var width: Int32 = label.isEmpty ? 0 : measureText(label, hwnd: hwnd).width + px(8, for: hwnd)
        for option in options { width += measureText(option, hwnd: hwnd).width + segmentPadding }
        return WinSize(width: width, height: segmentHeight)
    }
}

/// A label with a control after it (a Picker's row), laid out again when
/// the label's natural size changes: a font around the Picker (#669). The
/// control follows the label at `gap`; both are centered in the row, which
/// is as tall as the taller and at least `minimumHeight`.
final class Win32LabeledRowInfo {
    let label: HWND
    let control: HWND
    let gap: Int32
    /// Kept above and below the control inside the row.
    let controlInset: Int32
    let minimumHeight: Int32
    var labelNatural: WinSize
    let controlSize: WinSize

    init(label: HWND, control: HWND, gap: Int32, controlInset: Int32, minimumHeight: Int32) {
        self.label = label
        self.control = control
        self.gap = gap
        self.controlInset = controlInset
        self.minimumHeight = minimumHeight
        var l = RECT(), c = RECT()
        GetWindowRect(label, &l)
        GetWindowRect(control, &c)
        labelNatural = WinSize(width: l.right - l.left, height: l.bottom - l.top)
        controlSize = WinSize(width: c.right - c.left, height: c.bottom - c.top)
    }

    var naturalSize: WinSize {
        WinSize(width: labelNatural.width + gap + controlSize.width,
                height: max(minimumHeight, labelNatural.height, controlSize.height + 2 * controlInset))
    }

    func layout(height: Int32) {
        SetWindowPos(label, nil, 0, (height - labelNatural.height) / 2, labelNatural.width, labelNatural.height,
                     UINT(SWP_NOZORDER | SWP_NOACTIVATE))
        SetWindowPos(control, nil, labelNatural.width + gap, (height - controlSize.height) / 2,
                     controlSize.width, controlSize.height, UINT(SWP_NOZORDER | SWP_NOACTIVATE))
    }
}

private let labeledRowProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    switch uMsg {
    case UINT(WM_SIZE):
        if dwRefData != 0 {
            Unmanaged<Win32LabeledRowInfo>.fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!)
                .takeUnretainedValue().layout(height: Int32(Int16(truncatingIfNeeded: (lParam >> 16) & 0xFFFF)))
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    case UINT(WM_NCDESTROY):
        if dwRefData != 0 {
            Unmanaged<Win32LabeledRowInfo>.fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!).release()
        }
        RemoveWindowSubclass(hwnd, labeledRowProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

private func win32KeepLabeledRow(_ row: HWND, label: HWND, control: HWND, gap: Int32, controlInset: Int32,
                                 minimumHeight: Int32) {
    let info = Win32LabeledRowInfo(label: label, control: control, gap: gap, controlInset: controlInset,
                                   minimumHeight: minimumHeight)
    SetWindowSubclass(row, labeledRowProc, 1, DWORD_PTR(UInt(bitPattern: Unmanaged.passRetained(info).toOpaque())))
}

/// The labeled row kept on `hwnd`, if it is one.
func win32LabeledRowInfo(of hwnd: HWND) -> Win32LabeledRowInfo? {
    var ref: DWORD_PTR = 0
    guard GetWindowSubclass(hwnd, labeledRowProc, 1, &ref), ref != 0 else { return nil }
    return Unmanaged<Win32LabeledRowInfo>.fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(ref))!)
        .takeUnretainedValue()
}

private func labeledRowWindowWidth(_ hwnd: HWND) -> Int32 { var r = RECT(); GetWindowRect(hwnd, &r); return r.right - r.left }

extension Picker: WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        let hwnd: HWND?
        switch style {
        case .segmented, .palette:
            hwnd = winCreateSegmentedWidget(in: context)
        case .automatic:
            hwnd = winCreateDropdownWidget(in: context)
        }
        if let hwnd { win32KeyControl(hwnd, Self.self) }  // #291
        return hwnd
    }

    /// True iff the caller wrapped us in `.labelsHidden()`. Mirrors the
    /// GTK4 path: the env flag is set by `LabelsHiddenView`'s Win32
    /// renderer, and both dropdown + segmented variants below suppress
    /// their inline label prefix when it's on.
    private var effectiveLabel: String {
        getCurrentEnvironment().labelsHidden ? "" : label
    }

    private func winCreateDropdownWidget(in context: RenderContext) -> HWND? {
        registerStackClassIfNeeded(hInstance: context.hInstance)

        // All geometry comes from the shared intrinsic-size metrics, so the
        // control's actual layout matches what `winIntrinsicSize` reports.
        let m = dropdownMetrics(against: context.parent)

        let container = CreateWindowExW(
            0, stackContainerClassName, nil,
            DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
            0, 0, m.comboX + m.triggerW, m.rowH,
            context.parent, nil, context.hInstance, nil
        )!
        // Inherit the footer background (else the label sits on a white box).
        winMakeDropdownContainerTransparent(container)

        // Label — rendered only when not hidden by `.labelsHidden()`.
        let displayedLabel = effectiveLabel
        var labelHwnd: HWND?
        if !displayedLabel.isEmpty {
            let labelW = measureText(displayedLabel, hwnd: context.parent).width
            labelHwnd = withBodyFont(displayedLabel.withCString(encodedAs: UTF16.self) { wstr in
                win32_CreateChildWindow(
                    win32_WC_STATIC(), wstr, DWORD(SS_LEFTNOWORDWRAP | SS_NOTIFY | SS_NOPREFIX | SS_CENTERIMAGE),
                    0, 0, labelW + px(4, for: context.parent), m.rowH,
                    container, nil, context.hInstance
                )
            })
        }

        // D2D dropdown trigger — x offset collapses to 0 when the label is
        // hidden. Replaces the dated native WC_COMBOBOX with a Direct2D
        // control + popup (see Win32DropdownPicker.swift).
        let triggerContext = RenderContext(parent: container, hInstance: context.hInstance)
        if let trigger = winCreateD2DDropdown(options: options, selected: selected,
                                              width: m.triggerW, onChanged: onChanged,
                                              in: triggerContext) {
            // 1px vertical inset so the trigger's focus ring isn't drawn on
            // the row boundary (where it would be clipped at the top).
            SetWindowPos(trigger, nil, m.comboX, 1, m.triggerW, m.rowH - 2, UINT(SWP_NOZORDER))
            if let labelHwnd {
                win32KeepLabeledRow(container, label: labelHwnd, control: trigger,
                                    gap: m.comboX - labeledRowWindowWidth(labelHwnd), controlInset: 1, minimumHeight: m.rowH)
            }
        }

        SetWindowPos(container, nil, 0, 0, m.comboX + m.triggerW, m.rowH, UINT(SWP_NOZORDER | SWP_NOMOVE))

        return container
    }

    private func winCreateSegmentedWidget(in context: RenderContext) -> HWND? {
        registerStackClassIfNeeded(hInstance: context.hInstance)
        registerD2DSurfaceClassIfNeeded(hInstance: context.hInstance)

        let container = CreateWindowExW(
            0, stackContainerClassName, nil,
            DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
            0, 0, 0, 0,
            context.parent, nil, context.hInstance, nil
        )!

        var x: Int32 = 0
        let segmentHeight = px(28, for: context.parent)
        let clampedSel = options.isEmpty ? 0 : max(0, min(selected, options.count - 1))

        // Optional label — hidden when `.labelsHidden()` wrapped us.
        let displayedLabel = effectiveLabel
        var labelHwnd: HWND?
        if !displayedLabel.isEmpty {
            let labelMeasured = measureText(displayedLabel, hwnd: context.parent)
            labelHwnd = withBodyFont(displayedLabel.withCString(encodedAs: UTF16.self) { wstr in
                win32_CreateChildWindow(
                    win32_WC_STATIC(), wstr, DWORD(SS_LEFTNOWORDWRAP | SS_NOTIFY | SS_NOPREFIX),
                    x, px(4, for: context.parent), labelMeasured.width + px(4, for: context.parent), px(20, for: context.parent),
                    container, nil, context.hInstance
                )
            })
            x += labelMeasured.width + px(8, for: context.parent)
        }

        // Compute segment widths from text measurement
        let segmentPadding = px(24, for: context.parent)
        var segmentWidths: [Int32] = []
        for option in options {
            let measured = measureText(option, hwnd: context.parent)
            segmentWidths.append(measured.width + segmentPadding)
        }
        let totalWidth = segmentWidths.reduce(0 as Int32, +)

        // D2D segmented control — single HWND drawing all segments
        let segHwnd = CreateWindowExW(
            0, d2dSurfaceClassName, nil,
            DWORD(WS_CHILD | WS_VISIBLE | WS_TABSTOP),
            x, 0, totalWidth, segmentHeight,
            container, nil, context.hInstance, nil
        )

        if let segHwnd = segHwnd {
            let state = SegmentedControlState(
                hwnd: segHwnd, segments: options, segmentWidths: segmentWidths,
                segmentHeight: segmentHeight, selected: clampedSel, onChanged: onChanged
            )
            let ptr = Unmanaged.passRetained(state).toOpaque()
            SetWindowSubclass(segHwnd, segmentedControlProc, 43, DWORD_PTR(UInt(bitPattern: ptr)))
            if let labelHwnd {
                win32KeepLabeledRow(container, label: labelHwnd, control: segHwnd,
                                    gap: x - labeledRowWindowWidth(labelHwnd), controlInset: 0, minimumHeight: segmentHeight)
            }
        }

        SetWindowPos(container, nil, 0, 0, x + totalWidth, segmentHeight,
                     UINT(SWP_NOZORDER | SWP_NOMOVE))

        return container
    }
}

// MARK: - Toolbar configuration context (TLS)

private var _toolbarConfigTlsIndex: DWORD = TlsAlloc()

private func setCurrentToolbarConfiguration(_ config: ToolbarConfiguration?) {
    // Release any existing retained box before overwriting
    if let existing = TlsGetValue(_toolbarConfigTlsIndex) {
        Unmanaged<ToolbarConfigurationBox>.fromOpaque(existing).release()
    }
    if let config = config {
        let boxed = ToolbarConfigurationBox(config)
        let ptr = Unmanaged.passRetained(boxed).toOpaque()
        TlsSetValue(_toolbarConfigTlsIndex, ptr)
    } else {
        TlsSetValue(_toolbarConfigTlsIndex, nil)
    }
}

private func getCurrentToolbarConfiguration() -> ToolbarConfiguration? {
    guard let ptr = TlsGetValue(_toolbarConfigTlsIndex) else { return nil }
    return Unmanaged<ToolbarConfigurationBox>.fromOpaque(ptr).takeUnretainedValue().value
}

private class ToolbarConfigurationBox {
    let value: ToolbarConfiguration
    init(_ value: ToolbarConfiguration) { self.value = value }
}

// MARK: - Toolbar

extension ToolbarConfigurationView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        let prev = getCurrentToolbarConfiguration()
        setCurrentToolbarConfiguration(toolbarConfiguration)
        let result = winRenderView(content, in: context)
        setCurrentToolbarConfiguration(prev)
        return result
    }
}

/// Its items and configuration are resolved in the host's body.
extension ToolbarView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        // The content and each item at paths of their own (#478): views of
        // one type in them keep their own state.
        guard let hwnd = withViewPathComponent(.child(0), { winRenderView(content, in: context) }) else { return nil }

        // Prefer the merged configuration carried by ToolbarView itself.
        // Fall back to legacy wrapper discovery so older nested shapes still work.
        let config = toolbarConfiguration == ToolbarConfiguration()
            ? (getCurrentToolbarConfiguration()
                ?? (content as? ToolbarConfigurationProvider)?.toolbarConfiguration)
            : toolbarConfiguration

        // If visibility is hidden for a target Win32 actually renders (.navigationBar
        // or .automatic), skip toolbar rendering entirely. Other targets (.bottomBar,
        // .tabBar) don't affect the Win32 toolbar.
        if config?.visibility == .hidden,
           let target = config?.visibilityTarget,
           target == .navigationBar || target == .automatic {
            return hwnd
        }

        // Filter out removed placements
        let removedPlacements = config?.removedPlacements ?? []
        // Each with its index among all the items, which gives its path: one
        // removed doesn't move the others.
        let filteredItems = toolbarItems.enumerated()
            .filter { !removedPlacements.contains($0.element.placement) }
            .map { (index: $0.offset, item: $0.element) }

        // Extract toolbar items and render them into the navigation header.
        // If we're inside a NavigationStack, add buttons to the header bar.
        // Otherwise, create a toolbar bar above the content.
        guard let navCtx = getCurrentNavigationContext() else {
            // Not inside NavigationStack — render toolbar items as an HStack above content
            return renderToolbarWithContent(hwnd: hwnd, items: filteredItems, context: context)
        }

        // Inside NavigationStack — add items to the header bar
        renderToolbarItems(filteredItems, into: navCtx, context: context)
        return hwnd
    }

    private func renderToolbarWithContent(hwnd: HWND, items: [(index: Int, item: AnyToolbarItem)],
                                          context: RenderContext) -> HWND? {
        guard !items.isEmpty else { return hwnd }
        registerStackClassIfNeeded(hInstance: context.hInstance)

        let container = CreateWindowExW(
            0, stackContainerClassName, nil,
            DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
            0, 0, 0, 0,
            context.parent, nil, context.hInstance, nil
        )!

        // Render toolbar items with placement: leading left, trailing/primary right
        let toolbarContext = RenderContext(parent: container, hInstance: context.hInstance)
        var leadingX: Int32 = 0
        var trailingRendered: [(hwnd: HWND, width: Int32)] = []
        // 28pt bar, 4pt gaps between items.
        let barH = px(28, for: context.parent)
        let itemGap = px(4, for: context.parent)

        for (index, item) in items {
            guard let itemHwnd = withViewPathComponent(.child(1 + index), {
                winRenderAnyView(item.wrapped, in: toolbarContext)
            }) else { continue }
            var r = RECT()
            GetWindowRect(itemHwnd, &r)
            let w = r.right - r.left
            switch item.placement.barEdge {
            case .leading:
                SetWindowPos(itemHwnd, nil, leadingX, 0, w, barH, UINT(SWP_NOZORDER))
                leadingX += w + itemGap
            case .trailing:
                trailingRendered.append((hwnd: itemHwnd, width: w))
            }
        }

        SetParent(hwnd, container)
        invalidateInheritedBackgrounds()
        var contentRect = RECT()
        GetWindowRect(hwnd, &contentRect)
        let contentW = max(contentRect.right - contentRect.left, leadingX + px(100, for: context.parent))

        // Position trailing items from right edge
        var trailingX = contentW - itemGap
        for item in trailingRendered.reversed() {
            trailingX -= item.width
            SetWindowPos(item.hwnd, nil, trailingX, 0, item.width, barH, UINT(SWP_NOZORDER))
            trailingX -= itemGap
        }
        let contentH = contentRect.bottom - contentRect.top
        SetWindowPos(container, nil, 0, 0, contentW, barH + contentH,
                     UINT(SWP_NOZORDER | SWP_NOMOVE))
        SetWindowPos(hwnd, nil, 0, barH, contentW, contentH, UINT(SWP_NOZORDER))
        return container
    }

    private func renderToolbarItems(_ items: [(index: Int, item: AnyToolbarItem)], into navCtx: Win32NavigationContext,
                                    context: RenderContext) {
        clearToolbarItems(from: navCtx.headerContainer)
        let headerContext = RenderContext(parent: navCtx.headerContainer, hInstance: context.hInstance)
        // Header geometry in points (the header itself is DPI-scaled): items
        // start 68pt in (past the back button), sit 2pt down, 24pt tall, 4pt apart.
        let header = navCtx.headerContainer
        let itemTop = px(2, for: header), itemH = px(24, for: header), gap = px(4, for: header)
        var leadingX = px(68, for: header)
        var trailingItems: [(hwnd: HWND, width: Int32)] = []

        for (index, item) in items {
            // Not in the content's window: its line limit, truncation and
            // alignment don't reach the items (#699).
            guard let itemHwnd = withViewPathComponent(.child(1 + index), {
                win32WithTextLayoutAround({ $0 = Win32TextLayoutAround() }) {
                    winRenderAnyView(item.wrapped, in: headerContext)
                }
            }) else { continue }
            SetPropW(itemHwnd, toolbarItemPropName, HANDLE(bitPattern: 1))
            var r = RECT()
            GetWindowRect(itemHwnd, &r)
            let w = r.right - r.left
            switch item.placement.barEdge {
            case .leading:
                SetWindowPos(itemHwnd, nil, leadingX, itemTop, w, itemH, UINT(SWP_NOZORDER))
                leadingX += w + gap
            case .trailing:
                trailingItems.append((hwnd: itemHwnd, width: w))
            }
        }

        var headerRect = RECT()
        GetClientRect(navCtx.headerContainer, &headerRect)
        var trailingX = headerRect.right - headerRect.left - gap
        for item in trailingItems.reversed() {
            trailingX -= item.width
            SetWindowPos(item.hwnd, nil, trailingX, itemTop, item.width, itemH, UINT(SWP_NOZORDER))
            trailingX -= gap
        }
    }
}

private let toolbarItemPropName: UnsafePointer<WCHAR> = {
    "SwiftUIToolbarItem".withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}()

private func clearToolbarItems(from container: HWND) {
    var toRemove: [HWND] = []
    var child = GetWindow(container, UINT(GW_CHILD))
    while let c = child {
        if GetPropW(c, toolbarItemPropName) != nil { toRemove.append(c) }
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
    for hwnd in toRemove { DestroyWindow(hwnd) }
}

extension ToolbarItem: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        winRenderView(content, in: context)
    }
}

// MARK: - Disabled

extension DisabledView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        // Compose disabled state: once disabled by an ancestor, child cannot re-enable
        let previousEnv = getCurrentEnvironment()
        var env = previousEnv
        let effectiveIsEnabled = previousEnv.isEnabled && !isDisabled
        env.isEnabled = effectiveIsEnabled
        setCurrentEnvironment(env)

        let hwnd = winRenderView(content, in: context)

        setCurrentEnvironment(previousEnv)

        // Apply Win32 enabled/disabled state to all rendered controls
        if let hwnd, !effectiveIsEnabled {
            win32DisableTree(hwnd)
        }

        return hwnd
    }
}

extension DisabledView: WinDescribable {
    /// Lets the controls inside stay on the narrow path (#79). The content is
    /// described in the same environment it is rendered in. The narrow path
    /// creates no windows, so a kept subtree stays disabled as created.
    public func winDescribeNode() -> Win32DescriptorNode {
        let previousEnv = getCurrentEnvironment()
        var env = previousEnv
        env.isEnabled = previousEnv.isEnabled && !isDisabled
        setCurrentEnvironment(env)
        defer { setCurrentEnvironment(previousEnv) }
        return Win32DescriptorNode(
            kind: .disabled,
            typeName: String(describing: Self.self),
            props: .disabled(isDisabled),
            children: [winDescribeView(content)]
        )
    }
}

/// Disable a row a lazy stack builds under `.disabled` (#619): as the rows
/// built with it.
func win32DisableLateRow(_ row: HWND) {
    var inBorderlessLabel = false
    var window = GetParent(row)
    while let w = window, !inBorderlessLabel {
        inBorderlessLabel = win32IsBorderlessLabelButton(w)
        window = GetParent(w)
    }
    win32DisableTree(row, inBorderlessLabel: inBorderlessLabel)
}

/// Recursively disable a window and all its children via EnableWindow.
private func win32DisableTree(_ hwnd: HWND, inBorderlessLabel: Bool = false) {
    // A borderless button's label keeps its own colors, as in SwiftUI: a
    // disabled Static would be drawn gray, so its Statics stay enabled. The
    // button dims a label with no color (Win32BorderlessButton.swift), and
    // any control in the label is still disabled.
    if !(inBorderlessLabel && className(of: hwnd) == "Static") {
        EnableWindow(hwnd, false)
    }
    let inLabel = inBorderlessLabel || win32IsBorderlessLabelButton(hwnd)
    var child = GetWindow(hwnd, UINT(GW_CHILD))
    while let c = child {
        win32DisableTree(c, inBorderlessLabel: inLabel)
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
}

// MARK: - ViewThatFits

/// Its children are views already, evaluated in the host's body; it reads
/// nothing of its own, also when it renders them again on resize.
extension ViewThatFits: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        guard !children.isEmpty else { return nil }
        registerStackClassIfNeeded(hInstance: context.hInstance)

        let container = CreateWindowExW(
            0, stackContainerClassName, nil,
            DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
            0, 0, 0, 0,
            context.parent, nil, context.hInstance, nil
        )!

        // Determine available space from parent. Many Win32 parents (VStack,
        // HStack) are still 0x0 during child rendering, so fall back to the
        // primary monitor work area when the parent has no size yet.
        var parentRect = RECT()
        GetClientRect(context.parent, &parentRect)
        var availW = parentRect.right - parentRect.left
        var availH = parentRect.bottom - parentRect.top
        if availW <= 0 || availH <= 0 {
            var workArea = RECT()
            SystemParametersInfoW(UINT(SPI_GETWORKAREA), 0, &workArea,
                                  UINT(SPIF_SENDCHANGE))
            availW = workArea.right - workArea.left
            availH = workArea.bottom - workArea.top
            if availW <= 0 { availW = 1920 }
            if availH <= 0 { availH = 1080 }
        }

        let childContext = RenderContext(parent: container, hInstance: context.hInstance)
        var selectedHwnd: HWND? = nil
        var selectedW: Int32 = 0
        var selectedH: Int32 = 0

        for (i, child) in children.enumerated() {
            guard let childHwnd = winRenderAnyView(child, in: childContext) else { continue }
            var r = RECT()
            GetWindowRect(childHwnd, &r)
            let childW = r.right - r.left
            let childH = r.bottom - r.top
            let isLast = i == children.count - 1

            if childW <= availW && childH <= availH || isLast {
                // This child fits, or it's the last fallback
                selectedHwnd = childHwnd
                selectedW = childW
                selectedH = childH
                // Destroy any remaining candidates (they won't be rendered)
                break
            } else {
                DestroyWindow(childHwnd)
            }
        }

        if let sel = selectedHwnd {
            SetWindowPos(sel, nil, 0, 0, selectedW, selectedH, UINT(SWP_NOZORDER))
            SetWindowPos(container, nil, 0, 0, selectedW, selectedH,
                         UINT(SWP_NOZORDER | SWP_NOMOVE))
        }

        // Store info for re-evaluation on resize
        let info = ViewThatFitsInfo(
            children: children,
            hInstance: context.hInstance,
            selectedHwnd: selectedHwnd
        )
        let infoPtr = Unmanaged.passRetained(info).toOpaque()
        SetWindowSubclass(container, viewThatFitsResizeProc, 7,
                          DWORD_PTR(UInt(bitPattern: infoPtr)))

        return container
    }
}

private class ViewThatFitsInfo {
    let children: [AnyView]
    let hInstance: HINSTANCE
    var selectedHwnd: HWND?

    init(children: [AnyView], hInstance: HINSTANCE, selectedHwnd: HWND?) {
        self.children = children
        self.hInstance = hInstance
        self.selectedHwnd = selectedHwnd
    }
}

private let viewThatFitsResizeProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    switch uMsg {
    case UINT(WM_SIZE):
        if dwRefData != 0 {
            let info = Unmanaged<ViewThatFitsInfo>.fromOpaque(
                UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
            ).takeUnretainedValue()

            let availW = Int32(win32_LOWORD(DWORD_PTR(truncatingIfNeeded: lParam)))
            let availH = Int32(win32_HIWORD(DWORD_PTR(truncatingIfNeeded: lParam)))

            // Destroy current selection
            if let sel = info.selectedHwnd {
                DestroyWindow(sel)
                info.selectedHwnd = nil
            }

            let childContext = RenderContext(parent: hwnd!, hInstance: info.hInstance)
            for (i, child) in info.children.enumerated() {
                guard let childHwnd = winRenderAnyView(child, in: childContext) else { continue }
                var r = RECT()
                GetWindowRect(childHwnd, &r)
                let childW = r.right - r.left
                let childH = r.bottom - r.top
                let isLast = i == info.children.count - 1

                if childW <= availW && childH <= availH || isLast {
                    info.selectedHwnd = childHwnd
                    SetWindowPos(childHwnd, nil, 0, 0, childW, childH, UINT(SWP_NOZORDER))
                    break
                } else {
                    DestroyWindow(childHwnd)
                }
            }
        }
        return 0

    case UINT(WM_NCDESTROY):
        if dwRefData != 0 {
            Unmanaged<ViewThatFitsInfo>.fromOpaque(
                UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
            ).release()
        }
        RemoveWindowSubclass(hwnd, viewThatFitsResizeProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

// MARK: - Phase 4D views

func winPopulateMenu(_ targetMenu: HMENU,
                     elements: [MenuElement],
                     nextMenuID: inout UINT,
                     actions: inout [UINT: () -> Void]) {
    for elem in elements {
        switch elem {
        case .item(let label, let action):
            let id = nextMenuID
            nextMenuID += 1
            _ = label.withCString(encodedAs: UTF16.self) { wstr in
                AppendMenuW(targetMenu, UINT(MF_STRING), UINT_PTR(id), wstr)
            }
            actions[id] = bindActionToCurrentEnvironment(action)
        case .divider:
            AppendMenuW(targetMenu, UINT(MF_SEPARATOR), 0, nil)
        case .submenu(let label, let children):
            if let subMenu = CreatePopupMenu() {
                winPopulateMenu(subMenu, elements: children, nextMenuID: &nextMenuID, actions: &actions)
                _ = label.withCString(encodedAs: UTF16.self) { wstr in
                    AppendMenuW(targetMenu, UINT(MF_POPUP), UINT_PTR(Int(bitPattern: subMenu)), wstr)
                }
            }
        }
    }
}

/// Its expansion and label are resolved in the host's body (a binding is
/// read by its initializer); it reads nothing of its own while rendering.
extension DisclosureGroup: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        registerStackClassIfNeeded(hInstance: context.hInstance)

        let container = CreateWindowExW(
            0, stackContainerClassName, nil,
            DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
            0, 0, 0, 0,
            context.parent, nil, context.hInstance, nil
        )!

        let controlID = nextControlID()

        // Expansion. With a binding, the app owns it. Without one, the group
        // keeps its own (#175): stored by identity in the host's pass, so a
        // rebuild keeps it, and a click stores the new value and rebuilds
        // the host. Outside a pass (no identity) it stays as built.
        var expanded = isExpanded
        let toggle: (() -> Void)?
        if let callback = onExpandedChange.map(bindActionToCurrentEnvironment) {
            let current = isExpanded
            toggle = { callback(!current) }
        } else if let lifecycle = win32CurrentPassLifecycle(),
                  let identity = lifecycle.recorder.record(Self.self) {
            let host = win32CurrentPassHost()
            let store = lifecycle.restorable
            expanded = store.value(Bool.self, for: identity) ?? isExpanded
            let now = expanded
            toggle = { [weak host] in
                store.set(!now, for: identity)
                host?.scheduleFullRebuild()
            }
        } else {
            toggle = nil
        }
        let arrow = expanded ? "▼" : "▶"

        // Header. Two shapes depending on how the DisclosureGroup was built:
        //
        //  - String form (`labelView == nil`) → one push button whose text
        //    is "arrow + title". Legacy behavior, unchanged.
        //
        //  - Label-view form (`labelView != nil`, used by `OutlineGroup`'s
        //    `DisclosureGroup(content:label:)`) → a compact arrow toggle
        //    button followed by the *rendered label view*. Previously this
        //    path fell through to the string form with an empty `title`, so
        //    every label-view row collapsed to a bare "▶" and lost its
        //    badge / icon / name. Rendering `labelView` restores the row.
        var headerW: Int32
        var headerH: Int32

        if let labelView {
            let arrowMeasured = measureText(arrow, hwnd: context.parent)
            let arrowW = arrowMeasured.width + px(14, for: context.parent)
            let arrowH = arrowMeasured.height + px(8, for: context.parent)

            let arrowHwnd = arrow.withCString(encodedAs: UTF16.self) { wstr in
                win32_CreateChildWindow(
                    win32_WC_BUTTON(), wstr, DWORD(BS_PUSHBUTTON),
                    0, 0, arrowW, arrowH,
                    container, HMENU(bitPattern: UInt(controlID)), context.hInstance
                )
            }

            // Render the label view beside the arrow.
            let labelContext = RenderContext(parent: container, hInstance: context.hInstance)
            var labelW: Int32 = 0
            var labelH: Int32 = arrowH
            // The label and the content at paths of their own (#478).
            let labelHwnd = withViewPathComponent(.child(0)) { winRenderAnyView(labelView, in: labelContext) }
            if let labelHwnd {
                var lr = RECT()
                GetWindowRect(labelHwnd, &lr)
                labelW = lr.right - lr.left
                labelH = lr.bottom - lr.top
            }

            // Vertically center both the arrow and the label within the row,
            // so the arrow doesn't sit top-aligned next to a taller label
            // (badge + icon + text is normally taller than the bare arrow).
            let rowH = max(arrowH, labelH)
            if let arrowHwnd {
                assignOwnedFont(createHFont(for: .body, hwnd: arrowHwnd), to: arrowHwnd)
                SetWindowPos(arrowHwnd, nil, 0, max(0, (rowH - arrowH) / 2),
                             arrowW, arrowH, UINT(SWP_NOZORDER))
            }
            if let labelHwnd {
                SetWindowPos(labelHwnd, nil, arrowW + px(4, for: context.parent), max(0, (rowH - labelH) / 2),
                             labelW, labelH, UINT(SWP_NOZORDER))
            }
            headerH = rowH
            headerW = arrowW + px(4, for: context.parent) + labelW
        } else {
            let btnText = "\(arrow) \(title)"
            let measured = measureText(btnText, hwnd: context.parent)
            let headerHwnd = btnText.withCString(encodedAs: UTF16.self) { wstr in
                win32_CreateChildWindow(
                    win32_WC_BUTTON(), wstr, DWORD(BS_PUSHBUTTON),
                    0, 0, measured.width + px(16, for: context.parent), measured.height + px(8, for: context.parent),
                    container, HMENU(bitPattern: UInt(controlID)), context.hInstance
                )
            }
            if let headerHwnd {
                assignOwnedFont(createHFont(for: .body, hwnd: headerHwnd), to: headerHwnd)
            }
            headerH = measured.height + px(8, for: context.parent)
            headerW = measured.width + px(20, for: context.parent)
        }

        registerCommandHandler(controlID: controlID) {
            toggle?()
        }

        // Content (shown only if expanded)
        var totalH = headerH + px(4, for: context.parent)
        if expanded {
            let childContext = RenderContext(parent: container, hInstance: context.hInstance)
            if let childHwnd = withViewPathComponent(.child(labelView == nil ? 0 : 1), {
                winRenderView(content, in: childContext)
            }) {
                var r = RECT()
                GetWindowRect(childHwnd, &r)
                let ch = r.bottom - r.top
                let cw = r.right - r.left
                SetWindowPos(childHwnd, nil, px(8, for: context.parent), totalH, cw, ch, UINT(SWP_NOZORDER))
                totalH += ch
            }
        }

        SetWindowPos(container, nil, 0, 0, max(headerW, px(200, for: context.parent)), totalH,
                     UINT(SWP_NOZORDER | SWP_NOMOVE))

        return container
    }
}

extension DatePicker: WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        registerStackClassIfNeeded(hInstance: context.hInstance)
        let container = CreateWindowExW(
            0, stackContainerClassName, nil,
            DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
            0, 0, px(250, for: context.parent), px(24, for: context.parent),
            context.parent, nil, context.hInstance, nil
        )!

        let labelText = title
        let labelMeasured = measureText(labelText, hwnd: context.parent)
        _ = withBodyFont(labelText.withCString(encodedAs: UTF16.self) { wstr in
            win32_CreateChildWindow(
                win32_WC_STATIC(), wstr, DWORD(SS_LEFTNOWORDWRAP | SS_NOTIFY | SS_NOPREFIX),
                0, px(2, for: context.parent), labelMeasured.width + px(4, for: context.parent), px(20, for: context.parent),
                container, nil, context.hInstance
            )
        })

        let dtpClass: [WCHAR] = Array("SysDateTimePick32".utf16) + [0]
        let dtp = withBodyFont(dtpClass.withUnsafeBufferPointer { ptr in
            CreateWindowExW(
                0, ptr.baseAddress!, nil,
                DWORD(WS_CHILD | WS_VISIBLE | WS_TABSTOP),
                labelMeasured.width + px(8, for: context.parent), 0, px(150, for: context.parent), px(24, for: context.parent),
                container, nil, context.hInstance, nil
            )
        })

        // Initialize control from binding value
        if let dtp = dtp, let sel = selection {
            let dc = sel.wrappedValue
            var st = SYSTEMTIME()
            st.wYear = WORD(dc.year); st.wMonth = WORD(dc.month); st.wDay = WORD(dc.day)
            withUnsafePointer(to: st) { stPtr in
                _ = SendMessageW(dtp, UINT(DTM_SETSYSTEMTIME), 0,
                                 LPARAM(Int(bitPattern: stPtr)))
            }
        }

        // Wire DTN_DATETIMECHANGE → DateComponents binding/callback
        if let dtp = dtp {
            let sel = selection
            let cb = onChange
            let info = DatePickerNotifyInfo(selection: sel, onChange: cb, dtp: dtp)
            let infoPtr = Unmanaged.passRetained(info).toOpaque()
            SetWindowSubclass(container, datePickerNotifyProc, 43, DWORD_PTR(UInt(bitPattern: infoPtr)))
        }
        win32KeyControl(container, Self.self)  // #291
        return container
    }
}

private class DatePickerNotifyInfo {
    let selection: Binding<SwiftOpenUI.DateComponents>?
    let onChange: ((SwiftOpenUI.DateComponents) -> Void)?
    let dtp: HWND
    init(selection: Binding<SwiftOpenUI.DateComponents>?, onChange: ((SwiftOpenUI.DateComponents) -> Void)?, dtp: HWND) {
        self.selection = selection
        self.onChange = onChange
        self.dtp = dtp
    }
}

private let datePickerNotifyProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    switch uMsg {
    case UINT(WM_NOTIFY):
        if dwRefData != 0 {
            let nmhdr = UnsafePointer<NMHDR>(bitPattern: Int(lParam))
            if let nmhdr = nmhdr, nmhdr.pointee.code == UINT(DTN_DATETIMECHANGE) {
                let info = Unmanaged<DatePickerNotifyInfo>.fromOpaque(
                    UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
                ).takeUnretainedValue()
                var st = SYSTEMTIME()
                withUnsafeMutablePointer(to: &st) { stPtr in
                    _ = SendMessageW(info.dtp, UINT(DTM_GETSYSTEMTIME), 0,
                                     LPARAM(Int(bitPattern: stPtr)))
                }
                let dc = SwiftOpenUI.DateComponents(year: Int(st.wYear), month: Int(st.wMonth), day: Int(st.wDay))
                info.selection?.wrappedValue = dc
                info.onChange?(dc)
            }
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    case UINT(WM_NCDESTROY):
        if dwRefData != 0 {
            Unmanaged<DatePickerNotifyInfo>.fromOpaque(
                UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
            ).release()
        }
        RemoveWindowSubclass(hwnd, datePickerNotifyProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

extension LazyVStack: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        let items = win32ShownLazyItems(self.items)
        // In a vertical ScrollView: virtualized, rows built as they scroll
        // into view (#287).
        if let lazy = winCreateVirtualizedLazyVStack(items: items, contentBuilder: contentBuilder,
                                                     alignment: alignment, spacing: spacing, in: context) {
            return lazy
        }
        // Elsewhere, non-virtualized: render all items in a ScrollView + VStack
        let vstack = VStack(alignment: alignment, spacing: spacing) {
            ForEach(0..<items.count) { i in contentBuilder(items[i]) }
        }
        let scrollView = ScrollView(.vertical) { vstack }
        return winRenderView(scrollView, in: context)
    }
}

extension LazyHStack: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        let items = win32ShownLazyItems(self.items)
        // In a horizontal ScrollView: virtualized, items built as they
        // scroll into view (#287).
        if let lazy = winCreateVirtualizedLazyHStack(items: items, contentBuilder: contentBuilder,
                                                     alignment: alignment, spacing: spacing, in: context) {
            return lazy
        }
        let hstack = HStack(alignment: alignment, spacing: spacing) {
            ForEach(0..<items.count) { i in contentBuilder(items[i]) }
        }
        return winRenderView(hstack, in: context)
    }
}

/// A rendered grid cell: its HWND, column span, and natural size.
/// A Grid's cells and natural column widths, kept on its window so it can
/// lay them out again when resized (#266).
final class Win32GridLayoutInfo {
    fileprivate var rows: [[GridCellInfo]]
    private(set) var columnWidths: [Int32]
    let hSpacing: Int32
    let vSpacing: Int32
    /// A flexible full-width row: the grid takes the width offered.
    let widens: Bool
    /// Rows that are one view spanning every column.
    private let fullWidthRows: [Int]
    private let minimumColumnWidth: Int32

    fileprivate init(rows: [[GridCellInfo]], hSpacing: Int32, vSpacing: Int32, fullWidthRows: [Int],
                     minimumColumnWidth: Int32) {
        self.rows = rows
        self.hSpacing = hSpacing
        self.vSpacing = vSpacing
        self.fullWidthRows = fullWidthRows
        self.minimumColumnWidth = minimumColumnWidth
        // A full-width row that is flexible (a Divider, a Color with only a
        // height) makes the grid take the width offered, as in SwiftUI.
        widens = fullWidthRows.contains { row in rows[row].contains { shouldExpandWidth($0.hwnd) } }
        columnWidths = []
        columnWidths = naturalColumnWidths()
    }

    /// Each column as wide as its widest cell that spans only it; a
    /// spanning cell wider than its columns widens them equally (core's
    /// computeExplicitGridLayout, #250), the remainder to the first ones. A
    /// flexible full-width row doesn't: it takes the grid's width instead
    /// (#266).
    private func naturalColumnWidths() -> [Int32] {
        let count = max(1, rows.enumerated().filter { !fullWidthRows.contains($0.offset) }
            .map { $0.element.reduce(0) { $0 + $1.span } }.max() ?? 0)
        var widths = [Int32](repeating: 0, count: count)
        for cells in rows {
            var col = 0
            for cell in cells {
                if cell.span == 1, col < count { widths[col] = max(widths[col], cell.naturalWidth) }
                col += cell.span
            }
        }
        for i in widths.indices where widths[i] == 0 { widths[i] = minimumColumnWidth }
        for (rowIndex, cells) in rows.enumerated() {
            var col = 0
            for cell in cells {
                if cell.span > 1, !(fullWidthRows.contains(rowIndex) && shouldExpandWidth(cell.hwnd)) {
                    let spanned = col..<min(count, col + cell.span)
                    let current = spanned.reduce(Int32(0)) { $0 + widths[$1] }
                        + hSpacing * Int32(max(spanned.count - 1, 0))
                    if cell.naturalWidth > current, !spanned.isEmpty {
                        let extra = cell.naturalWidth - current
                        let each = extra / Int32(spanned.count)
                        for (k, index) in spanned.enumerated() {
                            widths[index] += each + (Int32(k) < extra % Int32(spanned.count) ? 1 : 0)
                        }
                    }
                }
                col += cell.span
            }
        }
        return widths
    }

    /// A cell's natural size changed (a font around the grid, a text that
    /// changed later): its column and row follow (#669). Returns the grid's
    /// new natural size.
    func cellNaturalSizeChanged(_ hwnd: HWND, to natural: WinSize) -> WinSize {
        for r in rows.indices {
            if let c = rows[r].firstIndex(where: { $0.hwnd == hwnd }) {
                rows[r][c].naturalWidth = natural.width
                rows[r][c].naturalHeight = natural.height
                columnWidths = naturalColumnWidths()
            }
        }
        return naturalSize
    }

    var naturalSize: WinSize {
        let width = columnWidths.reduce(0, +) + hSpacing * Int32(max(columnWidths.count - 1, 0))
        let rowHeights = rows.map { $0.map(\.naturalHeight).max() ?? 0 }
        let height = rowHeights.reduce(0, +) + vSpacing * Int32(max(rowHeights.count - 1, 0))
        return WinSize(width: width, height: height)
    }

    /// The column widths at `width`: the natural ones, plus an equal share
    /// of the width past them when the grid widens (the remainder to the
    /// first columns), as SwiftUI splits it (#266, report 90).
    func columnWidths(at width: Int32) -> [Int32] {
        let extra = width - naturalSize.width
        guard widens, extra > 0, !columnWidths.isEmpty else { return columnWidths }
        let count = Int32(columnWidths.count)
        return columnWidths.enumerated().map { k, natural in
            natural + extra / count + (Int32(k) < extra % count ? 1 : 0)
        }
    }
}

/// Place a Grid's cells at `width`. A cell that expands across fills its
/// columns; another keeps its natural width, centered in them, as SwiftUI's
/// default alignment puts it (#266). Each row is as tall as its tallest cell;
/// cells sit at its top.
private func win32LayoutGrid(_ info: Win32GridLayoutInfo, width: Int32) {
    let widths = info.columnWidths(at: width)
    var y: Int32 = 0
    for cells in info.rows {
        var x: Int32 = 0
        var rowH: Int32 = 0
        var col = 0
        for cell in cells {
            let spanned = col..<min(widths.count, col + cell.span)
            let spanW = spanned.reduce(Int32(0)) { $0 + widths[$1] }
                + info.hSpacing * Int32(max(spanned.count - 1, 0))
            let cellW = shouldExpandWidth(cell.hwnd) ? spanW : min(cell.naturalWidth, spanW)
            SetWindowPos(cell.hwnd, nil, x + (spanW - cellW) / 2, y, cellW, cell.naturalHeight,
                         UINT(SWP_NOZORDER | SWP_NOACTIVATE))
            x += spanW + info.hSpacing
            rowH = max(rowH, cell.naturalHeight)
            col += cell.span
        }
        y += rowH + info.vSpacing
    }
}

/// Lays a Grid out again when it is resized (#266).
private let gridLayoutProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, dwRefData) in
    switch uMsg {
    case UINT(WM_SIZE):
        if dwRefData != 0, let hwnd {
            let info = Unmanaged<Win32GridLayoutInfo>
                .fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!).takeUnretainedValue()
            var rect = RECT()
            GetClientRect(hwnd, &rect)
            win32LayoutGrid(info, width: rect.right - rect.left)
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    case UINT(WM_NCDESTROY):
        if dwRefData != 0 {
            Unmanaged<Win32GridLayoutInfo>
                .fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!).release()
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

fileprivate struct GridCellInfo {
    let hwnd: HWND
    var span: Int
    var naturalWidth: Int32
    var naturalHeight: Int32
}

/// The layout a Grid keeps on its window, if `hwnd` is one.
func win32GridLayoutInfo(of hwnd: HWND) -> Win32GridLayoutInfo? {
    var ref: DWORD_PTR = 0
    guard GetWindowSubclass(hwnd, gridLayoutProc, 1, &ref), ref != 0 else { return nil }
    return Unmanaged<Win32GridLayoutInfo>.fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(ref))!)
        .takeUnretainedValue()
}

/// Extract cells from a GridRow, unwrapping GridCellSpanView to get span metadata.
/// A Grid's rows, each with its path: list content's views, however its
/// lists are nested or modified (a `ForEach` with two rows per element),
/// else the content itself. A GridRow stays whole, modified too: its cells
/// are `gridRowCells(of:)`. Any other view, even a stack with children of
/// its own, is one row (#261).
private func win32GridRows(of content: any View) -> [(path: ViewPath, view: any View, cells: [(path: ViewPath, view: any View)]?)] {
    // Each row's cells once: they evaluate the bodies of custom views.
    if let cells = withViewPath(ViewPath([.child(0)]), { win32GridRowCells(of: content) }) {
        return [(ViewPath([.child(0)]), content, cells)]
    }
    let rows = win32LayoutElements(of: content, keepingRows: true) ?? [(ViewPath([.child(0)]), content)]
    return rows.map { row in (row.path, row.view, withViewPath(row.path) { win32GridRowCells(of: row.view) }) }
}

/// Render a row's cells, each at its path, with its column span.
private func win32RenderGridCells(_ cellViews: [(path: ViewPath, view: any View)],
                                  in context: RenderContext) -> [GridCellInfo] {
    var cells: [GridCellInfo] = []
    for (path, cellView) in cellViews {
        func renderCell<C: View>(_ c: C) {
            // Check if the cell has a column span via GridCellSpanView
            let span: Int
            let viewToRender: any View
            if let spanView = c as? GridCellSpanProvider {
                span = spanView.gridColumnSpan
                // Unwrap the GridCellSpanView to get the actual content
                let mirror = Mirror(reflecting: c)
                if let content = mirror.children.first(where: { $0.label == "content" })?.value as? any View {
                    viewToRender = content
                } else {
                    viewToRender = c
                }
            } else {
                span = 1
                viewToRender = c
            }

            if let hwnd = winRenderAnyView(viewToRender, in: context) {
                var r = RECT()
                GetWindowRect(hwnd, &r)
                cells.append(GridCellInfo(
                    hwnd: hwnd,
                    span: span,
                    naturalWidth: r.right - r.left,
                    naturalHeight: r.bottom - r.top
                ))
            }
        }
        withViewPath(path) { renderCell(cellView) }
    }
    return cells
}

extension Grid: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        // Spacing is in logical points; convert once.
        let hSpacing = px(Double(self.hSpacing), for: context.parent)
        let vSpacing = px(Double(self.vSpacing), for: context.parent)
        registerStackClassIfNeeded(hInstance: context.hInstance)

        let container = CreateWindowExW(
            0, stackContainerClassName, nil,
            DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
            0, 0, 0, 0,
            context.parent, nil, context.hInstance, nil
        )!

        let childContext = RenderContext(parent: container, hInstance: context.hInstance)

        // The grid's rows: each GridRow (explicit rows), or the flat children
        // in rows of `columns` (auto-wrap). Both lay out the same way, each
        // column as wide as its widest cell, as core's computeGridLayout and
        // computeExplicitGridLayout do. Auto-wrap used to lay out each row on
        // its own, so its columns didn't line up across rows.
        // Each row and cell at its element's path, so its state follows it
        // when others are inserted, removed or reordered, or an `if` comes
        // before it (RFC #37). Explicit rows: the GridRows, a GridRow's cells
        // its elements. Auto-wrap: the flat elements, `columns` to a row.
        let rowChildren: [(path: ViewPath, cells: [(path: ViewPath, view: any View)], isFullWidth: Bool)] =
            win32TrackOwnReads {
                let elements = win32GridRows(of: content)
                if useExplicitRows {
                    return elements.map { row in
                        // A GridRow's cells: each view of its lists, with
                        // its modifiers (#503). A child that isn't a GridRow
                        // (a Divider, say) is one cell spanning every
                        // column, as in SwiftUI.
                        guard let cells = row.cells else {
                            return (row.path, [(ViewPath([]), row.view)], true)
                        }
                        return (row.path, cells, false)
                    }
                }
                return stride(from: 0, to: elements.count, by: columns).map { start in
                    (ViewPath([]), elements[start..<min(start + columns, elements.count)].map { ($0.path, $0.view) }, false)
                }
            }
        do {

            // Pass 1: Extract all cells per row to determine max column count
            //         and measure natural column widths
            var allRowCells: [[GridCellInfo]] = []
            var maxLogicalCols = 0
            // Rows that are one view spanning every column.
            var fullWidthRows: [Int] = []

            for row in rowChildren {
                let cells = withViewPath(row.path) { win32RenderGridCells(row.cells, in: childContext) }
                if row.isFullWidth {
                    fullWidthRows.append(allRowCells.count)
                } else {
                    maxLogicalCols = max(maxLogicalCols, cells.reduce(0) { $0 + $1.span })
                }
                allRowCells.append(cells)
            }
            maxLogicalCols = max(maxLogicalCols, 1)
            for row in fullWidthRows {
                for i in allRowCells[row].indices { allRowCells[row][i].span = maxLogicalCols }
            }

            // Pass 2: each column's natural width (Win32GridLayoutInfo). Pass
            // 3: place the cells, now and on every resize (#266); the extra
            // width of a grid that widens is split equally across the
            // columns.
            let info = Win32GridLayoutInfo(rows: allRowCells, hSpacing: Int32(hSpacing), vSpacing: Int32(vSpacing),
                                           fullWidthRows: fullWidthRows,
                                           minimumColumnWidth: px(40, for: context.parent))
            let widens = info.widens
            let natural = info.naturalSize
            win32LayoutGrid(info, width: natural.width)
            if widens { markExpandWidth(container) }
            let infoPtr = Unmanaged.passRetained(info).toOpaque()
            SetWindowSubclass(container, gridLayoutProc, 1, DWORD_PTR(UInt(bitPattern: infoPtr)))
            SetWindowPos(container, nil, 0, 0, natural.width, natural.height,
                         UINT(SWP_NOZORDER | SWP_NOMOVE))
        }

        return container
    }
}

extension GridRow: WinRendersChildrenUntracked, WinRenderable {
    /// Outside a Grid, a GridRow acts like a Group, as in SwiftUI (#261):
    /// rendered on its own, its cells in a vertical box, as a bare Group's
    /// are. In a stack, winRenderChildren splices its cells instead. A Grid
    /// reads its rows' cells itself and never renders a GridRow.
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        winRenderDistributedList(win32LayoutElements(of: self) ?? [], in: context)
    }
}

extension GridCellSpanView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        // Render the wrapped content — span metadata is consumed by Grid
        return winRenderView(content, in: context)
    }
}

extension LazyVGrid: WinRendersChildrenUntracked, WinRenderable {
    /// Columns from the GridItems across the grid's width (#296). In a
    /// vertical ScrollView, lines are built as they scroll into view (#287).
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        let items = win32ShownLazyItems(self.items)
        if let lazy = winCreateVirtualizedLazyVGrid(
            items: items, contentBuilder: contentBuilder, columns: gridItems,
            defaultAlignment: win32GridAlignment(alignment), spacing: spacing, in: context) {
            return lazy
        }
        return winCreateLazyGrid(items: items, contentBuilder: contentBuilder, gridItems: gridItems,
                          trackAxis: .horizontal, defaultAlignment: win32GridAlignment(alignment),
                          spacing: spacing, in: context)
    }
}

extension LazyHGrid: WinRendersChildrenUntracked, WinRenderable {
    /// Rows from the GridItems down the grid's height, filled a column at
    /// a time (#296). In a horizontal ScrollView, columns are built as they
    /// scroll into view (#287).
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        let items = win32ShownLazyItems(self.items)
        if let lazy = winCreateVirtualizedLazyHGrid(
            items: items, contentBuilder: contentBuilder, rows: gridItems,
            defaultAlignment: win32GridAlignment(alignment), spacing: spacing, in: context) {
            return lazy
        }
        return winCreateLazyGrid(items: items, contentBuilder: contentBuilder, gridItems: gridItems,
                          trackAxis: .vertical, defaultAlignment: win32GridAlignment(alignment),
                          spacing: spacing, in: context)
    }
}

// MARK: - NavigationSplitView state and layout

/// Extract column width provider from a view tree via Mirror walking.
private func winExtractColumnWidthProvider(from view: Any, depth: Int = 0) -> NavigationSplitViewColumnWidthProvider? {
    guard depth < 20 else { return nil }
    if let provider = view as? NavigationSplitViewColumnWidthProvider {
        return provider
    }
    let mirror = Mirror(reflecting: view)
    for child in mirror.children {
        if let provider = child.value as? NavigationSplitViewColumnWidthProvider {
            return provider
        }
    }
    for child in mirror.children {
        if child.value is any View {
            if let result = winExtractColumnWidthProvider(from: child.value, depth: depth + 1) {
                return result
            }
        }
    }
    return nil
}

/// State for a NavigationSplitView container HWND.
final class SplitViewState {
    var sidebarHwnd: HWND?
    var contentHwnd: HWND?   // nil in 2-column mode
    var detailHwnd: HWND?

    // Column widths (in pixels)
    var sidebarWidth: Int32
    var contentWidth: Int32  // 0 in 2-column mode

    // Constraints from .navigationSplitViewColumnWidth()
    var sidebarMinWidth: Int32
    var sidebarMaxWidth: Int32
    var contentMinWidth: Int32
    var contentMaxWidth: Int32

    // Divider dragging
    var draggingDivider: Int = 0  // 0=none, 1=first divider, 2=second divider
    let dividerWidth: Int32  // visible divider width (4pt)
    let minDetailWidth: Int32  // detail column never shrinks below this (50pt)
    let hitSlopExtra: Int32  // extra divider grab area (2pt)
    let hasContentColumn: Bool

    // Actual laid-out widths (after clamping to container), used for hit-testing
    var layoutSidebarW: Int32 = 0
    var layoutContentW: Int32 = 0

    // Visibility
    var visibility: NavigationSplitViewVisibility = .automatic

    /// Widths are pixels; `scale` converts the built-in point defaults.
    init(hasContentColumn: Bool, sidebarWidth: Int32, contentWidth: Int32, scale: Double) {
        let p = { (points: Double) in Int32((points * scale).rounded()) }
        self.hasContentColumn = hasContentColumn
        self.sidebarWidth = sidebarWidth
        self.contentWidth = contentWidth
        self.sidebarMinWidth = p(100)
        self.sidebarMaxWidth = p(600)
        self.contentMinWidth = p(100)
        self.contentMaxWidth = p(600)
        self.dividerWidth = p(4)
        self.minDetailWidth = p(50)
        self.hitSlopExtra = p(2)
    }

    /// Perform layout: position sidebar, content, and detail within the container.
    /// Updates `layoutSidebarW` / `layoutContentW` for accurate hit-testing.
    func layout(containerW: Int32, containerH: Int32) {
        let effectiveVisibility = visibility

        switch effectiveVisibility {
        case .detailOnly:
            layoutSidebarW = 0
            layoutContentW = 0
            if let sh = sidebarHwnd { ShowWindow(sh, SW_HIDE) }
            if let ch = contentHwnd { ShowWindow(ch, SW_HIDE) }
            if let dh = detailHwnd {
                ShowWindow(dh, SW_SHOW)
                SetWindowPos(dh, nil, 0, 0, containerW, containerH, UINT(SWP_NOZORDER))
            }

        case .doubleColumn where hasContentColumn:
            // Show sidebar + detail, hide content
            if let ch = contentHwnd { ShowWindow(ch, SW_HIDE) }
            let sw = min(sidebarWidth, containerW - minDetailWidth)
            layoutSidebarW = sw
            layoutContentW = 0
            if let sh = sidebarHwnd {
                ShowWindow(sh, SW_SHOW)
                SetWindowPos(sh, nil, 0, 0, sw, containerH, UINT(SWP_NOZORDER))
            }
            if let dh = detailHwnd {
                ShowWindow(dh, SW_SHOW)
                let detailX = sw + dividerWidth
                SetWindowPos(dh, nil, detailX, 0, max(0, containerW - detailX), containerH,
                             UINT(SWP_NOZORDER))
            }

        default:
            // .automatic, .all, .doubleColumn (2-col)
            if hasContentColumn {
                let sw = min(sidebarWidth, containerW / 3)
                let cw = min(contentWidth, containerW / 3)
                layoutSidebarW = sw
                layoutContentW = cw
                let detailX = sw + dividerWidth + cw + dividerWidth

                if let sh = sidebarHwnd {
                    ShowWindow(sh, SW_SHOW)
                    SetWindowPos(sh, nil, 0, 0, sw, containerH, UINT(SWP_NOZORDER))
                }
                if let ch = contentHwnd {
                    ShowWindow(ch, SW_SHOW)
                    SetWindowPos(ch, nil, sw + dividerWidth, 0, cw, containerH, UINT(SWP_NOZORDER))
                }
                if let dh = detailHwnd {
                    ShowWindow(dh, SW_SHOW)
                    SetWindowPos(dh, nil, detailX, 0, max(0, containerW - detailX), containerH,
                                 UINT(SWP_NOZORDER))
                }
            } else {
                let sw = min(sidebarWidth, containerW - minDetailWidth)
                layoutSidebarW = sw
                layoutContentW = 0
                if let sh = sidebarHwnd {
                    ShowWindow(sh, SW_SHOW)
                    SetWindowPos(sh, nil, 0, 0, sw, containerH, UINT(SWP_NOZORDER))
                }
                if let dh = detailHwnd {
                    ShowWindow(dh, SW_SHOW)
                    let detailX = sw + dividerWidth
                    SetWindowPos(dh, nil, detailX, 0, max(0, containerW - detailX), containerH,
                                 UINT(SWP_NOZORDER))
                }
            }
        }
    }

    /// Returns which divider (1 or 2) is at the given x position, or 0 if none.
    /// Uses the actual laid-out widths, not the unclamped stored widths.
    func hitTestDivider(x: Int32) -> Int {
        let hitSlop = dividerWidth + hitSlopExtra
        if hasContentColumn && visibility != .doubleColumn && visibility != .detailOnly {
            // 3-column: two dividers at actual laid-out positions
            let div1 = layoutSidebarW
            let div2 = layoutSidebarW + dividerWidth + layoutContentW
            if abs(x - div1) <= hitSlop { return 1 }
            if abs(x - div2) <= hitSlop { return 2 }
        } else if visibility != .detailOnly {
            let div1 = layoutSidebarW
            if abs(x - div1) <= hitSlop { return 1 }
        }
        return 0
    }

    /// Clamp sidebar/content width to min/max constraints.
    func clampWidths() {
        sidebarWidth = max(sidebarMinWidth, min(sidebarMaxWidth, sidebarWidth))
        if hasContentColumn {
            contentWidth = max(contentMinWidth, min(contentMaxWidth, contentWidth))
        }
    }
}

/// A NavigationSplitView container's state, or nil if `hwnd` isn't one.
func win32SplitViewState(of hwnd: HWND) -> SplitViewState? {
    var ref: DWORD_PTR = 0
    guard GetWindowSubclass(hwnd, splitViewLayoutProc, 50, &ref), ref != 0 else { return nil }
    return Unmanaged<SplitViewState>.fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(ref))!)
        .takeUnretainedValue()
}

/// Subclass proc for NavigationSplitView container — handles resize, divider drag, and message forwarding.
private let splitViewLayoutProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    guard dwRefData != 0 else { return DefSubclassProc(hwnd, uMsg, wParam, lParam) }

    let state = Unmanaged<SplitViewState>.fromOpaque(
        UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
    ).takeUnretainedValue()

    switch uMsg {
    case UINT(WM_SIZE):
        var rect = RECT()
        GetClientRect(hwnd, &rect)
        state.layout(containerW: rect.right, containerH: rect.bottom)
        InvalidateRect(hwnd, nil, false)  // repaint dividers
        return 0

    case UINT(WM_PAINT):
        // Draw visible divider lines
        var ps = PAINTSTRUCT()
        let hdc = BeginPaint(hwnd, &ps)

        var rect = RECT()
        GetClientRect(hwnd, &rect)
        let h = rect.bottom

        let dividerBrush = CreateSolidBrush(win32_RGB(210, 210, 215))

        if state.visibility != .detailOnly {
            // First divider after sidebar
            let div1X = state.layoutSidebarW
            if div1X > 0 {
                var divRect = RECT(left: div1X, top: 0,
                                   right: div1X + state.dividerWidth, bottom: h)
                FillRect(hdc, &divRect, dividerBrush)
            }

            // Second divider after content (3-column only)
            if state.hasContentColumn && state.layoutContentW > 0
               && state.visibility != .doubleColumn {
                let div2X = state.layoutSidebarW + state.dividerWidth + state.layoutContentW
                var divRect = RECT(left: div2X, top: 0,
                                   right: div2X + state.dividerWidth, bottom: h)
                FillRect(hdc, &divRect, dividerBrush)
            }
        }

        DeleteObject(dividerBrush)
        EndPaint(hwnd, &ps)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    case UINT(WM_LBUTTONDOWN):
        // Signed: a captured drag left of the window is negative.
        let x = Int32(Int16(truncatingIfNeeded: win32_LOWORD(DWORD_PTR(truncatingIfNeeded: lParam))))
        let divider = state.hitTestDivider(x: x)
        if divider > 0 {
            state.draggingDivider = divider
            SetCapture(hwnd)
            return 0
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    case UINT(WM_MOUSEMOVE):
        // Signed: a captured drag left of the window is negative.
        let x = Int32(Int16(truncatingIfNeeded: win32_LOWORD(DWORD_PTR(truncatingIfNeeded: lParam))))
        if state.draggingDivider > 0 {
            if state.draggingDivider == 1 {
                state.sidebarWidth = max(state.sidebarMinWidth, x)
                state.clampWidths()
            } else if state.draggingDivider == 2, state.hasContentColumn {
                let contentStart = state.layoutSidebarW + state.dividerWidth
                state.contentWidth = max(state.contentMinWidth, x - contentStart)
                state.clampWidths()
            }
            var rect = RECT()
            GetClientRect(hwnd, &rect)
            state.layout(containerW: rect.right, containerH: rect.bottom)
            return 0
        }
        // Set resize cursor when hovering over divider
        let divider = state.hitTestDivider(x: x)
        if divider > 0 {
            SetCursor(LoadCursorW(nil, win32_IDC_SIZEWE()))
            return 0
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    case UINT(WM_LBUTTONUP):
        if state.draggingDivider > 0 {
            state.draggingDivider = 0
            ReleaseCapture()
            return 0
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    case UINT(WM_SETCURSOR):
        // Let WM_MOUSEMOVE handle cursor changes for divider area
        if state.draggingDivider > 0 {
            SetCursor(LoadCursorW(nil, win32_IDC_SIZEWE()))
            return 1  // handled
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    case UINT(WM_COMMAND):
        if let parent = GetParent(hwnd) {
            return SendMessageW(parent, uMsg, wParam, lParam)
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    case UINT(WM_CTLCOLORSTATIC):
        let parentHwnd = GetParent(hwnd)
        if let parentHwnd = parentHwnd {
            return SendMessageW(parentHwnd, uMsg, wParam, lParam)
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    case UINT(WM_NCDESTROY):
        Unmanaged<SplitViewState>.fromOpaque(
            UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
        ).release()
        RemoveWindowSubclass(hwnd, splitViewLayoutProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

extension NavigationSplitView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        registerStackClassIfNeeded(hInstance: context.hInstance)

        let container = CreateWindowExW(
            0, stackContainerClassName, nil,
            DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
            0, 0, 0, 0,
            context.parent, nil, context.hInstance, nil
        )!

        let childContext = RenderContext(parent: container, hInstance: context.hInstance)

        // Render columns
        // Each column at its own path (#478).
        let sidebarHwnd = withViewPathComponent(.child(0)) { winRenderView(sidebar, in: childContext) }
        let contentHwnd = hasContentColumn
            ? withViewPathComponent(.child(1)) { winRenderView(content, in: childContext) } : nil
        let detailHwnd = withViewPathComponent(.child(2)) { winRenderView(detail, in: childContext) }

        // Extract column width constraints from modifier chain
        // The columns' providers (found through their bodies) and the
        // visibility binding are the host's reads.
        let sidebarProvider = win32TrackOwnReads { winExtractColumnWidthProvider(from: sidebar) }
        // Column widths are logical points.
        let sidebarW = px(sidebarProvider?.columnIdealWidth ?? Double(sidebarWidth), for: context.parent)

        let contentW: Int32
        if hasContentColumn {
            let contentProvider = win32TrackOwnReads { winExtractColumnWidthProvider(from: content) }
            contentW = px(contentProvider?.columnIdealWidth ?? 250, for: context.parent)
        } else {
            contentW = 0
        }

        // Create state
        let state = SplitViewState(
            hasContentColumn: hasContentColumn,
            sidebarWidth: sidebarW,
            contentWidth: contentW,
            scale: dpiScaleFactor(for: context.parent)
        )
        state.sidebarHwnd = sidebarHwnd
        state.contentHwnd = contentHwnd
        state.detailHwnd = detailHwnd

        // Apply min/max constraints
        if let provider = sidebarProvider {
            if let minW = provider.columnMinWidth { state.sidebarMinWidth = px(minW, for: context.parent) }
            if let maxW = provider.columnMaxWidth { state.sidebarMaxWidth = px(maxW, for: context.parent) }
        }
        if hasContentColumn, let contentProvider = win32TrackOwnReads({ winExtractColumnWidthProvider(from: content) }) {
            if let minW = contentProvider.columnMinWidth { state.contentMinWidth = px(minW, for: context.parent) }
            if let maxW = contentProvider.columnMaxWidth { state.contentMaxWidth = px(maxW, for: context.parent) }
        }

        // Apply visibility
        if let visBinding = columnVisibility {
            state.visibility = win32TrackOwnReads { visBinding.wrappedValue }
        }

        // Install subclass for layout + divider dragging
        let ptr = Unmanaged.passRetained(state).toOpaque()
        SetWindowSubclass(container, splitViewLayoutProc, 50, DWORD_PTR(UInt(bitPattern: ptr)))

        // Set initial size from parent
        var parentRect = RECT()
        GetClientRect(context.parent, &parentRect)
        let w = parentRect.right - parentRect.left
        let h = parentRect.bottom - parentRect.top
        SetWindowPos(container, nil, 0, 0, max(w, px(400, for: context.parent)), max(h, px(300, for: context.parent)),
                     UINT(SWP_NOZORDER | SWP_NOMOVE))

        // Propagate the columns' expansion so the split view fills its
        // available space (SwiftUI/GTK4 behavior).
        let columnHwnds = [sidebarHwnd, contentHwnd, detailHwnd].compactMap { $0 }
        if columnHwnds.contains(where: { shouldExpandWidth($0) }) { markExpandWidth(container) }
        if columnHwnds.contains(where: { shouldExpandHeight($0) }) { markExpandHeight(container) }
        return container
    }
}

extension NavigationSplitViewColumnWidthView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        // Render the wrapped content — width constraints are consumed by NavigationSplitView
        winRenderView(content, in: context)
    }
}

// MARK: - GeometryReader

extension GeometryReader: WinRendersChildrenUntracked, WinRenderable {
    /// It takes all the space it's offered, as in SwiftUI, and its proxy is
    /// the size it got. That size is known only after layout: when it
    /// differs from the one the content was built with, it's kept by the
    /// reader's identity and its host builds the body again with it.
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        registerStackClassIfNeeded(hInstance: context.hInstance)

        let container = CreateWindowExW(
            0, stackContainerClassName, nil,
            DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
            0, 0, 0, 0,
            context.parent, nil, context.hInstance, nil
        )!

        // The size from the last layout, kept by identity in the host's pass.
        var kept: (store: RestorableStateStore, identity: ViewIdentity)?
        if let lifecycle = win32CurrentPassLifecycle(),
           let identity = lifecycle.recorder.record(Self.self) {
            kept = (lifecycle.restorable, identity)
        }
        let known = kept.flatMap { $0.store.value(Win32GeometrySize.self, for: $0.identity) }

        // Before any layout: the parent's size, or 300 x 200 points. Sizes
        // stay in pixels for the HWNDs; the proxy that user code reads gets
        // logical points, matching .frame() and friends.
        var parentRect = RECT()
        GetClientRect(context.parent, &parentRect)
        let scale = dpiScaleFactor(for: context.parent)
        let proxyW = known.map { Int32($0.width) }
            ?? (parentRect.right > 0 ? parentRect.right : Int32(300 * scale))
        let proxyH = known.map { Int32($0.height) }
            ?? (parentRect.bottom > 0 ? parentRect.bottom : Int32(200 * scale))

        let proxy = GeometryProxy(size: GeometrySize(width: Double(proxyW) / scale, height: Double(proxyH) / scale))
        // The app's closure: what it reads is the host's. The views it
        // returns render untracked, so a child host in them tracks itself.
        let childView = win32TrackOwnReads { content(proxy) }

        let childContext = RenderContext(parent: container, hInstance: context.hInstance)
        let childHwnd = winRenderView(childView, in: childContext)
        if let childHwnd {
            SetWindowPos(childHwnd, nil, 0, 0, proxyW, proxyH, UINT(SWP_NOZORDER))
        }
        SetWindowPos(container, nil, 0, 0, proxyW, proxyH, UINT(SWP_NOZORDER | SWP_NOMOVE))
        markExpandWidth(container)
        markExpandHeight(container)

        let info = Win32GeometryReaderInfo(child: childHwnd, built: Win32GeometrySize(width: Int(proxyW), height: Int(proxyH)),
                                           kept: kept, host: Win32ViewHost.current)
        SetWindowSubclass(container, geometryReaderProc, 64, DWORD_PTR(UInt(bitPattern: Unmanaged.passRetained(info).toOpaque())))
        return container
    }
}

/// A GeometryReader's size in pixels.
struct Win32GeometrySize: Equatable {
    let width: Int, height: Int
}

final class Win32GeometryReaderInfo {
    let child: HWND?
    /// What the content was built with.
    let built: Win32GeometrySize
    let kept: (store: RestorableStateStore, identity: ViewIdentity)?
    weak var host: Win32ViewHost?
    var checkPosted = false

    init(child: HWND?, built: Win32GeometrySize, kept: (store: RestorableStateStore, identity: ViewIdentity)?,
         host: Win32ViewHost?) {
        self.child = child
        self.built = built
        self.kept = kept
        self.host = host
    }
}

private let geometryReaderCheckMessage = "SwiftUIGeometryReaderCheck".withCString(encodedAs: UTF16.self) {
    RegisterWindowMessageW($0)
}

private let geometryReaderProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    guard let hwnd, dwRefData != 0 else { return DefSubclassProc(hwnd, uMsg, wParam, lParam) }
    let info = Unmanaged<Win32GeometryReaderInfo>.fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!)
        .takeUnretainedValue()
    switch uMsg {
    case UINT(WM_SIZE):
        var rect = RECT()
        GetClientRect(hwnd, &rect)
        if let child = info.child { SetWindowPos(child, nil, 0, 0, rect.right, rect.bottom, UINT(SWP_NOZORDER)) }
        // Sizes pass by during layout, and a rebuild lays out the new tree
        // hidden first: look again once layout is done.
        if !info.checkPosted {
            info.checkPosted = true
            PostMessageW(hwnd, geometryReaderCheckMessage, 0, 0)
        }
        return 0
    case geometryReaderCheckMessage:
        info.checkPosted = false
        var rect = RECT()
        GetClientRect(hwnd, &rect)
        let size = Win32GeometrySize(width: Int(rect.right), height: Int(rect.bottom))
        // Shown at another size than the content was built for: build it
        // again with this one.
        if IsWindowVisible(hwnd), size != info.built, size.width > 0, size.height > 0,
           let (store, identity) = info.kept, store.value(Win32GeometrySize.self, for: identity) != size {
            store.set(size, for: identity)
            info.host?.scheduleFullRebuild()
        }
        return 0
    case UINT(WM_ERASEBKGND):
        return eraseWithInheritedBackground(hwnd: hwnd, wParam: wParam)
    case UINT(WM_CTLCOLORSTATIC), UINT(WM_CTLCOLORBTN):
        if let parent = GetParent(hwnd) { return SendMessageW(parent, uMsg, wParam, lParam) }
        return LRESULT(Int(bitPattern: GetSysColorBrush(COLOR_WINDOW)))
    case UINT(WM_NCDESTROY):
        Unmanaged<Win32GeometryReaderInfo>.fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!).release()
        RemoveWindowSubclass(hwnd, geometryReaderProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

// MARK: - Searchable

/// Its bindings are the host's reads; its tokens, scopes and suggestions are
/// resolved in the host's body.
extension SearchableView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        registerStackClassIfNeeded(hInstance: context.hInstance)

        let container = CreateWindowExW(
            0, stackContainerClassName, nil,
            DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
            0, 0, 0, 0,
            context.parent, nil, context.hInstance, nil
        )!

        // Batch A placement handling: all placements render as top-of-content
        // search field. .automatic, .toolbar, .sidebar, .navigationBarDrawer
        // are read and acknowledged but produce the same layout on Win32 in
        // this batch. Future batches may differentiate toolbar vs sidebar.
        let _ = placement  // read explicitly — not ignored

        // Batch A isPresented handling: when the binding is false, the search
        // field is hidden and content gets the full space. When true or nil
        // (no binding), the search field is visible.
        let searchVisible = win32TrackOwnReads { isPresented?.wrappedValue ?? true }

        let searchHeight = px(24, for: context.parent)
        var searchHwnd: HWND? = nil

        if searchVisible {
            // Search field at top — initialized with current binding value
            let currentText = win32TrackOwnReads { text.wrappedValue }
            searchHwnd = currentText.withCString(encodedAs: UTF16.self) { wstr in
                win32_CreateChildWindow(
                    win32_WC_EDIT(), wstr,
                    DWORD(ES_AUTOHSCROLL | WS_BORDER | WS_TABSTOP),
                    0, 0, 0, searchHeight,
                    container, nil, context.hInstance
                )
            }

            if let searchHwnd = searchHwnd {
                assignOwnedFont(createHFont(for: .body, hwnd: searchHwnd), to: searchHwnd)
                win32KeyInput(searchHwnd, Self.self)
                // Placeholder
                prompt.withCString(encodedAs: UTF16.self) { ptr in
                    _ = SendMessageW(searchHwnd, UINT(EM_SETCUEBANNER), 1,
                                     LPARAM(Int(bitPattern: ptr)))
                }

                // Wire binding
                let binding = text
                let handler = SubclassHandler(hwnd: searchHwnd)
                handler.onTextChanged = { newValue in
                    if newValue != binding.wrappedValue {
                        binding.wrappedValue = newValue
                    }
                }
                let state = TextFieldState(handler: handler)
                let statePtr = Unmanaged.passRetained(state).toOpaque()
                SetWindowSubclass(searchHwnd, textFieldCleanupProc, 41,
                                  DWORD_PTR(UInt(bitPattern: statePtr)))
                installIMECompositionGuard(on: searchHwnd)
            }
        }

        // Batch B: render token chips between search field and content
        var tokenRowHwnd: HWND? = nil
        let tokenRowHeight: Int32 = tokens.isEmpty ? 0 : px(22, for: context.parent)
        var tokenRowWidth: Int32 = 0
        if searchVisible && !tokens.isEmpty {
            registerStackClassIfNeeded(hInstance: context.hInstance)
            let tokenRow = CreateWindowExW(
                0, stackContainerClassName, nil,
                DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
                0, 0, 0, tokenRowHeight,
                container, nil, context.hInstance, nil
            )!
            tokenRowHwnd = tokenRow

            var chipX: Int32 = 2
            for token in tokens {
                let chipText = "[\(token.label)]"
                let chipHwnd = withBodyFont(chipText.withCString(encodedAs: UTF16.self) { wstr in
                    win32_CreateChildWindow(
                        win32_WC_STATIC(), wstr,
                        DWORD(SS_CENTER | SS_CENTERIMAGE),
                        chipX, 1, 0, tokenRowHeight - 2,
                        tokenRow, nil, context.hInstance
                    )
                })
                if let chipHwnd {
                    let measured = measureText(chipText, hwnd: tokenRow)
                    let chipW = measured.width + px(8, for: context.parent)
                    SetWindowPos(chipHwnd, nil, chipX, 1, chipW, tokenRowHeight - 2,
                                 UINT(SWP_NOZORDER))
                    chipX += chipW + px(4, for: context.parent)
                }
            }
            tokenRowWidth = chipX + 2
        }

        // Batch D: render scope buttons as a horizontal row below token row
        var scopeRowHwnd: HWND? = nil
        let scopeRowHeight: Int32 = scopes.isEmpty ? 0 : px(26, for: context.parent)
        var scopeRowWidth: Int32 = 0
        if searchVisible && !scopes.isEmpty {
            let scopeRow = CreateWindowExW(
                0, stackContainerClassName, nil,
                DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
                0, 0, 0, scopeRowHeight,
                container, nil, context.hInstance, nil
            )!
            scopeRowHwnd = scopeRow

            SetWindowSubclass(scopeRow, searchableLayoutProc, 6, 0)

            var scopeX: Int32 = 0
            for scope in scopes {
                let isSelected = scope.id == selectedScopeID
                let controlID = nextControlID()
                let label = isSelected ? "[\(scope.label)]" : scope.label
                let measured = measureText(label, hwnd: scopeRow)
                let btnW = measured.width + px(16, for: context.parent)
                let btn = label.withCString(encodedAs: UTF16.self) { wstr in
                    win32_CreateChildWindow(
                        win32_WC_BUTTON(), wstr,
                        DWORD(BS_PUSHBUTTON),
                        scopeX, 0, btnW, scopeRowHeight,
                        scopeRow,
                        HMENU(bitPattern: UInt(controlID)),
                        context.hInstance
                    )
                }
                if let btn {
                    SetWindowSubclass(btn, buttonCleanupProc, 0, DWORD_PTR(controlID))
                    assignOwnedFont(createHFont(for: .body, hwnd: btn), to: btn)
                    let scopeID = scope.id
                    let view = self
                    registerCommandHandler(controlID: controlID, action: {
                        view.selectScope(id: scopeID)
                    })
                }
                scopeX += btnW + px(2, for: context.parent)
            }
            scopeRowWidth = scopeX
        }

        // Batch C: render suggestion rows below search field + token row + scopes
        var suggestionContainerHwnd: HWND? = nil
        let suggestionRowHeight = px(24, for: context.parent)
        var suggestionContainerHeight: Int32 = 0
        var suggestionMaxWidth: Int32 = 0
        if searchVisible && !suggestions.isEmpty {
            let suggestionCount = Int32(suggestions.count)
            suggestionContainerHeight = suggestionCount * suggestionRowHeight
            let sugContainer = CreateWindowExW(
                0, stackContainerClassName, nil,
                DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
                0, 0, 0, suggestionContainerHeight,
                container, nil, context.hInstance, nil
            )!
            suggestionContainerHwnd = sugContainer

            // Install subclass to forward WM_COMMAND to root for button clicks
            SetWindowSubclass(sugContainer, searchableLayoutProc, 5, 0)

            let searchBinding = text
            for (i, suggestion) in suggestions.enumerated() {
                let completionText = suggestion.completion ?? suggestion.label
                let controlID = nextControlID()
                let btnY = Int32(i) * suggestionRowHeight
                let btn = suggestion.label.withCString(encodedAs: UTF16.self) { wstr in
                    win32_CreateChildWindow(
                        win32_WC_BUTTON(), wstr,
                        DWORD(BS_PUSHBUTTON | BS_LEFT),
                        0, btnY, 0, suggestionRowHeight,
                        sugContainer,
                        HMENU(bitPattern: UInt(controlID)),
                        context.hInstance
                    )
                }
                if let btn {
                    SetWindowSubclass(btn, buttonCleanupProc, 0, DWORD_PTR(controlID))
                    assignOwnedFont(createHFont(for: .body, hwnd: btn), to: btn)
                    registerCommandHandler(controlID: controlID, action: {
                        searchBinding.wrappedValue = completionText
                    })
                    let measured = measureText(suggestion.label, hwnd: sugContainer)
                    suggestionMaxWidth = max(suggestionMaxWidth, measured.width + px(24, for: context.parent))
                }
            }
        }

        // Content below search field + token row + suggestions (or at top when search is hidden)
        let childContext = RenderContext(parent: container, hInstance: context.hInstance)
        let contentHwnd = winRenderView(content, in: childContext)

        // Retained layout info for resize relayout
        let layoutInfo = SearchableLayoutInfo(
            searchHwnd: searchHwnd,
            tokenRowHwnd: tokenRowHwnd,
            tokenRowHeight: tokenRowHeight,
            scopeRowHwnd: scopeRowHwnd,
            scopeRowHeight: scopeRowHeight,
            suggestionContainerHwnd: suggestionContainerHwnd,
            suggestionContainerHeight: suggestionContainerHeight,
            contentHwnd: contentHwnd,
            searchHeight: searchHeight,
            searchVisible: searchVisible
        )
        let infoPtr = Unmanaged.passRetained(layoutInfo).toOpaque()
        SetWindowSubclass(container, searchableLayoutProc, 4,
                          DWORD_PTR(UInt(bitPattern: infoPtr)))

        // Initial sizing — account for token row width so chips aren't clipped
        let gap = px(4, for: context.parent)
        var contentW = px(200, for: context.parent)
        var contentH = px(100, for: context.parent)
        if let ch = contentHwnd {
            var r = RECT()
            GetWindowRect(ch, &r)
            contentW = max(r.right - r.left, px(200, for: context.parent))
            contentH = r.bottom - r.top
        }
        contentW = max(contentW, tokenRowWidth)
        contentW = max(contentW, scopeRowWidth)
        contentW = max(contentW, suggestionMaxWidth)

        if searchVisible {
            let tokenExtra = tokenRowHeight > 0 ? tokenRowHeight + gap : Int32(0)
            let scopeExtra = scopeRowHeight > 0 ? scopeRowHeight + gap : Int32(0)
            let suggestionExtra = suggestionContainerHeight > 0 ? suggestionContainerHeight + gap : Int32(0)
            SetWindowPos(container, nil, 0, 0, contentW,
                         searchHeight + gap + tokenExtra + scopeExtra + suggestionExtra + contentH,
                         UINT(SWP_NOZORDER | SWP_NOMOVE))
        } else {
            SetWindowPos(container, nil, 0, 0, contentW, contentH,
                         UINT(SWP_NOZORDER | SWP_NOMOVE))
        }
        performSearchableLayout(container: container, info: layoutInfo)

        return container
    }
}

// MARK: - Searchable layout info & relayout

class SearchableLayoutInfo {
    let searchHwnd: HWND?
    let tokenRowHwnd: HWND?
    let tokenRowHeight: Int32
    let scopeRowHwnd: HWND?
    let scopeRowHeight: Int32
    let suggestionContainerHwnd: HWND?
    let suggestionContainerHeight: Int32
    let contentHwnd: HWND?
    let searchHeight: Int32
    let searchVisible: Bool

    init(searchHwnd: HWND?, tokenRowHwnd: HWND? = nil, tokenRowHeight: Int32 = 0,
         scopeRowHwnd: HWND? = nil, scopeRowHeight: Int32 = 0,
         suggestionContainerHwnd: HWND? = nil, suggestionContainerHeight: Int32 = 0,
         contentHwnd: HWND?, searchHeight: Int32, searchVisible: Bool) {
        self.searchHwnd = searchHwnd
        self.tokenRowHwnd = tokenRowHwnd
        self.tokenRowHeight = tokenRowHeight
        self.scopeRowHwnd = scopeRowHwnd
        self.scopeRowHeight = scopeRowHeight
        self.suggestionContainerHwnd = suggestionContainerHwnd
        self.suggestionContainerHeight = suggestionContainerHeight
        self.contentHwnd = contentHwnd
        self.searchHeight = searchHeight
        self.searchVisible = searchVisible
    }
}

func performSearchableLayout(container: HWND, info: SearchableLayoutInfo) {
    var rect = RECT()
    GetClientRect(container, &rect)
    let w = rect.right - rect.left
    let h = rect.bottom - rect.top

    if info.searchVisible {
        let gap = px(4, for: container)  // 4pt between rows
        var nextY: Int32 = 0
        if let sh = info.searchHwnd {
            SetWindowPos(sh, nil, 0, 0, w, info.searchHeight, UINT(SWP_NOZORDER))
            nextY = info.searchHeight + gap
        }
        if let tr = info.tokenRowHwnd {
            SetWindowPos(tr, nil, 0, nextY, w, info.tokenRowHeight, UINT(SWP_NOZORDER))
            nextY += info.tokenRowHeight + gap
        }
        if let sr = info.scopeRowHwnd {
            SetWindowPos(sr, nil, 0, nextY, w, info.scopeRowHeight, UINT(SWP_NOZORDER))
            nextY += info.scopeRowHeight + gap
        }
        if let sc = info.suggestionContainerHwnd {
            SetWindowPos(sc, nil, 0, nextY, w, info.suggestionContainerHeight, UINT(SWP_NOZORDER))
            // Size suggestion buttons to fill width
            var child = GetWindow(sc, UINT(GW_CHILD))
            while let c = child {
                var r = RECT()
                GetWindowRect(c, &r)
                var pt = POINT(x: r.left, y: r.top)
                ScreenToClient(sc, &pt)
                SetWindowPos(c, nil, 0, pt.y, w, r.bottom - r.top, UINT(SWP_NOZORDER))
                child = GetWindow(c, UINT(GW_HWNDNEXT))
            }
            nextY += info.suggestionContainerHeight + gap
        }
        if let ch = info.contentHwnd {
            SetWindowPos(ch, nil, 0, nextY, w, max(0, h - nextY), UINT(SWP_NOZORDER))
        }
    } else {
        if let ch = info.contentHwnd {
            SetWindowPos(ch, nil, 0, 0, w, h, UINT(SWP_NOZORDER))
        }
    }
}

let searchableLayoutProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    switch uMsg {
    case UINT(WM_SIZE):
        if dwRefData != 0 {
            let info = Unmanaged<SearchableLayoutInfo>.fromOpaque(
                UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
            ).takeUnretainedValue()
            performSearchableLayout(container: hwnd!, info: info)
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
        if let parent = GetParent(hwnd!) {
            return SendMessageW(parent, uMsg, wParam, lParam)
        }
        let hdc = HDC(bitPattern: Int(bitPattern: UInt(wParam)))
        SetBkMode(hdc, TRANSPARENT)
        return LRESULT(Int(bitPattern: GetSysColorBrush(COLOR_WINDOW)))

    case UINT(WM_NCDESTROY):
        if dwRefData != 0 {
            Unmanaged<SearchableLayoutInfo>.fromOpaque(
                UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
            ).release()
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

// MARK: - Phase 4C: Shape modifiers

extension LabelsHiddenView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        // Push `labelsHidden = true` into the env for the content
        // subtree so label-bearing controls (currently `Picker`)
        // consult the flag and omit their inline label prefix.
        // Restored on exit so siblings are unaffected. Mirrors the
        // GTK4 renderer — without this push, Win32's Picker would
        // always read `labelsHidden = false` and the `.labelsHidden()`
        // modifier would be a no-op even though its renderable
        // extension exists.
        var env = getCurrentEnvironment()
        env.labelsHidden = true
        let prev = getCurrentEnvironment()
        setCurrentEnvironment(env)
        let widget = winRenderView(content, in: context)
        setCurrentEnvironment(prev)
        return widget
    }
}

extension HelpView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        // V1: pass-through. Win32 tooltips require attaching a
        // shared tooltip control (TTM_ADDTOOL) with lifecycle
        // management tied to the HWND; tracked as its own follow-up.
        winRenderView(content, in: context)
    }
}

extension CornerRadiusView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        guard let hwnd = winRenderView(content, in: context) else { return nil }
        if radius > 0 {
            // Use Win32 region clipping to round corners on any HWND
            var r = RECT()
            GetWindowRect(hwnd, &r)
            let w = r.right - r.left
            let h = r.bottom - r.top
            let rx = px(Double(radius), for: hwnd)
            let ry = rx
            let rgn = CreateRoundRectRgn(0, 0, w + 1, h + 1, rx * 2, ry * 2)
            // A .cornerRadius further in on the same window: both clip, as
            // in SwiftUI (#655), so keep what both let through.
            if let existing = CreateRectRgn(0, 0, 0, 0) {
                if GetWindowRgn(hwnd, existing) != 0 /* ERROR */ {
                    CombineRgn(rgn, rgn, existing, RGN_AND)
                }
                DeleteObject(existing)
            }
            // SetWindowRgn takes ownership of the region — do not delete
            SetWindowRgn(hwnd, rgn, true)
        }
        return hwnd
    }
}

// MARK: - Style modifier Win32 extensions

extension ButtonStyleModifier: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        let prev = getCurrentEnvironment()
        var env = prev
        env.buttonStyle = style
        setCurrentEnvironment(env)
        defer { setCurrentEnvironment(prev) }
        return winRenderView(content, in: context)
    }
}

extension ButtonStyleModifier: WinDescribable {
    /// Lets the buttons inside stay on the narrow path (#79). The content is
    /// described in the same environment it is rendered in.
    public func winDescribeNode() -> Win32DescriptorNode {
        let prev = getCurrentEnvironment()
        var env = prev
        env.buttonStyle = style
        setCurrentEnvironment(env)
        defer { setCurrentEnvironment(prev) }
        return Win32DescriptorNode(
            kind: .buttonStyle,
            typeName: String(describing: Self.self),
            props: .buttonStyle(style),
            children: [winDescribeView(content)]
        )
    }
}

extension ToggleStyleModifier: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        let prev = getCurrentEnvironment()
        var env = prev
        env.toggleStyle = style
        setCurrentEnvironment(env)
        defer { setCurrentEnvironment(prev) }
        return winRenderView(content, in: context)
    }
}

extension TextFieldStyleModifier: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        let prev = getCurrentEnvironment()
        var env = prev
        env.textFieldStyle = style
        setCurrentEnvironment(env)
        defer { setCurrentEnvironment(prev) }
        return winRenderView(content, in: context)
    }
}

// MARK: - Clip modifiers

extension ClippedView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        guard let hwnd = winRenderView(content, in: context) else { return nil }
        // Clip to bounding rect via Win32 region
        var r = RECT()
        GetWindowRect(hwnd, &r)
        let w = r.right - r.left
        let h = r.bottom - r.top
        let rgn = CreateRectRgn(0, 0, w, h)
        SetWindowRgn(hwnd, rgn, true)
        return hwnd
    }
}

/// A clipped window's shape, applied at its current size (`ClipShapeView`).
final class Win32ClipShapeState {
    let makeRegion: (HWND, Int32, Int32) -> HRGN?
    private var size: (Int32, Int32) = (-1, -1)

    init(_ makeRegion: @escaping (HWND, Int32, Int32) -> HRGN?) {
        self.makeRegion = makeRegion
    }

    /// Set the window's region for its size, if the size changed.
    func apply(to hwnd: HWND) {
        let current = windowSize(of: hwnd)
        guard (current.width, current.height) != size else { return }
        size = (current.width, current.height)
        if let region = makeRegion(hwnd, current.width, current.height) {
            // The window owns the region from here.
            SetWindowRgn(hwnd, region, true)
        }
    }
}

private let clipShapeSubclassID: UINT_PTR = 0x434C4950  // "CLIP"

private let clipShapeProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    switch uMsg {
    case UINT(WM_SIZE):
        if dwRefData != 0, let hwnd {
            Unmanaged<Win32ClipShapeState>.fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!)
                .takeUnretainedValue().apply(to: hwnd)
        }
    case UINT(WM_NCDESTROY):
        if dwRefData != 0 {
            Unmanaged<Win32ClipShapeState>.fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!).release()
        }
        RemoveWindowSubclass(hwnd, clipShapeProc, uIdSubclass)
    default:
        break
    }
    return DefSubclassProc(hwnd, uMsg, wParam, lParam)
}

extension ClipShapeView: WinRendersChildrenUntracked, WinRenderable {
    /// Clips the content's window to the shape with a window region, made
    /// again whenever the window is resized: a region made once, at the
    /// size the content was created with, cut off whatever layout later
    /// added (a gradient widened by its parent showed only its start).
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        guard let hwnd = winRenderView(content, in: context) else { return nil }
        let shape = self.shape
        let makeRegion: (HWND, Int32, Int32) -> HRGN? = { hwnd, w, h in
            // Use optimized Win32 region APIs for known shape types
            if shape is Circle {
                // Inscribe circle in smaller dimension, centered
                let side = min(w, h)
                let ox = (w - side) / 2
                let oy = (h - side) / 2
                return CreateEllipticRgn(ox, oy, ox + side, oy + side)
            } else if shape is Ellipse {
                return CreateEllipticRgn(0, 0, w, h)
            } else if let rr = shape as? RoundedRectangle {
                let cr = px(Double(rr.cornerRadius), for: hwnd)
                return CreateRoundRectRgn(0, 0, w + 1, h + 1, cr * 2, cr * 2)
            } else if shape is Capsule {
                let cr = min(w, h)
                return CreateRoundRectRgn(0, 0, w + 1, h + 1, cr, cr)
            } else if shape is SwiftOpenUI.Rectangle {
                return CreateRectRgn(0, 0, w, h)
            } else {
                // Generic shape: build path and create polygon region
                // Its path in points, as SwiftUI gives it, made pixels.
                let scale = dpiScaleFactor(for: hwnd)
                let rect = CGRect(x: 0, y: 0, width: CGFloat(Double(w) / scale), height: CGFloat(Double(h) / scale))
                return win32RegionFromPath(shape.path(in: rect), scale: scale)
            }
        }
        let state = Win32ClipShapeState(makeRegion)
        state.apply(to: hwnd)
        SetWindowSubclass(hwnd, clipShapeProc, clipShapeSubclassID,
                          DWORD_PTR(UInt(bitPattern: Unmanaged.passRetained(state).toOpaque())))
        return hwnd
    }
}

/// The signed sweep of an arc from `start` to `end`, as SwiftUI draws it
/// (measured on macOS, #692): negative when `clockwise`, in y-down
/// coordinates.
/// - An end a full turn or more from the start in the direction asked is a
///   full circle (0 → 540°; clockwise 0 → -540°, 540 → 0°).
/// - Otherwise what is left after whole turns counts, and nothing left is a
///   full circle (0 → 360°, 360 → 0°, 0 → 720° clockwise).
/// - Equal angles draw nothing.
/// Angles a rounding apart count as equal (30° → 390° in radians).
func win32ArcSweep(from start: CGFloat, to end: CGFloat, clockwise: Bool) -> CGFloat {
    let turn = 2 * CGFloat.pi
    let tolerance: CGFloat = 1e-9 * max(1, abs(start), abs(end))
    guard abs(end - start) > tolerance else { return 0 }
    let raw = clockwise ? start - end : end - start
    if raw >= turn - tolerance { return clockwise ? -turn : turn }
    var rest = raw.truncatingRemainder(dividingBy: turn)
    if rest < 0 { rest += turn }
    if rest <= tolerance || rest >= turn - tolerance { rest = turn }
    return clockwise ? -rest : rest
}

/// An elliptical arc as cubic Béziers (control 1, control 2, end) of at
/// most a quarter turn each, from the point at `start`; none for no sweep.
func win32ArcBeziers(center c: CGPoint, rx: CGFloat, ry: CGFloat,
                     from start: CGFloat, sweep: CGFloat) -> [(CGPoint, CGPoint, CGPoint)] {
    guard sweep != 0 else { return [] }
    let pieces = max(1, Int((abs(sweep) / (.pi / 2)).rounded(.up)))
    let step = sweep / CGFloat(pieces)
    let t = 4.0 / 3.0 * tan(step / 4)
    var result: [(CGPoint, CGPoint, CGPoint)] = []
    var a0 = start
    for _ in 0..<pieces {
        let a1 = a0 + step
        result.append((CGPoint(x: c.x + rx * (cos(a0) - t * sin(a0)), y: c.y + ry * (sin(a0) + t * cos(a0))),
                       CGPoint(x: c.x + rx * (cos(a1) + t * sin(a1)), y: c.y + ry * (sin(a1) - t * cos(a1))),
                       CGPoint(x: c.x + rx * cos(a1), y: c.y + ry * sin(a1))))
        a0 = a1
    }
    return result
}

/// `shape`'s path for a surface of `width` × `height` pixels: asked for in
/// points, as SwiftUI gives it, and made pixels at `scale` (#696). A shape
/// that draws a 40-point square is 60 pixels wide at 150 %.
func win32ShapePathInPixels(_ shape: some Shape, width: Float, height: Float, scale: Double) -> Path {
    let k = CGFloat(scale)
    let path = shape.path(in: CGRect(x: 0, y: 0, width: CGFloat(width) / k, height: CGFloat(height) / k))
    guard k != 1 else { return path }
    func px(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * k, y: p.y * k) }
    var scaled = Path()
    for element in path.elements {
        switch element {
        case .moveTo(let p): scaled.move(to: px(p))
        case .lineTo(let p): scaled.addLine(to: px(p))
        case .curve(let end, let c1, let c2): scaled.addCurve(to: px(end), control1: px(c1), control2: px(c2))
        case .arc(let center, let radius, let start, let end, let clockwise):
            scaled.addArc(center: px(center), radius: radius * k, startAngle: start, endAngle: end, clockwise: clockwise)
        case .ellipse(let center, let rx, let ry):
            scaled.addEllipse(in: CGRect(x: (center.x - rx) * k, y: (center.y - ry) * k, width: 2 * rx * k, height: 2 * ry * k))
        case .closeSubpath: scaled.closeSubpath()
        }
    }
    return scaled
}

/// A window region of `path`, given in points, at `scale` pixels per
/// point, for `.clipShape` with a shape of its own (#687). GDI builds it
/// as it fills a path: curves are flattened at device resolution, each
/// subpath is a figure of its own, and overlaps fill by the nonzero rule,
/// `.clipShape`'s default. An empty or degenerate path is an empty
/// region: nothing shows.
func win32RegionFromPath(_ path: Path, scale: Double) -> HRGN? {
    let empty = { CreateRectRgn(0, 0, 0, 0) }
    guard let hdc = CreateCompatibleDC(nil) else { return empty() }
    defer { DeleteDC(hdc) }
    SetPolyFillMode(hdc, WINDING)
    let k = CGFloat(scale)
    func device(_ pt: CGPoint) -> POINT {
        POINT(x: Int32((pt.x * k).rounded()), y: Int32((pt.y * k).rounded()))
    }

    var figureOpen = false
    var figureStart: CGPoint?
    func move(_ pt: CGPoint) {
        if figureOpen { CloseFigure(hdc) }
        let d = device(pt)
        MoveToEx(hdc, d.x, d.y, nil)
        figureOpen = true
        figureStart = pt
    }
    /// After a closed subpath a line or curve starts from its start.
    func ensureOpen(_ orStartAt: CGPoint) -> Bool {
        if figureOpen { return true }
        if let start = figureStart { move(start); return true }
        move(orStartAt)
        return false
    }
    func line(_ pt: CGPoint) {
        guard ensureOpen(pt) else { return }
        let d = device(pt)
        LineTo(hdc, d.x, d.y)
    }
    func bezier(_ c1: CGPoint, _ c2: CGPoint, _ end: CGPoint) {
        var points = [device(c1), device(c2), device(end)]
        PolyBezierTo(hdc, &points, 3)
    }
    func arc(_ c: CGPoint, _ rx: CGFloat, _ ry: CGFloat, from start: CGFloat, sweep: CGFloat) {
        for piece in win32ArcBeziers(center: c, rx: rx, ry: ry, from: start, sweep: sweep) {
            bezier(piece.0, piece.1, piece.2)
        }
    }

    BeginPath(hdc)
    for element in path.elements {
        switch element {
        case .moveTo(let pt):
            move(pt)
        case .lineTo(let pt):
            line(pt)
        case .curve(let end, let c1, let c2):
            if ensureOpen(end) { bezier(c1, c2, end) }
        case .arc(let center, let radius, let startAngle, let endAngle, let clockwise):
            // A line from the current point to the arc's start, as SwiftUI.
            let start = CGPoint(x: center.x + radius * cos(startAngle), y: center.y + radius * sin(startAngle))
            if figureOpen { line(start) } else { move(start) }
            arc(center, radius, radius, from: startAngle,
                sweep: win32ArcSweep(from: startAngle, to: endAngle, clockwise: clockwise))
        case .ellipse(let center, let rx, let ry):
            // A closed figure of its own.
            move(CGPoint(x: center.x + rx, y: center.y))
            arc(center, rx, ry, from: 0, sweep: 2 * .pi)
            CloseFigure(hdc)
            figureOpen = false
            figureStart = nil
        case .closeSubpath:
            if figureOpen { CloseFigure(hdc); figureOpen = false }
        }
    }
    if figureOpen { CloseFigure(hdc) }
    EndPath(hdc)
    return PathToRegion(hdc) ?? empty()
}

/// Property name for shadow info on container HWNDs.
private let shadowInfoPropName: UnsafePointer<WCHAR> = {
    "SwiftUIShadowInfo".withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}()

/// Shadow metadata stored on the container HWND.
class ShadowInfo {
    let colorR: Float
    let colorG: Float
    let colorB: Float
    let colorA: Float
    let radius: Int32
    let offsetX: Int32
    let offsetY: Int32
    /// Pixels between the container's edges and the content: the room the
    /// shadow draws in.
    var inset: Int32 = 0

    init(color: Color, radius: Double, x: Double, y: Double) {
        self.colorR = Float(color.red)
        self.colorG = Float(color.green)
        self.colorB = Float(color.blue)
        self.colorA = Float(color.alpha)
        self.radius = Int32(max(0, radius.rounded()))
        self.offsetX = Int32(x)
        self.offsetY = Int32(y)
    }
}

/// Paints a shadow container: the background behind the slot, and the
/// content's rectangle, moved by the offset, in the shadow's color blurred
/// with a Gaussian of sigma = radius, as SwiftUI's soft shadow is. The
/// content, a child window, covers the middle.
func win32PaintShadow(_ hdc: HDC, size: (width: Int, height: Int), info: ShadowInfo?,
                              background bg: (r: Float, g: Float, b: Float)) {
    let (width, height) = size
    guard width > 0, height > 0 else { return }
    func pixel(_ r: Float, _ g: Float, _ b: Float) -> UInt32 {
        func byte(_ v: Float) -> UInt32 { UInt32(max(0, min(255, (v * 255).rounded()))) }
        return 0xFF00_0000 | byte(r) << 16 | byte(g) << 8 | byte(b)
    }
    var pixels = [UInt32](repeating: pixel(bg.r, bg.g, bg.b), count: width * height)
    if let info {
        // The shadow's color over the background, where the content would be.
        let a = info.colorA
        let shade = pixel(info.colorR * a + bg.r * (1 - a), info.colorG * a + bg.g * (1 - a),
                          info.colorB * a + bg.b * (1 - a))
        let left = max(0, Int(info.inset + info.offsetX)), right = min(width, width - Int(info.inset) + Int(info.offsetX))
        let top = max(0, Int(info.inset + info.offsetY)), bottom = min(height, height - Int(info.inset) + Int(info.offsetY))
        if left < right, top < bottom {
            for y in top..<bottom {
                for x in left..<right { pixels[y * width + x] = shade }
            }
        }
        pixels.withUnsafeMutableBufferPointer {
            win32GaussianBlur($0, width: width, height: height, sigma: Float(info.radius))
        }
    }
    var bmi = BITMAPINFO()
    bmi.bmiHeader.biSize = DWORD(MemoryLayout<BITMAPINFOHEADER>.size)
    bmi.bmiHeader.biWidth = LONG(width)
    bmi.bmiHeader.biHeight = -LONG(height)  // top-down rows
    bmi.bmiHeader.biPlanes = 1
    bmi.bmiHeader.biBitCount = 32
    bmi.bmiHeader.biCompression = DWORD(BI_RGB)
    pixels.withUnsafeBufferPointer {
        _ = SetDIBitsToDevice(hdc, 0, 0, DWORD(width), DWORD(height), 0, 0, 0, UINT(height),
                              $0.baseAddress, &bmi, UINT(DIB_RGB_COLORS))
    }
}

/// Subclass proc for a shadow container: the whole window of a lifted
/// layer, with the content inset by the shadow's room. It draws the shadow
/// behind the content over the background behind the slot.
private let shadowContainerProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    guard let hwnd else { return 0 }
    let info = GetPropW(hwnd, shadowInfoPropName).map { Unmanaged<ShadowInfo>.fromOpaque($0).takeUnretainedValue() }
    switch uMsg {
    case UINT(WM_SIZE):
        // Keep the content inset as the lifted layer resizes the container.
        if let info, let child = GetWindow(hwnd, UINT(GW_CHILD)) {
            var rect = RECT()
            GetClientRect(hwnd, &rect)
            SetWindowPos(child, nil, info.inset, info.inset,
                         max(0, rect.right - 2 * info.inset), max(0, rect.bottom - 2 * info.inset),
                         UINT(SWP_NOZORDER | SWP_NOACTIVATE))
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    case UINT(WM_NCHITTEST):
        // The shadow only draws: clicks on it go to the views beneath.
        if let lifted = GetParent(hwnd), let layer = win32LiftedLayer(lifted: lifted),
           !win32PointIsOverSlot(layer, lParam: lParam) {
            return LRESULT(HTTRANSPARENT)
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    case UINT(WM_ERASEBKGND):
        return 1  // WM_PAINT fills everything the content doesn't cover.

    case UINT(WM_PAINT):
        var ps = PAINTSTRUCT()
        let hdc = BeginPaint(hwnd, &ps)
        var clientRect = RECT()
        GetClientRect(hwnd, &clientRect)
        let behind = GetParent(hwnd).flatMap { win32LiftedLayer(lifted: $0)?.placeholder } ?? hwnd
        let bg = inheritedBackgroundColor(for: behind)
        if let hdc {
            win32PaintShadow(hdc, size: (Int(clientRect.right), Int(clientRect.bottom)), info: info,
                             background: (bg.r, bg.g, bg.b))
        }
        EndPaint(hwnd, &ps)
        return 0

    case UINT(WM_CTLCOLORSTATIC), UINT(WM_CTLCOLORBTN), UINT(WM_COMMAND), UINT(WM_NOTIFY):
        // The lifted window forwards these to the slot's parent chain.
        if let parentHwnd = GetParent(hwnd) {
            return SendMessageW(parentHwnd, uMsg, wParam, lParam)
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    case UINT(WM_NCDESTROY):
        if let ptr = GetPropW(hwnd, shadowInfoPropName) {
            Unmanaged<ShadowInfo>.fromOpaque(ptr).release()
            RemovePropW(hwnd, shadowInfoPropName)
        }
        RemoveWindowSubclass(hwnd, shadowContainerProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

/// A shadow's halo pixels: the content's `width` × `height` rectangle,
/// `reach` pixels in from every edge and moved by the offset, blurred with
/// a Gaussian of sigma = radius, in the shadow's color, premultiplied.
func win32ShadowHaloPixels(width: Int, height: Int, reach: Int, color: (r: Float, g: Float, b: Float, a: Float),
                           radius: Float, offsetX: Int, offsetY: Int) -> [UInt32] {
    let fullWidth = width + 2 * reach, fullHeight = height + 2 * reach
    guard fullWidth > 0, fullHeight > 0 else { return [] }
    // The rectangle's coverage in one channel, blurred.
    var mask = [UInt32](repeating: 0xFF00_0000, count: fullWidth * fullHeight)
    let left = max(0, reach + offsetX), right = min(fullWidth, reach + offsetX + width)
    let top = max(0, reach + offsetY), bottom = min(fullHeight, reach + offsetY + height)
    if left < right, top < bottom {
        for y in top..<bottom { for x in left..<right { mask[y * fullWidth + x] = 0xFF00_00FF } }
    }
    mask.withUnsafeMutableBufferPointer {
        win32GaussianBlur($0, width: fullWidth, height: fullHeight, sigma: radius)
    }
    return mask.map { pixel in
        let alpha = Float(pixel & 0xFF) / 255 * color.a
        func channel(_ v: Float) -> UInt32 { UInt32(max(0, min(255, (v * alpha * 255).rounded()))) }
        return UInt32(max(0, min(255, (alpha * 255).rounded()))) << 24
            | channel(color.r) << 16 | channel(color.g) << 8 | channel(color.b)
    }
}

extension ShadowView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        // With layered child windows, the content draws from a lifted
        // layer at its own size and the shadow from a see-through halo
        // below it: the views around it show through the shadow, as in
        // SwiftUI (docs/proposals/win32-native-control-effects.md, phase 2).
        if win32LayeredChildrenSupported {
            let reach = 3 * Double(radius) + max(abs(Double(x)), abs(Double(y)))
            let placeholder = win32CreateLiftedLayer(in: context, geometry: Win32LiftGeometry()) {
                winRenderView(content, in: $0)
            }
            if let placeholder, let layer = win32LiftedLayer(placeholder: placeholder) {
                let root = GetParent(layer.lifted) ?? context.parent
                let shade = (r: Float(color.red), g: Float(color.green), b: Float(color.blue), a: Float(color.alpha))
                let sigma = Float(pxExact(Double(radius), for: root))
                let dx = Int(pxExact(Double(x), for: root).rounded()), dy = Int(pxExact(Double(y), for: root).rounded())
                win32AttachHalo(to: layer, reach: reach) { width, height, reachPixels in
                    win32ShadowHaloPixels(width: width, height: height, reach: reachPixels, color: shade,
                                          radius: sigma, offsetX: dx, offsetY: dy)
                }
            }
            return placeholder
        }
        // The slot keeps the content's size; the shadow draws from a lifted
        // layer larger by the shadow's reach on every side, so layout and
        // the siblings don't move (docs/proposals/win32-visual-overflow.md,
        // phase 4). The reach: the offset plus the blur's spread, 3 sigma.
        let reach = 3 * Double(radius) + max(abs(Double(x)), abs(Double(y)))
        return win32CreateLiftedLayer(
            in: context, geometry: Win32LiftGeometry(outset: reach, contentFillsLifted: true,
                                                     outsetYieldsToNeighbors: true)
        ) { lifted in
            registerStackClassIfNeeded(hInstance: lifted.hInstance)
            guard let container = CreateWindowExW(
                0, stackContainerClassName, nil,
                DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
                0, 0, 0, 0, lifted.parent, nil, lifted.hInstance, nil
            ) else { return nil }
            guard let child = winRenderView(content, in: RenderContext(parent: container, hInstance: lifted.hInstance)) else {
                DestroyWindow(container)
                return nil
            }
            // Shadow radius/offset are logical points; convert once.
            let info = ShadowInfo(color: color,
                                  radius: pxExact(Double(radius), for: lifted.parent),
                                  x: pxExact(Double(x), for: lifted.parent),
                                  y: pxExact(Double(y), for: lifted.parent))
            info.inset = px(reach, for: lifted.parent)
            // The container starts at the content's size, which sizes the
            // slot; the layer's sync then grows it by the reach, and the
            // subclass (installed after, so this doesn't inset the content)
            // keeps the content inset.
            var r = RECT()
            GetWindowRect(child, &r)
            SetWindowPos(container, nil, 0, 0, r.right - r.left, r.bottom - r.top,
                         UINT(SWP_NOZORDER | SWP_NOMOVE | SWP_NOACTIVATE))
            SetPropW(container, shadowInfoPropName, HANDLE(Unmanaged.passRetained(info).toOpaque()))
            SetWindowSubclass(container, shadowContainerProc, 44, 0)
            return container
        }
    }
}

extension RotationView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        // Content drawn with Direct2D (Text, Color, Divider and the
        // modifiers over them) turns on a surface; native HWND controls
        // can't be rotated. The slot keeps the content's size; the rotated
        // content draws from a lifted layer as large as its bounding box,
        // centered over the slot (docs/proposals/win32-visual-overflow.md,
        // phase 5). The rotation folds with the `.opacity` and
        // `.scaleEffect` around it into one surface, which animates a
        // change from the last pass's angle.
        if isD2DRenderable(content) {
            return win32EffectSurface(self, in: context, passThroughUnchanged: true)
        }
        return win32NativeEffectLayer(self, in: context)
    }
}

// MARK: - Animation/effect stubs (render content, ignore effects for now)

/// A native `.opacity`'s last value, kept by identity across rebuilds.
private struct LayeredOpacityValue: Equatable {
    let opacity: Float
}

extension OpacityView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        // Content drawn with Direct2D fades on its surface, with the other
        // effects folded into it.
        if isD2DRenderable(content) {
            return win32EffectSurface(self, in: context)
        }
        // Other content, native controls included, fades as a layered
        // child window: the controls stay live (focus, caret, IME). Apps
        // linked without subsystem 6.2 can't create those, and show the
        // content unfaded (docs/proposals/win32-native-control-effects.md).
        guard win32LayeredChildrenSupported else { return winRenderView(content, in: context) }
        let target = Float(opacity)
        let previous = win32SwapKeptValue(Self.self, LayeredOpacityValue(opacity: target))?.opacity

        // Take a pending withAnimation here and hand it to the content too,
        // as `.offset` does, so effects inside it animate with this fade.
        let animation = getCurrentAnimation() ?? consumePendingAnimation()
        let outer = getCurrentAnimation()
        setCurrentAnimation(animation)
        defer { setCurrentAnimation(outer) }

        guard let hwnd = winRenderView(content, in: context) else { return nil }
        if target == 1, previous == nil || previous == 1 { return hwnd }  // nothing to draw differently
        win32FadeWindow(hwnd, to: target, from: previous, animation: animation)
        return hwnd
    }
}

/// Records an effect view in the host's current pass and keeps `value` under
/// its identity for the next pass, returning the value kept in the last
/// one: what an animation starts from. Nil outside a pass or on the view's
/// first appearance.
func win32SwapKeptValue<V, T>(_ type: V.Type, _ value: T) -> T? {
    guard let lifecycle = win32CurrentPassLifecycle(),
          let identity = lifecycle.recorder.record(type) else { return nil }
    let previous = lifecycle.restorable.value(T.self, for: identity)
    lifecycle.restorable.set(value, for: identity)
    return previous
}

/// An `.offset`'s last value, kept by identity across rebuilds.
private struct OffsetValue: Equatable {
    let dx: Double
    let dy: Double
}

extension OffsetView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        // The slot keeps the content's size; the content draws from a
        // lifted window moved by the offset, so it isn't clipped at the
        // slot's edge and doesn't move its siblings
        // (docs/proposals/win32-visual-overflow.md, phase 2).
        // The last offset is kept by identity, so a change under an
        // animation (`.animation`, `withAnimation`) moves the content from
        // it instead of jumping.
        let target = OffsetValue(dx: Double(x), dy: Double(y))
        let previous = win32SwapKeptValue(Self.self, target)

        // Take a pending withAnimation here, and hand it to the content
        // too, as `.animation` does: the one-shot token would otherwise be
        // spent on the offset, and an opacity or scale inside would jump.
        let animation = getCurrentAnimation() ?? consumePendingAnimation()
        let outer = getCurrentAnimation()
        setCurrentAnimation(animation)
        defer { setCurrentAnimation(outer) }

        let placeholder = win32CreateLiftedLayer(in: context, geometry: Win32LiftGeometry(dx: target.dx, dy: target.dy)) {
            winRenderView(content, in: $0)
        }
        if let animation, let previous, previous != target,
           let placeholder, let layer = win32LiftedLayer(placeholder: placeholder) {
            win32AnimateLiftedLayer(layer, fromDx: previous.dx, dy: previous.dy, animation: animation)
        }
        return placeholder
    }
}

extension ScaleEffectView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        if isD2DRenderable(content) {
            return win32EffectSurface(self, in: context)
        }
        // Native controls: drawn scaled from snapshots (Win32NativeEffect.swift).
        return win32NativeEffectLayer(self, in: context)
    }
}

/// An `.opacity` or `.scaleEffect` a Direct2D surface folds into one, with
/// what it wraps.
protocol _D2DFoldableEffect {
    var _effectOpacity: Float { get }
    var _effectScale: Float { get }
    /// Degrees.
    var _effectAngle: Float { get }
    var _effectContent: any View { get }
}

extension _D2DFoldableEffect {
    var _effectOpacity: Float { 1 }
    var _effectScale: Float { 1 }
    var _effectAngle: Float { 0 }
}

extension OpacityView: _D2DFoldableEffect {
    var _effectOpacity: Float { Float(opacity) }
    var _effectContent: any View { content }
}

extension ScaleEffectView: _D2DFoldableEffect {
    var _effectScale: Float { Float(max(scaleX, scaleY)) }
    var _effectContent: any View { content }
}

extension RotationView: _D2DFoldableEffect {
    var _effectAngle: Float { Float(angle) }
    var _effectContent: any View { content }
}

/// One Direct2D surface for a chain of `.opacity`, `.scaleEffect` and
/// `.rotationEffect` over content Direct2D draws (`.opacity(a).scaleEffect(s)`,
/// in any order): it animates all of them from the values the chain had in
/// the last pass, kept by identity. A scale or rotation keeps the content's
/// own size in the slot, as in SwiftUI, and draws centered from a lifted
/// layer with room for the content at the old and new values
/// (docs/proposals/win32-visual-overflow.md, phase 5).
///
/// With `passThroughUnchanged`, a chain that changes nothing and has
/// nothing to animate from renders its content as is (`.rotationEffect(.zero)`).
private func win32EffectSurface<V: View & _D2DFoldableEffect>(_ outer: V, in context: RenderContext,
                                                              passThroughUnchanged: Bool = false) -> HWND? {
    var target = D2DEffectValues()
    var inner: any View = outer
    while let effect = inner as? any _D2DFoldableEffect {
        target.opacity *= effect._effectOpacity
        target.scale *= effect._effectScale
        target.angle += effect._effectAngle
        inner = effect._effectContent
    }
    let previous = win32SwapKeptValue(V.self, target)
    if passThroughUnchanged, target == D2DEffectValues(), previous == nil || previous == target {
        return winRenderView(inner, in: context)
    }
    return win32EffectSurface(content: inner, target: target, from: previous, in: context)
}

private func win32EffectSurface<Content: View>(content: Content, target: D2DEffectValues,
                                               from: D2DEffectValues?,
                                               in context: RenderContext) -> HWND? {
    let largest = max(target.scale, from?.scale ?? 1)
    let turning = target.angle != 0 || (from?.angle ?? 0) != 0
    guard target.scale != 1 || largest != 1 || turning else {
        return createD2DSurface(view: content, opacity: target.opacity, scale: target.scale,
                                from: from, context: context)
    }
    let dpiScale = Float(dpiScaleFactor(for: context.parent))
    let natural = d2dMeasure(content, dpiScale: dpiScale)
    var drawn = (width: natural.width * max(largest, 1), height: natural.height * max(largest, 1))
    if let from, from.angle != target.angle {
        // On the way the content turns through every angle between: room
        // for its diagonal, the most any of them reaches.
        let diagonal = (drawn.width * drawn.width + drawn.height * drawn.height).squareRoot()
        drawn = (diagonal, diagonal)
    } else if target.angle != 0 {
        let radians = target.angle * .pi / 180
        let cosA = abs(cos(radians)), sinA = abs(sin(radians))
        drawn = (drawn.width * cosA + drawn.height * sinA, drawn.width * sinA + drawn.height * cosA)
    }
    let reach = transformReach(natural: natural, drawn: drawn, dpiScale: dpiScale)
    // With layered child windows, the scaled or turned content draws into
    // a see-through halo around the slot, as a blur does, so the views
    // beside it show through where it overflows; an opaque lifted window
    // larger than the slot covered them with its background. The lifted
    // window keeps the slot's size and an empty region.
    if win32LayeredChildrenSupported {
        var surface: HWND?
        let placeholder = win32CreateLiftedLayer(in: context, geometry: Win32LiftGeometry()) {
            surface = createD2DSurface(view: content, opacity: target.opacity, scale: target.scale,
                                       angle: target.angle, haloSpread: max(reach, 1), slotSize: natural,
                                       centerScaled: true, from: from, context: $0)
            return surface
        }
        if let placeholder, let layer = win32LiftedLayer(placeholder: placeholder) {
            SetWindowRgn(layer.lifted, CreateRectRgn(0, 0, 0, 0), false)
            win32AttachHalo(to: layer, reach: max(reach, 1)) { _, _, _ in [] }  // the surface pushes its pixels
            if let surface { win32D2DSurfaceState(surface)?.refreshHalo() }
        }
        return placeholder
    }
    return win32CreateLiftedLayer(
        in: context,
        geometry: Win32LiftGeometry(outset: reach, contentFillsLifted: true)
    ) {
        createD2DSurface(view: content, opacity: target.opacity, scale: target.scale, angle: target.angle,
                         slotSize: natural, centerScaled: true, from: from, context: $0)
    }
}

/// An effect chain (`.scaleEffect`, `.rotationEffect`, `.opacity` inside
/// them) over native controls: they stay live in a nearly invisible lifted
/// window and are drawn from snapshots in its halo. The values fold and
/// are kept by identity like a surface's. Without layered child windows
/// the content is shown as is.
private func win32NativeEffectLayer<V: View & _D2DFoldableEffect>(_ outer: V, in context: RenderContext) -> HWND? {
    var target = D2DEffectValues()
    var inner: any View = outer
    while let effect = inner as? any _D2DFoldableEffect {
        target.opacity *= effect._effectOpacity
        target.scale *= effect._effectScale
        target.angle += effect._effectAngle
        inner = effect._effectContent
    }
    let previous = win32SwapKeptValue(V.self, target)
    guard win32LayeredChildrenSupported,
          target != D2DEffectValues() || (previous != nil && previous != target) else {
        return winRenderView(inner, in: context)
    }
    return win32NativeEffectLayer(content: inner, target: target, from: previous, in: context)
}

private func win32NativeEffectLayer<Content: View>(content: Content, target: D2DEffectValues,
                                                   from: D2DEffectValues?, in context: RenderContext) -> HWND? {
    let animation = getCurrentAnimation() ?? consumePendingAnimation()
    let placeholder = win32CreateLiftedLayer(in: context, geometry: Win32LiftGeometry(holdsNestedLayers: true)) {
        winRenderView(content, in: $0)
    }
    if let placeholder, let layer = win32LiftedLayer(placeholder: placeholder) {
        win32ApplyNativeEffect(layer, target: target, from: from, animation: animation)
    }
    return placeholder
}

/// How far, in logical points, content drawn at `drawn` size (pixels)
/// centered over a slot of `natural` size reaches past the slot.
private func transformReach(natural: (width: Float, height: Float), drawn: (width: Float, height: Float),
                            dpiScale: Float) -> Double {
    let reach = max(0, (drawn.width - natural.width) / 2, (drawn.height - natural.height) / 2)
    return Double((reach / dpiScale).rounded(.up))
}

extension AnimatedView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        // Scope the animation into currentAnimation TLS so that all
        // D2D surfaces created within this subtree pick it up.
        // This is the synchronous .animation() path — distinct from
        // the deferred withAnimation() path that uses pendingAnimation.
        let previous = getCurrentAnimation()
        setCurrentAnimation(animation)
        defer { setCurrentAnimation(previous) }
        return winRenderView(content, in: context)
    }
}

// MARK: - Text formatting Win32 extensions

/// Collect all Static text controls in the HWND subtree via DFS.
/// Text modifiers apply to every label in the subtree, not just the first,
/// so that container-level modifiers like VStack { ... }.lineLimit(1) work.
private func findAllStaticLabels(in hwnd: HWND) -> [HWND] {
    var result: [HWND] = []
    collectStaticLabels(in: hwnd, into: &result)
    return result
}

/// The labels a `.lineLimit` decided in the outermost one's build; nil
/// outside it. Rendering is on the UI thread.
nonisolated(unsafe) private var lineLimitDecided: Set<HWND>?

/// The flat buttons (string titles) at and under `hwnd`.
private func findAllFlatButtons(in hwnd: HWND) -> [HWND] {
    var result: [HWND] = []
    func collect(_ h: HWND) {
        if flatButtonState(h) != nil { result.append(h) }
        var child = GetWindow(h, UINT(GW_CHILD))
        while let c = child {
            collect(c)
            child = GetWindow(c, UINT(GW_HWNDNEXT))
        }
    }
    collect(hwnd)
    return result
}

private func collectStaticLabels(in hwnd: HWND, into result: inout [HWND]) {
    if className(of: hwnd) == "Static" {
        let style = win32_GetWindowLongPtrW(hwnd, GWL_STYLE)
        if style & LONG_PTR(SS_NOTIFY) != 0 {
            result.append(hwnd)
            return // Static controls don't have Static children
        }
    }
    var child = GetWindow(hwnd, UINT(GW_CHILD))
    while let c = child {
        collectStaticLabels(in: c, into: &result)
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
}

/// Get the window class name as a String.
private func className(of hwnd: HWND) -> String {
    var buffer: [WCHAR] = Array(repeating: 0, count: 256)
    _ = GetClassNameW(hwnd, &buffer, Int32(buffer.count))
    return String(decodingCString: buffer, as: UTF16.self)
}

extension LineLimitView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        // The limit is an environment value: one set further in, in this
        // build, wins, and a one-line (no style, .bordered) button label
        // doesn't take it, as in SwiftUI (#637). What a limit decides is
        // kept for the outermost one's build only: a kept lazy row takes a
        // changed limit around it again.
        let outermost = lineLimitDecided == nil
        if outermost { lineLimitDecided = [] }
        defer { if outermost { lineLimitDecided = nil } }
        let lineLimit = self.lineLimit
        let hwnd = win32WithTextLayoutAround({ $0.lineLimit = .some(lineLimit) }, { winRenderView(content, in: context) })
        guard let hwnd else { return hwnd }
        func decide(_ h: HWND) -> Bool { lineLimitDecided!.insert(h).inserted }
        for label in findAllStaticLabels(in: hwnd)
        where !win32IsMarkedTitleText(label) && decide(label) {
            if hostedNodeKind(of: label) == .text {
                // A Text wraps by itself (#342): record the limit, which its
                // height for a width and its wrap style read.
                win32SetLineLimit(label, lineLimit)
                win32UpdateTextWrapStyle(label)
            } else {
                winApplyLineLimit(to: label, root: hwnd)
            }
        }
        // Selectable text (an Edit): the limit caps its height for a width.
        for edit in win32SelectableTextLabels(in: hwnd) where decide(edit) {
            win32SetLineLimit(edit, lineLimit)
        }
        // A string title that wraps (.plain, .borderless, a link in a List
        // row) takes it too; a one-line one ignores it.
        for button in findAllFlatButtons(in: hwnd) where decide(button) {
            win32SetLineLimit(button, lineLimit)
        }
        return hwnd
    }

    private func winApplyLineLimit(to label: HWND, root: HWND) {
        let style = win32_GetWindowLongPtrW(label, GWL_STYLE)

        if lineLimit == 1 {
            // Force single line — restore SS_LEFTNOWORDWRAP even if inner
            // modifier enabled wrapping (last-modifier-wins composition).
            let restored = (style & ~LONG_PTR(0xF)) | LONG_PTR(SS_LEFTNOWORDWRAP) |
                           LONG_PTR(SS_NOTIFY) | LONG_PTR(SS_NOPREFIX)
            win32_SetWindowLongPtrW(label, GWL_STYLE, restored)

            // Shrink height back to single line in case inner modifier expanded it
            let textLen = GetWindowTextLengthW(label) + 1
            var textBuf: [WCHAR] = Array(repeating: 0, count: Int(textLen))
            GetWindowTextW(label, &textBuf, textLen)

            let hdc = GetDC(label)
            defer { ReleaseDC(label, hdc) }
            let hfont = HFONT(bitPattern: UInt(bitPattern: Int(SendMessageW(label, UINT(WM_GETFONT), 0, 0))))
            let oldFont = hfont.map { SelectObject(hdc, $0) }
            defer { if let oldFont { SelectObject(hdc, oldFont) } }

            var singleRect = RECT(left: 0, top: 0, right: 10000, bottom: 10000)
            DrawTextW(hdc, textBuf, -1, &singleRect, UINT(DT_SINGLELINE | DT_CALCRECT | DT_NOPREFIX))
            let singleH = singleRect.bottom

            var labelRect = RECT()
            GetWindowRect(label, &labelRect)
            var pt = POINT(x: labelRect.left, y: labelRect.top)
            ScreenToClient(GetParent(label), &pt)
            let labelW = labelRect.right - labelRect.left
            SetWindowPos(label, nil, pt.x, pt.y, labelW, singleH, UINT(SWP_NOZORDER))

            InvalidateRect(label, nil, true)
            return
        }

        // Enable word-wrapping: replace SS_LEFTNOWORDWRAP with SS_LEFT
        let newStyle = (style & ~LONG_PTR(SS_LEFTNOWORDWRAP)) | LONG_PTR(SS_LEFT)
        win32_SetWindowLongPtrW(label, GWL_STYLE, newStyle)

        // Measure wrapped height to resize the control
        let textLen = GetWindowTextLengthW(label) + 1
        var textBuf: [WCHAR] = Array(repeating: 0, count: Int(textLen))
        GetWindowTextW(label, &textBuf, textLen)

        var labelRect = RECT()
        GetWindowRect(label, &labelRect)
        var pt = POINT(x: labelRect.left, y: labelRect.top)
        ScreenToClient(GetParent(label), &pt)
        let labelW = labelRect.right - labelRect.left

        let hdc = GetDC(label)
        defer { ReleaseDC(label, hdc) }
        let hfont = HFONT(bitPattern: UInt(bitPattern: Int(SendMessageW(label, UINT(WM_GETFONT), 0, 0))))
        let oldFont = hfont.map { SelectObject(hdc, $0) }
        defer { if let oldFont { SelectObject(hdc, oldFont) } }

        var measureRect = RECT(left: 0, top: 0, right: labelW, bottom: 10000)
        DrawTextW(hdc, textBuf, -1, &measureRect, UINT(DT_WORDBREAK | DT_CALCRECT | DT_NOPREFIX))

        var wrappedH = measureRect.bottom

        // If lineLimit is set, constrain to that many lines
        if let limit = lineLimit, limit > 0 {
            var singleLineRect = RECT(left: 0, top: 0, right: labelW, bottom: 10000)
            DrawTextW(hdc, textBuf, -1, &singleLineRect, UINT(DT_SINGLELINE | DT_CALCRECT | DT_NOPREFIX))
            let lineH = singleLineRect.bottom
            if lineH > 0 {
                wrappedH = min(wrappedH, lineH * Int32(limit))
            }
        }

        SetWindowPos(label, nil, pt.x, pt.y, labelW, wrappedH, UINT(SWP_NOZORDER))
    }
}

extension TruncationModeView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        win32WithTextModifierScope { createTruncating(in: context) }
    }

    private func createTruncating(in context: RenderContext) -> HWND? {
        let mode = self.mode
        // An alignment around this one: in one window its modifier aligns
        // the texts again after this; in a sheet or popover it doesn't run
        // on them, so it's kept here (#699).
        let alignmentAround = getCurrentEnvironment().win32TextLayoutAround.alignment
        let hwnd = win32WithTextLayoutAround({ $0.truncation = mode }, { winRenderView(content, in: context) })
        guard let hwnd else { return hwnd }
        for label in findAllStaticLabels(in: hwnd) where win32DecideText(label, .truncation) {
            win32ApplyTruncation(to: label, mode)
            if let alignmentAround { win32ApplyAlignment(to: label, alignmentAround) }
        }
        return hwnd
    }
}

/// Truncate a Static's text in `mode`.
func win32ApplyTruncation(to label: HWND, _ mode: TruncationMode) {
    let style = win32_GetWindowLongPtrW(label, GWL_STYLE)

    // Clear alignment (low nibble) and ellipsis bits (0x4000, 0x8000)
    // so nested truncation modifiers compose correctly.
    let cleared = style & ~LONG_PTR(0xF | 0x4000 | 0x8000)

    switch mode {
    case .tail:
        // SS_ENDELLIPSIS = 0x4000
        win32_SetWindowLongPtrW(label, GWL_STYLE,
            cleared | LONG_PTR(SS_LEFTNOWORDWRAP) | LONG_PTR(0x4000) | LONG_PTR(SS_NOTIFY) | LONG_PTR(SS_NOPREFIX))
    case .middle:
        // SS_PATHELLIPSIS = 0x8000
        win32_SetWindowLongPtrW(label, GWL_STYLE,
            cleared | LONG_PTR(SS_LEFTNOWORDWRAP) | LONG_PTR(0x8000) | LONG_PTR(SS_NOTIFY) | LONG_PTR(SS_NOPREFIX))
    case .head:
        // Win32 has no head-ellipsis — use end ellipsis as fallback
        win32_SetWindowLongPtrW(label, GWL_STYLE,
            cleared | LONG_PTR(SS_LEFTNOWORDWRAP) | LONG_PTR(0x4000) | LONG_PTR(SS_NOTIFY) | LONG_PTR(SS_NOPREFIX))
    }

    InvalidateRect(label, nil, true)
}

extension LineSpacingView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        // Down in the environment, as in SwiftUI: each Text below records
        // it, and spaces its lines when it wraps (#342 phase 3).
        var env = getCurrentEnvironment()
        env.lineSpacing = spacing
        let previous = getCurrentEnvironment()
        setCurrentEnvironment(env)
        defer { setCurrentEnvironment(previous) }
        return winRenderView(content, in: context)
    }
}

extension MultilineTextAlignmentView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        win32WithTextModifierScope { createAligned(in: context) }
    }

    private func createAligned(in context: RenderContext) -> HWND? {
        let alignment = self.alignment
        let hwnd = win32WithTextLayoutAround({ $0.alignment = alignment }, { winRenderView(content, in: context) })
        guard let hwnd else { return hwnd }
        for label in findAllStaticLabels(in: hwnd) where win32DecideText(label, .alignment) {
            win32ApplyAlignment(to: label, alignment)
        }
        // Selectable text is an Edit: its own alignment bits, keeping
        // ES_MULTILINE and ES_READONLY.
        for edit in win32SelectableTextLabels(in: hwnd) where win32DecideText(edit, .alignment) {
            win32ApplyEditAlignment(to: edit, alignment)
        }
        return hwnd
    }
}

/// Align a Static's lines.
func win32ApplyAlignment(to label: HWND, _ alignment: TextAlignment) {
    let style = win32_GetWindowLongPtrW(label, GWL_STYLE)
    // Clear SS_LEFT (0), SS_CENTER (1), SS_RIGHT (2), SS_LEFTNOWORDWRAP (0xC)
    let cleared = style & ~LONG_PTR(0xF)

    switch alignment {
    case .leading:
        win32_SetWindowLongPtrW(label, GWL_STYLE,
            cleared | LONG_PTR(SS_LEFT) | LONG_PTR(SS_NOTIFY) | LONG_PTR(SS_NOPREFIX))
    case .center:
        win32_SetWindowLongPtrW(label, GWL_STYLE,
            cleared | LONG_PTR(SS_CENTER) | LONG_PTR(SS_NOTIFY) | LONG_PTR(SS_NOPREFIX))
    case .trailing:
        win32_SetWindowLongPtrW(label, GWL_STYLE,
            cleared | LONG_PTR(SS_RIGHT) | LONG_PTR(SS_NOTIFY) | LONG_PTR(SS_NOPREFIX))
    }

    InvalidateRect(label, nil, true)
}

/// Align a selectable text's (an Edit's) lines.
func win32ApplyEditAlignment(to edit: HWND, _ alignment: TextAlignment) {
    let style = win32_GetWindowLongPtrW(edit, GWL_STYLE) & ~LONG_PTR(ES_CENTER | ES_RIGHT)
    let bits: Int32
    switch alignment {
    case .leading: bits = ES_LEFT
    case .center: bits = ES_CENTER
    case .trailing: bits = ES_RIGHT
    }
    win32_SetWindowLongPtrW(edit, GWL_STYLE, style | LONG_PTR(bits))
    InvalidateRect(edit, nil, true)
}

// MARK: - onSubmit Win32 extension

extension OnSubmitView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        var env = getCurrentEnvironment()
        env.submitAction = SubmitAction(handler: action)
        let prev = getCurrentEnvironment()
        setCurrentEnvironment(env)
        defer { setCurrentEnvironment(prev) }
        return winRenderView(content, in: context)
    }
}

// MARK: - keyboardShortcut Win32 extension

extension KeyboardShortcutView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        let prev = getCurrentEnvironment()
        var env = prev
        env.keyboardShortcut = shortcut
        setCurrentEnvironment(env)
        defer { setCurrentEnvironment(prev) }
        return winRenderView(content, in: context)
    }
}

// MARK: - Tag Win32 extension

extension TagView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        setCurrentTagValue(tagValue)
        defer { clearCurrentTagValue() }
        return winRenderView(content, in: context)
    }
}

// MARK: - fullScreenCover Win32 extension

/// Property name stored on the root window to track the active fullscreen cover HWND.
private let fullScreenCoverPropName: UnsafePointer<WCHAR> = {
    "SwiftUIFullScreenCover".withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}()

/// The cover opened last in `root`'s window, if it's still open: for a cover
/// modifier rendered outside any host's pass.
private func win32ActiveFullScreenCover(for root: HWND) -> HWND? {
    guard let existing = GetPropW(root, fullScreenCoverPropName),
          let cover = HWND(bitPattern: Int(bitPattern: existing)), IsWindow(cover) else { return nil }
    return cover
}

/// The cover one `.fullScreenCover` presented, kept by that view's identity
/// in its host's pass, as each `.sheet` keeps its sheet (#467). Sharing one
/// slot on the root window, one cover modifier closed or blocked another's.
private final class Win32CoverSlot: Win32Presentation {
    /// Cleared when the cover is destroyed: Windows can give its handle to
    /// another window.
    var window: HWND?
    var open: HWND? {
        guard let window, IsWindow(window), GetPropW(window, fullScreenCoverInfoPropName) != nil else { return nil }
        return window
    }

    /// Close the cover, from the message loop, as a sheet's slot does.
    func presenterGone() {
        guard let window = open, let handle = GetPropW(window, fullScreenCoverInfoPropName),
              let raw = UnsafeMutableRawPointer(bitPattern: Int(bitPattern: handle)) else { return }
        let info = Unmanaged<FullScreenCoverDismissInfo>.fromOpaque(raw).takeUnretainedValue()
        runOnMainThread(hwnd: info.root) { [self] in
            guard self.window == window, IsWindow(window) else { return }
            info.keepsBinding = true
            DestroyWindow(window)
        }
    }
}

private func win32CoverSlot(_ type: Any.Type) -> Win32CoverSlot? {
    guard let lifecycle = win32CurrentPassLifecycle(), let identity = lifecycle.recorder.record(type) else {
        return nil
    }
    if let slot = lifecycle.presentations[identity] as? Win32CoverSlot { return slot }
    let slot = Win32CoverSlot()
    lifecycle.presentations[identity] = slot
    return slot
}

private class FullScreenCoverDismissInfo {
    /// Sets the presenting view's binding: its last rebuild's.
    var dismiss: () -> Void
    /// What the cover shows; its window holds it.
    weak var content: Win32PresentedContent?
    var onDismiss: (() -> Void)?
    let root: HWND
    let popupHwnd: UnsafeMutablePointer<HWND?>
    var keyboardHook: HHOOK?
    var dismissed = false
    /// The slot that holds this cover, cleared when the cover is destroyed.
    weak var slot: Win32CoverSlot?
    /// Its presenting view went: onDismiss runs, the binding stays.
    var keepsBinding = false
    init(root: HWND, dismiss: @escaping () -> Void, onDismiss: (() -> Void)?) {
        self.root = root
        self.dismiss = dismiss
        self.onDismiss = onDismiss
        self.popupHwnd = .allocate(capacity: 1)
        self.popupHwnd.initialize(to: nil)
    }
    deinit {
        popupHwnd.deallocate()
    }
    func dismissOnce() {
        guard !dismissed else { return }
        dismissed = true
        removeKeyboardHook()
        if !keepsBinding { dismiss() }
        onDismiss?()
    }
    func removeKeyboardHook() {
        if let hook = keyboardHook {
            UnhookWindowsHookEx(hook)
            keyboardHook = nil
        }
    }
}

/// Thread-local keyboard hook: intercepts VK_ESCAPE from any focused child
/// inside the fullscreen cover and posts WM_CLOSE to the popup window.
private let fullScreenCoverKeyboardHookProc: HOOKPROC = { (nCode, wParam, lParam) in
    if nCode >= 0, wParam == WPARAM(VK_ESCAPE) {
        // lParam bit 31 = transition state (1 = key being released)
        // Only act on key-down (bit 31 == 0)
        if lParam & (1 << 31) == 0 {
            let focus = GetFocus()
            // Walk up from focused control to see if it's inside a fullscreen cover
            var current = focus
            while let hwnd = current {
                if GetPropW(hwnd, fullScreenCoverInfoPropName) != nil {
                    // Turned off: the key goes on, as in a sheet, to a
                    // .cancelAction button or .onExitCommand.
                    if win32InteractiveDismissDisabled(in: hwnd) { break }
                    PostMessageW(hwnd, UINT(WM_CLOSE), 0, 0)
                    return 1  // swallow the keystroke
                }
                current = GetParent(hwnd)
            }
        }
    }
    return CallNextHookEx(nil, nCode, wParam, lParam)
}

private let fullScreenCoverInfoPropName: UnsafePointer<WCHAR> = {
    "SwiftUIFullScreenCoverInfo".withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}()

private let fullScreenCoverProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    switch uMsg {
    case UINT(WM_CLOSE):
        if let hwnd, win32InteractiveDismissDisabled(in: hwnd) { return 0 }
        if dwRefData != 0 {
            let info = Unmanaged<FullScreenCoverDismissInfo>.fromOpaque(
                UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
            ).takeUnretainedValue()
            info.dismissOnce()
        }
        DestroyWindow(hwnd)
        return 0
    case UINT(WM_NCDESTROY):
        if dwRefData != 0 {
            let info = Unmanaged<FullScreenCoverDismissInfo>.fromOpaque(
                UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
            )
            let val = info.takeUnretainedValue()
            if let last = GetPropW(val.root, fullScreenCoverPropName),
               HWND(bitPattern: Int(bitPattern: last)) == hwnd {
                RemovePropW(val.root, fullScreenCoverPropName)
            }
            RemovePropW(hwnd, fullScreenCoverInfoPropName)
            if let slot = val.slot, slot.window == hwnd { slot.window = nil }
            val.dismissOnce()
            info.release()
        }
        RemoveWindowSubclass(hwnd, fullScreenCoverProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    default:
        break
    }
    return DefSubclassProc(hwnd, uMsg, wParam, lParam)
}

extension FullScreenCoverView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        // The anchor and the content at paths of their own (#478).
        guard let anchor = withViewPathComponent(.child(0), { winRenderView(content, in: context) })
        else { return nil }

        let root = findRootWindow(from: anchor)
        let slot = win32CoverSlot(Self.self)
        let existingCover = slot.map(\.open) ?? win32ActiveFullScreenCover(for: root)
        // Its binding is the host's read; the cover's content has a host of
        // its own.
        let isPresentedNow = win32TrackOwnReads { isPresented.wrappedValue }

        if isPresentedNow {
            // Duplicate prevention: skip if cover already open. Its content
            // stays, so its views haven't disappeared.
            if let existingCover {
                // Only this modifier's own: outside a pass it may be another's.
                if slot != nil, let handle = GetPropW(existingCover, fullScreenCoverInfoPropName),
                   let raw = UnsafeMutableRawPointer(bitPattern: Int(bitPattern: handle)) {
                    let info = Unmanaged<FullScreenCoverDismissInfo>.fromOpaque(raw).takeUnretainedValue()
                    let binding = isPresented
                    info.dismiss = { binding.wrappedValue = false }
                    info.onDismiss = onDismiss
                    info.content?.update(coverContent)
                }
                return anchor
            }

            // Get screen dimensions for fullscreen
            let screenW = GetSystemMetrics(SM_CXSCREEN)
            let screenH = GetSystemMetrics(SM_CYSCREEN)

            // Its class may not be registered yet: a cover opened before
            // any stack was rendered got no window.
            registerStackClassIfNeeded(hInstance: context.hInstance)
            // WS_EX_TOPMOST ensures cover appears above the taskbar
            let popup = CreateWindowExW(
                DWORD(WS_EX_TOPMOST),
                stackContainerClassName, nil,
                DWORD(WS_POPUP) | DWORD(WS_VISIBLE),
                0, 0, screenW, screenH,
                win32ContainingPresentationWindow(from: context.parent) ?? root, nil, context.hInstance, nil
            )

            if let popup {
                slot?.window = popup
                // Track the cover on the root window
                SetPropW(root, fullScreenCoverPropName,
                         HANDLE(bitPattern: Int(bitPattern: popup)))

                // Set up dismiss info and subclass for Escape/close handling
                let binding = isPresented
                let dismissCb = onDismiss
                let dismissInfo = FullScreenCoverDismissInfo(
                    root: root,
                    dismiss: { binding.wrappedValue = false },
                    onDismiss: dismissCb
                )
                dismissInfo.slot = slot
                let infoPtr = Unmanaged.passRetained(dismissInfo).toOpaque()
                SetPropW(popup, fullScreenCoverInfoPropName,
                         HANDLE(bitPattern: Int(bitPattern: infoPtr)))
                SetWindowSubclass(popup, fullScreenCoverProc, 0,
                                  DWORD_PTR(UInt(bitPattern: infoPtr)))

                // Install thread-local keyboard hook for Escape from any child
                dismissInfo.popupHwnd.pointee = popup
                let hook = SetWindowsHookExW(
                    WH_KEYBOARD, fullScreenCoverKeyboardHookProc,
                    nil, GetCurrentThreadId()
                )
                dismissInfo.keyboardHook = hook

                // The content, with a host of its own that follows this view.
                let content = Win32PresentedContent(coverContent)
                content.dismiss = DismissAction { [weak dismissInfo] in
                    dismissInfo?.dismissOnce()
                    if IsWindow(popup) {
                        DestroyWindow(popup)
                    }
                }
                dismissInfo.content = content
                let childCtx = RenderContext(parent: popup, hInstance: context.hInstance)
                let child = content.makeWindow(in: childCtx)
                SetWindowPos(child, nil, 0, 0, screenW, screenH, UINT(SWP_NOZORDER))

                // Bring to front
                SetForegroundWindow(popup)
            }
        } else if let existingCover {
            // Programmatic dismiss: isPresented set to false while cover is open
            DestroyWindow(existingCover)
        }

        return anchor
    }
}

// MARK: - Aspect ratio Win32 extension

extension AspectRatioView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        guard let hwnd = winRenderView(content, in: context) else { return nil }
        guard let ratio else { return hwnd }

        var rect = RECT()
        GetWindowRect(hwnd, &rect)
        let w = Double(rect.right - rect.left)
        let h = Double(rect.bottom - rect.top)
        guard w > 0 && h > 0 else { return hwnd }

        let currentRatio = w / h
        var newW = w
        var newH = h

        switch contentMode {
        case .fit:
            if currentRatio > ratio {
                newW = h * ratio
            } else {
                newH = w / ratio
            }
        case .fill:
            if currentRatio > ratio {
                newH = w / ratio
            } else {
                newW = h * ratio
            }
        }

        SetWindowPos(hwnd, nil, 0, 0, Int32(newW), Int32(newH),
                     UINT(SWP_NOMOVE | SWP_NOZORDER))
        return hwnd
    }
}

// MARK: - Gradient Win32 extensions

/// A gradient's stops for the D2D shim: positions, and RGBA four floats a
/// stop. `map` moves a position (a radial gradient's radii).
func win32GradientStops(_ stops: [Gradient.Stop], map: (Double) -> Double = { $0 })
    -> (positions: [Float], rgba: [Float]) {
    let sorted = stops.sorted { $0.location < $1.location }
    return (sorted.map { Float(map($0.location)) },
            sorted.flatMap { [Float($0.color.red), Float($0.color.green), Float($0.color.blue), Float($0.color.alpha)] })
}

/// Fill the `w` x `h` target with a gradient brush `make` creates from the
/// stops, falling back to the first stop's color if D2D can't make it.
private func win32FillGradient(_ rt: D2DRenderTarget, solid: D2DBrush, w: Float, h: Float,
                               stops: [Gradient.Stop], positions: [Float], rgba: [Float],
                               make: (UnsafePointer<Float>, UnsafePointer<Float>, UINT32,
                                      UnsafeMutablePointer<D2DBrush?>) -> HRESULT) {
    guard let first = stops.min(by: { $0.location < $1.location }) else { return }
    var gradient: D2DBrush?
    let hr = positions.withUnsafeBufferPointer { p in
        rgba.withUnsafeBufferPointer { c in make(p.baseAddress!, c.baseAddress!, UINT32(positions.count), &gradient) }
    }
    if hr >= 0, let gradient {
        d2d1_RenderTarget_FillRectangle(rt, gradient, 0, 0, w, h)
        d2d1_Brush_Release(gradient)
    } else {
        let c = first.color
        d2d1_SolidColorBrush_SetColor(solid, Float(c.red), Float(c.green), Float(c.blue), Float(c.alpha))
        d2d1_RenderTarget_FillRectangle(rt, solid, 0, 0, w, h)
    }
}

extension LinearGradient: WinRenderable {
    /// A D2D linear gradient from `startPoint` to `endPoint` of the view's
    /// bounds, as SwiftUI's.
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        let stops = gradient.stops
        let (positions, rgba) = win32GradientStops(stops)
        let start = startPoint, end = endPoint
        return win32SeeThroughIfTranslucent(createShapeSurface(draw: { rt, brush, w, h in
            win32FillGradient(rt, solid: brush, w: w, h: h, stops: stops, positions: positions, rgba: rgba) {
                d2d1_RenderTarget_CreateLinearGradientBrush(
                    rt, $0, $1, $2,
                    Float(start.x) * w, Float(start.y) * h, Float(end.x) * w, Float(end.y) * h, $3)
            }
        }, context: context), stops: stops)
    }
}

extension RadialGradient: WinRenderable {
    /// A D2D radial gradient around `center`, its stops running from
    /// `startRadius` to `endRadius` (points), as SwiftUI's: inside the
    /// start radius the first color, past the end radius the last.
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        let stops = gradient.stops
        let startR = max(0, startRadius), endR = max(startRadius, endRadius)
        // D2D's stops run from the center to the radius: move them into
        // startRadius...endRadius.
        let (positions, rgba) = win32GradientStops(stops) { location in
            endR > 0 ? (startR + location * (endR - startR)) / endR : location
        }
        let center = self.center
        let scale = Float(dpiScaleFactor(for: context.parent))
        return win32SeeThroughIfTranslucent(createShapeSurface(draw: { rt, brush, w, h in
            let radius = max(Float(endR) * scale, 0.5)
            win32FillGradient(rt, solid: brush, w: w, h: h, stops: stops, positions: positions, rgba: rgba) {
                d2d1_RenderTarget_CreateRadialGradientBrush(
                    rt, $0, $1, $2, Float(center.x) * w, Float(center.y) * h, radius, radius, $3)
            }
        }, context: context), stops: stops)
    }
}

// MARK: - Text decoration Win32 extensions

/// Apply an HFONT with the given weight/italic to all descendants.
/// Apply font style modifications to an HWND, preserving existing attributes.
/// Pass nil for parameters that should keep their current value.
private func winApplyFontStyle(to hwnd: HWND, weight: Int32? = nil, italic: Bool? = nil, underline: Bool? = nil, strikeout: Bool? = nil, hInstance: HINSTANCE) {
    // Every text below, as .font does, not only the content's root; not
    // what a modifier further in set (#646).
    let apply = {
        applyFontStyle(to: hwnd, isRoot: true, weight: weight, italic: italic,
                       underline: underline, strikeout: strikeout)
    }
    // The containers between take the texts' new sizes (#654); a line
    // under or through a text doesn't change its size.
    if weight == nil && italic == nil { apply() } else { winChangeKeepingNaturalSizes(in: hwnd, apply) }
}

private func applyFontStyle(to hwnd: HWND, isRoot: Bool, weight: Int32?, italic: Bool?,
                            underline: Bool?, strikeout: Bool?) {
    let currentFont = HFONT(bitPattern: UInt(bitPattern: Int(SendMessageW(hwnd, UINT(WM_GETFONT), 0, 0))))
    // The root as before; below it, the windows with a font of their own
    // and string titles, but not what is typed in a field or picked in a
    // picker, as in SwiftUI.
    let className = getWindowClassName(hwnd)
    let isInput = (className == "Edit" && !win32IsSelectableText(hwnd)) || className == "ComboBox"
    // A string title with no font of its own draws in the body font.
    if isRoot || ((currentFont != nil || flatButtonState(hwnd) != nil) && !isInput) {
        let weight = weight.flatMap { win32DecideText(hwnd, .weight) ? $0 : nil }
        let italic = italic.flatMap { win32DecideText(hwnd, .italic) ? $0 : nil }
        let underline = underline.flatMap { win32DecideText(hwnd, .underline) ? $0 : nil }
        let strikeout = strikeout.flatMap { win32DecideText(hwnd, .strikeout) ? $0 : nil }
        if weight != nil || italic != nil || underline != nil || strikeout != nil {
            var lf = LOGFONTW()
            if let currentFont {
                GetObjectW(currentFont, Int32(MemoryLayout<LOGFONTW>.size), &lf)
            } else {
                // Match the default body size Text is measured with (14px × DPI scale).
                lf.lfHeight = -Int32(defaultBodyFontSize * dpiScaleFactor(for: hwnd))
                lf.lfQuality = BYTE(CLEARTYPE_QUALITY)
                lf.lfWeight = FW_REGULAR
                let name: [WCHAR] = Array("Segoe UI".utf16) + [0]
                withUnsafeMutablePointer(to: &lf.lfFaceName) { ptr in
                    ptr.withMemoryRebound(to: WCHAR.self, capacity: 32) { dest in
                        for i in 0..<min(name.count, 32) { dest[i] = name[i] }
                    }
                }
            }
            if let weight { lf.lfWeight = weight }
            if let italic { lf.lfItalic = italic ? 1 : 0 }
            if let underline { lf.lfUnderline = underline ? 1 : 0 }
            if let strikeout { lf.lfStrikeOut = strikeout ? 1 : 0 }
            if let newFont = styledFont(lf) {
                SendMessageW(hwnd, UINT(WM_SETFONT), WPARAM(UInt(bitPattern: newFont)), 1)
                // A symbol keeps its box fitted to its glyph, not a text line's.
                if GetPropW(hwnd, iconFontLockedPropName) != nil {
                    win32FitSymbolBoxToGlyph(hwnd)
                } else {
                    remeasureControlIfNeeded(hwnd: hwnd, hfont: newFont)
                }
            }
        }
    }
    var child = GetWindow(hwnd, UINT(GW_CHILD))
    while let c = child {
        applyFontStyle(to: c, isRoot: false, weight: weight, italic: italic,
                       underline: underline, strikeout: strikeout)
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
}

extension BoldView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        win32WithTextModifierScope {
            guard let hwnd = win32WithTextAround({ $0.weight = FW_BOLD }, { winRenderView(content, in: context) }) else { return nil }
            winApplyFontStyle(to: hwnd, weight: FW_BOLD, hInstance: context.hInstance)
            return hwnd
        }
    }
}

extension ItalicView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        win32WithTextModifierScope {
            guard let hwnd = win32WithTextAround({ $0.italic = true }, { winRenderView(content, in: context) }) else { return nil }
            winApplyFontStyle(to: hwnd, italic: true, hInstance: context.hInstance)
            return hwnd
        }
    }
}

extension FontWeightView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        win32WithTextModifierScope { createWithWeight(in: context) }
    }

    private func createWithWeight(in context: RenderContext) -> HWND? {
        let w: Int32
        switch weight {
        case .ultraLight: w = FW_ULTRALIGHT
        case .thin:       w = FW_THIN
        case .light:      w = FW_LIGHT
        case .regular:    w = FW_REGULAR
        case .medium:     w = FW_MEDIUM
        case .semibold:   w = FW_SEMIBOLD
        case .bold:       w = FW_BOLD
        case .heavy:      w = FW_HEAVY
        case .black:      w = FW_BLACK
        }
        guard let hwnd = win32WithTextAround({ $0.weight = w }, { winRenderView(content, in: context) }) else { return nil }
        winApplyFontStyle(to: hwnd, weight: w, hInstance: context.hInstance)
        return hwnd
    }
}

extension UnderlineView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        win32WithTextModifierScope {
            let isActive = self.isActive
            guard let hwnd = win32WithTextAround({ $0.underline = isActive }, { winRenderView(content, in: context) }) else { return nil }
            // Off decides too: `.underline(false)` inside one that's on wins.
            winApplyFontStyle(to: hwnd, underline: isActive, hInstance: context.hInstance)
            return hwnd
        }
    }
}

extension StrikethroughView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        win32WithTextModifierScope {
            let isActive = self.isActive
            guard let hwnd = win32WithTextAround({ $0.strikeout = isActive }, { winRenderView(content, in: context) }) else { return nil }
            // Off decides too: `.strikethrough(false)` inside one that's on wins.
            winApplyFontStyle(to: hwnd, strikeout: isActive, hInstance: context.hInstance)
            return hwnd
        }
    }
}

extension TextCaseView: WinRendersChildrenUntracked, WinRenderable {
    /// Win32 has no text transform: the case goes down in the environment
    /// (`\.textCase`, as in SwiftUI), and each Text applies it to its string
    /// before measuring. `.textCase(nil)` turns an outer one off.
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        var env = getCurrentEnvironment()
        env.textCase = textCase
        let prev = getCurrentEnvironment()
        setCurrentEnvironment(env)
        defer { setCurrentEnvironment(prev) }
        return winRenderView(content, in: context)
    }
}

// MARK: - ScrollViewReader + ID Win32 extensions

extension IdView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        guard let hwnd = withViewPathComponent(.explicit(AnyHashable(id)), {
            winRenderView(content, in: context)
        }) else { return nil }
        // Found by the ScrollViewReader it is in (Win32ScrollTargets.swift).
        win32MarkScrollTarget(hwnd, id: AnyHashable(id))
        return hwnd
    }
}

extension ScrollViewReader: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        var proxy = ScrollViewProxy()
        // Where the reader's content window is, set once it is rendered.
        // Kept under the reader's identity, so a proxy from an earlier build
        // reaches the content that replaced it.
        var target = Win32ScrollReaderTarget()
        if let lifecycle = win32CurrentPassLifecycle(), let identity = lifecycle.recorder.record(Self.self) {
            if let kept = lifecycle.restorable.value(Win32ScrollReaderTarget.self, for: identity) {
                target = kept
            } else {
                lifecycle.restorable.set(target, for: identity)
            }
        }
        proxy.scrollToAction = { [target] anyID, anchor in
            // Only in this reader's content (Win32ScrollTargets.swift).
            guard let root = target.root, IsWindow(root) else { return }
            // A lazy stack's row, by its ForEach element's id: built or not,
            // the stack scrolls to it and builds it (#287 phase 3).
            if let (lazy, index) = winLazyStackRow(withID: anyID, under: root) {
                lazy.scrollToRow(index, anchor: anchor)
                return
            }
            // A view rendered with `.id(_:)`, or a ForEach row by its
            // element's id: the first in the content.
            guard let target = win32ScrollTarget(withID: anyID, under: root) else { return }
            win32ScrollToWindow(target, anchor: anchor)
        }
        let root = winRenderView(win32TrackOwnReads { content(proxy) }, in: context)
        target.root = root
        return root
    }
}

/// Where a scroll view scrolls to along one axis to show a view from
/// `start`, `length` long, in a visible area `view` long now at `current`,
/// as `scrollTo(_:anchor:)` does in SwiftUI (#704):
/// - with an anchor (its part along this axis, 0 the start, 1 the end), the
///   point `anchor` of the view meets the point `anchor` of the visible
///   area;
/// - without one, it moves as little as needed: not at all for a view in
///   view, else until its near edge is at the area's edge. A view longer
///   than the area stays where it fills the area.
/// The scroll functions keep the result between 0 and the end.
func win32ScrollOffset(start: Int32, length: Int32, view: Int32, current: Int32, anchor: Double?) -> Int32 {
    if let anchor {
        return start + Int32((anchor * Double(length - view)).rounded())
    }
    // Between the two offsets at which one edge of the view meets the same
    // edge of the area: those at which it is whole in view, or for a view
    // longer than the area, those at which it fills it.
    let end = start + length - view
    return min(max(current, min(start, end)), max(start, end))
}

/// Scroll the scroll view around `target` to it, by `anchor` (#704). Only
/// the innermost scroll view moves, along its own axes, as in SwiftUI.
private func win32ScrollToWindow(_ target: HWND, anchor: UnitPoint?) {
    // Find the enclosing scroll container and scroll to make target visible
    var targetRect = RECT()
    GetWindowRect(target, &targetRect)

    var parent = GetParent(target)
    while let p = parent {
        var cls: [WCHAR] = Array(repeating: 0, count: 64)
        GetClassNameW(p, &cls, 64)
        let name = String(decodingCString: cls, as: UTF16.self)
        if name == "SwiftUIScrollView" {
            // Convert target screen position to scroll container client coords.
            // ScreenToClient gives viewport-relative Y, but the content child
            // is already offset by -scrollY. Add current scroll offset to get
            // the true content-relative position.
            var pt = POINT(x: targetRect.left, y: targetRect.top)
            ScreenToClient(p, &pt)

            var si = SCROLLINFO()
            si.cbSize = UINT(MemoryLayout<SCROLLINFO>.size)
            si.fMask = UINT(SIF_POS)
            GetScrollInfo(p, INT(SB_VERT), &si)
            var contentY = pt.y + si.nPos  // viewport-relative + current scroll = content-relative
            var contentX = pt.x + (winScrollViewState(of: p)?.scrollX ?? 0)
            // In tall or wide content, by where layout put it: on
            // screen it may be clamped or shifted (#292, #435).
            if let state = winScrollViewState(of: p), state.isTall || state.isWide,
               let content = state.child,
               let logical = win32LogicalOffset(of: target, in: content, state: state) {
                if state.isTall { contentY = logical.y }
                if state.isWide { contentX = logical.x }
            }

            // Scroll by a 32-bit position: a scroll message carries
            // only 16 bits, too few for a long lazy stack (#287).
            if let state = winScrollViewState(of: p) {
                var area = RECT()
                GetClientRect(p, &area)
                if state.scrollsVertically {
                    state.requestedY = nil
                    winScrollViewScroll(p, state: state, to: win32ScrollOffset(
                        start: contentY, length: targetRect.bottom - targetRect.top,
                        view: area.bottom - area.top, current: state.scrollY, anchor: anchor.map { Double($0.y) }))
                }
                if state.scrollsHorizontally {
                    winScrollViewScrollX(p, state: state, to: win32ScrollOffset(
                        start: contentX, length: targetRect.right - targetRect.left,
                        view: area.right - area.left, current: state.scrollX, anchor: anchor.map { Double($0.x) }))
                }
            }
            break
        }
        parent = GetParent(p)
    }
}

// MARK: - Popover Win32 extension

private let popoverSubclassID: UINT_PTR = 71

private class PopoverState {
    /// The latest view's: a rebuild hands the open popover to the new view.
    var binding: Binding<Bool>
    var anchor: HWND?
    /// Nil once the popup is destroyed.
    var popoverWindow: HWND?
    /// What the popover shows; its window holds it.
    weak var content: Win32PresentedContent?
    init(_ binding: Binding<Bool>, anchor: HWND? = nil) {
        self.binding = binding
        self.anchor = anchor
    }
}

private let popoverPropName: UnsafePointer<WCHAR> = {
    "SwiftUIPopover".withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}()

extension PopoverView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        // The open popover is kept by identity in the host's pass, not on the
        // anchor: a rebuild recreates the anchor, and the new view must find
        // the popover already shown instead of opening a second one (whose
        // activation closed the first and reset isPresented).
        var kept: (store: RestorableStateStore, identity: ViewIdentity)?
        if let lifecycle = win32CurrentPassLifecycle(),
           let identity = lifecycle.recorder.record(Self.self) {
            kept = (lifecycle.restorable, identity)
        }
        // The anchor and the content at paths of their own (#478).
        guard let anchor = withViewPathComponent(.child(0), { winRenderView(content, in: context) })
        else { return nil }

        // Its binding is the host's read; the popover's content has a host
        // of its own.
        let isPresentedNow = win32TrackOwnReads { isPresented.wrappedValue }
        var shown: PopoverState?
        if let (store, identity) = kept,
           let state = store.value(PopoverState.self, for: identity),
           let popup = state.popoverWindow, IsWindow(popup) {
            shown = state
        }

        // A hidden view (an unselected tab, a covered navigation page)
        // presents nothing: its open popover closes, setting isPresented to
        // false, and a new one waits until the view is shown.
        if isPresentedNow, win32PresenterIsHidden(context.parent) {
            if let shown {
                shown.binding = isPresented
                win32ClosePopover(shown)
            }
            return anchor
        }
        if isPresentedNow {
            if let shown, let popup = shown.popoverWindow {
                // Already shown: hand it to this view.
                shown.binding = isPresented
                shown.anchor = anchor
                SetPropW(anchor, popoverPropName, popup)
                shown.content?.update(popoverContent)
                win32NotePresentation(shown, anchor: anchor) { [weak shown] in
                    if let shown { win32ClosePopover(shown) }
                }
                return anchor
            }
            // Guard against duplicate popups on rebuild
            if GetPropW(anchor, popoverPropName) != nil { return anchor }

            // Position popover below the anchor
            var anchorRect = RECT()
            GetWindowRect(anchor, &anchorRect)

            // 4pt below the anchor, its content's size with a 4pt inset, as
            // SwiftUI's popover takes its content's size, and keeps taking
            // it as the content changes.
            let inset = px(4, for: anchor)
            let popupX = anchorRect.left
            let popupY = anchorRect.bottom + inset

            // Its class may not be registered yet: no stack was made before.
            registerStackClassIfNeeded(hInstance: context.hInstance)
            let popup = CreateWindowExW(
                DWORD(WS_EX_TOOLWINDOW),
                stackContainerClassName, nil,
                DWORD(WS_POPUP) | DWORD(WS_BORDER),
                popupX, popupY, 0, 0,
                findRootWindow(from: anchor), nil, context.hInstance, nil
            )

            if let popup {
                // The content, with a host of its own that follows this view.
                let childCtx = RenderContext(parent: popup, hInstance: context.hInstance)
                let content = Win32PresentedContent(popoverContent)
                let child = content.makeWindow(in: childCtx)
                winFitToContent(popup, inset: inset)
                winFitWindow(popup, toContent: child, natural: windowSize(of: child))
                ShowWindow(popup, SW_SHOW)

                // Store popup HWND on anchor for programmatic dismiss
                SetPropW(anchor, popoverPropName, popup)

                // Close popover on deactivation
                let state = PopoverState(isPresented, anchor: anchor)
                state.popoverWindow = popup
                state.content = content
                win32NotePresentation(state, anchor: anchor) { [weak state] in
                    if let state { win32ClosePopover(state) }
                }
                if let (store, identity) = kept { store.set(state, for: identity) }
                let statePtr = Unmanaged.passRetained(state).toOpaque()
                SetWindowSubclass(popup, popoverDismissProc, popoverSubclassID,
                                  DWORD_PTR(UInt(bitPattern: statePtr)))
            }
        } else {
            // Programmatic dismiss: isPresented became false.
            if let shown, let popup = shown.popoverWindow {
                if let anchor = shown.anchor { RemovePropW(anchor, popoverPropName) }
                DestroyWindow(popup)
            }
            if let (store, identity) = kept { store.set(Optional<PopoverState>.none, for: identity) }
            // Destroy the popup if one exists on this anchor.
            if let existingPopup = GetPropW(anchor, popoverPropName) {
                let popupHwnd = UnsafeMutableRawPointer(existingPopup).assumingMemoryBound(to: HWND__.self)
                RemovePropW(anchor, popoverPropName)
                DestroyWindow(popupHwnd)
            }
        }

        return anchor
    }
}

/// The state of the popover whose window is `hwnd`.
private func win32PopoverState(of hwnd: HWND) -> PopoverState? {
    var ref: DWORD_PTR = 0
    guard GetWindowSubclass(hwnd, popoverDismissProc, popoverSubclassID, &ref), ref != 0 else { return nil }
    return Unmanaged<PopoverState>.fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(ref))!).takeUnretainedValue()
}

/// Close `state`'s popover and set its isPresented to false: its view was
/// hidden, or Escape was pressed in it.
private func win32ClosePopover(_ state: PopoverState) {
    if let anchor = state.anchor, IsWindow(anchor) { RemovePropW(anchor, popoverPropName) }
    if let popup = state.popoverWindow, IsWindow(popup) { DestroyWindow(popup) }
    state.binding.wrappedValue = false
}

private let popoverDismissProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    switch uMsg {
    case UINT(WM_ACTIVATE):
        let activateState = Int32(win32_LOWORD(DWORD_PTR(wParam)))
        if activateState == WA_INACTIVE {
            // .interactiveDismissDisabled() in it: a click outside leaves it.
            if let hwnd, win32InteractiveDismissDisabled(in: hwnd) {
                return DefSubclassProc(hwnd, uMsg, wParam, lParam)
            }
            // Dismiss on deactivation (click outside)
            let statePtr = UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
            let state = Unmanaged<PopoverState>.fromOpaque(statePtr).takeUnretainedValue()
            // Clear duplicate guard on anchor
            if let anchor = state.anchor {
                RemovePropW(anchor, popoverPropName)
            }
            state.binding.wrappedValue = false
            DestroyWindow(hwnd)
            return 0
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    case UINT(WM_NCDESTROY):
        if let hwnd { winStopFittingToContent(hwnd) }
        let statePtr = UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
        let state = Unmanaged<PopoverState>.fromOpaque(statePtr)
        win32PresentationClosed(state.takeUnretainedValue())
        // A kept state outlives its popup: mark it closed.
        state.takeUnretainedValue().popoverWindow = nil
        state.release()
        RemoveWindowSubclass(hwnd, popoverDismissProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

// MARK: - Layout modifier Win32 extensions

extension PositionView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        guard let child = winRenderView(content, in: context) else { return nil }
        // .position(x:y:) places the center of the view at (x, y).
        // Offset by half the child's size to convert center → top-left.
        var childRect = RECT()
        GetWindowRect(child, &childRect)
        let childW = childRect.right - childRect.left
        let childH = childRect.bottom - childRect.top
        let left = px(Double(x), for: context.parent) - childW / 2
        let top = px(Double(y), for: context.parent) - childH / 2
        SetWindowPos(child, nil, left, top, 0, 0,
                     UINT(SWP_NOSIZE | SWP_NOZORDER))
        return child
    }
}

extension LayoutPriorityView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        // A stack reads it when splitting its length (#138); wrappers
        // around this view carry it up to the stack's own child.
        let hwnd = winRenderView(content, in: context)
        if let hwnd { setLayoutPriority(hwnd, priority) }
        return hwnd
    }
}

extension FixedSizeView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        // Win32 controls already render at their natural size unless
        // explicitly resized. Horizontally fixed, text in it doesn't wrap
        // (#342); compression itself isn't modelled yet.
        let hwnd = winRenderView(content, in: context)
        if horizontal, let hwnd { win32MarkFixedSize(hwnd) }
        return hwnd
    }
}

// MARK: - contextMenu Win32 extension

private let contextMenuSubclassID: UINT_PTR = 70

private class ContextMenuState {
    let elements: [MenuElement]
    var pendingActions: [UINT: () -> Void]?
    init(_ elements: [MenuElement]) { self.elements = elements }
}

private func bindContextMenuElements(_ elements: [MenuElement]) -> [MenuElement] {
    return elements.map { element in
        switch element {
        case .item(let label, let action):
            return .item(label: label, action: bindActionToCurrentEnvironment(action))
        case .divider:
            return .divider
        case .submenu(let label, let children):
            return .submenu(label: label, children: bindContextMenuElements(children))
        }
    }
}

extension ContextMenuView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        guard let hwnd = winRenderView(content, in: context) else { return nil }

        // Bind every item action to the render-time environment so
        // WM_COMMAND dispatch (later, outside render scope) can still
        // read @Environment(...) safely. See deferred-callback doc.
        let boundElements = bindContextMenuElements(menuElements)
        let state = ContextMenuState(boundElements)
        let statePtr = Unmanaged.passRetained(state).toOpaque()
        SetWindowSubclass(hwnd, contextMenuProc, contextMenuSubclassID,
                          DWORD_PTR(UInt(bitPattern: statePtr)))
        return hwnd
    }
}

private let contextMenuProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    switch uMsg {
    case UINT(WM_RBUTTONUP):
        let statePtr = UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
        let state = Unmanaged<ContextMenuState>.fromOpaque(statePtr).takeUnretainedValue()

        let hmenu = CreatePopupMenu()!
        var cmdID: UINT = 1
        var actions: [UINT: () -> Void] = [:]
        winBuildContextMenu(hmenu, elements: state.elements, cmdID: &cmdID, actions: &actions)

        var pt = POINT()
        GetCursorPos(&pt)
        // TrackPopupMenu dispatches WM_COMMAND synchronously to hwnd
        // when an item is selected. Store actions on state so WM_COMMAND
        // handler can look them up.
        state.pendingActions = actions
        _ = TrackPopupMenu(hmenu, 0, pt.x, pt.y, 0, hwnd, nil)
        state.pendingActions = nil
        DestroyMenu(hmenu)
        return 0

    case UINT(WM_COMMAND):
        let statePtr = UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
        let state = Unmanaged<ContextMenuState>.fromOpaque(statePtr).takeUnretainedValue()
        let cmdIDSelected = UINT(win32_LOWORD(DWORD_PTR(wParam)))
        if let actions = state.pendingActions, let action = actions[cmdIDSelected] {
            action()
            return 0
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    case UINT(WM_NCDESTROY):
        let statePtr = UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
        Unmanaged<ContextMenuState>.fromOpaque(statePtr).release()
        RemoveWindowSubclass(hwnd, contextMenuProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

private func winBuildContextMenu(_ hmenu: HMENU, elements: [MenuElement],
                                  cmdID: inout UINT, actions: inout [UINT: () -> Void]) {
    for element in elements {
        switch element {
        case .item(let label, let action):
            let id = cmdID
            cmdID += 1
            actions[id] = action
            _ = label.withCString(encodedAs: UTF16.self) { wstr in
                AppendMenuW(hmenu, UINT(MF_STRING), UINT_PTR(id), wstr)
            }
        case .divider:
            AppendMenuW(hmenu, UINT(MF_SEPARATOR), 0, nil)
        case .submenu(let label, let children):
            let sub = CreatePopupMenu()!
            winBuildContextMenu(sub, elements: children, cmdID: &cmdID, actions: &actions)
            _ = label.withCString(encodedAs: UTF16.self) { wstr in
                AppendMenuW(hmenu, UINT(MF_POPUP), UINT_PTR(Int(bitPattern: sub)), wstr)
            }
        }
    }
}

// MARK: - onChange Win32 extension

/// A view's value at its last build, for `.onChange`.
private struct Win32OnChangePrevious<V> { let value: V }

/// Run `action` with the old value if `value` changed since this view's last
/// build (#478). The old value is kept by the view's identity in its host's
/// pass, so a child rebuilding alone, or a view appearing before it, is
/// never compared with another view's value. Outside a pass, the shared
/// call-order list as before.
private func win32FireOnChange<V: Equatable>(_ type: Any.Type, _ value: V, _ action: (V, V) -> Void) {
    guard let lifecycle = win32CurrentPassLifecycle(), let identity = lifecycle.recorder.record(type) else {
        return win32TrackOwnReads { _ = onChangeCheckAndFireTwoArg(value: value, action: action) }
    }
    // Two views claiming one identity can't be told apart: compare neither.
    let previous = lifecycle.recorder.timesRecorded(identity) == 1
        ? lifecycle.restorable.value(Win32OnChangePrevious<V>.self, for: identity) : nil
    lifecycle.restorable.set(Win32OnChangePrevious(value: value), for: identity)
    // A view built only to be measured (a TabView's hidden page) runs no
    // actions.
    guard win32AppearanceSuppression == 0 else { return }
    win32TrackOwnReads {
        if let previous, previous.value != value { action(previous.value, value) }
    }
}

extension OnChangeView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        win32FireOnChange(Self.self, value) { _, new in action(new) }
        return winRenderView(content, in: context)
    }
}

extension OnChangeTwoArgView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        win32FireOnChange(Self.self, value, action)
        return winRenderView(content, in: context)
    }
}

// MARK: - Appearance modifier Win32 extensions

extension HiddenView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        guard let hwnd = winRenderView(content, in: context) else { return nil }
        ShowWindow(hwnd, SW_HIDE)
        return hwnd
    }
}

/// A `.blur`'s last radius, kept by identity across rebuilds.
private struct BlurValue: Equatable {
    let radius: Double
}

/// A `.blur` inside another: the two are drawn as one, as two Gaussian
/// blurs make one of radius √(a² + b²). An outer one drawn from a snapshot
/// of the inner one's lifted layer would see nothing of it (#655).
protocol _Win32BlurFolding {
    func _createFoldedBlur(outerRadius: Double, in context: RenderContext) -> HWND?
}

extension BlurView: _Win32BlurFolding {
    func _createFoldedBlur(outerRadius: Double, in context: RenderContext) -> HWND? {
        let combined = (radius * radius + outerRadius * outerRadius).squareRoot()
        if let inner = content as? any _Win32BlurFolding {
            return inner._createFoldedBlur(outerRadius: combined, in: context)
        }
        return win32CreateBlur(content: content, radius: combined, kept: Self.self, in: context)
    }
}

extension BlurView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        if let inner = content as? any _Win32BlurFolding {
            return inner._createFoldedBlur(outerRadius: radius, in: context)
        }
        return win32CreateBlur(content: content, radius: radius, kept: Self.self, in: context)
    }
}

/// `content` blurred by `radius`; `kept` is the type its last radius is
/// kept under.
private func win32CreateBlur<Content: View, Kept>(content: Content, radius: Double, kept: Kept.Type,
                                                  in context: RenderContext) -> HWND? {
    do {
        // Content drawn with Direct2D (Text, Color, Divider and the
        // modifiers over them) is drawn on a surface that blurs its pixels.
        // Native controls can't be redrawn blurred: they're shown as is.
        // The surface is a lifted layer's whole window, 3 sigma larger than
        // the slot on every side, so the blur spreads past the view's
        // bounds without changing its layout
        // (docs/proposals/win32-visual-overflow.md, phase 3).
        // The last radius is kept by identity, so a change under an
        // animation blurs or sharpens from it; the spread has room for
        // the larger of the two.
        guard isD2DRenderable(content) else {
            return win32CreateNativeBlur(content: content, radius: radius, kept: kept, in: context)
        }
        let previous = win32SwapKeptValue(kept, BlurValue(radius: radius))?.radius
        let largest = max(radius, previous ?? 0)
        guard largest > 0 else { return winRenderView(content, in: context) }
        let spread = 3 * largest
        let from = previous.map { D2DEffectValues(blur: Float($0)) }
        // With layered child windows, the blurred content draws into a
        // see-through halo around the slot, so the views beside it show
        // through the spread. The lifted window keeps the slot's size and
        // an empty region: it shows nothing, and clicks go to the slot
        // (docs/proposals/win32-native-control-effects.md, phase 2).
        if win32LayeredChildrenSupported {
            var surface: HWND?
            let placeholder = win32CreateLiftedLayer(in: context, geometry: Win32LiftGeometry()) {
                surface = createD2DSurface(view: content, blurRadius: radius, haloSpread: spread, from: from, context: $0)
                return surface
            }
            if let placeholder, let layer = win32LiftedLayer(placeholder: placeholder) {
                SetWindowRgn(layer.lifted, CreateRectRgn(0, 0, 0, 0), false)
                win32AttachHalo(to: layer, reach: spread) { _, _, _ in [] }  // the surface pushes its pixels
                if let surface { win32D2DSurfaceState(surface)?.refreshHalo() }
            }
            return placeholder
        }
        return win32CreateLiftedLayer(
            in: context, geometry: Win32LiftGeometry(outset: spread, contentFillsLifted: true)
        ) {
            createD2DSurface(view: content, blurRadius: radius, contentInset: spread, from: from, context: $0)
        }
    }
}

/// Native controls: live in a nearly invisible lifted window, drawn
/// blurred from snapshots in its halo (Win32NativeBlur.swift). Without
/// layered child windows they're shown unblurred.
private func win32CreateNativeBlur<Content: View, Kept>(content: Content, radius: Double, kept: Kept.Type,
                                                        in context: RenderContext) -> HWND? {
    guard win32LayeredChildrenSupported else { return winRenderView(content, in: context) }
    let previous = win32SwapKeptValue(kept, BlurValue(radius: radius))?.radius
    guard max(radius, previous ?? 0) > 0 else { return winRenderView(content, in: context) }
    return win32NativeEffectLayer(content: content, target: D2DEffectValues(blur: Float(radius)),
                                  from: previous.map { D2DEffectValues(blur: Float($0)) }, in: context)
}

// MARK: - Gesture Win32 extensions
//
// Gestures use recursive subclassing: the same subclass proc is installed on
// the root HWND AND every descendant. This means clicks on any child (Button,
// TextField, Text, etc.) fire the gesture without requiring WM_PARENTNOTIFY
// forwarding in every container proc. Child controls remain interactive because
// the gesture procs always call DefSubclassProc to pass messages through.
//
// The handler object is shared across all subclassed HWNDs. Each HWND holds
// its own retain via Unmanaged.passRetained; WM_NCDESTROY releases it.

/// Install a subclass proc recursively on an HWND and all its descendants.
/// The handler is passRetained for each HWND, so WM_NCDESTROY must release.
private func installGestureRecursively<T: AnyObject>(
    on hwnd: HWND, handler: T, proc: SUBCLASSPROC, subclassID: UINT_PTR
) {
    win32MarkGestureRoot(hwnd)
    installGesture(on: hwnd, handler: handler, proc: proc, subclassID: subclassID)
}

/// A window inside with a gesture of the same kind keeps it, and so do the
/// windows inside that one: the inner gesture gets the press, as in
/// SwiftUI. Setting the subclass again would replace its handler, and the
/// handler would never be released.
private func installGesture<T: AnyObject>(
    on hwnd: HWND, handler: T, proc: SUBCLASSPROC, subclassID: UINT_PTR
) {
    var own: DWORD_PTR = 0
    guard !GetWindowSubclass(hwnd, proc, subclassID, &own) else { return }
    let ptr = Unmanaged.passRetained(handler).toOpaque()
    SetWindowSubclass(hwnd, proc, subclassID, DWORD_PTR(UInt(bitPattern: ptr)))

    for child in win32ViewChildren(of: hwnd) {
        installGesture(on: child, handler: handler, proc: proc, subclassID: subclassID)
    }
}

/// Windows made later inside a view with a pointer subclass (a child with
/// its own state rebuilt alone, a lazy row built on scroll) take the
/// subclasses their parent has, as if they had been there when the
/// gesture was rendered: a press on them still starts a tap, a long press
/// or a drag, and a custom button's label still lets clicks through.
/// Windows that have one of their own keep it: it's an inner gesture.
/// Whether `hwnd` has a tap, a long press or a drag, its own or its
/// ancestor's.
func win32HasPointerGesture(_ hwnd: HWND) -> Bool {
    var ref: DWORD_PTR = 0
    return GetWindowSubclass(hwnd, tapGestureProc, tapGestureSubclassID, &ref)
        || GetWindowSubclass(hwnd, longPressGestureProc, longPressSubclassID, &ref)
        || GetWindowSubclass(hwnd, win32DragSubclass.proc, win32DragSubclass.id, &ref)
}

private let gestureRootPropName: UnsafePointer<WCHAR> = {
    "SwiftUIGestureRoot".withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}()

/// `hwnd` is the window of a view with a tap, a long press or a drag.
func win32MarkGestureRoot(_ hwnd: HWND) {
    SetPropW(hwnd, gestureRootPropName, HANDLE(bitPattern: 1))
}

/// Whether a gesture on `hwnd` comes from a view inside `layer` (or
/// `layer` itself), not from one around it.
func win32HasPointerGesture(_ hwnd: HWND, from layer: HWND) -> Bool {
    guard win32HasPointerGesture(hwnd) else { return false }
    var node: HWND? = hwnd
    while let current = node {
        if GetPropW(current, gestureRootPropName) != nil { return true }
        if current == layer { return false }
        if let lifted = win32LiftedLayer(lifted: current) { node = GetParent(lifted.placeholder); continue }
        node = GetParent(current)
    }
    return false
}

/// `.allowsHitTesting(false)`: the pointer goes through.
func win32IsMouseTransparent(_ hwnd: HWND) -> Bool {
    var ref: DWORD_PTR = 0
    return GetWindowSubclass(hwnd, mouseTransparentProc, mouseTransparentSubclassID, &ref)
}

/// `Color.clear`: nothing to hit.
func win32IsClearColor(_ hwnd: HWND) -> Bool {
    var ref: DWORD_PTR = 0
    return GetWindowSubclass(hwnd, colorClearProc, 51, &ref)
}

/// Whether `hwnd` paints a `.background` color of its own, not clear.
func win32PaintsBackground(_ hwnd: HWND) -> Bool {
    var ref: DWORD_PTR = 0
    guard GetWindowSubclass(hwnd, backgroundProc, 11, &ref), ref != 0,
          let raw = UnsafeMutableRawPointer(bitPattern: UInt(ref)) else { return false }
    let info = Unmanaged<BackgroundInfo>.fromOpaque(raw).takeUnretainedValue()
    return info.translucent != nil || info.brush(for: hwnd) != nil
}

func win32InheritPointerSubclasses(into subtree: HWND, from parent: HWND) {
    let kinds: [(proc: SUBCLASSPROC, id: UINT_PTR, retained: Bool)] = [
        (mouseTransparentProc, mouseTransparentSubclassID, false),
        (longPressGestureProc, longPressSubclassID, true),
        (tapGestureProc, tapGestureSubclassID, true),
        (win32DragSubclass.proc, win32DragSubclass.id, false),
        (win32GivesWaySubclass.proc, win32GivesWaySubclass.id, false),
    ]
    var inherited: [(proc: SUBCLASSPROC, id: UINT_PTR, ref: DWORD_PTR, retained: Bool)] = []
    for kind in kinds {
        var ref: DWORD_PTR = 0
        if GetWindowSubclass(parent, kind.proc, kind.id, &ref) {
            inherited.append((kind.proc, kind.id, ref, kind.retained))
        }
    }
    guard !inherited.isEmpty else { return }
    func install(_ hwnd: HWND) {
        for kind in inherited {
            var own: DWORD_PTR = 0
            guard !GetWindowSubclass(hwnd, kind.proc, kind.id, &own) else { continue }
            // Each window releases its handler when it's destroyed.
            if kind.retained, kind.ref != 0, let raw = UnsafeRawPointer(bitPattern: UInt(kind.ref)) {
                _ = Unmanaged<AnyObject>.fromOpaque(raw).retain()
            }
            SetWindowSubclass(hwnd, kind.proc, kind.id, kind.ref)
        }
        for child in win32ViewChildren(of: hwnd) { install(child) }
    }
    install(subtree)
}

// --- Tap gesture ---

private let tapGestureSubclassID: UINT_PTR = 60

/// When the innermost tap gesture on `hwnd` was rendered; nil without one.
func win32TapGestureSequence(of hwnd: HWND) -> Int? {
    var ref: DWORD_PTR = 0
    guard GetWindowSubclass(hwnd, tapGestureProc, tapGestureSubclassID, &ref), ref != 0 else { return nil }
    return Unmanaged<TapGestureHandler>.fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(ref))!)
        .takeUnretainedValue().sequence
}

/// `hwnd` is a button drawn here, which takes clicks.
func win32TakesClicks(_ hwnd: HWND) -> Bool {
    flatButtonState(hwnd) != nil || customButtonInfo(hwnd) != nil
}

extension TapGestureView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        guard let hwnd = winRenderView(content, in: context) else { return nil }

        let handler = TapGestureHandler(requiredCount: count,
                                        action: bindActionToCurrentEnvironment(action))
        handler.root = hwnd
        installGestureRecursively(on: hwnd, handler: handler,
                                  proc: tapGestureProc, subclassID: tapGestureSubclassID)
        return hwnd
    }
}

/// Whether a press on `hwnd` is on a button inside the view of a tap
/// gesture whose window is `root`: the button gets the click, not the tap,
/// as in SwiftUI.
private func win32PressIsOnButton(_ hwnd: HWND, inside root: HWND?) -> Bool {
    var node: HWND? = hwnd
    while let current = node, current != root {
        if win32TakesClicks(current) { return true }
        var buffer = [WCHAR](repeating: 0, count: 16)
        GetClassNameW(current, &buffer, Int32(buffer.count))
        if String(decodingCString: buffer, as: UTF16.self).lowercased() == "button" { return true }
        guard root != nil else { return false }
        node = win32ViewParent(of: current)
    }
    return false
}

private class TapGestureHandler {
    /// When it was rendered: a drag rendered later is around it.
    let sequence = win32NextGestureSequence()
    let requiredCount: Int
    let action: () -> Void
    /// The window of the view with the gesture.
    var root: HWND?
    var clickCount: Int = 0
    var lastClickTime: DWORD = 0
    /// True after WM_LBUTTONDOWN on any subclassed HWND.
    /// Prevents stray WM_LBUTTONUP from firing the action.
    var armed: Bool = false

    init(requiredCount: Int, action: @escaping () -> Void) {
        self.requiredCount = requiredCount
        self.action = action
    }
}

private let tapGestureProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    guard dwRefData != 0 else { return DefSubclassProc(hwnd, uMsg, wParam, lParam) }

    let handler = Unmanaged<TapGestureHandler>.fromOpaque(
        UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
    ).takeUnretainedValue()

    switch uMsg {
    case UINT(WM_LBUTTONDOWN), UINT(WM_LBUTTONDBLCLK):
        // WM_LBUTTONDBLCLK is sent instead of WM_LBUTTONDOWN for the second
        // click of a double-click when the window class has CS_DBLCLKS.
        // STATIC controls have this by default.
        handler.armed = !win32PressIsOnButton(hwnd!, inside: handler.root)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    case UINT(WM_LBUTTONUP):
        guard handler.armed else {
            return DefSubclassProc(hwnd, uMsg, wParam, lParam)
        }
        handler.armed = false

        let now = GetTickCount()
        if handler.requiredCount <= 1 {
            handler.action()
        } else {
            let doubleClickTime = GetDoubleClickTime()
            if (now - handler.lastClickTime) <= doubleClickTime {
                handler.clickCount += 1
            } else {
                handler.clickCount = 1
            }
            handler.lastClickTime = now
            if handler.clickCount >= handler.requiredCount {
                handler.action()
                handler.clickCount = 0
            }
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    case UINT(WM_NCDESTROY):
        Unmanaged<TapGestureHandler>.fromOpaque(
            UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
        ).release()
        RemoveWindowSubclass(hwnd, tapGestureProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

// --- Long press gesture ---

private let longPressSubclassID: UINT_PTR = 61
/// Internal for tests: they deliver the timer directly (#251).
let longPressTimerID: UINT_PTR = 9001

extension LongPressGestureView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        guard let hwnd = winRenderView(content, in: context) else { return nil }

        let durationMs = UInt32(minimumDuration * 1000)
        let handler = LongPressGestureHandler(action: bindActionToCurrentEnvironment(action),
                                              durationMs: durationMs, rootHwnd: hwnd)
        installGestureRecursively(on: hwnd, handler: handler,
                                  proc: longPressGestureProc, subclassID: longPressSubclassID)
        return hwnd
    }
}

private class LongPressGestureHandler {
    let action: () -> Void
    let durationMs: UInt32
    let rootHwnd: HWND
    var timerActive: Bool = false

    init(action: @escaping () -> Void, durationMs: UInt32, rootHwnd: HWND) {
        self.action = action
        self.durationMs = durationMs
        self.rootHwnd = rootHwnd
    }

    func startTimer() {
        guard !timerActive else { return }
        // Timer is always on the root HWND so WM_TIMER is delivered consistently
        SetTimer(rootHwnd, longPressTimerID, durationMs, nil)
        timerActive = true
        SetCapture(rootHwnd)
    }

    func cancelTimer() {
        guard timerActive else { return }
        KillTimer(rootHwnd, longPressTimerID)
        timerActive = false
        if GetCapture() == rootHwnd { ReleaseCapture() }
    }
}

private let longPressGestureProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    guard dwRefData != 0 else { return DefSubclassProc(hwnd, uMsg, wParam, lParam) }

    let handler = Unmanaged<LongPressGestureHandler>.fromOpaque(
        UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
    ).takeUnretainedValue()

    switch uMsg {
    case UINT(WM_LBUTTONDOWN):
        handler.startTimer()
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    case UINT(WM_MOUSEMOVE):
        // Cancel if pointer moves outside the root view bounds
        if handler.timerActive {
            var rect = RECT()
            GetClientRect(handler.rootHwnd, &rect)
            // Convert mouse pos to root's client coords
            var pt = POINT(x: LONG(win32_GET_X_LPARAM(lParam)), y: LONG(win32_GET_Y_LPARAM(lParam)))
            if hwnd != handler.rootHwnd {
                ClientToScreen(hwnd, &pt)
                ScreenToClient(handler.rootHwnd, &pt)
            }
            if pt.x < 0 || pt.y < 0 || pt.x >= rect.right || pt.y >= rect.bottom {
                handler.cancelTimer()
            }
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    case UINT(WM_LBUTTONUP):
        handler.cancelTimer()
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    case UINT(WM_CAPTURECHANGED):
        handler.cancelTimer()
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    case UINT(WM_TIMER):
        if UINT_PTR(wParam) == longPressTimerID && hwnd == handler.rootHwnd {
            handler.cancelTimer()
            handler.action()
            return 0
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    case UINT(WM_NCDESTROY):
        if hwnd == handler.rootHwnd { handler.cancelTimer() }
        Unmanaged<LongPressGestureHandler>.fromOpaque(
            UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
        ).release()
        RemoveWindowSubclass(hwnd, longPressGestureProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

// --- Drag gesture ---
// Win32DragGesture.swift: the press, its capture and SwiftUI's rules.

extension DragGestureView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        // The content one step down the path: a drag inside it then has
        // another place than this one, and keeps its press through a
        // rebuild. This drag's own place stays at this path.
        guard let hwnd = withViewPathComponent(.child(0), { winRenderView(content, in: context) }) else { return nil }
        // A disabled drag does nothing.
        guard getCurrentEnvironment().isEnabled else { return hwnd }
        let registration = Win32DragRegistration(
            minimumDistance: minimumDistance,
            handlers: DragHandlers(onChanged: onChanged.map(bindActionToCurrentEnvironment),
                                   onEnded: onEnded.map(bindActionToCurrentEnvironment)),
            place: win32CurrentDragPlace(Self.self))
        win32InstallDrag(registration, on: hwnd)
        return hwnd
    }
}

// MARK: - Canvas Win32 extension

// MARK: - D2D Canvas Context

/// Path element for deferred stroke/fill rendering.
enum CanvasPathElement {
    case moveTo(Float, Float)
    case lineTo(Float, Float)
    case rectangle(Float, Float, Float, Float)
    case ellipse(Float, Float, Float, Float)  // centerX, centerY, radiusX, radiusY
    case arc(Float, Float, Float, Float, Float)  // centerX, centerY, radius, startAngle, endAngle
}

/// Saved graphics state for save/restore.
struct CanvasGraphicsState {
    let colorR, colorG, colorB, colorA: Float
    let lineWidth: Float
    let currentX, currentY: Float
    let lineCap: LineCap
    let lineJoin: LineJoin
    // Transform matrix (row-major 3x2)
    let m11, m12, m21, m22, dx, dy: Float
}

/// D2D-backed drawing context state. Stored as a retained class;
/// DrawingContext.cr holds an OpaquePointer to this instance.
class D2DCanvasContext {
    let renderTarget: D2DRenderTarget
    let brush: D2DBrush

    // Current drawing state
    var colorR: Float = 0
    var colorG: Float = 0
    var colorB: Float = 0
    var colorA: Float = 1
    var lineWidth: Float = 1
    var currentX: Float = 0
    var currentY: Float = 0

    // Line cap/join for stroke style
    var lineCap: LineCap = .butt
    var lineJoin: LineJoin = .miter
    var strokeStyle: D2DStrokeStyle?

    // Current transform
    var m11: Float = 1, m12: Float = 0
    var m21: Float = 0, m22: Float = 1
    var dx: Float = 0, dy: Float = 0

    // Accumulated path for deferred stroke/fill
    var path: [CanvasPathElement] = []

    // State stack for save/restore (full graphics state including transform)
    var stateStack: [CanvasGraphicsState] = []

    /// The target's size in pixels, for a conic gradient's bitmap.
    var pixelWidth = 0
    var pixelHeight = 0
    /// Where a canvas keeps its conic gradients between paints; without
    /// it, each is made for one drawing.
    var conicCache: Win32ConicBrushCache?

    init(renderTarget: D2DRenderTarget, brush: D2DBrush) {
        self.renderTarget = renderTarget
        self.brush = brush
    }

    func applyColor() {
        d2d1_SolidColorBrush_SetColor(brush, colorR, colorG, colorB, colorA)
    }

    /// Create or update the D2D stroke style for current lineCap/lineJoin.
    func ensureStrokeStyle() {
        createStrokeStyle(dash: [], dashPhase: 0)
    }

    /// Create a D2D stroke style with the given dash pattern.
    /// Dash values are in absolute points (SwiftUI convention); they
    /// are normalized by lineWidth for D2D which interprets them as
    /// multiples of stroke width.
    func createStrokeStyle(dash: [CGFloat], dashPhase: CGFloat) {
        if let old = strokeStyle {
            d2d1_StrokeStyle_Release(old)
            strokeStyle = nil
        }
        guard let factory = D2DRenderer.shared.d2dFactory else { return }
        let capInt: Int32 = {
            switch lineCap {
            case .butt: return 0    // D2D1_CAP_STYLE_FLAT
            case .square: return 1  // D2D1_CAP_STYLE_SQUARE
            case .round: return 2   // D2D1_CAP_STYLE_ROUND
            }
        }()
        let joinInt: Int32 = {
            switch lineJoin {
            case .miter: return 0   // D2D1_LINE_JOIN_MITER
            case .bevel: return 1   // D2D1_LINE_JOIN_BEVEL
            case .round: return 2   // D2D1_LINE_JOIN_ROUND
            }
        }()
        var style: D2DStrokeStyle?
        if dash.isEmpty {
            let hr = d2d1_Factory_CreateStrokeStyle(
                factory, capInt, joinInt, nil, 0, 0, &style)
            if hr >= 0 { strokeStyle = style }
        } else {
            let lw = max(lineWidth, 0.001)
            let floatDashes = dash.map { Float($0) / lw }
            let phaseNorm = Float(dashPhase) / lw
            floatDashes.withUnsafeBufferPointer { buf in
                let hr = d2d1_Factory_CreateStrokeStyle(
                    factory, capInt, joinInt,
                    buf.baseAddress, Int32(buf.count), phaseNorm,
                    &style)
                if hr >= 0 { strokeStyle = style }
            }
        }
    }

    deinit {
        if let s = strokeStyle { d2d1_StrokeStyle_Release(s) }
    }
}

/// Holds draw closure + D2D resources for the Canvas HWND.
private class CanvasDrawState: Win32D2DPrintable {
    let drawHandler: (DrawingContext, Int, Int) -> Void
    let sizedDrawHandler: ((DrawingContext, CGSize) -> Void)?
    var renderTarget: D2DRenderTarget?
    var brush: D2DBrush?
    let conicBrushes = Win32ConicBrushCache()
    /// What is behind the canvas (an ancestor's `.background`, or the
    /// window color): a canvas draws on it, as on a transparent view.
    var backgroundCache = InheritedBackgroundCache()

    init(_ handler: @escaping (DrawingContext, Int, Int) -> Void,
         sized: ((DrawingContext, CGSize) -> Void)? = nil) {
        self.drawHandler = handler
        self.sizedDrawHandler = sized
    }

    func ensureTarget(hwnd: HWND, width: UInt32, height: UInt32) {
        if renderTarget == nil && width > 0 && height > 0 {
            renderTarget = D2DRenderer.shared.createRenderTarget(for: hwnd, width: width, height: height)
            if let rt = renderTarget {
                brush = D2DRenderer.shared.createBrush(rt, r: 0, g: 0, b: 0)
            }
        }
    }

    func cleanup() {
        // Its brushes belong to the target.
        conicBrushes.removeAll()
        if let b = brush { D2DRenderer.shared.releaseBrush(b); brush = nil }
        if let rt = renderTarget { D2DRenderer.shared.releaseRenderTarget(rt); renderTarget = nil }
    }

    deinit { cleanup() }
}

/// Property name for CanvasDrawState on the Canvas HWND.
private let canvasStatePropName: UnsafePointer<WCHAR> = {
    "SwiftUICanvasState".withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}()

/// Subclass proc for Canvas — invokes draw closure with D2D-backed DrawingContext.
private let canvasPaintProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    switch uMsg {
    case UINT(WM_PRINTCLIENT):
        if let hwnd, let hdc = HDC(bitPattern: UInt(wParam)), let ptr = GetPropW(hwnd, canvasStatePropName) {
            let state = Unmanaged<CanvasDrawState>.fromOpaque(ptr).takeUnretainedValue()
            win32PrintSwappingTarget(state, hwnd: hwnd, hdc: hdc) {
                _ = SendMessageW(hwnd, UINT(WM_PAINT), 0, 0)
            }
        }
        return 0
    case UINT(WM_PAINT):
        var ps = PAINTSTRUCT()
        _ = BeginPaint(hwnd, &ps)

        var rect = RECT()
        GetClientRect(hwnd, &rect)
        let w = UInt32(rect.right)
        let h = UInt32(rect.bottom)

        let ptr = GetPropW(hwnd, canvasStatePropName)
        if let ptr = ptr, let hwnd = hwnd, w > 0, h > 0 {
            let state = Unmanaged<CanvasDrawState>.fromOpaque(ptr).takeUnretainedValue()
            state.ensureTarget(hwnd: hwnd, width: w, height: h)

            if let rt = state.renderTarget, let brush = state.brush {
                d2d1_RenderTarget_BeginDraw(rt)
                // What is behind the canvas, not the window color.
                let bg = state.backgroundCache.color(for: hwnd)
                d2d1_RenderTarget_Clear(rt, bg.r, bg.g, bg.b, 1.0)

                let d2dCtx = D2DCanvasContext(renderTarget: rt, brush: brush)
                d2dCtx.pixelWidth = Int(w)
                d2dCtx.pixelHeight = Int(h)
                // A print target is gone after the print: keep nothing of it.
                let printing = win32PrintingTargets.contains(UnsafeRawPointer(rt))
                if !printing { d2dCtx.conicCache = state.conicBrushes }
                // Canvas coordinates are logical points: start from a
                // uniform DPI scale. scale()/restore() compose onto and
                // return to this base, since they track the full matrix.
                let dpi = dpiScaleFactor(for: hwnd)
                d2dCtx.m11 = Float(dpi); d2dCtx.m22 = Float(dpi)
                d2d1_RenderTarget_SetTransform(rt, d2dCtx.m11, 0, 0, d2dCtx.m22, 0, 0)
                let ctxPtr = Unmanaged.passRetained(d2dCtx).toOpaque()
                let context = DrawingContext(cr: OpaquePointer(ctxPtr))
                let ptW = Double(w) / dpi, ptH = Double(h) / dpi
                if let sizedHandler = state.sizedDrawHandler {
                    sizedHandler(context, CGSize(width: CGFloat(ptW), height: CGFloat(ptH)))
                } else {
                    state.drawHandler(context, Int(ptW.rounded()), Int(ptH.rounded()))
                }
                d2d1_RenderTarget_SetTransform(rt, 1, 0, 0, 1, 0, 0)
                Unmanaged<D2DCanvasContext>.fromOpaque(ctxPtr).release()
                if !printing { state.conicBrushes.endPaint(target: rt) }

                _ = d2d1_RenderTarget_EndDraw(rt)
            }
        }

        EndPaint(hwnd, &ps)
        return 0

    case UINT(WM_SIZE):
        var rect = RECT()
        GetClientRect(hwnd, &rect)
        let ptr = GetPropW(hwnd, canvasStatePropName)
        if let ptr = ptr {
            let state = Unmanaged<CanvasDrawState>.fromOpaque(ptr).takeUnretainedValue()
            if let rt = state.renderTarget {
                D2DRenderer.shared.resize(rt, width: UInt32(rect.right), height: UInt32(rect.bottom))
            }
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    case UINT(WM_ERASEBKGND):
        return 1  // D2D handles background clearing

    case UINT(WM_NCDESTROY):
        let ptr = GetPropW(hwnd, canvasStatePropName)
        if let ptr = ptr {
            Unmanaged<CanvasDrawState>.fromOpaque(ptr).release()
            RemovePropW(hwnd, canvasStatePropName)
        }
        RemoveWindowSubclass(hwnd, canvasPaintProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

// MARK: - Shape Win32 extensions

/// State for a shape's D2D surface — stores the draw closure.
private class ShapeDrawState: Win32D2DPrintable {
    let draw: (D2DRenderTarget, D2DBrush, Float, Float) -> Void
    var renderTarget: D2DRenderTarget?
    var brush: D2DBrush?
    /// What is behind the shape: around it, it shows that, not a box.
    var backgroundCache = InheritedBackgroundCache()
    /// The rectangles it covers at its last size: a layout places a window
    /// many times, and its drawing never changes.
    var coverage: (width: Int32, height: Int32, rects: [RECT])?

    init(_ draw: @escaping (D2DRenderTarget, D2DBrush, Float, Float) -> Void) {
        self.draw = draw
    }

    func ensureTarget(hwnd: HWND, width: UInt32, height: UInt32) {
        if renderTarget == nil && width > 0 && height > 0 {
            renderTarget = D2DRenderer.shared.createRenderTarget(for: hwnd, width: width, height: height)
            if let rt = renderTarget {
                brush = D2DRenderer.shared.createBrush(rt, r: 0, g: 0, b: 0)
            }
        }
    }

    func cleanup() {
        if let b = brush { D2DRenderer.shared.releaseBrush(b); brush = nil }
        if let rt = renderTarget { D2DRenderer.shared.releaseRenderTarget(rt); renderTarget = nil }
    }

    deinit { cleanup() }
}

private let shapeStatePropName: UnsafePointer<WCHAR> = {
    "SwiftUIShapeState".withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}()

/// The pixels a shape surface draws on, as a region, for a `w` x `h`
/// window: its outline and nothing else, for an overlay through which the
/// view under it shows. Nil if `hwnd` isn't a shape surface.
func win32ShapeCoverageRegion(_ hwnd: HWND, width w: Int32, height h: Int32) -> HRGN? {
    guard w > 0, h > 0, let ptr = GetPropW(hwnd, shapeStatePropName) else { return nil }
    let state = Unmanaged<ShapeDrawState>.fromOpaque(ptr).takeUnretainedValue()
    if let known = state.coverage, known.width == w, known.height == h {
        return win32Region(of: known.rects, width: w, height: h)
    }
    return win32DrawShape(state, width: w, height: h) { _, pixels in
        var rects: [RECT] = []
        for y in 0..<Int(h) {
            var x = 0
            while x < Int(w) {
                guard pixels[y * Int(w) + x] >> 24 != 0 else { x += 1; continue }
                let start = x
                while x < Int(w), pixels[y * Int(w) + x] >> 24 != 0 { x += 1 }
                rects.append(RECT(left: Int32(start), top: Int32(y), right: Int32(x), bottom: Int32(y + 1)))
            }
        }
        state.coverage = (w, h, rects)
        return win32Region(of: rects, width: w, height: h)
    } ?? nil
}

/// Draws `state` into a w × h bitmap that starts transparent, and hands
/// its memory DC (with the bitmap selected) and its premultiplied BGRA
/// pixels, top-down, to `use`.
private func win32DrawShape<T>(_ state: ShapeDrawState, width w: Int32, height h: Int32,
                               _ use: (HDC, UnsafeMutablePointer<UInt32>) -> T) -> T? {
    guard w > 0, h > 0, let factory = D2DRenderer.shared.d2dFactory else { return nil }
    var info = BITMAPINFO()
    info.bmiHeader.biSize = DWORD(MemoryLayout<BITMAPINFOHEADER>.size)
    info.bmiHeader.biWidth = w
    info.bmiHeader.biHeight = -h  // top-down
    info.bmiHeader.biPlanes = 1
    info.bmiHeader.biBitCount = 32
    info.bmiHeader.biCompression = DWORD(BI_RGB)
    guard let dc = CreateCompatibleDC(nil) else { return nil }
    defer { DeleteDC(dc) }
    var raw: UnsafeMutableRawPointer?
    guard let dib = CreateDIBSection(dc, &info, UINT(DIB_RGB_COLORS), &raw, nil, 0), let raw else { return nil }
    defer { DeleteObject(dib) }
    let old = SelectObject(dc, dib)
    defer { SelectObject(dc, old) }
    var target: D2DRenderTarget?
    guard d2d1_Factory_CreateDCRenderTarget(factory, &target) >= 0, let target else { return nil }
    defer { d2d1_DCRenderTarget_Release(target) }
    guard d2d1_DCRenderTarget_BindDC(target, dc, w, h) >= 0,
          let brush = D2DRenderer.shared.createBrush(target, r: 0, g: 0, b: 0) else { return nil }
    defer { D2DRenderer.shared.releaseBrush(brush) }
    d2d1_RenderTarget_BeginDraw(target)
    d2d1_RenderTarget_Clear(target, 0, 0, 0, 0)
    state.draw(target, brush, Float(w), Float(h))
    guard d2d1_RenderTarget_EndDraw(target) >= 0 else { return nil }
    GdiFlush()
    return use(dc, raw.assumingMemoryBound(to: UInt32.self))
}

// MARK: - Translucent gradients

/// A gradient with a translucent stop lets the view beneath it show
/// through (the checkerboard under an alpha track), not the background
/// around it: drawn over a view, its window becomes a per-pixel
/// see-through one (`UpdateLayeredWindow`) that Windows blends with what
/// is beneath. Needs layered child windows; without them, or over no
/// view, it's drawn over the background around it, as before.
func win32SeeThroughIfTranslucent(_ hwnd: HWND?, stops: [Gradient.Stop]) -> HWND? {
    guard let hwnd, stops.contains(where: { $0.color.alpha < 1 }) else { return hwnd }
    SetWindowSubclass(hwnd, seeThroughShapeProc, 67, 0)
    return hwnd
}

/// Windows made see-through so far: the pixels pushed last, for tests.
nonisolated(unsafe) var win32SeeThroughShapes: [HWND: (width: Int32, height: Int32)] = [:]

private let seeThroughShapeProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, _) in
    guard let hwnd else { return DefSubclassProc(hwnd, uMsg, wParam, lParam) }
    switch uMsg {
    case UINT(WM_PAINT):
        // Decided on the first paint, once it's placed among its siblings.
        if win32SeeThroughShapes[hwnd] == nil, win32LayeredChildrenSupported, win32HasViewBeneath(hwnd) {
            let ex = win32_GetWindowLongPtrW(hwnd, GWL_EXSTYLE)
            win32_SetWindowLongPtrW(hwnd, GWL_EXSTYLE, ex | LONG_PTR(WS_EX_LAYERED))
            if win32PushSeeThroughShape(hwnd) {
                ValidateRect(hwnd, nil)
                return 0
            }
            win32_SetWindowLongPtrW(hwnd, GWL_EXSTYLE, ex)
            win32SeeThroughShapes[hwnd] = nil
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    case UINT(WM_SIZE):
        let result = DefSubclassProc(hwnd, uMsg, wParam, lParam)
        if win32SeeThroughShapes[hwnd] != nil { _ = win32PushSeeThroughShape(hwnd) }
        return result
    case UINT(WM_NCDESTROY):
        win32SeeThroughShapes[hwnd] = nil
        RemoveWindowSubclass(hwnd, seeThroughShapeProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

/// Draws the shape on `hwnd` with its alpha and shows it with
/// UpdateLayeredWindow. Returns whether Windows took it.
private func win32PushSeeThroughShape(_ hwnd: HWND) -> Bool {
    guard let ptr = GetPropW(hwnd, shapeStatePropName) else { return false }
    let state = Unmanaged<ShapeDrawState>.fromOpaque(ptr).takeUnretainedValue()
    var rect = RECT()
    GetClientRect(hwnd, &rect)
    let w = rect.right, h = rect.bottom
    // Nothing to show yet: it is pushed again when it gets a size.
    guard w > 0, h > 0 else {
        win32SeeThroughShapes[hwnd] = (0, 0)
        return true
    }
    let pushed = win32DrawShape(state, width: w, height: h) { dc, _ -> Bool in
        var size = SIZE(cx: w, cy: h)
        var source = POINT(x: 0, y: 0)
        var blend = BLENDFUNCTION(BlendOp: BYTE(AC_SRC_OVER), BlendFlags: 0,
                                  SourceConstantAlpha: 255, AlphaFormat: BYTE(AC_SRC_ALPHA))
        return UpdateLayeredWindow(hwnd, nil, nil, &size, dc, &source, 0, &blend, DWORD(ULW_ALPHA))
    } ?? false
    if pushed { win32SeeThroughShapes[hwnd] = (w, h) }
    return pushed
}

/// One region of all `rects` (inside w × h), made in one call instead of
/// one CombineRgn for each.
func win32Region(of rects: [RECT], width w: Int32, height h: Int32) -> HRGN? {
    if rects.isEmpty { return CreateRectRgn(0, 0, 0, 0) }
    let headerSize = MemoryLayout<RGNDATAHEADER>.size
    let bytes = headerSize + rects.count * MemoryLayout<RECT>.size
    let buffer = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: MemoryLayout<RECT>.alignment)
    defer { buffer.deallocate() }
    var header = RGNDATAHEADER()
    header.dwSize = DWORD(headerSize)
    header.iType = DWORD(RDH_RECTANGLES)
    header.nCount = DWORD(rects.count)
    header.nRgnSize = DWORD(rects.count * MemoryLayout<RECT>.size)
    header.rcBound = RECT(left: 0, top: 0, right: w, bottom: h)
    buffer.storeBytes(of: header, as: RGNDATAHEADER.self)
    rects.withUnsafeBytes { (buffer + headerSize).copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
    return ExtCreateRegion(nil, DWORD(bytes), buffer.assumingMemoryBound(to: RGNDATA.self))
}

private let shapePaintProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    switch uMsg {
    case UINT(WM_PRINTCLIENT):
        if let hwnd, let hdc = HDC(bitPattern: UInt(wParam)), let ptr = GetPropW(hwnd, shapeStatePropName) {
            let state = Unmanaged<ShapeDrawState>.fromOpaque(ptr).takeUnretainedValue()
            win32PrintSwappingTarget(state, hwnd: hwnd, hdc: hdc) {
                _ = SendMessageW(hwnd, UINT(WM_PAINT), 0, 0)
            }
        }
        return 0
    case UINT(WM_PAINT):
        var ps = PAINTSTRUCT()
        _ = BeginPaint(hwnd, &ps)

        var rect = RECT()
        GetClientRect(hwnd, &rect)
        let w = UInt32(rect.right)
        let h = UInt32(rect.bottom)

        let ptr = GetPropW(hwnd, shapeStatePropName)
        if let ptr = ptr, let hwnd = hwnd, w > 0, h > 0 {
            let state = Unmanaged<ShapeDrawState>.fromOpaque(ptr).takeUnretainedValue()
            state.ensureTarget(hwnd: hwnd, width: w, height: h)

            if let rt = state.renderTarget, let brush = state.brush {
                d2d1_RenderTarget_BeginDraw(rt)
                // What is behind the shape, not the window color.
                let bg = state.backgroundCache.color(for: hwnd)
                d2d1_RenderTarget_Clear(rt, bg.r, bg.g, bg.b, 1.0)

                state.draw(rt, brush, Float(w), Float(h))

                // Handle D2D device/target loss (e.g. after a window resize that
                // doesn't resize this surface): EndDraw reports it, so drop the
                // target and repaint — ensureTarget then rebuilds it. Without
                // this the fill goes blank until the view is rebuilt. Matches
                // D2DSurface's recovery.
                let hr = d2d1_RenderTarget_EndDraw(rt)
                if hr < 0 {
                    state.cleanup()
                    InvalidateRect(hwnd, nil, false)
                }
            }
        }

        EndPaint(hwnd, &ps)
        return 0

    case UINT(WM_SIZE):
        var rect = RECT()
        GetClientRect(hwnd, &rect)
        let ptr = GetPropW(hwnd, shapeStatePropName)
        if let ptr = ptr {
            let state = Unmanaged<ShapeDrawState>.fromOpaque(ptr).takeUnretainedValue()
            if let rt = state.renderTarget {
                D2DRenderer.shared.resize(rt, width: UInt32(rect.right), height: UInt32(rect.bottom))
            }
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    case UINT(WM_ERASEBKGND):
        return 1

    case UINT(WM_NCDESTROY):
        let ptr = GetPropW(hwnd, shapeStatePropName)
        if let ptr = ptr {
            Unmanaged<ShapeDrawState>.fromOpaque(ptr).release()
            RemovePropW(hwnd, shapeStatePropName)
        }
        RemoveWindowSubclass(hwnd, shapePaintProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

/// Create a D2D surface HWND for rendering a shape.
private func createShapeSurface(
    draw: @escaping (D2DRenderTarget, D2DBrush, Float, Float) -> Void,
    context: RenderContext
) -> HWND? {
    registerD2DSurfaceClassIfNeeded(hInstance: context.hInstance)

    // Default size — shapes expand to fill, so .frame() or parent layout provides actual size
    let hwnd = CreateWindowExW(
        0, d2dSurfaceClassName, nil,
        DWORD(WS_CHILD | WS_VISIBLE),
        0, 0, 100, 100,
        context.parent, nil, context.hInstance, nil
    )

    guard let hwnd = hwnd else { return nil }

    let state = ShapeDrawState(draw)
    let statePtr = Unmanaged.passRetained(state).toOpaque()
    SetPropW(hwnd, shapeStatePropName, HANDLE(statePtr))
    SetWindowSubclass(hwnd, shapePaintProc, 46, 0)

    // Shapes expand to fill available space (like SwiftUI)
    markExpandWidth(hwnd)
    markExpandHeight(hwnd)

    return hwnd
}

/// Fill a Path on a D2D render target using the drawing context infrastructure.
private func d2dFillPath(_ path: Path, rt: D2DRenderTarget, brush: D2DBrush,
                         r: Float, g: Float, b: Float, a: Float) {
    d2d1_SolidColorBrush_SetColor(brush, r, g, b, a)
    guard D2DRenderer.shared.d2dFactory != nil else { return }

    // Use DrawingContext's buildPathGeometry by creating a temporary context
    let d2dCtx = D2DCanvasContext(renderTarget: rt, brush: brush)
    let ctxPtr = Unmanaged.passRetained(d2dCtx).toOpaque()
    let context = DrawingContext(cr: OpaquePointer(ctxPtr))
    context.fill(path, with: .color(Color(red: Double(r), green: Double(g),
                                          blue: Double(b), opacity: Double(a))))
    Unmanaged<D2DCanvasContext>.fromOpaque(ctxPtr).release()
}

/// Stroke a Path on a D2D render target using the drawing context infrastructure.
private func d2dStrokePath(_ path: Path, rt: D2DRenderTarget, brush: D2DBrush,
                           r: Float, g: Float, b: Float, a: Float,
                           style: StrokeStyle) {
    d2d1_SolidColorBrush_SetColor(brush, r, g, b, a)
    let d2dCtx = D2DCanvasContext(renderTarget: rt, brush: brush)
    let ctxPtr = Unmanaged.passRetained(d2dCtx).toOpaque()
    let context = DrawingContext(cr: OpaquePointer(ctxPtr))
    context.stroke(path, with: .color(Color(red: Double(r), green: Double(g),
                                            blue: Double(b), opacity: Double(a))),
                   style: style)
    Unmanaged<D2DCanvasContext>.fromOpaque(ctxPtr).release()
}

// Bare shapes — filled with the foreground color (default black)

/// A shape with no fill: the nearest `.foregroundColor` above it, else
/// black, looked up when it paints (win32BareShapeColor).
private func createBareShape(_ makePath: @escaping (CGRect) -> Path, context: RenderContext) -> HWND? {
    final class WindowBox { var hwnd: HWND? }
    let box = WindowBox()
    let hwnd = createShapeSurface(draw: { rt, brush, w, h in
        let path = makePath(CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h)))
        let c = box.hwnd.map(win32BareShapeColor) ?? (r: 0, g: 0, b: 0, a: 1, dimmed: false)
        d2dFillPath(path, rt: rt, brush: brush, r: c.r, g: c.g, b: c.b, a: c.a)
    }, context: context)
    if let hwnd {
        box.hwnd = hwnd
        SetPropW(hwnd, bareShapePropName, HANDLE(bitPattern: 1))
        win32MarkHitsByShape(hwnd)
    }
    return hwnd
}

private let bareShapePropName: UnsafePointer<WCHAR> = {
    "SwiftUIBareShape".withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}()

/// The color a bare shape is filled with now (r, g, b, alpha), nil if
/// `hwnd` isn't a bare shape. For tests.
func win32BareShapeFill(_ hwnd: HWND) -> (Float, Float, Float, Float)? {
    guard GetPropW(hwnd, bareShapePropName) != nil else { return nil }
    let c = win32BareShapeColor(hwnd)
    return (c.r, c.g, c.b, c.a)
}

/// The alpha a bare shape is filled with in a borderless label with no
/// color, nil if `hwnd` isn't a bare shape in one. For tests.
func win32DimmedShapeAlpha(_ hwnd: HWND) -> Float? {
    guard GetPropW(hwnd, bareShapePropName) != nil else { return nil }
    let c = win32BareShapeColor(hwnd)
    return c.dimmed ? c.a : nil
}

extension Circle: WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        createBareShape({ Circle().path(in: $0) }, context: context)
    }
}

extension SwiftOpenUI.Rectangle: WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        createBareShape({ SwiftOpenUI.Rectangle().path(in: $0) }, context: context)
    }
}

extension RoundedRectangle: WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        // Corner radius is in logical points; the D2D surface draws in pixels.
        let cr = pxExact(Double(cornerRadius), for: context.parent)
        return createBareShape({ RoundedRectangle(cornerRadius: cr).path(in: $0) }, context: context)
    }
}

extension Capsule: WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        let s = style
        return createBareShape({ Capsule(style: s).path(in: $0) }, context: context)
    }
}

extension Ellipse: WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        createBareShape({ Ellipse().path(in: $0) }, context: context)
    }
}

// Shape modifiers

extension FilledShape: WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        let r = Float(color.red), g = Float(color.green)
        let b = Float(color.blue), a = Float(color.alpha)
        let shape = self.shape
        let scale = dpiScaleFactor(for: context.parent)
        let hwnd = createShapeSurface(draw: { rt, brush, w, h in
            let path = win32ShapePathInPixels(shape, width: w, height: h, scale: scale)
            d2dFillPath(path, rt: rt, brush: brush, r: r, g: g, b: b, a: a)
        }, context: context)
        win32MarkHitsByShape(hwnd)
        return hwnd
    }
}

extension StrokedShape: WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        let r = Float(color.red), g = Float(color.green)
        let b = Float(color.blue), a = Float(color.alpha)
        let shape = self.shape
        // Line width and dash lengths are logical points; the surface draws
        // in pixels.
        let scale = CGFloat(dpiScaleFactor(for: context.parent))
        var strokeStyle = self.style
        strokeStyle.lineWidth *= scale
        strokeStyle.dash = strokeStyle.dash.map { $0 * scale }
        strokeStyle.dashPhase *= scale
        let pathScale = Double(scale)
        let hwnd = createShapeSurface(draw: { rt, brush, w, h in
            let path = win32ShapePathInPixels(shape, width: w, height: h, scale: pathScale)
            d2dStrokePath(path, rt: rt, brush: brush, r: r, g: g, b: b, a: a,
                          style: strokeStyle)
        }, context: context)
        // Not inside the outline.
        win32MarkHitsByShape(hwnd)
        return hwnd
    }
}

extension Canvas: WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        registerD2DSurfaceClassIfNeeded(hInstance: context.hInstance)

        // Canvas size is in logical points.
        let w = px(Double(width > 0 ? width : 200), for: context.parent)
        let h = px(Double(height > 0 ? height : 200), for: context.parent)

        let hwnd = CreateWindowExW(
            0, d2dSurfaceClassName, nil,
            DWORD(WS_CHILD | WS_VISIBLE),
            0, 0, w, h,
            context.parent, nil, context.hInstance, nil
        )

        guard let hwnd = hwnd else { return nil }

        let state = CanvasDrawState(drawHandler, sized: sizedDrawHandler)
        let statePtr = Unmanaged.passRetained(state).toOpaque()
        SetPropW(hwnd, canvasStatePropName, HANDLE(statePtr))
        SetWindowSubclass(hwnd, canvasPaintProc, 45, 0)

        // Layout-sized Canvas should expand to fill available space,
        // matching SwiftUI where Canvas has no intrinsic size.
        if usesLayoutSize {
            markExpandWidth(hwnd)
            markExpandHeight(hwnd)
        }

        return hwnd
    }
}

/// Win32 D2D-backed DrawingContext extensions.
/// The `cr` field stores a retained pointer to a D2DCanvasContext.
/// Path operations accumulate elements; stroke()/fill() execute them.
extension DrawingContext {
    /// Get the underlying D2DCanvasContext.
    private var ctx: D2DCanvasContext {
        Unmanaged<D2DCanvasContext>.fromOpaque(UnsafeMutableRawPointer(cr)).takeUnretainedValue()
    }

    // MARK: - Color

    public func setColor(r: Double, g: Double, b: Double) {
        ctx.colorR = Float(r)
        ctx.colorG = Float(g)
        ctx.colorB = Float(b)
        ctx.colorA = 1.0
    }

    public func setColor(r: Double, g: Double, b: Double, a: Double) {
        ctx.colorR = Float(r)
        ctx.colorG = Float(g)
        ctx.colorB = Float(b)
        ctx.colorA = Float(a)
    }

    // MARK: - Line style

    public func setLineWidth(_ width: Double) {
        ctx.lineWidth = Float(width)
    }

    public func setLineCap(_ cap: LineCap) {
        let c = ctx
        c.lineCap = cap
        c.ensureStrokeStyle()
    }

    public func setLineJoin(_ join: LineJoin) {
        let c = ctx
        c.lineJoin = join
        c.ensureStrokeStyle()
    }

    // MARK: - Path operations (deferred — drawn on stroke/fill)

    public func moveTo(x: Double, y: Double) {
        ctx.currentX = Float(x)
        ctx.currentY = Float(y)
        ctx.path.append(.moveTo(Float(x), Float(y)))
    }

    public func lineTo(x: Double, y: Double) {
        ctx.path.append(.lineTo(Float(x), Float(y)))
        ctx.currentX = Float(x)
        ctx.currentY = Float(y)
    }

    public func rectangle(x: Double, y: Double, width: Double, height: Double) {
        ctx.path.append(.rectangle(Float(x), Float(y), Float(width), Float(height)))
    }

    public func arc(centerX: Double, centerY: Double, radius: Double,
                    startAngle: Double = 0, endAngle: Double = .pi * 2) {
        let span = abs(endAngle - startAngle)
        if span >= .pi * 2 - 0.01 {
            // Full circle — use ellipse primitive
            ctx.path.append(.ellipse(Float(centerX), Float(centerY), Float(radius), Float(radius)))
        } else {
            // Partial arc — stored for line-segment approximation
            ctx.path.append(.arc(Float(centerX), Float(centerY), Float(radius),
                                 Float(startAngle), Float(endAngle)))
        }
    }

    // MARK: - Drawing (execute accumulated path)

    public func stroke() {
        let c = ctx
        c.applyColor()
        let ss = c.strokeStyle
        var lastX: Float = c.currentX
        var lastY: Float = c.currentY

        for element in c.path {
            switch element {
            case .moveTo(let x, let y):
                lastX = x
                lastY = y

            case .lineTo(let x, let y):
                if let ss = ss {
                    d2d1_RenderTarget_DrawLineStyled(c.renderTarget, c.brush,
                                                      lastX, lastY, x, y, c.lineWidth, ss)
                } else {
                    d2d1_RenderTarget_DrawLine(c.renderTarget, c.brush,
                                                lastX, lastY, x, y, c.lineWidth)
                }
                lastX = x
                lastY = y

            case .rectangle(let x, let y, let w, let h):
                if let ss = ss {
                    d2d1_RenderTarget_DrawRectangleStyled(c.renderTarget, c.brush,
                                                           x, y, w, h, c.lineWidth, ss)
                } else {
                    d2d1_RenderTarget_DrawRectangle(c.renderTarget, c.brush,
                                                     x, y, w, h, c.lineWidth)
                }

            case .ellipse(let cx, let cy, let rx, let ry):
                if let ss = ss {
                    d2d1_RenderTarget_DrawEllipseStyled(c.renderTarget, c.brush,
                                                         cx, cy, rx, ry, c.lineWidth, ss)
                } else {
                    d2d1_RenderTarget_DrawEllipse(c.renderTarget, c.brush,
                                                   cx, cy, rx, ry, c.lineWidth)
                }

            case .arc(let cx, let cy, let r, let start, let end):
                // Approximate arc with line segments
                let segments = max(8, Int(abs(end - start) / (Float.pi / 16)))
                let step = (end - start) / Float(segments)
                var prevX = cx + r * cos(start)
                var prevY = cy + r * sin(start)
                for i in 1...segments {
                    let angle = start + step * Float(i)
                    let nx = cx + r * cos(angle)
                    let ny = cy + r * sin(angle)
                    if let ss = ss {
                        d2d1_RenderTarget_DrawLineStyled(c.renderTarget, c.brush,
                                                          prevX, prevY, nx, ny, c.lineWidth, ss)
                    } else {
                        d2d1_RenderTarget_DrawLine(c.renderTarget, c.brush,
                                                    prevX, prevY, nx, ny, c.lineWidth)
                    }
                    prevX = nx
                    prevY = ny
                }
                lastX = prevX
                lastY = prevY
            }
        }
        c.path.removeAll()
    }

    public func fill() {
        let c = ctx
        c.applyColor()

        // Check if path has only simple shapes (fast path)
        let hasComplexElements = c.path.contains { element in
            switch element {
            case .moveTo, .lineTo, .arc: return true
            case .rectangle, .ellipse: return false
            }
        }

        if !hasComplexElements {
            // Fast path: simple shapes only
            for element in c.path {
                switch element {
                case .rectangle(let x, let y, let w, let h):
                    d2d1_RenderTarget_FillRectangle(c.renderTarget, c.brush, x, y, w, h)
                case .ellipse(let cx, let cy, let rx, let ry):
                    d2d1_RenderTarget_FillEllipse(c.renderTarget, c.brush, cx, cy, rx, ry)
                default: break
                }
            }
        } else {
            // Build ID2D1PathGeometry for arbitrary path fill
            fillWithPathGeometry(c)
        }
        c.path.removeAll()
    }

    /// Build an ID2D1PathGeometry from accumulated path elements and fill it.
    private func fillWithPathGeometry(_ c: D2DCanvasContext) {
        guard let factory = D2DRenderer.shared.d2dFactory else { return }
        var geometry: D2DPathGeometry?
        guard d2d1_Factory_CreatePathGeometry(factory, &geometry) >= 0,
              let geometry = geometry else { return }
        defer { d2d1_PathGeometry_Release(geometry) }

        var sink: D2DGeometrySink?
        guard d2d1_PathGeometry_Open(geometry, &sink) >= 0,
              let sink = sink else { return }

        var figureOpen = false
        for element in c.path {
            switch element {
            case .moveTo(let x, let y):
                if figureOpen { d2d1_GeometrySink_EndFigure(sink, 1) }
                d2d1_GeometrySink_BeginFigure(sink, x, y, 1) // filled
                figureOpen = true
            case .lineTo(let x, let y):
                if !figureOpen {
                    d2d1_GeometrySink_BeginFigure(sink, x, y, 1)
                    figureOpen = true
                } else {
                    d2d1_GeometrySink_AddLine(sink, x, y)
                }
            case .rectangle(let x, let y, let w, let h):
                if figureOpen { d2d1_GeometrySink_EndFigure(sink, 1) }
                d2d1_GeometrySink_BeginFigure(sink, x, y, 1)
                d2d1_GeometrySink_AddLine(sink, x + w, y)
                d2d1_GeometrySink_AddLine(sink, x + w, y + h)
                d2d1_GeometrySink_AddLine(sink, x, y + h)
                d2d1_GeometrySink_EndFigure(sink, 1) // closed
                figureOpen = false
            case .ellipse(let cx, let cy, let rx, let ry):
                // Ellipse as two arcs
                if figureOpen { d2d1_GeometrySink_EndFigure(sink, 1) }
                d2d1_GeometrySink_BeginFigure(sink, cx - rx, cy, 1)
                d2d1_GeometrySink_AddArc(sink, cx + rx, cy, rx, ry, 0, 0, 1) // top half
                d2d1_GeometrySink_AddArc(sink, cx - rx, cy, rx, ry, 0, 0, 1) // bottom half
                d2d1_GeometrySink_EndFigure(sink, 1)
                figureOpen = false
            case .arc(let cx, let cy, let r, let start, let end):
                // Approximate arc with line segments for geometry sink
                let segments = max(8, Int(abs(end - start) / (Float.pi / 16)))
                let step = (end - start) / Float(segments)
                let startX = cx + r * cos(start)
                let startY = cy + r * sin(start)
                if !figureOpen {
                    d2d1_GeometrySink_BeginFigure(sink, startX, startY, 1)
                    figureOpen = true
                } else {
                    d2d1_GeometrySink_AddLine(sink, startX, startY)
                }
                for i in 1...segments {
                    let angle = start + step * Float(i)
                    d2d1_GeometrySink_AddLine(sink, cx + r * cos(angle), cy + r * sin(angle))
                }
            }
        }
        if figureOpen { d2d1_GeometrySink_EndFigure(sink, 1) }

        _ = d2d1_GeometrySink_Close(sink)
        d2d1_GeometrySink_Release(sink)

        d2d1_RenderTarget_FillGeometry(c.renderTarget, geometry, c.brush)
    }

    public func paint() {
        let c = ctx
        c.applyColor()
        // Fill the entire render target
        d2d1_RenderTarget_FillRectangle(c.renderTarget, c.brush, 0, 0, 10000, 10000)
    }

    // MARK: - State

    public func save() {
        let c = ctx
        c.stateStack.append(CanvasGraphicsState(
            colorR: c.colorR, colorG: c.colorG, colorB: c.colorB, colorA: c.colorA,
            lineWidth: c.lineWidth, currentX: c.currentX, currentY: c.currentY,
            lineCap: c.lineCap, lineJoin: c.lineJoin,
            m11: c.m11, m12: c.m12, m21: c.m21, m22: c.m22, dx: c.dx, dy: c.dy
        ))
    }

    public func restore() {
        let c = ctx
        guard let state = c.stateStack.popLast() else { return }
        c.colorR = state.colorR
        c.colorG = state.colorG
        c.colorB = state.colorB
        c.colorA = state.colorA
        c.lineWidth = state.lineWidth
        c.currentX = state.currentX
        c.currentY = state.currentY
        // Restore line cap/join
        if c.lineCap != state.lineCap || c.lineJoin != state.lineJoin {
            c.lineCap = state.lineCap
            c.lineJoin = state.lineJoin
            c.ensureStrokeStyle()
        }
        // Restore transform
        c.m11 = state.m11; c.m12 = state.m12
        c.m21 = state.m21; c.m22 = state.m22
        c.dx = state.dx; c.dy = state.dy
        d2d1_RenderTarget_SetTransform(c.renderTarget,
            c.m11, c.m12, c.m21, c.m22, c.dx, c.dy)
    }

    public func scale(x: Double, y: Double) {
        let c = ctx
        // Compose with current transform: new = current * scale
        c.m11 *= Float(x); c.m12 *= Float(y)
        c.m21 *= Float(x); c.m22 *= Float(y)
        d2d1_RenderTarget_SetTransform(c.renderTarget,
            c.m11, c.m12, c.m21, c.m22, c.dx, c.dy)
    }

    // MARK: - Path-based drawing (SwiftUI-compatible)

    /// Stroke a Path with the given shading and style.
    public func stroke(_ path: Path, with shading: Shading, style: StrokeStyle = StrokeStyle()) {
        let c = ctx
        guard let factory = D2DRenderer.shared.d2dFactory else { return }
        guard let geometry = buildPathGeometry(path, factory: factory, filled: false) else { return }
        defer { d2d1_PathGeometry_Release(geometry) }

        // Create stroke style with dash support.
        // D2D dash lengths are multiples of strokeWidth, but SwiftUI
        // specifies them in absolute points — normalize by dividing.
        let capInt: Int32 = { switch style.lineCap { case .butt: return 0; case .square: return 1; case .round: return 2 } }()
        let joinInt: Int32 = { switch style.lineJoin { case .miter: return 0; case .bevel: return 1; case .round: return 2 } }()
        var strokeStyle: D2DStrokeStyle?
        let lw = max(Float(style.lineWidth), 0.001) // avoid division by zero
        let floatDashes = style.dash.map { Float($0) / lw }
        let dashPhaseNorm = Float(style.dashPhase) / lw
        let createStyle: () -> Int32 = {
            if floatDashes.isEmpty {
                return d2d1_Factory_CreateStrokeStyle(
                    factory, capInt, joinInt, nil, 0, 0, &strokeStyle)
            } else {
                return floatDashes.withUnsafeBufferPointer { buf in
                    d2d1_Factory_CreateStrokeStyle(
                        factory, capInt, joinInt,
                        buf.baseAddress, Int32(buf.count), dashPhaseNorm,
                        &strokeStyle)
                }
            }
        }
        let styled = createStyle() >= 0 ? strokeStyle : nil
        defer { if let styled { d2d1_StrokeStyle_Release(styled) } }
        c.withBrush(for: shading) { brush in
            if let styled {
                d2d1_RenderTarget_DrawGeometryStyled(c.renderTarget, geometry, brush,
                                                      Float(style.lineWidth), styled)
            } else {
                d2d1_RenderTarget_DrawGeometry(c.renderTarget, geometry, brush,
                                                Float(style.lineWidth))
            }
        }
    }

    /// Stroke a Path with the given shading and line width.
    public func stroke(_ path: Path, with shading: Shading, lineWidth: Double) {
        stroke(path, with: shading, style: StrokeStyle(lineWidth: lineWidth))
    }

    /// Fill a Path with the given shading.
    public func fill(_ path: Path, with shading: Shading) {
        let c = ctx
        guard let factory = D2DRenderer.shared.d2dFactory else { return }
        guard let geometry = buildPathGeometry(path, factory: factory, filled: true) else { return }
        defer { d2d1_PathGeometry_Release(geometry) }

        c.withBrush(for: shading) { d2d1_RenderTarget_FillGeometry(c.renderTarget, geometry, $0) }
    }

    /// Build an ID2D1PathGeometry from a Path.
    private func buildPathGeometry(_ path: Path, factory: D2DFactory, filled: Bool) -> D2DPathGeometry? {
        var geometry: D2DPathGeometry?
        guard d2d1_Factory_CreatePathGeometry(factory, &geometry) >= 0,
              let geometry = geometry else { return nil }

        var sink: D2DGeometrySink?
        guard d2d1_PathGeometry_Open(geometry, &sink) >= 0,
              let sink = sink else {
            d2d1_PathGeometry_Release(geometry)
            return nil
        }

        // The nonzero rule, as SwiftUI fills a path by default: subpaths
        // drawn the same way round overlap filled, one the other way round
        // is a hole (#696). Direct2D's default is even-odd.
        d2d1_GeometrySink_SetFillMode(sink, 1)

        var figureOpen = false
        // Where the last subpath started: after a close, a line or curve
        // starts there, as in SwiftUI (#692).
        var figureStart: CGPoint?
        let fillMode: Int32 = filled ? 1 : 0
        /// Begin a figure for a line or curve to `pt` if none is open: at
        /// the last subpath's start, then true; else at `pt`, then false.
        func ensureOpen(_ pt: CGPoint) -> Bool {
            if figureOpen { return true }
            if let start = figureStart {
                d2d1_GeometrySink_BeginFigure(sink, Float(start.x), Float(start.y), fillMode)
                figureOpen = true
                return true
            }
            d2d1_GeometrySink_BeginFigure(sink, Float(pt.x), Float(pt.y), fillMode)
            figureOpen = true
            figureStart = pt
            return false
        }

        for element in path.elements {
            switch element {
            case .moveTo(let pt):
                if figureOpen { d2d1_GeometrySink_EndFigure(sink, 0) }
                d2d1_GeometrySink_BeginFigure(sink, Float(pt.x), Float(pt.y), fillMode)
                figureOpen = true
                figureStart = pt

            case .lineTo(let pt):
                if ensureOpen(pt) {
                    d2d1_GeometrySink_AddLine(sink, Float(pt.x), Float(pt.y))
                }

            case .curve(let end, let c1, let c2):
                if !ensureOpen(end) {
                } else {
                    d2d1_GeometrySink_AddBezier(sink,
                        Float(c1.x), Float(c1.y),
                        Float(c2.x), Float(c2.y),
                        Float(end.x), Float(end.y))
                }

            case .arc(let center, let radius, let startAngle, let endAngle, let clockwise):
                // In the sweep SwiftUI draws: a full turn for 0 to 2π, not
                // none (win32ArcSweep, #692). Clockwise is in y-down
                // coordinates: a negative sweep. Cubic Béziers of a quarter
                // turn at most, smooth at any radius (#696).
                let sweep = win32ArcSweep(from: startAngle, to: endAngle, clockwise: clockwise)
                let sx = center.x + radius * cos(startAngle)
                let sy = center.y + radius * sin(startAngle)
                if !figureOpen {
                    d2d1_GeometrySink_BeginFigure(sink, Float(sx), Float(sy), fillMode)
                    figureOpen = true
                    figureStart = CGPoint(x: sx, y: sy)
                } else {
                    // No sweep still goes to the arc's start, as in SwiftUI.
                    d2d1_GeometrySink_AddLine(sink, Float(sx), Float(sy))
                }
                for piece in win32ArcBeziers(center: center, rx: radius, ry: radius, from: startAngle, sweep: sweep) {
                    d2d1_GeometrySink_AddBezier(sink,
                        Float(piece.0.x), Float(piece.0.y), Float(piece.1.x), Float(piece.1.y),
                        Float(piece.2.x), Float(piece.2.y))
                }

            case .ellipse(let center, let rx, let ry):
                if figureOpen { d2d1_GeometrySink_EndFigure(sink, 0); figureOpen = false }
                d2d1_GeometrySink_BeginFigure(sink, Float(center.x - rx), Float(center.y), fillMode)
                d2d1_GeometrySink_AddArc(sink,
                    Float(center.x + rx), Float(center.y), Float(rx), Float(ry), 0, 0, 1)
                d2d1_GeometrySink_AddArc(sink,
                    Float(center.x - rx), Float(center.y), Float(rx), Float(ry), 0, 0, 1)
                d2d1_GeometrySink_EndFigure(sink, 1)
                figureOpen = false
                figureStart = nil

            case .closeSubpath:
                if figureOpen { d2d1_GeometrySink_EndFigure(sink, 1); figureOpen = false }
            }
        }
        if figureOpen { d2d1_GeometrySink_EndFigure(sink, filled ? 1 : 0) }

        _ = d2d1_GeometrySink_Close(sink)
        d2d1_GeometrySink_Release(sink)

        return geometry
    }
}

// MARK: - TupleView Win32 extensions (needed when TupleViews appear at top level)

// TupleViews are already MultiChildView, so winRenderChildren handles them.
// But if they appear as standalone views (not inside a container), we need a fallback.

extension ViewList: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        registerStackClassIfNeeded(hInstance: context.hInstance)

        let container = CreateWindowExW(
            0, stackContainerClassName, nil,
            DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
            0, 0, 0, 0,
            context.parent, nil, context.hInstance, nil
        )!

        let childContext = RenderContext(parent: container, hInstance: context.hInstance)
        var y: Int32 = 0
        var maxW: Int32 = 0

        for (path, child) in win32TrackOwnReads({ identifiedChildren(of: self) }) {
            if let hwnd = win32MarkElementRow(withViewPath(path, { winRenderAnyView(child, in: childContext) }), path: path) {
                var r = RECT()
                GetWindowRect(hwnd, &r)
                let w = r.right - r.left
                let h = r.bottom - r.top
                SetWindowPos(hwnd, nil, 0, y, w, h, UINT(SWP_NOZORDER))
                y += h
                maxW = max(maxW, w)
            }
        }

        SetWindowPos(container, nil, 0, 0, maxW, y, UINT(SWP_NOZORDER | SWP_NOMOVE))
        return container
    }
}

extension TupleView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        let list = ViewList(children)
        return winRenderView(list, in: context)
    }
}

// MARK: - Safe Area

extension IgnoresSafeAreaView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        // Batch 1: passthrough — Win32 has no native safe-area reservation yet,
        // so ignoring it is a no-op. Just render the wrapped content.
        return winRenderView(content, in: context)
    }
}

extension SafeAreaInsetView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        // Spacing is in logical points; convert once.
        let spacing = px(Double(self.spacing), for: context.parent)
        registerStackClassIfNeeded(hInstance: context.hInstance)

        let container = CreateWindowExW(
            0, stackContainerClassName, nil,
            DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
            0, 0, 0, 0,
            context.parent, nil, context.hInstance, nil
        )!

        let childContext = RenderContext(parent: container, hInstance: context.hInstance)

        // Each child at its own path (#478).
        guard let contentHwnd = withViewPathComponent(.child(0), { winRenderView(content, in: childContext) })
        else { return container }
        guard let insetHwnd = withViewPathComponent(.child(1), { winRenderView(inset, in: childContext) }) else {
            var r = RECT()
            GetWindowRect(contentHwnd, &r)
            SetWindowPos(container, nil, 0, 0, r.right - r.left, r.bottom - r.top,
                         UINT(SWP_NOZORDER | SWP_NOMOVE))
            return container
        }

        // Measure natural sizes before any layout
        var contentRect = RECT()
        GetWindowRect(contentHwnd, &contentRect)
        let cw = contentRect.right - contentRect.left
        let ch = contentRect.bottom - contentRect.top

        var insetRect = RECT()
        GetWindowRect(insetHwnd, &insetRect)
        let iw = insetRect.right - insetRect.left
        let ih = insetRect.bottom - insetRect.top

        // Build retained layout info for resize relayout
        let layoutInfo = SafeAreaInsetLayoutInfo(
            contentHwnd: contentHwnd,
            insetHwnd: insetHwnd,
            edge: edge,
            alignment: alignment,
            spacing: Int32(spacing),
            contentNatW: cw, contentNatH: ch,
            insetNatW: iw, insetNatH: ih
        )
        let infoPtr = Unmanaged.passRetained(layoutInfo).toOpaque()
        SetWindowSubclass(container, safeAreaInsetLayoutProc, 3,
                          DWORD_PTR(UInt(bitPattern: infoPtr)))

        let gap = Int32(spacing)
        let totalW: Int32
        let totalH: Int32
        switch edge {
        case .top, .bottom:
            totalW = max(cw, iw)
            totalH = ch + gap + ih
        case .leading, .trailing:
            totalW = cw + gap + iw
            totalH = max(ch, ih)
        }
        SetWindowPos(container, nil, 0, 0, totalW, totalH, UINT(SWP_NOZORDER | SWP_NOMOVE))
        performSafeAreaInsetLayout(container: container, info: layoutInfo)

        // Propagate expansion flags
        if shouldExpandWidth(contentHwnd) || shouldExpandWidth(insetHwnd) {
            markExpandWidth(container)
        }
        if shouldExpandHeight(contentHwnd) || shouldExpandHeight(insetHwnd) {
            markExpandHeight(container)
        }

        return container
    }
}

// MARK: - Safe area inset layout info & relayout

class SafeAreaInsetLayoutInfo {
    let contentHwnd: HWND
    let insetHwnd: HWND
    let edge: SafeAreaInsetEdge
    let alignment: SafeAreaInsetAlignment
    let spacing: Int32
    let contentNatW: Int32
    let contentNatH: Int32
    let insetNatW: Int32
    let insetNatH: Int32

    init(contentHwnd: HWND, insetHwnd: HWND,
         edge: SafeAreaInsetEdge, alignment: SafeAreaInsetAlignment,
         spacing: Int32,
         contentNatW: Int32, contentNatH: Int32,
         insetNatW: Int32, insetNatH: Int32) {
        self.contentHwnd = contentHwnd
        self.insetHwnd = insetHwnd
        self.edge = edge
        self.alignment = alignment
        self.spacing = spacing
        self.contentNatW = contentNatW
        self.contentNatH = contentNatH
        self.insetNatW = insetNatW
        self.insetNatH = insetNatH
    }
}

func performSafeAreaInsetLayout(container: HWND, info: SafeAreaInsetLayoutInfo) {
    var rect = RECT()
    GetClientRect(container, &rect)
    let containerW = rect.right - rect.left
    let containerH = rect.bottom - rect.top

    let gap = info.spacing

    // Check expand flags for both children
    let insetExpandsW = shouldExpandWidth(info.insetHwnd)
    let insetExpandsH = shouldExpandHeight(info.insetHwnd)
    let contentExpandsW = shouldExpandWidth(info.contentHwnd)
    let contentExpandsH = shouldExpandHeight(info.contentHwnd)

    // Use retained natural sizes (not current HWND rect which may be stale from
    // a previous shrink), clamped to current container bounds
    let clampedINatW = min(info.insetNatW, containerW)
    let clampedINatH = min(info.insetNatH, containerH)
    let clampedCNatW = min(info.contentNatW, containerW)
    let clampedCNatH = min(info.contentNatH, containerH)

    switch info.edge {
    case .top:
        let iw = insetExpandsW ? containerW : clampedINatW
        let ix = insetExpandsW ? Int32(0)
            : safeAreaCrossAlignX(alignment: info.alignment,
                                   insetWidth: clampedINatW, containerWidth: containerW)
        SetWindowPos(info.insetHwnd, nil, ix, 0, iw, clampedINatH, UINT(SWP_NOZORDER))
        let contentY = clampedINatH + gap
        let availH = max(0, containerH - contentY)
        let cw = contentExpandsW ? containerW : min(clampedCNatW, containerW)
        let ch = contentExpandsH ? availH : min(clampedCNatH, availH)
        SetWindowPos(info.contentHwnd, nil, 0, contentY, cw, ch, UINT(SWP_NOZORDER))

    case .bottom:
        let availH = max(0, containerH - clampedINatH - gap)
        let cw = contentExpandsW ? containerW : min(clampedCNatW, containerW)
        let ch = contentExpandsH ? availH : min(clampedCNatH, availH)
        SetWindowPos(info.contentHwnd, nil, 0, 0, cw, ch, UINT(SWP_NOZORDER))
        let iw = insetExpandsW ? containerW : clampedINatW
        let ix = insetExpandsW ? Int32(0)
            : safeAreaCrossAlignX(alignment: info.alignment,
                                   insetWidth: clampedINatW, containerWidth: containerW)
        SetWindowPos(info.insetHwnd, nil, ix, ch + gap, iw, clampedINatH, UINT(SWP_NOZORDER))

    case .leading:
        let ih = insetExpandsH ? containerH : clampedINatH
        let iy = insetExpandsH ? Int32(0)
            : safeAreaCrossAlignY(alignment: info.alignment,
                                   insetHeight: clampedINatH, containerHeight: containerH)
        SetWindowPos(info.insetHwnd, nil, 0, iy, clampedINatW, ih, UINT(SWP_NOZORDER))
        let contentX = clampedINatW + gap
        let availW = max(0, containerW - contentX)
        let cw = contentExpandsW ? availW : min(clampedCNatW, availW)
        let ch = contentExpandsH ? containerH : min(clampedCNatH, containerH)
        SetWindowPos(info.contentHwnd, nil, contentX, 0, cw, ch, UINT(SWP_NOZORDER))

    case .trailing:
        let availW = max(0, containerW - clampedINatW - gap)
        let cw = contentExpandsW ? availW : min(clampedCNatW, availW)
        let ch = contentExpandsH ? containerH : min(clampedCNatH, containerH)
        SetWindowPos(info.contentHwnd, nil, 0, 0, cw, ch, UINT(SWP_NOZORDER))
        let ih = insetExpandsH ? containerH : clampedINatH
        let iy = insetExpandsH ? Int32(0)
            : safeAreaCrossAlignY(alignment: info.alignment,
                                   insetHeight: clampedINatH, containerHeight: containerH)
        SetWindowPos(info.insetHwnd, nil, cw + gap, iy, clampedINatW, ih, UINT(SWP_NOZORDER))
    }
}

private func safeAreaCrossAlignX(alignment: SafeAreaInsetAlignment,
                                  insetWidth: Int32, containerWidth: Int32) -> Int32 {
    let hAlign: HorizontalAlignment
    switch alignment {
    case .horizontal(let a): hAlign = a
    case .vertical: hAlign = .center
    }
    switch hAlign {
    case .leading:  return 0
    case .center:   return (containerWidth - insetWidth) / 2
    case .trailing: return containerWidth - insetWidth
    }
}

private func safeAreaCrossAlignY(alignment: SafeAreaInsetAlignment,
                                  insetHeight: Int32, containerHeight: Int32) -> Int32 {
    let vAlign: VerticalAlignment
    switch alignment {
    case .vertical(let a): vAlign = a
    case .horizontal: vAlign = .center
    }
    switch vAlign {
    case .top:    return 0
    case .center: return (containerHeight - insetHeight) / 2
    case .bottom: return containerHeight - insetHeight
    }
}

let safeAreaInsetLayoutProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    switch uMsg {
    case UINT(WM_SIZE):
        if dwRefData != 0 {
            let info = Unmanaged<SafeAreaInsetLayoutInfo>.fromOpaque(
                UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
            ).takeUnretainedValue()
            performSafeAreaInsetLayout(container: hwnd!, info: info)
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
        if let parent = GetParent(hwnd!) {
            return SendMessageW(parent, uMsg, wParam, lParam)
        }
        let hdc = HDC(bitPattern: Int(bitPattern: UInt(wParam)))
        SetBkMode(hdc, TRANSPARENT)
        return LRESULT(Int(bitPattern: GetSysColorBrush(COLOR_WINDOW)))

    case UINT(WM_NCDESTROY):
        if dwRefData != 0 {
            Unmanaged<SafeAreaInsetLayoutInfo>.fromOpaque(
                UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
            ).release()
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)

    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}
