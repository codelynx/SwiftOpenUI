import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

/// SimplePaint's shape on Win32: icons beside a Canvas whose draw closure
/// reads `@State` at draw time, and a drag that appends to it. Strokes must
/// show while dragging, not only after another update (GTK: #109).
final class Win32CanvasDragRedrawTests: XCTestCase {
    private var window: HWND!

    override func setUp() {
        super.setUp()
        let hi = GetModuleHandleW(nil)!
        window = CreateWindowExW(0, Array("STATIC".utf16) + [0], nil, DWORD(WS_OVERLAPPEDWINDOW),
                                 0, 0, 800, 600, nil, nil, hi, nil)
        PaintLike.reset()
    }

    override func tearDown() {
        DestroyWindow(window)
        super.tearDown()
    }

    func testCanvasNextToAnImageRedrawsDuringADrag() throws {
        let hi = GetModuleHandleW(nil)!
        let root = try XCTUnwrap(winRenderView(WindowContent(content: PaintLike()),
                                               in: RenderContext(parent: window, hInstance: hi)))
        SetWindowPos(root, nil, 0, 0, 600, 400, UINT(SWP_NOZORDER))
        ShowWindow(window, SW_SHOWNOACTIVATE)
        pump()

        let canvas = try XCTUnwrap(canvasHWND(in: root), "no canvas")
        func lp(_ x: Int16, _ y: Int16) -> LPARAM { LPARAM(UInt16(bitPattern: x)) | (LPARAM(UInt16(bitPattern: y)) << 16) }
        // The drag modifier subclasses the view it wraps: the canvas itself.
        let target = canvas

        SendMessageW(target, UINT(WM_LBUTTONDOWN), WPARAM(MK_LBUTTON), lp(10, 10))
        for n in 1...3 {
            SendMessageW(target, UINT(WM_MOUSEMOVE), WPARAM(MK_LBUTTON), lp(Int16(10 + n * 10), 10))
            // No explicit redraw: the paint must come from the drag itself.
            pump()
            XCTAssertEqual(canvasHWND(in: root), canvas, "canvas rebuilt mid-drag at update \(n)")
            XCTAssertEqual(PaintLike.pointsAppended, n, "the drag reached the model at update \(n)")
            XCTAssertEqual(PaintLike.lastDrawnPoints, n,
                           "the canvas drew \(PaintLike.lastDrawnPoints) points at update \(n)")
        }
        SendMessageW(target, UINT(WM_LBUTTONUP), 0, lp(40, 10))
        pump()
    }

    /// A mouse move without the left button isn't a drag step. Windows
    /// sends one, at the real cursor, when the drag takes the mouse
    /// capture; counted as a step, it added a point (#392).
    func testAMoveWithoutTheButtonIsNotADragStep() throws {
        let hi = GetModuleHandleW(nil)!
        let root = try XCTUnwrap(winRenderView(WindowContent(content: PaintLike()),
                                               in: RenderContext(parent: window, hInstance: hi)))
        SetWindowPos(root, nil, 0, 0, 600, 400, UINT(SWP_NOZORDER))
        ShowWindow(window, SW_SHOWNOACTIVATE)
        pump()
        let canvas = try XCTUnwrap(canvasHWND(in: root), "no canvas")
        func lp(_ x: Int16, _ y: Int16) -> LPARAM { LPARAM(UInt16(bitPattern: x)) | (LPARAM(UInt16(bitPattern: y)) << 16) }

        SendMessageW(canvas, UINT(WM_LBUTTONDOWN), WPARAM(MK_LBUTTON), lp(10, 10))
        SendMessageW(canvas, UINT(WM_MOUSEMOVE), 0, lp(200, 150))
        pump()
        XCTAssertEqual(PaintLike.pointsAppended, 0, "a buttonless move doesn't reach the drag")
        SendMessageW(canvas, UINT(WM_MOUSEMOVE), WPARAM(MK_LBUTTON), lp(30, 10))
        pump()
        XCTAssertEqual(PaintLike.pointsAppended, 1, "a real drag step still does")
        SendMessageW(canvas, UINT(WM_LBUTTONUP), 0, lp(30, 10))
        pump()
    }
}

// MARK: - Fixture

private struct PaintLike: View {
    nonisolated(unsafe) static var lastDrawnPoints = -1
    nonisolated(unsafe) static var pointsAppended = 0
    static func reset() { lastDrawnPoints = -1; pointsAppended = 0 }

    @State var points: [Double] = []

    var body: some View {
        HStack(spacing: 0) {
            VStack {
                Image(systemName: "pencil")
                Image(systemName: "eraser")
            }
            Canvas(width: 200, height: 100) { _, _, _ in
                // Read at draw time, as SimplePaint does.
                PaintLike.lastDrawnPoints = points.count
            }
            .onDrag(minimumDistance: 1, onChanged: { value in
                points.append(value.location.x)
                PaintLike.pointsAppended = points.count
            })
        }
    }
}

// MARK: - Helpers

/// Window content as an app has it, top-leading in a stretched root.
private struct WindowContent<Content: View>: View {
    let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
            Spacer()
        }
    }
}

private func pump() {
    var msg = MSG()
    for _ in 0..<5 {
        while PeekMessageW(&msg, nil, 0, 0, UINT(PM_REMOVE)) {
            TranslateMessage(&msg)
            DispatchMessageW(&msg)
        }
        Sleep(2)
    }
}

private func descendants(of parent: HWND) -> [HWND] {
    var result: [HWND] = []
    var child = GetWindow(parent, UINT(GW_CHILD))
    while let c = child {
        result.append(c)
        result.append(contentsOf: descendants(of: c))
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
    return result
}

/// The canvas: the largest D2D surface (the icons are smaller ones).
private func canvasHWND(in root: HWND) -> HWND? {
    func cls(_ h: HWND) -> String {
        var b = [WCHAR](repeating: 0, count: 64); GetClassNameW(h, &b, 64)
        return String(decodingCString: b, as: UTF16.self)
    }
    func area(_ h: HWND) -> Int32 { var r = RECT(); GetWindowRect(h, &r); return (r.right - r.left) * (r.bottom - r.top) }
    return descendants(of: root).filter { cls($0) == "SwiftUID2DSurface" }.max { area($0) < area($1) }
}
