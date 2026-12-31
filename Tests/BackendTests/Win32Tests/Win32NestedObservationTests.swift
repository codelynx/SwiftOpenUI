import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge
import Foundation
import Observation

// #463 (#449 on Win32): an @Observable read in a child host rebuilds only
// that host, not every host above it. A parent still rebuilds for its own
// reads, including reads made only inside a marked primitive's code, and
// stops rebuilding for a property it no longer reads.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUINestedObservationTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, nestedObservationProc, 98, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let nestedObservationProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private func label(_ text: String, in root: HWND) -> HWND? {
    descendants(of: root).first { windowText(of: $0) == text }
}

// MARK: - Fixtures

@available(macOS 14.0, iOS 17.0, *)
@Observable
private final class Meter {
    var value = 0
    var useA = true
    var a = 0
}

/// Body evaluations, by view.
private final class Counts {
    var parent = 0
    var child = 0
}

/// A child with a host of its own (it has @State) that reads the model.
@available(macOS 14.0, iOS 17.0, *)
private struct MeterChild: View {
    let meter: Meter
    let counts: Counts
    @State private var unused = 0
    var body: some View {
        counts.child += 1
        return Text("child \(meter.value)")
    }
}

/// A parent that never reads `meter.value` itself.
@available(macOS 14.0, iOS 17.0, *)
private struct QuietParent: View {
    let meter: Meter
    let counts: Counts
    @State private var unused = 0
    var body: some View {
        counts.parent += 1
        return VStack {
            Text("parent")
            MeterChild(meter: meter, counts: counts)
                .padding(4)
        }
    }
}

/// A parent whose only read of `meter.value` is inside ForEach's content.
@available(macOS 14.0, iOS 17.0, *)
private struct ForEachParent: View {
    let meter: Meter
    let counts: Counts
    @State private var unused = 0
    var body: some View {
        counts.parent += 1
        return VStack {
            ForEach([0], id: \.self) { _ in
                Text("row \(meter.value)")
            }
        }
    }
}

/// A parent that reads `meter.a` only while `meter.useA` is true.
@available(macOS 14.0, iOS 17.0, *)
private struct SwitchingParent: View {
    let meter: Meter
    let counts: Counts
    @State private var unused = 0
    var body: some View {
        counts.parent += 1
        return Text(meter.useA ? "a \(meter.a)" : "off")
    }
}

/// A primitive that isn't marked: it renders its content tracked whole, as
/// any primitive not yet checked does. For the tests, so they don't depend
/// on which of the real ones are marked.
private struct UnmarkedBox<Content: View>: View, WinRenderable {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: Never { fatalError("UnmarkedBox is a primitive view") }
    func winCreateWidget(in context: RenderContext) -> HWND? {
        winRenderView(content, in: context)
    }
}

/// The child inside a primitive that isn't marked: still correct, though
/// the parent then rebuilds with it.
@available(macOS 14.0, iOS 17.0, *)
private struct ScrollParent: View {
    let meter: Meter
    let counts: Counts
    @State private var unused = 0
    var body: some View {
        counts.parent += 1
        return UnmarkedBox {
            MeterChild(meter: meter, counts: counts)
        }
    }
}

/// A child with @State of its own, inside a primitive that isn't marked.
private final class StateProbe {
    var count: Binding<Int>!
}

private struct StatefulChild: View {
    let probe: StateProbe
    @State private var count = 0
    var body: some View {
        let _ = { probe.count = $count }()
        Text("count \(count)")
    }
}

@available(macOS 14.0, iOS 17.0, *)
private struct ScrollStateParent: View {
    let meter: Meter
    let counts: Counts
    let probe: StateProbe
    @State private var unused = 0
    var body: some View {
        counts.parent += 1
        return VStack {
            Text("parent \(meter.value)")
            UnmarkedBox {
                StatefulChild(probe: probe)
            }
        }
    }
}

/// A child with a host of its own that reads `meter.value`.
@available(macOS 14.0, iOS 17.0, *)
private struct ProbeChild: View {
    let meter: Meter
    @State private var unused = 0
    var body: some View {
        Text("probe \(meter.value)")
    }
}

/// A parent that rebuilds for its own @State, with a `ProbeChild` in `wrap`.
@available(macOS 14.0, iOS 17.0, *)
private struct ProbeParent<W: View>: View {
    let meter: Meter
    let probe: StateProbe
    let wrap: (ProbeChild) -> W
    /// Change the parent's structure with each rebuild, so it's a full one
    /// that replaces the child's host, not a text update.
    var restructures = false
    @State private var count = 0
    var body: some View {
        let _ = { probe.count = $count }()
        return VStack {
            Text("parent \(count)")
            if restructures && count % 2 == 1 { Text("odd") }
            wrap(ProbeChild(meter: meter))
        }
    }
}

