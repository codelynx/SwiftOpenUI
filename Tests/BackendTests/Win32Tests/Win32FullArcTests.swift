import XCTest
import Foundation
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// A circle made with addArc is filled and stroked as in SwiftUI (#692): a
// full turn from 0 to 360°, and the other cases measured on macOS (radius
// 40 points). Measured by the red pixels the shape's surface prints.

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
        SetWindowSubclass(testWindow, layeredTestProc, 692, 0)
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

private func degrees(_ d: Double) -> CGFloat { CGFloat(d * .pi / 180) }

/// A pie: from the center, along the arc of radius 40, and back.
private func pie(_ from: Double, _ to: Double, clockwise: Bool) -> ShapeOf {
    ShapeOf { r in
        var p = Path()
        let c = CGPoint(x: r.midX, y: r.midY)
        p.move(to: c)
        p.addArc(center: c, radius: 40, startAngle: degrees(from), endAngle: degrees(to), clockwise: clockwise)
        p.closeSubpath()
        return p
    }
}

/// The arc alone, for a stroke.
private func arcOnly(_ from: Double, _ to: Double, clockwise: Bool) -> ShapeOf {
    ShapeOf { r in
        var p = Path()
        p.addArc(center: CGPoint(x: r.midX, y: r.midY), radius: 40, startAngle: degrees(from), endAngle: degrees(to), clockwise: clockwise)
        return p
    }
}

final class Win32FullArcTests: XCTestCase {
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

    /// The share of a full disc of radius 40 that `shape` fills.
    private func share(_ shape: ShapeOf, file: StaticString = #filePath, line: UInt = #line) throws -> (share: Double, meanY: Double) {
        let c = try red(shape.fill(Color.red))
        return (Double(c.count) / (.pi * 1600 * scale * scale), c.meanY)
    }

    private func assertShare(_ from: Double, _ to: Double, clockwise: Bool, _ expected: Double,
                             file: StaticString = #filePath, line: UInt = #line) throws {
        let s = try share(pie(from, to, clockwise: clockwise)).share
        XCTAssertEqual(s, expected, accuracy: 0.04, "\(from) → \(to)\(clockwise ? " clockwise" : "")", file: file, line: line)
    }

    /// The full circles of the table, both directions.
    func testFullCircles() throws {
        for (from, to) in [(0.0, 360.0), (360, 0), (0, -360), (-90, 270), (30, 390), (0, 720)] {
            try assertShare(from, to, clockwise: false, 1)
            try assertShare(from, to, clockwise: true, 1)
        }
    }

    /// 0 → 540°: a full circle, and clockwise the upper half. A turn or more
    /// clockwise is a full circle too: 0 → -540° and 540 → 0° (#696).
    func testMoreThanATurn() throws {
        try assertShare(0, 540, clockwise: false, 1)
        try assertShare(0, -540, clockwise: true, 1)
        try assertShare(540, 0, clockwise: true, 1)
        try assertShare(0, -450, clockwise: true, 1)
        let half = try share(pie(0, 540, clockwise: true))
        XCTAssertEqual(half.share, 0.5, accuracy: 0.04, "half")
        XCTAssertLessThan(half.meanY, -5, "the upper half")
    }

    /// 0 → 90°: the quarter, and clockwise the other three.
    func testPartOfATurn() throws {
        try assertShare(0, 90, clockwise: false, 0.25)
        try assertShare(0, 90, clockwise: true, 0.75)
    }

    /// 0 → 0: nothing.
    func testEqualAngles() throws {
        try assertShare(0, 0, clockwise: false, 0)
        try assertShare(0, 0, clockwise: true, 0)
    }

    /// A stroke of the arc alone, 0 → 360°: the whole ring (its length, 2π ·
    /// 40 points, times the line width), not nothing.
    func testAStrokedFullCircle() throws {
        let ring = try red(arcOnly(0, 360, clockwise: false).stroke(Color.red, lineWidth: 4))
        let expected = 2 * .pi * 40 * 4 * scale * scale
        XCTAssertEqual(Double(ring.count), expected, accuracy: expected * 0.2, "the ring")
    }

