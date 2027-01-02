import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

/// What the shared Color Studio (Examples/Showcase/ColorMixer) needs from
/// Win32, piece by piece, measured on the screen: a visible top-level
/// window, its pixels read back as they are shown.
final class Win32ColorStudioTests: XCTestCase {
    private var window: HWND!
    private var root: HWND!

    override func setUp() {
        super.setUp()
        let hi = GetModuleHandleW(nil)!
        window = CreateWindowExW(DWORD(WS_EX_TOPMOST), Array("STATIC".utf16) + [0], nil,
                                 DWORD(WS_POPUP), 40, 40, 400, 300, nil, nil, hi, nil)
        SetWindowSubclass(window, studioRootProc, 97, 0)
    }

    override func tearDown() {
        if GetCapture() != nil { ReleaseCapture() }
        DestroyWindow(window)
        pump()
        super.tearDown()
    }

    /// `view` at the top left of a dark window, as in Color Studio.
    private func show(_ view: some View, width: Int32 = 400, height: Int32 = 300) throws {
        let hi = GetModuleHandleW(nil)!
        root = try XCTUnwrap(winRenderRootView(
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) { view; Spacer(minLength: 0) }
                Spacer(minLength: 0)
            }
            .frame(width: Double(width), height: Double(height))
            .background(Color(white: 0.105))
            .foregroundColor(Color(white: 0.87)),
            in: RenderContext(parent: window, hInstance: hi)))
        SetWindowPos(window, HWND(bitPattern: -1), 40, 40, width, height, UINT(SWP_NOACTIVATE))
        SetWindowPos(root, nil, 0, 0, width, height, UINT(SWP_NOZORDER))
        ShowWindow(window, SW_SHOWNOACTIVATE)
        for _ in 0..<4 { pump() }
        RedrawWindow(window, nil, nil, UINT(RDW_INVALIDATE | RDW_ALLCHILDREN | RDW_UPDATENOW | RDW_ERASE))
        pump()
    }

    /// The color on the screen at `x`, `y` of the window, as (r, g, b).
    private func pixel(_ x: Int32, _ y: Int32) -> (Int, Int, Int) {
        var point = POINT(x: x, y: y)
        ClientToScreen(window, &point)
        let dc = GetDC(nil)
        defer { ReleaseDC(nil, dc) }
        let c = GetPixel(dc, point.x, point.y)
        return (Int(c & 0xFF), Int((c >> 8) & 0xFF), Int((c >> 16) & 0xFF))
    }

    private func dump() -> String {
        func line(_ hwnd: HWND, _ depth: Int) -> [String] {
            var rect = RECT()
            GetWindowRect(hwnd, &rect)
            var origin = POINT(x: rect.left, y: rect.top)
            ScreenToClient(window, &origin)
            let text = studioWindowText(hwnd)
            var out = ["\(String(repeating: "  ", count: depth))\(studioClassName(hwnd)) "
                + "(\(origin.x),\(origin.y) \(rect.right - rect.left)x\(rect.bottom - rect.top))"
                + (IsWindowVisible(hwnd) ? "" : " hidden") + (text.isEmpty ? "" : " \"\(text)\"")]
            var child = GetWindow(hwnd, UINT(GW_CHILD))
            while let c = child {
                out += line(c, depth + 1)
                child = GetWindow(c, UINT(GW_HWNDNEXT))
            }
            return out
        }
        return line(root, 0).joined(separator: "\n")
    }

    private func assertColor(_ x: Int32, _ y: Int32, _ expected: (Int, Int, Int), _ what: String,
                             tolerance: Int = 3, file: StaticString = #filePath, line: UInt = #line) {
        let c = pixel(x, y)
        let t = tolerance
        XCTAssertTrue(abs(c.0 - expected.0) <= t && abs(c.1 - expected.1) <= t && abs(c.2 - expected.2) <= t,
                      "\(what) at \(x),\(y): \(c), not \(expected)", file: file, line: line)
    }

    private let dark = (26, 26, 26)

    // MARK: GeometryReader

    /// A track between its letter and its number: the reader takes what
    /// is left, and its proxy is that size.
    func testAGeometryReaderTakesWhatIsLeftAndKnowsItsSize() throws {
        try show(HStack(spacing: 10) {
            Color.green.frame(width: 12, height: 20)
            GeometryReader { proxy in
                Text("size \(Int(proxy.size.width)) x \(Int(proxy.size.height))")
            }
            .frame(height: 24)
            Color.red.frame(width: 48, height: 22)
        }.frame(width: 328))
        XCTAssertTrue(studioDescendants(root).map(studioWindowText).contains("size 248 x 24"),
                      "\(studioDescendants(root).map(studioWindowText).filter { !$0.isEmpty })")
        assertColor(327 - 24, 12, (255, 0, 0), "the number field's place, inside the row")
    }

    // MARK: The palette row

    /// Harmony: 2 chips, a short line down, 3 chips; the chips are plain
    /// buttons whose label stretches, so they share the width.
    func testPlainButtonsShareTheRowAndAFramedDividerIsVertical() throws {
        try show(HStack(spacing: 6) {
            Button(action: {}) { Color.red.frame(height: 26) }.buttonStyle(.plain)
            Button(action: {}) { Color.green.frame(height: 26) }.buttonStyle(.plain)
            Divider().frame(height: 21)
            Button(action: {}) { Color.blue.frame(height: 26) }.buttonStyle(.plain)
        }.frame(width: 300))
        let views = studioDescendants(root)
        let buttons = views.filter { hostedNodeKind(of: $0) == .button }
        XCTAssertEqual(buttons.count, 3)
        let widths = buttons.map { b -> Int32 in var r = RECT(); GetWindowRect(b, &r); return r.right - r.left }
        XCTAssertEqual(widths.count, 3)
        // 300 - 3 x 6 - the divider's few pixels, in three.
        for w in widths { XCTAssertGreaterThan(w, 85, "\(widths)"); XCTAssertEqual(w, widths[0], accuracy: 1, "\(widths)") }
        assertColor(40, 13, (255, 0, 0), "the first chip's color fills it")
        let divider = try XCTUnwrap(views.first { isDividerHwnd($0) })
        var r = RECT()
        GetWindowRect(divider, &r)
        XCTAssertLessThan(r.right - r.left, 4, "across")
        XCTAssertEqual(r.bottom - r.top, 21, accuracy: 1, "down, as tall as its frame")
    }

    // MARK: Track handles

    /// A round white handle with a shadow, moved along its track: round on
    /// the dark window, where the offset puts it.
    func testAShadowedHandleIsRoundWhereItsOffsetPutsIt() throws {
        try show(ZStack(alignment: .leading) {
            Color.clear.frame(width: 200, height: 24)
            Circle().fill(Color.white).frame(width: 12, height: 12)
                .shadow(color: Color.black.opacity(0.35), radius: 1.5, x: 0, y: 0.5)
                .offset(x: 100)
        })
        assertColor(106, 12, (255, 255, 255), "the handle's middle")
        assertColor(101, 7, dark, "outside the circle, at its box's corner", tolerance: 30)
        assertColor(6, 12, dark, "not at the start")
    }

    /// The handle's offset comes from the reader's size: it follows the
    /// size the reader gets, not the one it was first built with.
    func testAHandleFollowsTheSizeItsReaderGets() throws {
        try show(HStack(spacing: 0) {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Color.clear
                    Circle().fill(Color.white).frame(width: 12, height: 12)
                        .shadow(color: Color.black.opacity(0.35), radius: 1.5, x: 0, y: 0.5)
                        .offset(x: proxy.size.width - 12)
                }
            }
            .frame(height: 24)
            Color.red.frame(width: 100, height: 24)
        }.frame(width: 300))
        assertColor(194, 12, (255, 255, 255), "the handle, at the reader's end")
        assertColor(230, 12, (255, 0, 0), "the red beside it, not the handle")
    }

    /// A rebuild lays the new tree out hidden first: the reader must not
    /// take the sizes it passes through there for new ones, and rebuild
    /// again, and again.
    func testAGeometryReaderSettles() throws {
        let builds = ReaderBuilds()
        // In a view with its own state, as Color Studio is: its host
        // rebuilds it by itself.
        try show(ReaderRow(builds: builds))
        let settled = builds.count
        for _ in 0..<20 { pump(); Sleep(10) }
        XCTAssertEqual(builds.count, settled, "it keeps building")
        XCTAssertLessThanOrEqual(settled, 16)
    }

    /// A press on a track's handle, which is lifted into a window of its
    /// own by its shadow and offset, is a press on the track: it drags.
    func testAPressOnALiftedHandleDragsTheTrack() throws {
        let seen = ReaderBuilds()
        try show(ZStack(alignment: .leading) {
            Color.gray.frame(width: 200, height: 10)
            Circle().fill(Color.white).frame(width: 12, height: 12)
                .shadow(color: Color.black.opacity(0.45), radius: 1.5, y: 1)
                .offset(x: 100)
        }
        .frame(height: 24)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { seen.count = Int($0.location.x) }))
        // What Windows sends a click at the handle's middle to.
        var screen = POINT(x: 106, y: 12)
        ClientToScreen(window, &screen)
        let hit = try XCTUnwrap(WindowFromPoint(screen))
        var client = screen
        ScreenToClient(hit, &client)
        let lp = LPARAM(UInt16(bitPattern: Int16(client.x))) | (LPARAM(UInt16(bitPattern: Int16(client.y))) << 16)
        SendMessageW(hit, UINT(WM_LBUTTONDOWN), WPARAM(MK_LBUTTON), lp)
        pump()
        XCTAssertEqual(seen.count, 106, "the press is on the track, at the handle")
        let captured = GetCapture() ?? hit
        var to = POINT(x: 150, y: 12)
        ClientToScreen(window, &to)
        ScreenToClient(captured, &to)
        let lp2 = LPARAM(UInt16(bitPattern: Int16(to.x))) | (LPARAM(UInt16(bitPattern: Int16(to.y))) << 16)
        SendMessageW(captured, UINT(WM_MOUSEMOVE), WPARAM(MK_LBUTTON), lp2)
        SendMessageW(GetCapture() ?? captured, UINT(WM_LBUTTONUP), 0, lp2)
        pump()
        XCTAssertEqual(seen.count, 150, "and it follows the pointer")
    }

    // MARK: Alpha

    /// A translucent color over a checkerboard, as a swatch at 50%: the
    /// checkerboard shows through, light and dark squares differ.
    func testATranslucentColorShowsTheCheckerboardBeneath() throws {
        try showRedOverChecks()
        let light = pixel(2, 2), dark = pixel(7, 2)
        XCTAssertEqual(light.0, 255, accuracy: 4, "red over white: \(light)")
        XCTAssertEqual(light.1, 128, accuracy: 6, "half of white: \(light)")
        XCTAssertEqual(dark.1, 77, accuracy: 6, "half of the gray: \(dark)")
    }

    /// In an app without layered child windows (linked without the
    /// Windows 8 subsystem), it stays translucent, blended over the
    /// backdrop as before: never the color at full strength.
    func testWithoutLayeredChildrenATranslucentColorStaysTranslucent() throws {
        let saved = layeredChildrenProbe
        layeredChildrenProbe = false
        defer { layeredChildrenProbe = saved }
        try showRedOverChecks()
        let c = pixel(2, 2)
        // Red at 50% over the dark window: (140, 13, 13), not (255, 0, 0).
        XCTAssertEqual(c.0, 140, accuracy: 6, "\(c)")
        XCTAssertEqual(c.1, 13, accuracy: 6, "\(c)")
    }

    private func showRedOverChecks() throws {
        try show(Color.red.opacity(0.5)
            .background(Canvas { context, size in
                for y in stride(from: 0, to: Int(size.height), by: 5) {
                    for x in stride(from: 0, to: Int(size.width), by: 5) {
                        let light = ((x + y) / 5).isMultiple(of: 2)
                        context.fill(Path(CGRect(x: x, y: y, width: 5, height: 5)),
                                     with: .color(light ? Color.white : Color(white: 0.6)))
                    }
                }
            })
            .frame(width: 40, height: 40))
    }

    /// In a row, inside anything but a plain wrapper (a ZStack, a lazy
    /// stack, a button's label), a Divider is a line across again.
    func testADividerInsideAZStackLazyStackOrButtonInARowIsAcross() throws {
        func dividerSize(_ inner: some View) throws -> (Int32, Int32) {
            try show(HStack { Color.red.frame(width: 20, height: 40); inner.frame(width: 100, height: 40) })
            let divider = try XCTUnwrap(studioDescendants(root).first { isDividerHwnd($0) })
            var r = RECT()
            GetWindowRect(divider, &r)
            let size = (r.right - r.left, r.bottom - r.top)
            DestroyWindow(root)
            return size
        }
        let inZStack = try dividerSize(ZStack { Divider() })
        XCTAssertGreaterThan(inZStack.0, inZStack.1, "in a ZStack: \(inZStack)")
        let inLazy = try dividerSize(LazyVStack { Divider() })
        XCTAssertGreaterThan(inLazy.0, inLazy.1, "in a LazyVStack: \(inLazy)")
        let inButton = try dividerSize(Button(action: {}) { Divider() }.buttonStyle(.plain))
        XCTAssertGreaterThan(inButton.0, inButton.1, "in a button's label: \(inButton)")
        let inFrame = try dividerSize(Divider().padding(2))
        XCTAssertLessThan(inFrame.0, inFrame.1, "in a padding, still down the row: \(inFrame)")
    }

    // MARK: Translucent gradients

    /// The alpha track: a gradient from clear to blue over a checkerboard
    /// shows the checkerboard at its clear end and blue at the other.
    func testATranslucentGradientShowsTheCheckerboardBeneath() throws {
        try showGradientOverChecks()
        let light = pixel(2, 2), dark = pixel(7, 2)
        XCTAssertGreaterThan(light.0, 200, "white check at the clear end: \(light)")
        XCTAssertEqual(dark.0, 77, accuracy: 12, "gray check at the clear end: \(dark)")
        let end = pixel(97, 2)
        XCTAssertLessThan(end.0, 30, "blue at the other end: \(end)")
        XCTAssertGreaterThan(end.2, 220, "blue at the other end: \(end)")
    }

    /// Without layered child windows it's blended over the background
    /// around it, as before: the clear end is the dark window.
    func testWithoutLayeredChildrenATranslucentGradientIsOverTheBackground() throws {
        let saved = layeredChildrenProbe
        layeredChildrenProbe = false
        defer { layeredChildrenProbe = saved }
        try showGradientOverChecks()
        let c = pixel(2, 2)
        XCTAssertLessThan(c.0, 40, "\(c)")
    }

    private func showGradientOverChecks() throws {
        try show(LinearGradient(colors: [Color.blue.opacity(0), Color.blue], startPoint: .leading, endPoint: .trailing)
            .background(Canvas { context, size in
                for y in 0..<Int(size.height / 5) + 1 {
                    for x in 0..<Int(size.width / 5) + 1 {
                        let light = (x + y) % 2 == 0
                        context.fill(Path(CGRect(x: Double(x * 5), y: Double(y * 5), width: 5, height: 5)),
                                     with: .color(light ? .white : Color(white: 0.3)))
                    }
                }
            })
            .frame(width: 100, height: 10))
    }

    // MARK: Regions

    /// An outline's region is made in one call from its rows: it covers
    /// exactly those rectangles.
    func testARegionOfRectangles() throws {
        let rects = [RECT(left: 2, top: 0, right: 8, bottom: 1), RECT(left: 0, top: 1, right: 3, bottom: 2),
                     RECT(left: 7, top: 1, right: 10, bottom: 2)]
        let region = try XCTUnwrap(win32Region(of: rects, width: 10, height: 2))
        defer { DeleteObject(region) }
        XCTAssertTrue(PtInRegion(region, 2, 0))
        XCTAssertTrue(PtInRegion(region, 7, 0))
        XCTAssertFalse(PtInRegion(region, 1, 0))
        XCTAssertTrue(PtInRegion(region, 0, 1))
        XCTAssertFalse(PtInRegion(region, 5, 1), "the hole")
        XCTAssertTrue(PtInRegion(region, 9, 1))
        let empty = try XCTUnwrap(win32Region(of: [], width: 10, height: 2))
        defer { DeleteObject(empty) }
        var box = RECT()
        XCTAssertEqual(GetRgnBox(empty, &box), Int32(NULLREGION))
    }

    /// An outline placed again at the same size gets the same region.
    func testAnOutlinePlacedAgainKeepsItsRegion() throws {
        try show(Color.blue.frame(width: 60, height: 40)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white, lineWidth: 2)))
        let before = (pixel(1, 1), pixel(30, 1), pixel(30, 20))
        // Lay out again: the outline window is placed again at its size.
        var r = RECT()
        GetClientRect(root, &r)
        SetWindowPos(root, nil, 0, 0, r.right + 1, r.bottom, UINT(SWP_NOMOVE | SWP_NOZORDER))
        SetWindowPos(root, nil, 0, 0, r.right, r.bottom, UINT(SWP_NOMOVE | SWP_NOZORDER))
        pump()
        XCTAssertEqual(before.0.2, pixel(1, 1).2, accuracy: 8, "corner")
        XCTAssertEqual(before.1.0, pixel(30, 1).0, accuracy: 8, "outline")
        XCTAssertEqual(before.2.2, pixel(30, 20).2, accuracy: 8, "inside")
    }

    // MARK: Brushes

    /// A backdrop that keeps changing color: the brushes for it don't pile
    /// up in GDI.
    func testBrushesForChangingColorsDontPileUp() {
        let brushes = Win32RecentBrushes(capacity: 8)
        var last: HBRUSH?
        for i in 0..<500 { last = brushes.brush(win32_RGB(UInt8(i % 256), UInt8(i / 256), 7)) }
        XCTAssertEqual(brushes.brush(win32_RGB(243, 1, 7)), last, "the newest is kept")
        // GDI keeps a few freed solid brushes for reuse: after a first
        // round, the count stays flat however many colors come.
        let before = GetGuiResources(GetCurrentProcess(), DWORD(GR_GDIOBJECTS))
        for i in 0..<5000 { _ = brushes.brush(win32_RGB(UInt8(i % 256), UInt8((i / 256) % 256), 9)) }
        let after = GetGuiResources(GetCurrentProcess(), DWORD(GR_GDIOBJECTS))
        XCTAssertEqual(brushes.count, 8)
        XCTAssertLessThanOrEqual(Int(after) - Int(before), 2, "GDI objects \(before) -> \(after)")
        XCTAssertEqual(win32SlotBrushes.capacity, 8)
        XCTAssertEqual(win32PlainEditBrushes.capacity, 8)
    }

    // MARK: Text fields

    /// A number field: plain, on a faint box over the dark window, in the
    /// color set around it, centered.
    func testAPlainFieldDrawsOnWhatIsBehindInTheColorAround() throws {
        try show(TextField("hue", text: .constant("888")).textFieldStyle(.plain)
            .multilineTextAlignment(.center)
            .frame(width: 48, height: 22)
            .background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 4)))
        // 26 + (255 - 26) x 0.045
        assertColor(2, 11, (36, 36, 36), "the faint box, blended over the window")
        let edit = try XCTUnwrap(studioDescendants(root).first { studioClassName($0) == "Edit" })
        var rect = RECT()
        GetWindowRect(edit, &rect)
        var lit: [Int32] = []
        var darkest = 255
        // Three lines through the glyphs (GetPixel is slow).
        for y in [(rect.bottom - rect.top) / 2 - 2, (rect.bottom - rect.top) / 2, (rect.bottom - rect.top) / 2 + 2] {
            for x in 0..<(rect.right - rect.left) {
                var p = POINT(x: rect.left + x, y: rect.top + y)
                ScreenToClient(window, &p)
                let c = pixel(p.x, p.y)
                darkest = min(darkest, c.0)
                if c.0 > 150 { lit.append(p.x) }
            }
        }
        XCTAssertGreaterThan(darkest, 20, "no white box, nothing black")
        XCTAssertFalse(lit.isEmpty, "the text in the light color around")
        if let low = lit.min(), let high = lit.max() {
            XCTAssertEqual(Double(low + high) / 2, 24, accuracy: 4, "centered: \(low)...\(high)")
        }
    }

    // MARK: What is behind a Direct2D view

    /// The hue ring's Canvas: around what it draws, the background.
    func testACanvasShowsTheBackgroundBehindIt() throws {
        try show(Canvas { context, _ in
            context.fill(Path(CGRect(x: 10, y: 10, width: 10, height: 10)), with: .color(.red))
        }.frame(width: 34, height: 34))
        assertColor(1, 1, dark, "the canvas's corner")
        assertColor(15, 15, (255, 0, 0), "what it draws")
    }

    /// A track's round handle.
    func testAShapeShowsTheBackgroundAroundIt() throws {
        try show(Circle().fill(.red).frame(width: 34, height: 34))
        assertColor(1, 1, dark, "outside the circle")
        assertColor(17, 17, (255, 0, 0), "the circle")
    }

    /// A chip: a color clipped round, with an outline over it.
    func testAnOutlineOverAClippedColorLeavesItsCorners() throws {
        try show(Color.blue
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(.white.opacity(0.15), lineWidth: 0.75))
            .frame(width: 34, height: 34))
        assertColor(1, 1, dark, "outside the corner")
        assertColor(17, 17, (0, 0, 255), "the color under the outline")
        assertColor(3, 17, (0, 0, 255), "the color near the edge, inside the outline")
        assertColor(17, 3, (0, 0, 255), "the color near the top")
    }
}

