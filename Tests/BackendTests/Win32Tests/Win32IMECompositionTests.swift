import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// IME composition across rebuilds (#249). A full rebuild would recreate the
// Edit being composed in and lose the composition; it waits until the
// composition ends, as it waits for a slider drag. Composition is driven by
// sending WM_IME_STARTCOMPOSITION / WM_IME_ENDCOMPOSITION to the Edit, which
// is what the IME sends it; no IME needs to be installed.

// MARK: - Test harness

private var testWindow: HWND!
private var testHInstance: HINSTANCE!

private let testClassName: [WCHAR] = Array("SwiftUIIMECompositionTest".utf16) + [0]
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
    SetWindowSubclass(testWindow, imeRebuildDispatchProc, 92, 0)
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
private let imeRebuildDispatchProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
    if uMsg == WM_SWIFTUI_REBUILD {
        let ptr = UnsafeMutableRawPointer(bitPattern: Int(lParam))!
        let host = Unmanaged<Win32ViewHost>.fromOpaque(ptr).takeRetainedValue()
        host.rebuild()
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

private func tickText(in root: HWND) -> String {
    descendants(of: root)
        .first { className(of: $0) == "Static" && windowText(of: $0).hasPrefix("tick") }
        .map(windowText) ?? "?"
}

private func startComposition(_ edit: HWND) {
    SendMessageW(edit, UINT(WM_IME_STARTCOMPOSITION), 0, 0)
}

private func endComposition(_ edit: HWND) {
    SendMessageW(edit, UINT(WM_IME_ENDCOMPOSITION), 0, 0)
}

/// Hands the view's `@State` binding to the test.
private final class Probe {
    var n: Binding<Int>!
    func capture(_ b: Binding<Int>) { n = b }
}

/// A bold ticker can't take the narrow path, so each change is a full rebuild.
private struct TextFieldBesideBoldTickerView: View {
    let probe: Probe
    @State var n = 0
    @State var text = ""
    var body: some View {
        let _ = probe.capture($n)
        VStack {
            Text("tick \(n)").bold()
            TextField("Name", text: $text)
        }
    }
}

private struct AllTextInputsView: View {
    @State var a = ""
    @State var b = ""
    @State var c = ""
    @State var query = ""
    var body: some View {
        VStack {
            TextField("Field", text: $a)
            SecureField("Secret", text: $b)
            TextEditor(text: $c)
        }
        .searchable(text: $query)
    }
}

// MARK: - Tests

final class Win32IMECompositionTests: XCTestCase {

    override func tearDown() {
        cleanupChildren()
        super.tearDown()
    }

    func testFullRebuildDuringCompositionIsDeferredToItsEnd() {
        let p = Probe()
        let root = winRenderView(TextFieldBesideBoldTickerView(probe: p), in: testContext())!
        let edit = edits(in: root).first!
        startComposition(edit)
        for _ in 0..<3 {
            p.n.wrappedValue += 1
            pump(timeoutMs: 5)
        }
        pump()
        XCTAssertTrue(IsWindow(edit), "a full rebuild must not destroy the Edit mid-composition")
        XCTAssertEqual(tickText(in: root), "tick 0", "the full rebuild waits for the composition to end")

        endComposition(edit)
        pump()
        XCTAssertEqual(tickText(in: root), "tick 3", "the deferred rebuild runs when the composition ends")
        XCTAssertEqual(edits(in: root).count, 1)
    }

    func testLosingFocusEndsTheComposition() {
        let p = Probe()
        let root = winRenderView(TextFieldBesideBoldTickerView(probe: p), in: testContext())!
        let edit = edits(in: root).first!
        startComposition(edit)
        p.n.wrappedValue = 1
        pump()
        XCTAssertEqual(tickText(in: root), "tick 0")

        SendMessageW(edit, UINT(WM_KILLFOCUS), 0, 0)
        pump()
        XCTAssertEqual(tickText(in: root), "tick 1", "focus loss ends the composition, so the rebuild runs")
    }

    func testDestroyedComposingEditDoesNotHoldRebuildsBack() {
        let p = Probe()
        let root = winRenderView(TextFieldBesideBoldTickerView(probe: p), in: testContext())!
        let edit = edits(in: root).first!
        startComposition(edit)
        p.n.wrappedValue = 1
        pump()
        DestroyWindow(edit)
        pump()
        XCTAssertEqual(tickText(in: root), "tick 1", "the composing Edit's destruction releases the deferred rebuild")

        p.n.wrappedValue = 2
        pump()
        XCTAssertEqual(tickText(in: root), "tick 2", "later rebuilds aren't held back")
    }

    func testCompositionStateFollowsStartAndEnd() {
        let p = Probe()
        let root = winRenderView(TextFieldBesideBoldTickerView(probe: p), in: testContext())!
        let edit = edits(in: root).first!
        XCTAssertFalse(winIsComposing(edit))
        startComposition(edit)
        XCTAssertTrue(winIsComposing(edit))
        endComposition(edit)
        XCTAssertFalse(winIsComposing(edit))
    }

    func testRepeatedStartDoesNotNestTheInteraction() {
        let p = Probe()
        let root = winRenderView(TextFieldBesideBoldTickerView(probe: p), in: testContext())!
        let edit = edits(in: root).first!
        startComposition(edit)
        startComposition(edit)
        p.n.wrappedValue = 1
        pump()
        endComposition(edit)
        pump()
        XCTAssertEqual(tickText(in: root), "tick 1", "one end balances any number of starts")
    }

    func testEveryTextInputHasTheCompositionGuard() {
        let root = winRenderView(AllTextInputsView(), in: testContext())!
        let all = edits(in: root)
        XCTAssertEqual(all.count, 4, "TextField, SecureField, TextEditor and the search field")
        for edit in all {
            XCTAssertNotNil(imeCompositionGuard(of: edit))
        }
    }
}
