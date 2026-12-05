import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// A presentation survives parent rebuilds: the same window stays open and
// isPresented stays true, inside and outside a lazy row (#230 on GTK4). On
// Win32 a popover was kept on its anchor, which a rebuild recreates, so each
// rebuild opened a second popover whose activation closed the first and
// reset isPresented (#231).

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIPresentationRebuildTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, presentationProc, 97, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

private let presentationProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private func pump(timeoutMs: DWORD = 50) {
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

/// Visible top-level windows owned by the test window that show `text`.
private func presentations(showing text: String) -> [HWND] {
    var found: [HWND] = []
    var top = GetWindow(GetDesktopWindow(), UINT(GW_CHILD))
    while let w = top {
        if GetWindow(w, UINT(GW_OWNER)) == testWindow, IsWindowVisible(w),
           descendants(of: w).contains(where: { windowText(of: $0) == text }) {
            found.append(w)
        }
        top = GetWindow(w, UINT(GW_HWNDNEXT))
    }
    return found
}

private final class Probe { var parent: Binding<Int>!; var shown: Binding<Bool>! }

private enum Presentation { case sheet, popover }

private struct Presenter: View {
    let presentation: Presentation
    @Binding var shown: Bool
    var body: some View {
        switch presentation {
        case .sheet: Text("anchor").sheet(isPresented: $shown) { Text("presented") }
        case .popover: Text("anchor").popover(isPresented: $shown) { Text("presented") }
        }
    }
}

private struct Parent: View {
    let probe: Probe
    let presentation: Presentation
    let inLazyRow: Bool
    @State var parent = 0
    @State var shown = true
    var body: some View {
        let _ = { probe.parent = $parent; probe.shown = $shown }()
        VStack {
            if parent > 0 { Text("rebuild \(parent)") }
            if inLazyRow {
                ScrollView {
                    LazyVStack(Array(0..<5)) { i in
                        if i == 0 { Presenter(presentation: presentation, shown: $shown) } else { Text("row \(i)") }
                    }
                }
            } else {
                Presenter(presentation: presentation, shown: $shown)
            }
        }
    }
}

final class Win32PresentationRebuildTests: XCTestCase {
    override func tearDown() {
        var top = GetWindow(GetDesktopWindow(), UINT(GW_CHILD))
        var owned: [HWND] = []
        while let w = top {
            if GetWindow(w, UINT(GW_OWNER)) == testWindow { owned.append(w) }
            top = GetWindow(w, UINT(GW_HWNDNEXT))
        }
        owned.forEach { DestroyWindow($0) }
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    private func assertOnePresentation(_ presentation: Presentation, inLazyRow: Bool, line: UInt = #line) throws {
        let probe = Probe()
        let root = try XCTUnwrap(winRenderView(
            Parent(probe: probe, presentation: presentation, inLazyRow: inLazyRow), in: testContext()))
        pump()
        let first = presentations(showing: "presented")
        XCTAssertEqual(first.count, 1, "not presented", line: line)
        probe.parent.wrappedValue = 1
        pump()
        probe.parent.wrappedValue = 2
        pump()
        XCTAssertTrue(descendants(of: root).contains { windowText(of: $0) == "rebuild 2" }, "no rebuild", line: line)
        let after = presentations(showing: "presented")
        XCTAssertEqual(after.count, 1, "after 2 parent rebuilds", line: line)
        XCTAssertEqual(after, first, "the presentation was closed and reopened", line: line)
        XCTAssertTrue(probe.shown.wrappedValue, "isPresented was reset", line: line)
    }

    /// After rebuilds handed the popover to the new view, setting
    /// isPresented to false still closes it.
    private func assertDismissAfterRebuilds(_ presentation: Presentation, inLazyRow: Bool, line: UInt = #line) throws {
        let probe = Probe()
        _ = try XCTUnwrap(winRenderView(
            Parent(probe: probe, presentation: presentation, inLazyRow: inLazyRow), in: testContext()))
        pump()
        probe.parent.wrappedValue = 1
        pump()
        probe.parent.wrappedValue = 2
        pump()
        XCTAssertEqual(presentations(showing: "presented").count, 1, line: line)
        probe.shown.wrappedValue = false
        pump()
        XCTAssertEqual(presentations(showing: "presented").count, 0, "not dismissed", line: line)
    }

    func testSheetSurvivesParentRebuilds() throws { try assertOnePresentation(.sheet, inLazyRow: false) }
    func testSheetInLazyRowSurvivesParentRebuilds() throws { try assertOnePresentation(.sheet, inLazyRow: true) }
    func testPopoverSurvivesParentRebuilds() throws { try assertOnePresentation(.popover, inLazyRow: false) }
    func testPopoverInLazyRowSurvivesParentRebuilds() throws { try assertOnePresentation(.popover, inLazyRow: true) }
    func testSheetDismissAfterParentRebuilds() throws { try assertDismissAfterRebuilds(.sheet, inLazyRow: false) }
    func testPopoverDismissAfterParentRebuilds() throws { try assertDismissAfterRebuilds(.popover, inLazyRow: false) }
    func testPopoverInLazyRowDismissAfterParentRebuilds() throws { try assertDismissAfterRebuilds(.popover, inLazyRow: true) }
}
