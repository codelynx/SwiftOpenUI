import WinSDK
import CWin32
import CWin32Bridge
import SwiftOpenUI
import Foundation

// MARK: - Navigation context (Win32-specific)

/// Entry in the navigation stack.
struct Win32NavigationEntry {
    let title: String
    let hwnd: HWND
    /// Pushed for an element of the bound path, so the path owns it.
    var fromPath = false
    /// Kept in the stack's memory (a closure link, or a value with no bound
    /// path), so the memory owns it (#193).
    var fromMemory = false
}

/// The pages of a NavigationStack that the bound path doesn't own: pushed
/// by a closure NavigationLink, or by value with no bound path (#193).
///
/// Kept in the host's `RestorableStateStore` under the stack's identity.
/// A rebuild of that host recreates the stack, which shows its root and
/// the path's pages, then these. A push writes the page here and schedules
/// the host's full rebuild, so the page is first built inside a pass and
/// appears once (the #181 pattern). Pop and pop-to-root work the same way.
final class Win32NavigationMemory {
    enum Page {
        case destination(title: String, make: (RenderContext) -> HWND?)
        case value(AnyHashable)
    }
    /// Each page, with the number of path pages below it when it was pushed.
    var pages: [(page: Page, pathDepth: Int)] = []
    /// The host whose pass rendered the stack.
    weak var host: Win32ViewHost?
    /// The value types the last build's destinations took; nil before the
    /// first. A path value of another type is never pushed, so it doesn't
    /// cover the root.
    var destinationTypes: Set<ObjectIdentifier>?
}

/// Manages the navigation stack state for Win32.
/// Shared between NavigationStack and NavigationLink via thread-local
/// capture at render time (same pattern as GTK4 backend).
class Win32NavigationContext {
    let container: HWND
    let headerContainer: HWND
    let titleLabel: HWND
    let backButton: HWND
    let contentArea: HWND
    let hInstance: HINSTANCE
    var entries: [Win32NavigationEntry] = []

    /// Resources to clean up on deinit.
    var titleFont: HFONT?
    var backControlID: WORD = 0

    /// Registry for type-based navigation destinations.
    let destinationRegistry = Win32DestinationRegistry()

    /// Optional binding to a NavigationPath for programmatic navigation sync.
    /// Note: sync is push/pop mirroring only — external path mutations are
    /// not observed (same limitation as GTK4 backend).
    var pathBinding: Binding<NavigationPath>?
    private var isSyncing = false
    /// Pages the path doesn't own, when the stack was rendered in a host's
    /// pass (#193).
    var memory: Win32NavigationMemory?
    /// Replaying `memory` into a new stack.
    private var isReplaying = false
    /// The environment around the stack, as it rendered. A page takes only
    /// this: not what is set on the link, on a container inside the stack
    /// or around `.navigationDestination`, as in SwiftUI (#630). A page
    /// built at the click (nothing rebuilds the stack) would otherwise take
    /// the link's, which its action is bound to.
    var stackEnvironment: EnvironmentValues?

    /// The memory, if a host will rebuild this stack from it.
    private var liveMemory: (memory: Win32NavigationMemory, host: Win32ViewHost)? {
        guard !isReplaying, let memory, let host = memory.host else { return nil }
        return (memory, host)
    }

    private var pathDepth: Int { entries.filter(\.fromPath).count }

    /// Push a page the path doesn't own (#193): through the memory and a
    /// rebuild when there is one; otherwise here, as before.
    func pushRemembered(_ page: Win32NavigationMemory.Page) {
        if let (memory, host) = liveMemory {
            memory.pages.append((page, pathDepth))
            host.scheduleFullRebuild()
            return
        }
        show(page)
    }

    /// Build and show `page` here.
    private func show(_ page: Win32NavigationMemory.Page) {
        let index = entries.count
        switch page {
        case .destination(let title, let make):
            let hInst = hInstance
            push(title: title) { [unowned self] in
                withViewPathComponent(.child(index)) {
                    make(RenderContext(parent: self.contentArea, hInstance: hInst))
                }
            }
        case .value(let value):
            guard let resolved = destinationRegistry.resolve(value) else { return }
            push(title: pageTitle(for: resolved)) {
                withViewPathComponent(.child(index)) { resolved.makeWidget() }
            }
        }
        if entries.count == index + 1, memory != nil {
            entries[index].fromMemory = true
        }
    }

