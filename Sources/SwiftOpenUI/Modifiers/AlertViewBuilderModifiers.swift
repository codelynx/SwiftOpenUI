import Foundation

// SwiftUI's view-builder forms of `.alert` and `.confirmationDialog`:
//
//     .alert("Delete Page?", isPresented: $confirmsDelete) {
//         Button("Delete", role: .destructive) { deletePage() }
//         Button("Cancel", role: .cancel) {}
//     } message: {
//         Text("Its words will be deleted too.")
//     }
//
// The builder content is turned into the `[AlertButton]` and message `String`
// of the existing forms, so every backend presents them as it already does.
// Buttons keep their title, role and action, in the order written. Nothing is
// added: the OK button of an alert without buttons and the Cancel button of a
// confirmation dialog come from `DialogButtons`, as for the array forms.
// A `TextField` or `SecureField` in an alert's actions becomes one of its
// `textFields`; other views are left out, as are fields in a confirmation
// dialog, which SwiftUI doesn't show.
//
// A button's title is the text of its label: a `Text`, a `Label`'s title, or
// the first of those inside the label (through modifiers and stacks). A label
// without any text, such as an `Image` alone, gives an empty title.

extension View {
    /// Present an alert with the buttons in `actions` when `isPresented` is
    /// true. Without buttons, it has an OK button, as in SwiftUI
    /// (`DialogButtons`).
    public func alert<A: View>(
        _ title: String,
        isPresented: Binding<Bool>,
        @ViewBuilder actions: () -> A
    ) -> AlertModifierView<Self> {
        let actions = actions()
        return AlertModifierView(
            content: self,
            isPresented: isPresented,
            title: title,
            message: "",
            buttons: alertButtons(from: actions),
            textFields: alertTextFields(from: actions)
        )
    }

    /// Present an alert with the buttons in `actions` and the text of
    /// `message` when `isPresented` is true.
    public func alert<A: View, M: View>(
        _ title: String,
        isPresented: Binding<Bool>,
        @ViewBuilder actions: () -> A,
        @ViewBuilder message: () -> M
    ) -> AlertModifierView<Self> {
        let actions = actions()
        return AlertModifierView(
            content: self,
            isPresented: isPresented,
            title: title,
            message: alertMessage(from: message()),
            buttons: alertButtons(from: actions),
            textFields: alertTextFields(from: actions)
        )
    }

    /// Present an alert for `data` when `isPresented` is true and `data`
    /// isn't nil, with buttons made from it.
    public func alert<A: View, T>(
        _ title: String,
        isPresented: Binding<Bool>,
        presenting data: T?,
        @ViewBuilder actions: (T) -> A
    ) -> AlertModifierView<Self> {
        let actions = data.map(actions)
        return AlertModifierView(
            content: self,
            isPresented: presentedBinding(isPresented, whileNotNil: data),
            title: title,
            message: "",
            buttons: actions.map { alertButtons(from: $0) } ?? [],
            textFields: actions.map { alertTextFields(from: $0) } ?? []
        )
    }

    /// Present an alert for `data` when `isPresented` is true and `data`
    /// isn't nil, with buttons and message made from it.
    public func alert<A: View, M: View, T>(
        _ title: String,
        isPresented: Binding<Bool>,
        presenting data: T?,
        @ViewBuilder actions: (T) -> A,
        @ViewBuilder message: (T) -> M
    ) -> AlertModifierView<Self> {
        let actions = data.map(actions)
        return AlertModifierView(
            content: self,
            isPresented: presentedBinding(isPresented, whileNotNil: data),
            title: title,
            message: data.map { alertMessage(from: message($0)) } ?? "",
            buttons: actions.map { alertButtons(from: $0) } ?? [],
            textFields: actions.map { alertTextFields(from: $0) } ?? []
        )
    }

    /// Show a confirmation dialog with the buttons in `actions` when
    /// `isPresented` is true. Without a `.cancel` button, it gets a Cancel
    /// button, as in SwiftUI (`DialogButtons`).
    public func confirmationDialog<A: View>(
        _ title: String,
        isPresented: Binding<Bool>,
        titleVisibility: Visibility = .automatic,
        @ViewBuilder actions: () -> A
    ) -> ConfirmationDialogView<Self> {
        confirmationDialog(
            title,
            isPresented: isPresented,
            titleVisibility: titleVisibility,
            actions: alertButtons(from: actions()),
            message: ""
        )
    }

    /// Show a confirmation dialog with the buttons in `actions` and the text
    /// of `message` when `isPresented` is true.
    public func confirmationDialog<A: View, M: View>(
        _ title: String,
        isPresented: Binding<Bool>,
        titleVisibility: Visibility = .automatic,
        @ViewBuilder actions: () -> A,
        @ViewBuilder message: () -> M
    ) -> ConfirmationDialogView<Self> {
        confirmationDialog(
            title,
            isPresented: isPresented,
            titleVisibility: titleVisibility,
            actions: alertButtons(from: actions()),
            message: alertMessage(from: message())
        )
    }

    /// Show a confirmation dialog for `data` when `isPresented` is true and
    /// `data` isn't nil, with buttons made from it.
    public func confirmationDialog<A: View, T>(
        _ title: String,
        isPresented: Binding<Bool>,
        titleVisibility: Visibility = .automatic,
        presenting data: T?,
        @ViewBuilder actions: (T) -> A
    ) -> ConfirmationDialogView<Self> {
        confirmationDialog(
            title,
            isPresented: presentedBinding(isPresented, whileNotNil: data),
            titleVisibility: titleVisibility,
            actions: data.map { alertButtons(from: actions($0)) } ?? [],
            message: ""
        )
    }