private let studioRootProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
    if uMsg == WM_SWIFTUI_REBUILD {
        let ptr = UnsafeMutableRawPointer(bitPattern: Int(lParam))!
        Unmanaged<Win32ViewHost>.fromOpaque(ptr).takeRetainedValue().rebuild()
        return 0
    }
    if uMsg == WM_SWIFTUI_INVOKE {
        dispatchInvoke(lParam: lParam)
        return 0
    }
    return DefSubclassProc(hwnd, uMsg, wParam, lParam)
}

private func pump() {
    var msg = MSG()
    let start = GetTickCount()
    repeat {
        while PeekMessageW(&msg, nil, 0, 0, UINT(PM_REMOVE)) {
            TranslateMessage(&msg)
            DispatchMessageW(&msg)
        }
        Sleep(1)
    } while GetTickCount() - start < 30
}

private func studioDescendants(_ hwnd: HWND) -> [HWND] {
    var result: [HWND] = []
    var child = GetWindow(hwnd, UINT(GW_CHILD))
    while let c = child {
        result.append(c)
        result += studioDescendants(c)
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
    return result
}

private func studioClassName(_ hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 64)
    GetClassNameW(hwnd, &buffer, 64)
    return String(decodingCString: buffer, as: UTF16.self)
}

private func studioWindowText(_ hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 64)
    GetWindowTextW(hwnd, &buffer, 64)
    return String(decodingCString: buffer, as: UTF16.self)
}

