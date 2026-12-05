import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// #201: .task runs once per appearance and is cancelled when its view
// disappears, as in SwiftUI.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUITaskCancelTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, taskCancelProc, 98, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let taskCancelProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private func texts(in root: HWND) -> [String] {
    descendants(of: root).map(windowText(of:)).filter { !$0.isEmpty }
}



/// What the tasks did, from any thread.
private final class TaskLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _started = 0
    private var _cancelled = 0
    var started: Int { lock.lock(); defer { lock.unlock() }; return _started }
    var cancelled: Int { lock.lock(); defer { lock.unlock() }; return _cancelled }
    func start() { lock.lock(); _started += 1; lock.unlock() }
    func cancel() { lock.lock(); _cancelled += 1; lock.unlock() }
}

private final class Probe {
    var count: Binding<Int>!
    var show: Binding<Bool>!
}

private struct Host: View {
    let probe: Probe
    let log: TaskLog
    @State var count = 0
    @State var show = true
    var body: some View {
        let _ = { probe.count = $count; probe.show = $show }()
        VStack {
            if show {
                Text("worker").task {
                    log.start()
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 2_000_000)
                    }
                    log.cancel()
                }
            }
            // A structural change on every count.
            ForEach(0..<count, id: \.self) { Text("row \($0)") }
        }
    }
}

final class Win32TaskCancelTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        super.tearDown()
    }

    /// Pump messages until `condition` holds, or about 3 s.
    private func waitFor(_ condition: () -> Bool) -> Bool {
        for _ in 0..<300 {
            pump()
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return condition()
    }

    func testTaskRunsOnceAcrossRebuildsAndCancelsOnDisappear() throws {
        let probe = Probe(), log = TaskLog()
        _ = try XCTUnwrap(winRenderView(Host(probe: probe, log: log), in: testContext()))
        XCTAssertTrue(waitFor { log.started == 1 }, "task didn't start")

        probe.count.wrappedValue = 1
        pump()
        probe.count.wrappedValue = 2
        pump()
        Thread.sleep(forTimeInterval: 0.05)
        pump()
        XCTAssertEqual(log.started, 1, "a parent rebuild restarted the task")
        XCTAssertEqual(log.cancelled, 0)

        probe.show.wrappedValue = false
        XCTAssertTrue(waitFor { log.cancelled == 1 }, "hiding the view didn't cancel the task")

        // Shown again: a new appearance, a new task.
        probe.show.wrappedValue = true
        XCTAssertTrue(waitFor { log.started == 2 }, "showing the view again didn't start a new task")
        XCTAssertEqual(log.cancelled, 1)
    }
}