/// A parent that counts its bodies, with a `MeterChild` in `wrap`.
@available(macOS 14.0, iOS 17.0, *)
private struct WrapParent<W: View>: View {
    let meter: Meter
    let counts: Counts
    let wrap: (MeterChild) -> W
    @State private var unused = 0
    var body: some View {
        counts.parent += 1
        return VStack {
            Text("parent")
            wrap(MeterChild(meter: meter, counts: counts))
        }
    }
}

/// A parent that reads the model only in a ForEach's content, in `wrap`.
@available(macOS 14.0, iOS 17.0, *)
private struct ForEachReadParent<W: View>: View {
    let meter: Meter
    let wrap: (ForEach<Int, Int, Text>) -> W
    @State private var unused = 0
    var body: some View {
        wrap(ForEach([0], id: \.self) { _ in Text("read \(meter.value)") })
    }
}

/// Lazy rows whose content closure reads the model.
@available(macOS 14.0, iOS 17.0, *)
private struct PlainLazyParent: View {
    let meter: Meter
    @State private var unused = 0
    var body: some View {
        ScrollView {
            LazyVStack([0, 1, 2]) { id in
                Text("plain \(id): \(meter.value)")
            }
        }
    }
}

/// `wrap(meter)` in a view with a host of its own: what the container reads
/// of the model is this host's.
@available(macOS 14.0, iOS 17.0, *)
private struct OwnReads<W: View>: View {
    let meter: Meter
    let wrap: (Meter) -> W
    @State private var unused = 0
    var body: some View { wrap(meter) }
}

/// `OwnReads` as a child, beside the parent's own text.
@available(macOS 14.0, iOS 17.0, *)
private struct OwnReadsInAChild<W: View>: View {
    let meter: Meter
    let wrap: (Meter) -> W
    @State private var unused = 0
    var body: some View {
        VStack {
            Text("outer")
            OwnReads(meter: meter, wrap: wrap)
        }
    }
}

private struct MeterItem: Identifiable {
    let id: Int
}

/// The texts in the windows the test window owns: open sheets.
private func presentedTexts() -> [String] {
    var result: [String] = []
    var window = GetTopWindow(nil)
    while let w = window {
        if GetWindow(w, UINT(GW_OWNER)) == testWindow, IsWindowVisible(w) { result += texts(in: w) }
        window = GetWindow(w, UINT(GW_HWNDNEXT))
    }
    return result
}

/// A path with `n` in it, or empty for 0.
private func pathOf(_ n: Int) -> NavigationPath {
    var path = NavigationPath()
    if n > 0 { path.append(n) }
    return path
}

// MARK: - Tests

@available(macOS 14.0, iOS 17.0, *)
final class Win32NestedObservationTests: XCTestCase {
    private func render<V: View>(_ view: V) -> HWND {
        let hwnd = winRenderView(view, in: testContext())!
        pump()
        return hwnd
    }

    func testChildOnlyChangeRebuildsOnlyTheChild() {
        let meter = Meter()
        let counts = Counts()
        let root = render(QuietParent(meter: meter, counts: counts))
        defer { DestroyWindow(root) }
        XCTAssertEqual(texts(in: root), ["parent", "child 0"])
        let parentLabel = label("parent", in: root)
        let parentBodies = counts.parent
        let childBodies = counts.child

        for n in 1...3 {
            meter.value = n
            pump()
        }

        XCTAssertEqual(texts(in: root), ["parent", "child 3"], "the child shows each change")
        XCTAssertGreaterThan(counts.child, childBodies, "the child rebuilds")
        XCTAssertEqual(counts.parent, parentBodies, "the parent never read meter.value")
        XCTAssertEqual(label("parent", in: root), parentLabel, "the parent's controls are kept")
    }

    func testParentRebuildsForAReadInsideForEachContent() {
        let meter = Meter()
        let counts = Counts()
        let root = render(ForEachParent(meter: meter, counts: counts))
        defer { DestroyWindow(root) }
        XCTAssertEqual(texts(in: root), ["row 0"])

        meter.value = 7
        pump()

        XCTAssertEqual(texts(in: root), ["row 7"], "a read in ForEach's content is the parent's")
    }

