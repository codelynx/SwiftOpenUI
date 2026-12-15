import XCTest
import Foundation
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// Follow-ups to #292 (#434 review):
// - tall mode's extra work stops once no ScrollView is in tall mode;
// - it leaves no window properties behind on the windows it places;
// - every placement in the backend goes through its chokepoint.

private var testWindow: HWND!
private let testClassName: [WCHAR] = Array("SwiftUITallScopeTest".utf16) + [0]

private func testContext() -> RenderContext {
    let hInstance = GetModuleHandleW(nil)!
    if testWindow == nil {
        var wc = WNDCLASSEXW()
        wc.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
        wc.lpfnWndProc = DefWindowProcW
        wc.hInstance = hInstance
        testClassName.withUnsafeBufferPointer { ptr in
            wc.lpszClassName = ptr.baseAddress!
            RegisterClassExW(&wc)
        }
        testWindow = testClassName.withUnsafeBufferPointer { ptr in
            CreateWindowExW(0, ptr.baseAddress!, nil, DWORD(WS_OVERLAPPEDWINDOW),
                            0, 0, 600, 400, nil, nil, hInstance, nil)
        }
    }
    return RenderContext(parent: testWindow, hInstance: hInstance)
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

private func windowText(of hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 256)
    GetWindowTextW(hwnd, &buffer, Int32(buffer.count))
    return String(decodingCString: buffer, as: UTF16.self)
}

/// The window properties tall mode used to set (#434): none may be left.
private let tallPropNames = ["SwiftUILogicalY", "SwiftUITallShiftY"]

private func tallProps(on hwnd: HWND) -> [String] {
    tallPropNames.filter { name in
        (Array(name.utf16) + [0]).withUnsafeBufferPointer { GetPropW(hwnd, $0.baseAddress!) != nil }
    }
}

/// A tall ScrollView scrolled to the end, so its rows have been re-placed.
private func showTall() throws -> HWND {
    let view = ScrollView { VStack { ForEach(0..<2000, id: \.self) { Text("row \($0)") } } }
    let scroll = try XCTUnwrap(winRenderView(view, in: testContext()))
    SetWindowPos(scroll, nil, 0, 0, 400, 300, UINT(SWP_NOZORDER))
    let state = try XCTUnwrap(winScrollViewState(of: scroll))
    winScrollViewScroll(scroll, state: state, to: 20_000)
    winScrollViewScroll(scroll, state: state, to: .max)
    return scroll
}

/// Props seen on windows as they are destroyed.
private var propsAtDestroy: [String] = []
private var destroyedWatched = 0

private let watchDestroyProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
    if uMsg == UINT(WM_NCDESTROY), let hwnd {
        propsAtDestroy += tallProps(on: hwnd)
        destroyedWatched += 1
    }
    return DefSubclassProc(hwnd, uMsg, wParam, lParam)
}

