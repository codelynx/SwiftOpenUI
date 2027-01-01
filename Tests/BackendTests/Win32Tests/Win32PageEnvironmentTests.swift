import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// A pushed page takes the environment around its NavigationStack, and only
// that: not what is set on the link, on a container inside the stack or
// around .navigationDestination, as measured in SwiftUI (#630). The same
// whether a host rebuilds the stack (the page is pushed again as it
// renders) or not (the page is built at the click). A link in the stack's
// toolbar opens its page.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIPageEnvTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, pageEnvTestProc, 103, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

private let pageEnvTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private func pump(timeoutMs: DWORD = 30, limitMs: DWORD = 3000) {
    let start = GetTickCount()
    var msg = MSG()
    var idle = false
    repeat {
        idle = true
        while (GetTickCount() - start) < limitMs, PeekMessageW(&msg, nil, 0, 0, UINT(PM_REMOVE)) {
            idle = false
            TranslateMessage(&msg)
            DispatchMessageW(&msg)
        }
        Sleep(1)
    } while (GetTickCount() - start) < limitMs && (!idle || (GetTickCount() - start) < timeoutMs)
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

private func all(_ root: HWND) -> [HWND] { [root] + descendants(of: root) }

/// The flat buttons (string titles) under `root`, in order.
private func flatButtons(in root: HWND) -> [HWND] {
    all(root).filter { win32FlatButtonTitleColor($0) != nil }
}

/// The buttons with a view as their label under `root`.
private func labelButtons(in root: HWND) -> [HWND] {
    all(root).filter { className(of: $0) == "SwiftUICustomButton" }
}

private func label(_ text: String, in root: HWND) throws -> HWND {
    try XCTUnwrap(all(root).first { className(of: $0) == "Static" && windowText(of: $0) == text }, "no \"\(text)\"")
}

/// The text color and background brush a Static gets from its parents, as
/// when it paints.
private func colors(of label: HWND) -> (text: COLORREF, brush: LRESULT) {
    let dc = CreateCompatibleDC(nil)!
    defer { DeleteDC(dc) }
    SetTextColor(dc, 0)
    let brush = SendMessageW(GetParent(label), UINT(WM_CTLCOLORSTATIC),
                             WPARAM(UInt(bitPattern: Int(bitPattern: UnsafeRawPointer(dc)))),
                             LPARAM(Int(bitPattern: UnsafeRawPointer(label))))
    return (GetTextColor(dc), brush)
}

private func red(_ c: COLORREF) -> Int { Int(c & 0xFF) }
private func green(_ c: COLORREF) -> Int { Int((c >> 8) & 0xFF) }

private func show<V: View>(_ view: V, width: Int32 = 400, height: Int32 = 300) throws -> HWND {
    let root = try XCTUnwrap(winRenderRootView(view, in: testContext()))
    SetWindowPos(root, nil, 0, 0, width, height, UINT(SWP_NOZORDER))
    pump()
    return root
}

private struct PageKey: EnvironmentKey { static let defaultValue = "default" }
extension EnvironmentValues {
    fileprivate var pageTag: String {
        get { self[PageKey.self] }
        set { self[PageKey.self] = newValue }
    }
}

private struct PageReader: View {
    @Environment(\.pageTag) var tag
    var body: some View { Text("page:\(tag)") }
}

private func shown(_ hwnd: HWND, in root: HWND) -> Bool {
    var window: HWND? = hwnd
    while let w = window, w != root {
        if win32_GetWindowLongPtrW(w, GWL_STYLE) & LONG_PTR(WS_VISIBLE) == 0 { return false }
        window = GetParent(w)
    }
    return true
}

/// The shown page's tag, nil if no page is shown.
private func pageTag(in root: HWND) -> String? {
    all(root).first { className(of: $0) == "Static" && windowText(of: $0).hasPrefix("page:") && shown($0, in: root) }
        .map { String(windowText(of: $0).dropFirst(5)) }
}

private func press(_ title: String, in root: HWND) throws {
    let button = try XCTUnwrap(flatButtons(in: root).first { winButtonLabelText($0) == title && shown($0, in: root) },
                               "no \(title) link")
    SendMessageW(button, UINT(WM_KEYDOWN), WPARAM(VK_RETURN), 0)
    SendMessageW(button, UINT(WM_KEYUP), WPARAM(VK_RETURN), 0)
    pump(timeoutMs: 60)
}

/// A path no host owns: pushing appends to it, and nothing rebuilds.
private final class PathBox { var path = NavigationPath() }

private enum Push { case destination, value }

private struct Stack: View {
    let push: Push
    let box: PathBox?
    var body: some View {
        Group {
            if let box {
                NavigationStack(path: Binding(get: { box.path }, set: { box.path = $0 })) { content }
            } else {
                NavigationStack { content }
            }
        }
        .environment(\.pageTag, "around")
    }

    var content: some View {
        VStack {
            switch push {
            case .destination:
                NavigationLink("go") { PageReader() }.environment(\.pageTag, "link")
            case .value:
                NavigationLink("go", value: 1).environment(\.pageTag, "link")
            }
        }
        .environment(\.pageTag, "inside")
        .navigationDestination(for: Int.self) { _ in PageReader() }
        .environment(\.pageTag, "destination")
    }
}

final class Win32PageEnvironmentTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    /// With a host that rebuilds the stack, and with a path no host owns.
    /// With that path, a value page is built at the click; a destination
    /// page is still remembered and rebuilt by the host.
    func testAPageTakesTheEnvironmentAroundTheStack() throws {
        for push in [Push.destination, .value] {
            for hosted in [true, false] {
                let root = try show(Stack(push: push, box: hosted ? nil : PathBox()))
                XCTAssertNil(pageTag(in: root))
                try press("go", in: root)
                XCTAssertEqual(pageTag(in: root), "around", "\(push), \(hosted ? "hosted path" : "path no host owns")")
                DestroyWindow(root)
                pump()
            }
        }
    }

    /// Not rendered in a host's pass: the stack has no host to rebuild it.
    func testWithoutAHost() throws {
        for push in [Push.destination, .value] {
            let root = try XCTUnwrap(winRenderView(Stack(push: push, box: nil), in: testContext()))
            SetWindowPos(root, nil, 0, 0, 400, 300, UINT(SWP_NOZORDER))
            pump()
            try press("go", in: root)
            XCTAssertEqual(pageTag(in: root), "around", "\(push)")
            DestroyWindow(root)
            pump()
        }
    }

    /// A destination link and a value link in a List, with and without a
    /// host.
    func testLinksInAList() throws {
        for byValue in [false, true] {
            for hosted in [true, false] {
                let view = ListStack(byValue: byValue)
                let root: HWND
                if hosted { root = try show(view) } else {
                    root = try XCTUnwrap(winRenderView(view, in: testContext()))
                    SetWindowPos(root, nil, 0, 0, 400, 300, UINT(SWP_NOZORDER))
                    pump()
                }
                try press("go", in: root)
                XCTAssertEqual(pageTag(in: root), "around", "by \(byValue ? "value" : "destination"), \(hosted ? "hosted" : "no host")")
                DestroyWindow(root)
                pump()
            }
        }
    }

    /// .disabled on a container inside the stack, set while a page is
    /// open, doesn't disable it; around the stack, it does. A regression
    /// guard: this worked before #630, as the change of `on` rebuilds the
    /// stack and pushes the page again.
    func testDisabled() throws {
        for around in [false, true] {
            for box in [nil, PathBox()] as [PathBox?] {
                let probe = FlagProbe()
                let root = try show(Disabling(probe: probe, around: around, box: box))
                try press("go", in: root)
                probe.on?.wrappedValue = true
                pump(timeoutMs: 60)
                let tag = "\(around ? "around" : "inside"), \(box == nil ? "hosted path" : "path no host owns")"
                let control = try XCTUnwrap(flatButtons(in: root).first { winButtonLabelText($0) == "in page" && shown($0, in: root) },
                                            "\(tag): no page")
                XCTAssertEqual(IsWindowEnabled(control), !around, tag)
                DestroyWindow(root)
                pump()
            }
        }
    }

    /// A link in the stack's toolbar opens its page, by destination and by
    /// value, in the environment around the stack.
    func testALinkInTheToolbar() throws {
        for byValue in [false, true] {
            let root = try show(ToolbarStack(byValue: byValue))
            try press("tool", in: root)
            XCTAssertEqual(pageTag(in: root), "around", "by \(byValue ? "value" : "destination")")
            DestroyWindow(root)
            pump()
        }
    }
}

