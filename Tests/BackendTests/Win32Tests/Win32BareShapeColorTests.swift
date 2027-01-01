import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

// A shape with no fill has the color .foregroundColor sets, as in SwiftUI
// (#610): the nearest one wins; with none it is black. .fill and .stroke
// keep their own color.

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUIBareShapeColorTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, bareShapeColorTestProc, 98, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

private let bareShapeColorTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

/// The fill of each bare shape under `root`, in order, as [r, g, b, alpha].
private func fills(in root: HWND) -> [[Float]] {
    ([root] + descendants(of: root)).compactMap(win32BareShapeFill).map { [$0.0, $0.1, $0.2, $0.3] }
}

private func show<V: View>(_ view: V) throws -> HWND {
    let root = try XCTUnwrap(winRenderRootView(view, in: testContext()))
    SetWindowPos(root, nil, 0, 0, 400, 300, UINT(SWP_NOZORDER))
    pump()
    return root
}

private let black: [Float] = [0, 0, 0, 1]
private let red: [Float] = [1, 0, 0, 1]
private let blue: [Float] = [0, 0, 1, 1]

final class Win32BareShapeColorTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    /// On the shape or on a container around it; the nearest color wins.
    func testAShapeHasTheForegroundColor() throws {
        let root = try show(VStack {
            Circle().frame(width: 10, height: 10).foregroundColor(.red)
            VStack { Circle().frame(width: 10, height: 10) }.foregroundColor(.red)
            VStack { Circle().frame(width: 10, height: 10).foregroundColor(.blue) }.foregroundColor(.red)
            Circle().frame(width: 10, height: 10)
        })
        XCTAssertEqual(fills(in: root), [red, red, blue, black])
    }

    func testEveryBareShape() throws {
        let root = try show(VStack {
            Circle().frame(width: 10, height: 10)
            Rectangle().frame(width: 10, height: 10)
            RoundedRectangle(cornerRadius: 3).frame(width: 10, height: 10)
            Capsule().frame(width: 20, height: 10)
            Ellipse().frame(width: 20, height: 10)
        }.foregroundColor(.red))
        XCTAssertEqual(fills(in: root), Array(repeating: red, count: 5))
    }

    /// The color's opacity is kept.
    func testTheOpacityIsKept() throws {
        let root = try show(Circle().frame(width: 10, height: 10).foregroundColor(Color.red.opacity(0.5)))
        XCTAssertEqual(fills(in: root), [[1, 0, 0, 0.5]])
    }

    /// .fill and .stroke draw their own color, not the foreground color.
    func testFillAndStrokeKeepTheirColor() throws {
        let root = try show(VStack {
            Circle().fill(Color.green).frame(width: 10, height: 10)
            Circle().stroke(Color.green).frame(width: 10, height: 10)
        }.foregroundColor(.red))
        XCTAssertEqual(fills(in: root), [], "a filled or stroked shape is drawn as a bare one")
    }

    /// In a borderless button, a color set outside it colors the shapes in
    /// its label at full strength; with none they stay dimmed.
    func testInABorderlessButton() throws {
        let root = try show(VStack {
            Button {} label: { Circle().frame(width: 10, height: 10) }.buttonStyle(.borderless).foregroundColor(.red)
            Button {} label: { Circle().frame(width: 10, height: 10) }.buttonStyle(.borderless)
                .foregroundColor(.red).disabled(true)
            Button {} label: { Circle().frame(width: 10, height: 10) }.buttonStyle(.borderless)
            Button {} label: { Circle().frame(width: 10, height: 10).foregroundColor(.blue) }.buttonStyle(.borderless)
        })
        XCTAssertEqual(fills(in: root), [red, red, [0, 0, 0, 0.5], blue])
    }

    /// A shape lifted out of its place (.offset, .shadow) takes the color
    /// around its place, also in a borderless label.
    func testALiftedShape() throws {
        let root = try show(VStack {
            VStack { Circle().frame(width: 10, height: 10).offset(x: 4) }.foregroundColor(.red)
            Circle().frame(width: 10, height: 10).shadow(radius: 2).foregroundColor(.red)
            Button {} label: { Circle().frame(width: 10, height: 10).offset(y: 2) }.buttonStyle(.borderless)
        })
        // Lifted windows are children of the root: compare in any order.
        XCTAssertEqual(fills(in: root).map(\.description).sorted(),
                       [red, red, [0, 0, 0, 0.5]].map(\.description).sorted())
    }

    /// A disabled borderless button in a borderless label is drawn as a
    /// disabled one.
    func testANestedDisabledButton() throws {
        let root = try show(Button {} label: {
            HStack { Button {} label: { Circle().frame(width: 10, height: 10) }.buttonStyle(.borderless).disabled(true) }
        }.buttonStyle(.borderless))
        XCTAssertEqual(fills(in: root), [[0, 0, 0, 0.25]])
    }

    func testAColorChangedInARebuild() throws {
        let probe = ColorProbe()
        let root = try show(ColorFlip(probe: probe))
        XCTAssertEqual(fills(in: root), [red, red])
        probe.blue?.wrappedValue = true
        pump()
        XCTAssertEqual(fills(in: root), [blue, blue])
    }
}

private final class ColorProbe {
    var blue: Binding<Bool>?
}

private struct ColorFlip: View {
    let probe: ColorProbe
    @State var blue = false
    var body: some View {
        let _ = { probe.blue = $blue }()
        VStack {
            Circle().frame(width: 10, height: 10).foregroundColor(blue ? .blue : .red)
            VStack { Rectangle().frame(width: 10, height: 10) }.foregroundColor(blue ? .blue : .red)
        }
    }
}
