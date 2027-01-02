import XCTest
@testable import SwiftOpenUI

/// Tests for the view-builder forms of `.alert` and `.confirmationDialog`,
/// which turn their content into the `[AlertButton]` and message `String`
/// that the backends present.
final class AlertViewBuilderTests: XCTestCase {

    private func binding(_ value: Bool = true) -> Binding<Bool> {
        var stored = value
        return Binding(get: { stored }, set: { stored = $0 })
    }

    // MARK: - Alert

    func testAlertButtonsKeepTitleRoleActionAndOrder() {
        var deleted = false
        let alert = Text("x").alert("Delete Page?", isPresented: binding()) {
            Button("Delete", role: .destructive) { deleted = true }
            Button("Cancel", role: .cancel) {}
            Button("Keep") {}
        }

        XCTAssertEqual(alert.title, "Delete Page?")
        XCTAssertEqual(alert.buttons.map(\.label), ["Delete", "Cancel", "Keep"])
        XCTAssertEqual(alert.buttons.map(\.role), [.destructive, .cancel, .default])
        alert.buttons[0].action()
        XCTAssertTrue(deleted)
    }

    func testAlertWithoutButtonsGetsOKFromDialogButtons() {
        let alert = Text("x").alert("Saved", isPresented: binding()) {}

        XCTAssertEqual(alert.buttons.map(\.label), [], "Nothing is added to what's written")
        XCTAssertEqual(DialogButtons(alert.buttons, isConfirmationDialog: false).buttons.map(\.label), ["OK"])
        XCTAssertEqual(alert.message, "")
    }

    func testAlertMessageIsTheTextOfTheMessageView() {
        let alert = Text("x").alert("Download Failed", isPresented: binding()) {
            Button("OK") {}
        } message: {
            Text("The server didn't answer.")
        }

        XCTAssertEqual(alert.message, "The server didn't answer.")
    }

    func testMessageWithSeveralTextsJoinsThemByLine() {
        let alert = Text("x").alert("Error", isPresented: binding()) {
            Button("OK") {}
        } message: {
            Text("First")
            Text("Second")
        }

        XCTAssertEqual(alert.message, "First\nSecond")
    }

    func testButtonsInConditionalsAndForEach() {
        let showsRetry = true
        let alert = Text("x").alert("Error", isPresented: binding()) {
            if showsRetry {
                Button("Retry") {}
            }
            ForEach(["A", "B"], id: \.self) { name in
                Button(name) {}
            }
        }

        XCTAssertEqual(alert.buttons.map(\.label), ["Retry", "A", "B"])
    }

    func testButtonTitleFromALabelOrAWrappedText() {
        let alert = Text("x").alert("Share", isPresented: binding()) {
            Button(action: {}) { Label("Export", systemImage: "square.and.arrow.up") }
            Button(action: {}) { Text("Copy").bold() }
        }

        XCTAssertEqual(alert.buttons.map(\.label), ["Export", "Copy"])
    }

    func testButtonTitleIsTheFirstTextInTheLabelOrEmpty() {
        let alert = Text("x").alert("Share", isPresented: binding()) {
            Button(action: {}) {
                HStack {
                    Image(systemName: "star")
                    Text("Favorite")
                    Text("Ignored")
                }
            }
            Button(action: {}) { Image(systemName: "trash") }
        }

        XCTAssertEqual(alert.buttons.map(\.label), ["Favorite", ""])
    }

    func testButtonInsideAModifierIsFound() {
        let alert = Text("x").alert("Error", isPresented: binding()) {
            Button("OK") {}.disabled(false)
        }

        XCTAssertEqual(alert.buttons.map(\.label), ["OK"])
    }

    func testTextFieldsBecomeAlertTextFieldsAndNotButtons() {
        var title = "Lesson 1"
        var password = ""
        let alert = Text("x").alert("Rename", isPresented: binding()) {
            TextField("Title", text: Binding(get: { title }, set: { title = $0 }))
            SecureField("Password", text: Binding(get: { password }, set: { password = $0 }))
            Button("Cancel", role: .cancel) {}
            Button("Rename") {}
        }

        XCTAssertEqual(alert.buttons.map(\.label), ["Cancel", "Rename"])
        XCTAssertEqual(alert.textFields.map(\.title), ["Title", "Password"])
        XCTAssertEqual(alert.textFields.map(\.isSecure), [false, true])
        XCTAssertEqual(alert.textFields[0].text.wrappedValue, "Lesson 1")
        alert.textFields[0].text.wrappedValue = "Lesson 2"
        alert.textFields[1].text.wrappedValue = "secret"
        XCTAssertEqual(title, "Lesson 2")
        XCTAssertEqual(password, "secret")
    }

    func testTextFieldInsideAModifierOrConditional() {
        let asksName = true
        let alert = Text("x").alert("New Lesson", isPresented: binding()) {
            if asksName {
                TextField("Title", text: .constant("")).disabled(false)
            }
            Button("Add") {}
        }

        XCTAssertEqual(alert.textFields.map(\.title), ["Title"])
    }

    func testOtherViewsInTheActionsAreLeftOut() {
        let alert = Text("x").alert("Rename", isPresented: binding()) {
            Text("Not a button")
            Button("Rename") {}
        }

        XCTAssertEqual(alert.buttons.map(\.label), ["Rename"])
        XCTAssertTrue(alert.textFields.isEmpty)
    }

    func testPresentingAlertTextFields() {
        let alert = Text("x").alert("Rename", isPresented: binding(), presenting: "Lesson 3") { name in
            TextField(name, text: .constant(name))
            Button("Rename") {}
        }

        XCTAssertEqual(alert.textFields.map(\.title), ["Lesson 3"])
    }