    /// After the root and the path's pages: show the remembered pages that
    /// were pushed on top of this many path pages. A page pushed below a
    /// path page can't be put back in order, so it's dropped.
    func replayMemory() {
        guard let memory else { return }
        let depth = pathDepth
        memory.pages.removeAll { $0.pathDepth != depth }
        isReplaying = true
        for entry in memory.pages { show(entry.page) }
        isReplaying = false
    }

    init(container: HWND, headerContainer: HWND, titleLabel: HWND,
         backButton: HWND, contentArea: HWND, hInstance: HINSTANCE) {
        self.container = container
        self.headerContainer = headerContainer
        self.titleLabel = titleLabel
        self.backButton = backButton
        self.contentArea = contentArea
        self.hInstance = hInstance
    }

    deinit {
        if let font = titleFont { DeleteObject(font) }
        if backControlID != 0 { unregisterCommandHandler(controlID: backControlID) }
    }

    /// The number of pages still to be pushed, while the stack is replayed,
    /// that another page goes over at once.
    var coverReplayedPages = 0

    /// Push a new view onto the navigation stack.
    func push(title: String, content: @escaping () -> HWND?) {
        // Hide current top. What its views present closes, and what they
        // ask for waits until it's shown again, as in SwiftUI.
        if let top = entries.last {
            win32SetPageCovered(top.hwnd, true)
            ShowWindow(top.hwnd, SW_HIDE)
        }

        setCurrentNavigationContext(self)
        let prevEnv = getCurrentEnvironment()
        var env = stackEnvironment ?? prevEnv
        env[NavigateKey.self] = NavigateAction(
            push: { [weak self] value in self?.pushValue(value) },
            pop: { [weak self] in self?.pop() },
            popToRoot: { [weak self] in self?.popToRoot() }
        )
        setCurrentEnvironment(env)

        // A replayed page another goes over at once is covered from the
        // start, so what it presents waits (#524 review).
        let covered = coverReplayedPages > 0
        if covered { coverReplayedPages -= 1 }
        guard let childHwnd = win32RenderingCovered(covered, content) else {
            setCurrentEnvironment(prevEnv)
            setCurrentNavigationContext(nil)
            return
        }
        setCurrentEnvironment(prevEnv)
        setCurrentNavigationContext(nil)

        // Size to fill content area
        var rect = RECT()
        GetClientRect(contentArea, &rect)
        SetWindowPos(childHwnd, nil, 0, 0,
                     rect.right - rect.left, rect.bottom - rect.top,
                     UINT(SWP_NOZORDER))

        entries.append(Win32NavigationEntry(title: title, hwnd: childHwnd))
        updateHeader()
    }

    /// Push a hashable value, resolving destination via the registry.
    func pushValue(_ value: AnyHashable) {
        guard let resolved = destinationRegistry.resolve(value) else { return }
        if pathBinding == nil, !isReplaying, liveMemory != nil {
            // No path owns it: the memory does (#193).
            pushRemembered(.value(value))
            return
        }
        let fromUI = pathBinding != nil && !isSyncing
        if fromUI {
            // With a bound path, append to it first. If that schedules a
            // rebuild of a host this stack is in, the rebuild recreates the
            // stack and replays the page inside its pass, so it appears once
            // (#181). Building it here as well made it appear, disappear with
            // the rebuild, and appear again.
            syncPathAfterPush(value)
            if rebuildPending { return }
            // Nothing rebuilds this stack (the path isn't host state):
            // push it here, as before.
        }
        // Each page has its own path, so two pages of one type are two
        // views, not one.
        let page = entries.count
        push(title: pageTitle(for: resolved)) {
            withViewPathComponent(.child(page)) { resolved.makeWidget() }
        }
        if isSyncing, entries.count == page + 1 {
            entries[page].fromPath = true
        }
        if !fromUI {
            syncPathAfterPush(value)
        }
    }

    /// A host this stack is in will rebuild, recreating the stack from the
    /// bound path.
    private var rebuildPending: Bool {
        winContainingViewHosts(from: container).contains { $0.isRebuildScheduled }
    }

