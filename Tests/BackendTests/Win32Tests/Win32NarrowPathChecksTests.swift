import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge
import Observation

// Win32 runs of the checks in docs/issues/win32-narrow-path-checks-from-gtk4.md
// (check 1, check A, check B). Every view owns `@State var n` and hands its
// binding out through a `Probe`, so the test drives the real runtime path:
// state write → scheduleRebuild → WM_SWIFTUI_REBUILD → rebuild().

// MARK: - Test harness

private var testWindow: HWND!
private var testHInstance: HINSTANCE!

private let testClassName: [WCHAR] = Array("SwiftUINarrowPathTest".utf16) + [0]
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
    SetWindowSubclass(testWindow, narrowRebuildDispatchProc, 92, 0)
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
private let narrowRebuildDispatchProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private func staticLabel(_ text: String, in root: HWND) -> HWND? {
    descendants(of: root).first { className(of: $0) == "Static" && windowText(of: $0) == text }
}

private func staticLabel(prefix: String, in root: HWND) -> HWND? {
    descendants(of: root).first { className(of: $0) == "Static" && windowText(of: $0).hasPrefix(prefix) }
}

/// Frame of `hwnd` in `root`'s client coordinates.
private func frame(of hwnd: HWND, in root: HWND) -> RECT {
    var r = RECT()
    GetWindowRect(hwnd, &r)
    var pts = [POINT(x: r.left, y: r.top), POINT(x: r.right, y: r.bottom)]
    MapWindowPoints(nil, root, &pts, 2)
    return RECT(left: pts[0].x, top: pts[0].y, right: pts[1].x, bottom: pts[1].y)
}

/// The first host's current body child (changes identity on a full rebuild).
private func hostChild(_ root: HWND) -> HWND? {
    let host = className(of: root) == "SwiftUIContainer"
        ? root : descendants(of: root).first { className(of: $0) == "SwiftUIContainer" }
    return host.flatMap { GetWindow($0, UINT(GW_CHILD)) }
}

/// Window content as an app has it: the probe at its natural size, top
/// leading, in a root the window stretches to its client area.
private struct WindowContent<Content: View>: View {
    let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
            Spacer()
        }
    }
}

private func renderInWindow<V: View>(_ view: V) -> HWND {
    let root = winRenderView(WindowContent(content: view), in: testContext())!
    SetWindowPos(root, nil, 0, 0, 600, 400, UINT(SWP_NOZORDER))
    return root
}

private func flatButtons(in root: HWND) -> [(hwnd: HWND, state: FlatButtonState)] {
    descendants(of: root).compactMap { hwnd in
        var ref: DWORD_PTR = 0
        guard GetWindowSubclass(hwnd, flatButtonProc, 48, &ref), ref != 0 else { return nil }
        let state = Unmanaged<FlatButtonState>
            .fromOpaque(UnsafeMutableRawPointer(bitPattern: UInt(ref))!)
            .takeUnretainedValue()
        return (hwnd, state)
    }
}

private func customButtons(in root: HWND) -> [HWND] {
    descendants(of: root).filter { className(of: $0) == "SwiftUICustomButton" }
}

private func sliders(in root: HWND) -> [HWND] {
    // d2dSliderProc is private; identify sliders by their hosted node kind.
    descendants(of: root).filter { hostedNodeKind(of: $0) == .slider }
}

private func lParam(x: Int32, y: Int32) -> LPARAM {
    LPARAM(Int(bitPattern: UInt((UInt32(UInt16(truncatingIfNeeded: y)) << 16) | UInt32(UInt16(truncatingIfNeeded: x)))))
}

private func click(_ hwnd: HWND) {
    SendMessageW(hwnd, UINT(WM_LBUTTONDOWN), WPARAM(MK_LBUTTON), lParam(x: 2, y: 2))
    SendMessageW(hwnd, UINT(WM_LBUTTONUP), 0, lParam(x: 2, y: 2))
}

/// Hands the view's `@State` binding to the test.
private final class Probe {
    var n: Binding<Int>!
    var value: Binding<Double>!
    var tapped: Int?
    var taps = 0
    func capture(_ b: Binding<Int>) { n = b }
    func capture(value b: Binding<Double>) { value = b }
}

private func wide(_ n: Int) -> String { n == 0 ? "i" : "WWWWWWWWWWWW" }

// MARK: - Check 1 views
//
// `bold` makes the label opaque to Win32's descriptor gate, forcing a full
// rebuild instead of the in-place text update. `n` is injectable so a fresh
// render at n = 1 gives the reference layout.

private struct HStackInPlace: View {
    let probe: Probe
    @State var n: Int
    init(probe: Probe, n: Int) { self.probe = probe; _n = State(wrappedValue: n) }
    var body: some View {
        let _ = probe.capture($n)
        HStack { Text(wide(n)); Text("END") }
    }
}

private struct HStackFull: View {
    let probe: Probe
    @State var n: Int
    init(probe: Probe, n: Int) { self.probe = probe; _n = State(wrappedValue: n) }
    var body: some View {
        let _ = probe.capture($n)
        HStack { Text(wide(n)).bold(); Text("END") }
    }
}

private struct ZStackInPlace: View {
    let probe: Probe
    @State var n: Int
    init(probe: Probe, n: Int) { self.probe = probe; _n = State(wrappedValue: n) }
    var body: some View {
        let _ = probe.capture($n)
        ZStack(alignment: .trailing) { Text(wide(n)); Text("END") }
    }
}

private struct ZStackFull: View {
    let probe: Probe
    @State var n: Int
    init(probe: Probe, n: Int) { self.probe = probe; _n = State(wrappedValue: n) }
    var body: some View {
        let _ = probe.capture($n)
        ZStack(alignment: .trailing) { Text(wide(n)).bold(); Text("END") }
    }
}

private struct FrameInPlace: View {
    let probe: Probe
    @State var n: Int
    init(probe: Probe, n: Int) { self.probe = probe; _n = State(wrappedValue: n) }
    var body: some View {
        let _ = probe.capture($n)
        VStack { Text(wide(n)).frame(width: 250, alignment: .trailing) }
    }
}

private struct FrameFull: View {
    let probe: Probe
    @State var n: Int
    init(probe: Probe, n: Int) { self.probe = probe; _n = State(wrappedValue: n) }
    var body: some View {
        let _ = probe.capture($n)
        VStack { Text(wide(n)).bold().frame(width: 250, alignment: .trailing) }
    }
}

private struct OwningChild: View {
    let probe: Probe
    @State var n: Int
    init(probe: Probe, n: Int) { self.probe = probe; _n = State(wrappedValue: n) }
    var body: some View {
        let _ = probe.capture($n)
        Text(wide(n)).bold()
    }
}

private struct ParentOfOwningChild: View {
    let probe: Probe
    let n: Int
    var body: some View {
        HStack { OwningChild(probe: probe, n: n); Text("END") }
    }
}

// MARK: - Check A views

private struct TitleButtonView: View {
    let probe: Probe
    @State var n = 0
    var body: some View {
        let _ = probe.capture($n)
        Button("Count: \(n)") { probe.tapped = n }
    }
}