    func testParentStopsRebuildingForAPropertyItNoLongerReads() {
        let meter = Meter()
        let counts = Counts()
        let root = render(SwitchingParent(meter: meter, counts: counts))
        defer { DestroyWindow(root) }

        meter.a = 1
        pump()
        XCTAssertEqual(texts(in: root), ["a 1"])

        meter.useA = false
        pump()
        XCTAssertEqual(texts(in: root), ["off"])
        let bodies = counts.parent

        for n in 2...4 {
            meter.a = n
            pump()
        }
        XCTAssertEqual(counts.parent, bodies, "the last build didn't read meter.a")

        meter.useA = true
        pump()
        XCTAssertEqual(texts(in: root), ["a 4"], "reading it again subscribes again")
    }

    func testChildInsideAnUnmarkedPrimitiveStillUpdates() {
        let meter = Meter()
        let counts = Counts()
        let root = render(ScrollParent(meter: meter, counts: counts))
        defer { DestroyWindow(root) }
        XCTAssertTrue(texts(in: root).contains("child 0"))

        meter.value = 5
        pump()

        XCTAssertTrue(texts(in: root).contains("child 5"))
        XCTAssertFalse(texts(in: root).contains("child 0"))
    }

    /// A child's own rebuild, for a @State change, doesn't rebuild the parent,
    /// even inside a primitive that's tracked whole: the child's scopes there
    /// sit inside the parent's, and mustn't hand the parent its build token.
    /// The parent still rebuilds for its own read afterwards.
    func testChildStateChangeInsideAnUnmarkedPrimitiveLeavesTheParent() {
        let meter = Meter()
        let counts = Counts()
        let probe = StateProbe()
        let root = render(ScrollStateParent(meter: meter, counts: counts, probe: probe))
        defer { DestroyWindow(root) }
        let parentBodies = counts.parent

        for n in 1...3 {
            probe.count.wrappedValue = n
            pump()
        }
        XCTAssertTrue(texts(in: root).contains("count 3"))
        XCTAssertEqual(counts.parent, parentBodies, "the child's own rebuilds reached the parent")

        meter.value = 9
        pump()
        XCTAssertTrue(texts(in: root).contains("parent 9"), "the parent stopped observing its own read")
    }

    // MARK: - Observers (#472)

    /// Rebuild the parent 6 times. A replaced child host must not leave its
    /// scopes on `meter.value`, which doesn't change until the end.
    private func assertObserversStayFlat<W: View>(_ name: String, restructures: Bool = false,
                                                  line: UInt = #line,
                                                  _ wrap: @escaping (ProbeChild) -> W) {
        #if DEBUG
        let meter = Meter()
        let probe = StateProbe()
        let root = render(ProbeParent(meter: meter, probe: probe, wrap: wrap, restructures: restructures))
        defer { DestroyWindow(root) }
        var counts: [Int] = []
        for n in 1...7 {
            probe.count.wrappedValue = n
            pump()
            XCTAssertTrue(texts(in: root).contains("parent \(n)"), name, line: line)
            counts.append(Win32ObservationScope.liveScopes)
        }
        // Compared across two rebuilds, so a restructuring parent is in the
        // same shape.
        XCTAssertEqual(counts.last, counts[counts.count - 3], "\(name): live scopes after each rebuild \(counts)", line: line)
        XCTAssertEqual(counts.last, counts[0], "\(name): live scopes after each rebuild \(counts)", line: line)
        // Still subscribed.
        meter.value = 1
        pump()
        XCTAssertTrue(texts(in: root).contains("probe 1"), "\(name): stale \(texts(in: root))", line: line)
        #endif
    }

    func testParentRebuildsDoNotAddObservers() {
        assertObserversStayFlat("VStack, text update") { $0 }
        assertObserversStayFlat("VStack, full rebuild", restructures: true) { $0 }
    }

    // MARK: - Marked containers (#463)

    /// A change only the child reads updates the child, and leaves the
    /// parent's body alone.
    private func assertChangeStaysInChild<W: View>(_ name: String, line: UInt = #line,
                                                   _ wrap: @escaping (MeterChild) -> W) {
        let meter = Meter()
        let counts = Counts()
        let root = render(WrapParent(meter: meter, counts: counts, wrap: wrap))
        defer { DestroyWindow(root) }
        XCTAssertTrue(texts(in: root).contains("child 0"), "\(name): \(texts(in: root))", line: line)
        let parentBodies = counts.parent
        for n in 1...3 {
            meter.value = n
            pump()
        }
        XCTAssertTrue(texts(in: root).contains("child 3"), "\(name): stale \(texts(in: root))", line: line)
        XCTAssertEqual(counts.parent, parentBodies, "\(name): the parent rebuilt", line: line)
    }

