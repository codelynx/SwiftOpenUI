import WinSDK
import CWin32
import CWin32Bridge
import SwiftOpenUI

/// What an open sheet, cover or popover shows. It has a host of its own and
/// follows its presenting view: each rebuild of that view hands over the new
/// content, which the host rebuilds, in place where that's enough, keeping
/// the state of the views in it. It used to keep the values it was opened
/// with. As GTK4's `GTKPresentedContent` (#495).
final class Win32PresentedContent {
    private(set) var view: any View
    /// `dismiss()` in the content; nil leaves the presenting view's.
    var dismiss: DismissAction?
    private var environment: EnvironmentValues
    /// Held by its container, whose build closure holds this.
    private weak var host: Win32ViewHost?
    /// The host the presenting view is in.
    private weak var presenter: Win32ViewHost?

    /// In the presenting view's render.
    init(_ view: any View) {
        self.view = view
        environment = getCurrentEnvironment()
        presenter = Win32ViewHost.current
    }

    /// The presenting view was rebuilt, with this content.
    func update(_ view: any View) {
        self.view = view
        environment = getCurrentEnvironment()
        presenter = Win32ViewHost.current
        host?.presenter = presenter
        host?.contentReplaced(environment: contentEnvironment)
    }

    private var contentEnvironment: EnvironmentValues {
        var result = environment
        if let dismiss { result.dismiss = dismiss }
        return result
    }

    /// Build the content, once: the host's container, in `context.parent`.
    func makeWindow(in context: RenderContext) -> HWND {
        let host = Win32ViewHost(
            context: context,
            buildBody: { [self] ctx in winRenderAnyView(view, in: ctx) },
            describeBody: { [self] in winDescribeAnyView(view) },
            lifecycle: nil
        )
        let previous = getCurrentEnvironment()
        setCurrentEnvironment(contentEnvironment)
        defer { setCurrentEnvironment(previous) }
        host.captureEnvironment()
        host.captureAnimation()
        host.installEffectiveEnvironment()
        let containerContext = RenderContext(parent: host.container, hInstance: context.hInstance)
        beginDependencyTracking()
        let child = host.buildBodyWithTracking(containerContext)
        if let tracking = endDependencyTracking() {
            host.lastReadSet = tracking.readSet
            host.lastInputSnapshot = tracking.snapshots
        }
        if let child { host.addChild(child) }
        // State the presenting view owns, read here through a binding,
        // rebuilds this host too.
        host.presenter = presenter
        self.host = host
        return host.container
    }
}
