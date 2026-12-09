import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// #291: after a full rebuild, the focus and each Edit's selection go back to
// the text input of the same view (its identity in the pass), not to the
// Edit at the same index. When the focused view is gone, nothing is focused.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIFocusByIdentityTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, focusByIdentityTestProc, 97, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let focusByIdentityTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private func field(_ text: String, in root: HWND) throws -> HWND {
    try XCTUnwrap(edits(in: root).first { windowText(of: $0) == text }, "no field \"\(text)\"")
}

private func selection(of edit: HWND) -> [Int] {
    let sel = SendMessageW(edit, UINT(EM_GETSEL), 0, 0)
    return [Int(win32_LOWORD(DWORD_PTR(sel))), Int(win32_HIWORD(DWORD_PTR(sel)))]
}

/// The text of the focused Edit, or nil when no Edit has the focus.
private func focusedText(in root: HWND) -> String? {
    guard let focused = GetFocus(), edits(in: root).contains(focused) else { return nil }
    return windowText(of: focused)
}

private final class Probe {
    var showFirst: Binding<Bool>?
    var showB: Binding<Bool>?
    var order: Binding<[Int]>?
    var tick: Binding<Int>?
}

/// The issue's shape: A (optional) above B, then C.
private struct Fields: View {
    let probe: Probe
    @State var showFirst: Bool
    @State var showB = true
    @State var a = "aa"
    @State var b = "bee"
    @State var c = "sea"
    var body: some View {
        let _ = { probe.showFirst = $showFirst; probe.showB = $showB }()
        VStack {
            if showFirst { TextField("A", text: $a) }
            if showB { TextField("B", text: $b) }
            TextField("C", text: $c)
        }
    }
}

private struct Reordered: View {
    let probe: Probe
    @State var order = [1, 2, 3]
    var body: some View {
        let _ = { probe.order = $order }()
        VStack {
            ForEach(order, id: \.self) { id in
                TextField("f", text: .constant("f\(id)"))
            }
        }
    }
}

/// A field in a stateful child, below an input the parent inserts.
private struct ChildField: View {
    @State var text = "child"
    var body: some View { TextField("child", text: $text) }
}

private struct ParentOfChild: View {
    let probe: Probe
    @State var tick = 0
    @State var other = "other"
    var body: some View {
        let _ = { probe.tick = $tick }()
        VStack {
            ForEach(0..<tick, id: \.self) { _ in TextField("o", text: $other) }
            ChildField()
        }
    }
}


// MARK: - Other controls (phase 1b)

private final class ControlProbe {
    var clicked: [Int] = []
    var order: Binding<[Int]>?
    var showFirst: Binding<Bool>?
    var tick: Binding<Int>?
}

/// Buttons with one label: only their identity tells them apart.
private struct SameLabelButtons: View {
    let probe: ControlProbe
    @State var order = [1, 2, 3]
    var body: some View {
        let _ = { probe.order = $order }()
        VStack {
            ForEach(order, id: \.self) { id in
                Button("Go") { probe.clicked.append(id) }
            }
        }
    }
}

private struct Sliders: View {
    let probe: ControlProbe
    @State var showFirst = true
    var body: some View {
        let _ = { probe.showFirst = $showFirst }()
        VStack {
            if showFirst { Slider(value: .constant(0.1), in: 0...1) }
            Slider(value: .constant(0.2), in: 0...1)
            Slider(value: .constant(0.3), in: 0...1)
        }
    }
}

private struct Steppers: View {
    let probe: ControlProbe
    @State var showFirst = true
    var body: some View {
        let _ = { probe.showFirst = $showFirst }()
        VStack {
            if showFirst { Stepper("s1", value: .constant(1)) }
            Stepper("s2", value: .constant(2))
            Stepper("s3", value: .constant(3))
        }
    }
}

/// ForEach rows whose text changes, with the same ids.
private struct TickingRows: View {
    let probe: ControlProbe
    @State var tick = 0
    var body: some View {
        let _ = { probe.tick = $tick }()
        VStack {
            ForEach([1, 2, 3], id: \.self) { id in Text("row \(id) tick \(tick)") }
        }
    }
}

