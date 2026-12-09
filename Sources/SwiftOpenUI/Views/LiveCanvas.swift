import Foundation

/// A self-animating drawing canvas.
///
/// Unlike ``Canvas``, which redraws only when the owning view host rebuilds,
/// `LiveCanvas` drives its own redraw from the GTK frame clock and is an opaque
/// leaf keyed on a caller-supplied ``signature``. The backend therefore reuses
/// the one drawing widget across unrelated host rebuilds — an `@Observable`
/// change elsewhere in the window, a poll timer — and animates it by queuing
/// draws directly, never by re-evaluating the view tree. This keeps a
/// continuously updating readout (an oscilloscope, a level meter) from
/// flickering its siblings or stealing focus from an editor in the same window.
///
/// The `renderer` closure is captured once per widget creation and should read
/// its live data from a reference it closes over (snapshotted each frame), not
/// from view state. Supply a `signature` that is stable while that data source
/// is unchanged and differs when it is replaced — for example the object
/// identity of the source. A stable signature means the widget, and its captured
/// `renderer`, is reused; a changed signature recreates it so a new renderer
/// (closing over the new data source) takes over.
///
/// Only the GTK4 backend renders `LiveCanvas`; on backends without a renderer
/// conformance it produces no widget.
public struct LiveCanvas: View {
    public typealias Body = Never

    /// Opaque-leaf identity. The backend reuses the existing widget while this is
    /// unchanged and recreates it when it differs.
    public let signature: AnyHashable

    /// Target redraw rate in frames per second. The frame clock fires at the
    /// display rate (~60 Hz); draws are throttled to at most this rate.
    public let framesPerSecond: Double

    /// Draw handler, called with a fresh drawing context and the widget's size.
    public let renderer: (DrawingContext, CGSize) -> Void

    /// Create a self-animating canvas.
    ///
    /// - Parameters:
    ///   - signature: Opaque-leaf identity; stable while the data source is
    ///     unchanged, different when it is replaced.
    ///   - framesPerSecond: Maximum redraw rate. Defaults to `30`.
    ///   - renderer: Draw handler receiving a ``DrawingContext`` and the size.
    public init(
        signature: AnyHashable,
        framesPerSecond: Double = 30,
        renderer: @escaping (DrawingContext, CGSize) -> Void
    ) {
        self.signature = signature
        self.framesPerSecond = framesPerSecond
        self.renderer = renderer
    }

    public var body: Never { fatalError("LiveCanvas is a primitive view") }
}
