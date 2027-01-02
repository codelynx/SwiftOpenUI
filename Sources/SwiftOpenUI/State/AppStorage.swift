import Foundation

/// A property wrapper that reads and writes a value in `UserDefaults`, as in
/// SwiftUI:
///
///     @AppStorage("sortOrder") var sortOrder = SortOrder.name
///
/// The value isn't kept by the view: every read goes to the store, so it
/// survives rebuilds and relaunches. Writing it rebuilds every view that
/// declares the same key.
///
/// Supported values, as in SwiftUI: `Bool`, `Int`, `Double`, `String`,
/// `URL`, `Data`, `Date`, `RawRepresentable` types whose raw value is `Int`
/// or `String`, and optionals of these. Setting an optional to `nil` removes
/// the key. A stored value of the wrong type reads as the default.
@propertyWrapper
public struct AppStorage<Value>: AnyStateStorageProvider {
    public let storage: AppStorageStorage<Value>

    private init(key: String, store: UserDefaults?, defaultValue: Value,
                 read: @escaping (Any) -> Value?, write: @escaping (Value) -> Any?) {
        storage = AppStorageStorage(key: key, store: store ?? .standard, defaultValue: defaultValue,
                                    read: read, write: write)
    }

    public var wrappedValue: Value {
        get { storage.value }
        nonmutating set { storage.setValue(newValue) }
    }

    public var projectedValue: Binding<Value> {
        Binding(get: { self.storage.value }, set: { self.storage.setValue($0) })
    }

    public var anyStorage: AnyStateStorage { storage }
}

// MARK: - Values

extension AppStorage {
    /// Values `UserDefaults` stores as they are.
    private init(plain defaultValue: Value, _ key: String, store: UserDefaults?) {
        self.init(key: key, store: store, defaultValue: defaultValue,
                  read: { $0 as? Value }, write: { $0 })
    }

    public init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil) where Value == Bool {
        self.init(plain: wrappedValue, key, store: store)
    }

    public init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil) where Value == Int {
        self.init(key: key, store: store, defaultValue: wrappedValue,
                  read: { ($0 as? NSNumber)?.intValue ?? ($0 as? Int) }, write: { $0 })
    }

    public init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil) where Value == Double {
        self.init(key: key, store: store, defaultValue: wrappedValue,
                  read: { ($0 as? NSNumber)?.doubleValue ?? ($0 as? Double) }, write: { $0 })
    }

    public init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil) where Value == String {
        self.init(plain: wrappedValue, key, store: store)
    }

    public init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil) where Value == Data {
        self.init(plain: wrappedValue, key, store: store)
    }

    public init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil) where Value == Date {
        self.init(plain: wrappedValue, key, store: store)
    }

    public init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil) where Value == URL {
        self.init(key: key, store: store, defaultValue: wrappedValue,
                  read: appStorageURL, write: { $0.absoluteString })
    }

    public init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil)
    where Value: RawRepresentable, Value.RawValue == Int {
        self.init(key: key, store: store, defaultValue: wrappedValue,
                  read: { ($0 as? NSNumber).flatMap { Value(rawValue: $0.intValue) } },
                  write: { $0.rawValue })
    }

    public init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil)
    where Value: RawRepresentable, Value.RawValue == String {
        self.init(key: key, store: store, defaultValue: wrappedValue,
                  read: { ($0 as? String).flatMap(Value.init(rawValue:)) },
                  write: { $0.rawValue })
    }
}

// MARK: - Optional values

extension AppStorage {
    /// An optional: nil removes the key, and a missing key reads as nil.
    private init<Wrapped>(optional key: String, store: UserDefaults?,
                          read: @escaping (Any) -> Wrapped?, write: @escaping (Wrapped) -> Any)
    where Value == Wrapped? {
        self.init(key: key, store: store, defaultValue: nil,
                  read: { stored in read(stored).map { Optional($0) } },
                  write: { $0.map(write) })
    }

    public init(_ key: String, store: UserDefaults? = nil) where Value == Bool? {
        self.init(optional: key, store: store, read: { $0 as? Bool }, write: { $0 })
    }

    public init(_ key: String, store: UserDefaults? = nil) where Value == Int? {
        self.init(optional: key, store: store, read: { ($0 as? NSNumber)?.intValue ?? ($0 as? Int) }, write: { $0 })
    }

    public init(_ key: String, store: UserDefaults? = nil) where Value == Double? {
        self.init(optional: key, store: store, read: { ($0 as? NSNumber)?.doubleValue ?? ($0 as? Double) },
                  write: { $0 })
    }

    public init(_ key: String, store: UserDefaults? = nil) where Value == String? {
        self.init(optional: key, store: store, read: { $0 as? String }, write: { $0 })
    }

    public init(_ key: String, store: UserDefaults? = nil) where Value == Data? {
        self.init(optional: key, store: store, read: { $0 as? Data }, write: { $0 })
    }

