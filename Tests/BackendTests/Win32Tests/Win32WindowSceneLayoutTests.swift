import XCTest
import WinSDK
import SwiftOpenUI
@testable import BackendWin32

/// A Window scene lays its root content out like a WindowGroup window:
/// content that doesn't expand keeps its natural size, centered; content that
/// expands fills the window. Before, a Window always stretched its content to
/// the whole window, so a VStack's children sat at the top.
final class Win32WindowSceneLayoutTests: XCTestCase {
    private var windows: [HWND] = []

    override func tearDown() {
        windows.forEach { DestroyWindow($0) }
        windows = []
        super.tearDown()
    }

    private func open<Content: View>(_ id: String, @ViewBuilder _ content: () -> Content) throws -> HWND {
        let scene = Window("Layout \(id)", id: id, content: content).defaultWindowSize(width: 400, height: 300)
        scene.win32CreateWindow(hInstance: GetModuleHandleW(nil)!)
        let window = try XCTUnwrap(Win32WindowRegistry.shared.liveWindow(id: id))
        windows.append(window)
        // The first SW_SHOWDEFAULT in a process takes the show state the test
        // runner was started with (it may be hidden): show it plainly.
        ShowWindow(window, SW_SHOWNOACTIVATE)
        return window
    }

    private func pump(milliseconds: DWORD = 100) {
        let start = GetTickCount()
        var message = MSG()
        repeat {
            while PeekMessageW(&message, nil, 0, 0, UINT(PM_REMOVE)) {
                TranslateMessage(&message)
                DispatchMessageW(&message)
            }
            Sleep(1)
        } while GetTickCount() - start < milliseconds
    }

    private func clientRect(_ window: HWND) -> RECT {
        var rect = RECT()
        GetClientRect(window, &rect)
        return rect
    }

    /// The root content's frame in the window's client coordinates.
    private func contentFrame(_ window: HWND) throws -> RECT {
        let content = try XCTUnwrap(GetWindow(window, UINT(GW_CHILD)))
        var rect = RECT()
        GetWindowRect(content, &rect)
        withUnsafeMutablePointer(to: &rect) {
            $0.withMemoryRebound(to: POINT.self, capacity: 2) { _ = MapWindowPoints(nil, window, $0, 2) }
        }
        return rect
    }

    private func resize(_ window: HWND, width: Int32, height: Int32) {
        SetWindowPos(window, nil, 0, 0, width, height, UINT(SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE))
    }

    private func assertCentered(_ window: HWND, file: StaticString = #filePath, line: UInt = #line) throws {
        let client = clientRect(window)
        let frame = try contentFrame(window)
        let w = frame.right - frame.left, h = frame.bottom - frame.top
        XCTAssertLessThan(h, client.bottom, "content should be shorter than the window", file: file, line: line)
        XCTAssertEqual(frame.top, (client.bottom - h) / 2, "centered vertically", file: file, line: line)
        XCTAssertEqual(frame.left, (client.right - w) / 2, "centered horizontally", file: file, line: line)
    }

    func testIntrinsicContentIsCenteredAtLaunch() throws {
        let window = try open("wsl-launch") {
            VStack {
                Text("one")
                Text("two")
            }
        }
        try assertCentered(window)
    }

    func testIntrinsicContentStaysCenteredAfterAResize() throws {
        let window = try open("wsl-resize") {
            VStack {
                Text("one")
                Text("two")
            }
        }
        let before = try contentFrame(window)
        resize(window, width: 560, height: 700)
        try assertCentered(window)
        let after = try contentFrame(window)
        XCTAssertEqual(after.bottom - after.top, before.bottom - before.top, "keeps its natural height")
    }

    func testIntrinsicContentStaysCenteredAfterMaximizeAndRestore() throws {
        let window = try open("wsl-maximize") {
            Text("centered")
        }
        ShowWindow(window, SW_MAXIMIZE)
        try assertCentered(window)
        ShowWindow(window, SW_RESTORE)
        try assertCentered(window)
    }

    func testContentThatGrowsInARebuildIsPlacedAgain() throws {
        let model = GrowingModel()
        let window = try open("wsl-rebuild") {
            GrowingContent(model: model)
        }
        resize(window, width: 560, height: 500)
        let before = try contentFrame(window)

        model.long = true
        pump()

        let after = try contentFrame(window)
        XCTAssertGreaterThan(after.right - after.left, before.right - before.left, "takes its new natural width")
        XCTAssertGreaterThan(after.bottom - after.top, before.bottom - before.top, "takes its new natural height")
        try assertCentered(window)
    }

    func testExpandingContentFillsTheWindow() throws {
        let window = try open("wsl-fill") {
            VStack {
                Text("top")
                Spacer()
                Text("bottom")
            }
        }
        resize(window, width: 500, height: 450)
        let client = clientRect(window)
        let frame = try contentFrame(window)
        XCTAssertEqual(frame.top, 0)
        XCTAssertEqual(frame.bottom, client.bottom, "a Spacer makes the content fill the height")
    }
}

private final class GrowingModel: SwiftOpenUI.ObservableObject {
    @SwiftOpenUI.Published var long = false
}

private struct GrowingContent: View {
    @SwiftOpenUI.ObservedObject var model: GrowingModel
    var body: some View {
        VStack {
            Text("short")
            if model.long {
                Text("a much longer line that makes the content wider")
                Text("and a second one that makes it taller")
            }
        }
    }
}