private final class FlagProbe { var on: Binding<Bool>? }

private struct Disabling: View {
    let probe: FlagProbe
    let around: Bool
    let box: PathBox?
    @State var on = false
    var body: some View {
        let _ = { probe.on = $on }()
        Group {
            if let box {
                NavigationStack(path: Binding(get: { box.path }, set: { box.path = $0 })) { content }
            } else {
                NavigationStack { content }
            }
        }
        .disabled(around && on)
    }
    var content: some View {
        VStack { NavigationLink("go", value: 1) }
            .disabled(!around && on)
            .navigationDestination(for: Int.self) { _ in Button("in page") {} }
    }
}

private struct ToolbarStack: View {
    let byValue: Bool
    var body: some View {
        NavigationStack {
            Text("Root")
                .toolbar {
                    ToolbarItem {
                        if byValue {
                            NavigationLink("tool", value: 1)
                        } else {
                            NavigationLink("tool") { PageReader() }
                        }
                    }
                }
                .navigationDestination(for: Int.self) { _ in PageReader() }
        }
        .environment(\.pageTag, "around")
    }
}

private struct ListStack: View {
    let byValue: Bool
    var body: some View {
        NavigationStack {
            List {
                if byValue {
                    NavigationLink("go", value: 1).environment(\.pageTag, "link")
                } else {
                    NavigationLink("go") { PageReader() }.environment(\.pageTag, "link")
                }
            }
            .environment(\.pageTag, "inside")
            .navigationDestination(for: Int.self) { _ in PageReader() }
        }
        .environment(\.pageTag, "around")
    }
}