    /// A read in a ForEach's content inside the container still updates
    /// the parent.
    private func assertForEachReadUpdates<W: View>(_ name: String, line: UInt = #line,
                                                   _ wrap: @escaping (ForEach<Int, Int, Text>) -> W) {
        let meter = Meter()
        let root = render(ForEachReadParent(meter: meter, wrap: wrap))
        defer { DestroyWindow(root) }
        XCTAssertTrue(texts(in: root).contains("read 0"), "\(name): \(texts(in: root))", line: line)
        meter.value = 5
        pump()
        XCTAssertTrue(texts(in: root).contains("read 5"), "\(name): stale \(texts(in: root))", line: line)
    }

    func testPassThroughContainersKeepAChildsChangeToTheChild() {
        assertChangeStaysInChild("overlay content") { $0.overlay { Text("over") } }
        assertChangeStaysInChild("overlay") { child in Text("base").overlay { child } }
        assertChangeStaysInChild("Section") { child in Section { child } }
        assertChangeStaysInChild("Form") { child in Form { child } }
        assertChangeStaysInChild("safeAreaPadding") { $0.safeAreaPadding() }
        assertChangeStaysInChild("safeAreaInset content") { $0.safeAreaInset(edge: .bottom) { Text("inset") } }
        assertChangeStaysInChild("safeAreaInset") { child in Text("x").safeAreaInset(edge: .bottom) { child } }
        assertChangeStaysInChild("ignoresSafeArea") { $0.ignoresSafeArea() }
        assertChangeStaysInChild("aspectRatio") { $0.aspectRatio(2, contentMode: .fit) }
        assertChangeStaysInChild("position") { $0.position(x: 40, y: 10) }
        assertChangeStaysInChild("clipShape") { $0.clipShape(Circle()) }
        assertChangeStaysInChild("shadow") { $0.shadow(radius: 3) }
        assertChangeStaysInChild("rotationEffect") { $0.rotationEffect(.degrees(10)) }
        assertChangeStaysInChild("blur") { $0.blur(radius: 2) }
        assertChangeStaysInChild("animation") { $0.animation(.default, value: 0) }
        assertChangeStaysInChild("help") { $0.help("tip") }
        assertChangeStaysInChild("labelsHidden") { $0.labelsHidden() }
        assertChangeStaysInChild("textSelection") { $0.textSelection(.enabled) }
        assertChangeStaysInChild("lineLimit") { $0.lineLimit(1) }
        assertChangeStaysInChild("truncationMode") { $0.truncationMode(.middle) }
        assertChangeStaysInChild("lineSpacing") { $0.lineSpacing(2) }
        assertChangeStaysInChild("multilineTextAlignment") { $0.multilineTextAlignment(.center) }
        assertChangeStaysInChild("buttonStyle") { $0.buttonStyle(.bordered) }
        assertChangeStaysInChild("toggleStyle") { $0.toggleStyle(.switch) }
        assertChangeStaysInChild("textFieldStyle") { $0.textFieldStyle(.roundedBorder) }
        assertChangeStaysInChild("Grid, GridRow") { child in Grid { GridRow { child; Text("cell") } } }
        assertChangeStaysInChild("Grid, gridCellColumns") { child in Grid { GridRow { child.gridCellColumns(2) } } }
        assertChangeStaysInChild("Grid, auto rows") { child in Grid { child } }
    }

    func testForEachContentInAPassThroughContainerIsTheParentsRead() {
        assertForEachReadUpdates("Grid") { content in Grid { content } }
        assertForEachReadUpdates("Grid, GridRow") { content in Grid { GridRow { content } } }
        assertForEachReadUpdates("Section") { content in Section { content } }
        assertForEachReadUpdates("overlay") { content in Text("base").overlay { VStack { content } } }
    }

    // MARK: - Scroll views and lazy containers (#463, #472)

