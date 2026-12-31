/// SwiftUI's `.interactiveDismissDisabled(_:)`: the user can't close the sheet
/// or popover that shows this view, with Escape or a click outside. The app
/// still can: `isPresented`, `dismiss()`, and a `.cancelAction` button work.
///
/// As measured in SwiftUI (macOS 27.3.1):
/// - It works from anywhere in the presented content, and may change while
///   that is shown. On the view that presents, it does nothing.
/// - Where a presentation's content has several, the first decides: the
///   outermost, then in the order of the views. `false` counts too.
/// - One in a sheet inside a sheet is about the inner one only.
///
/// A backend that doesn't draw this view shows its content, and lets the
/// user close the presentation.
public struct InteractiveDismissDisabledView<Content: View>: View {
    public let content: Content
    public let isDisabled: Bool

    public var body: some View { content }
}

extension View {
    /// Prevents the user from closing the sheet or popover this view is in.
    public func interactiveDismissDisabled(_ isDisabled: Bool = true) -> InteractiveDismissDisabledView<Self> {
        InteractiveDismissDisabledView(content: self, isDisabled: isDisabled)
    }
}

/// Over a list, on each of its views: they stay the container's own.
extension InteractiveDismissDisabledView: _DistributableStyleView {
    public var _styledContent: any View { content }
    public func _styled(_ child: any View) -> any View {
        func wrap<C: View>(_ c: C) -> any View { c.interactiveDismissDisabled(isDisabled) }
        return wrap(child)
    }
}
