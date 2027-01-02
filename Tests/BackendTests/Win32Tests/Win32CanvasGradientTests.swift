import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32

/// Gradients in Canvas, at the pixels measured in SwiftUI
/// (docs/proposals/canvas-gradients-drag-gesture.md), within 3 of 255, at
/// 100% and 200%. Drawn with the Canvas's DrawingContext into a transparent
/// premultiplied bitmap, so alpha can be read too.
final class Win32CanvasGradientTests: XCTestCase {
    private let red = Color(red: 1, green: 0, blue: 0)
    private let green = Color(red: 0, green: 1, blue: 0)
    private let blue = Color(red: 0, green: 0, blue: 1)
    private let square = Path(CGRect(x: 0, y: 0, width: 100, height: 100))

    func testLinear() throws {
        for scale in [1.0, 2.0] {
            let image = try Drawn(scale: scale) { context in
                context.fill(self.square, with: .linearGradient(
                    Gradient(colors: [self.red, self.blue]),
                    startPoint: CGPoint(x: 25, y: 50), endPoint: CGPoint(x: 75, y: 50)))
            }
            let expected: [(Int, [Int])] = [(2, [255, 0, 1]), (26, [247, 0, 7]), (50, [124, 0, 130]),
                                            (73, [8, 0, 248]), (97, [0, 0, 255])]
            for (x, rgb) in expected { image.check(x, 50, rgb + [255], "linear at \(scale)x, x=\(x)") }
        }
    }

    func testConic() throws {
        for scale in [1.0, 2.0] {
            let image = try Drawn(scale: scale) { context in
                context.fill(self.square, with: .conicGradient(
                    Gradient(stops: [.init(color: self.red, location: 0), .init(color: self.green, location: 0.5),
                                     .init(color: self.blue, location: 1)]),
                    center: CGPoint(x: 50, y: 50)))
            }
            let expected: [((Int, Int), [Int])] = [((95, 51), [252, 3, 0]), ((50, 95), [128, 126, 0]),
                                                   ((4, 50), [1, 254, 0]), ((50, 4), [0, 127, 129]),
                                                   ((95, 48), [0, 4, 252])]
            for ((x, y), rgb) in expected { image.check(x, y, rgb + [255], "conic at \(scale)x, (\(x),\(y))") }
        }
    }

    /// Angle -90 starts at the top, clockwise: the right is a quarter on.
    func testConicAngle() throws {
        let image = try Drawn(scale: 1) { context in
            context.fill(self.square, with: .conicGradient(
                Gradient(stops: [.init(color: self.red, location: 0), .init(color: self.green, location: 0.5),
                                 .init(color: self.blue, location: 1)]),
                center: CGPoint(x: 50, y: 50), angle: .degrees(-90)))
        }
        image.check(51, 4, [252, 3, 0, 255], "just after the start, at the top")
        image.check(95, 50, [128, 126, 0, 255], "a quarter on, at the right")
    }

    /// Colors blend with their alpha applied, read premultiplied.
    func testTransparency() throws {
        for scale in [1.0, 2.0] {
            let image = try Drawn(scale: scale) { context in
                context.fill(self.square, with: .linearGradient(
                    Gradient(colors: [self.red, self.blue.opacity(0.2)]),
                    startPoint: CGPoint(x: 0, y: 50), endPoint: CGPoint(x: 100, y: 50)))
            }
            image.check(25, 50, [190, 0, 14, 203], "at \(scale)x, x=25")
            image.check(50, 50, [126, 0, 26, 152], "at \(scale)x, x=50")
            image.check(75, 50, [62, 0, 39, 101], "at \(scale)x, x=75")
        }
    }

