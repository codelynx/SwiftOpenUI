import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

/// A gesture inside another: the inner one gets the press, the outer one
/// gets it elsewhere. Each press goes to the window Windows finds under the
/// point (WindowFromPoint), as a real one does.
final class Win32NestedGestureTests: XCTestCase {
    private var window: HWND!
    private var root: HWND!

    override func setUp() {
        super.setUp()
        let hi = GetModuleHandleW(nil)!
        window = CreateWindowExW(DWORD(WS_EX_TOPMOST), Array("STATIC".utf16) + [0], nil,
                                 DWORD(WS_POPUP), 40, 40, 300, 400, nil, nil, hi, nil)
        SetWindowSubclass(window, nestedRootProc, 97, 0)
    }

    override func tearDown() {
        if GetCapture() != nil { ReleaseCapture() }
        DestroyWindow(window)
        pump()
        super.tearDown()
    }

    /// `view` at the top left of the window.
    private func show(_ view: some View, width: Int32 = 300, height: Int32 = 400) throws {
        let hi = GetModuleHandleW(nil)!
        root = try XCTUnwrap(winRenderRootView(
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) { view; Spacer(minLength: 0) }
                Spacer(minLength: 0)
            }
            .frame(width: Double(width), height: Double(height)),
            in: RenderContext(parent: window, hInstance: hi)))
        SetWindowPos(window, HWND(bitPattern: -1), 40, 40, width, height, UINT(SWP_NOACTIVATE))
        SetWindowPos(root, nil, 0, 0, width, height, UINT(SWP_NOZORDER))
        ShowWindow(window, SW_SHOWNOACTIVATE)
        for _ in 0..<4 { pump() }
    }

    /// A click at `x`, `y` of the window, on the window Windows finds there.
    private func click(_ x: Int32, _ y: Int32, file: StaticString = #filePath, line: UInt = #line) {
        var screen = POINT(x: x, y: y)
        ClientToScreen(window, &screen)
        guard let hit = WindowFromPoint(screen) else { return XCTFail("no window at \(x),\(y)", file: file, line: line) }
        var client = screen
        ScreenToClient(hit, &client)
        let lp = LPARAM(UInt16(bitPattern: Int16(client.x))) | (LPARAM(UInt16(bitPattern: Int16(client.y))) << 16)
        SendMessageW(hit, UINT(WM_LBUTTONDOWN), WPARAM(MK_LBUTTON), lp)
        let up = GetCapture() ?? hit
        var upClient = screen
        ScreenToClient(up, &upClient)
        let lp2 = LPARAM(UInt16(bitPattern: Int16(upClient.x))) | (LPARAM(UInt16(bitPattern: Int16(upClient.y))) << 16)
        SendMessageW(up, UINT(WM_LBUTTONUP), 0, lp2)
        pump()
        // Two clicks on one view must not make a double click.
        Sleep(UInt32(GetDoubleClickTime()) + 20)
    }

    /// A press at `x`, `y` and the long-press timer delivered to the window
    /// that took the capture (as Win32RenderTests does, #251), then a release.
    private func longPress(_ x: Int32, _ y: Int32, file: StaticString = #filePath, line: UInt = #line) {
        var screen = POINT(x: x, y: y)
        ClientToScreen(window, &screen)
        guard let hit = WindowFromPoint(screen) else { return XCTFail("no window at \(x),\(y)", file: file, line: line) }
        var client = screen
        ScreenToClient(hit, &client)
        let lp = LPARAM(UInt16(bitPattern: Int16(client.x))) | (LPARAM(UInt16(bitPattern: Int16(client.y))) << 16)
        SendMessageW(hit, UINT(WM_LBUTTONDOWN), WPARAM(MK_LBUTTON), lp)
        if let captured = GetCapture() {
            SendMessageW(captured, UINT(WM_TIMER), WPARAM(longPressTimerID), 0)
        }
        SendMessageW(GetCapture() ?? hit, UINT(WM_LBUTTONUP), 0, lp)
        if GetCapture() != nil { ReleaseCapture() }
        pump()
    }

    // MARK: - A gesture in a gesture

    func testAnInnerTapGetsTheClickAndTheOuterOneElsewhere() throws {
        let hits = Hits()
        try show(VStack(spacing: 0) {
            Color.red.frame(width: 60, height: 40).onTapGesture { hits.log.append("inner") }
            Color.blue.frame(width: 60, height: 40)
        }.onTapGesture { hits.log.append("outer") })
        click(30, 20)
        click(30, 60)
        XCTAssertEqual(hits.log, ["inner", "outer"])
    }

    func testAnInnerLongPressGetsThePressAndTheOuterOneElsewhere() throws {
        let hits = Hits()
        try show(VStack(spacing: 0) {
            Color.red.frame(width: 60, height: 40).onLongPressGesture { hits.log.append("inner") }
            Color.blue.frame(width: 60, height: 40)
        }.onLongPressGesture { hits.log.append("outer") })
        longPress(30, 20)
        longPress(30, 60)
        XCTAssertEqual(hits.log, ["inner", "outer"])
    }

    // MARK: - A gesture around overlapping views

    /// The Spacer on top has nothing to hit, though a gesture from around
    /// the ZStack is on it too: the button beneath gets the click.
    private func aroundOverlap(_ wrap: (AnyView) -> AnyView, hits: Hits) throws {
        try show(wrap(AnyView(ZStack {
            Button("A") { hits.log.append("button") }.frame(width: 100, height: 60)
            VStack(spacing: 0) { Spacer(); Text("B") }
        }.frame(width: 120, height: 120))))
        click(60, 60)   // the middle of the button
    }

    func testATapAroundOverlappingViewsLeavesTheButtonItsClick() throws {
        let hits = Hits()
        try aroundOverlap({ AnyView($0.onTapGesture { hits.log.append("outer") }) }, hits: hits)
        XCTAssertEqual(hits.log, ["button"])
    }

    func testALongPressAroundOverlappingViewsLeavesTheButtonItsClick() throws {
        let hits = Hits()
        try aroundOverlap({ AnyView($0.onLongPressGesture { hits.log.append("outer") }) }, hits: hits)
        XCTAssertEqual(hits.log, ["button"])
    }

    func testADragAroundOverlappingViewsLeavesTheButtonItsClick() throws {
        let hits = Hits()
        try aroundOverlap({ AnyView($0.gesture(DragGesture().onChanged { _ in hits.log.append("outer") })) },
                          hits: hits)
        XCTAssertEqual(hits.log, ["button"])
    }
}

private final class Hits {
    var log: [String] = []
}

private let nestedRootProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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