    /// The title of a page pushed by value. SwiftUI (macOS) shows the
    /// destination's .navigationTitle; a destination without one shows the
    /// root page's title. The pushed value is never used (#155).
    func pageTitle(for resolved: Win32ResolvedDestination) -> String {
        resolved.title.isEmpty ? (entries.first?.title ?? "") : resolved.title
    }

    /// Pop the top view from the navigation stack.
    func pop() {
        guard entries.count > 1 else { return }
        // A remembered page goes by removing it from the memory; the
        // rebuild then shows one page fewer (#193).
        if entries.last?.fromMemory == true, let (memory, host) = liveMemory, !memory.pages.isEmpty {
            memory.pages.removeLast()
            host.scheduleFullRebuild()
            return
        }
        // A page replayed from the bound path goes away by removing it from
        // the path; the rebuild then replays one page fewer (#181).
        if pathBinding != nil, !isSyncing, entries.last?.fromPath == true {
            syncPathAfterPop()
            if rebuildPending { return }
            removeTop()
            return
        }
        removeTop()
        syncPathAfterPop()
    }

    /// Remove the top page here, without touching the path.
    private func removeTop() {
        let removed = entries.removeLast()
        win32ForgetPage(removed.hwnd)
        DestroyWindow(removed.hwnd)

        // Show previous
        if let top = entries.last {
            ShowWindow(top.hwnd, SW_SHOW)
            win32SetPageCovered(top.hwnd, false)
        }

        updateHeader()
    }

    /// Pop to the root view.
    func popToRoot() {
        // Remembered pages: forget them all; the rebuild shows none (#193).
        if let (memory, host) = liveMemory, !memory.pages.isEmpty {
            memory.pages = []
            if let pathBinding, !isSyncing, !pathBinding.wrappedValue.isEmpty {
                isSyncing = true
                var path = pathBinding.wrappedValue
                while !path.isEmpty { path.removeLast() }
                pathBinding.wrappedValue = path
                isSyncing = false
            }
            host.scheduleFullRebuild()
            return
        }
        // Path-owned pages: empty the path in one write; the rebuild
        // replays none of them (#181). Pages pushed by a closure live only
        // in this stack and go with it.
        if let pathBinding, !isSyncing, entries.dropFirst().contains(where: { $0.fromPath }) {
            isSyncing = true
            var path = pathBinding.wrappedValue
            while !path.isEmpty { path.removeLast() }
            pathBinding.wrappedValue = path
            isSyncing = false
            if rebuildPending { return }
            while entries.count > 1 { removeTop() }
            return
        }
        while entries.count > 1 {
            pop()
        }
    }

    // MARK: - Path binding sync

    func beginSync() { isSyncing = true }
    func endSync() { isSyncing = false }

    private func syncPathAfterPush(_ value: AnyHashable) {
        guard let pathBinding = pathBinding, !isSyncing else { return }
        isSyncing = true
        var path = pathBinding.wrappedValue
        path.elements.append(value)
        pathBinding.wrappedValue = path
        isSyncing = false
    }

    private func syncPathAfterPop() {
        guard let pathBinding = pathBinding, !isSyncing else { return }
        isSyncing = true
        var path = pathBinding.wrappedValue
        if !path.isEmpty {
            path.removeLast()
        }
        pathBinding.wrappedValue = path
        isSyncing = false
    }

    private func updateHeader() {
        let title = entries.last?.title ?? ""
        _ = title.withCString(encodedAs: UTF16.self) { wstr in
            SetWindowTextW(titleLabel, wstr)
        }
        ShowWindow(backButton, entries.count > 1 ? SW_SHOW : SW_HIDE)
        // Re-layout header to position back button and title correctly
        layoutNavContainer(self)
        // Size the visible entry to fill the content area
        if let top = entries.last {
            var caRect = RECT()
            GetClientRect(contentArea, &caRect)
            SetWindowPos(top.hwnd, nil, 0, 0,
                         caRect.right, caRect.bottom, UINT(SWP_NOZORDER))
        }
    }
}

// MARK: - Destination registry

