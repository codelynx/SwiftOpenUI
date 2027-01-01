import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

private var testWindow: HWND!
private var testHInstance: HINSTANCE!
private let testClassName: [WCHAR] = Array("SwiftUITextWrapTest".utf16) + [0]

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
        SetWindowSubclass(testWindow, textWrapTestProc, 102, 0)
    }
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD and deferred-action handling.
private let textWrapTestProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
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

private func label(_ text: String, in root: HWND) throws -> HWND {
    try XCTUnwrap(([root] + descendants(of: root)).first { windowText(of: $0) == text }, "no \"\(text)\"")
}

private func rect(_ hwnd: HWND) -> RECT {
    var r = RECT()
    GetWindowRect(hwnd, &r)
    return r
}

private func height(_ hwnd: HWND) -> Int32 { rect(hwnd).bottom - rect(hwnd).top }
private func width(_ hwnd: HWND) -> Int32 { rect(hwnd).right - rect(hwnd).left }

private func style(_ hwnd: HWND) -> LONG_PTR { win32_GetWindowLongPtrW(hwnd, GWL_STYLE) }

private let long = "The quick brown fox jumps over the lazy dog again and again"

// Text wraps on Win32 when it gets less width than its line (#342).
final class Win32TextWrappingTests: XCTestCase {
    override func tearDown() {
        if let parent = testWindow {
            while let child = GetWindow(parent, UINT(GW_CHILD)) { DestroyWindow(child) }
        }
        pump()
        super.tearDown()
    }

    private func render(_ view: some View, width: Int32, height: Int32 = 400) throws -> HWND {
        let root = try XCTUnwrap(winRenderView(view, in: testContext()))
        SetWindowPos(root, nil, 0, 0, width, height, UINT(SWP_NOZORDER))
        pump()
        return root
    }

    func testLongTextWrapsAndPushesTheNextViewDown() throws {
        let root = try render(VStack(alignment: .leading, spacing: 0) {
            Text(long)
            Text("below")
        }, width: 200)
        let text = try label(long, in: root), below = try label("below", in: root)
        XCTAssertLessThanOrEqual(width(text), 200)
        XCTAssertGreaterThan(height(text), height(below) + 10, "two or more lines at 200 px")
        XCTAssertEqual(style(text) & 0xF, LONG_PTR(SS_LEFT), "a wrapped label word-wraps")
        XCTAssertEqual(style(text) & LONG_PTR(SS_CENTERIMAGE), 0, "SS_CENTERIMAGE would draw one line")
        XCTAssertGreaterThanOrEqual(rect(below).top, rect(text).bottom, "the next view moved down")
    }

    // MARK: Button titles: as in SwiftUI, a bordered button keeps one line,
    // cut short with "…"; a plain one wraps.

    private func buttons(in root: HWND) -> [HWND] {
        descendants(of: root).filter { className(of: $0) == "SwiftUID2DSurface" }
    }

    func testBorderedButtonTitlesStayOnOneLine() throws {
        for style in [ButtonStyleType.bordered, .automatic, .borderedProminent] {
            let root = try render(VStack(spacing: 0) {
                Button(long) {}.buttonStyle(style)
                Button("OK") {}.buttonStyle(style)
            }, width: 200)
            let found = buttons(in: root)
            XCTAssertEqual(found.count, 2, "\(style)")
            guard found.count == 2 else { continue }
            XCTAssertLessThanOrEqual(width(found[0]), 200, "\(style): wider than offered")
            XCTAssertEqual(height(found[0]), height(found[1]), "\(style): its title took more than one line")
            DestroyWindow(root)
        }
    }

