/// A two-way reference to a value owned by a parent view's @State.
/// Created via `$stateName` (State's projectedValue).
///
/// Binding lifetime is tied to the parent view's render cycle.
/// The get/set closures capture the parent's StateStorage, so mutations
/// flow through the same lock + scheduling path as direct @State writes.
///
/// As in SwiftUI, `$model.name` on a binding to a value with a writable
/// `name` gives a `Binding` to that property (`@dynamicMemberLookup`).
@propertyWrapper
@dynamicMemberLookup
public struct Binding<Value> {
    public let get: () -> Value
    public let set: (Value) -> Void

    public init(get: @escaping () -> Value, set: @escaping (Value) -> Void) {
        self.get = get
        self.set = set
    }

    public var wrappedValue: Value {
        get { get() }
        nonmutating set { set(newValue) }
    }

    /// Projects self so `$bindingName` returns a `Binding<Value>` (SwiftUI parity).
    public var projectedValue: Binding<Value> { self }

    /// A binding to a property of the value, as in SwiftUI: reading it reads
    /// through this binding, and writing it reads the whole value, changes
    /// the property, and writes the value back through this binding.
    /// Declared members (`wrappedValue`, `get`, …) take precedence.
    public subscript<Subject>(dynamicMember keyPath: WritableKeyPath<Value, Subject>) -> Binding<Subject> {
        Binding<Subject>(
            get: { self.wrappedValue[keyPath: keyPath] },
            set: { newValue in
                var value = self.wrappedValue
                value[keyPath: keyPath] = newValue
                self.wrappedValue = value
            }
        )
    }

    /// Creates a binding with an immutable value (SwiftUI-compatible).
    public static func constant(_ value: Value) -> Binding<Value> {
        Binding(get: { value }, set: { _ in })
    }
}