private struct CustomLabelButtonView: View {
    let probe: Probe
    @State var n = 0
    var body: some View {
        let _ = probe.capture($n)
        Button(action: { probe.tapped = n }) { Text("C\(n)") }
    }
}

private struct TextAndButtonView: View {
    let probe: Probe
    @State var n = 0
    var body: some View {
        let _ = probe.capture($n)
        let v = n
        VStack {
            Text("T\(n)")
            Button("B\(n)") { probe.tapped = v }
        }
    }
}

private struct BoldTextAndButtonView: View {
    let probe: Probe
    @State var n = 0
    var body: some View {
        let _ = probe.capture($n)
        VStack {
            Text("X\(n)").bold()
            Button("B\(n)") { probe.tapped = n }
        }
    }
}

private struct PaddedLabelButtonView: View {
    let probe: Probe
    @State var n = 0
    var body: some View {
        let _ = probe.capture($n)
        let v = n
        Button(action: { probe.tapped = v }) { Text("L\(n)").padding(4) }
    }
}

private struct SwitchingImageButtonView: View {
    let probe: Probe
    @State var n = 0
    var body: some View {
        let _ = probe.capture($n)
        let v = n
        Button(action: { probe.tapped = v }) {
            Image(systemName: n == 0 ? "star" : "heart").padding(8)
        }
    }
}

private struct LabelLabelButtonView: View {
    let probe: Probe
    @State var n = 0
    var body: some View {
        let _ = probe.capture($n)
        let v = n
        Button(action: { probe.tapped = v }) { Label("L\(n)", systemImage: "star") }
    }
}

private struct HoldStyledButtonView: View {
    let probe: Probe
    @State var n = 0
    var body: some View {
        let _ = probe.capture($n)
        HStack {
            Text("tick \(n)")
            Button(action: { probe.taps += 1 }) { Text("hold").padding(8) }
                .buttonStyle(.bordered)
        }
    }
}

private struct HoldDisabledFalseButtonView: View {
    let probe: Probe
    @State var n = 0
    var body: some View {
        let _ = probe.capture($n)
        HStack {
            Text("tick \(n)")
            Button(action: { probe.taps += 1 }) { Text("hold").padding(8) }
                .disabled(false)
        }
    }
}

private struct DisabledButtonBesideTickerView: View {
    let probe: Probe
    let disabled: Bool
    @State var n = 0
    var body: some View {
        let _ = probe.capture($n)
        HStack {
            Text("tick \(n)")
            Button("Go") {}.disabled(disabled)
        }
    }
}

private struct SwitchingStyleButtonView: View {
    let probe: Probe
    @State var n = 0
    var body: some View {
        let _ = probe.capture($n)
        Button("Go") {}.buttonStyle(n == 0 ? .bordered : .plain)
    }
}

private struct SwitchingDisabledButtonView: View {
    let probe: Probe
    @State var n = 0
    var body: some View {
        let _ = probe.capture($n)
        Button("Go") {}.disabled(n == 0)
    }
}

/// The slider lives in a child host with its own state; the parent's tick
/// needs a full rebuild (`.bold()` is opaque), which would recreate the child.
private struct ChildSliderView: View {
    let probe: Probe
    @State var value = 0.0
    var body: some View {
        let _ = probe.capture(value: $value)
        Slider(value: $value, in: 0...100)
    }
}

private struct ParentOfChildSliderView: View {
    let probe: Probe
    @State var n = 0
    var body: some View {
        let _ = probe.capture($n)
        VStack {
            Text("p\(n)").bold()
            ChildSliderView(probe: probe)
        }
    }
}

// MARK: - Check B views

private struct HoldImageButtonView: View {
    let probe: Probe
    @State var n = 0
    var body: some View {
        let _ = probe.capture($n)
        HStack {
            Text("tick \(n)")
            Button(action: { probe.taps += 1 }) { Image(systemName: "star").padding(8) }
        }
    }
}

private struct HoldButtonView: View {
    let probe: Probe
    @State var n = 0
    var body: some View {
        let _ = probe.capture($n)
        HStack {
            Text("tick \(n)")
            Button(action: { probe.taps += 1 }) {
                Text("hold \(n)").frame(width: 120, height: 30)
            }
        }
    }
}

private struct SliderBesideImageButtonView: View {
    let probe: Probe
    @State var n = 0
    @State var value = 0.0
    var body: some View {
        let _ = probe.capture($n)
        let _ = probe.capture(value: $value)
        VStack {
            Text("tick \(n)")
            HStack {
                Slider(value: $value, in: 0...100)
                Button(action: {}) { Image(systemName: "star").padding(8) }
            }
        }
    }
}

private struct SliderBesideTitleButtonView: View {
    let probe: Probe
    @State var n = 0
    @State var value = 0.0
    var body: some View {
        let _ = probe.capture($n)
        let _ = probe.capture(value: $value)
        VStack {
            Text("tick \(n)")
            HStack {
                Slider(value: $value, in: 0...100)
                Button("Title") {}
            }
        }
    }
}

@available(macOS 14.0, iOS 17.0, *)
@Observable
private final class DragObservedModel {
    var count = 0
}

@available(macOS 14.0, iOS 17.0, *)
private struct SliderBesideObservedTextView: View {
    let model: DragObservedModel
    let probe: Probe
    @State var value = 0.0
    var body: some View {
        let _ = probe.capture(value: $value)
        VStack {
            Text("c\(model.count)")
            Slider(value: $value, in: 0...100)
        }
    }
}

/// `.bold()` is opaque, so a tick needs a full rebuild.
private struct SliderBesideBoldTickerView: View {
    let probe: Probe
    @State var n = 0
    @State var value = 0.0
    var body: some View {
        let _ = probe.capture($n)
        let _ = probe.capture(value: $value)
        VStack {
            Text("tick \(n)").bold()
            Slider(value: $value, in: 0...100)
        }
    }
}

// MARK: - Child host in a button label (#78)

/// Hands a label's own `@State` binding to the test.
private final class CountProbe {
    var count: Binding<Int>!
    func capture(_ b: Binding<Int>) { count = b }
}

/// A button label with its own state, so it's described as a child host.
private struct CountingLabel: View {
    let title: String
    let counter: CountProbe
    @State var count: Int
    init(title: String, counter: CountProbe, count: Int = 0) {
        self.title = title
        self.counter = counter
        _count = State(wrappedValue: count)
    }
    var body: some View {
        let _ = counter.capture($count)
        Text("\(title) \(count)").padding(8)
    }
}

private struct HoldChildHostLabelButtonView: View {
    let probe: Probe
    let counter: CountProbe
    var title: (Int) -> String = { _ in "hold" }
    var count = 0
    /// An `Image` beside the child host: the label isn't fully described,
    /// so it's kept only if it can be compared by value.
    var withImage = false
    @State var n = 0
    var body: some View {
        let _ = probe.capture($n)
        HStack {
            Text("tick \(n)")
            Button(action: { probe.taps += 1 }) {
                HStack {
                    if withImage { Image(systemName: "star") }
                    CountingLabel(title: title(n), counter: counter, count: count)
                }
            }
        }
    }
}