    /// The gradient's points follow scale(x:y:) like the path.
    func testGradientsFollowTheScale() throws {
        let image = try Drawn(scale: 1, width: 200) { context in
            context.scale(x: 2, y: 1)
            context.fill(self.square, with: .linearGradient(
                Gradient(colors: [self.red, self.blue]),
                startPoint: CGPoint(x: 25, y: 50), endPoint: CGPoint(x: 75, y: 50)))
        }
        image.check(100, 50, [124, 0, 130, 255], "the middle, at x=50 scaled")
        image.check(52, 50, [247, 0, 7, 255], "just after the start, at x=26 scaled")
        let conic = try Drawn(scale: 1, width: 200) { context in
            context.scale(x: 2, y: 1)
            context.fill(self.square, with: .conicGradient(
                Gradient(stops: [.init(color: self.red, location: 0), .init(color: self.green, location: 0.5),
                                 .init(color: self.blue, location: 1)]),
                center: CGPoint(x: 50, y: 50)))
        }
        conic.check(8, 50, [1, 254, 0, 255], "the left, halfway round")
        conic.check(190, 51, [252, 3, 0, 255], "the right, at the start")
    }

    func testStrokeWithAGradient() throws {
        let image = try Drawn(scale: 2) { context in
            var line = Path()
            line.move(to: CGPoint(x: 0, y: 50))
            line.addLine(to: CGPoint(x: 100, y: 50))
            context.stroke(line, with: .linearGradient(
                Gradient(colors: [self.red, self.blue]),
                startPoint: CGPoint(x: 25, y: 0), endPoint: CGPoint(x: 75, y: 0)), lineWidth: 10)
        }
        image.check(50, 50, [124, 0, 130, 255], "on the line")
        image.check(50, 30, [0, 0, 0, 0], "off the line")
    }

    func testNoStopsDrawNothing() throws {
        let image = try Drawn(scale: 1) { context in
            context.fill(self.square, with: .linearGradient(
                Gradient(stops: []), startPoint: .zero, endPoint: CGPoint(x: 100, y: 0)))
        }
        image.check(50, 50, [0, 0, 0, 0], "nothing")
    }

    /// A conic gradient's pixels depend on its center.
    func testConicPixelsFollowTheCenter() throws {
        let gradient = Gradient(colors: [red, blue])
        let pixels = { (center: CGPoint) in
            win32ConicPixels(width: 10, height: 10, stops: gradient.stops, center: center, startAngle: 0,
                             transform: Win32Transform(m11: 1, m12: 0, m21: 0, m22: 1, dx: 0, dy: 0))
        }
        XCTAssertEqual(pixels(CGPoint(x: 5, y: 5)), pixels(CGPoint(x: 5, y: 5)))
        XCTAssertNotEqual(pixels(CGPoint(x: 5, y: 5)), pixels(CGPoint(x: 2, y: 5)))
    }

    func testConicBrushCacheDropsWhatAPaintDidNotUse() throws {
        let cache = Win32ConicBrushCache()
        let image = try Drawn(scale: 1, cache: cache, keepTarget: true) { context in
            context.fill(self.square, with: .conicGradient(Gradient(colors: [self.red, self.blue]),
                                                           center: CGPoint(x: 50, y: 50)))
            context.fill(self.square, with: .conicGradient(Gradient(colors: [self.red, self.blue]),
                                                           center: CGPoint(x: 50, y: 50)))
        }
        defer { image.release() }
        XCTAssertEqual(cache.count, 1, "the second fill reused the first's brush")
        try image.paintAgain { context in
            context.fill(self.square, with: .conicGradient(Gradient(colors: [self.red, self.blue]),
                                                           center: CGPoint(x: 50, y: 50)))
        }
        XCTAssertEqual(cache.count, 1, "the same gradient: kept")
        try image.paintAgain { context in
            context.fill(self.square, with: .conicGradient(Gradient(colors: [self.red, self.blue]),
                                                           center: CGPoint(x: 20, y: 50)))
        }
        XCTAssertEqual(cache.count, 1, "moved: the old one dropped")
        try image.paintAgain { _ in }
        XCTAssertEqual(cache.count, 0, "unused: dropped")
    }
}

/// A `width` x 100 point canvas drawn at `scale` into a transparent,
/// premultiplied bitmap, as the Canvas paints: same context, same transform.
private final class Drawn {
    let scale: Double
    let width: Int, height: Int
    private let dc: HDC
    private let dib: HBITMAP
    private let bits: UnsafeMutablePointer<UInt32>
    private var target: D2DRenderTarget?
    private var brush: D2DBrush?
    private let cache: Win32ConicBrushCache?

