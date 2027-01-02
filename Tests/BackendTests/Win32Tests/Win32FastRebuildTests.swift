import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// A full rebuild lays each container out once, from the top, after the tree
// is built (Win32LayoutHold.swift): the same windows in the same places as
// laying out at every resize, with far fewer placements.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIFastRebuildTest".utf16) + [0]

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
                            0, 0, 700, 600, nil, nil, testHInstance, nil)
        }
        SetWindowSubclass(testWindow, fastRebuildTestProc, 131, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let fastRebuildTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private func pump(timeoutMs: DWORD = 40) {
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

// MARK: - Counting placements

private var placements = 0

/// Counts every window placement (WM_WINDOWPOSCHANGING) on this thread.
private let countPlacement: HOOKPROC = { code, wParam, lParam in
    if code >= 0, let message = UnsafePointer<CWPSTRUCT>(bitPattern: Int(lParam)),
       message.pointee.message == UINT(WM_WINDOWPOSCHANGING) {
        placements += 1
    }
    return CallNextHookEx(nil, code, wParam, lParam)
}

private func countingPlacements(_ work: () -> Void) -> Int {
    placements = 0
    let hook = SetWindowsHookExW(WH_CALLWNDPROC, countPlacement, nil, GetCurrentThreadId())
    work()
    if let hook { UnhookWindowsHookEx(hook) }
    return placements
}

// MARK: - The windows' rectangles

private struct Placed: Equatable, CustomStringConvertible {
    let depth: Int
    let className: String
    let rect: RECT
    let visible: Bool

    static func == (a: Placed, b: Placed) -> Bool {
        a.depth == b.depth && a.className == b.className && a.visible == b.visible
            && a.rect.left == b.rect.left && a.rect.top == b.rect.top
            && a.rect.right == b.rect.right && a.rect.bottom == b.rect.bottom
    }

    var description: String {
        "\(String(repeating: " ", count: depth))\(className) (\(rect.left),\(rect.top),\(rect.right),\(rect.bottom))\(visible ? "" : " hidden")"
    }
}

private func className(of hwnd: HWND) -> String {
    var buffer = [WCHAR](repeating: 0, count: 64)
    guard GetClassNameW(hwnd, &buffer, Int32(buffer.count)) > 0 else { return "" }
    return String(decodingCString: buffer, as: UTF16.self)
}

/// Every window under `parent`, in z-order, with its rectangle in the test
/// window's client coordinates.
private func placedWindows(under parent: HWND, depth: Int = 0) -> [Placed] {
    var result: [Placed] = []
    var child = GetWindow(parent, UINT(GW_CHILD))
    while let c = child {
        var r = RECT()
        GetWindowRect(c, &r)
        withUnsafeMutablePointer(to: &r) { ptr in
            ptr.withMemoryRebound(to: POINT.self, capacity: 2) { MapWindowPoints(nil, testWindow, $0, 2) }
        }
        result.append(Placed(depth: depth, className: className(of: c), rect: r,
                             visible: IsWindowVisible(c)))
        result.append(contentsOf: placedWindows(under: c, depth: depth + 1))
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
    return result
}

// MARK: - Trees

private struct NestedStacks: View {
    var body: some View {
        VStack(spacing: 8) {
            ForEach(0..<4, id: \.self) { i in
                HStack {
                    Text("Row \(i)").padding(4).background(Color.blue.opacity(0.2))
                    Spacer()
                    VStack(alignment: .trailing) {
                        Text("first")
                        Text("second").frame(width: 70)
                    }
                    .padding(.horizontal, 6)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.gray.opacity(0.2)))
                }
                .frame(maxWidth: .infinity)
            }
            ZStack(alignment: .leading) {
                Color.green.frame(height: 30)
                Text("over the color").padding(.leading, 10)
            }
        }
        .padding()
    }
}

private struct WithGeometryReader: View {
    var body: some View {
        VStack {
            Text("Above")
            HStack {
                Text("Left")
                GeometryReader { proxy in
                    Color.red.frame(width: proxy.size.width / 2, height: proxy.size.height / 2)
                }
                Text("Right")
            }
            .frame(height: 90)
            Text("Below")
        }
        .padding(12)
    }
}

private struct WithScrollView: View {
    var body: some View {
        VStack {
            Text("Header").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(0..<20, id: \.self) { i in
                        HStack { Text("Item \(i)"); Spacer(); Text("\(i * 7)") }
                    }
                }
                .padding(.horizontal)
            }
            .frame(height: 160)
        }
    }
}

private let longText = "A long line of text that has to wrap onto several lines when the space it gets is narrow enough."

private struct WithWrappedText: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(longText).frame(maxWidth: 220)
            HStack(alignment: .top) {
                Text(longText)
                Text("Side").padding(6).background(Color.yellow)
            }
            .frame(width: 320)
        }
        .padding()
    }
}

private struct WithShadowAndOffset: View {
    var body: some View {
        VStack(spacing: 16) {
            ZStack {
                Capsule().fill(Color.gray).frame(width: 240, height: 16)
                Circle().fill(Color.white).frame(width: 26, height: 26)
                    .shadow(radius: 3)
                    .offset(x: 60)
            }
            HStack {
                Text("Card").padding().background(Color.white).shadow(radius: 4)
                Text("Moved").offset(x: 12, y: 4)
            }
        }
        .padding(20)
    }
}

