/// The buttons that an alert or a confirmation dialog shows, and what Return
/// and Escape press. For backends, so that all follow the same rules.
///
/// As measured in SwiftUI (macOS 27.3.1):
/// - Without any button there is an OK button.
/// - A Cancel button is added when there is none and the dialog is a
///   confirmation dialog, or has a destructive button.
/// - The cancel button is the last one.
/// - Return presses the first button, unless it's destructive or the cancel
///   button.
/// - Escape presses the cancel button. Without one, the dialog stays open.
///
/// Every button closes the dialog after its action.
public struct DialogButtons {
    /// In the order they are shown.
    public let buttons: [AlertButton]
    /// The one Return presses.
    public let defaultIndex: Int?
    /// The one Escape presses.
    public let cancelIndex: Int?

    /// `written`: the buttons the app gives the dialog.
    public init(_ written: [AlertButton], isConfirmationDialog: Bool) {
        var buttons = written
        if let cancel = buttons.firstIndex(where: { $0.role == .cancel }) {
            buttons.append(buttons.remove(at: cancel))
        } else if buttons.isEmpty {
            buttons = [AlertButton("OK")]
        } else if isConfirmationDialog || buttons.contains(where: { $0.role == .destructive }) {
            buttons.append(AlertButton("Cancel", role: .cancel))
        }
        self.buttons = buttons
        defaultIndex = buttons[0].role == .default ? 0 : nil
        cancelIndex = buttons.lastIndex { $0.role == .cancel }
    }
}
