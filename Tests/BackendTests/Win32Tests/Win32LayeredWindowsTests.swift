import XCTest
@testable import BackendWin32
import WinSDK

// The test bundle links with subsystem version 6.2
// (`win32SubsystemLinkerSettings` in Package.swift), so layered child
// windows are available here, as they are in the examples.
final class Win32LayeredWindowsTests: XCTestCase {
    func testLayeredChildWindowsAreAvailable() {
        XCTAssertTrue(win32LayeredChildrenSupported,
                      "link with -Xlinker /SUBSYSTEM:CONSOLE,6.02 (Package.swift win32SubsystemLinkerSettings)")
    }

    func testTheExecutableSaysWindows8() throws {
        let module = try XCTUnwrap(GetModuleHandleW(nil))
        let base = UnsafeRawPointer(module)
        let peOffset = Int(base.load(fromByteOffset: 0x3C, as: UInt32.self))
        let optional = peOffset + 24
        let major = base.load(fromByteOffset: optional + 48, as: UInt16.self)
        let minor = base.load(fromByteOffset: optional + 50, as: UInt16.self)
        XCTAssertGreaterThanOrEqual(Int(major) * 100 + Int(minor), 602, "subsystem version \(major).\(minor)")
    }
}