private final class ReaderBuilds {
    var count = 0
}

private struct ReaderRow: View {
    let builds: ReaderBuilds
    @State private var value = 0.5

    var body: some View {
        VStack(spacing: 3) {
            ForEach(0..<4) { row in
                HStack(spacing: 10) {
                    Text("H").frame(width: 12)
                    GeometryReader { proxy in
                        let _ = builds.count += 1
                        ZStack(alignment: .leading) {
                            Color.blue.frame(width: proxy.size.width - 10, height: 10)
                                .clipShape(Capsule())
                                .padding(.horizontal, 5)
                            Circle().fill(Color.white).frame(width: 12, height: 12)
                                .shadow(color: Color.black.opacity(0.45), radius: 1.5, y: 1)
                                .offset(x: (proxy.size.width - 10) * value - 1)
                        }
                        .frame(height: proxy.size.height)
                    }
                    .frame(height: 24)
                    TextField("", text: .constant("206")).textFieldStyle(.plain).frame(width: 48)
                }
            }
        }
        .padding(16)
    }
}

// MARK: - A slider in a GeometryReader at the first touch

/// Which of two GeometryReaders the track is in: changing it replaces it.
final class ReaderSwap: SwiftOpenUI.ObservableObject {
    @SwiftOpenUI.Published var second = false
}