    init(scale: Double, width: Int = 100, cache: Win32ConicBrushCache? = nil, keepTarget: Bool = false,
         _ draw: (DrawingContext) -> Void) throws {
        self.scale = scale
        self.width = Int(Double(width) * scale)
        self.height = Int(100 * scale)
        self.cache = cache
        var info = BITMAPINFO()
        info.bmiHeader.biSize = DWORD(MemoryLayout<BITMAPINFOHEADER>.size)
        info.bmiHeader.biWidth = LONG(self.width)
        info.bmiHeader.biHeight = -LONG(self.height)
        info.bmiHeader.biPlanes = 1
        info.bmiHeader.biBitCount = 32
        var raw: UnsafeMutableRawPointer?
        dc = CreateCompatibleDC(nil)!
        dib = try XCTUnwrap(CreateDIBSection(dc, &info, UINT(DIB_RGB_COLORS), &raw, nil, 0))
        SelectObject(dc, dib)
        bits = raw!.bindMemory(to: UInt32.self, capacity: self.width * self.height)
        let factory = try XCTUnwrap(D2DRenderer.shared.d2dFactory)
        var made: D2DRenderTarget?
        XCTAssertGreaterThanOrEqual(d2d1_Factory_CreateDCRenderTarget(factory, &made), 0)
        target = try XCTUnwrap(made)
        brush = D2DRenderer.shared.createBrush(target!, r: 0, g: 0, b: 0)
        try paintAgain(draw)
        if !keepTarget { release() }
    }

    func paintAgain(_ draw: (DrawingContext) -> Void) throws {
        let target = try XCTUnwrap(target), brush = try XCTUnwrap(brush)
        XCTAssertGreaterThanOrEqual(d2d1_DCRenderTarget_BindDC(target, dc, Int32(width), Int32(height)), 0)
        d2d1_RenderTarget_BeginDraw(target)
        d2d1_RenderTarget_Clear(target, 0, 0, 0, 0)
        let context = D2DCanvasContext(renderTarget: target, brush: brush)
        context.pixelWidth = width
        context.pixelHeight = height
        context.conicCache = cache
        context.m11 = Float(scale); context.m22 = Float(scale)
        d2d1_RenderTarget_SetTransform(target, context.m11, 0, 0, context.m22, 0, 0)
        let pointer = Unmanaged.passRetained(context).toOpaque()
        draw(DrawingContext(cr: OpaquePointer(pointer)))
        Unmanaged<D2DCanvasContext>.fromOpaque(pointer).release()
        cache?.endPaint(target: target)
        XCTAssertGreaterThanOrEqual(d2d1_RenderTarget_EndDraw(target), 0)
        GdiFlush()
    }

    func release() {
        cache?.removeAll()
        if let brush { D2DRenderer.shared.releaseBrush(brush) }
        if let target { d2d1_DCRenderTarget_Release(target) }
        (brush, target) = (nil, nil)
    }

    deinit {
        release()
        DeleteObject(dib)
        DeleteDC(dc)
    }

    /// Premultiplied RGBA at point (x, y), over the pixels that cover the
    /// point's square at this scale: its center is the one at 100%.
    func rgba(_ x: Int, _ y: Int) -> [Int] {
        let n = Int(scale)
        var sum = [0, 0, 0, 0]
        for dy in 0..<n { for dx in 0..<n {
            let p = bits[(y * n + dy) * width + x * n + dx]
            sum[0] += Int((p >> 16) & 0xFF); sum[1] += Int((p >> 8) & 0xFF)
            sum[2] += Int(p & 0xFF); sum[3] += Int(p >> 24)
        } }
        return sum.map { Int((Double($0) / Double(n * n)).rounded()) }
    }

    func check(_ x: Int, _ y: Int, _ expected: [Int], _ message: String,
               file: StaticString = #filePath, line: UInt = #line) {
        let actual = rgba(x, y)
        XCTAssertTrue(zip(actual, expected).allSatisfy { abs($0 - $1) <= 3 },
                      "\(message): \(actual), expected \(expected)", file: file, line: line)
    }
}