    /// A small bordered button shows its whole title when it fits with a
    /// little room, as in SwiftUI on macOS: "+" down to 20pt, "OK" at 40pt.
    /// Narrower, "OK" is "…" alone (at 28pt and 24pt); the box a title is
    /// drawn in is never narrower than "…", so "+" still shows.
    func testSmallBorderedButtonsShowTheirTitle() throws {
        let widths: [Double] = [40, 28, 24, 20]
        for style in [ButtonStyleType.bordered, .automatic, .borderedProminent] {
            for title in ["+", "OK"] {
                let root = try render(HStack(spacing: 4) {
                    ForEach(widths, id: \.self) { w in Button(title) {}.buttonStyle(style).frame(width: w) }
                }, width: 400, height: 60)
                let found = buttons(in: root).sorted { rect($0).left < rect($1).left }
                XCTAssertEqual(found.count, widths.count, "\(style) \(title)")
                for (button, w) in zip(found, widths) {
                    let box = try XCTUnwrap(win32FlatButtonTitleBox(button))
                    let label = "\(style) \"\(title)\" at \(Int(w)): draws \"\(box.text)\" in \(box.width) for a title \(box.titleWidth) wide"
                    XCTAssertLessThanOrEqual(Int32(box.x + box.width), width(button), label)
                    if title == "+" || w >= 40 {
                        XCTAssertEqual(box.text, title, label)
                        XCTAssertGreaterThanOrEqual(box.width, box.titleWidth, label + " cuts it")
                    } else {
                        XCTAssertEqual(box.text, "…", label)
                    }
                }
                DestroyWindow(root)
            }
        }
    }

    func testPlainButtonTitleWraps() throws {
        let root = try render(VStack(spacing: 0) {
            Button(long) {}.buttonStyle(.plain)
            Button("OK") {}.buttonStyle(.plain)
            Text("below")
        }, width: 200)
        let found = buttons(in: root), below = try label("below", in: root)
        XCTAssertEqual(found.count, 2)
        guard found.count == 2 else { return }
        XCTAssertLessThanOrEqual(width(found[0]), 200)
        XCTAssertGreaterThan(height(found[0]), height(found[1]) + 10, "two or more lines at 200 px")
        XCTAssertGreaterThanOrEqual(rect(found[1]).top, rect(found[0]).bottom, "the next view moved down")
        XCTAssertGreaterThanOrEqual(rect(below).top, rect(found[1]).bottom)
    }

    func testButtonsShareAnHStackWithText() throws {
        for style in [ButtonStyleType.plain, .bordered] {
            let root = try render(HStack(spacing: 10) {
                Button(long) {}.buttonStyle(style)
                Text(long)
            }, width: 300)
            let button = try XCTUnwrap(buttons(in: root).first), text = try label(long, in: root)
            XCTAssertLessThanOrEqual(rect(text).right - rect(root).left, 300, "\(style): the text runs past the stack")
            XCTAssertGreaterThan(width(button), 40, "\(style): the button got no room")
            XCTAssertLessThan(width(button), 250, "\(style): the button kept its whole title's width")
            XCTAssertGreaterThan(width(text), 40, "\(style): the text got no room")
            DestroyWindow(root)
        }
    }

    func testShortTextDoesntChange() throws {
        let root = try render(VStack { Text("Short") }, width: 200)
        let text = try label("Short", in: root)
        XCTAssertEqual(style(text) & 0xF, LONG_PTR(SS_LEFTNOWORDWRAP))
        XCTAssertNotEqual(style(text) & LONG_PTR(SS_CENTERIMAGE), 0)
    }

    func testFrameWidthWrapsTheTextInside() throws {
        let root = try render(VStack(spacing: 0) {
            Text(long).frame(width: 120)
            Text("below")
        }, width: 500)
        let text = try label(long, in: root), below = try label("below", in: root)
        XCTAssertLessThanOrEqual(width(text), 120)
        XCTAssertGreaterThan(height(text), 2 * height(below), "three or more lines at 120 px")
        XCTAssertGreaterThanOrEqual(rect(below).top, rect(text).bottom)
    }

