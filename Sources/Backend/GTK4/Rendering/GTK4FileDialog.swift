import CGTK
import Foundation

/// Native Open / Save file dialogs (`GtkFileDialog`), presented imperatively
/// from a button action — the same imperative style as
/// ``GTK4Backend/openStandaloneWindow(title:width:height:onClose:content:)`` and
/// `GTK4PointerTracking`.
///
/// Both calls are non-blocking: the dialog runs on the GTK main loop and the
/// completion fires later on that same thread with the chosen path, or `nil`
/// when the user cancels. The dialog is parented to the active window. Call from
/// the UI (GTK main) thread.
///
/// Built on the existing `gtk_swift_file_dialog_*` shims (`_new`, `_set_title`,
/// `_set_initial_name`, `_open`/`_open_finish`, `_save`/`_save_finish`).
public enum GTK4FileDialog {

    /// Present an Open dialog. `completion(path)` runs on the GTK main thread
    /// with the chosen path/URI, or `nil` if cancelled.
    public static func open(title: String? = nil, _ completion: @escaping (String?) -> Void) {
        present(save: false, title: title, suggestedName: nil, completion: completion)
    }

    /// Present a Save dialog pre-filled with `suggestedName`. `completion(path)`
    /// runs on the GTK main thread with the chosen path/URI, or `nil` if
    /// cancelled.
    public static func save(title: String? = nil, suggestedName: String, _ completion: @escaping (String?) -> Void) {
        present(save: true, title: title, suggestedName: suggestedName, completion: completion)
    }

    /// Retains the completion and the dialog across the async boundary; released
    /// exactly once by the trampoline.
    private final class Box {
        let completion: (String?) -> Void
        let dialog: gpointer
        let save: Bool
        init(completion: @escaping (String?) -> Void, dialog: gpointer, save: Bool) {
            self.completion = completion
            self.dialog = dialog
            self.save = save
        }
    }

    /// Resolve the chosen `GFile` to a string: prefer the local path, fall back
    /// to the URI for non-local (portal/remote) files, which `g_file_get_path`
    /// reports as `NULL`. Both C strings are owned and freed here.
    private static func resolvePath(_ file: gpointer) -> String? {
        if let p = gtk_swift_gfile_get_path(file) {
            let s: String = String(cString: p)
            g_free(UnsafeMutableRawPointer(mutating: p))
            return s
        }
        if let u = gtk_swift_gfile_get_uri(file) {
            let s: String = String(cString: u)
            g_free(UnsafeMutableRawPointer(u))
            return s
        }
        return nil
    }

    // GAsyncReadyCallback — captures nothing, so it is a valid C function
    // pointer. Unpacks the retained box, finishes the op, resolves path/URI,
    // releases the GFile and the dialog, and invokes the completion once.
    private static let trampoline: GAsyncReadyCallback = { _, result, user in
        guard let user else { return }
        let box: Box = Unmanaged<Box>.fromOpaque(user).takeRetainedValue()
        // Capture the GError so a real failure (portal refusal, a non-native
        // file GTK can't resolve, an I/O error) isn't silently reported as a
        // user cancel: *_finish signals both by returning NULL. Dismiss/cancel
        // stays a `nil` path; any other error is logged.
        var error: UnsafeMutablePointer<GError>? = nil
        let file: gpointer? = box.save
            ? gtk_swift_file_dialog_save_finish(box.dialog, result, &error)
            : gtk_swift_file_dialog_open_finish(box.dialog, result, &error)
        if let error {
            if gtk_swift_file_dialog_error_is_cancel(error) == 0 {
                let message: String = error.pointee.message.map { String(cString: $0) } ?? "unknown error"
                "GTK4FileDialog: \(message)".withCString { gtk_swift_file_dialog_log_warning($0) }
            }
            g_error_free(error)
        }
        let path: String? = file.flatMap { resolvePath($0) }
        if let file { g_object_unref(file) }
        g_object_unref(box.dialog)
        box.completion(path)
    }

    private static func present(
        save: Bool,
        title: String?,
        suggestedName: String?,
        completion: @escaping (String?) -> Void
    ) {
        // Capture the presenter's environment now: the dialog completion fires
        // asynchronously, after the button action returns and the ambient
        // environment has been restored, so an unbound completion could read
        // stale environment values or trap on an injected @Environment(_.self).
        let boundCompletion: (String?) -> Void = bindActionToCurrentEnvironment(completion)

        // If the dialog can't be created the caller is still owed a result, or
        // it waits on a completion that never fires.
        guard let dialog: gpointer = gtk_swift_file_dialog_new() else {
            boundCompletion(nil)
            return
        }
        if let title: String = title {
            title.withCString { gtk_swift_file_dialog_set_title(dialog, $0) }
        }
        if save, let suggestedName: String = suggestedName {
            suggestedName.withCString { gtk_swift_file_dialog_set_initial_name(dialog, $0) }
        }

        let user: UnsafeMutableRawPointer = Unmanaged.passRetained(
            Box(completion: boundCompletion, dialog: dialog, save: save)
        ).toOpaque()
        let parent = gtk_swift_get_active_window()

        if save {
            gtk_swift_file_dialog_save(dialog, parent, nil, trampoline, user)
        } else {
            gtk_swift_file_dialog_open(dialog, parent, nil, trampoline, user)
        }
    }
}
