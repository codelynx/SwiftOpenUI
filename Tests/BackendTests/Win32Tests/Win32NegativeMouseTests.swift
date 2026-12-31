import XCTest
import Foundation
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// A captured drag that leaves a control above or to its left gets mouse
// messages with negative coordinates, so a negative lParam. Converting it
// with DWORD_PTR(lParam) trapped ("Negative value is not representable").

private var testWindow: HWND!
private let testClassName: [WCHAR] = Array("SwiftUINegativeMouseTest".utf16) + [0]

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

/// (x, y) packed as a mouse message's lParam, sign-extended as Windows does.
private func mouseLParam(_ x: Int16, _ y: Int16) -> LPARAM {
    LPARAM(Int32(bitPattern: UInt32(UInt16(bitPattern: y)) << 16 | UInt32(UInt16(bitPattern: x))))
}

final class Win32NegativeMouseTests: XCTestCase {
    override func tearDown() {
        ReleaseCapture()
        if let testWindow {
            while let child = GetWindow(testWindow, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        super.tearDown()
    }

    /// Dragging a slider out above and to the left of it goes to its minimum.
    func testASliderDraggedOutAboveAndLeft() throws {
        var value = 0.5
        let binding = Binding(get: { value }, set: { value = $0 })
        let root = try XCTUnwrap(winRenderView(Slider(value: binding, in: 0...1).frame(width: 200), in: testContext()))
        let slider = try XCTUnwrap(([root] + descendants(of: root)).first { winRefreshSlider($0, value: value, binding: nil) })
        XCTAssertLessThan(mouseLParam(-20, -20), 0)
        SendMessageW(slider, UINT(WM_LBUTTONDOWN), WPARAM(MK_LBUTTON), mouseLParam(100, 5))
        SendMessageW(slider, UINT(WM_MOUSEMOVE), WPARAM(MK_LBUTTON), mouseLParam(-20, -20))
        SendMessageW(slider, UINT(WM_LBUTTONUP), 0, mouseLParam(-20, -20))
        XCTAssertEqual(value, 0, accuracy: 0.001)
    }

    /// A split view's divider pressed and dragged out left of the window
    /// leaves the sidebar at its minimum width, not at a huge one.
    func testASplitViewDividerDraggedOutLeft() throws {
        let root = try XCTUnwrap(winRenderView(NavigationSplitView {
            Text("sidebar")
        } detail: {
            Text("detail")
        }.frame(width: 500, height: 300), in: testContext()))
        let split = try XCTUnwrap(([root] + descendants(of: root)).first { win32SplitViewState(of: $0) != nil },
                                  "no split view")
        let state = try XCTUnwrap(win32SplitViewState(of: split))
        let divider = Int16(state.layoutSidebarW + state.dividerWidth / 2)
        SendMessageW(split, UINT(WM_LBUTTONDOWN), WPARAM(MK_LBUTTON), mouseLParam(divider, 10))
        XCTAssertGreaterThan(state.draggingDivider, 0, "the press missed the divider at \(divider)")
        SendMessageW(split, UINT(WM_MOUSEMOVE), WPARAM(MK_LBUTTON), mouseLParam(-20, 10))
        SendMessageW(split, UINT(WM_LBUTTONUP), 0, mouseLParam(-20, 10))
        XCTAssertEqual(state.sidebarWidth, state.sidebarMinWidth, "a negative x read as a huge width")
    }

    /// Saving the input state of an Edit whose caret is past 65,535: EM_GETSEL's
    /// packed return value wrapped it (70,000 was saved as 4,464).
    func testSavingTheSelectionOfALongText() throws {
        // Created with the long text, which #547 made fail.
        var text = String(repeating: "a", count: 70_000)
        let binding = Binding(get: { text }, set: { text = $0 })
        let root = try XCTUnwrap(winRenderView(TextField("long", text: binding), in: testContext()))
        let edit = try XCTUnwrap(([root] + descendants(of: root)).first { hwnd in
            var name = [WCHAR](repeating: 0, count: 32)
            GetClassNameW(hwnd, &name, 32)
            return String(decodingCString: name, as: UTF16.self).lowercased() == "edit"
        })
        XCTAssertEqual(GetWindowTextLengthW(edit), 70_000)
        SendMessageW(edit, UINT(EM_SETSEL), 70_000, 70_000)
        let snapshot = saveInputState(in: testWindow)
        let saved = try XCTUnwrap(snapshot.editStates.first { $0.window == edit })
        XCTAssertEqual([saved.selStart, saved.selEnd], [70_000, 70_000])
        _ = text
    }

    /// A TextField, SecureField or TextEditor created with a text longer
    /// than 65,535 characters is drawn with all of it (#547), and the user
    /// can type past 30,000 characters.
    func testTextFieldsWithVeryLongText() throws {
        var wrong: [String] = []
        for n in [65_535, 65_536, 70_000] {
            let text = String(repeating: "x", count: n)
            let views: [(String, AnyView)] = [
                ("TextField", AnyView(TextField("t", text: .constant(text)))),
                ("SecureField", AnyView(SecureField("t", text: .constant(text)))),
                ("TextEditor", AnyView(TextEditor(text: .constant(text)))),
            ]
            for (name, view) in views {
                guard let root = winRenderView(view, in: testContext()) else {
                    wrong.append("\(name) \(n): not created")
                    continue
                }
                defer { DestroyWindow(root) }
                guard let edit = ([root] + descendants(of: root)).first(where: { hwnd in
                    var buffer = [WCHAR](repeating: 0, count: 32)
                    GetClassNameW(hwnd, &buffer, 32)
                    return String(decodingCString: buffer, as: UTF16.self).lowercased() == "edit"
                }) else {
                    wrong.append("\(name) \(n): no Edit")
                    continue
                }
                if GetWindowTextLengthW(edit) != n { wrong.append("\(name) \(n): \(GetWindowTextLengthW(edit)) characters") }
                if SendMessageW(edit, UINT(EM_GETLIMITTEXT), 0, 0) <= 70_000 {
                    wrong.append("\(name) \(n): limit \(SendMessageW(edit, UINT(EM_GETLIMITTEXT), 0, 0))")
                }
            }
        }
        XCTAssertEqual(wrong, [], wrong.joined(separator: "\n"))
    }
}
