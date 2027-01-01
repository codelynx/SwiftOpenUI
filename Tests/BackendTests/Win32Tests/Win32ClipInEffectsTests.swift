import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// A clip inside a scale, rotation or blur still clips (#680): the effect's
// snapshot applies each window's region (.clipShape, .cornerRadius,
// .clipped), which WM_PRINT doesn't. Measured by the red the effect draws,
// clipped against unclipped under the same effect.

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
        SetWindowSubclass(testWindow, layeredTestProc, 182, 0)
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






private func reddish(_ p: [UInt32]) -> Int {
    p.filter { $0 >> 24 > 100 && Int(($0 >> 16) & 0xFF) > Int(($0 >> 8) & 0xFF) + 80 }.count
}

final class Win32ClipInEffectsTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    /// The red the outermost native effect draws for `view`, or the red of
    /// a Direct2D surface's halo when the effect draws on one.
    private func red(_ view: some View) throws -> Int {
        let root = try XCTUnwrap(winRenderView(VStack { view; Spacer() }, in: testContext()))
        SetWindowPos(root, nil, 0, 0, 400, 400, UINT(SWP_NOZORDER))
        for _ in 0..<5 { pump() }
        defer { while let child = GetWindow(testWindow, UINT(GW_CHILD)) { DestroyWindow(child) }; pump() }
        let effects = descendants(of: testWindow).compactMap { win32NativeEffect($0) }
        let outer = try XCTUnwrap(effects.first { e in !effects.contains { $0.lifted != e.lifted && IsChild($0.lifted, e.lifted) } },
                                  "a native effect")
        return reddish(outer.lastPushed)
    }

    /// `clipped` keeps `share` of `plain`'s red, ± 0.08: edge pixels a
    /// turn or scale smooths fall below "clearly red", and a clipped shape
    /// has more edge (a turned circle keeps 0.72 against π/4). Unclipped
    /// keeps 1.
    private func assertShare(_ clipped: some View, _ plain: some View, _ share: Double, _ name: String,
                             file: StaticString = #filePath, line: UInt = #line) throws {
        let full = try red(plain), kept = try red(clipped)
        XCTAssertGreaterThan(full, 500, "\(name): the plain view is drawn", file: file, line: line)
        XCTAssertEqual(Double(kept) / Double(full), share, accuracy: 0.08, "\(name): \(kept) of \(full)", file: file, line: line)
    }

    private let square = Color.red.frame(width: 40, height: 40)
    private let wide = Color.red.frame(width: 60, height: 30)

    /// Each shape around a stack with a control (the effect is native).
    func testEachShapeAroundAStack() throws {
        let go = Button("Go") {}
        try assertShare(VStack { square.clipShape(Circle()); go }.rotationEffect(.degrees(10)),
                        VStack { square; go }.rotationEffect(.degrees(10)), .pi / 4, "circle, turned")
        try assertShare(VStack { wide.clipShape(Ellipse()); go }.scaleEffect(1.5),
                        VStack { wide; go }.scaleEffect(1.5), .pi / 4, "ellipse, scaled")
        // A 10-point corner takes (4 − π) · 10² of 40 × 40.
        try assertShare(VStack { square.clipShape(RoundedRectangle(cornerRadius: 10)); go }.blur(radius: 0.5),
                        VStack { square; go }.blur(radius: 0.5), 1 - (4 - .pi) * 100 / 1600, "rounded rectangle, blurred")
        // A capsule of 60 × 30 takes (4 − π) · 15² of it.
        try assertShare(VStack { wide.clipShape(Capsule()); go }.scaleEffect(1.5),
                        VStack { wide; go }.scaleEffect(1.5), 1 - (4 - .pi) * 225 / 1800, "capsule, scaled")
        try assertShare(VStack { square.cornerRadius(20); go }.scaleEffect(1.5),
                        VStack { square; go }.scaleEffect(1.5), .pi / 4, ".cornerRadius(20), scaled")
        try assertShare(VStack { square.clipped(); go }.scaleEffect(1.5),
                        VStack { square; go }.scaleEffect(1.5), 1, ".clipped() keeps the square")
    }

    /// A clip on a container clips what is in it.
    func testWhatIsInAClippedContainer() throws {
        let go = Button("Go") {}
        try assertShare(VStack { VStack(spacing: 0) { square; square }.clipShape(Capsule()); go }.scaleEffect(1.5),
                        VStack { VStack(spacing: 0) { square; square }; go }.scaleEffect(1.5),
                        1 - (4 - .pi) * 400 / 3200, "two squares in a capsule")
    }

    /// An effect on the clipped view itself: a clipped view is drawn by a
    /// native effect (its snapshot), also when its content is a color.
    func testAnEffectOnTheClippedView() throws {
        try assertShare(square.clipShape(Circle()).scaleEffect(1.5), square.clipped().scaleEffect(1.5),
                        .pi / 4, "a circle, scaled")
        try assertShare(square.cornerRadius(20).blur(radius: 0.5), square.clipped().blur(radius: 0.5),
                        .pi / 4, ".cornerRadius(20), blurred")
        // A capsule on a square beside a 40 × 40 button cuts the square's two
        // outer corners: (4 − π) · 20² / 2 of its 40 × 40.
        let row = HStack(spacing: 0) { square; Button("Go") {}.frame(width: 40, height: 40) }
        try assertShare(row.clipShape(Capsule()).rotationEffect(.degrees(10)), row.rotationEffect(.degrees(10)),
                        1 - (4 - .pi) * 200 / 1600, "a row in a capsule, turned")
    }
}
