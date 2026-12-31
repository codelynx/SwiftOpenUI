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

/// The child inside a primitive that isn't marked (a ScrollView): still
/// correct, though the parent then rebuilds with it.
@available(macOS 14.0, iOS 17.0, *)
private struct ScrollParent: View {
    let meter: Meter
    let counts: Counts
    @State private var unused = 0
    var body: some View {
        counts.parent += 1
        return ScrollView {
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
            ScrollView {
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
}