/// Stacks in stacks, each level padded: a window at the bottom has a
/// container around it at every level.
private struct DeepNesting: View {
    let depth: Int
    var body: some View { nested(depth) }

    private func nested(_ level: Int) -> AnyView {
        guard level > 0 else { return AnyView(Text("leaf").padding(2)) }
        return AnyView(
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    nested(level - 1).padding(.leading, 4)
                    Spacer()
                    Text("level \(level)")
                }
                Text("below \(level)").frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(2)
        )
    }
}

// MARK: - Tests

final class Win32FastRebuildTests: XCTestCase {
    override func tearDown() {
        win32HoldsLayoutDuringRebuild = true
        super.tearDown()
    }

    private func makeHost<V: View>(_ view: V) -> Win32ViewHost {
        let ctx = testContext()
        let host = Win32ViewHost(
            context: ctx,
            buildBody: { winRenderView(view, in: $0) },
            describeBody: { winDescribeView(view) }
        )
        if let child = host.buildBody(RenderContext(parent: host.container, hInstance: ctx.hInstance)) {
            host.addChild(child)
        }
        SetWindowPos(host.container, nil, 0, 0, 520, 480, UINT(SWP_NOZORDER))
        pump()
        return host
    }

    /// A full rebuild.
    private func rebuild(_ host: Win32ViewHost, holding: Bool) {
        win32HoldsLayoutDuringRebuild = holding
        defer { win32HoldsLayoutDuringRebuild = true }
        host.scheduleFullRebuild()
        pump()
    }

    /// A full rebuild, counting its placements. The counting hook sends
    /// every message through the kernel, which a deep cascade of nested
    /// placements can run out of room for: only counted, never compared.
    private func placementsOfRebuild(_ host: Win32ViewHost, holding: Bool) -> Int {
        countingPlacements { rebuild(host, holding: holding) }
    }

    private func assertSamePlaces<V: View>(_ view: V, file: StaticString = #filePath, line: UInt = #line) {
        let host = makeHost(view)
        defer { DestroyWindow(host.container) }
        rebuild(host, holding: false)
        let before = placedWindows(under: host.container)
        rebuild(host, holding: true)
        let after = placedWindows(under: host.container)
        XCTAssertGreaterThan(before.count, 3, file: file, line: line)
        XCTAssertEqual(before.count, after.count, "window count", file: file, line: line)
        // The windows directly in the container (the tree, and the lifted
        // layers with their halos) may change order where they don't
        // overlap; where they do, the order is what's seen.
        let groupsBefore = topLevelGroups(before), groupsAfter = topLevelGroups(after)
        XCTAssertEqual(groupsBefore.map(\.text).sorted(), groupsAfter.map(\.text).sorted(),
                       "the windows and their rectangles", file: file, line: line)
        for i in groupsBefore.indices {
            for j in groupsBefore.indices where j > i && intersect(groupsBefore[i].rect, groupsBefore[j].rect) {
                guard let a = groupsAfter.firstIndex(where: { $0.text == groupsBefore[i].text }),
                      let b = groupsAfter.firstIndex(where: { $0.text == groupsBefore[j].text }) else { continue }
                XCTAssertLessThan(a, b, "overlapping windows swapped:\n\(groupsBefore[i].text)\n\(groupsBefore[j].text)",
                                  file: file, line: line)
            }
        }
    }

    /// Each window directly in the container with what's inside it; a
    /// halo goes with the lifted window above it.
    private func topLevelGroups(_ placed: [Placed]) -> [(text: String, rect: RECT)] {
        var groups: [(text: String, rect: RECT)] = []
        for p in placed {
            if p.depth == 0, p.className != "SwiftUILiftHalo" || groups.isEmpty {
                groups.append((p.description, p.rect))
            } else {
                groups[groups.count - 1].text += "\n" + p.description
            }
        }
        return groups
    }

    private func intersect(_ a: RECT, _ b: RECT) -> Bool {
        a.left < b.right && b.left < a.right && a.top < b.bottom && b.top < a.bottom
    }

    func testNestedStacksArePlacedTheSame() { assertSamePlaces(NestedStacks()) }
    func testAGeometryReaderIsPlacedTheSame() { assertSamePlaces(WithGeometryReader()) }
    func testAScrollViewIsPlacedTheSame() { assertSamePlaces(WithScrollView()) }
    func testWrappedTextIsPlacedTheSame() { assertSamePlaces(WithWrappedText()) }
    func testShadowsAndOffsetsArePlacedTheSame() { assertSamePlaces(WithShadowAndOffset()) }
    func testADeepTreeIsPlacedTheSame() { assertSamePlaces(DeepNesting(depth: 7)) }

    /// Each window of a deep tree is placed a few times per rebuild, not
    /// once per container around it (held, under 3 per window; Color
    /// Studio went from 1738 placements for 229 windows to 666).
    func testARebuildPlacesEachWindowAFewTimes() {
        let host = makeHost(DeepNesting(depth: 7))
        defer { DestroyWindow(host.container) }
        let windows = placedWindows(under: host.container).count
        let everyResize = placementsOfRebuild(host, holding: false)
        let once = placementsOfRebuild(host, holding: true)
        print("placements per rebuild of \(windows) windows: at every resize \(everyResize), held \(once)")
        XCTAssertLessThan(once, everyResize)
        XCTAssertLessThanOrEqual(once, windows * 3, "placements for \(windows) windows")
    }
}