// MARK: - Decoded image in a button label (#78)

/// 16 × 16 RGBA, so a change in the last byte is past what
/// `Data.hashValue` covers.
private func decodedPixels(lastByte: UInt8) -> Data {
    var pixels = Data(repeating: 0x80, count: 16 * 16 * 4)
    pixels[pixels.count - 1] = lastByte
    return pixels
}

private struct HoldDecodedImageButtonView: View {
    let probe: Probe
    /// The image's last byte at tick `n`.
    var lastByte: (Int) -> UInt8 = { _ in 0xFF }
    @State var n = 0
    var body: some View {
        let _ = probe.capture($n)
        HStack {
            Text("tick \(n)")
            Button(action: { probe.taps += 1 }) {
                Image(decoded: decodedPixels(lastByte: lastByte(n)), width: 16, height: 16)
                    .padding(8)
            }
        }
    }
}

// MARK: - AnyView (#78)

private struct HoldAnyViewLabelButtonView: View {
    let probe: Probe
    /// The label at tick `n`.
    var label: (Int) -> AnyView = { _ in AnyView(Image(systemName: "star")) }
    @State var n = 0
    var body: some View {
        let _ = probe.capture($n)
        HStack {
            Text("tick \(n)")
            Button(action: { probe.taps += 1 }) { label(n).padding(8) }
        }
    }
}

private struct AnyViewTickerView: View {
    let probe: Probe
    @State var n = 0
    var body: some View {
        let _ = probe.capture($n)
        VStack {
            AnyView(Text("tick \(n)"))
            Button("hold") { probe.taps += 1 }
        }
    }
}

// MARK: - Tests

final class Win32NarrowPathChecksTests: XCTestCase {

    override func tearDown() {
        super.tearDown()
        cleanupChildren()
    }

    private func report(_ line: String) {
        print("NARROW-CHECK | \(line)")
    }

    private struct Probed {
        var before: RECT
        var after: RECT
        var fresh: RECT
        var fullRebuild: Bool
    }

    /// Render at n = 0, set n = 1 through the state binding and pump the
    /// rebuild, then compare `read`'s frame with a fresh render at n = 1.
    private func probe<V: View>(_ make: (Probe, Int) -> V, read: (HWND) -> HWND?) -> Probed {
        let p = Probe()
        let root = renderInWindow(make(p, 0))
        let bodyBefore = hostChild(root)
        let before = frame(of: read(root)!, in: root)
        p.n.wrappedValue = 1
        pump()
        let after = frame(of: read(root)!, in: root)
        let full = hostChild(root) != bodyBefore
        cleanupChildren()
        let freshRoot = renderInWindow(make(Probe(), 1))
        let fresh = frame(of: read(freshRoot)!, in: freshRoot)
        cleanupChildren()
        return Probed(before: before, after: after, fresh: fresh, fullRebuild: full)
    }

    private func describe(_ r: Probed) -> String {
        "x \(r.before.left) -> \(r.after.left) w=\(r.after.right - r.after.left) "
            + "(fresh n=1: x \(r.fresh.left) w=\(r.fresh.right - r.fresh.left)) "
            + "path=\(r.fullRebuild ? "full" : "in place")"
    }

    private func assertMatchesFresh(_ r: Probed, _ what: String,
                                    file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(r.after.left, r.fresh.left, "\(what) x", file: file, line: line)
        XCTAssertEqual(r.after.right, r.fresh.right, "\(what) right edge", file: file, line: line)
    }

    // MARK: Check 1

    private let end: (HWND) -> HWND? = { staticLabel("END", in: $0) }
    private let wideText: (HWND) -> HWND? = { root in
        descendants(of: root).first { className(of: $0) == "Static" && windowText(of: $0) != "END" }
    }

    func testCheck1HStack() {
        let inPlace = probe({ HStackInPlace(probe: $0, n: $1) }, read: end)
        let full = probe({ HStackFull(probe: $0, n: $1) }, read: end)
        report("1 | HStack END | in place: \(describe(inPlace)) | full: \(describe(full))")
        XCTAssertFalse(inPlace.fullRebuild, "a plain text change should take the narrow path")
        XCTAssertTrue(full.fullRebuild)
        assertMatchesFresh(inPlace, "END after in-place change")
        assertMatchesFresh(full, "END after full rebuild")
    }

    func testCheck1ZStack() {
        let inPlace = probe({ ZStackInPlace(probe: $0, n: $1) }, read: end)
        let full = probe({ ZStackFull(probe: $0, n: $1) }, read: end)
        report("1 | ZStack END | in place: \(describe(inPlace)) | full: \(describe(full))")
        XCTAssertFalse(inPlace.fullRebuild)
        XCTAssertTrue(full.fullRebuild)
        assertMatchesFresh(inPlace, "END after in-place change")
        assertMatchesFresh(full, "END after full rebuild")
    }

    func testCheck1Frame() {
        let inPlace = probe({ FrameInPlace(probe: $0, n: $1) }, read: wideText)
        let full = probe({ FrameFull(probe: $0, n: $1) }, read: wideText)
        report("1 | .frame text | in place: \(describe(inPlace)) | full: \(describe(full))")
        XCTAssertFalse(inPlace.fullRebuild)
        XCTAssertTrue(full.fullRebuild)
        assertMatchesFresh(inPlace, "text after in-place change")
        assertMatchesFresh(full, "text after full rebuild")
    }

    func testCheck1ChildHostRebuild() {
        let endProbe = probe({ ParentOfOwningChild(probe: $0, n: $1) }, read: end)
        let textProbe = probe({ ParentOfOwningChild(probe: $0, n: $1) }, read: wideText)
        report("1 | child host END | \(describe(endProbe)) | child text: \(describe(textProbe))")
        assertMatchesFresh(endProbe, "END after child host rebuild")
        assertMatchesFresh(textProbe, "child text after child host rebuild")
    }

    // MARK: Check A

    /// Render, set n = 1, click the (first) flat button. Returns the button
    /// after the change and whether it is the same HWND as before.
    private func changeAndClickFlatButton<V: View>(_ view: V, probe p: Probe)
        -> (root: HWND, button: (hwnd: HWND, state: FlatButtonState), kept: Bool) {
        let root = winRenderView(view, in: testContext())!
        let before = flatButtons(in: root).first!.hwnd
        p.n.wrappedValue = 1
        pump()
        let button = flatButtons(in: root).first!
        click(button.hwnd)
        return (root, button, button.hwnd == before)
    }

    func testCheckATitleButton() {
        let p = Probe()
        let r = changeAndClickFlatButton(TitleButtonView(probe: p), probe: p)
        report("A | Button(\"Count: \\(n)\") | title=\"\(r.button.state.title)\" tapped=\(String(describing: p.tapped)) kept=\(r.kept)")
        XCTAssertEqual(r.button.state.title, "Count: 1")
        XCTAssertEqual(p.tapped, 1)
        XCTAssertTrue(r.kept, "the button should be refreshed in place, not rebuilt")
    }