    public init(_ key: String, store: UserDefaults? = nil) where Value == Date? {
        self.init(optional: key, store: store, read: { $0 as? Date }, write: { $0 })
    }

    public init(_ key: String, store: UserDefaults? = nil) where Value == URL? {
        self.init(optional: key, store: store, read: appStorageURL, write: { $0.absoluteString })
    }

    public init<R: RawRepresentable>(_ key: String, store: UserDefaults? = nil)
    where Value == R?, R.RawValue == Int {
        self.init(optional: key, store: store,
                  read: { ($0 as? NSNumber).flatMap { R(rawValue: $0.intValue) } }, write: { $0.rawValue })
    }

    public init<R: RawRepresentable>(_ key: String, store: UserDefaults? = nil)
    where Value == R?, R.RawValue == String {
        self.init(optional: key, store: store,
                  read: { ($0 as? String).flatMap(R.init(rawValue:)) }, write: { $0.rawValue })
    }
}

/// A URL as `UserDefaults.url(forKey:)` reads it: a string, or archived.
private func appStorageURL(_ stored: Any) -> URL? {
    if let url = stored as? URL { return url }
    if let string = stored as? String { return URL(string: string) }
    return nil
}

// MARK: - Storage

/// Called after each `@AppStorage` write with the key, the value as stored
/// (nil if the key was removed) and the store. For a backend whose
/// `UserDefaults` doesn't outlive the app, to keep the value elsewhere.
public var appStorageDidWrite: ((_ key: String, _ value: Any?, _ store: UserDefaults) -> Void)?

/// The backing storage for `@AppStorage`. It reads through to the store,
/// and a write rebuilds the hosts of every storage with the same key. Its
/// generation is the key's, so a child that read the key is rebuilt when any
/// view writes it.
public final class AppStorageStorage<Value>: AnyStateStorage, GenerationTracked {
    let key: String
    let store: UserDefaults
    private let defaultValue: Value
    private let read: (Any) -> Value?
    private let write: (Value) -> Any?

    public weak var host: AnyViewHost? {
        didSet { if host != nil { AppStorageRegistry.shared.register(self, key: key) } }
    }

    init(key: String, store: UserDefaults, defaultValue: Value,
         read: @escaping (Any) -> Value?, write: @escaping (Value) -> Any?) {
        self.key = key
        self.store = store
        self.defaultValue = defaultValue
        self.read = read
        self.write = write
    }

    public var generation: UInt64 { AppStorageRegistry.shared.generation(of: key) }

    public var value: Value {
        recordDependencyRead(self)
        return store.object(forKey: key).flatMap(read) ?? defaultValue
    }

    public func setValue(_ newValue: Value) {
        let stored = write(newValue)
        if let stored {
            store.set(stored, forKey: key)
        } else {
            store.removeObject(forKey: key)
        }
        #if !canImport(Darwin) && !os(WASI)
        // Foundation writes to disk by itself only on Apple's platforms.
        _ = store.synchronize()
        #endif
        appStorageDidWrite?(key, stored, store)
        AppStorageRegistry.shared.didWrite(key)
    }

    public func restoreValue(from other: AnyStateStorage) {
        // The value is in the store, not the view: nothing to carry over.
    }

    fileprivate func storeDidChange() {
        host?.scheduleRebuild()
    }
}

/// The live `@AppStorage` storages by key, so a write reaches every view
/// that shows the key, and each key's write count (its generation).
///
/// The store isn't compared: two `UserDefaults` objects can be the same
/// suite, and they don't tell its name. So a view with the same key in
/// another store is rebuilt too, which changes nothing it shows.
final class AppStorageRegistry: @unchecked Sendable {
    static let shared = AppStorageRegistry()

    private let lock = NSLock()
    private var storages: [String: [WeakStorage]] = [:]
    private var generations: [String: UInt64] = [:]

    private struct WeakStorage {
        weak var storage: AnyObject?
        let notify: (AnyObject) -> Void
    }

    func register<Value>(_ storage: AppStorageStorage<Value>, key: String) {
        lock.lock()
        defer { lock.unlock() }
        var live = (storages[key] ?? []).filter { $0.storage != nil }
        guard !live.contains(where: { $0.storage === storage }) else { return }
        live.append(WeakStorage(storage: storage) { ($0 as? AppStorageStorage<Value>)?.storeDidChange() })
        storages[key] = live
    }

    func generation(of key: String) -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return generations[key] ?? 0
    }

    func didWrite(_ key: String) {
        lock.lock()
        generations[key, default: 0] += 1
        let live = (storages[key] ?? []).filter { $0.storage != nil }
        storages[key] = live
        lock.unlock()
        for entry in live {
            if let storage = entry.storage { entry.notify(storage) }
        }
    }
}
