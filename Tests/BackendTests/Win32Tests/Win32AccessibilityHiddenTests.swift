import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

final class Win32AccessibilityHiddenTests: XCTestCase {
    func testHiddenViewIsMarkedForScreenReaders() throws {
        let context = try window()
        defer { DestroyWindow(context.parent) }

        let shown = try XCTUnwrap(winRenderView(Text("a").accessibilityHidden(false), in: context))
        let hidden = try XCTUnwrap(winRenderView(Text("a").accessibilityHidden(true), in: context))

        XCTAssertEqual(win32_IsAccessibleInvisible(shown), 0)
        XCTAssertNotEqual(win32_IsAccessibleInvisible(hidden), 0)
    }

    func testAnInnerHiddenViewStaysHidden() throws {
        let context = try window()
        defer { DestroyWindow(context.parent) }

        let stack = try XCTUnwrap(winRenderView(
            VStack { Text("a").accessibilityHidden(true) }.accessibilityHidden(false), in: context))

        XCTAssertNotEqual(win32_IsAccessibleInvisible(try XCTUnwrap(text("a", under: stack))), 0)
    }

    func testAKeptLazyRowShowsAgain() throws {
        let context = try window()
        defer { DestroyWindow(context.parent) }
        SetWindowSubclass(context.parent, accessibilityHiddenTestProc, 736, 0)
        let probe = HiddenProbe()

        _ = winRenderView(HiddenList(probe: probe), in: context)
        pump()
        XCTAssertNotEqual(win32_IsAccessibleInvisible(try XCTUnwrap(text("row", under: context.parent))), 0)

        try XCTUnwrap(probe.isHidden).wrappedValue = false
        pump()
        XCTAssertEqual(win32_IsAccessibleInvisible(try XCTUnwrap(text("row", under: context.parent))), 0)
    }

    func testARowBuiltAfterScrollingIsHidden() throws {
        let context = try window()
        defer { DestroyWindow(context.parent) }
        SetWindowSubclass(context.parent, accessibilityHiddenTestProc, 736, 0)

        _ = winRenderView(
            ScrollView { LazyVStack { ForEach(0..<200, id: \.self) { Text("row \($0)") } } }
                .frame(width: 200, height: 100)
                .accessibilityHidden(true),
            in: context)
        pump()
        XCTAssertNil(text("row 199", under: context.parent))

        let scroll = try XCTUnwrap(scroller(under: context.parent))
        SendMessageW(scroll, UINT(WM_VSCROLL), WPARAM(SB_BOTTOM), 0)
        pump()
        SendMessageW(scroll, UINT(WM_VSCROLL), WPARAM(SB_BOTTOM), 0)
        pump()

        let row = try XCTUnwrap(text("row 199", under: context.parent))
        XCTAssertNotEqual(win32_IsAccessibleInvisible(row), 0)
    }

    private func scroller(under parent: HWND) -> HWND? {
        var child = GetWindow(parent, UINT(GW_CHILD))
        while let current = child {
            var buffer = [WCHAR](repeating: 0, count: 64)
            GetClassNameW(current, &buffer, Int32(buffer.count))
            if String(decodingCString: buffer, as: UTF16.self) == "SwiftUIScrollView" { return current }
            if let found = scroller(under: current) { return found }
            child = GetWindow(current, UINT(GW_HWNDNEXT))
        }
        return nil
    }

    private func window() throws -> RenderContext {
        let instance = GetModuleHandleW(nil)!
        let root = try XCTUnwrap("STATIC".withCString(encodedAs: UTF16.self) { name in
            CreateWindowExW(0, name, nil, DWORD(WS_OVERLAPPEDWINDOW), 0, 0, 400, 300, nil, nil, instance, nil)
        })
        return RenderContext(parent: root, hInstance: instance)
    }

    private func pump() {
        var message = MSG()
        let start = GetTickCount()
        repeat {
            while PeekMessageW(&message, nil, 0, 0, UINT(PM_REMOVE)) {
                TranslateMessage(&message)
                DispatchMessageW(&message)
            }
            Sleep(1)
        } while GetTickCount() - start < 200
    }

    private func text(_ wanted: String, under parent: HWND) -> HWND? {
        var child = GetWindow(parent, UINT(GW_CHILD))
        while let current = child {
            var buffer = [WCHAR](repeating: 0, count: 64)
            GetWindowTextW(current, &buffer, Int32(buffer.count))
            if String(decodingCString: buffer, as: UTF16.self) == wanted { return current }
            if let found = text(wanted, under: current) { return found }
            child = GetWindow(current, UINT(GW_HWNDNEXT))
        }
        return nil
    }
}

private final class HiddenProbe {
    var isHidden: Binding<Bool>?
}

private struct HiddenList: View {
    let probe: HiddenProbe
    @State private var isHidden = true

    var body: some View {
        probe.isHidden = $isHidden
        return ScrollView {
            LazyVStack { Text("row") }
        }
        .accessibilityHidden(isHidden)
    }
}

private let accessibilityHiddenTestProc: SUBCLASSPROC = { hwnd, uMsg, wParam, lParam, _, _ in
    if uMsg == WM_SWIFTUI_REBUILD, let pointer = UnsafeMutableRawPointer(bitPattern: Int(lParam)) {
        Unmanaged<Win32ViewHost>.fromOpaque(pointer).takeRetainedValue().rebuild()
        return 0
    }
    if uMsg == WM_SWIFTUI_INVOKE {
        dispatchInvoke(lParam: lParam)
        return 0
    }
    return DefSubclassProc(hwnd, uMsg, wParam, lParam)
}
