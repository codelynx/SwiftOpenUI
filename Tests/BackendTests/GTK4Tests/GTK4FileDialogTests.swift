import XCTest
@testable import BackendGTK4

final class GTK4FileDialogTests: XCTestCase {

    /// Dialogs can't be driven under xvfb, so this is a compile-level check that
    /// `open` and `save` exist with the documented signatures: a completion that
    /// receives the chosen path/URI or `nil`.
    func testOpenAndSaveSignaturesExist() {
        let open: (String?, @escaping (String?) -> Void) -> Void = GTK4FileDialog.open
        let save: (String?, String, @escaping (String?) -> Void) -> Void = GTK4FileDialog.save
        _ = open
        _ = save
    }
}