    func testCheckACustomLabelButton() {
        // A plain Text label takes createNativeButton (flat D2D button), not
        // the custom-label container.
        let p = Probe()
        let r = changeAndClickFlatButton(CustomLabelButtonView(probe: p), probe: p)
        report("A | Button { Text(\"C\\(n)\") } | title=\"\(r.button.state.title)\" tapped=\(String(describing: p.tapped)) kept=\(r.kept)")
        XCTAssertEqual(r.button.state.title, "C1")
        XCTAssertEqual(p.tapped, 1)
        XCTAssertTrue(r.kept)
    }

    func testCheckATextAndButton() {
        let p = Probe()
        let r = changeAndClickFlatButton(TextAndButtonView(probe: p), probe: p)
        let text = staticLabel(prefix: "T", in: r.root).map(windowText) ?? "<none>"
        report("A | Text + Button | text=\"\(text)\" title=\"\(r.button.state.title)\" v=\(String(describing: p.tapped)) kept=\(r.kept)")
        XCTAssertEqual(text, "T1")
        XCTAssertEqual(r.button.state.title, "B1")
        XCTAssertEqual(p.tapped, 1, "the action must be the one captured with v = 1")
        XCTAssertTrue(r.kept)
    }

    func testCheckABoldTextAndButton() {
        let p = Probe()
        let r = changeAndClickFlatButton(BoldTextAndButtonView(probe: p), probe: p)
        let text = staticLabel(prefix: "X", in: r.root).map(windowText) ?? "<none>"
        report("A | bold Text + Button | text=\"\(text)\" title=\"\(r.button.state.title)\" tapped=\(String(describing: p.tapped)) kept=\(r.kept)")
        XCTAssertEqual(text, "X1")
        XCTAssertEqual(r.button.state.title, "B1")
        XCTAssertEqual(p.tapped, 1)
        XCTAssertFalse(r.kept, ".bold() is opaque, so the host still rebuilds fully")
    }

    func testCustomLabelButtonRefreshesActionInPlace() {
        let p = Probe()
        let root = winRenderView(PaddedLabelButtonView(probe: p), in: testContext())!
        let before = customButtons(in: root).first!
        p.n.wrappedValue = 1
        pump()
        let button = customButtons(in: root).first!
        let label = staticLabel(prefix: "L", in: root).map(windowText) ?? "<none>"
        click(button)
        report("A | Button { Text(\"L\\(n)\").padding(4) } | label=\"\(label)\" v=\(String(describing: p.tapped)) kept=\(button == before)")
        XCTAssertEqual(button, before)
        XCTAssertEqual(label, "L1")
        XCTAssertEqual(p.tapped, 1, "the action must be the one captured with v = 1")
    }

    // MARK: Check B (message-level: WM_LBUTTONDOWN, ticks, WM_LBUTTONUP)

    func testCheckBPressHeldAcrossTicks() {
        let p = Probe()
        let survived = holdButtonAcrossTicks(HoldButtonView(probe: p), probe: p)
        report("B press held across ticks: taps \(p.taps) of 3; button HWND survived \(survived) of 3")
        XCTAssertEqual(p.taps, 3)
    }

    func testPressHeldOnImageLabelButtonAcrossTicks() {
        // An Image isn't described; its label is compared by signature.
        let p = Probe()
        let survived = holdButtonAcrossTicks(HoldImageButtonView(probe: p), probe: p)
        report("B press held on Image label across ticks: taps \(p.taps) of 3; button HWND survived \(survived) of 3")
        XCTAssertEqual(p.taps, 3)
        XCTAssertEqual(survived, 3)
    }

    func testChangedImageLabelRebuildsButton() {
        let p = Probe()
        let root = winRenderView(SwitchingImageButtonView(probe: p), in: testContext())!
        let before = customButtons(in: root).first!
        p.n.wrappedValue = 1
        pump()
        let after = customButtons(in: root).first!
        click(after)
        report("A | Button { Image(n == 0 ? star : heart) } | rebuilt=\(after != before) v=\(String(describing: p.tapped))")
        XCTAssertNotEqual(after, before, "a different icon must be rendered, so the button is rebuilt")
        XCTAssertEqual(p.tapped, 1)
    }

    func testChangedLabelTitleRebuildsButton() {
        let p = Probe()
        let root = winRenderView(LabelLabelButtonView(probe: p), in: testContext())!
        let before = customButtons(in: root).first!
        p.n.wrappedValue = 1
        pump()
        let after = customButtons(in: root).first!
        let shown = descendants(of: after).first { className(of: $0) == "Static" }.map(windowText) ?? "<none>"
        click(after)
        report("A | Button { Label(\"L\\(n)\", systemImage:) } | shown=\"\(shown)\" rebuilt=\(after != before) v=\(String(describing: p.tapped))")
        XCTAssertNotEqual(after, before)
        XCTAssertTrue(shown.hasSuffix("L1"), "shown: \(shown)")
        XCTAssertEqual(p.tapped, 1)
    }

    /// Press the first custom-label button, tick 8 times, release; 3 times.
    /// Returns how many times the pressed HWND survived the ticks.
    private func holdButtonAcrossTicks<V: View>(_ view: V, probe p: Probe) -> Int {
        let root = winRenderView(view, in: testContext())!
        var survived = 0
        var rounds = 0, attempts = 0
        while rounds < 3 && attempts < 10 {
            attempts += 1
            let button = customButtons(in: root).first!
            SendMessageW(button, UINT(WM_LBUTTONDOWN), WPARAM(MK_LBUTTON), lParam(x: 5, y: 5))
            // 0.8 s of 0.1 s ticks.
            for _ in 0..<8 {
                p.n.wrappedValue += 1
                pump(timeoutMs: 5)
            }
            // The pressed button holds mouse capture, so a real mouse release
            // on this machine during the round reaches it and ends the press
            // (#83). A kept button without capture was disturbed by input
            // outside the test: redo the round rather than count it.
            let disturbed = IsWindow(button) && GetCapture() != button
            // The release lands on whatever button is under the cursor now.
            let current = customButtons(in: root).first!
            let tapsBefore = p.taps
            SendMessageW(current, UINT(WM_LBUTTONUP), 0, lParam(x: 5, y: 5))
            pump(timeoutMs: 5)
            if disturbed {
                p.taps = tapsBefore
                report("round redone: the held button lost capture to input outside the test")
                continue
            }
            rounds += 1
            if IsWindow(button) { survived += 1 }
        }
        return survived
    }