    func testScrollAndLazyContainersKeepAChildsChangeToTheChild() {
        let grid = [GridItem(), GridItem()]
        assertChangeStaysInChild("ScrollView") { child in ScrollView { child } }
        assertChangeStaysInChild("ScrollView, horizontal") { child in ScrollView(.horizontal) { child } }
        assertChangeStaysInChild("ScrollViewReader") { child in ScrollViewReader { _ in child } }
        assertChangeStaysInChild("LazyVStack, scrolling") { child in
            ScrollView { LazyVStack { ForEach(0..<3) { _ in child } } }
        }
        assertChangeStaysInChild("LazyVStack items, scrolling") { child in
            ScrollView { LazyVStack([0, 1, 2]) { _ in child } }
        }
        assertChangeStaysInChild("LazyVStack, not scrolling") { child in LazyVStack { ForEach(0..<3) { _ in child } } }
        assertChangeStaysInChild("LazyHStack, scrolling") { child in
            ScrollView(.horizontal) { LazyHStack { ForEach(0..<3) { _ in child } } }
        }
        assertChangeStaysInChild("LazyVGrid, scrolling") { child in
            ScrollView { LazyVGrid(columns: grid) { ForEach(0..<4) { _ in child } } }
        }
        assertChangeStaysInChild("LazyVGrid, not scrolling") { child in
            LazyVGrid(columns: grid) { ForEach(0..<4) { _ in child } }
        }
        assertChangeStaysInChild("LazyHGrid, scrolling") { child in
            ScrollView(.horizontal) { LazyHGrid(rows: grid) { ForEach(0..<4) { _ in child } } }
        }
        assertChangeStaysInChild("List") { child in List { ForEach(0..<3) { _ in child } } }
    }

    func testContentClosuresInScrollAndLazyContainersAreTheParentsReads() {
        let grid = [GridItem(), GridItem()]
        assertForEachReadUpdates("ScrollView") { content in ScrollView { content } }
        assertForEachReadUpdates("ScrollViewReader") { content in ScrollViewReader { _ in VStack { content } } }
        assertForEachReadUpdates("LazyVStack, scrolling") { content in ScrollView { LazyVStack { content } } }
        assertForEachReadUpdates("LazyVStack, not scrolling") { content in LazyVStack { content } }
        assertForEachReadUpdates("LazyVGrid, scrolling") { content in ScrollView { LazyVGrid(columns: grid) { content } } }
        assertForEachReadUpdates("LazyVGrid, not scrolling") { content in LazyVGrid(columns: grid) { content } }
        assertForEachReadUpdates("List") { content in List { content } }
    }

    /// A lazy row's content closure (the items initializer's) is the
    /// parent's read.
    func testLazyItemsContentIsTheParentsRead() {
        let meter = Meter()
        let root = render(PlainLazyParent(meter: meter))
        defer { DestroyWindow(root) }
        XCTAssertTrue(texts(in: root).contains("plain 1: 0"))
        meter.value = 6
        pump()
        XCTAssertTrue(texts(in: root).contains("plain 1: 6"), "\(texts(in: root))")
    }

    /// A lazy row with @State of its own follows the model after its parent
    /// rebuilt: the stack keeps the row, so the row must track itself.
    private func assertKeptFollows<W: View>(_ name: String, line: UInt = #line,
                                            _ wrap: @escaping (ProbeChild) -> W) {
        let meter = Meter()
        let probe = StateProbe()
        let root = render(ProbeParent(meter: meter, probe: probe, wrap: wrap))
        defer { DestroyWindow(root) }
        XCTAssertTrue(texts(in: root).contains("probe 0"), "\(name): \(texts(in: root))", line: line)
        for n in 1...2 {
            probe.count.wrappedValue = n
            pump()
        }
        XCTAssertTrue(texts(in: root).contains("parent 2"), name, line: line)
        meter.value = 7
        pump()
        XCTAssertTrue(texts(in: root).contains("probe 7"), "\(name): stale \(texts(in: root))", line: line)
        XCTAssertFalse(texts(in: root).contains("probe 0"), "\(name): a row stale \(texts(in: root))", line: line)
    }

    func testStatefulLazyRowFollowsTheModelAfterAParentRebuild() {
        let grid = [GridItem(), GridItem()]
        assertKeptFollows("LazyVStack") { row in ScrollView { LazyVStack { ForEach(0..<3) { _ in row } } } }
        assertKeptFollows("LazyVStack items") { row in ScrollView { LazyVStack([0, 1]) { _ in row } } }
        assertKeptFollows("LazyHStack") { row in ScrollView(.horizontal) { LazyHStack { ForEach(0..<3) { _ in row } } } }
        assertKeptFollows("LazyVGrid") { row in ScrollView { LazyVGrid(columns: grid) { ForEach(0..<4) { _ in row } } } }
        assertKeptFollows("List") { row in List { ForEach(0..<3) { _ in row } } }
        assertKeptFollows("List, unmarked around it") { row in UnmarkedBox { List { ForEach(0..<3) { _ in row } } } }
    }