    func testPresentingAlertUsesTheData() {
        var deleted: String?
        let alert = Text("x").alert("Delete?", isPresented: binding(), presenting: "Lesson 3") { name in
            Button("Delete \(name)", role: .destructive) { deleted = name }
        } message: { name in
            Text("\(name) has 19 words.")
        }

        XCTAssertTrue(alert.isPresented.wrappedValue)
        XCTAssertEqual(alert.buttons.map(\.label), ["Delete Lesson 3"])
        XCTAssertEqual(alert.message, "Lesson 3 has 19 words.")
        alert.buttons[0].action()
        XCTAssertEqual(deleted, "Lesson 3")
    }

    func testPresentingAlertWithoutDataIsNotPresented() {
        let data: String? = nil
        let alert = Text("x").alert("Delete?", isPresented: binding(true), presenting: data) { name in
            Button("Delete \(name)") {}
        }

        XCTAssertFalse(alert.isPresented.wrappedValue)
    }

    func testDismissingAPresentingAlertWritesTheBinding() {
        var shown = true
        let isPresented = Binding(get: { shown }, set: { shown = $0 })
        let alert = Text("x").alert("Delete?", isPresented: isPresented, presenting: 1) { _ in
            Button("OK") {}
        }

        alert.isPresented.wrappedValue = false

        XCTAssertFalse(shown)
    }

    func testActionsAreBuiltOnce() {
        var builds = 0
        func actions() -> some View {
            builds += 1
            return Button("OK") {}
        }

        _ = Text("x").alert("A", isPresented: binding()) { actions() }
        XCTAssertEqual(builds, 1)
        _ = Text("x").alert("A", isPresented: binding()) { actions() } message: { Text("m") }
        XCTAssertEqual(builds, 2)
        _ = Text("x").alert("A", isPresented: binding(), presenting: 1) { _ in actions() }
        XCTAssertEqual(builds, 3)
        _ = Text("x").alert("A", isPresented: binding(), presenting: 1) { _ in actions() } message: { _ in Text("m") }
        XCTAssertEqual(builds, 4)
    }

    func testButtonsAndFieldsInCustomViewsAreFound() {
        var deleted = false
        var name = "Lesson 1"
        struct DeleteButton: View {
            let delete: () -> Void
            var body: some View { Button("Delete", role: .destructive, action: delete) }
        }
        struct NameField: View {
            let text: Binding<String>
            var body: some View { TextField("Name", text: text) }
        }
        struct Buttons: View {
            let delete: () -> Void
            var body: some View {
                DeleteButton(delete: delete)
                Button("Cancel", role: .cancel) {}
            }
        }
        let text = Binding(get: { name }, set: { name = $0 })

        let alert = Text("x").alert("Delete?", isPresented: binding()) {
            NameField(text: text)
            Buttons { deleted = true }.disabled(false)
        }

        XCTAssertEqual(alert.buttons.map(\.label), ["Delete", "Cancel"])
        XCTAssertEqual(alert.buttons.map(\.role), [.destructive, .cancel])
        XCTAssertEqual(alert.textFields.map(\.title), ["Name"])
        alert.buttons[0].action()
        XCTAssertTrue(deleted)
        alert.textFields[0].text.wrappedValue = "Lesson 2"
        XCTAssertEqual(name, "Lesson 2")
    }

    func testButtonTitleInACustomLabelView() {
        struct Title: View { var body: some View { Text("Remove") } }

        let alert = Text("x").alert("A", isPresented: binding()) {
            Button(action: {}) { Title() }
        }

        XCTAssertEqual(alert.buttons.map(\.label), ["Remove"])
    }

    func testArrayFormStillWorks() {
        let alert = Text("x").alert("Old", isPresented: binding(), actions: [AlertButton("Fine")])

        XCTAssertEqual(alert.buttons.map(\.label), ["Fine"])
        XCTAssertTrue(alert.textFields.isEmpty)
    }

    // MARK: - Confirmation dialog

    func testDialogKeepsButtonsAndVisibility() {
        let dialog = Text("x").confirmationDialog("Delete?", isPresented: binding(), titleVisibility: .visible) {
            Button("Delete", role: .destructive) {}
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The words it contains are deleted, too.")
        }

        XCTAssertEqual(dialog.title, "Delete?")
        XCTAssertEqual(dialog.titleVisibility, .visible)
        XCTAssertEqual(dialog.buttons.map(\.label), ["Delete", "Cancel"])
        XCTAssertEqual(dialog.buttons.map(\.role), [.destructive, .cancel])
        XCTAssertEqual(dialog.message, "The words it contains are deleted, too.")
    }

    func testDialogWithoutCancelGetsOneFromDialogButtons() {
        let dialog = Text("x").confirmationDialog("Clear History?", isPresented: binding()) {
            Button("Clear", role: .destructive) {}
        }

        XCTAssertEqual(dialog.titleVisibility, .automatic)
        XCTAssertEqual(dialog.buttons.map(\.label), ["Clear"], "Nothing is added to what's written")
        let shown = DialogButtons(dialog.buttons, isConfirmationDialog: true).buttons
        XCTAssertEqual(shown.map(\.label), ["Clear", "Cancel"])
        XCTAssertEqual(shown.last?.role, .cancel)
    }

    func testPresentingDialogWithoutDataIsNotPresented() {
        let data: Int? = nil
        let dialog = Text("x").confirmationDialog("Delete?", isPresented: binding(true), presenting: data) { _ in
            Button("Delete", role: .destructive) {}
        }

        XCTAssertFalse(dialog.isPresented.wrappedValue)
    }
}
