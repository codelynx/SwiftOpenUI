import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// @FocusState changes reach the view (#276). Setting focus from code (a
// button) schedules a rebuild; the host's unchanged-inputs check must see the
// focus change and not skip that rebuild. The rebuild also destroys the
// focused Edit, which sends it WM_KILLFOCUS; that must not clear the state
// while the new body is built. A focus change from an event (a click, a
// control taking focus) rebuilds too, once, without looping.

// MARK: - Test harness

private var testWindow: HWND!
private var testHInstance: HINSTANCE!

private let testClassName: [WCHAR] = Array("SwiftUIFocusStateRebuildTest".utf16) + [0]
private var testClassRegistered = false

private func ensureTestWindow() {
    guard testWindow == nil else { return }
    testHInstance = GetModuleHandleW(nil)!

    if !testClassRegistered {
        testClassRegistered = true
        var wc = WNDCLASSEXW()
        wc.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
        wc.lpfnWndProc = DefWindowProcW
        wc.hInstance = testHInstance
        wc.hbrBackground = GetSysColorBrush(COLOR_WINDOW)
        testClassName.withUnsafeBufferPointer { ptr in
            wc.lpszClassName = ptr.baseAddress!
            RegisterClassExW(&wc)
        }
    }

    testWindow = testClassName.withUnsafeBufferPointer { ptr in
        CreateWindowExW(
            0, ptr.baseAddress!, nil,
            DWORD(WS_OVERLAPPEDWINDOW),
            0, 0, 600, 400,
            nil, nil, testHInstance, nil
        )
    }
    SetWindowSubclass(testWindow, focusRebuildDispatchProc, 92, 0)
}

private func testContext() -> RenderContext {
    ensureTestWindow()
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

private func cleanupChildren() {
    guard let parent = testWindow else { return }
    while let child = GetWindow(parent, UINT(GW_CHILD)) {
        DestroyWindow(child)
    }
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD handling (Win32Backend.swift).
private let focusRebuildDispatchProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
    if uMsg == WM_SWIFTUI_REBUILD {
        let ptr = UnsafeMutableRawPointer(bitPattern: Int(lParam))!
        let host = Unmanaged<Win32ViewHost>.fromOpaque(ptr).takeRetainedValue()
        host.rebuild()
        return 0
    }
    return DefSubclassProc(hwnd, uMsg, wParam, lParam)
}

/// Dispatches messages until `timeoutMs` has passed. Checks the time
/// between messages too, so a rebuild loop (each rebuild posting the next)
/// ends the pump instead of hanging the test.
private func pump(timeoutMs: DWORD = 30) {
    let start = GetTickCount()
    var msg = MSG()
    repeat {
        while (GetTickCount() - start) < timeoutMs,
              PeekMessageW(&msg, nil, 0, 0, UINT(PM_REMOVE)) {
            TranslateMessage(&msg)
            DispatchMessageW(&msg)
        }
        Sleep(1)
    } while (GetTickCount() - start) < timeoutMs
}

private func className(of hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 64)
    guard GetClassNameW(hwnd, &buffer, Int32(buffer.count)) > 0 else { return "" }
    return String(decodingCString: buffer, as: UTF16.self)
}

private func windowText(of hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 256)
    GetWindowTextW(hwnd, &buffer, Int32(buffer.count))
    return String(decodingCString: buffer, as: UTF16.self)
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

private func edits(in root: HWND) -> [HWND] {
    descendants(of: root).filter { className(of: $0) == "Edit" }
}

private func labelText(in root: HWND, prefix: String) -> String {
    descendants(of: root)
        .first { className(of: $0) == "Static" && windowText(of: $0).hasPrefix(prefix) }
        .map(windowText) ?? "?"
}

private enum Field: Hashable { case name, email }

/// Hands the view's focus bindings to the test, as a button action would use them.
private final class FocusProbe {
    var field: FocusState<Field?>!
    var flag: FocusState<Bool>!
    var showEmail: Binding<Bool>!
    var bodyCount = 0
}

private struct FocusLabelsView: View {
    let probe: FocusProbe
    @FocusState private var focusedField: Field?
    @FocusState private var isFocused: Bool
    @State private var name = ""
    @State private var email = ""
    @State private var other = ""
    @State private var showEmail = true
    var body: some View {
        let _ = { probe.field = $focusedField; probe.flag = $isFocused; probe.showEmail = $showEmail; probe.bodyCount += 1 }()
        VStack {
            TextField("Name", text: $name).focused($focusedField, equals: .name)
            if showEmail {
                TextField("Email", text: $email).focused($focusedField, equals: .email)
            }
            Text("Active: \(focusedField.map { "\($0)" } ?? "none")")
            TextField("Other", text: $other).focused($isFocused)
            Text("Focused: \(isFocused ? "YES" : "NO")")
        }
    }
}

