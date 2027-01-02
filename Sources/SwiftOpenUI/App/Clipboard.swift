/// Copies plain text. SwiftUI has no call for this: on macOS apps use
/// `NSPasteboard`, so this is a name of our own.
public enum Clipboard {
    /// How the backend copies. It sets this before the app's first view is
    /// built, and leaves it nil where copying isn't possible.
    public static var backendCopy: ((String) -> Void)?

    /// Whether `copy` does anything here, to leave out a button that wouldn't.
    public static var isAvailable: Bool { backendCopy != nil }

    /// Put `text` on the clipboard. Call it from the action of a button or
    /// another event: a browser allows it only then.
    public static func copy(_ text: String) { backendCopy?(text) }
}