/// A destination resolved for a pushed value: the page's title (the
/// destination's .navigationTitle, or empty) and a factory for its widget.
struct Win32ResolvedDestination {
    let title: String
    let makeWidget: () -> HWND?
}

class Win32DestinationRegistry {
    private var factories: [ObjectIdentifier: (AnyHashable) -> Win32ResolvedDestination] = [:]

    func register<V: Hashable>(for type: V.Type, factory: @escaping (V) -> Win32ResolvedDestination) {
        factories[ObjectIdentifier(type)] = { anyValue in
            factory(anyValue.base as! V)
        }
    }

    /// The value types registered.
    var types: Set<ObjectIdentifier> { Set(factories.keys) }

    func resolve(_ value: AnyHashable) -> Win32ResolvedDestination? {
        let typeId = ObjectIdentifier(type(of: value.base))
        guard let factory = factories[typeId] else { return nil }
        return factory(value)
    }
}

// MARK: - Thread-local context (Win32 TLS)

private let _navContextTlsIndex: DWORD = TlsAlloc()

func setCurrentNavigationContext(_ context: Win32NavigationContext?) {
    if let context = context {
        let ptr = Unmanaged.passUnretained(context).toOpaque()
        TlsSetValue(_navContextTlsIndex, ptr)
    } else {
        TlsSetValue(_navContextTlsIndex, nil)
    }
}

func getCurrentNavigationContext() -> Win32NavigationContext? {
    guard let ptr = TlsGetValue(_navContextTlsIndex) else { return nil }
    return Unmanaged<Win32NavigationContext>.fromOpaque(ptr).takeUnretainedValue()
}

// MARK: - Title extraction

func win32ExtractTitle<V: View>(from view: V) -> String {
    return win32ExtractTitleAny(from: view)
}

private func win32ExtractTitleAny(from view: Any, depth: Int = 0) -> String {
    guard depth < 20 else { return "" }
    if let titled = view as? NavigationTitled {
        return titled.navigationTitle
    }
    let mirror = Mirror(reflecting: view)
    for child in mirror.children {
        if let titled = child.value as? NavigationTitled {
            return titled.navigationTitle
        }
    }
    for child in mirror.children {
        if child.value is any View {
            let result = win32ExtractTitleAny(from: child.value, depth: depth + 1)
            if !result.isEmpty { return result }
        }
    }
    // A custom view (DetailView { ... .navigationTitle(item) }) sets its
    // title inside its body.
    if let view = view as? any View, let body = win32CustomBody(of: view) {
        return win32ExtractTitleAny(from: body, depth: depth + 1)
    }
    return ""
}

/// The body of a custom view; nil for a primitive view (Body == Never).
private func win32CustomBody<V: View>(of view: V) -> Any? {
    V.Body.self == Never.self ? nil : view.body
}

// MARK: - Window classes

private let navContainerClassName: UnsafePointer<WCHAR> = {
    "SwiftUINavContainer".withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}()

private var navClassRegistered = false

func registerNavClassIfNeeded(hInstance: HINSTANCE) {
    guard !navClassRegistered else { return }
    navClassRegistered = true

    var wc = WNDCLASSEXW()
    wc.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
    wc.style = UINT(CS_HREDRAW | CS_VREDRAW)
    wc.lpfnWndProc = navContainerWndProc
    wc.hInstance = hInstance
    wc.hbrBackground = GetSysColorBrush(COLOR_WINDOW)
    wc.lpszClassName = navContainerClassName
    RegisterClassExW(&wc)
}