    func testWideningUnwraps() throws {
        let root = try render(VStack { Text(long) }, width: 150)
        let text = try label(long, in: root)
        let wrapped = height(text)
        SetWindowPos(root, nil, 0, 0, 1000, 400, UINT(SWP_NOZORDER))
        pump()
        XCTAssertLessThan(height(text), wrapped)
        XCTAssertEqual(style(text) & 0xF, LONG_PTR(SS_LEFTNOWORDWRAP), "back to one line")
        XCTAssertNotEqual(style(text) & LONG_PTR(SS_CENTERIMAGE), 0)
    }

    func testPaddingAndNestedStacksPassTheWidthDown() throws {
        let root = try render(VStack(spacing: 0) {
            VStack { Text(long) }.padding(20)
            Text("below")
        }, width: 200)
        let text = try label(long, in: root), below = try label("below", in: root)
        XCTAssertLessThanOrEqual(width(text), 160)
        XCTAssertGreaterThan(height(text), height(below) + 10)
        XCTAssertGreaterThanOrEqual(rect(below).top, rect(text).bottom)
    }

    func testFixedSizeDoesntWrap() throws {
        let root = try render(VStack { Text(long).fixedSize() }, width: 150)
        let text = try label(long, in: root)
        XCTAssertEqual(style(text) & 0xF, LONG_PTR(SS_LEFTNOWORDWRAP))
    }

    func testLineLimitOneStaysOneLine() throws {
        let root = try render(VStack(spacing: 0) { Text(long).lineLimit(1); Text("below") }, width: 150)
        let text = try label(long, in: root), below = try label("below", in: root)
        XCTAssertEqual(height(text), height(below))
        XCTAssertEqual(style(text) & 0xF, LONG_PTR(SS_LEFTNOWORDWRAP))
    }

    func testScrollViewContentGrowsByTheWrappedLines() throws {
        let root = try render(ScrollView {
            VStack(spacing: 0) {
                Text(long)
                Text("below")
            }
        }, width: 150, height: 100)
        let scroll = try XCTUnwrap(([root] + descendants(of: root)).first { winScrollViewState(of: $0) != nil })
        let state = try XCTUnwrap(winScrollViewState(of: scroll))
        let natural = try XCTUnwrap(state.naturalContentHeight)
        XCTAssertGreaterThan(state.contentHeight, natural, "wrapped lines make the content taller")
        let text = try label(long, in: root), below = try label("below", in: root)
        XCTAssertGreaterThanOrEqual(rect(below).top, rect(text).bottom)
    }

    // MARK: - HStack compression (phase 2)