final class Win32TallModeScopeTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        super.tearDown()
    }

    /// Once the tall ScrollView is gone, a placement elsewhere is WinSDK's
    /// plain one: nothing is recorded on the window.
    func testPlacementAfterTallScrollViewIsPlain() throws {
        DestroyWindow(try showTall())
        let other = try XCTUnwrap(winRenderView(VStack { Text("a"); Text("b") }, in: testContext()))
        SetWindowPos(other, nil, 10, 10, 200, 100, UINT(SWP_NOZORDER))
        for window in [other] + descendants(of: other) {
            SetWindowPos(window, nil, 5, 5, 0, 0, UINT(SWP_NOZORDER | SWP_NOSIZE))
            XCTAssertEqual(tallProps(on: window), [], "\(windowText(of: window))")
        }
    }

    /// The count that scopes the extra work follows the tall ScrollViews.
    func testTallCountFollowsTallScrollViews() throws {
        let before = win32TallScrollViewCount
        let first = try showTall()
        XCTAssertEqual(win32TallScrollViewCount, before + 1)
        let second = try showTall()
        XCTAssertEqual(win32TallScrollViewCount, before + 2)
        DestroyWindow(first)
        XCTAssertEqual(win32TallScrollViewCount, before + 1)
        DestroyWindow(second)
        XCTAssertEqual(win32TallScrollViewCount, before)
        // Short content never enters tall mode.
        let short = try XCTUnwrap(winRenderView(ScrollView {
            VStack { ForEach(0..<20, id: \.self) { Text("row \($0)") } }
        }, in: testContext()))
        XCTAssertEqual(win32TallScrollViewCount, before)
        DestroyWindow(short)
    }

    /// Windows in tall content carry no tall-mode properties, while shown or
    /// when they are destroyed.
    func testTallContentLeavesNoWindowProperties() throws {
        let scroll = try showTall()
        let windows = descendants(of: scroll)
        XCTAssertGreaterThan(windows.count, 2000)
        var withProps = 0
        for window in windows where !tallProps(on: window).isEmpty { withProps += 1 }
        XCTAssertEqual(withProps, 0, "windows with tall-mode props while shown")

        propsAtDestroy = []
        destroyedWatched = 0
        let watched = windows.filter { ["row 0", "row 1000", "row 1999"].contains(windowText(of: $0)) }
            + [try XCTUnwrap(GetWindow(scroll, UINT(GW_CHILD)))]
        for window in watched { SetWindowSubclass(window, watchDestroyProc, 94, 0) }
        DestroyWindow(scroll)
        XCTAssertEqual(destroyedWatched, watched.count)
        XCTAssertEqual(propsAtDestroy, [], "props left at WM_NCDESTROY")
    }

    /// A window asked to be larger than Windows allows reads at its logical
    /// size until it is resized within the cap (#436).
    func testOversizedWindowReadsAtItsLogicalSize() throws {
        let context = testContext()
        let window = try XCTUnwrap(testClassName.withUnsafeBufferPointer { name in
            CreateWindowExW(0, name.baseAddress!, nil, DWORD(WS_CHILD), 0, 0, 10, 10,
                            context.parent, nil, context.hInstance, nil)
        })
        defer { DestroyWindow(window) }
        BackendWin32.SetWindowPos(window, nil, 0, 0, 70_000, 80_000, UINT(SWP_NOZORDER | SWP_NOMOVE))
        var actual = RECT()
        WinSDK.GetWindowRect(window, &actual)
        XCTAssertEqual(actual.bottom - actual.top, win32MaxWindowExtent, "Windows didn't cap the height")
        XCTAssertEqual(actual.right - actual.left, win32MaxWindowExtent, "Windows didn't cap the width")
        var rect = RECT()
        BackendWin32.GetWindowRect(window, &rect)
        XCTAssertEqual(rect.right - rect.left, 70_000)
        XCTAssertEqual(rect.bottom - rect.top, 80_000)
        BackendWin32.GetClientRect(window, &rect)
        XCTAssertEqual(rect.right - rect.left, 70_000)
        XCTAssertEqual(rect.bottom - rect.top, 80_000)

        // Only one axis past the cap.
        BackendWin32.SetWindowPos(window, nil, 0, 0, 300, 90_000, UINT(SWP_NOZORDER | SWP_NOMOVE))
        BackendWin32.GetWindowRect(window, &rect)
        XCTAssertEqual(rect.right - rect.left, 300)
        XCTAssertEqual(rect.bottom - rect.top, 90_000)

        BackendWin32.SetWindowPos(window, nil, 0, 0, 300, 500, UINT(SWP_NOZORDER | SWP_NOMOVE))
        XCTAssertNil(win32OversizedWindows[window], "kept after a resize within the cap")
        BackendWin32.GetClientRect(window, &rect)
        XCTAssertEqual(rect.right - rect.left, 300)
        XCTAssertEqual(rect.bottom - rect.top, 500)
    }

    /// Every placement and size read in the Win32 backend goes through the
    /// tall-mode chokepoint: no direct WinSDK call outside its file.
    func testNoPlacementBypassesTheChokepoint() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let backend = root.appendingPathComponent("Sources/Backend/Win32")
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: backend, includingPropertiesForKeys: nil))
        let forbidden = ["WinSDK.SetWindowPos", "WinSDK.DeferWindowPos", "MoveWindow(",
                         "WinSDK.GetWindowRect", "WinSDK.GetClientRect"]
        var scanned = 0
        var offenders: [String] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            scanned += 1
            guard url.lastPathComponent != "Win32TallScrollContent.swift" else { continue }
            let text = try String(contentsOf: url, encoding: .utf8)
            for (number, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let code = line.components(separatedBy: "//").first ?? ""
                for call in forbidden where code.contains(call) {
                    offenders.append("\(url.lastPathComponent):\(number + 1): \(call)")
                }
            }
        }
        XCTAssertGreaterThan(scanned, 20, "didn't find the Win32 sources at \(backend.path)")
        XCTAssertEqual(offenders, [])
    }
}