    func testParentRebuildsDoNotAddObserversInScrollViews() {
        assertObserversStayFlat("ScrollView") { child in ScrollView { child } }
        assertObserversStayFlat("ScrollView, full rebuild", restructures: true) { child in ScrollView { child } }
        assertObserversStayFlat("LazyVStack row", restructures: true) { child in
            ScrollView { LazyVStack { ForEach(0..<2) { _ in child } } }
        }
    }

    // MARK: - The last containers tracked whole (#472)

    func testTheLastContainersKeepAChildsChangeToTheChild() {
        assertChangeStaysInChild("GeometryReader") { child in GeometryReader { _ in child } }
        assertChangeStaysInChild("DisclosureGroup") { child in
            DisclosureGroup("group", isExpanded: .constant(true)) { child }
        }
        assertChangeStaysInChild("ViewThatFits") { child in ViewThatFits { child } }
        assertChangeStaysInChild("TabView") { child in TabView { Tab("tab") { child } } }
        assertChangeStaysInChild("sheet anchor") { $0.sheet(isPresented: .constant(false)) { Text("sheet") } }
    }

    func testContentClosuresInTheLastContainersAreTheParentsReads() {
        assertForEachReadUpdates("GeometryReader") { content in GeometryReader { _ in VStack { content } } }
        assertForEachReadUpdates("DisclosureGroup") { content in
            DisclosureGroup("group", isExpanded: .constant(true)) { content }
        }
        assertForEachReadUpdates("ViewThatFits") { content in ViewThatFits { VStack { content } } }
        assertForEachReadUpdates("TabView") { content in TabView { Tab("tab") { VStack { content } } } }
        assertForEachReadUpdates("sheet anchor") { content in
            VStack { content }.sheet(isPresented: .constant(false)) { Text("sheet") }
        }
    }

    func testParentRebuildsDoNotAddObserversInTheLastContainers() {
        assertObserversStayFlat("GeometryReader", restructures: true) { child in GeometryReader { _ in child } }
        assertObserversStayFlat("DisclosureGroup", restructures: true) { child in
            DisclosureGroup("group", isExpanded: .constant(true)) { child }
        }
        assertObserversStayFlat("ViewThatFits", restructures: true) { child in ViewThatFits { child } }
        assertObserversStayFlat("TabView", restructures: true) { child in TabView { Tab("tab") { child } } }
        assertObserversStayFlat("sheet anchor", restructures: true) {
            $0.sheet(isPresented: .constant(false)) { Text("sheet") }
        }
    }

    /// What the container reads itself (a title, a sheet's binding, a
    /// closure) still updates it, at the root and in a child with a host of
    /// its own.
    private func assertOwnReadUpdates<W: View>(_ name: String, shows expected: String, presented: Bool = false,
                                               line: UInt = #line, _ wrap: @escaping (Meter) -> W) {
        for nested in [false, true] {
            let meter = Meter()
            let root = nested ? render(OwnReadsInAChild(meter: meter, wrap: wrap)) : render(OwnReads(meter: meter, wrap: wrap))
            let shown = { presented ? presentedTexts() : texts(in: root) }
            XCTAssertFalse(shown().contains(expected), "\(name), nested \(nested): shown early", line: line)
            meter.value = 5
            pump()
            XCTAssertTrue(shown().contains(expected), "\(name), nested \(nested): stale \(shown())", line: line)
            DestroyWindow(root)
            closeOwnedWindows()
            pump()
        }
    }

    private func closeOwnedWindows() {
        var owned: [HWND] = []
        var window = GetTopWindow(nil)
        while let w = window {
            if GetWindow(w, UINT(GW_OWNER)) == testWindow { owned.append(w) }
            window = GetWindow(w, UINT(GW_HWNDNEXT))
        }
        owned.forEach { DestroyWindow($0) }
    }

    func testTheLastContainersStillUpdateForTheirOwnReads() {
        assertOwnReadUpdates("GeometryReader", shows: "geometry 5") { meter in
            GeometryReader { _ in Text("geometry \(meter.value)") }
        }
        assertOwnReadUpdates("DisclosureGroup title", shows: "▼ group 5") { meter in
            DisclosureGroup("group \(meter.value)", isExpanded: .constant(true)) { Text("content") }
        }
        assertOwnReadUpdates("DisclosureGroup expansion", shows: "content") { meter in
            DisclosureGroup("group", isExpanded: .constant(meter.value > 0)) { Text("content") }
        }
        assertOwnReadUpdates("ViewThatFits", shows: "fits 5") { meter in ViewThatFits { Text("fits \(meter.value)") } }
        assertOwnReadUpdates("TabView title", shows: "tab 5") { meter in
            TabView { Tab("tab \(meter.value)") { Text("page") } }
        }
        assertOwnReadUpdates("sheet isPresented", shows: "sheet", presented: true) { meter in
            Text("anchor").sheet(isPresented: Binding(get: { meter.value > 0 }, set: { _ in })) { Text("sheet") }
        }
        assertOwnReadUpdates("sheet item", shows: "item 5", presented: true) { meter in
            Text("anchor").sheet(item: Binding(get: { meter.value > 0 ? MeterItem(id: meter.value) : nil }, set: { _ in })) {
                Text("item \($0.id)")
            }
        }
    }

