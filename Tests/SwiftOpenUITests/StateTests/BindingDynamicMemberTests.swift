import XCTest
@testable import SwiftOpenUI

/// Tests for `Binding`'s `@dynamicMemberLookup`: `$value.property` gives a
/// binding to a property of a value type, as in SwiftUI.
final class BindingDynamicMemberTests: XCTestCase {

    struct Address {
        var city: String
    }

    struct Person {
        var name: String
        var isFavorite: Bool
        var address: Address
    }

    private func makeBinding(_ person: Person) -> (binding: Binding<Person>, current: () -> Person) {
        var storage = person
        let binding = Binding<Person>(get: { storage }, set: { storage = $0 })
        return (binding, { storage })
    }

    func testMemberBindingReads() {
        let (binding, _) = makeBinding(Person(name: "Ada", isFavorite: false, address: Address(city: "London")))

        let name: Binding<String> = binding.name
        XCTAssertEqual(name.wrappedValue, "Ada")
    }

    func testMemberBindingWritesBackAndKeepsOtherProperties() {
        let (binding, current) = makeBinding(Person(name: "Ada", isFavorite: false, address: Address(city: "London")))

        binding.isFavorite.wrappedValue = true

        XCTAssertTrue(current().isFavorite)
        XCTAssertEqual(current().name, "Ada", "Writing one property keeps the others")
        XCTAssertEqual(current().address.city, "London")
    }

    func testMemberBindingReadsLatestValue() {
        let (binding, _) = makeBinding(Person(name: "Ada", isFavorite: false, address: Address(city: "London")))
        let name = binding.name

        binding.wrappedValue.name = "Grace"

        XCTAssertEqual(name.wrappedValue, "Grace", "A member binding reads through, it doesn't copy")
    }

    func testNestedMemberBinding() {
        let (binding, current) = makeBinding(Person(name: "Ada", isFavorite: false, address: Address(city: "London")))

        let city: Binding<String> = binding.address.city
        XCTAssertEqual(city.wrappedValue, "London")

        city.wrappedValue = "Paris"
        XCTAssertEqual(current().address.city, "Paris")
    }

    func testMemberBindingFromState() {
        let state = State(wrappedValue: Person(name: "Ada", isFavorite: false, address: Address(city: "London")))

        state.projectedValue.name.wrappedValue = "Grace"

        XCTAssertEqual(state.wrappedValue.name, "Grace")
    }

    func testMemberBindingDrivesAControl() {
        let (binding, current) = makeBinding(Person(name: "Ada", isFavorite: false, address: Address(city: "London")))

        let toggle = Toggle("Favorite", isOn: binding.isFavorite)
        toggle.isOn.wrappedValue = true

        XCTAssertTrue(current().isFavorite)
    }

    func testDeclaredMembersTakePrecedence() {
        let (binding, _) = makeBinding(Person(name: "Ada", isFavorite: false, address: Address(city: "London")))

        // `wrappedValue` and `projectedValue` are Binding's own, not looked up on Person.
        let person: Person = binding.wrappedValue
        let projected: Binding<Person> = binding.projectedValue
        XCTAssertEqual(person.name, "Ada")
        XCTAssertEqual(projected.wrappedValue.name, "Ada")
    }

    struct Request {
        var get: String
        var set: Int
        var path: String
    }

    /// Unlike SwiftUI's, this `Binding` exposes `get` and `set` as public
    /// stored properties. A model property with one of those names is
    /// therefore reached through the stored member, not by lookup; the other
    /// properties are looked up as usual.
    func testPropertiesNamedGetOrSetReachTheStoredClosures() {
        var storage = Request(get: "GET", set: 1, path: "/")
        let binding = Binding<Request>(get: { storage }, set: { storage = $0 })

        let getter: () -> Request = binding.get
        let setter: (Request) -> Void = binding.set
        XCTAssertEqual(getter().get, "GET")
        setter(Request(get: "POST", set: 2, path: "/a"))
        XCTAssertEqual(storage.get, "POST")
        XCTAssertEqual(storage.set, 2)

        let path: Binding<String> = binding.path
        path.wrappedValue = "/b"
        XCTAssertEqual(storage.path, "/b")
        XCTAssertEqual(storage.get, "POST", "Writing one property keeps the others")

        // The properties stay reachable through `wrappedValue`.
        binding.wrappedValue.get = "PUT"
        XCTAssertEqual(storage.get, "PUT")
    }
}
