import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32

final class Win32GroupExpansionTests: XCTestCase {
    func testARowWithASpacerFillsTheWidthInsideAGroupOrForEach() throws {
        let instance = GetModuleHandleW(nil)!
        let root = "STATIC".withCString(encodedAs: UTF16.self) { name in
            CreateWindowExW(0, name, nil, DWORD(WS_OVERLAPPEDWINDOW), 0, 0, 600, 300, nil, nil, instance, nil)
        }!
        defer { DestroyWindow(root) }
        let context = RenderContext(parent: root, hInstance: instance)

        let row = HStack {
            Text("a")
            Spacer()
            Text("end")
        }
        let views: [any View] = [
            VStack { Group { row }.disabled(false) },
            VStack { ForEach([1], id: \.self) { _ in row }.disabled(false) },
        ]
        for view in views {
            let stack = try XCTUnwrap(winRenderView(view, in: context))
            SetWindowPos(stack, nil, 0, 0, 500, 100, UINT(SWP_NOZORDER | SWP_NOMOVE))
            let end = try XCTUnwrap(descendants(of: stack).first { text(of: $0) == "end" })
            var stackRect = RECT(), endRect = RECT()
            GetWindowRect(stack, &stackRect)
            GetWindowRect(end, &endRect)

            XCTAssertEqual(endRect.right - stackRect.left, 500, "\(type(of: view))")
        }
    }

    private func descendants(of parent: HWND) -> [HWND] {
        var result: [HWND] = []
        var child = GetWindow(parent, UINT(GW_CHILD))
        while let current = child {
            result.append(current)
            result += descendants(of: current)
            child = GetWindow(current, UINT(GW_HWNDNEXT))
        }
        return result
    }

    private func text(of window: HWND) -> String {
        var buffer = [WCHAR](repeating: 0, count: 64)
        GetWindowTextW(window, &buffer, Int32(buffer.count))
        return String(decodingCString: buffer, as: UTF16.self)
    }
}