/// WndProc for the navigation container — handles layout of header + content area.
private let navContainerWndProc: WNDPROC = { (hwnd, uMsg, wParam, lParam) in
    switch uMsg {
    case UINT(WM_SIZE):
        let userData = win32_GetWindowLongPtrW(hwnd!, GWLP_USERDATA)
        if userData != 0 {
            let ctx = Unmanaged<Win32NavigationContext>.fromOpaque(
                UnsafeMutableRawPointer(bitPattern: Int(userData))!
            ).takeUnretainedValue()
            layoutNavContainer(ctx)
        }
        return 0

    case UINT(WM_COMMAND):
        // Forward to root for global command dispatch (back button, etc.)
        if lParam != 0, let childHwnd = HWND(bitPattern: Int(lParam)) {
            SendMessageW(childHwnd, uMsg, wParam, lParam)
        }
        if let root = findRootWindow(from: hwnd!) as HWND? {
            return SendMessageW(root, uMsg, wParam, lParam)
        }
        return DefWindowProcW(hwnd, uMsg, wParam, lParam)

    case UINT(WM_CTLCOLORSTATIC), UINT(WM_CTLCOLORBTN):
        if let parent = GetParent(hwnd!) {
            return SendMessageW(parent, uMsg, wParam, lParam)
        }
        let hdc = HDC(bitPattern: Int(bitPattern: UInt(wParam)))
        SetBkMode(hdc, TRANSPARENT)
        return LRESULT(Int(bitPattern: GetSysColorBrush(COLOR_WINDOW)))

    case UINT(WM_NCDESTROY):
        let userData = win32_GetWindowLongPtrW(hwnd!, GWLP_USERDATA)
        if userData != 0 {
            Unmanaged<Win32NavigationContext>.fromOpaque(
                UnsafeMutableRawPointer(bitPattern: Int(userData))!
            ).release()
        }
        return DefWindowProcW(hwnd, uMsg, wParam, lParam)

    default:
        return DefWindowProcW(hwnd, uMsg, wParam, lParam)
    }
}

/// Measure the back button text with the title font (the font applied
/// to the button via WM_SETFONT). Querying the button for its font here
/// would re-enter the control while it processes a message.
private func measureBackButton(ctx: Win32NavigationContext) -> Int32 {
    let hdc = GetDC(ctx.backButton)
    defer { ReleaseDC(ctx.backButton, hdc) }
    var size = SIZE()
    "← Back".withCString(encodedAs: UTF16.self) { wstr in
        let len = Int32(wcslen(wstr))
        let old = ctx.titleFont.flatMap { SelectObject(hdc, $0) }
        win32_GetTextExtentPoint32W(hdc, wstr, len, &size)
        if let old = old { SelectObject(hdc, old) }
    }
    return size.cx
}

/// Layout the navigation container: header bar at top, content area fills the rest.
private func layoutNavContainer(_ ctx: Win32NavigationContext) {
    var rect = RECT()
    GetClientRect(ctx.container, &rect)
    let w = rect.right - rect.left
    let h = rect.bottom - rect.top

    // Header sizes are physical px; scale the 96-DPI defaults by the window DPI.
    // Keep the ratio fractional and round each scaled dimension (125%, 175%).
    let dpiScale = dpiScaleFactor(for: ctx.container)
    let headerHeight = Int32((32 * dpiScale).rounded())
    SetWindowPos(ctx.headerContainer, nil, 0, 0, w, headerHeight, UINT(SWP_NOZORDER))

    // Layout back button (child of headerContainer)
    let backVisible = IsWindowVisible(ctx.backButton) != false
    let backWidth: Int32 = backVisible ? measureBackButton(ctx: ctx) + Int32((16 * dpiScale).rounded()) : 0
    let inset = Int32((4 * dpiScale).rounded())
    if backVisible {
        SetWindowPos(ctx.backButton, nil, inset, inset, backWidth - 2 * inset, headerHeight - 2 * inset, UINT(SWP_NOZORDER))
    }
    SetWindowPos(ctx.titleLabel, nil, backWidth + inset, 0,
                 w - backWidth - 2 * inset, headerHeight, UINT(SWP_NOZORDER))

    // Content area fills the rest
    SetWindowPos(ctx.contentArea, nil, 0, headerHeight, w, h - headerHeight, UINT(SWP_NOZORDER))

    // Resize current visible entry to fill content area
    if let top = ctx.entries.last {
        SetWindowPos(top.hwnd, nil, 0, 0, w, h - headerHeight, UINT(SWP_NOZORDER))
    }
}

// MARK: - WinRenderable extensions

