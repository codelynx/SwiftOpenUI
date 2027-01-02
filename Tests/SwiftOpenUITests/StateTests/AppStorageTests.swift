import XCTest
import Foundation
@testable import SwiftOpenUI

/// `@AppStorage`: values read through to `UserDefaults`, and a write
/// rebuilds every view showing the same key.
final class AppStorageTests: XCTestCase {
    private var suiteName = ""
    private var store: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "AppStorageTests-\(UUID().uuidString)"
        store = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        store.removePersistentDomain(forName: suiteName)
        #if os(Linux)
        try? FileManager.default.removeItem(at: file)
        #endif
        store = nil
        super.tearDown()
    }

    #if os(Linux)
    /// Where Foundation keeps the store.
    private var file: URL {
        let config = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config")
        return config.appendingPathComponent(suiteName + ".plist")
    }

    /// Foundation writes it only when it is told to, so the values would be
    /// gone after a relaunch.
    func testWritesReachTheDisk() throws {
        func saved() throws -> [String: Any] {
            let data = try Data(contentsOf: file)
            return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        }
        let count = AppStorage(wrappedValue: 3, "count", store: store)
        let name = AppStorage<String?>("name", store: store)

        count.wrappedValue = 8
        name.wrappedValue = "Anna"
        XCTAssertEqual(try saved()["count"] as? Int, 8)
        XCTAssertEqual(try saved()["name"] as? String, "Anna")
        name.wrappedValue = nil
        XCTAssertNil(try saved()["name"])
    }
    #endif

    // MARK: - Reading and writing

    func testMissingKeyReadsTheDefault() {
        let count = AppStorage(wrappedValue: 3, "count", store: store)

        XCTAssertEqual(count.wrappedValue, 3)
        XCTAssertNil(store.object(forKey: "count"))
    }

    func testWriteGoesToTheStore() {
        let count = AppStorage(wrappedValue: 3, "count", store: store)

        count.wrappedValue = 8

        XCTAssertEqual(store.integer(forKey: "count"), 8)
        XCTAssertEqual(count.wrappedValue, 8)
    }

    func testANewWrapperReadsTheStoredValue() {
        AppStorage(wrappedValue: "", "name", store: store).wrappedValue = "Lesson 1"

        let again = AppStorage(wrappedValue: "", "name", store: store)

        XCTAssertEqual(again.wrappedValue, "Lesson 1")
    }

    func testValueWrittenElsewhereIsRead() {
        let flag = AppStorage(wrappedValue: false, "flag", store: store)

        store.set(true, forKey: "flag")

        XCTAssertTrue(flag.wrappedValue)
    }

    func testBindingWritesTheStore() {
        let ratio = AppStorage(wrappedValue: 0.5, "ratio", store: store)

        ratio.projectedValue.wrappedValue = 0.25

        XCTAssertEqual(store.double(forKey: "ratio"), 0.25)
    }

    func testDataDateAndURL() {
        let data = AppStorage(wrappedValue: Data(), "data", store: store)
        let date = AppStorage(wrappedValue: Date(timeIntervalSince1970: 0), "date", store: store)
        let url = AppStorage(wrappedValue: URL(string: "https://a.example")!, "url", store: store)

        data.wrappedValue = Data([1, 2, 3])
        date.wrappedValue = Date(timeIntervalSince1970: 1000)
        url.wrappedValue = URL(string: "https://b.example/x")!

        XCTAssertEqual(AppStorage(wrappedValue: Data(), "data", store: store).wrappedValue, Data([1, 2, 3]))
        XCTAssertEqual(AppStorage(wrappedValue: Date(), "date", store: store).wrappedValue,
                       Date(timeIntervalSince1970: 1000))
        XCTAssertEqual(AppStorage(wrappedValue: URL(string: "https://c.example")!, "url", store: store).wrappedValue,
                       URL(string: "https://b.example/x")!)
    }

    func testRawRepresentableValuesStoreTheirRawValue() {
        let order = AppStorage(wrappedValue: SortOrder.name, "order", store: store)
        let level = AppStorage(wrappedValue: Level.low, "level", store: store)

        order.wrappedValue = .date
        level.wrappedValue = .high

        XCTAssertEqual(store.string(forKey: "order"), "date")
        XCTAssertEqual(store.integer(forKey: "level"), 2)
        XCTAssertEqual(AppStorage(wrappedValue: SortOrder.name, "order", store: store).wrappedValue, .date)
        XCTAssertEqual(AppStorage(wrappedValue: Level.low, "level", store: store).wrappedValue, .high)
    }

    func testUnknownRawValueReadsTheDefault() {
        store.set("size", forKey: "order")

        XCTAssertEqual(AppStorage(wrappedValue: SortOrder.name, "order", store: store).wrappedValue, .name)
    }

    func testStoredValueOfTheWrongTypeReadsTheDefault() {
        store.set("many", forKey: "count")

        XCTAssertEqual(AppStorage(wrappedValue: 3, "count", store: store).wrappedValue, 3)
    }

    // MARK: - Optionals

    func testOptionalIsNilUntilSetAndNilRemovesTheKey() {
        let name = AppStorage<String?>("name", store: store)
        XCTAssertNil(name.wrappedValue)

        name.wrappedValue = "Anna"
        XCTAssertEqual(store.string(forKey: "name"), "Anna")
        XCTAssertEqual(name.wrappedValue, "Anna")

        name.wrappedValue = nil
        XCTAssertNil(store.object(forKey: "name"))
        XCTAssertNil(name.wrappedValue)
    }

    func testOptionalRawRepresentable() {
        let order = AppStorage<SortOrder?>("order", store: store)

        order.wrappedValue = .date

        XCTAssertEqual(store.string(forKey: "order"), "date")
        XCTAssertEqual(AppStorage<SortOrder?>("order", store: store).wrappedValue, .date)
    }

    // MARK: - Rebuilds

    func testWriteRebuildsEveryHostShowingTheKey() {
        let a = AppStorage(wrappedValue: 0, "count", store: store)
        let b = AppStorage(wrappedValue: 0, "count", store: store)
        let other = AppStorage(wrappedValue: 0, "other", store: store)
        let hostA = CountingHost(), hostB = CountingHost(), hostOther = CountingHost()
        a.anyStorage.host = hostA
        b.anyStorage.host = hostB
        other.anyStorage.host = hostOther

        a.wrappedValue = 1

        XCTAssertEqual(hostA.rebuilds, 1)
        XCTAssertEqual(hostB.rebuilds, 1, "a view showing the same key wasn't rebuilt")
        XCTAssertEqual(hostOther.rebuilds, 0)
        XCTAssertEqual(b.wrappedValue, 1)
    }

    /// Each view may open the store itself, so there is an object for each.
    func testWriteReachesAnotherObjectOfTheSameStore() throws {
        let a = AppStorage(wrappedValue: 0, "count", store: store)
        let b = AppStorage(wrappedValue: 0, "count", store: try XCTUnwrap(UserDefaults(suiteName: suiteName)))
        XCTAssertFalse(a.storage.store === b.storage.store)
        let hostB = CountingHost()
        a.anyStorage.host = CountingHost()
        b.anyStorage.host = hostB
        let before = b.storage.generation

        a.wrappedValue = 1

        XCTAssertEqual(hostB.rebuilds, 1)
        XCTAssertEqual(b.storage.generation, before + 1)
        XCTAssertEqual(b.wrappedValue, 1)
    }

    func testSameKeyInAnotherStoreKeepsItsValue() throws {
        let otherSuite = "AppStorageTests-other-\(UUID().uuidString)"
        let otherStore = try XCTUnwrap(UserDefaults(suiteName: otherSuite))
        defer { otherStore.removePersistentDomain(forName: otherSuite) }
        let a = AppStorage(wrappedValue: 0, "count", store: store)
        let b = AppStorage(wrappedValue: 5, "count", store: otherStore)

        a.wrappedValue = 1

        XCTAssertEqual(b.wrappedValue, 5)
        XCTAssertNil(otherStore.object(forKey: "count"))
    }

    func testABackendIsToldOfEachWrite() {
        var writes: [(key: String, value: Any?, store: UserDefaults)] = []
        appStorageDidWrite = { writes.append(($0, $1, $2)) }
        defer { appStorageDidWrite = nil }

        AppStorage(wrappedValue: SortOrder.name, "order", store: store).wrappedValue = .date
        AppStorage<Int?>("count", store: store).wrappedValue = nil

        XCTAssertEqual(writes.map(\.key), ["order", "count"])
        XCTAssertEqual(writes[0].value as? String, SortOrder.date.rawValue)
        XCTAssertNil(writes[1].value)
        XCTAssertTrue(writes.allSatisfy { $0.store === store })
    }

    func testGenerationIsTheKeysWriteCount() throws {
        let a = AppStorage(wrappedValue: 0, "count", store: store)
        let b = AppStorage(wrappedValue: 0, "count", store: store)
        let before = b.storage.generation

        a.wrappedValue = 1

        XCTAssertEqual(b.storage.generation, before + 1)
    }

    func testAViewFindsItsAppStorage() {
        struct Settings: View {
            @AppStorage("sortOrder") var sortOrder = "name"
            var body: some View { Text(sortOrder) }
        }

        XCTAssertEqual(stateStorages(of: Settings()).count, 1)
        XCTAssertTrue(hasReactiveProperties(Settings()))
    }
}

// MARK: - Fixtures

private enum SortOrder: String {
    case name, date
}

private enum Level: Int {
    case low = 1, high = 2
}

private final class CountingHost: AnyViewHost {
    var rebuilds = 0
    func scheduleRebuild() { rebuilds += 1 }
    func suppressNextFocusRestore() {}
}
