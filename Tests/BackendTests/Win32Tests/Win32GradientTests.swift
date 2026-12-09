import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// Win32 draws LinearGradient and RadialGradient with D2D gradient brushes
// (they drew only their first color), and `.clipShape` keeps its region in
// step with the window's size (it was cut at the creation size).
// D2D's output isn't readable from a hidden test window, so the drawing was
// checked in GradientDemo; these test the stops passed to D2D and the clip
// region.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIGradientTest".utf16) + [0]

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
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

final class Win32GradientTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        super.tearDown()
    }

    func testStopsAreSortedWithTheirColors() {
        let stops = [Gradient.Stop(color: .red, location: 1), Gradient.Stop(color: .blue, location: 0)]
        let (positions, rgba) = win32GradientStops(stops)
        XCTAssertEqual(positions, [0, 1])
        XCTAssertEqual(rgba.count, 8)
        XCTAssertEqual(Array(rgba[0..<4]), [Float(Color.blue.red), Float(Color.blue.green),
                                            Float(Color.blue.blue), Float(Color.blue.alpha)])
    }

    /// A radial gradient's stops run from startRadius to endRadius: with
    /// radii 20 and 100, location 0 sits at 0.2 of the radius, 1 at 1.
    func testRadialStopsMoveIntoTheRadii() {
        let stops = [Gradient.Stop(color: .orange, location: 0), Gradient.Stop(color: .red, location: 1)]
        let (positions, _) = win32GradientStops(stops) { (20 + $0 * 80) / 100 }
        XCTAssertEqual(positions[0], 0.2, accuracy: 0.0001)
        XCTAssertEqual(positions[1], 1, accuracy: 0.0001)
    }

    func testGradientsRender() {
        let ctx = testContext()
        XCTAssertNotNil(winRenderView(LinearGradient(colors: [.blue, .indigo], startPoint: .leading,
                                                     endPoint: .trailing), in: ctx))
        XCTAssertNotNil(winRenderView(RadialGradient(colors: [.orange, .red], center: .center,
                                                     startRadius: 4, endRadius: 140), in: ctx))
    }

    /// The clip region follows the window's size: widened by layout, the
    /// clipped view shows its full width.
    func testClipRegionFollowsResizes() throws {
        let hwnd = try XCTUnwrap(winRenderView(
            LinearGradient(colors: [.green, .teal], startPoint: .topLeading, endPoint: .bottomTrailing)
                .clipShape(RoundedRectangle(cornerRadius: 8)),
            in: testContext()))
        // The view's own window carries the region.
        let clipped = try XCTUnwrap(([hwnd] + [GetWindow(hwnd, UINT(GW_CHILD))].compactMap { $0 }).first {
            var box = RECT()
            return GetWindowRgnBox($0, &box) != ERROR
        })
        SetWindowPos(clipped, nil, 0, 0, 500, 40, UINT(SWP_NOZORDER | SWP_NOMOVE))
        var box = RECT()
        XCTAssertNotEqual(GetWindowRgnBox(clipped, &box), ERROR)
        XCTAssertGreaterThanOrEqual(box.right, 499, "the region still ends at \(box.right)")
        XCTAssertGreaterThanOrEqual(box.bottom, 39)
    }
}
