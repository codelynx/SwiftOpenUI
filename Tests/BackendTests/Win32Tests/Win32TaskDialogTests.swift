import XCTest
import Foundation
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// Alerts and confirmation dialogs are task dialogs with their own buttons.
// Escape follows SwiftUI on macOS (measured on macOS 27.3.1):
// - alert with a cancel button: runs the cancel action, closes;
// - alert with one plain button, or only OK: stays, nothing runs;
// - alert with a plain and a destructive button: closes, no action runs;
// - confirmationDialog without a cancel button: closes, no action runs.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUITaskDialogTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, taskDialogTestProc, 97, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

private let taskDialogTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private func pump(_ ms: DWORD = 80) {
    let start = GetTickCount()
    var msg = MSG()
    repeat {
        while PeekMessageW(&msg, nil, 0, 0, UINT(PM_REMOVE)) {
            TranslateMessage(&msg)
            DispatchMessageW(&msg)
        }
        Sleep(1)
    } while GetTickCount() - start < ms
}

private final class Probe {
    var log: [String] = []
    var isOpen: Binding<Bool>!
}

// MARK: Driving a real task dialog

/// What the timer does to the open task dialog, step by step.
private var dialogSteps: [(HWND) -> Void] = []
/// Whether a task dialog was open at each step.
private var dialogSeen: [Bool] = []
/// Whether the timer had to end a dialog its steps left open.
private var dialogEnded = false
/// The current test's timer; another test's that's still alive is ignored.
private var dialogTimer: UINT_PTR = 0

private func startDialogTimer() {
    if dialogTimer != 0 { KillTimer(nil, dialogTimer) }
    dialogTimer = SetTimer(nil, 0, 200, dialogTimerProc)
}

/// The task dialog this thread shows, owned by the test window.
private func openTaskDialog() -> HWND? {
    var found: HWND?
    var window = GetTopWindow(nil)
    while let w = window {
        var name = [WCHAR](repeating: 0, count: 32)
        GetClassNameW(w, &name, 32)
        if String(decodingCString: name, as: UTF16.self) == "#32770", GetWindow(w, UINT(GW_OWNER)) == testWindow {
            found = w
            break
        }
        window = GetWindow(w, UINT(GW_HWNDNEXT))
    }
    return found
}

private let dialogTimerProc: TIMERPROC = { _, _, timer, _ in
    guard timer == dialogTimer else {
        KillTimer(nil, timer)
        return
    }
    let dialog = openTaskDialog()
    dialogSeen.append(dialog != nil)
    guard let dialog else {
        KillTimer(nil, timer)
        return
    }
    // Out of steps with the dialog still open: end it, so the test fails
    // instead of hanging.
    guard !dialogSteps.isEmpty else {
        KillTimer(nil, timer)
        dialogEnded = true
        EndDialog(dialog, 2)
        return
    }
    dialogSteps.removeFirst()(dialog)
}

private func pressEscape(_ dialog: HWND) {
    // As the dialog manager sees a key: through the modal loop.
    let focus = GetFocus() ?? dialog
    PostMessageW(focus, UINT(WM_KEYDOWN), WPARAM(VK_ESCAPE), 1)
    PostMessageW(focus, UINT(WM_KEYUP), WPARAM(VK_ESCAPE), LPARAM(bitPattern: 0xC000_0001))
}

/// TDM_CLICK_BUTTON.
private func click(_ dialog: HWND, id: Int) {
    SendMessageW(dialog, UINT(WM_USER + 102), WPARAM(id), 0)
}