    func testTheItemSheetAnchorKeepsAChildsChangeToTheChild() {
        assertChangeStaysInChild("sheet(item:) anchor") {
            $0.sheet(item: Binding<MeterItem?>(get: { nil }, set: { _ in })) { Text("item \($0.id)") }
        }
        assertObserversStayFlat("sheet(item:) anchor", restructures: true) {
            $0.sheet(item: Binding<MeterItem?>(get: { nil }, set: { _ in })) { Text("item \($0.id)") }
        }
    }

    // MARK: - The other containers tracked whole (#472)

    // Each one, measured before it was marked: one more live scope per
    // parent rebuild, and a change only the child read rebuilt the parent
    // (2 -> 8 parent bodies).

    func testTheOtherContainersKeepAChildsChangeToTheChild() {
        assertChangeStaysInChild("Button label") { child in Button(action: {}) { child } }
        // Not NavigationStack: it finds its title in its root's body, a
        // child host's included, so what that body reads is the stack's
        // read too (a root whose .navigationTitle reads its own state must
        // update the title).
        assertChangeStaysInChild("navigationTitle") { $0.navigationTitle("t") }
        assertChangeStaysInChild("navigationDestination") { $0.navigationDestination(for: Int.self) { Text("\($0)") } }
        assertChangeStaysInChild("NavigationSplitView sidebar") { child in NavigationSplitView { child } detail: { Text("d") } }
        assertChangeStaysInChild("NavigationSplitView detail") { child in NavigationSplitView { Text("s") } detail: { child } }
        assertChangeStaysInChild("navigationSplitViewColumnWidth") { child in NavigationSplitView { child.navigationSplitViewColumnWidth(150) } detail: { Text("d") } }
        assertChangeStaysInChild("onTapGesture") { $0.onTapGesture {} }
        assertChangeStaysInChild("onLongPressGesture") { $0.onLongPressGesture {} }
        assertChangeStaysInChild("contextMenu") { $0.contextMenu { MenuItem("x") {} } }
        assertChangeStaysInChild("onExitCommand") { $0.onExitCommand {} }
        assertChangeStaysInChild("onSubmit") { $0.onSubmit {} }
        assertChangeStaysInChild("keyboardShortcut") { $0.keyboardShortcut("k") }
        assertChangeStaysInChild("popover anchor") { $0.popover(isPresented: .constant(false)) { Text("p") } }
        assertChangeStaysInChild("fullScreenCover anchor") { $0.fullScreenCover(isPresented: .constant(false)) { Text("p") } }
        assertChangeStaysInChild("alert anchor") { $0.alert("a", isPresented: .constant(false), actions: []) }
        assertChangeStaysInChild("confirmationDialog anchor") { $0.confirmationDialog("c", isPresented: .constant(false), actions: []) }
        assertChangeStaysInChild("searchable") { $0.searchable(text: .constant("")) }
        assertChangeStaysInChild("toolbar") { $0.toolbar { ToolbarItem { Text("t") } } }
    }

