import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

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
        SetWindowSubclass(testWindow, layeredTestProc, 112, 0)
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

private func pump(timeoutMs: DWORD = 30) {
    let start = GetTickCount()
    var msg = MSG()
    repeat {
        while PeekMessageW(&msg, nil, 0, 0, UINT(PM_REMOVE)) {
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

private final class FadeProbe { var faded: Binding<Bool>? }

private struct FadingField: View {
    let probe: FadeProbe
    @State var faded = false
    @State var text = ""
    var body: some View {
        let _ = { probe.faded = $faded }()
        TextField("Name", text: $text).opacity(faded ? 0.2 : 1).animation(.linear(duration: 0.3), value: faded)
    }
}

// Layered child windows (WS_EX_LAYERED on WS_CHILD) need the executable
// linked at subsystem 6.2; the test bundle is (`win32SubsystemLinkerSettings`
// in Package.swift). `.opacity` uses them to fade native controls.
final class Win32LayeredWindowsTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        _ = consumePendingAnimation()
        super.tearDown()
    }

    func testLayeredChildWindowsAreAvailable() {
        XCTAssertTrue(win32LayeredChildrenSupported,
                      "link with -Xlinker /SUBSYSTEM:CONSOLE,6.02 (Package.swift win32SubsystemLinkerSettings)")
    }

    func testTheExecutableSaysWindows8() throws {
        let module = try XCTUnwrap(GetModuleHandleW(nil))
        let base = UnsafeRawPointer(module)
        let peOffset = Int(base.load(fromByteOffset: 0x3C, as: UInt32.self))
        let optional = peOffset + 24
        let major = base.load(fromByteOffset: optional + 48, as: UInt16.self)
        let minor = base.load(fromByteOffset: optional + 50, as: UInt16.self)
        XCTAssertGreaterThanOrEqual(Int(major) * 100 + Int(minor), 602, "subsystem version \(major).\(minor)")
    }

    /// A faded Button is the button itself, layered at the opacity: it
    /// still clicks, and layout sees the same window as without the fade.
    func testAFadedButtonIsLayeredAndStillClicks() throws {
        var pressed = 0
        let plain = try XCTUnwrap(winRenderView(Button("Save") { pressed += 1 }, in: testContext()))
        XCTAssertNil(layeredAlpha(plain), "an unfaded button isn't layered")
        let faded = try XCTUnwrap(winRenderView(Button("Save") { pressed += 1 }.opacity(0.4), in: testContext()))
        XCTAssertEqual(className(of: faded), className(of: plain), "no wrapper")
        XCTAssertEqual(layeredAlpha(faded), 102)
        // The same window keeps its action.
        try XCTUnwrap(winCurrentButtonAction(faded), "the faded button keeps its action")()
        XCTAssertEqual(pressed, 1, "it still works")
        XCTAssertTrue(IsWindowEnabled(faded))
    }

    func testNestedOpacitiesMultiply() throws {
        let hwnd = try XCTUnwrap(winRenderView(Toggle("On", isOn: .constant(true)).opacity(0.5).opacity(0.5),
                                               in: testContext()))
        XCTAssertEqual(layeredAlpha(hwnd), 64)
    }

    /// A stack with a native control fades as a whole, text included.
    func testAMixedStackFadesAsOneWindow() throws {
        let hwnd = try XCTUnwrap(winRenderView(VStack { Text("Label"); Button("Go") {} }.opacity(0.5),
                                               in: testContext()))
        XCTAssertEqual(layeredAlpha(hwnd), 128)
        XCTAssertTrue(descendants(of: hwnd).allSatisfy { layeredAlpha($0) == nil }, "only the stack is layered")
    }

    func testFullOpacityChangesNothing() throws {
        let hwnd = try XCTUnwrap(winRenderView(Button("Go") {}.opacity(1), in: testContext()))
        XCTAssertNil(layeredAlpha(hwnd))
    }

    /// A TextField fades from its last opacity under an animation.
    func testAFieldFadesFromItsLastOpacity() throws {
        let probe = FadeProbe()
        _ = try XCTUnwrap(winRenderView(FadingField(probe: probe), in: testContext()))
        func field() throws -> HWND { try XCTUnwrap(descendants(of: testWindow).first { className(of: $0) == "Edit" }) }
        XCTAssertNil(layeredAlpha(try field()), "appears unfaded")
        try XCTUnwrap(probe.faded).wrappedValue = true
        pump(timeoutMs: 120)
        let midway = try XCTUnwrap(layeredAlpha(try field()))
        XCTAssertLessThan(midway, 250, "on its way")
        XCTAssertGreaterThan(midway, 55, "not there yet")
        pump(timeoutMs: 400)
        XCTAssertEqual(layeredAlpha(try field()), 51, "arrived at 0.2")
    }
}