    func testHStackSqueezesTheTextThatCanWrap() throws {
        let root = try render(VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Name:")
                Text(long)
            }
            Text("below")
        }, width: 250)
        let name = try label("Name:", in: root), text = try label(long, in: root)
        let below = try label("below", in: root)
        XCTAssertLessThanOrEqual(rect(text).right - rect(root).left, 250, "fits in the window")
        XCTAssertGreaterThan(height(text), height(below) + 10, "wraps")
        XCTAssertEqual(height(name), height(below), "the short label isn't squeezed")
        XCTAssertGreaterThanOrEqual(rect(below).top, rect(text).bottom, "the row grew")
    }

    func testLayoutPriorityKeepsItsWidth() throws {
        let first = "Keep this one on a single line", second = "This one gives up its width first"
        let root = try render(VStack {
            HStack(spacing: 0) {
                Text(first).layoutPriority(1)
                Text(second)
            }
        }, width: 320)
        let a = try label(first, in: root), b = try label(second, in: root)
        let one = try label(first, in: root)
        XCTAssertEqual(style(one) & 0xF, LONG_PTR(SS_LEFTNOWORDWRAP), "the higher priority keeps one line")
        XCTAssertLessThan(height(a), height(b), "the lower priority wraps")
    }

    func testNeverNarrowerThanTheLongestWord() throws {
        let word = "Extraordinarily"
        let root = try render(VStack { HStack { Text("\(word) long words") } }, width: 20)
        let text = try label("\(word) long words", in: root)
        let single = try XCTUnwrap(winRenderView(Text(word), in: testContext()))
        XCTAssertGreaterThanOrEqual(width(text) + 2, width(single) - 8, "at least its longest word")
    }

    func testFixedSizeIsNotSqueezed() throws {
        let root = try render(VStack {
            HStack(spacing: 0) {
                Text("Fixed text here").fixedSize()
                Text(long)
            }
        }, width: 250)
        let fixed = try label("Fixed text here", in: root)
        let alone = try XCTUnwrap(winRenderView(Text("Fixed text here"), in: testContext()))
        XCTAssertEqual(width(fixed), width(alone))
    }

    // MARK: - Line spacing (phase 3)

    private func wrappedHeight(_ view: some View, width: Int32 = 150) throws -> Int32 {
        let root = try render(VStack { view }, width: width)
        let text = try label(long, in: root)
        // Paint it: a spaced label draws its own lines.
        InvalidateRect(text, nil, true)
        UpdateWindow(text)
        return height(text)
    }

    func testLineSpacingAddsSpaceBetweenWrappedLines() throws {
        let plain = try wrappedHeight(Text(long))
        let spaced = try wrappedHeight(Text(long).lineSpacing(10))
        let step = px(10, for: testWindow)
        XCTAssertGreaterThan(spaced, plain)
        XCTAssertEqual((spaced - plain) % step, 0, "\(spaced) - \(plain): a whole number of gaps")
        XCTAssertGreaterThanOrEqual((spaced - plain) / step, 2, "three or more lines at 150 px")
    }

    func testLineSpacingLeavesOneLineAlone() throws {
        let root = try render(VStack(spacing: 0) {
            Text("Short").lineSpacing(10)
            Text("below")
        }, width: 400)
        XCTAssertEqual(height(try label("Short", in: root)), height(try label("below", in: root)))
    }

    func testLineSpacingReachesNestedText() throws {
        let plain = try wrappedHeight(VStack { HStack { Text(long) } })
        let spaced = try wrappedHeight(VStack { HStack { Text(long) } }.lineSpacing(10))
        XCTAssertGreaterThan(spaced, plain)
    }

    // MARK: - Lazy rows (phase 4)

    private func lazyList(width: Int32) throws -> HWND {
        try render(ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(0..<40, id: \.self) { i in Text("\(i) \(long)") }
            }
        }, width: width, height: 300)
    }

    func testLazyRowsWrapAndStack() throws {
        let root = try lazyList(width: 150)
        let first = try label("0 \(long)", in: root), second = try label("1 \(long)", in: root)
        let one = try XCTUnwrap(winRenderView(Text("0"), in: testContext()))
        XCTAssertGreaterThan(height(first), height(one) + 10, "the row wraps")
        XCTAssertGreaterThanOrEqual(rect(second).top, rect(first).bottom, "the next row is below it")
    }

    func testLazyRowsUnwrapWhenWidened() throws {
        let root = try lazyList(width: 150)
        let first = try label("0 \(long)", in: root)
        let wrapped = height(first)
        SetWindowPos(root, nil, 0, 0, 1200, 300, UINT(SWP_NOZORDER))
        pump()
        let row = try label("0 \(long)", in: root)
        XCTAssertLessThan(height(row), wrapped)
        let second = try label("1 \(long)", in: root)
        XCTAssertLessThanOrEqual(rect(second).top - rect(row).bottom, 2, "the rows closed up")
    }

    func testLazyGridCellsWrapToTheirColumn() throws {
        let root = try render(ScrollView {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 0) {
                ForEach(0..<6, id: \.self) { i in Text("\(i) \(long)") }
            }
        }, width: 300, height: 300)
        let first = try label("0 \(long)", in: root), third = try label("2 \(long)", in: root)
        XCTAssertLessThanOrEqual(width(first), 160)
        let one = try XCTUnwrap(winRenderView(Text("0"), in: testContext()))
        XCTAssertGreaterThan(height(first), height(one) + 10, "the cell wraps")
        XCTAssertGreaterThanOrEqual(rect(third).top, rect(first).bottom, "the next line is below it")
    }
}
