import XCTest
import Foundation
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// `.clipShape` with a shape of its own clips to its real outline (#687):
// curves are followed, each subpath is a figure of its own (nonzero), a
// full circle made of an arc is a circle, and an empty path shows nothing.
// Measured by the pixels inside the window's region.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUILayeredTest".utf16) + [0]

private func testContext() -> RenderContext {
    if testWindow == nil {
        testHInstance = GetModuleHandleW(nil)!
        var wc = WNDCLASSEXW()
        wc.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
        wc.lpfnWndProc = DefWindowProcW
        wc.hInstance = testHInstance
        testClassName.withUnsafeBufferPointer { ptr in
            wc.lpszClassName = ptr.baseAddress!
            RegisterClassExW(&wc)
        }
        testWindow = testClassName.withUnsafeBufferPointer { ptr in
            CreateWindowExW(0, ptr.baseAddress!, nil, DWORD(WS_OVERLAPPEDWINDOW),
                            0, 0, 600, 400, nil, nil, testHInstance, nil)
        }
        SetWindowSubclass(testWindow, layeredTestProc, 687, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let layeredTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

/// Dispatches messages for `timeoutMs`; fails the test on a message that
/// keeps posting itself (a paint or refresh loop) instead of spinning.
private func pump(timeoutMs: DWORD = 30) {
    let start = GetTickCount()
    var msg = MSG()
    repeat {
        var seen: [String: Int] = [:], n = 0
        while PeekMessageW(&msg, nil, 0, 0, UINT(PM_REMOVE)) {
            n += 1
            seen["\(msg.hwnd.map { className(of: $0) } ?? "nil") 0x\(String(msg.message, radix: 16))", default: 0] += 1
            if n == 20000 {
                // A message that posts itself again: fail, don't hang.
                XCTFail("messages without end: " + seen.sorted { $0.value > $1.value }.prefix(4)
                    .map { "\($0.key)=\($0.value)" }.joined(separator: ", "))
                return
            }
            TranslateMessage(&msg)
            DispatchMessageW(&msg)
        }
        Sleep(1)
    } while (GetTickCount() - start) < timeoutMs
}

private func descendants(of hwnd: HWND) -> [HWND] {
    var result: [HWND] = []
    var child = GetWindow(hwnd, UINT(GW_CHILD))
    while let c = child {
        result.append(c)
        result += descendants(of: c)
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
    return result
}

private func className(of hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 64)
    guard GetClassNameW(hwnd, &buffer, Int32(buffer.count)) > 0 else { return "" }
    return String(decodingCString: buffer, as: UTF16.self)
}

/// The window's layered alpha (0...255), or nil if it isn't layered.
private func layeredAlpha(_ hwnd: HWND) -> Int? {
    guard win32_GetWindowLongPtrW(hwnd, GWL_EXSTYLE) & LONG_PTR(WS_EX_LAYERED) != 0 else { return nil }
    var alpha: BYTE = 0, flags: DWORD = 0
    guard GetLayeredWindowAttributes(hwnd, nil, &alpha, &flags) else { return nil }
    return Int(alpha)
}







/// A shape of its own (only clipped with here, never shown: the core's
/// Shape has no body of its own).
private struct ShapeOf: Shape {
    typealias Body = Never
    let make: (CGRect) -> Path
    func path(in rect: CGRect) -> Path { make(rect) }
    var body: Never { fatalError("only a clip shape") }
}

/// A full circle of radius 40 as one arc from 0 to 2π.
private let fullArc = ShapeOf { r in
    var p = Path()
    p.addArc(center: CGPoint(x: r.midX, y: r.midY), radius: 40, startAngle: 0, endAngle: 2 * .pi, clockwise: false)
    return p
}

/// A leaf of two cubic curves between (10, 50) and (90, 50).
private func leafPath() -> Path {
    var p = Path()
    p.move(to: CGPoint(x: 10, y: 50))
    p.addCurve(to: CGPoint(x: 90, y: 50), control1: CGPoint(x: 10, y: 0), control2: CGPoint(x: 90, y: 0))
    p.addCurve(to: CGPoint(x: 10, y: 50), control1: CGPoint(x: 90, y: 100), control2: CGPoint(x: 10, y: 100))
    p.closeSubpath()
    return p
}

private func square(_ p: inout Path, _ x: CGFloat, _ y: CGFloat, _ side: CGFloat) {
    p.move(to: CGPoint(x: x, y: y))
    p.addLine(to: CGPoint(x: x + side, y: y))
    p.addLine(to: CGPoint(x: x + side, y: y + side))
    p.addLine(to: CGPoint(x: x, y: y + side))
    p.closeSubpath()
}

/// The area of the leaf: the curves sampled finely, by the shoelace formula.
private func leafArea() -> Double {
    func cubic(_ p0: CGPoint, _ c1: CGPoint, _ c2: CGPoint, _ p1: CGPoint, _ t: Double) -> (Double, Double) {
        let u = 1 - t
        let x = u * u * u * p0.x + 3 * u * u * t * c1.x + 3 * u * t * t * c2.x + t * t * t * p1.x
        let y = u * u * u * p0.y + 3 * u * u * t * c1.y + 3 * u * t * t * c2.y + t * t * t * p1.y
        return (Double(x), Double(y))
    }
    var pts: [(Double, Double)] = []
    for i in 0..<400 { pts.append(cubic(CGPoint(x: 10, y: 50), CGPoint(x: 10, y: 0), CGPoint(x: 90, y: 0), CGPoint(x: 90, y: 50), Double(i) / 400)) }
    for i in 0..<400 { pts.append(cubic(CGPoint(x: 90, y: 50), CGPoint(x: 90, y: 100), CGPoint(x: 10, y: 100), CGPoint(x: 10, y: 50), Double(i) / 400)) }
    var a = 0.0
    for i in pts.indices { let (x0, y0) = pts[i], (x1, y1) = pts[(i + 1) % pts.count]; a += x0 * y1 - x1 * y0 }
    return abs(a) / 2
}

final class Win32ClipPathTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    private var scale: Double { dpiScaleFactor(for: testWindow) }

    /// The pixels inside the region of the window `shape` clips (a 100 ×
    /// 100 point red square), and a test for a point in points; nil
    /// pixels if the window has no region (it is not clipped).
    private func clip(_ shape: some Shape) throws -> (pixels: Int?, contains: (CGFloat, CGFloat) -> Bool) {
        _ = testContext()
        let root = try XCTUnwrap(winRenderView(VStack { Color.red.frame(width: 100, height: 100).clipShape(shape); Spacer() },
                                               in: testContext()))
        SetWindowPos(root, nil, 0, 0, 300, 300, UINT(SWP_NOZORDER))
        pump()
        defer { DestroyWindow(root); pump() }
        let rgn = CreateRectRgn(0, 0, 0, 0)!
        let clipped = descendants(of: root).first { GetWindowRgn($0, rgn) != ERROR }
        guard let clipped else { DeleteObject(rgn); return (nil, { _, _ in true }) }
        var r = RECT()
        GetWindowRect(clipped, &r)
        var count = 0
        for y in 0..<(r.bottom - r.top) { for x in 0..<(r.right - r.left) where PtInRegion(rgn, x, y) { count += 1 } }
        let s = scale
        // Kept for the checks below: the region outlives this call.
        let kept = CreateRectRgn(0, 0, 0, 0)!
        CombineRgn(kept, rgn, nil, RGN_COPY)
        DeleteObject(rgn)
        return (count, { x, y in PtInRegion(kept, Int32((Double(x) * s).rounded()), Int32((Double(y) * s).rounded())) })
    }

    /// Checked first, as the issue asked: a full circle made of one arc
    /// from 0 to 2π had a sweep of 0, so nothing of it was left.
    func testAFullCircleAsAnArc() throws {
        let c = try clip(fullArc)
        let pixels = try XCTUnwrap(c.pixels, "clipped")
        let r = 40 * scale
        XCTAssertEqual(Double(pixels), .pi * r * r, accuracy: .pi * r * r * 0.03, "a circle's area")
        XCTAssertTrue(c.contains(50, 50), "the center")
        XCTAssertFalse(c.contains(5, 5), "a corner")
    }

    /// A curve is followed, not cut to a line between its ends.
    func testCurvesAreFollowed() throws {
        let c = try clip(ShapeOf { _ in leafPath() })
        let pixels = try XCTUnwrap(c.pixels, "clipped")
        let area = leafArea() * scale * scale
        XCTAssertEqual(Double(pixels), area, accuracy: area * 0.03, "the leaf's area")
        XCTAssertTrue(c.contains(50, 20), "inside the upper curve")
        XCTAssertTrue(c.contains(50, 80), "inside the lower curve")
        XCTAssertFalse(c.contains(50, 10), "above the upper curve")
    }

    /// Two subpaths are two outlines, with nothing between them.
    func testSubpathsAreSeparate() throws {
        let c = try clip(ShapeOf { _ in var p = Path(); square(&p, 10, 10, 30); square(&p, 60, 60, 30); return p })
        let pixels = try XCTUnwrap(c.pixels, "clipped")
        let area = 2 * 30 * 30 * scale * scale
        XCTAssertEqual(Double(pixels), area, accuracy: area * 0.05, "two squares' area")
        XCTAssertFalse(c.contains(50, 50), "between them")
        XCTAssertFalse(c.contains(25, 75), "beside them")
        XCTAssertTrue(c.contains(25, 25) && c.contains(75, 75), "in each")
    }

    /// Overlapping subpaths fill by the nonzero rule: a circle in a circle
    /// drawn the other way is a ring, the same way a disc.
    func testOverlapsFillByTheNonzeroRule() throws {
        func ring(innerClockwise: Bool) -> ShapeOf {
            ShapeOf { r in
                var p = Path()
                let c = CGPoint(x: r.midX, y: r.midY)
                p.addArc(center: c, radius: 45, startAngle: 0, endAngle: 2 * .pi, clockwise: false)
                p.closeSubpath()
                p.move(to: CGPoint(x: c.x + 20, y: c.y))
                p.addArc(center: c, radius: 20, startAngle: 0, endAngle: innerClockwise ? -2 * .pi : 2 * .pi, clockwise: innerClockwise)
                p.closeSubpath()
                return p
            }
        }
        let ringed = try clip(ring(innerClockwise: true))
        XCTAssertFalse(ringed.contains(50, 50), "the hole")
        XCTAssertTrue(ringed.contains(50, 18), "the ring")
        let disc = try clip(ring(innerClockwise: false))
        XCTAssertTrue(disc.contains(50, 50), "no hole")
    }

    /// An empty or degenerate path shows nothing.
    func testAnEmptyPathShowsNothing() throws {
        XCTAssertEqual(try clip(ShapeOf { _ in Path() }).pixels, 0, "empty")
        XCTAssertEqual(try clip(ShapeOf { _ in
            var p = Path(); p.move(to: CGPoint(x: 10, y: 10)); p.addLine(to: CGPoint(x: 90, y: 90)); return p
        }).pixels, 0, "a line")
    }

    /// At 150 % and 200 % the outline stays within a pixel and a half of a
    /// true circle in every direction: no visible corners.
    func testCurvesAtHigherScales() throws {
        var p = Path()
        p.addArc(center: CGPoint(x: 50, y: 50), radius: 40, startAngle: 0, endAngle: 2 * .pi, clockwise: false)
        for s in [1.5, 2.0] {
            let rgn = try XCTUnwrap(win32RegionFromPath(p, scale: s))
            defer { DeleteObject(rgn) }
            for i in 0..<72 {
                let a = Double(i) * .pi / 36
                func at(_ r: Double) -> Bool { PtInRegion(rgn, Int32((50 * s + r * cos(a)).rounded()), Int32((50 * s + r * sin(a)).rounded())) }
                XCTAssertTrue(at(40 * s - 1.5), "inside at \(s)x, \(i * 5)°")
                XCTAssertFalse(at(40 * s + 1.5), "outside at \(s)x, \(i * 5)°")
            }
        }
    }

    /// The arc's sweep: as before for part of a turn, a full turn for 2π.
    func testTheArcSweep() {
        XCTAssertEqual(win32ArcSweep(from: 0, to: .pi / 2, clockwise: false), .pi / 2, accuracy: 1e-9)
        XCTAssertEqual(win32ArcSweep(from: 0, to: .pi / 2, clockwise: true), -3 * .pi / 2, accuracy: 1e-9)
        XCTAssertEqual(win32ArcSweep(from: 0, to: 2 * .pi, clockwise: false), 2 * .pi, accuracy: 1e-9)
        XCTAssertEqual(win32ArcSweep(from: 0, to: -2 * .pi, clockwise: true), -2 * .pi, accuracy: 1e-9)
        XCTAssertEqual(win32ArcSweep(from: 1, to: 1, clockwise: false), 0)
    }
}
