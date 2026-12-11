import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge

/// Each text style draws at SwiftUI's weight: only `.headline` is bold.
/// `.subheadline`, `.title2` and `.caption2` were bold on Win32, so every
/// gray section header in the parity examples was bold only on Windows
/// (R1 in the layout comparison).
final class Win32FontWeightTests: XCTestCase {
    private var window: HWND!

    override func setUp() {
        super.setUp()
        window = CreateWindowExW(0, Array("STATIC".utf16) + [0], nil, DWORD(WS_OVERLAPPEDWINDOW),
                                 0, 0, 800, 600, nil, nil, GetModuleHandleW(nil)!, nil)
    }

    override func tearDown() {
        DestroyWindow(window)
        super.tearDown()
    }

    /// The weight of the font the Text's Static draws with.
    private func weight(of font: Font) throws -> Int32 {
        let root = try XCTUnwrap(winRenderView(Text("Weight").font(font),
                                               in: RenderContext(parent: window, hInstance: GetModuleHandleW(nil)!)))
        defer { DestroyWindow(root) }
        let label = try XCTUnwrap(([root] + descendants(of: root)).first { hostedNodeKind(of: $0) == .text })
        let hfont = try XCTUnwrap(HGDIOBJ(bitPattern: UInt(bitPattern: Int(SendMessageW(label, UINT(WM_GETFONT), 0, 0)))))
        var logFont = LOGFONTW()
        XCTAssertGreaterThan(GetObjectW(hfont, Int32(MemoryLayout<LOGFONTW>.size), &logFont), 0)
        return logFont.lfWeight
    }

    func testOnlyHeadlineIsBold() throws {
        XCTAssertEqual(try weight(of: .headline), Int32(FW_BOLD), "headline")
        for (name, font) in [("subheadline", Font.subheadline), ("title2", .title2), ("caption2", .caption2),
                             ("largeTitle", .largeTitle), ("title", .title), ("title3", .title3),
                             ("callout", .callout), ("footnote", .footnote), ("caption", .caption)] {
            XCTAssertEqual(try weight(of: font), Int32(FW_REGULAR), name)
        }
    }
}

private func descendants(of parent: HWND) -> [HWND] {
    var result: [HWND] = []
    var child = GetWindow(parent, UINT(GW_CHILD))
    while let c = child {
        result.append(c)
        result += descendants(of: c)
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
    return result
}