/// What it reads of its own is the host's: its title, its path, and the
/// destinations of the pages it pushes again (their closures are wrapped
/// where they're called, as they also run on a click, outside any pass).
extension NavigationStack: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        registerNavClassIfNeeded(hInstance: context.hInstance)
        registerStackClassIfNeeded(hInstance: context.hInstance)

        // Main container
        let container = CreateWindowExW(
            0, navContainerClassName, nil,
            DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
            0, 0, 0, 0,
            context.parent, nil, context.hInstance, nil
        )!

        // Header bar (background: button face color). Sizes are physical
        // pixels, so scale the 96-DPI defaults by the window's DPI.
        // Keep the ratio fractional and round each scaled dimension (125%, 175%).
        let dpiScale = dpiScaleFactor(for: container)
        let headerHeight = Int32((32 * dpiScale).rounded())
        let headerContainer = CreateWindowExW(
            0, stackContainerClassName, nil,
            DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
            0, 0, 0, headerHeight,
            container, nil, context.hInstance, nil
        )!

        // Back button — child of headerContainer for correct z-order.
        // WM_COMMAND routing: headerContainer uses stackContainerClassName which
        // has no subclass, but WM_COMMAND from buttons goes to the button's
        // direct parent. We use registerCommandHandler + dispatchCommand via root.
        let backControlID = nextControlID()
        let backButton = "← Back".withCString(encodedAs: UTF16.self) { wstr in
            win32_CreateChildWindow(
                win32_WC_BUTTON(), wstr, DWORD(BS_PUSHBUTTON),
                0, 0, Int32((60 * dpiScale).rounded()), Int32((24 * dpiScale).rounded()),
                headerContainer,
                HMENU(bitPattern: UInt(backControlID)),
                context.hInstance
            )
        }!
        ShowWindow(backButton, SW_HIDE)

        // Install a subclass on headerContainer to forward WM_COMMAND to root
        SetWindowSubclass(headerContainer, stackLayoutProc, 1, 0)

        // Title label
        let titleLabel = win32_CreateChildWindow(
            win32_WC_STATIC(), nil, DWORD(SS_CENTER | SS_CENTERIMAGE),
            0, 0, 0, headerHeight,
            headerContainer, nil, context.hInstance
        )!

        // Apply bold font to title (tracked for cleanup in context deinit).
        // -height is physical px; scale the 16px default by the window DPI.
        let titleFont = "Segoe UI".withCString(encodedAs: UTF16.self) { namePtr in
            CreateFontW(Int32((-16 * dpiScale).rounded()), 0, 0, 0, FW_BOLD, 0, 0, 0,
                        DWORD(DEFAULT_CHARSET), DWORD(OUT_DEFAULT_PRECIS),
                        DWORD(CLIP_DEFAULT_PRECIS), DWORD(CLEARTYPE_QUALITY),
                        DWORD(DEFAULT_PITCH), namePtr)
        }
        if let f = titleFont {
            SendMessageW(titleLabel, UINT(WM_SETFONT), WPARAM(UInt(bitPattern: f)), 1)
            // The native button's default font is not DPI-scaled; use the
            // same scaled font as the title.
            SendMessageW(backButton, UINT(WM_SETFONT), WPARAM(UInt(bitPattern: f)), 1)
        }

        // Content area
        let contentArea = CreateWindowExW(
            0, stackContainerClassName, nil,
            DWORD(WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN),
            0, 32, 0, 0,
            container, nil, context.hInstance, nil
        )!

        // Create navigation context
        let navCtx = Win32NavigationContext(
            container: container, headerContainer: headerContainer,
            titleLabel: titleLabel, backButton: backButton,
            contentArea: contentArea, hInstance: context.hInstance
        )
        if let pb = pathBinding {
            navCtx.pathBinding = pb
        }

        // Track resources for cleanup
        navCtx.titleFont = titleFont
        navCtx.backControlID = backControlID

        // Inside a host's pass, the stack remembers the pages the path
        // doesn't own, across that host's rebuilds (#193).
        if let lifecycle = win32CurrentPassLifecycle(),
           let identity = lifecycle.recorder.record(Self.self) {
            let store = lifecycle.restorable
            let memory = store.value(Win32NavigationMemory.self, for: identity) ?? Win32NavigationMemory()
            store.set(memory, for: identity)
            memory.host = win32CurrentPassHost()
            navCtx.memory = memory
        }

        // Store context on container for lifetime + WndProc access
        let retained = Unmanaged.passRetained(navCtx).toOpaque()
        win32_SetWindowLongPtrW(container, GWLP_USERDATA, LONG_PTR(Int(bitPattern: retained)))

        // Register back button command handler
        registerCommandHandler(controlID: backControlID, action: { [weak navCtx] in
            navCtx?.pop()
        })

        // Set context for render pass
        setCurrentNavigationContext(navCtx)
        var env = getCurrentEnvironment()
        env[NavigateKey.self] = NavigateAction(
            push: { [weak navCtx] value in navCtx?.pushValue(value) },
            pop: { [weak navCtx] in navCtx?.pop() },
            popToRoot: { [weak navCtx] in navCtx?.popToRoot() }
        )
        let prevEnv = getCurrentEnvironment()
        navCtx.stackEnvironment = env
        setCurrentEnvironment(env)

        let title = win32TrackOwnReads { win32ExtractTitle(from: content) }
        let rootContext = RenderContext(parent: contentArea, hInstance: context.hInstance)
        // The root page is page 0; pages pushed for the path are 1, 2, …
        // Covered at once when pages will be pushed over it: what its views
        // present waits for them to be popped.
        // Only values with a destination are pushed. The destinations are
        // registered as the root renders, so for the root this goes by the
        // types the last build registered (every type before the first).
        let pathValues = win32TrackOwnReads { pathBinding?.wrappedValue.elements ?? [] }
        func pageCount(resolving resolves: (AnyHashable) -> Bool) -> Int {
            let pathPages = pathValues.filter(resolves).count
            let remembered = navCtx.memory?.pages.filter { entry in
                guard entry.pathDepth == pathPages else { return false }
                if case .value(let value) = entry.page { return resolves(value) }
                return true
            }
            return pathPages + (remembered?.count ?? 0)
        }
        let knownTypes = navCtx.memory?.destinationTypes
        let pagesAbove = pageCount { value in
            knownTypes?.contains(ObjectIdentifier(type(of: value.base))) ?? true
        } > 0
        let rootHwnd = win32RenderingCovered(pagesAbove) {
            withViewPathComponent(.child(0)) { winRenderView(content, in: rootContext) }
        }
        let registry = navCtx.destinationRegistry
        // Each replayed page but the last is covered too.
        let replayed = pageCount { registry.resolve($0) != nil }
        navCtx.coverReplayedPages = max(0, replayed - 1)
        let registeredTypes = registry.types
        if let memory = navCtx.memory, memory.destinationTypes != registeredTypes {
            memory.destinationTypes = registeredTypes
            // The root was covered for a page that isn't pushed: build it
            // again, now knowing the types, so what it presents shows.
            if pagesAbove, replayed == 0, let host = memory.host {
                runOnMainThread(hwnd: findRootWindow(from: context.parent)) { host.scheduleFullRebuild() }
            }
        }

        setCurrentEnvironment(prevEnv)
        setCurrentNavigationContext(nil)

        // Add root as first entry and size the nav container
        if let rootHwnd = rootHwnd {
            // Get root content's natural size
            var rootRect = RECT()
            GetWindowRect(rootHwnd, &rootRect)
            let rootW = rootRect.right - rootRect.left
            let rootH = rootRect.bottom - rootRect.top

            // Size the nav container = root content + header
            let totalH = rootH + headerHeight
            let totalW = max(rootW, px(200, for: container))
            SetWindowPos(container, nil, 0, 0, totalW, totalH, UINT(SWP_NOZORDER | SWP_NOMOVE))

            // Now layout header + content area inside the sized container
            layoutNavContainer(navCtx)

            // Size root to fill content area
            var caRect = RECT()
            GetClientRect(contentArea, &caRect)
            SetWindowPos(rootHwnd, nil, 0, 0,
                         caRect.right, caRect.bottom, UINT(SWP_NOZORDER))

            navCtx.entries.append(Win32NavigationEntry(title: title, hwnd: rootHwnd))
            // Propagate the root content's expansion so the stack fills
            // its available space. This is root-only: push() sizes a
            // destination inside the existing content area and does not
            // update these flags, so a pushed view that should expand
            // changes nothing. Marking the container in push() would not be
            // enough either, because the outer window caches expansion.
            propagateExpandFlags(from: rootHwnd, to: container)
        }

        // Set initial title
        let titleText = title.isEmpty ? "Home" : title
        _ = titleText.withCString(encodedAs: UTF16.self) { wstr in
            SetWindowTextW(titleLabel, wstr)
        }

        // Push a page for each value already in the path, as GTK does. A
        // change to the path (path.append(42) from a Button) re-renders the
        // view that owns it, which recreates this stack; without this the
        // stack would show only its root page. Sync is suppressed: these
        // values are already in the binding.
        if let pb = pathBinding, !navCtx.entries.isEmpty {
            let path = win32TrackOwnReads { pb.wrappedValue }
            if !path.isEmpty {
                navCtx.beginSync()
                for element in path.elements {
                    navCtx.pushValue(element)
                }
                navCtx.endSync()
            }
        }

        // Then the pages the path doesn't own (#193). The environment and
        // navigation context are installed for their builders, as for the
        // root.
        if !navCtx.entries.isEmpty {
            setCurrentNavigationContext(navCtx)
            setCurrentEnvironment(env)
            navCtx.replayMemory()
            setCurrentEnvironment(prevEnv)
            setCurrentNavigationContext(nil)
        }
        // Pushes from now on are the user's.
        navCtx.coverReplayedPages = 0

        return container
    }
}

