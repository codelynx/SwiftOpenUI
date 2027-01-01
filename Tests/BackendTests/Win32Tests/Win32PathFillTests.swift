import XCTest
import Foundation
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// A filled or stroked path is as large as in SwiftUI at any scale, and
// filled by the nonzero rule (#696): a shape's path is asked for in points
// and made pixels; subpaths drawn the same way round overlap filled, one
// the other way round is a hole; arcs are Béziers, smooth at any radius.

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
        SetWindowSubclass(testWindow, layeredTestProc, 696, 0)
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

/// A shape of its own (the core's Shape has no body of its own).
private struct ShapeOf: Shape {
    typealias Body = Never
    let make: (CGRect) -> Path
    func path(in rect: CGRect) -> Path { make(rect) }
    var body: Never { fatalError("drawn by its modifier") }
}

private func circle(_ p: inout Path, _ c: CGPoint, _ r: CGFloat, clockwise: Bool) {
    p.move(to: CGPoint(x: c.x + r, y: c.y))
    p.addArc(center: c, radius: r, startAngle: 0, endAngle: clockwise ? -2 * .pi : 2 * .pi, clockwise: clockwise)
    p.closeSubpath()
}

final class Win32PathFillTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    private var scale: Double { dpiScaleFactor(for: testWindow) }

    /// The red pixels `view` (100 × 100 points) prints, with their mean
    /// position relative to its center, in points.
    private func red(_ view: some View) throws -> (count: Int, meanY: Double) {
        _ = testContext()
        let root = try XCTUnwrap(winRenderView(VStack { view.frame(width: 100, height: 100); Spacer() }, in: testContext()))
        SetWindowPos(root, nil, 0, 0, 300, 300, UINT(SWP_NOZORDER))
        pump()
        defer { DestroyWindow(root); pump() }
        let surface = try XCTUnwrap(descendants(of: root).first { w in
            var r = RECT(); GetWindowRect(w, &r)
            return abs(Double(r.right - r.left) - 100 * scale) < 2 && abs(Double(r.bottom - r.top) - 100 * scale) < 2
                && GetWindow(w, UINT(GW_CHILD)) == nil
        }, "the shape's surface")
        var r = RECT(); GetWindowRect(surface, &r)
        let w = Int(r.right - r.left), h = Int(r.bottom - r.top)
        var info = BITMAPINFO()
        info.bmiHeader.biSize = DWORD(MemoryLayout<BITMAPINFOHEADER>.size)
        info.bmiHeader.biWidth = LONG(w)
        info.bmiHeader.biHeight = -LONG(h)
        info.bmiHeader.biPlanes = 1
        info.bmiHeader.biBitCount = 32
        var bits: UnsafeMutableRawPointer?
        let dc = CreateCompatibleDC(nil)!
        defer { DeleteDC(dc) }
        let dib = try XCTUnwrap(CreateDIBSection(dc, &info, UINT(DIB_RGB_COLORS), &bits, nil, 0))
        defer { DeleteObject(dib) }
        SelectObject(dc, dib)
        let pixels = bits!.bindMemory(to: UInt32.self, capacity: w * h)
        for i in 0..<(w * h) { pixels[i] = 0x00FF_FFFF }
        SendMessageW(surface, UINT(WM_PRINTCLIENT), WPARAM(UInt(bitPattern: Int(bitPattern: UnsafeRawPointer(dc)))),
                     LPARAM(PRF_CLIENT))
        var count = 0, sumY = 0.0
        for y in 0..<h { for x in 0..<w {
            let p = pixels[y * w + x]
            if Int((p >> 16) & 0xFF) > 200 && Int((p >> 8) & 0xFF) < 80 && Int(p & 0xFF) < 80 {
                count += 1; sumY += Double(y) - Double(h) / 2
            }
        } }
        return (count, count > 0 ? sumY / Double(count) / scale : 0)
    }

    /// Two circles of radius 25 drawn the same way round, 20 points apart:
    /// filled where they overlap too, as in SwiftUI. Even-odd left a hole.
    func testOverlappingSubpathsAreFilled() throws {
        let shape = ShapeOf { _ in
            var p = Path()
            circle(&p, CGPoint(x: 40, y: 50), 25, clockwise: false)
            circle(&p, CGPoint(x: 60, y: 50), 25, clockwise: false)
            return p
        }
        let filled = Double(try red(shape.fill(Color.red)).count)
        // Two discs less their lens: 2πr² − (2r² acos(d/2r) − (d/2)√(4r² − d²)).
        let r = 25.0, d = 20.0
        let lens = 2 * r * r * acos(d / (2 * r)) - d / 2 * (4 * r * r - d * d).squareRoot()
        let expected = (2 * .pi * r * r - lens) * scale * scale
        XCTAssertEqual(filled, expected, accuracy: expected * 0.04, "the union")
    }

    /// An inner circle drawn the other way round is a hole.
    func testAnInnerSubpathTheOtherWayIsAHole() throws {
        let ring = ShapeOf { _ in
            var p = Path()
            circle(&p, CGPoint(x: 50, y: 50), 40, clockwise: false)
            circle(&p, CGPoint(x: 50, y: 50), 20, clockwise: true)
            return p
        }
        let disc = ShapeOf { _ in
            var p = Path()
            circle(&p, CGPoint(x: 50, y: 50), 40, clockwise: false)
            circle(&p, CGPoint(x: 50, y: 50), 20, clockwise: false)
            return p
        }
        let holed = Double(try red(ring.fill(Color.red)).count)
        let whole = Double(try red(disc.fill(Color.red)).count)
        let s2 = scale * scale
        XCTAssertEqual(holed, .pi * (1600 - 400) * s2, accuracy: .pi * 1600 * s2 * 0.04, "a ring")
        XCTAssertEqual(whole, .pi * 1600 * s2, accuracy: .pi * 1600 * s2 * 0.04, "a disc: the same way round")
    }

    /// At 150 % and 200 %, a shape that draws a 40-point square is 60 and
    /// 80 pixels wide, as a .frame of 40 is; arcs and ellipses scale too.
    /// At 100 % the path is the shape's own.
    func testAShapesPathIsInPoints() {
        let shape = ShapeOf { r in
            var p = Path()
            p.move(to: CGPoint(x: 10, y: 10))
            p.addLine(to: CGPoint(x: 50, y: 10))
            p.addLine(to: CGPoint(x: 50, y: 50))
            p.closeSubpath()
            p.addArc(center: CGPoint(x: r.midX, y: r.midY), radius: 20, startAngle: 0, endAngle: .pi, clockwise: false)
            p.addEllipse(in: CGRect(x: 0, y: 0, width: 30, height: 10))
            return p
        }
        for s in [1.0, 1.5, 2.0] {
            let k = CGFloat(s)
            let path = win32ShapePathInPixels(shape, width: Float(100 * s), height: Float(100 * s), scale: s)
            guard path.elements.count == 6 else { return XCTFail("six elements at \(s)") }
            if case .moveTo(let a) = path.elements[0], case .lineTo(let b) = path.elements[1] {
                XCTAssertEqual(b.x - a.x, 40 * k, accuracy: 1e-9, "the square's width at \(s)")
            } else { XCTFail("a move and a line") }
            if case .arc(let c, let radius, _, _, _) = path.elements[4] {
                XCTAssertEqual(radius, 20 * k, accuracy: 1e-9, "the arc's radius at \(s)")
                XCTAssertEqual(c.x, 50 * k, accuracy: 1e-9, "centered in the points rectangle at \(s)")
            } else { XCTFail("an arc") }
            if case .ellipse(_, let rx, let ry) = path.elements[5] {
                XCTAssertEqual(rx, 15 * k, accuracy: 1e-9); XCTAssertEqual(ry, 5 * k, accuracy: 1e-9)
            } else { XCTFail("an ellipse") }
        }
    }

    /// An arc as Béziers stays within a thousandth of its radius of the
    /// circle, at any radius: line pieces of π/16 were 0.5 % off.
    func testArcsAreSmooth() {
        let c = CGPoint(x: 0, y: 0), r: CGFloat = 1000
        let pieces = win32ArcBeziers(center: c, rx: r, ry: r, from: 0.3, sweep: 2 * .pi)
        XCTAssertEqual(pieces.count, 4)
        var previous = CGPoint(x: r * cos(0.3), y: r * sin(0.3))
        for (c1, c2, end) in pieces {
            for i in 1..<10 {
                let t = CGFloat(i) / 10, u = 1 - t
                let x = u * u * u * previous.x + 3 * u * u * t * c1.x + 3 * u * t * t * c2.x + t * t * t * end.x
                let y = u * u * u * previous.y + 3 * u * u * t * c1.y + 3 * u * t * t * c2.y + t * t * t * end.y
                XCTAssertEqual((x * x + y * y).squareRoot(), r, accuracy: r * 0.001)
            }
            previous = end
        }
        XCTAssertTrue(win32ArcBeziers(center: c, rx: r, ry: r, from: 0, sweep: 0).isEmpty, "no sweep, no pieces")
    }

    /// A stroke's width is in points: a 40-point square stroked 4 points wide
    /// is 4 · scale pixels at its edge (the stroke was in points already).
    func testAStrokeIsInPoints() throws {
        let square = ShapeOf { _ in
            var p = Path()
            p.move(to: CGPoint(x: 30, y: 30)); p.addLine(to: CGPoint(x: 70, y: 30))
            p.addLine(to: CGPoint(x: 70, y: 70)); p.addLine(to: CGPoint(x: 30, y: 70)); p.closeSubpath()
            return p
        }
        let stroked = Double(try red(square.stroke(Color.red, lineWidth: 4)).count)
        // The square's outline, 4 × 40 points, 4 points wide (corners add a little).
        let expected = 4 * 40 * 4 * scale * scale
        XCTAssertEqual(stroked, expected, accuracy: expected * 0.15, "a 4-point outline")
    }
}