final class Win32FocusStateRebuildTests: XCTestCase {

    override func tearDown() {
        cleanupChildren()
        super.tearDown()
    }

    func testEnumFocusSetFromCodeReachesTheView() {
        let p = FocusProbe()
        let root = winRenderView(FocusLabelsView(probe: p), in: testContext())!
        pump()
        XCTAssertEqual(labelText(in: root, prefix: "Active:"), "Active: none")

        p.field.wrappedValue = .email
        pump()
        XCTAssertEqual(labelText(in: root, prefix: "Active:"), "Active: email")

        p.field.wrappedValue = nil
        pump()
        XCTAssertEqual(labelText(in: root, prefix: "Active:"), "Active: none")
    }

    func testBoolFocusSetFromCodeReachesTheView() {
        let p = FocusProbe()
        let root = winRenderView(FocusLabelsView(probe: p), in: testContext())!
        pump()
        XCTAssertEqual(labelText(in: root, prefix: "Focused:"), "Focused: NO")

        p.flag.wrappedValue = true
        pump()
        XCTAssertEqual(labelText(in: root, prefix: "Focused:"), "Focused: YES")

        p.flag.wrappedValue = false
        pump()
        XCTAssertEqual(labelText(in: root, prefix: "Focused:"), "Focused: NO")
        XCTAssertFalse(p.flag.wrappedValue)
    }

    func testRebuildKeepsTheFocusedFieldsState() {
        let p = FocusProbe()
        let root = winRenderView(FocusLabelsView(probe: p), in: testContext())!
        p.field.wrappedValue = .name
        pump()
        XCTAssertEqual(labelText(in: root, prefix: "Active:"), "Active: name")

        // An unrelated change rebuilds and replaces the focused Edit.
        p.flag.storage.setValue(false)
        p.showEmail.wrappedValue = true
        p.field.storage.host?.scheduleRebuild()
        pump()
        XCTAssertEqual(labelText(in: root, prefix: "Active:"), "Active: name",
                       "the body is built while the focus state is still set")
        XCTAssertEqual(p.field.wrappedValue, .name, "focus restore keeps it set")
    }

    func testRemovingTheFocusedFieldClearsItsState() {
        let p = FocusProbe()
        _ = winRenderView(FocusLabelsView(probe: p), in: testContext())!
        p.field.wrappedValue = .email
        pump()
        XCTAssertEqual(p.field.wrappedValue, .email)

        p.showEmail.wrappedValue = false
        pump()
        XCTAssertNil(p.field.wrappedValue, "the focused field is gone, so nothing is focused")
    }

    // MARK: Focus events

    func testFocusFromAnEventReachesTheView() {
        let p = FocusProbe()
        let root = winRenderView(FocusLabelsView(probe: p), in: testContext())!
        pump()
        SetFocus(edits(in: root)[1])   // Email, as a click would focus it
        pump()
        XCTAssertEqual(p.field.wrappedValue, .email)
        XCTAssertEqual(labelText(in: root, prefix: "Active:"), "Active: email")

        SetFocus(edits(in: root)[2])   // the Bool field
        pump()
        XCTAssertEqual(labelText(in: root, prefix: "Active:"), "Active: none")
        XCTAssertEqual(labelText(in: root, prefix: "Focused:"), "Focused: YES")

        SetFocus(testWindow)           // focus leaves the fields
        pump()
        XCTAssertEqual(labelText(in: root, prefix: "Focused:"), "Focused: NO")
    }

    func testAFocusEventRebuildsOnceWithoutLooping() {
        let p = FocusProbe()
        let root = winRenderView(FocusLabelsView(probe: p), in: testContext())!
        pump()
        // What one ordinary rebuild costs in body evaluations.
        var start = p.bodyCount
        p.showEmail.wrappedValue = true
        p.field.storage.host?.scheduleRebuild()
        pump(timeoutMs: 200)
        let oneRebuild = p.bodyCount - start
        XCTAssertGreaterThan(oneRebuild, 0)

        start = p.bodyCount
        SetFocus(edits(in: root)[1])
        pump(timeoutMs: 500)
        XCTAssertEqual(p.bodyCount - start, oneRebuild,
                       "the rebuild restores focus to the new Edit; that must not rebuild again")
    }
}
