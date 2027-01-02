import Foundation
import JavaScriptKit
import SwiftOpenUI

// `UserDefaults` lasts only as long as the page. `@AppStorage` values are
// therefore also kept in the browser's `localStorage`: copied into
// `UserDefaults.standard` at launch, and saved at each write.
//
// Only `@AppStorage` in the standard store is kept. A `UserDefaults` with a
// suite name doesn't tell it, and Foundation has no usable notification for
// a write made straight to `UserDefaults`.

/// Load the app's saved values, and save each `@AppStorage` write from now on.
/// Called before the app is created, so its first read finds them.
func webRestoreAppStorage(appName: String) {
    guard let storage = webLocalStorage() else {
        webWarn("SwiftOpenUI Web: the browser doesn't allow localStorage; @AppStorage values won't be kept.")
        return
    }
    let prefix = webAppStorageKey("", appName: appName)
    let keys = JSObject.global.Object.function?.keys?(storage).array.map { $0.compactMap(\.string) } ?? []
    for name in keys where name.hasPrefix(prefix) {
        guard let text = storage.getItem?(name).string, let value = webAppStorageValue(text) else { continue }
        UserDefaults.standard.set(value, forKey: String(name.dropFirst(prefix.count)))
    }

    appStorageDidWrite = { key, value, store in
        guard store === UserDefaults.standard else { return }
        let name = webAppStorageKey(key, appName: appName)
        do {
            if let text = value.flatMap(webAppStorageText) {
                _ = try storage.throwing.setItem?(name, text)
            } else {
                _ = try storage.throwing.removeItem?(name)
            }
        } catch {
            // Usually the site's quota: the value still works on this page.
            webWarn("SwiftOpenUI Web: the @AppStorage value \"\(key)\" couldn't be saved: \(error)")
        }
    }
}

/// `localStorage`, or nil where the browser refuses it: with site data
/// blocked, even reading the property throws.
private func webLocalStorage() -> JSObject? {
    try? JSObject.global.Reflect.object?.throwing.get?(JSObject.global, "localStorage").object
}

/// The `localStorage` name of a key. All pages of a site share one
/// `localStorage`, so each app's values have the app's name.
func webAppStorageKey(_ key: String, appName: String) -> String {
    "SwiftOpenUI/\(appName)/\(key)"
}

/// A value as text, with its type. Nil for a type `@AppStorage` doesn't store.
func webAppStorageText(_ value: Any) -> String? {
    switch value {
    case let value as Bool: return "bool:\(value)"
    case let value as Int: return "int:\(value)"
    case let value as Double: return "double:\(value)"
    case let value as String: return "string:\(value)"
    case let value as Data: return "data:\(value.base64EncodedString())"
    case let value as Date: return "date:\(value.timeIntervalSinceReferenceDate)"
    default: return nil
    }
}

/// The value of `webAppStorageText`; nil if the text isn't one.
func webAppStorageValue(_ text: String) -> Any? {
    guard let colon = text.firstIndex(of: ":") else { return nil }
    let value = String(text[text.index(after: colon)...])
    switch text[..<colon] {
    case "bool": return Bool(value)
    case "int": return Int(value)
    case "double": return Double(value)
    case "string": return value
    case "data": return Data(base64Encoded: value)
    case "date": return Double(value).map(Date.init(timeIntervalSinceReferenceDate:))
    default: return nil
    }
}
