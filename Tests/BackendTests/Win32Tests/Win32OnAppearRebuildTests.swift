import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// Issue #173: does a rebuild fire .onAppear again? In SwiftUI it fires once,
// when the view enters the hierarchy, not on every update.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIOnAppearRebuildTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, onAppearRebuildProc, 94, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let onAppearRebuildProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private final class Probe {
    var count: Binding<Int>!
    var show: Binding<Bool>!
    var appeared = 0
    var log: [String] = []
}

private struct Counter: View {
    let probe: Probe
    @State var count = 0
    var body: some View {
        let _ = { probe.count = $count }()
        Text("count \(count)").onAppear { probe.appeared += 1 }
    }
}

/// `late` is shown by an `if` in a later rebuild; `fixed` is always there,
/// below it.
private struct LateView: View {
    let probe: Probe
    @State var show = false
    @State var count = 0
    var body: some View {
        let _ = { probe.show = $show; probe.count = $count }()
        VStack {
            if show {
                Text("late")
                    .onAppear { probe.log.append("appear late") }
                    .onDisappear { probe.log.append("disappear late") }
            }
            Text("fixed \(count)")
                .onAppear { probe.log.append("appear fixed") }
                .onDisappear { probe.log.append("disappear fixed") }
        }
    }
}

/// A stateful child, recreated by every parent rebuild.
private struct Child: View {
    let probe: Probe
    @State var local = 0
    var body: some View {
        Text("child \(local)")
            .onAppear { probe.log.append("appear child") }
            .onDisappear { probe.log.append("disappear child") }
    }
}

private struct Parent: View {
    let probe: Probe
    @State var count = 0
    @State var show = true
    var body: some View {
        let _ = { probe.count = $count; probe.show = $show }()
        VStack {
            Text("parent \(count)")
            if show { Child(probe: probe) }
        }
    }
}

final class Win32OnAppearRebuildTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        super.tearDown()
    }

    /// #173 on Win32: onAppear fired again on every rebuild (1, then 3).
    func testRebuildDoesNotRefireOnAppear() throws {
        let probe = Probe()
        _ = try XCTUnwrap(winRenderView(Counter(probe: probe), in: testContext()))
        pump()
        let afterFirst = probe.appeared
        probe.count.wrappedValue = 1
        pump()
        probe.count.wrappedValue = 2
        pump()
        XCTAssertEqual(afterFirst, 1)
        XCTAssertEqual(probe.appeared, 1, "onAppear re-fired on rebuild")
    }

    /// A view shown later appears once and disappears when hidden. The
    /// view below it neither disappears nor reappears.
    func testLateViewAppearsAndDisappears() throws {
        let probe = Probe()
        _ = try XCTUnwrap(winRenderView(LateView(probe: probe), in: testContext()))
        pump()
        XCTAssertEqual(probe.log, ["appear fixed"])
        probe.log = []
        probe.show.wrappedValue = true
        pump()
        XCTAssertEqual(probe.log, ["appear late"])
        probe.log = []
        probe.count.wrappedValue = 1
        pump()
        XCTAssertEqual(probe.log, [], "an unrelated rebuild fired lifecycle actions")
        probe.show.wrappedValue = false
        pump()
        XCTAssertEqual(probe.log, ["disappear late"])
    }

    /// A parent rebuild recreates the stateful child's host; the child's
    /// views must not disappear and reappear.
    func testParentRebuildDoesNotRefireChild() throws {
        let probe = Probe()
        _ = try XCTUnwrap(winRenderView(Parent(probe: probe), in: testContext()))
        pump()
        XCTAssertEqual(probe.log, ["appear child"])
        probe.log = []
        probe.count.wrappedValue = 1
        pump()
        probe.count.wrappedValue = 2
        pump()
        XCTAssertEqual(probe.log, [], "a parent rebuild re-fired the child's lifecycle")
        probe.show.wrappedValue = false
        pump()
        XCTAssertEqual(probe.log, ["disappear child"])
        probe.log = []
        probe.show.wrappedValue = true
        pump()
        XCTAssertEqual(probe.log, ["appear child"])
    }

    /// Closing the host's window disappears its views.
    func testDestroyingTheHostDisappears() throws {
        let probe = Probe()
        let root = try XCTUnwrap(winRenderView(LateView(probe: probe), in: testContext()))
        pump()
        probe.log = []
        DestroyWindow(root)
        XCTAssertEqual(probe.log, ["disappear fixed"])
    }
}
