import CGTK
import CGTKBridge
import SwiftOpenUI
import Foundation

/// The window of an alert, a confirmation dialog, or the question a sheet
/// asks before it closes. It follows its presenting view: each rebuild of
/// that view hands over the new text and buttons.
///
/// On purpose, this goes further than SwiftUI. On macOS 27.3.1 an open alert
/// or confirmation dialog takes new button labels and actions, but keeps the
/// title and message it opened with; if a button is added or removed, it
/// keeps the old buttons, labels and actions until the original set is back.
/// Here everything follows, so the text always matches what a button does.
/// (A sheet's question wasn't measured.)
///
/// Its buttons, and what Return and Escape press, are core's `DialogButtons`.
/// No button has the focus at first: Return in GTK presses the focused one,
/// else the window's default.
///
/// Its window's signal handlers hold it, or what is about to make the window.
final class GTKDialog {
    struct Content {
        var title: String
        var showsTitle = true
        var message: String
        /// The buttons the app gives it.
        var buttons: [AlertButton]
        var isPresented: Binding<Bool>
    }
    enum Style { case alert, confirmation }

    private let style: Style
    private var content: Content
    /// The buttons shown.
    private var shown: DialogButtons
    /// Called when the window closes, before `isPresented` is reset.
    private let closed: () -> Void
    /// Called after a button's action, before the window closes.
    private let answered: (AlertButton) -> Void

    // Nil until the window is made and after it is destroyed.
    private var window: UnsafeMutablePointer<GtkWidget>?
    private var titleLabel: UnsafeMutablePointer<GtkWidget>?
    private var messageLabel: UnsafeMutablePointer<GtkWidget>?
    private var buttonBox: UnsafeMutablePointer<GtkWidget>?
    private var buttons: [UnsafeMutablePointer<GtkWidget>] = []
    /// The window is closed from here, not by the user.
    private var isClosing = false

    init(_ style: Style, _ content: Content,
         closed: @escaping () -> Void = {}, answered: @escaping (AlertButton) -> Void = { _ in }) {
        self.style = style
        self.content = content
        shown = DialogButtons(content.buttons, isConfirmationDialog: style == .confirmation)
        self.closed = closed
        self.answered = answered
    }

    /// The presenting view was rebuilt, with this content.
    func update(_ new: Content) {
        let old = shown
        content = new
        shown = DialogButtons(new.buttons, isConfirmationDialog: style == .confirmation)
        guard let window else { return }
        showText()
        let oldLabels = old.buttons.map(\.label), labels = shown.buttons.map(\.label)
        // Relabelled in place, a focused or pressed button would become
        // another one if the labels had moved.
        let moved = zip(oldLabels, labels).contains { $0 != $1 && oldLabels.contains($1) }
        if labels.count == buttons.count, !moved {
            for (index, button) in shown.buttons.enumerated() {
                if oldLabels[index] != button.label { setLabel(button.label, of: buttons[index]) }
                if old.buttons[index].role != button.role { showRole(button.role, on: buttons[index]) }
            }
        } else {
            let focused = gtk_window_get_focus(windowPointer(window))
            let focusedLabel = buttons.firstIndex { $0 == focused }.map { oldLabels[$0] }
            makeButtons()
            // Gone: no other one gets the focus, and with it Return.
            let index = focusedLabel.flatMap { labels.firstIndex(of: $0) }
            gtk_window_set_focus(windowPointer(window), index.map { buttons[$0] })
        }
        showDefault()
    }

    /// Show the window. GTK gives the first button the focus: take it back.
    static func present(_ window: UnsafeMutablePointer<GtkWindow>) {
        gtk_window_present(window)
        gtk_window_set_focus(window, nil)
    }

    /// The window closed, or can't be made: it isn't presented any more.
    func dismissed() {
        closed()
        content.isPresented.wrappedValue = false
    }