    /// After a close, a line starts from the subpath's start: a thin
    /// triangle closed, then lines on to two more points, fill a second
    /// triangle from the first start, as in SwiftUI. (The two lie on
    /// either side of y = x, so the fill rule doesn't matter.)
    func testALineAfterACloseStartsAtTheSubpathStart() throws {
        let shape = ShapeOf { _ in
            var p = Path()
            p.move(to: CGPoint(x: 10, y: 10))
            p.addLine(to: CGPoint(x: 90, y: 10))
            p.addLine(to: CGPoint(x: 90, y: 30))
            p.closeSubpath()
            p.addLine(to: CGPoint(x: 90, y: 90))
            p.addLine(to: CGPoint(x: 10, y: 90))
            p.closeSubpath()
            return p
        }
        let filled = try red(shape.fill(Color.red)).count
        // 80 × 20 / 2, and from (10, 10) to (90, 90) and (10, 90): 80 × 80 / 2.
        let expected = (800.0 + 3200) * scale * scale
        XCTAssertEqual(Double(filled), expected, accuracy: expected * 0.06, "both triangles")
    }

    /// An arc of no sweep still goes to its start: A, B, the arc's start P
    /// and C make a four-sided figure, not the triangle A, B, C.
    func testAnArcOfNoSweepGoesToItsStart() throws {
        let shape = ShapeOf { _ in
            var p = Path()
            p.move(to: CGPoint(x: 10, y: 10))
            p.addLine(to: CGPoint(x: 90, y: 10))
            p.addArc(center: CGPoint(x: 50, y: 50), radius: 40, startAngle: 0, endAngle: 0, clockwise: false)
            p.addLine(to: CGPoint(x: 10, y: 90))
            p.closeSubpath()
            return p
        }
        let filled = try red(shape.fill(Color.red)).count
        // (10, 10), (90, 10), (90, 50), (10, 90): 4800; the triangle is 3200.
        let expected = 4800 * scale * scale
        XCTAssertEqual(Double(filled), expected, accuracy: expected * 0.06, "through the arc's start")
    }

    func testTheArcSweep() {
        func sweep(_ a: Double, _ b: Double, _ cw: Bool) -> Double { Double(win32ArcSweep(from: degrees(a), to: degrees(b), clockwise: cw)) * 180 / .pi }
        XCTAssertEqual(sweep(0, 540, false), 360, accuracy: 1e-6)
        XCTAssertEqual(sweep(0, 540, true), -180, accuracy: 1e-6)
        XCTAssertEqual(sweep(30, 390, true), -360, accuracy: 1e-6)
        XCTAssertEqual(sweep(0, 90, true), -270, accuracy: 1e-6)
        XCTAssertEqual(sweep(0, 0, true), 0)
        // A turn or more in the direction asked is a full circle, also
        // clockwise (#696, measured in SwiftUI); else the rest counts.
        XCTAssertEqual(sweep(0, -540, false), 180, accuracy: 1e-6, "0 → -540: the lower half")
        XCTAssertEqual(sweep(0, -540, true), -360, accuracy: 1e-6, "0 → -540 clockwise: full")
        XCTAssertEqual(sweep(540, 0, false), 180, accuracy: 1e-6, "540 → 0: the upper half")
        XCTAssertEqual(sweep(540, 0, true), -360, accuracy: 1e-6, "540 → 0 clockwise: full")
        XCTAssertEqual(sweep(0, -450, false), 270, accuracy: 1e-6, "0 → -450: three quarters")
        XCTAssertEqual(sweep(0, -450, true), -360, accuracy: 1e-6, "0 → -450 clockwise: full")
        XCTAssertEqual(sweep(0, 450, false), 360, accuracy: 1e-6, "0 → 450: full")
        XCTAssertEqual(sweep(0, 450, true), -270, accuracy: 1e-6, "0 → 450 clockwise: three quarters")
        XCTAssertEqual(sweep(0, -720, false), 360, accuracy: 1e-6, "0 → -720: full")
        XCTAssertEqual(sweep(0, -720, true), -360, accuracy: 1e-6, "0 → -720 clockwise: full")
    }
}