final class Win32FocusByIdentityTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    private func show<V: View>(_ view: V) throws -> HWND {
        let root = try XCTUnwrap(winRenderView(view, in: testContext()))
        SetWindowPos(root, nil, 0, 0, 400, 300, UINT(SWP_NOZORDER))
        pump()
        return root
    }

    private func focus(_ text: String, in root: HWND, select range: (Int, Int)) throws {
        let edit = try field(text, in: root)
        SetFocus(edit)
        SendMessageW(edit, UINT(EM_SETSEL), WPARAM(range.0), LPARAM(range.1))
        XCTAssertEqual(GetFocus(), edit)
    }

    private func set<T>(_ binding: Binding<T>?, _ value: T) {
        binding?.wrappedValue = value
        pump()
    }

    /// The issue's repro: removing the input above keeps the focus, and the
    /// caret, on B.
    func testRemovingAnInputAboveKeepsFocus() throws {
        let probe = Probe()
        let root = try show(Fields(probe: probe, showFirst: true))
        try focus("bee", in: root, select: (1, 2))
        set(probe.showFirst, false)
        XCTAssertEqual(edits(in: root).count, 2, "the rebuild didn't run")
        XCTAssertEqual(focusedText(in: root), "bee")
        XCTAssertEqual(selection(of: try field("bee", in: root)), [1, 2])
    }

    func testInsertingAnInputAboveKeepsFocus() throws {
        let probe = Probe()
        let root = try show(Fields(probe: probe, showFirst: false))
        try focus("bee", in: root, select: (0, 3))
        set(probe.showFirst, true)
        XCTAssertEqual(edits(in: root).count, 3)
        XCTAssertEqual(focusedText(in: root), "bee")
        XCTAssertEqual(selection(of: try field("bee", in: root)), [0, 3])
    }

    /// Focus follows the element when a ForEach of fields is reordered.
    func testReorderKeepsFocusOnTheElement() throws {
        let probe = Probe()
        let root = try show(Reordered(probe: probe))
        try focus("f2", in: root, select: (1, 1))
        set(probe.order, [3, 1, 2])
        XCTAssertEqual(edits(in: root).map(windowText), ["f3", "f1", "f2"])
        XCTAssertEqual(focusedText(in: root), "f2")
    }

    /// The focused input removed: no input gets the focus (the index match
    /// gave it to C).
    func testRemovingTheFocusedInputFocusesNoInput() throws {
        let probe = Probe()
        let root = try show(Fields(probe: probe, showFirst: true))
        try focus("bee", in: root, select: (0, 0))
        set(probe.showB, false)
        XCTAssertEqual(edits(in: root).count, 2)
        XCTAssertNil(focusedText(in: root))
    }

    /// An unfocused field's selection goes back to that field, not to the
    /// Edit now at its old index.
    func testSelectionStaysWithItsField() throws {
        let probe = Probe()
        let root = try show(Fields(probe: probe, showFirst: false))
        SendMessageW(try field("sea", in: root), UINT(EM_SETSEL), 1, 2)
        try focus("bee", in: root, select: (0, 0))
        set(probe.showFirst, true)
        XCTAssertEqual(selection(of: try field("sea", in: root)), [1, 2])
        XCTAssertEqual(selection(of: try field("bee", in: root)), [0, 0])
    }

    /// A field in a stateful child keeps the focus when the parent inserts
    /// an input above it.
    func testFieldInStatefulChildKeepsFocus() throws {
        let probe = Probe()
        let root = try show(ParentOfChild(probe: probe))
        try focus("child", in: root, select: (2, 4))
        set(probe.tick, 1)
        XCTAssertEqual(edits(in: root).count, 2)
        XCTAssertEqual(focusedText(in: root), "child")
        XCTAssertEqual(selection(of: try field("child", in: root)), [2, 4])
    }

    /// A field rendered outside any pass has no key (it falls back to the
    /// index); one rendered in a pass has one.
    func testOnlyFieldsRenderedInAPassAreKeyed() throws {
        let loose = try XCTUnwrap(winRenderView(TextField("x", text: .constant("loose")), in: testContext()))
        let looseEdit = className(of: loose) == "Edit" ? loose : try XCTUnwrap(edits(in: loose).first)
        XCTAssertNil(win32InputKey(of: looseEdit))
        let root = try show(Fields(probe: Probe(), showFirst: false))
        XCTAssertNotNil(win32InputKey(of: try field("bee", in: root)))
    }

    // MARK: Other controls (phase 1b)

    private func controls(_ name: String, in root: HWND) -> [HWND] {
        descendants(of: root).filter { className(of: $0) == name }
    }

    /// Same-label buttons, the one above the focused one removed: the focus
    /// stays on the button's view (the label match gave it to the button
    /// now at its old position).
    func testRemovingASameLabelButtonAboveKeepsFocus() throws {
        let probe = ControlProbe()
        let root = try show(SameLabelButtons(probe: probe))
        let buttons = descendants(of: root).filter { winButtonLabelText($0) == "Go" }
        XCTAssertEqual(buttons.count, 3)
        SetFocus(buttons[1])
        set(probe.order, [2, 3])
        XCTAssertFalse(IsWindow(buttons[1]), "the narrow path kept the windows")
        let focused = try XCTUnwrap(GetFocus())
        XCTAssertEqual(winButtonLabelText(focused), "Go")
        winCurrentButtonAction(focused)?()
        XCTAssertEqual(probe.clicked, [2], "the focus moved to another button")
    }

    /// Same-label buttons reordered: the rows' element ids are part of the
    /// narrow path's identity (#330), so the reorder rebuilds, and the focus
    /// follows the button's element.
    func testReorderedSameLabelButtonsKeepFocus() throws {
        let probe = ControlProbe()
        let root = try show(SameLabelButtons(probe: probe))
        let buttons = descendants(of: root).filter { winButtonLabelText($0) == "Go" }
        XCTAssertEqual(buttons.count, 3)
        SetFocus(buttons[1])
        set(probe.order, [3, 1, 2])
        XCTAssertFalse(buttons.contains { IsWindow($0) }, "the narrow path kept the windows in their slots")
        let focused = try XCTUnwrap(GetFocus())
        XCTAssertEqual(winButtonLabelText(focused), "Go")
        winCurrentButtonAction(focused)?()
        XCTAssertEqual(probe.clicked, [2], "the focus stayed with the slot")
    }

    /// The same rows with new text still update in place (#330 only adds
    /// the element ids to the narrow path's identity).
    func testUnchangedRowsStillUpdateInPlace() throws {
        let probe = ControlProbe()
        let root = try show(TickingRows(probe: probe))
        let rows = descendants(of: root).filter { windowText(of: $0).hasPrefix("row ") }
        XCTAssertEqual(rows.count, 3)
        set(probe.tick, 1)
        XCTAssertTrue(rows.allSatisfy { IsWindow($0) }, "the rows were rebuilt")
        XCTAssertEqual(rows.map(windowText), ["row 1 tick 1", "row 2 tick 1", "row 3 tick 1"])
    }

    /// The focused button removed: no button gets the focus.
    func testRemovingTheFocusedButtonFocusesNoButton() throws {
        let probe = ControlProbe()
        let root = try show(SameLabelButtons(probe: probe))
        let buttons = descendants(of: root).filter { winButtonLabelText($0) == "Go" }
        SetFocus(buttons[1])
        set(probe.order, [1, 3])
        let focused = GetFocus()
        XCTAssertFalse(focused.map { winButtonLabelText($0) == "Go" } ?? false, "a button took the focus")
    }

    /// A slider above removed: the focus stays on the same slider.
    func testRemovingASliderAboveKeepsFocus() throws {
        let probe = ControlProbe()
        let root = try show(Sliders(probe: probe))
        let sliders = descendants(of: root).filter { winSliderValue($0) != nil }
        XCTAssertEqual(sliders.count, 3)
        SetFocus(sliders[1])
        set(probe.showFirst, false)
        let focused = try XCTUnwrap(GetFocus())
        XCTAssertEqual(try XCTUnwrap(winSliderValue(focused)), 0.2, accuracy: 0.001)
    }

    /// A stepper's own button keeps the focus when a stepper above goes.
    func testRemovingAStepperAboveKeepsFocusInTheStepper() throws {
        let probe = ControlProbe()
        let root = try show(Steppers(probe: probe))
        func stepper(of hwnd: HWND) -> String? {
            var current: HWND? = hwnd
            while let c = current, c != root {
                if let label = descendants(of: c).map(windowText).first(where: { $0.hasPrefix("s") }) {
                    return label
                }
                current = GetParent(c)
            }
            return nil
        }
        let s2Buttons = descendants(of: root).filter {
            className(of: $0) == "Button" && stepper(of: $0)?.hasPrefix("s2") == true
        }
        let plus = try XCTUnwrap(s2Buttons.last)
        let plusText = windowText(of: plus)
        SetFocus(plus)
        set(probe.showFirst, false)
        let focused = try XCTUnwrap(GetFocus())
        XCTAssertEqual(className(of: focused), "Button")
        XCTAssertEqual(stepper(of: focused).map { String($0.prefix(2)) }, "s2")
        XCTAssertEqual(windowText(of: focused), plusText)
    }
}
