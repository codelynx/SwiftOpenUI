import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

/// Where views overlap, the one drawn on top gets the click: each click
/// goes to the window Windows finds under the point (WindowFromPoint), as
/// a real one does.
final class Win32OverlapClickTests: XCTestCase {
    private var window: HWND!
    private var root: HWND!

    override func setUp() {
        super.setUp()
        let hi = GetModuleHandleW(nil)!
        window = CreateWindowExW(DWORD(WS_EX_TOPMOST), Array("STATIC".utf16) + [0], nil,
                                 DWORD(WS_POPUP), 40, 40, 300, 400, nil, nil, hi, nil)
        SetWindowSubclass(window, overlapRootProc, 97, 0)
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

    // MARK: - ZStack

    func testAButtonOverAColorGetsTheClickAndTheColorBesideIt() throws {
        let hits = Hits()
        try show(ZStack {
            Color.blue.onTapGesture { hits.log.append("color") }
            Button("Go") { hits.log.append("button") }
        }.frame(width: 200, height: 100))
        click(100, 50)
        XCTAssertEqual(hits.log, ["button"])
        click(10, 10)
        XCTAssertEqual(hits.log, ["button", "color"])
    }

    func testTheUpperOfTwoTappableViewsGetsTheClick() throws {
        let hits = Hits()
        try show(ZStack {
            Color.red.frame(width: 100, height: 100).onTapGesture { hits.log.append("lower") }
            Color.green.frame(width: 60, height: 60).onTapGesture { hits.log.append("upper") }
        })
        click(50, 50)
        click(5, 5)
        XCTAssertEqual(hits.log, ["upper", "lower"])
    }

    // MARK: - Nothing to hit on top

    func testASpacerOnTopLeavesTheClickToTheViewBeneath() throws {
        let hits = Hits()
        try show(ZStack {
            Color.red.onTapGesture { hits.log.append("lower") }
            VStack(spacing: 0) { Spacer(); Text("Bottom") }
        }.frame(width: 120, height: 120))
        click(60, 20)
        XCTAssertEqual(hits.log, ["lower"])
    }

    func testAHiddenViewOnTopLeavesTheClickToTheViewBeneath() throws {
        let hits = Hits()
        try show(ZStack {
            Color.red.onTapGesture { hits.log.append("lower") }
            Color.green.onTapGesture { hits.log.append("hidden") }.hidden()
        }.frame(width: 120, height: 120))
        click(60, 60)
        XCTAssertEqual(hits.log, ["lower"])
    }

    func testTheInsideOfAnOutlineLeavesTheClickToTheViewBeneath() throws {
        let hits = Hits()
        try show(ZStack {
            Color.red.onTapGesture { hits.log.append("lower") }
            Circle().stroke(Color.white, lineWidth: 4).onTapGesture { hits.log.append("ring") }
        }.frame(width: 120, height: 120))
        click(60, 60)   // inside the ring
        click(60, 2)    // on the ring
        XCTAssertEqual(hits.log, ["lower", "ring"])
    }

    func testTheInsideOfAnOverlayOutlineLeavesTheClickToTheContent() throws {
        let hits = Hits()
        try show(Color.red.onTapGesture { hits.log.append("content") }
            .frame(width: 120, height: 80)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white, lineWidth: 3)))
        click(60, 40)
        XCTAssertEqual(hits.log, ["content"])
    }

    // MARK: - Background

    func testAGradientOverABackgroundViewGetsTheClickAtBothEnds() throws {
        let hits = Hits()
        try show(LinearGradient(colors: [Color.blue.opacity(0), Color.blue],
                                startPoint: .leading, endPoint: .trailing)
            .frame(width: 200, height: 40)
            .onTapGesture { hits.log.append("gradient") }
            .background(Color.red.onTapGesture { hits.log.append("background") }))
        click(4, 20)     // the clear end
        click(196, 20)   // the solid end
        XCTAssertEqual(hits.log, ["gradient", "gradient"])
    }

    func testTheEmptyPartOfTheContentLeavesTheClickToTheBackground() throws {
        let hits = Hits()
        try show(HStack(spacing: 0) {
            Text("A").frame(width: 30, height: 30).onTapGesture { hits.log.append("text") }
            Spacer()
        }
        .frame(width: 200, height: 30)
        .background(Color.red.onTapGesture { hits.log.append("background") }))
        click(15, 15)
        click(150, 15)
        XCTAssertEqual(hits.log, ["text", "background"])
    }

    // MARK: - Windows made later

    func testTheUpperViewKeepsTheClickAfterItRebuiltAlone() throws {
        let hits = Hits(), model = Flip()
        try show(ZStack {
            Color.red.onTapGesture { hits.log.append("lower") }
            FlipView(model: model, hits: hits)
        }.frame(width: 120, height: 120))
        click(60, 60)
        model.on.toggle()
        pump()
        click(60, 60)
        XCTAssertEqual(hits.log, ["upper off", "upper on"])
    }

    func testTheLowerViewGivesWayAfterItRebuiltAlone() throws {
        let hits = Hits(), model = Flip()
        try show(ZStack {
            FlipView(model: model, hits: hits)
            Color.green.frame(width: 40, height: 40).onTapGesture { hits.log.append("top") }
        }.frame(width: 120, height: 120))
        model.on.toggle()
        pump()
        click(60, 60)   // the green square on top
        click(25, 25)   // the lower view beside it
        XCTAssertEqual(hits.log, ["top", "upper on"])
    }

    // MARK: - Calculator

    func testCalculatorAddsSevenAndFive() throws {
        let model = CalcModel()
        try show(CalcPad(model: model))
        // Rows of 57 points from y = 60: 7 8 9 x / 4 5 6 - / 1 2 3 + / 0 . =
        click(28, 60 + 28)          // 7
        click(3 * 57 + 28, 2 * 57 + 60 + 28)   // +
        click(57 + 28, 57 + 60 + 28)           // 5
        click(3 * 57 + 28, 3 * 57 + 60 + 28)   // =
        XCTAssertEqual(model.display, "12")
    }
}

