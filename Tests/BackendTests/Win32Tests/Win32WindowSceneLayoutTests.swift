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
        scene.win32CreateWindow(hInstance: GetModuleHandleW(nil)!, environment: getCurrentEnvironment())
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

    /// The frames of the window's Text labels, top to bottom, in client
    /// coordinates.
    private func textFrames(_ window: HWND) -> [RECT] {
        var frames: [RECT] = []
        func visit(_ parent: HWND) {
            var child = GetWindow(parent, UINT(GW_CHILD))
            while let c = child {
                var name = [WCHAR](repeating: 0, count: 32)
                GetClassNameW(c, &name, 32)
                if String(decodingCString: name, as: UTF16.self) == "Static", IsWindowVisible(c) {
                    var rect = RECT()
                    GetWindowRect(c, &rect)
                    withUnsafeMutablePointer(to: &rect) {
                        $0.withMemoryRebound(to: POINT.self, capacity: 2) { _ = MapWindowPoints(nil, window, $0, 2) }
                    }
                    frames.append(rect)
                }
                visit(c)
                child = GetWindow(c, UINT(GW_HWNDNEXT))
            }
        }
        visit(window)
        return frames.sorted { $0.top < $1.top }
    }

    private func height(_ rect: RECT) -> Int32 { rect.bottom - rect.top }

    /// Every label lies inside the content's frame, so none is cut off.
    private func assertTextsInsideContent(_ window: HWND, file: StaticString = #filePath, line: UInt = #line) throws {
        let frame = try contentFrame(window)
        for text in textFrames(window) {
            XCTAssertGreaterThanOrEqual(text.top, frame.top, "a label starts above the content", file: file, line: line)
            XCTAssertLessThanOrEqual(text.bottom, frame.bottom, "a label ends below the content", file: file, line: line)
        }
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

    // MARK: Text that wraps (#342)

    private static let paragraph = String(repeating: "This paragraph is long enough to wrap. ", count: 5)
    private static let sentence = "A sentence that wraps when narrow."

    func testALongTextAtLaunchShowsAllItsLines() throws {
        let window = try open("wsl-about") {
            VStack {
                Text("About")
                Text(Self.paragraph)
            }
        }
        let texts = textFrames(window)
        XCTAssertEqual(texts.count, 2)
        XCTAssertGreaterThanOrEqual(height(texts[1]), 2 * height(texts[0]), "the paragraph wraps onto more lines")
        try assertTextsInsideContent(window)
        try assertCentered(window)
    }

    func testANarrowerWindowMakesWrappedTextTaller() throws {
        let window = try open("wsl-narrower") {
            VStack {
                Text("About")
                Text(Self.paragraph)
            }
        }
        resize(window, width: 500, height: 500)
        let wide = height(try contentFrame(window))
        resize(window, width: 260, height: 500)
        let narrow = height(try contentFrame(window))
        XCTAssertGreaterThan(narrow, wide)
        try assertTextsInsideContent(window)
        try assertCentered(window)
    }

    func testAWideEnoughWindowBringsBackOneLine() throws {
        let window = try open("wsl-oneline") {
            VStack {
                Text("Title")
                Text(Self.sentence)
            }
        }
        resize(window, width: 160, height: 400)
        var texts = textFrames(window)
        XCTAssertGreaterThanOrEqual(height(texts[1]), 2 * height(texts[0]), "wraps when narrow")
        try assertTextsInsideContent(window)
        resize(window, width: 600, height: 400)
        texts = textFrames(window)
        XCTAssertEqual(height(texts[1]), height(texts[0]), "one line again")
        try assertCentered(window)
    }

    func testARebuildToALongTextInANarrowWindowWraps() throws {
        let model = GrowingModel()
        let window = try open("wsl-rebuild-wrap") {
            WrappingContent(model: model)
        }
        resize(window, width: 300, height: 500)
        model.long = true
        pump()
        let texts = textFrames(window)
        XCTAssertEqual(texts.count, 2)
        XCTAssertGreaterThanOrEqual(height(texts[1]), 2 * height(texts[0]), "the new text wraps")
        try assertTextsInsideContent(window)
        try assertCentered(window)
    }

    // MARK: Expansion that changes in a rebuild

    func testContentThatStartsOrStopsExpandingIsPlacedAgain() throws {
        let model = FillModel()
        let window = try open("wsl-fill-toggle") {
            FillContent(model: model)
        }
        resize(window, width: 500, height: 450)
        try assertCentered(window)

        model.fills = true
        pump()
        XCTAssertEqual(height(try contentFrame(window)), clientRect(window).bottom, "fills once it expands")
        resize(window, width: 520, height: 480)
        XCTAssertEqual(height(try contentFrame(window)), clientRect(window).bottom, "and after a resize")

        model.fills = false
        pump()
        try assertCentered(window)
        resize(window, width: 500, height: 450)
        try assertCentered(window)
    }

    private func size(_ window: HWND) throws -> (width: Int32, height: Int32) {
        let frame = try contentFrame(window)
        return (frame.right - frame.left, frame.bottom - frame.top)
    }

    /// Switches `model` in one rebuild and pumps.
    private func set(_ model: AxisModel, width: Bool? = nil, height: Bool? = nil, long: Bool? = nil) {
        model.change(width: width, height: height, long: long)
        pump()
    }

    private func assertNatural(_ window: HWND, _ natural: (width: Int32, height: Int32),
                               _ message: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let now = try size(window)
        XCTAssertEqual(now.width, natural.width, "width \(message)", file: file, line: line)
        XCTAssertEqual(now.height, natural.height, "height \(message)", file: file, line: line)
        try assertCentered(window, file: file, line: line)
    }

    func testContentThatStartsOrStopsFillingTheWidthGetsItsNaturalWidthBack() throws {
        let model = AxisModel()
        let window = try open("wsl-width-toggle") { AxisContent(model: model) }
        let natural = try size(window)
        for round in 1...2 {
            set(model, width: true)
            XCTAssertEqual(try size(window).width, clientRect(window).right, "fills the width, round \(round)")
            XCTAssertEqual(try size(window).height, natural.height, "keeps its height, round \(round)")
            set(model, width: false)
            try assertNatural(window, natural, "after it stops filling, round \(round)")
        }
        // Resized while it fills: it must still know its natural width (a
        // stretched width read as the natural one shows only when the
        // window places it at a size it doesn't already have).
        set(model, width: true)
        resize(window, width: 440, height: 320)
        XCTAssertEqual(try size(window).width, clientRect(window).right, "fills the resized window")
        set(model, width: false)
        try assertNatural(window, natural, "after it stops filling in the resized window")
    }

    func testContentThatFillsBothAxesGetsItsNaturalSizeBack() throws {
        let model = AxisModel()
        let window = try open("wsl-both-toggle") { AxisContent(model: model) }
        let natural = try size(window)
        let client = clientRect(window)
        set(model, width: true, height: true)
        XCTAssertEqual(try size(window).width, client.right)
        XCTAssertEqual(try size(window).height, client.bottom)
        set(model, width: false, height: false)
        try assertNatural(window, natural, "after it stops filling")
    }

    func testFillingAndTextChangingInOneRebuild() throws {
        let model = AxisModel()
        let window = try open("wsl-fill-and-text") { AxisContent(model: model) }
        set(model, long: true)
        let longNatural = try size(window)
        set(model, width: true, long: false)
        XCTAssertEqual(try size(window).width, clientRect(window).right)
        set(model, width: false, long: true)
        try assertNatural(window, longNatural, "of the long text after it stops filling")
    }

    func testFillingInsideAnotherStatefulViewGetsItsNaturalWidthBack() throws {
        let model = AxisModel()
        let window = try open("wsl-width-nested") { AxisOuter(model: model) }
        let natural = try size(window)
        set(model, width: true)
        XCTAssertEqual(try size(window).width, clientRect(window).right)
        set(model, width: false)
        try assertNatural(window, natural, "after it stops filling")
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

private struct WrappingContent: View {
    @SwiftOpenUI.ObservedObject var model: GrowingModel
    var body: some View {
        VStack {
            Text("Title")
            Text(model.long ? String(repeating: "This paragraph is long enough to wrap. ", count: 5) : "short")
        }
    }
}

private final class FillModel: SwiftOpenUI.ObservableObject {
    @SwiftOpenUI.Published var fills = false
}

private struct FillContent: View {
    @SwiftOpenUI.ObservedObject var model: FillModel
    var body: some View {
        VStack {
            Text("one")
            Text("two")
        }
        .frame(maxHeight: model.fills ? .infinity : nil)
    }
}

/// Changes several settings with one notification, so they land in one
/// rebuild.
private final class AxisModel: SwiftOpenUI.ObservableObject {
    @SwiftOpenUI.Published private(set) var state = (width: false, height: false, long: false)

    func change(width: Bool?, height: Bool?, long: Bool?) {
        state = (width ?? state.width, height ?? state.height, long ?? state.long)
    }
}

private struct AxisContent: View {
    @SwiftOpenUI.ObservedObject var model: AxisModel
    var body: some View {
        VStack(alignment: .leading) {
            Text("one")
            Text(model.state.long ? "a much longer second line" : "two")
        }
        .frame(maxWidth: model.state.width ? .infinity : nil,
               maxHeight: model.state.height ? .infinity : nil,
               alignment: .leading)
    }
}

/// A stateful view around the changing one: two hosts.
private struct AxisOuter: View {
    @SwiftOpenUI.ObservedObject var model: AxisModel
    var body: some View {
        AxisContent(model: model)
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
