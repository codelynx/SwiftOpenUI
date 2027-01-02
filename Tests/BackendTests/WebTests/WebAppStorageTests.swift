import XCTest
@testable import BackendWeb

/// How `@AppStorage` values are written to the browser's `localStorage`.
final class WebAppStorageTests: XCTestCase {
    private func roundTrip<Value>(_ value: Value) throws -> Value? {
        webAppStorageValue(try XCTUnwrap(webAppStorageText(value))) as? Value
    }

    func testEveryStoredTypeComesBackAsItWas() throws {
        XCTAssertEqual(try roundTrip(true), true)
        XCTAssertEqual(try roundTrip(false), false)
        XCTAssertEqual(try roundTrip(Int.min), Int.min)
        XCTAssertEqual(try roundTrip(0.1 + 0.2), 0.1 + 0.2)
        XCTAssertEqual(try roundTrip(Double.infinity), .infinity)
        XCTAssertEqual(try roundTrip("a:b\n\"é\" 日本"), "a:b\n\"é\" 日本")
        XCTAssertEqual(try roundTrip(""), "")
        XCTAssertEqual(try roundTrip(Data([0, 255])), Data([0, 255]))
        let now = Date()
        XCTAssertEqual(try roundTrip(now), now)
    }

    /// 1, 1.0 and true are different values.
    func testTheTypeIsKept() {
        XCTAssertEqual(webAppStorageText(1), "int:1")
        XCTAssertEqual(webAppStorageText(1.0), "double:1.0")
        XCTAssertEqual(webAppStorageText(true), "bool:true")
        XCTAssertEqual(webAppStorageText("true"), "string:true")
    }

    func testOtherTextIsNotAValue() {
        for text in ["", "42", "int:x", "bool:1", "other:1", "data:%"] {
            XCTAssertNil(webAppStorageValue(text), text)
        }
    }

    func testAnAppsKeysHaveItsName() {
        XCTAssertEqual(webAppStorageKey("count", appName: "Shop.ShopApp"), "SwiftOpenUI/Shop.ShopApp/count")
    }
}
