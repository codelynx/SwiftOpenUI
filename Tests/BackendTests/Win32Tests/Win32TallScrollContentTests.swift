import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// #292: Windows keeps a child window's position within 16 bits of its
// parent's origin, so non-virtual ScrollView content taller than 32,767 px
// is cut off. Debug builds warn once; virtual content (lazy stacks, List)
// has no limit and doesn't warn.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUITallScrollTest".utf16) + [0]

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

final class Win32TallScrollContentTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        win32WarnedTooTallToScroll = false
        super.tearDown()
    }

    #if DEBUG
    func testTallEagerContentWarns() throws {
        win32WarnedTooTallToScroll = false
        _ = try XCTUnwrap(winRenderView(ScrollView {
            VStack { ForEach(0..<2000, id: \.self) { Text("row \($0)") } }
        }, in: testContext()))
        XCTAssertTrue(win32WarnedTooTallToScroll)
    }

    func testShortContentDoesNotWarn() throws {
        win32WarnedTooTallToScroll = false
        _ = try XCTUnwrap(winRenderView(ScrollView {
            VStack { ForEach(0..<20, id: \.self) { Text("row \($0)") } }
        }, in: testContext()))
        XCTAssertFalse(win32WarnedTooTallToScroll)
    }

    func testTallLazyContentDoesNotWarn() throws {
        win32WarnedTooTallToScroll = false
        _ = try XCTUnwrap(winRenderView(ScrollView {
            LazyVStack { ForEach(0..<5000, id: \.self) { Text("row \($0)") } }
        }, in: testContext()))
        XCTAssertFalse(win32WarnedTooTallToScroll)
    }
    #endif
}
