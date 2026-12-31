import Observation

// Whose @Observable reads are whose (#463; GTK4: #456, Win32: #470).
//
// Swift's observation tracking merges a nested scope's reads into the scope
// around it, and has no way to suspend that. A child host built inside its
// parent's scope therefore subscribed every ancestor to the child's reads,
// and each change rebuilt them all.
//
// So a host doesn't wrap its whole build in one scope. It opens a scope only
// around its own code: evaluating a body, a ForEach's content, a binding a
// modifier reads. Between those, with no scope open, it renders children in
// the usual order, and a child host's reads reach only the child host.

/// Tracks one host's own @Observable reads during its builds, and calls
/// `onChange` when one of them changes. Needs no DOM. Main thread only.
final class WebObservationTracker {
    /// The tracker of the host being built, if any, and whether one of its
    /// scopes is open. `isEnclosed`: a scope of a host around it is open, so
    /// that one gets these reads too (a child of a primitive tracked whole).
    private static var current: (tracker: WebObservationTracker?, isOpen: Bool, isEnclosed: Bool)
        = (nil, false, false)

    private let onChange: () -> Void
    private let token = WebBuildToken()
    /// Changes with each build and at release. A scope left from an earlier
    /// build is ignored: the token ends most of them, and that end isn't a
    /// change; an enclosed scope doesn't read the token and stays.
    private var generation = 0

    init(onChange: @escaping () -> Void) { self.onChange = onChange }

    /// Run a host's build. Its own code calls `webTrackOwnReads`.
    func build<T>(_ work: () -> T) -> T {
        // A change ends only the scopes that read it. End the others of the
        // last build too: they'd pile up on the model with every rebuild,
        // and rebuild the host for properties it no longer reads.
        endScopes()
        let previous = Self.current
        Self.current = (self, false, previous.isOpen || previous.isEnclosed)
        defer { Self.current = previous }
        return work()
    }

    /// Stop tracking what the last build read.
    func endScopes() {
        generation += 1
        token.endScopes()
    }

    fileprivate static func trackOwnReads<T>(_ work: () -> T) -> T {
        guard let tracker = current.tracker, !current.isOpen else { return work() }
        current.isOpen = true
        defer { current.isOpen = false }
        return tracker.track(work)
    }

    private func track<T>(_ work: () -> T) -> T {
        let token = token
        let generation = generation
        // Inside another host's scope the token would be that host's read
        // too, and ending this host's scopes would rebuild it.
        let readsToken = !Self.current.isEnclosed
        return withObservationTracking {
            if readsToken { token.track() }
            return work()
        } onChange: { [weak self] in
            guard let self, generation == self.generation else { return }
            self.onChange()
        }
    }
}

/// Ends observation scopes, which Swift only does when something they read
/// changes: each scope reads the token, and `endScopes` changes it.
private final class WebBuildToken: Observable, @unchecked Sendable {
    private let registrar = ObservationRegistrar()
    private var value: Int { 0 }

    func track() { registrar.access(self, keyPath: \.value) }

    func endScopes() {
        registrar.withMutation(of: self, keyPath: \.value) {}
    }
}

/// Run `work`, a piece of the current host's own code, with its @Observable
/// reads tracked: a change to one rebuilds that host. Anything rendered
/// inside is tracked with it, child hosts included, so render children
/// outside.
func webTrackOwnReads<T>(_ work: () -> T) -> T {
    WebObservationTracker.trackOwnReads(work)
}

/// A primitive that reads nothing @Observable while it renders itself,
/// outside `webTrackOwnReads`: its child views render with no scope open, so
/// the child hosts among them keep their reads to themselves. A leaf that
/// only uses its stored values has it too, to save the scope.
///
/// A primitive without this is tracked as a whole. That's always safe, but
/// the parent then also rebuilds for the reads of child hosts inside it.
/// Before adding it, check `webCreateElement`: wrap every binding read and
/// every call to a closure from the app.
protocol WebRendersChildrenUntracked {}