extension NavigationLink: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        guard let navCtx = getCurrentNavigationContext() else {
            // Not inside a NavigationStack — render the label only.
            return winRenderView(labelView, in: context)
        }

        let destTitle = self.title
        let hInst = context.hInstance
        // Drawn in its button style, as a Button is (#616); a string title
        // also wraps in a List row.
        let style = getCurrentEnvironment().buttonStyle

        if let value = pushValue {
            // Value-based NavigationLink — push the value, as GTK, a path
            // binding and NavigateAction do: the registry resolves the
            // destination and its title, and a bound path stays in sync.
            // (Syncing re-renders the view that owns the path; the new stack
            // pushes the path's values again.)
            let action = bindActionToCurrentEnvironment { [weak navCtx] in
                navCtx?.pushValue(value)
            }
            if label.isEmpty {
                return createCustomLabelButton(label: labelView, action: action, style: style, isLink: true,
                                               context: context)
            }
            return createNativeButton(title: label, action: action, style: style, wrapsInListRow: true,
                                      context: context)
        }

        // Destination-based NavigationLink. Remembered by the stack, so a
        // rebuild that recreates the stack keeps the page (#193).
        _ = hInst
        let dest = self.destination
        let action = bindActionToCurrentEnvironment { [weak navCtx] in
            // Also run when the stack pushes the page again as it renders:
            // the closure's reads are then the host's.
            navCtx?.pushRemembered(.destination(title: destTitle) { ctx in
                winRenderView(win32TrackOwnReads { dest() }, in: ctx)
            })
        }
        if label.isEmpty {
            return createCustomLabelButton(label: labelView, action: action, style: style, isLink: true,
                                               context: context)
        }
        return createNativeButton(title: label, action: action, style: style, wrapsInListRow: true,
                                      context: context)
    }
}

extension NavigationDestinationModifier: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        // Register the destination factory on the current context
        if let navCtx = getCurrentNavigationContext() {
            let destinationBuilder = destination
            let hInst = context.hInstance
            navCtx.destinationRegistry.register(for: dataType) { [weak navCtx] value in
                // Also run as the stack renders, to push its path again: the
                // closure's reads are then the host's.
                let (destView, title) = win32TrackOwnReads {
                    let view = destinationBuilder(value)
                    return (view, win32ExtractTitle(from: view))
                }
                return Win32ResolvedDestination(title: title) {
                    guard let navCtx = navCtx else { return nil }
                    let destContext = RenderContext(parent: navCtx.contentArea, hInstance: hInst)
                    return winRenderView(destView, in: destContext)
                }
            }
        }
        return winRenderView(content, in: context)
    }
}

extension TitledView: WinRendersChildrenUntracked, WinRenderable {
    public func winCreateWidget(in context: RenderContext) -> HWND? {
        winRenderView(content, in: context)
    }
}