    func testParentRebuildsDoNotAddObserversInTheOtherContainers() {
        assertObserversStayFlat("Button label", restructures: true) { child in Button(action: {}) { child } }
        assertObserversStayFlat("NavigationStack", restructures: true) { child in NavigationStack { child } }
        assertObserversStayFlat("NavigationLink label", restructures: true) { child in NavigationStack { NavigationLink(value: 1) { child } } }
        assertObserversStayFlat("navigationTitle", restructures: true) { $0.navigationTitle("t") }
        assertObserversStayFlat("navigationDestination", restructures: true) { $0.navigationDestination(for: Int.self) { Text("\($0)") } }
        assertObserversStayFlat("NavigationSplitView sidebar", restructures: true) { child in NavigationSplitView { child } detail: { Text("d") } }
        assertObserversStayFlat("NavigationSplitView detail", restructures: true) { child in NavigationSplitView { Text("s") } detail: { child } }
        assertObserversStayFlat("navigationSplitViewColumnWidth", restructures: true) { child in NavigationSplitView { child.navigationSplitViewColumnWidth(150) } detail: { Text("d") } }
        assertObserversStayFlat("onTapGesture", restructures: true) { $0.onTapGesture {} }
        assertObserversStayFlat("onLongPressGesture", restructures: true) { $0.onLongPressGesture {} }
        assertObserversStayFlat("contextMenu", restructures: true) { $0.contextMenu { MenuItem("x") {} } }
        assertObserversStayFlat("onExitCommand", restructures: true) { $0.onExitCommand {} }
        assertObserversStayFlat("onSubmit", restructures: true) { $0.onSubmit {} }
        assertObserversStayFlat("keyboardShortcut", restructures: true) { $0.keyboardShortcut("k") }
        assertObserversStayFlat("popover anchor", restructures: true) { $0.popover(isPresented: .constant(false)) { Text("p") } }
        assertObserversStayFlat("fullScreenCover anchor", restructures: true) { $0.fullScreenCover(isPresented: .constant(false)) { Text("p") } }
        assertObserversStayFlat("alert anchor", restructures: true) { $0.alert("a", isPresented: .constant(false), actions: []) }
        assertObserversStayFlat("confirmationDialog anchor", restructures: true) { $0.confirmationDialog("c", isPresented: .constant(false), actions: []) }
        assertObserversStayFlat("searchable", restructures: true) { $0.searchable(text: .constant("")) }
        assertObserversStayFlat("toolbar", restructures: true) { $0.toolbar { ToolbarItem { Text("t") } } }
    }

    func testTheOtherContainersStillUpdateForTheirOwnReads() {
        assertOwnReadUpdates("Button label", shows: "button 5") { meter in
            // A custom label (a Text alone is a native button's title).
            Button(action: {}) { VStack { Text("button \(meter.value)") } }
        }
        assertOwnReadUpdates("NavigationStack title", shows: "nav 5") { meter in
            NavigationStack { Text("root").navigationTitle("nav \(meter.value)") }
        }
        assertOwnReadUpdates("NavigationStack path", shows: "page 5") { meter in
            NavigationStack(path: Binding(get: { pathOf(meter.value) }, set: { _ in })) {
                Text("root").navigationDestination(for: Int.self) { Text("page \($0)") }
            }
        }
        assertOwnReadUpdates("navigationDestination, a page pushed again", shows: "dest 5") { meter in
            NavigationStack(path: .constant(pathOf(1))) {
                Text("root").navigationDestination(for: Int.self) { _ in Text("dest \(meter.value)") }
            }
        }
        assertOwnReadUpdates("searchable text", shows: "query 5") { meter in
            Text("content").searchable(text: Binding(get: { "query \(meter.value)" }, set: { _ in }))
        }
        assertOwnReadUpdates("popover isPresented", shows: "popover", presented: true) { meter in
            Text("anchor").popover(isPresented: Binding(get: { meter.value > 0 }, set: { _ in })) { Text("popover") }
        }
        assertOwnReadUpdates("fullScreenCover isPresented", shows: "cover", presented: true) { meter in
            Text("anchor").fullScreenCover(isPresented: Binding(get: { meter.value > 0 }, set: { _ in })) { Text("cover") }
        }
    }

    /// An alert or confirmation dialog asks when its binding becomes true.
    func testDialogsStillShowForTheirOwnReads() {
        defer { win32DialogTestHook = nil }
        for kind in ["alert", "confirmationDialog"] {
            for nested in [false, true] {
                var asked: [String] = []
                win32DialogTestHook = { asked.append($0.title); return nil }
                let meter = Meter()
                let wrap: (Meter) -> AnyView = { meter in
                    let shown = Binding(get: { meter.value > 0 }, set: { _ in })
                    return kind == "alert"
                        ? AnyView(Text("anchor").alert("asked \(kind)", isPresented: shown, actions: []))
                        : AnyView(Text("anchor").confirmationDialog("asked \(kind)", isPresented: shown, actions: []))
                }
                let root = nested ? render(OwnReadsInAChild(meter: meter, wrap: wrap)) : render(OwnReads(meter: meter, wrap: wrap))
                XCTAssertEqual(asked, [], "\(kind), nested \(nested)")
                meter.value = 5
                pump()
                XCTAssertEqual(asked.first, "asked \(kind)", "\(kind), nested \(nested): not asked")
                DestroyWindow(root)
                pump()
            }
        }
    }
}
