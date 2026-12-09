import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// RFC #37: a stateful child keeps its @State and @StateObject when its
// parent rebuilds, as in SwiftUI.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIChildStateTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, childStateProc, 97, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let childStateProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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


/// The children's state, by label, from their latest body.
private final class Probe {
    var counters: [String: Binding<Int>] = [:]
    var objects: [String: ChildModel] = [:]
    var parent: Binding<Int>!
    var flag: Binding<Bool>!
    var items: Binding<[String]>!
}

final class ChildModel: SwiftOpenUI.ObservableObject {
    @SwiftOpenUI.Published var value = 0
    static var made = 0
    init() { ChildModel.made += 1 }
}

private struct Counter: View {
    let label: String
    let probe: Probe
    @State var n = 0
    var body: some View {
        let _ = { probe.counters[label] = $n }()
        Text("\(label)=\(n)")
    }
}

private struct Owner: View {
    let label: String
    let probe: Probe
    @SwiftOpenUI.StateObject var model = ChildModel()
    var body: some View {
        let _ = { probe.objects[label] = model }()
        Text("\(label) obj \(model.value)")
    }
}

/// The RFC's example, plus a sibling an `if` inserts above the counter.
private struct Parent: View {
    let probe: Probe
    @State var count = 0
    @State var banner = false
    var body: some View {
        let _ = { probe.parent = $count; probe.flag = $banner }()
        VStack {
            Text("parent \(count)")
            if banner { Counter(label: "banner", probe: probe) }
            Counter(label: "c", probe: probe)
            Owner(label: "o", probe: probe)
            // A structural change on every count, so the rebuild can't
            // take the narrow text path, which keeps children by accident.
            ForEach(0..<count, id: \.self) { Text("row \($0)") }
        }
    }
}

private struct Hider: View {
    let probe: Probe
    @State var count = 0
    @State var show = true
    var body: some View {
        let _ = { probe.parent = $count; probe.flag = $show }()
        VStack {
            Text("parent \(count)")
            if show { Counter(label: "c", probe: probe) }
        }
    }
}

private struct Rows: View {
    let probe: Probe
    @State var items = ["a", "b", "c"]
    var body: some View {
        let _ = { probe.items = $items }()
        VStack {
            ForEach(items, id: \.self) { Counter(label: $0, probe: probe) }
        }
    }
}

private struct Tabs: View {
    let probe: Probe
    @State var count = 0
    var body: some View {
        let _ = { probe.parent = $count }()
        VStack {
            ForEach(0..<count, id: \.self) { Text("row \($0)") }
            TabView {
                Tab("One") { Counter(label: "t1", probe: probe) }
                Tab("Two") { Counter(label: "t2", probe: probe) }
            }
        }
    }
}

final class Win32ChildStateTests: XCTestCase {
    override func setUp() {
        super.setUp()
        ChildModel.made = 0
    }

    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        super.tearDown()
    }

    private func render<V: View>(_ view: V) throws -> HWND {
        let root = try XCTUnwrap(winRenderView(view, in: testContext()))
        pump()
        return root
    }

    private func set(_ binding: Binding<Int>?, _ value: Int) {
        binding?.wrappedValue = value
        pump()
    }

    /// The RFC's example: on develop, the child counter reset to 0.
    func testChildCounterSurvivesParentRebuild() throws {
        let probe = Probe()
        let root = try render(Parent(probe: probe))
        set(probe.counters["c"], 5)
        XCTAssertTrue(texts(in: root).contains("c=5"))
        set(probe.parent, 1)
        set(probe.parent, 2)
        XCTAssertTrue(texts(in: root).contains("row 1"), "no structural rebuild")
        XCTAssertTrue(texts(in: root).contains("c=5"), "\(texts(in: root))")
    }

    /// A sibling an `if` inserts above the child doesn't shift its identity.
    func testInsertedSiblingDoesNotShiftState() throws {
        let probe = Probe()
        let root = try render(Parent(probe: probe))
        set(probe.counters["c"], 5)
        probe.flag.wrappedValue = true
        pump()
        XCTAssertTrue(texts(in: root).contains("banner=0"))
        XCTAssertTrue(texts(in: root).contains("c=5"), "\(texts(in: root))")
    }

    func testStateObjectKeepsItsObject() throws {
        let probe = Probe()
        let root = try render(Parent(probe: probe))
        let object = try XCTUnwrap(probe.objects["o"])
        object.value = 7
        pump()
        set(probe.parent, 1)
        XCTAssertTrue(probe.objects["o"] === object)
        XCTAssertEqual(ChildModel.made, 1)
        XCTAssertTrue(texts(in: root).contains("o obj 7"), "\(texts(in: root))")
        // The object still drives the child after the parent rebuild.
        object.value = 8
        pump()
        XCTAssertTrue(texts(in: root).contains("o obj 8"), "\(texts(in: root))")
    }

    /// Hidden by an `if` and shown again, the child starts fresh.
    func testHiddenChildStartsFresh() throws {
        let probe = Probe()
        let root = try render(Hider(probe: probe))
        set(probe.counters["c"], 5)
        probe.flag.wrappedValue = false
        pump()
        probe.flag.wrappedValue = true
        pump()
        XCTAssertTrue(texts(in: root).contains("c=0"), "\(texts(in: root))")
    }

    /// ForEach rows keep their own state when reordered or when a row is
    /// inserted before them.
    func testKeyedRowsKeepStateAcrossReorder() throws {
        let probe = Probe()
        let root = try render(Rows(probe: probe))
        set(probe.counters["a"], 1)
        set(probe.counters["c"], 3)
        probe.items.wrappedValue = ["z", "c", "b", "a"]
        pump()
        let shown = texts(in: root)
        XCTAssertTrue(shown.contains("a=1"), "\(shown)")
        XCTAssertTrue(shown.contains("b=0"), "\(shown)")
        XCTAssertTrue(shown.contains("c=3"), "\(shown)")
        XCTAssertTrue(shown.contains("z=0"), "\(shown)")
    }

    /// Two tabs of the same type keep separate state across a rebuild.
    func testSameTypeTabsKeepSeparateState() throws {
        let probe = Probe()
        let root = try render(Tabs(probe: probe))
        set(probe.counters["t1"], 1)
        set(probe.counters["t2"], 2)
        set(probe.parent, 1)
        let shown = texts(in: root)
        XCTAssertTrue(shown.contains("t1=1"), "\(shown)")
        // Only the selected tab has windows (#290): show tab Two.
        let two = try XCTUnwrap(descendants(of: root).first { windowText(of: $0) == "Two" })
        XCTAssertTrue(dispatchCommand(wParam: WPARAM(GetDlgCtrlID(two))))
        pump()
        let afterSwitch = texts(in: root)
        XCTAssertTrue(afterSwitch.contains("t2=2"), "\(afterSwitch)")
    }
}