    private func dragSlider<V: View>(_ view: V, probe p: Probe, name: String) {
        let root = winRenderView(view, in: testContext())!
        let slider = sliders(in: root).first!
        var r = RECT()
        GetClientRect(slider, &r)
        let width = r.right
        let ticksBefore = staticLabel(prefix: "tick", in: root).map(windowText) ?? "?"
        var reached: [String] = []
        let stops: [Double] = [0.26, 0.41, 0.55, 0.70]
        SendMessageW(slider, UINT(WM_LBUTTONDOWN), WPARAM(MK_LBUTTON), lParam(x: 2, y: 5))
        for stop in stops {
            let target = Int32(Double(width) * stop)
            var x: Int32 = 2
            while x < target {
                x = min(target, x + 4)
                SendMessageW(slider, UINT(WM_MOUSEMOVE), WPARAM(MK_LBUTTON), lParam(x: x, y: 5))
            }
            // Pause: ticks keep arriving.
            for _ in 0..<3 {
                p.n.wrappedValue += 1
                pump(timeoutMs: 5)
            }
            reached.append(IsWindow(slider) ? String(Int(p.value.wrappedValue.rounded())) : "cancelled")
        }
        let tickDuring = staticLabel(prefix: "tick", in: root).map(windowText) ?? "?"
        if IsWindow(slider) {
            SendMessageW(slider, UINT(WM_LBUTTONUP), 0, lParam(x: 2, y: 5))
        }
        pump()
        let tickAfter = staticLabel(prefix: "tick", in: root).map(windowText) ?? "?"
        report("B slider beside \(name): reached \(reached.joined(separator: ", ")); slider alive=\(IsWindow(slider)); ticker \(ticksBefore) / during drag \(tickDuring) / after release \(tickAfter)")
        XCTAssertFalse(reached.contains("cancelled"))
        // RFC #73 step 4: in-place updates aren't held back by the drag, and
        // nothing needs a full rebuild, so the slider is kept throughout.
        XCTAssertEqual(tickDuring, "tick 12", "the text beside the slider should update during the drag")
        XCTAssertTrue(IsWindow(slider), "the slider should be kept across the drag and its release")
        XCTAssertEqual(tickAfter, "tick 12")
    }

    func testCheckBSliderBesideImageButton() {
        let p = Probe()
        dragSlider(SliderBesideImageButtonView(probe: p), probe: p, name: "image button")
    }

    func testCheckBSliderBesideTitleButton() {
        let p = Probe()
        dragSlider(SliderBesideTitleButtonView(probe: p), probe: p, name: "title button")
    }

    func testFullRebuildDuringDragIsDeferredToRelease() {
        let p = Probe()
        let root = winRenderView(SliderBesideBoldTickerView(probe: p), in: testContext())!
        let slider = sliders(in: root).first!
        SendMessageW(slider, UINT(WM_LBUTTONDOWN), WPARAM(MK_LBUTTON), lParam(x: 2, y: 5))
        for _ in 0..<3 {
            p.n.wrappedValue += 1
            pump(timeoutMs: 5)
        }
        let tickDuring = staticLabel(prefix: "tick", in: root).map(windowText) ?? "?"
        let aliveDuring = IsWindow(slider)
        SendMessageW(slider, UINT(WM_LBUTTONUP), 0, lParam(x: 2, y: 5))
        pump()
        let tickAfter = staticLabel(prefix: "tick", in: root).map(windowText) ?? "?"
        report("B | bold ticker beside a dragged slider | during drag \(tickDuring) alive=\(aliveDuring) / after release \(tickAfter)")
        XCTAssertTrue(aliveDuring, "a full rebuild must not destroy the slider mid-drag")
        XCTAssertEqual(tickDuring, "tick 0", "the full rebuild waits for the release")
        XCTAssertEqual(tickAfter, "tick 3", "the deferred rebuild runs on release")
    }

    /// An @Observable change takes the full rebuild (it must re-register
    /// observation), so during a drag it is deferred, and the deferred
    /// rebuild must still re-register: a later change must show too.
    @available(macOS 14.0, iOS 17.0, *)
    func testObservableChangeDuringDragKeepsObservationAlive() {
        let p = Probe()
        let model = DragObservedModel()
        let root = winRenderView(SliderBesideObservedTextView(model: model, probe: p), in: testContext())!
        let slider = sliders(in: root).first!
        SendMessageW(slider, UINT(WM_LBUTTONDOWN), WPARAM(MK_LBUTTON), lParam(x: 2, y: 5))
        model.count = 1
        pump()
        let during = staticLabel(prefix: "c", in: root).map(windowText) ?? "?"
        let aliveDuring = IsWindow(slider)
        SendMessageW(slider, UINT(WM_LBUTTONUP), 0, lParam(x: 2, y: 5))
        pump()
        let afterRelease = staticLabel(prefix: "c", in: root).map(windowText) ?? "?"
        model.count = 2
        pump()
        let later = staticLabel(prefix: "c", in: root).map(windowText) ?? "?"
        report("B | @Observable change during drag | during \(during) alive=\(aliveDuring) / release \(afterRelease) / later \(later)")
        XCTAssertTrue(aliveDuring)
        XCTAssertEqual(during, "c0")
        XCTAssertEqual(afterRelease, "c1")
        XCTAssertEqual(later, "c2", "observation must still be registered after the deferred rebuild")
    }

    /// Same, with the interaction started through the host API, so no @State
    /// write (as a slider press makes) forces the deferred rebuild: only the
    /// kept observation flag stops it from being skipped as "inputs unchanged".
    @available(macOS 14.0, iOS 17.0, *)
    func testDeferredObservableRebuildIsNotSkippedAsUnchanged() {
        let model = DragObservedModel()
        let root = winRenderView(SliderBesideObservedTextView(model: model, probe: Probe()), in: testContext())!
        let host = win32ViewHost(ofContainer: root)!
        host.beginInteractiveUpdate()
        model.count = 1
        pump()
        let during = staticLabel(prefix: "c", in: root).map(windowText) ?? "?"
        host.endInteractiveUpdate()
        pump()
        let afterEnd = staticLabel(prefix: "c", in: root).map(windowText) ?? "?"
        model.count = 2
        pump()
        let later = staticLabel(prefix: "c", in: root).map(windowText) ?? "?"
        report("B | @Observable change during an interaction | during \(during) / end \(afterEnd) / later \(later)")
        XCTAssertEqual(during, "c0")
        XCTAssertEqual(afterEnd, "c1")
        XCTAssertEqual(later, "c2")
    }

    func testProgrammaticSliderValueUpdatesInPlace() {
        let p = Probe()
        let root = winRenderView(SliderBesideTitleButtonView(probe: p), in: testContext())!
        let before = sliders(in: root).first!
        p.value.wrappedValue = 40
        pump()
        let after = sliders(in: root).first!
        report("B | slider value set from code | kept=\(after == before) shows \(winSliderValue(after) ?? -1)")
        XCTAssertEqual(after, before, "a value change alone should be applied in place")
        XCTAssertEqual(winSliderValue(after), 40)
    }

    // MARK: .buttonStyle() and .disabled() (#79)

    func testPressHeldOnStyledButtonAcrossTicks() {
        let p = Probe()
        let survived = holdButtonAcrossTicks(HoldStyledButtonView(probe: p), probe: p)
        report("#79 | press held on .buttonStyle(.bordered) button: taps \(p.taps) of 3; survived \(survived) of 3")
        XCTAssertEqual(p.taps, 3)
        XCTAssertEqual(survived, 3)
    }

    func testPressHeldOnEnabledButtonInDisabledFalseAcrossTicks() {
        let p = Probe()
        let survived = holdButtonAcrossTicks(HoldDisabledFalseButtonView(probe: p), probe: p)
        report("#79 | press held on .disabled(false) button: taps \(p.taps) of 3; survived \(survived) of 3")
        XCTAssertEqual(p.taps, 3)
        XCTAssertEqual(survived, 3)
    }