/// A Color Studio slider: a track sized by a GeometryReader, in a frame of
/// fixed height, dragged anywhere on it.
private struct ReaderSlider: View {
    @ObservedObject var swap: ReaderSwap
    let seen: ReaderBuilds
    var body: some View {
        VStack(spacing: 0) {
            if swap.second {
                GeometryReader { proxy in track(proxy.size.width) }
            } else {
                GeometryReader { proxy in track(proxy.size.width) }
            }
        }
        .frame(width: 200, height: 24)
    }

    private func track(_ width: Double) -> some View {
        Capsule().fill(Color.gray).frame(width: width, height: 10)
            .frame(height: 24)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { seen.count = Int($0.location.x) })
    }
}

extension Win32ColorStudioTests {
    /// On GTK4 a slider's content in a GeometryReader came later than the
    /// frame around it, and ignored the pointer until a rebuild. Here the
    /// first press right after the window is shown drags it, and the first
    /// press after the GeometryReader was replaced.
    func testASliderInAGeometryReaderTakesTheFirstPress() throws {
        let swap = ReaderSwap(), seen = ReaderBuilds()
        try show(ReaderSlider(swap: swap, seen: seen))
        try drag(from: 60, to: 120, y: 12)
        XCTAssertEqual(seen.count, 120, "the first drag after the window is shown")

        seen.count = 0
        swap.second = true
        pump()
        try drag(from: 40, to: 90, y: 12)
        XCTAssertEqual(seen.count, 90, "the first drag after the GeometryReader was replaced")
    }

    /// A press where Windows sends it, a move, and a release.
    private func drag(from x0: Int32, to x1: Int32, y: Int32) throws {
        var screen = POINT(x: x0, y: y)
        ClientToScreen(window, &screen)
        let hit = try XCTUnwrap(WindowFromPoint(screen))
        var client = screen
        ScreenToClient(hit, &client)
        let lp = LPARAM(UInt16(bitPattern: Int16(client.x))) | (LPARAM(UInt16(bitPattern: Int16(client.y))) << 16)
        SendMessageW(hit, UINT(WM_LBUTTONDOWN), WPARAM(MK_LBUTTON), lp)
        let captured = GetCapture() ?? hit
        var to = POINT(x: x1, y: y)
        ClientToScreen(window, &to)
        ScreenToClient(captured, &to)
        let lp2 = LPARAM(UInt16(bitPattern: Int16(to.x))) | (LPARAM(UInt16(bitPattern: Int16(to.y))) << 16)
        SendMessageW(captured, UINT(WM_MOUSEMOVE), WPARAM(MK_LBUTTON), lp2)
        SendMessageW(GetCapture() ?? captured, UINT(WM_LBUTTONUP), 0, lp2)
        pump()
    }
}