final class Win32TaskDialogTests: XCTestCase {
    override func tearDown() {
        win32DialogTestHook = nil
        dialogSteps = []
        XCTAssertFalse(dialogEnded, "a task dialog stayed open after its steps")
        dialogEnded = false
        dialogSeen = []
        if dialogTimer != 0 { KillTimer(nil, dialogTimer); dialogTimer = 0 }
        if let testWindow {
            while let child = GetWindow(testWindow, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    // MARK: The buttons, Escape and Return

    /// As SwiftUI on macOS builds a dialog (measured): only OK without
    /// buttons; a Cancel added when there is none and it's a confirmation
    /// dialog or has a destructive button; Escape presses the cancel button,
    /// and without one the dialog stays; Return presses the first button
    /// that isn't the cancel one, unless it's destructive (then the Cancel,
    /// since a task dialog always has a default).
    func testTheButtonsEscapeAndReturn() {
        func build(_ labels: [String], alert: Bool) -> (labels: [String], escape: Bool, returnPresses: String?) {
            let buttons = labels.map { label -> AlertButton in
                switch label {
                case "Delete": return AlertButton(label, role: .destructive)
                case "Cancel", "No": return AlertButton(label, role: .cancel)
                default: return AlertButton(label)
                }
            }
            let request = Win32DialogRequest(title: "t", message: "", buttons: buttons, isAlert: alert)
            return (request.buttons.map(\.label), request.allowsCancel, request.defaultIndex.map { request.buttons[$0].label })
        }
        // The coordinator's measured table (* Return, ^ Escape); "No" and
        // "Cancel" are cancel buttons here.
        let cases: [([String], Bool, [String], Bool, String?)] = [
            ([], true, ["OK"], false, "OK"),                                  // OK*
            (["A", "B"], true, ["A", "B"], false, "A"),                       // A* B
            (["Go", "No"], true, ["Go", "No"], true, "Go"),                   // Go* No^
            (["Delete"], true, ["Delete", "Cancel"], true, "Cancel"),         // Del Cancel^
            (["Delete", "Go"], true, ["Delete", "Go", "Cancel"], true, "Cancel"), // Del Go Cancel^
            (["Go", "Delete"], true, ["Go", "Delete", "Cancel"], true, "Go"), // Go* Del Cancel^
            ([], false, ["OK"], false, "OK"),                                 // OK*
            (["Go"], false, ["Go", "Cancel"], true, "Go"),                    // Go* Cancel^
            (["Delete"], false, ["Delete", "Cancel"], true, "Cancel"),        // Del Cancel^
            (["Delete", "Cancel"], true, ["Delete", "Cancel"], true, "Cancel"),
            (["Go", "Cancel"], true, ["Go", "Cancel"], true, "Go"),
        ]
        for (given, alert, labels, escape, returnPresses) in cases {
            let built = build(given, alert: alert)
            let name = "\(alert ? "alert" : "dialog") \(given)"
            XCTAssertEqual(built.labels, labels, "\(name): buttons")
            XCTAssertEqual(built.escape, escape, "\(name): Escape")
            XCTAssertEqual(built.returnPresses, returnPresses, "\(name): Return")
        }
    }

    // MARK: Alerts

    func testAnAlertShowsItsButtonsAndRunsTheOnePressed() throws {
        let p = Probe()
        var requests: [Win32DialogRequest] = []
        win32DialogTestHook = { requests.append($0); return 1 }
        _ = try XCTUnwrap(winRenderView(AlertPresenter(probe: p, buttons: [
            AlertButton("Keep") { p.log.append("keep") },
            AlertButton("Delete", role: .destructive) { p.log.append("delete") },
            AlertButton("Cancel", role: .cancel) { p.log.append("cancel") },
        ]), in: testContext()))
        pump()
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(request.title, "Delete it?")
        XCTAssertEqual(request.message, "It can't be undone.")
        XCTAssertEqual(request.buttons.map(\.label), ["Keep", "Delete", "Cancel"])
        XCTAssertTrue(request.allowsCancel)
        XCTAssertEqual(p.log, ["delete"])
        XCTAssertEqual(p.isOpen.wrappedValue, false)
    }

    func testEscapeOnAnAlertRunsItsCancelAction() throws {
        let p = Probe()
        win32DialogTestHook = { _ in nil }
        _ = try XCTUnwrap(winRenderView(AlertPresenter(probe: p, buttons: [
            AlertButton("Delete", role: .destructive) { p.log.append("delete") },
            AlertButton("Cancel", role: .cancel) { p.log.append("cancel") },
        ]), in: testContext()))
        pump()
        XCTAssertEqual(p.log, ["cancel"])
        XCTAssertEqual(p.isOpen.wrappedValue, false)
    }

    /// [Keep, Delete] gets a Cancel with no action, which Escape presses.
    func testEscapeOnAnAlertWithADestructiveButtonRunsNothing() throws {
        let p = Probe()
        win32DialogTestHook = { _ in nil }
        _ = try XCTUnwrap(winRenderView(AlertPresenter(probe: p, buttons: [
            AlertButton("Keep") { p.log.append("keep") },
            AlertButton("Delete", role: .destructive) { p.log.append("delete") },
        ]), in: testContext()))
        pump()
        XCTAssertEqual(p.log, [])
        XCTAssertEqual(p.isOpen.wrappedValue, false)
    }

    func testAnAlertWithoutButtonsHasOK() throws {
        let p = Probe()
        var requests: [Win32DialogRequest] = []
        win32DialogTestHook = { requests.append($0); return 0 }
        _ = try XCTUnwrap(winRenderView(AlertPresenter(probe: p, buttons: []), in: testContext()))
        pump()
        XCTAssertEqual(requests.first?.buttons.map(\.label), ["OK"])
        XCTAssertEqual(requests.first?.allowsCancel, false)
    }

    // MARK: Confirmation dialogs

    func testAConfirmationDialogRunsTheButtonPressed() throws {
        let p = Probe()
        var requests: [Win32DialogRequest] = []
        win32DialogTestHook = { requests.append($0); return 1 }
        _ = try XCTUnwrap(winRenderView(DialogPresenter(probe: p, buttons: [
            AlertButton("Save") { p.log.append("save") },
            AlertButton("Discard", role: .destructive) { p.log.append("discard") },
            AlertButton("Cancel", role: .cancel) { p.log.append("cancel") },
        ]), in: testContext()))
        pump()
        XCTAssertEqual(requests.first?.title, "Close the file?")
        XCTAssertEqual(requests.first?.buttons.map(\.label), ["Save", "Discard", "Cancel"])
        XCTAssertEqual(p.log, ["discard"])
        XCTAssertEqual(p.isOpen.wrappedValue, false)
    }

    func testEscapeOnAConfirmationDialog() throws {
        for (buttons, expected) in [
            ([AlertButton("Save"), AlertButton("Cancel", role: .cancel)], ["cancel"]),
            ([AlertButton("Save")], []),
        ] {
            let p = Probe()
            win32DialogTestHook = { _ in nil }
            let logged = buttons.map { b in AlertButton(b.label, role: b.role) { p.log.append(b.label.lowercased()) } }
            _ = try XCTUnwrap(winRenderView(DialogPresenter(probe: p, buttons: logged), in: testContext()))
            pump()
            XCTAssertEqual(p.log, expected, "\(buttons.map(\.label))")
            XCTAssertEqual(p.isOpen.wrappedValue, false)
            tearDown()
        }
    }

    // MARK: The real task dialog

    /// Escape closes a task dialog that allows it, as no button.
    func testARealTaskDialogClosesOnEscapeWhenAllowed() throws {
        _ = testContext()
        dialogSteps = [pressEscape, { click($0, id: 100) }]
        startDialogTimer()
        let chosen = win32RunDialog(root: testWindow, Win32DialogRequest(
            title: "Delete it?", message: "", buttons: [AlertButton("Delete"), AlertButton("Cancel", role: .cancel)],
            isAlert: true))
        XCTAssertEqual(dialogSeen.first, true, "no task dialog opened")
        XCTAssertNil(chosen, "Escape didn't close it as no button")
    }

    /// One that doesn't stays open on Escape; a button closes it.
    func testARealTaskDialogStaysOnEscapeWhenNotAllowed() throws {
        _ = testContext()
        dialogSteps = [pressEscape, { click($0, id: 100) }]
        startDialogTimer()
        let chosen = win32RunDialog(root: testWindow, Win32DialogRequest(
            title: "Saved", message: "", buttons: [AlertButton("OK")], isAlert: true))
        XCTAssertEqual(dialogSeen.prefix(2), [true, true], "it closed on Escape")
        XCTAssertEqual(chosen, 0)
    }

    /// The buttons are the request's, the cancel one last.
    func testARealTaskDialogHasTheButtons() throws {
        _ = testContext()
        var labels: [String] = []
        dialogSteps = [{ dialog in
            func collect(_ parent: HWND) {
                var c = GetWindow(parent, UINT(GW_CHILD))
                while let w = c {
                    var name = [WCHAR](repeating: 0, count: 32)
                    GetClassNameW(w, &name, 32)
                    if String(decodingCString: name, as: UTF16.self) == "Button" {
                        var text = [WCHAR](repeating: 0, count: 64)
                        GetWindowTextW(w, &text, 64)
                        labels.append(String(decodingCString: text, as: UTF16.self))
                    }
                    collect(w)
                    c = GetWindow(w, UINT(GW_HWNDNEXT))
                }
            }
            collect(dialog)
            click(dialog, id: 101)
        }]
        startDialogTimer()
        let chosen = win32RunDialog(root: testWindow, Win32DialogRequest(
            title: "Close?", message: "Unsaved changes.",
            buttons: [AlertButton("Cancel", role: .cancel), AlertButton("Save & Quit"), AlertButton("Discard", role: .destructive)],
            isAlert: true))
        XCTAssertEqual(chosen, 1, "the second button pressed")
        // DirectUI task dialogs draw their buttons without windows; check
        // the labels only when they are windows.
        if !labels.isEmpty {
            // "&" doubled, so it shows instead of underlining the next letter.
            XCTAssertEqual(labels.filter { ["Cancel", "Save && Quit", "Discard"].contains($0) }, ["Save && Quit", "Discard", "Cancel"])
        }
    }
}

extension Win32TaskDialogTests {
    /// Return presses the default: the Cancel with a destructive button,
    /// else the first plain one.
    func testReturnInARealTaskDialog() throws {
        _ = testContext()
        for (buttons, expected) in [
            ([AlertButton("Delete", role: .destructive), AlertButton("Cancel", role: .cancel)], "Cancel"),
            ([AlertButton("Go"), AlertButton("Cancel", role: .cancel)], "Go"),
        ] {
            dialogSteps = [{ dialog in
                let focus = GetFocus() ?? dialog
                PostMessageW(focus, UINT(WM_KEYDOWN), WPARAM(VK_RETURN), 1)
                PostMessageW(focus, UINT(WM_KEYUP), WPARAM(VK_RETURN), LPARAM(bitPattern: 0xC000_0001))
            }]
            startDialogTimer()
            let request = Win32DialogRequest(title: "Sure?", message: "", buttons: buttons, isAlert: true)
            let chosen = win32RunDialog(root: testWindow, request)
            XCTAssertEqual(chosen.map { request.buttons[$0].label }, expected, "\(buttons.map(\.label))")
            XCTAssertFalse(dialogEnded, "Return didn't close it")
            dialogEnded = false
            dialogSeen = []
        }
    }
}

// MARK: - Fixtures

private struct AlertPresenter: View {
    let probe: Probe
    let buttons: [AlertButton]
    @State var isOpen = true
    var body: some View {
        let _ = { probe.isOpen = $isOpen }()
        Text("presenter").alert("Delete it?", isPresented: $isOpen, actions: buttons, message: "It can't be undone.")
    }
}

private struct DialogPresenter: View {
    let probe: Probe
    let buttons: [AlertButton]
    @State var isOpen = true
    var body: some View {
        let _ = { probe.isOpen = $isOpen }()
        Text("presenter").confirmationDialog("Close the file?", isPresented: $isOpen, actions: buttons)
    }
}