    func testDisabledButtonIsKeptDisabledAcrossTicks() {
        let p = Probe()
        let root = winRenderView(DisabledButtonBesideTickerView(probe: p, disabled: true), in: testContext())!
        let before = flatButtons(in: root).first!.hwnd
        p.n.wrappedValue = 1
        pump()
        let after = flatButtons(in: root).first!.hwnd
        let tick = staticLabel(prefix: "tick", in: root).map(windowText) ?? "?"
        report("#79 | .disabled(true) button beside ticking text | kept=\(after == before) enabled=\(IsWindowEnabled(after)) \(tick)")
        XCTAssertEqual(after, before)
        XCTAssertFalse(IsWindowEnabled(after), "a kept button must stay disabled")
        XCTAssertEqual(tick, "tick 1")
    }

    func testChangedButtonStyleRebuilds() {
        let p = Probe()
        let root = winRenderView(SwitchingStyleButtonView(probe: p), in: testContext())!
        let before = flatButtons(in: root).first!.hwnd
        p.n.wrappedValue = 1
        pump()
        let after = flatButtons(in: root).first!
        report("#79 | .buttonStyle(n == 0 ? .bordered : .plain) | rebuilt=\(after.hwnd != before) style=\(after.state.buttonStyle)")
        XCTAssertNotEqual(after.hwnd, before)
        XCTAssertEqual(after.state.buttonStyle, .plain)
    }

    func testChangedDisabledRebuilds() {
        let p = Probe()
        let root = winRenderView(SwitchingDisabledButtonView(probe: p), in: testContext())!
        let before = flatButtons(in: root).first!.hwnd
        let enabledBefore = IsWindowEnabled(before)
        p.n.wrappedValue = 1
        pump()
        let after = flatButtons(in: root).first!.hwnd
        report("#79 | .disabled(n == 0) | enabled \(enabledBefore) -> \(IsWindowEnabled(after)) rebuilt=\(after != before)")
        XCTAssertFalse(enabledBefore)
        XCTAssertNotEqual(after, before)
        XCTAssertTrue(IsWindowEnabled(after))
    }

    // MARK: Child host in a button label (#78)

    func testPressHeldOnChildHostLabelButtonAcrossTicks() {
        let p = Probe()
        let survived = holdButtonAcrossTicks(
            HoldChildHostLabelButtonView(probe: p, counter: CountProbe()), probe: p)
        report("#78 | press held on child-host label across ticks: taps \(p.taps) of 3; button HWND survived \(survived) of 3")
        XCTAssertEqual(p.taps, 3)
        XCTAssertEqual(survived, 3, "the label's inputs don't change, so the button should be kept")
    }

    func testPressHeldOnImageAndChildHostLabelButtonAcrossTicks() {
        let p = Probe()
        let survived = holdButtonAcrossTicks(
            HoldChildHostLabelButtonView(probe: p, counter: CountProbe(), withImage: true), probe: p)
        report("#78 | press held on Image + child-host label across ticks: taps \(p.taps) of 3; button HWND survived \(survived) of 3")
        XCTAssertEqual(p.taps, 3)
        XCTAssertEqual(survived, 3, "the label's inputs don't change, so the button should be kept")
    }

    func testChangedInputToImageAndChildHostLabelRebuildsButton() {
        let p = Probe()
        let root = winRenderView(
            HoldChildHostLabelButtonView(probe: p, counter: CountProbe(), title: { "t\($0)" }, withImage: true),
            in: testContext())!
        let before = customButtons(in: root).first!
        p.n.wrappedValue = 1
        pump()
        let after = customButtons(in: root).first!
        let shown = staticLabel(prefix: "t1", in: root).map(windowText) ?? "<none>"
        click(after)
        report("#78 | Image + child-host label input t0 -> t1 | shown=\"\(shown)\" rebuilt=\(after != before) taps=\(p.taps)")
        XCTAssertNotEqual(after, before, "a changed input can't be handed to the live child host")
        XCTAssertEqual(shown, "t1 0")
        XCTAssertEqual(p.taps, 1)
    }

    func testChangedInputToChildHostLabelRebuildsButton() {
        let p = Probe()
        let root = winRenderView(
            HoldChildHostLabelButtonView(probe: p, counter: CountProbe(), title: { "t\($0)" }),
            in: testContext())!
        let before = customButtons(in: root).first!
        p.n.wrappedValue = 1
        pump()
        let after = customButtons(in: root).first!
        let shown = staticLabel(prefix: "t1", in: root).map(windowText) ?? "<none>"
        click(after)
        report("#78 | child-host label input t0 -> t1 | shown=\"\(shown)\" rebuilt=\(after != before) taps=\(p.taps)")
        XCTAssertNotEqual(after, before, "a changed input can't be handed to the live child host")
        XCTAssertEqual(shown, "t1 0")
        XCTAssertEqual(p.taps, 1)
    }

    func testChildHostLabelStateChangeKeepsAndResizesButton() {
        assertChildHostLabelStateChangeKeepsAndResizesButton(withImage: false)
    }

    func testImageAndChildHostLabelStateChangeKeepsAndResizesButton() {
        assertChildHostLabelStateChangeKeepsAndResizesButton(withImage: true)
    }

    private func assertChildHostLabelStateChangeKeepsAndResizesButton(withImage: Bool,
                                                                      line: UInt = #line) {
        let p = Probe(), counter = CountProbe()
        let root = winRenderView(
            HoldChildHostLabelButtonView(probe: p, counter: counter, withImage: withImage),
            in: testContext())!
        // Room for the label to grow: a root kept at its first natural width
        // would squeeze the button, which can be narrower than its label
        // since #626 (its text cut short with "…").
        SetWindowPos(root, nil, 0, 0, 400, 100, UINT(SWP_NOZORDER | SWP_NOMOVE))
        let before = customButtons(in: root).first!
        // A tick first, so the parent has taken its narrow path once.
        p.n.wrappedValue = 1
        pump()
        counter.count.wrappedValue = 100000
        pump()
        let after = customButtons(in: root).first!
        let shown = staticLabel(prefix: "hold", in: root).map(windowText) ?? "<none>"
        var r = RECT()
        GetClientRect(after, &r)
        cleanupChildren()
        let freshRoot = winRenderView(
            HoldChildHostLabelButtonView(probe: Probe(), counter: CountProbe(), count: 100000, withImage: withImage),
            in: testContext())!
        SetWindowPos(freshRoot, nil, 0, 0, 400, 100, UINT(SWP_NOZORDER | SWP_NOMOVE))
        var fresh = RECT()
        GetClientRect(customButtons(in: freshRoot).first!, &fresh)
        report("#78 | \(withImage ?"Image + " : "")child-host label state 0 -> 100000 | shown=\"\(shown)\" kept=\(after == before) w=\(r.right) (fresh \(fresh.right)) h=\(r.bottom) (fresh \(fresh.bottom))")
        XCTAssertEqual(shown, "hold 100000", line: line)
        XCTAssertEqual(after, before, "the label's own state change shouldn't rebuild the parent", line: line)
        XCTAssertEqual(r.right, fresh.right, "button width", line: line)
        XCTAssertEqual(r.bottom, fresh.bottom, "button height", line: line)
    }