// MARK: - Views

private final class Hits {
    var log: [String] = []
}

final class Flip: SwiftOpenUI.ObservableObject {
    @SwiftOpenUI.Published var on = false
}

/// Rebuilds alone when `model` changes.
private struct FlipView: View {
    @ObservedObject var model: Flip
    let hits: Hits
    var body: some View {
        let state = model.on ? "on" : "off"
        return VStack(spacing: 0) {
            (model.on ? Color.orange : Color.yellow)
                .onTapGesture { hits.log.append("upper \(state)") }
        }
        .frame(width: 80, height: 80)
    }
}

final class CalcModel: SwiftOpenUI.ObservableObject {
    @SwiftOpenUI.Published var display = "0"
    var total = 0
    var pending: Character?
    var fresh = true

    func press(_ key: Character) {
        if let d = key.wholeNumberValue {
            display = fresh || display == "0" ? String(d) : display + String(d)
            fresh = false
            return
        }
        let value = Int(display) ?? 0
        switch pending {
        case "+": total += value
        case "-": total -= value
        case "x": total *= value
        default: total = value
        }
        pending = key == "=" ? nil : key
        display = String(total)
        fresh = true
    }
}

/// Calculator's layout: a black Color under the display and the keys.
private struct CalcPad: View {
    @ObservedObject var model: CalcModel
    var body: some View {
        ZStack {
            Color.black
            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    Text(model.display).foregroundColor(.white).padding(.horizontal, 12)
                }
                .frame(height: 60)
                Grid(horizontalSpacing: 1, verticalSpacing: 1) {
                    row("789x"); row("456-"); row("123+"); row("0.0=")
                }
            }
        }
        .frame(width: 227, height: 288)
    }

    private func row(_ keys: String) -> some View {
        GridRow {
            ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                Text(String(key))
                    .foregroundColor(.white)
                    .frame(width: 56, height: 56)
                    .background(Color(white: 0.2))
                    .onTapGesture { model.press(key) }
            }
        }
    }
}

private let overlapRootProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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