    /// Make the window, not shown yet.
    func makeWindow(transientFor parent: UnsafeMutablePointer<GtkWindow>) -> UnsafeMutablePointer<GtkWindow> {
        let isAlert = style == .alert
        let window = gtk_window_new()!
        self.window = window
        let result = windowPointer(window)
        gtk_window_set_modal(result, 1)
        gtk_window_set_default_size(result, isAlert ? 350 : 300, -1)
        // So it also takes its content's size when that changes.
        gtk_window_set_resizable(result, 0)
        gtk_window_set_transient_for(result, parent)

        let vbox = gtk_box_new(GTK_ORIENTATION_VERTICAL, isAlert ? 12 : 8)!
        gtk_widget_set_margin_top(vbox, 20)
        gtk_widget_set_margin_bottom(vbox, 20)
        gtk_widget_set_margin_start(vbox, 20)
        gtk_widget_set_margin_end(vbox, 20)
        // An alert's title is in its title bar only.
        if !isAlert {
            titleLabel = gtk_label_new(nil)!
            gtk_box_append(boxPointer(vbox), titleLabel)
        }
        let message = gtk_label_new(nil)!
        gtk_label_set_wrap(OpaquePointer(message), 1)
        gtk_box_append(boxPointer(vbox), message)
        messageLabel = message
        if !isAlert { gtk_box_append(boxPointer(vbox), gtk_separator_new(GTK_ORIENTATION_HORIZONTAL)) }
        let box = gtk_box_new(isAlert ? GTK_ORIENTATION_HORIZONTAL : GTK_ORIENTATION_VERTICAL, 8)!
        if isAlert { gtk_widget_set_halign(box, GTK_ALIGN_END) }
        gtk_box_append(boxPointer(vbox), box)
        buttonBox = box
        gtk_window_set_child(result, vbox)
        gtkClosePopoversBeforeParent(of: result)

        showText()
        makeButtons()
        showDefault()
        // The window has these, so they can't hold the dialog.
        gtkAttachPresentedWindowKeys(to: window, scope: nil, onEscape: { [weak self] in self?.escape() })
        connect(window, "close-request", unsafeBitCast({ (_: gpointer?, userData: gpointer?) -> gboolean in
            Unmanaged<GTKDialog>.fromOpaque(userData!).takeUnretainedValue().closeRequested() ? 0 : 1
        } as @convention(c) (gpointer?, gpointer?) -> gboolean, to: GCallback.self))
        connect(window, "destroy", unsafeBitCast({ (_: gpointer?, userData: gpointer?) in
            Unmanaged<GTKDialog>.fromOpaque(userData!).takeUnretainedValue().windowDestroyed()
        } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self))
        return result
    }

    private func windowDestroyed() {
        (window, titleLabel, messageLabel, buttonBox, buttons) = (nil, nil, nil, nil, [])
    }

    private func showText() {
        guard let window, let messageLabel else { return }
        gtk_window_set_title(windowPointer(window), content.showsTitle ? content.title : "")
        if let titleLabel {
            let escaped = content.title
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
            gtk_swift_label_set_markup(titleLabel, content.showsTitle ? "<b>\(escaped)</b>" : "")
            gtk_widget_set_visible(titleLabel, content.showsTitle ? 1 : 0)
        }
        gtk_label_set_text(OpaquePointer(messageLabel), content.message)
        gtk_widget_set_visible(messageLabel, content.message.isEmpty ? 0 : 1)
    }

    private func makeButtons() {
        guard let window, let buttonBox else { return }
        // The window doesn't notice that its default button goes.
        gtk_window_set_default_widget(windowPointer(window), nil)
        gtk_window_set_focus(windowPointer(window), nil)
        for button in buttons { gtk_box_remove(boxPointer(buttonBox), button) }
        buttons = shown.buttons.map { button in
            let widget = gtk_button_new_with_label(button.label)!
            if style == .confirmation { gtk_widget_set_hexpand(widget, 1) }
            showRole(button.role, on: widget)
            connect(widget, "clicked", unsafeBitCast({ (button: gpointer?, userData: gpointer?) in
                Unmanaged<GTKDialog>.fromOpaque(userData!).takeUnretainedValue()
                    .clicked(button!.assumingMemoryBound(to: GtkWidget.self))
            } as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self))
            gtk_box_append(boxPointer(buttonBox), widget)
            return widget
        }
    }

    /// The button that Return presses, and whether there is a close button:
    /// it does what Escape does.
    private func showDefault() {
        guard let window else { return }
        gtk_window_set_deletable(windowPointer(window), shown.cancelIndex == nil ? 0 : 1)
        gtk_window_set_default_widget(windowPointer(window), shown.defaultIndex.map { buttons[$0] })
    }

    private func setLabel(_ label: String, of button: UnsafeMutablePointer<GtkWidget>) {
        gtk_button_set_label(UnsafeMutableRawPointer(button).assumingMemoryBound(to: GtkButton.self), label)
    }

    private func showRole(_ role: AlertButtonRole, on button: UnsafeMutablePointer<GtkWidget>) {
        if role == .destructive {
            gtk_widget_add_css_class(button, "destructive-action")
        } else {
            gtk_widget_remove_css_class(button, "destructive-action")
        }
    }