    // MARK: Decoded image in a button label (#78)

    func testPressHeldOnDecodedImageLabelButtonAcrossTicks() {
        let p = Probe()
        let survived = holdButtonAcrossTicks(HoldDecodedImageButtonView(probe: p), probe: p)
        report("#78 | press held on decoded-image label across ticks: taps \(p.taps) of 3; button HWND survived \(survived) of 3")
        XCTAssertEqual(p.taps, 3)
        XCTAssertEqual(survived, 3, "the pixels don't change, so the button should be kept")
    }

    func testChangedDecodedPixelsRebuildButton() {
        let p = Probe()
        let root = winRenderView(
            HoldDecodedImageButtonView(probe: p, lastByte: { $0 == 0 ? 0xFF : 0x00 }),
            in: testContext())!
        let before = customButtons(in: root).first!
        p.n.wrappedValue = 1
        pump()
        let after = customButtons(in: root).first!
        click(after)
        report("#78 | decoded-image label, last byte changed | rebuilt=\(after != before) taps=\(p.taps)")
        XCTAssertNotEqual(after, before, "different pixels must be rendered, so the button is rebuilt")
        XCTAssertEqual(p.taps, 1)
    }

    // MARK: AnyView (#78)

    func testPressHeldOnAnyViewLabelButtonAcrossTicks() {
        let p = Probe()
        let survived = holdButtonAcrossTicks(HoldAnyViewLabelButtonView(probe: p), probe: p)
        report("#78 | press held on AnyView label across ticks: taps \(p.taps) of 3; button HWND survived \(survived) of 3")
        XCTAssertEqual(p.taps, 3)
        XCTAssertEqual(survived, 3, "the wrapped view doesn't change, so the button should be kept")
    }

    func testTextInAnyViewUpdatesInPlace() {
        let p = Probe()
        let root = winRenderView(AnyViewTickerView(probe: p), in: testContext())!
        let text = staticLabel(prefix: "tick", in: root)!
        p.n.wrappedValue = 1
        pump()
        let after = staticLabel(prefix: "tick", in: root)
        report("#78 | AnyView(Text) tick 0 -> 1 | shown=\"\(after.map(windowText) ?? "<none>")\" kept=\(after == text)")
        XCTAssertEqual(after.map(windowText), "tick 1")
        XCTAssertEqual(after, text, "the wrapped text should update in place")
    }

    func testChangedContentInAnyViewLabelRebuildsButton() {
        let p = Probe()
        let root = winRenderView(HoldAnyViewLabelButtonView(probe: p, label: {
            AnyView(Image(systemName: $0 == 0 ? "star" : "heart"))
        }), in: testContext())!
        let before = customButtons(in: root).first!
        p.n.wrappedValue = 1
        pump()
        let after = customButtons(in: root).first!
        click(after)
        report("#78 | AnyView(Image(star -> heart)) label | rebuilt=\(after != before) taps=\(p.taps)")
        XCTAssertNotEqual(after, before, "a different icon must be rendered, so the button is rebuilt")
        XCTAssertEqual(p.taps, 1)
    }

    func testChangedTypeInAnyViewLabelRebuildsButton() {
        let p = Probe()
        let root = winRenderView(HoldAnyViewLabelButtonView(probe: p, label: {
            $0 == 0 ? AnyView(Image(systemName: "star")) : AnyView(Text("now text"))
        }), in: testContext())!
        let before = customButtons(in: root).first!
        p.n.wrappedValue = 1
        pump()
        let after = customButtons(in: root).first!
        let shown = staticLabel("now text", in: root) != nil
        click(after)
        report("#78 | AnyView(Image -> Text) label | rebuilt=\(after != before) shows text=\(shown) taps=\(p.taps)")
        XCTAssertNotEqual(after, before)
        XCTAssertTrue(shown)
        XCTAssertEqual(p.taps, 1)
    }

    // MARK: Interaction in a child host (#80)

    func testParentFullRebuildIsDeferredWhileChildSliderIsDragged() {
        let p = Probe()
        let root = winRenderView(ParentOfChildSliderView(probe: p), in: testContext())!
        let slider = sliders(in: root).first!
        SendMessageW(slider, UINT(WM_LBUTTONDOWN), WPARAM(MK_LBUTTON), lParam(x: 2, y: 5))
        for _ in 0..<3 {
            p.n.wrappedValue += 1
            pump(timeoutMs: 5)
        }
        var r = RECT()
        GetClientRect(slider, &r)
        SendMessageW(slider, UINT(WM_MOUSEMOVE), WPARAM(MK_LBUTTON), lParam(x: r.right / 2, y: 5))
        let aliveDuring = IsWindow(slider)
        let during = staticLabel(prefix: "p", in: root).map(windowText) ?? "?"
        let value = p.value.wrappedValue
        if aliveDuring { SendMessageW(slider, UINT(WM_LBUTTONUP), 0, lParam(x: r.right / 2, y: 5)) }
        pump()
        let afterRelease = staticLabel(prefix: "p", in: root).map(windowText) ?? "?"
        report("#80 | parent full rebuild during a child-host slider drag | alive=\(aliveDuring) during \(during) value \(Int(value.rounded())) / release \(afterRelease)")
        XCTAssertTrue(aliveDuring, "the parent's full rebuild must not destroy the dragged slider")
        XCTAssertEqual(during, "p0", "the parent's full rebuild waits for the release")
        XCTAssertGreaterThan(value, 40, "the drag keeps writing the binding")
        XCTAssertEqual(afterRelease, "p3", "the deferred parent rebuild runs on release")
    }
}

// MARK: - Child host boundaries
//
// A parent's narrow pass must not apply a description of a child host's
// body: that description comes from a fresh copy with detached @State.

private struct CountingChildView: View {
    @State var count = 0
    var body: some View {
        Button("c\(count)") { count += 1 }
    }
}

private struct ParentOfCountingChildView: View {
    let probe: Probe
    @State var n = 0
    var body: some View {
        let _ = probe.capture($n)
        VStack {
            Text("p\(n)")
            CountingChildView()
        }
    }
}

private struct TitledChildView: View {
    let title: String
    @State var count = 0
    var body: some View {
        Text("\(title) c\(count)")
    }
}

private struct ParentPassingInputView: View {
    let probe: Probe
    @State var n = 0
    var body: some View {
        let _ = probe.capture($n)
        TitledChildView(title: "t\(n)")
    }
}

final class Win32ChildHostBoundaryTests: XCTestCase {
    override func tearDown() {
        super.tearDown()
        cleanupChildren()
    }

    /// Regression from #75: the parent's narrow pass installed the action
    /// of a fresh copy of the child, whose @State is detached.
    func testChildButtonKeepsWritingItsLiveStateAfterParentNarrowPass() {
        let p = Probe()
        let root = winRenderView(ParentOfCountingChildView(probe: p), in: testContext())!
        let parentText = staticLabel(prefix: "p", in: root)!
        p.n.wrappedValue = 1
        pump()
        click(flatButtons(in: root).first!.hwnd)
        pump()
        let shown = flatButtons(in: root).first!.state.title
        let parent = staticLabel(prefix: "p", in: root)!
        print("NARROW-CHECK | child host | parent \(windowText(of: parent)) kept=\(parent == parentText) child \(shown)")
        XCTAssertEqual(windowText(of: parent), "p1")
        XCTAssertEqual(parent, parentText, "the parent's text still updates in place")
        XCTAssertEqual(shown, "c1", "the child's button must still write the child's live state")
    }