    /// Show a confirmation dialog for `data` when `isPresented` is true and
    /// `data` isn't nil, with buttons and message made from it.
    public func confirmationDialog<A: View, M: View, T>(
        _ title: String,
        isPresented: Binding<Bool>,
        titleVisibility: Visibility = .automatic,
        presenting data: T?,
        @ViewBuilder actions: (T) -> A,
        @ViewBuilder message: (T) -> M
    ) -> ConfirmationDialogView<Self> {
        confirmationDialog(
            title,
            isPresented: presentedBinding(isPresented, whileNotNil: data),
            titleVisibility: titleVisibility,
            actions: data.map { alertButtons(from: actions($0)) } ?? [],
            message: data.map { alertMessage(from: message($0)) } ?? ""
        )
    }
}

// MARK: - Builder content to buttons and message

/// A `Button` seen as an alert button.
private protocol AlertButtonSource {
    var alertAction: () -> Void { get }
    var alertLabel: any View { get }
    var alertRole: ButtonRole? { get }
}

extension Button: AlertButtonSource {
    fileprivate var alertAction: () -> Void { action }
    fileprivate var alertLabel: any View { label }
    fileprivate var alertRole: ButtonRole? { role }
}

/// The buttons in alert or confirmation-dialog `actions`, in the order
/// written.
func alertButtons(from actions: any View) -> [AlertButton] {
    var buttons: [AlertButton] = []
    collectAlertButtons(actions, into: &buttons)
    return buttons
}

/// The text fields in alert `actions`, in the order written.
func alertTextFields(from actions: any View) -> [AlertTextField] {
    var fields: [AlertTextField] = []
    collectTextFields(actions, into: &fields)
    return fields
}

private func collectTextFields(_ view: any View, into fields: inout [AlertTextField]) {
    if let field = view as? TextField {
        fields.append(AlertTextField(field.title, text: field.text))
    } else if let field = view as? SecureField {
        fields.append(AlertTextField(field.placeholder, text: field.text, isSecure: true))
    } else if view is AlertButtonSource {
        return
    } else if let multi = view as? MultiChildView {
        for child in multi.children {
            collectTextFields(child, into: &fields)
        }
    } else if let any = view as? AnyView {
        collectTextFields(any.wrapped, into: &fields)
    } else if let wrapped = wrappedContent(of: view) {
        // Modifiers (.textInputAutocapitalization, …) wrap the field.
        collectTextFields(wrapped, into: &fields)
    } else if let body = customBody(of: view) {
        // A custom view: its fields are in its body, as in SwiftUI.
        collectTextFields(body, into: &fields)
    }
}

/// The text of an alert `message`: its `Text`s (and `Label` titles) joined
/// by line breaks.
func alertMessage(from message: any View) -> String {
    var lines: [String] = []
    collectTexts(message, into: &lines)
    return lines.joined(separator: "\n")
}

private func collectAlertButtons(_ view: any View, into buttons: inout [AlertButton]) {
    if let button = view as? AlertButtonSource {
        var titles: [String] = []
        collectTexts(button.alertLabel, into: &titles)
        buttons.append(AlertButton(
            titles.first ?? "",
            role: AlertButtonRole(button.alertRole),
            action: button.alertAction
        ))
    } else if let multi = view as? MultiChildView {
        // TupleView, Group, ForEach, if/else branches, Optional.
        for child in multi.children {
            collectAlertButtons(child, into: &buttons)
        }
    } else if let any = view as? AnyView {
        collectAlertButtons(any.wrapped, into: &buttons)
    } else if let wrapped = wrappedContent(of: view) {
        // Modifiers (.keyboardShortcut, .disabled, …) wrap the button.
        collectAlertButtons(wrapped, into: &buttons)
    } else if let body = customBody(of: view) {
        // A custom view (`struct DeleteButton: View`): its buttons are in its
        // body, as in SwiftUI.
        collectAlertButtons(body, into: &buttons)
    }
}

private func collectTexts(_ view: any View, into texts: inout [String]) {
    if let text = view as? Text {
        texts.append(text.content)
    } else if let label = view as? Label {
        texts.append(label.title)
    } else if let multi = view as? MultiChildView {
        for child in multi.children {
            collectTexts(child, into: &texts)
        }
    } else if let any = view as? AnyView {
        collectTexts(any.wrapped, into: &texts)
    } else if let wrapped = wrappedContent(of: view) {
        collectTexts(wrapped, into: &texts)
    } else if let body = customBody(of: view) {
        collectTexts(body, into: &texts)
    }
}

/// A custom view's body. Nil for a primitive view (its `Body` is `Never`),
/// whose body can't be read.
private func customBody(of view: any View) -> (any View)? {
    func body<V: View>(_ view: V) -> (any View)? {
        V.Body.self == Never.self ? nil : view.body
    }
    return body(view)
}

/// A modifier view's wrapped `content`, found by reflection.
private func wrappedContent(of view: any View) -> (any View)? {
    Mirror(reflecting: view).children.first { $0.label == "content" }?.value as? any View
}

/// `isPresented`, but false while `data` is nil, as SwiftUI's `presenting:`
/// forms present only with data.
private func presentedBinding<T>(_ isPresented: Binding<Bool>, whileNotNil data: T?) -> Binding<Bool> {
    Binding(
        get: { isPresented.wrappedValue && data != nil },
        set: { isPresented.wrappedValue = $0 }
    )
}