    /// Close the window without pressing a button. With `gtk_window_close`,
    /// not `gtk_window_destroy`: its `close-request` handler resets
    /// `isPresented`.
    func close() {
        guard let window else { return }
        isClosing = true
        gtk_window_close(windowPointer(window))
    }

    /// Whether the window may close now. The user's close button, or Alt-F4,
    /// presses the cancel button; without one, the dialog stays open.
    private func closeRequested() -> Bool {
        if !isClosing {
            guard let window, let cancel = shown.cancelIndex else { return false }
            // GTK goes on using the window, also if the action closes it.
            g_object_ref(gpointer(window))
            g_idle_add({ window in g_object_unref(window); return 0 }, gpointer(window))
            press(shown.buttons[cancel])
            guard self.window != nil else { return false }
        }
        dismissed()
        return true
    }

    private func press(_ button: AlertButton) {
        button.action()
        answered(button)
    }

    /// Run the button's action, then close the window, as a button dismisses
    /// an alert in SwiftUI. If the action already closed it, that does nothing.
    private func clicked(_ widget: UnsafeMutablePointer<GtkWidget>) {
        guard let window, let index = buttons.firstIndex(of: widget) else { return }
        g_object_ref(gpointer(window))
        defer { g_object_unref(gpointer(window)) }
        press(shown.buttons[index])
        close()
    }

    /// Without a cancel button, the dialog waits for one of its buttons.
    private func escape() {
        guard window != nil, let cancel = shown.cancelIndex else { return }
        clicked(buttons[cancel])
    }

    /// Connect `signal` to `handler` with self, held, as its data.
    private func connect(_ widget: UnsafeMutablePointer<GtkWidget>, _ signal: String, _ handler: GCallback) {
        g_signal_connect_data(
            gpointer(widget), signal, handler, Unmanaged.passRetained(self).toOpaque(),
            { (userData: gpointer?, _: UnsafeMutablePointer<GClosure>?) in
                Unmanaged<GTKDialog>.fromOpaque(userData!).release()
            },
            GConnectFlags(rawValue: 0))
    }
}

/// Present `content`, or give it to the dialog already open. `key` names the
/// presentation's data: "swift-alert" or "swift-dialog".
func gtkPresentDialog(
    _ style: GTKDialog.Style, _ content: GTKDialog.Content, key: String,
    anchor: UnsafeMutablePointer<GtkWidget>, presentation: GTKPresentationState
) {
    let activeKey = key + "-active", windowKey = key + "-window"
    guard g_object_get_data(presentation.object, activeKey) == nil else {
        presentation.dialog?.update(content)
        return
    }
    g_object_set_data(presentation.object, activeKey, gpointer(bitPattern: 1))
    g_object_ref(gpointer(anchor))
    let dialog = GTKDialog(style, content, closed: {
        g_object_set_data(presentation.object, activeKey, nil)
        g_object_set_data(presentation.object, windowKey, nil)
    })
    presentation.dialog = dialog

    // Once the anchor is in a window.
    g_idle_add({ userData -> gboolean in
        Unmanaged<ClosureBox>.fromOpaque(userData!).takeRetainedValue().closure()
        return 0
    }, Unmanaged.passRetained(ClosureBox {
        defer { g_object_unref(gpointer(anchor)) }
        // Dismissed before this ran, or also presented again since, with a
        // callback of its own.
        guard g_object_get_data(presentation.object, activeKey) != nil, presentation.dialog === dialog else { return }
        let opens = presentation.openWhenShown(from: anchor) { root in
            let window = dialog.makeWindow(transientFor: root)
            presentation.setWindow(window, key: windowKey)
            GTKDialog.present(window)
        }
        if !opens { dialog.dismissed() }
    }).toOpaque())
}

/// Close the dialog presented under `key`. Also one whose window doesn't
/// exist yet: its idle callback then makes none (#459).
func gtkDismissDialog(key: String, presentation: GTKPresentationState) {
    presentation.waiting = nil
    g_object_set_data(presentation.object, key + "-active", nil)
    guard let window = g_object_get_data(presentation.object, key + "-window") else { return }
    g_object_set_data(presentation.object, key + "-window", nil)
    gtk_window_destroy(window.assumingMemoryBound(to: GtkWindow.self))
}

extension GTKDialog.Content {
    init(_ config: DismissalConfirmationConfiguration) {
        self.init(title: config.title, showsTitle: config.titleVisibility != .hidden,
                  message: config.message, buttons: config.buttons, isPresented: config.isPresented)
    }
}