    /// The parent's narrow pass must not overwrite the child's live state
    /// with the fresh copy's (c1 back to c0).
    func testChildStateSurvivesParentNarrowPass() {
        let p = Probe()
        let root = winRenderView(ParentOfCountingChildView(probe: p), in: testContext())!
        click(flatButtons(in: root).first!.hwnd)
        pump()
        let before = flatButtons(in: root).first!.state.title
        p.n.wrappedValue = 1
        pump()
        let after = flatButtons(in: root).first!.state.title
        print("NARROW-CHECK | child host | child \(before) -> \(after) after a parent narrow pass")
        XCTAssertEqual(before, "c1")
        XCTAssertEqual(after, "c1")
    }

    /// A changed input can't be handed to the live child host, so the
    /// parent rebuilds and the child shows it.
    func testChangedInputReachesChildHost() {
        let p = Probe()
        let root = winRenderView(ParentPassingInputView(probe: p), in: testContext())!
        p.n.wrappedValue = 1
        pump()
        let shown = staticLabel(prefix: "t", in: root).map(windowText) ?? "?"
        print("NARROW-CHECK | child host | input changed -> \(shown)")
        XCTAssertEqual(shown, "t1 c0")
    }
}

// MARK: - Keyboard focus across a full rebuild (#81)

/// `.bold()` is opaque, so each tick takes a full rebuild.
private struct FocusAcrossRebuildView: View {
    let probe: Probe
    let insertBefore: Bool
    @State var n = 0
    var body: some View {
        let _ = probe.capture($n)
        VStack {
            Text("tick \(n)").bold()
            if insertBefore && n > 0 {
                Button("New") {}
            }
            Button("A") {}
            Button("B") {}
        }
    }
}

private struct CustomFocusView: View {
    let probe: Probe
    @State var n = 0
    var body: some View {
        let _ = probe.capture($n)
        VStack {
            if n > 0 {
                Button(action: {}) { Text("New").padding(4) }
            }
            Button(action: {}) { Text("A").padding(4) }
            Button(action: {}) { Text("B").padding(4) }
        }
    }
}

final class Win32FocusAcrossRebuildTests: XCTestCase {
    override func tearDown() {
        super.tearDown()
        cleanupChildren()
        // These tests show the shared test window; hide it again so later
        // tests run as before, off screen and out of reach of real input.
        if let window = testWindow { ShowWindow(window, SW_HIDE) }
    }

    private func focusedTitle(in root: HWND) -> String {
        guard let focused = GetFocus() else { return "<none>" }
        return flatButtons(in: root).first { $0.hwnd == focused }?.state.title ?? "<not a button>"
    }

    private func run(insertBefore: Bool) -> (before: String, after: String, rebuilt: Bool) {
        let p = Probe()
        let root = winRenderView(FocusAcrossRebuildView(probe: p, insertBefore: insertBefore), in: testContext())!
        ShowWindow(GetAncestor(root, UINT(GA_ROOT)), SW_SHOW)
        let b = flatButtons(in: root).first { $0.state.title == "B" }!.hwnd
        SetFocus(b)
        let before = focusedTitle(in: root)
        p.n.wrappedValue = 1
        pump()
        return (before, focusedTitle(in: root), !IsWindow(b))
    }

    func testFocusStaysOnButtonAcrossFullRebuild() {
        let r = run(insertBefore: false)
        print("NARROW-CHECK | #81 | focus on B, full rebuild | \(r.before) -> \(r.after) rebuilt=\(r.rebuilt)")
        XCTAssertEqual(r.before, "B")
        XCTAssertTrue(r.rebuilt, "the tick must force a full rebuild for this check")
        XCTAssertEqual(r.after, "B")
    }

    func testFocusStaysOnButtonWhenAControlIsInsertedBeforeIt() {
        let r = run(insertBefore: true)
        print("NARROW-CHECK | #81 | focus on B, button inserted before it | \(r.before) -> \(r.after) rebuilt=\(r.rebuilt)")
        XCTAssertEqual(r.before, "B")
        XCTAssertTrue(r.rebuilt)
        XCTAssertEqual(r.after, "B")
    }
}

extension Win32FocusAcrossRebuildTests {
    /// Custom-label buttons have no title: found by their label text.
    func testFocusStaysOnCustomLabelButtonWhenOneIsInsertedBeforeIt() {
        let p = Probe()
        let root = winRenderView(CustomFocusView(probe: p), in: testContext())!
        ShowWindow(GetAncestor(root, UINT(GA_ROOT)), SW_SHOW)
        func label(_ button: HWND?) -> String {
            guard let button else { return "<none>" }
            return descendants(of: button).first { className(of: $0) == "Static" }.map(windowText) ?? "?"
        }
        let b = customButtons(in: root).first { label($0) == "B" }!
        SetFocus(b)
        let before = label(GetFocus())
        p.n.wrappedValue = 1
        pump()
        let after = label(GetFocus())
        print("NARROW-CHECK | #81 | focus on custom-label B, one inserted before it | \(before) -> \(after) rebuilt=\(!IsWindow(b))")
        XCTAssertEqual(before, "B")
        XCTAssertFalse(IsWindow(b), "inserting a button is a structural change: full rebuild")
        XCTAssertEqual(after, "B")
    }
}

// MARK: - Stepper through the runtime rebuild path

private struct StepperView: View {
    let probe: Probe
    @State var n = 0
    var body: some View {
        let _ = probe.capture($n)
        Stepper("Count: \(n)", value: $n, in: 0...2)
    }
}

final class Win32StepperRebuildTests: XCTestCase {
    override func tearDown() {
        super.tearDown()
        cleanupChildren()
    }

    /// With no readout the label is the only place the value shows, so a
    /// click must reach the label through the real rebuild, and the new
    /// controls must carry the range-end state.
    func testStepperClickUpdatesLabelAndRangeEndState() {
        let p = Probe()
        let root = renderInWindow(StepperView(probe: p))
        func buttons() -> [HWND] {
            descendants(of: root).filter { className(of: $0) == "Button" }
        }
        XCTAssertNotNil(staticLabel("Count: 0", in: root))
        XCTAssertEqual(buttons().map { IsWindowEnabled($0) }, [false, true])

        for expected in 1...3 {
            let plus = buttons()[1]
            _ = dispatchCommand(wParam: WPARAM(GetDlgCtrlID(plus)))
            pump()
            let shown = min(expected, 2)
            XCTAssertNotNil(staticLabel("Count: \(shown)", in: root), "after \(expected) presses")
        }
        XCTAssertEqual(p.n.wrappedValue, 2)
        XCTAssertEqual(buttons().map { IsWindowEnabled($0) }, [true, false])
    }
}
