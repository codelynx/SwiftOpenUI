/// View identity across renders, and the render-pass boundary.
///
/// RFC `docs/proposals/child-state-reconciliation.md` (sections 1 and 3)
/// and `docs/proposals/rebuild-appearance-and-expansion.md` (step 1).
///
/// A view's identity is its path in its host's view tree plus its type.
/// The path records structure, not a running count:
/// - the statement or tuple position inside a container (`.child`);
/// - which `if`/`else` or `switch` branch was taken (`.branch`);
/// - the `ForEach` element id (`.element`);
/// - an explicit `.id(_:)` (`.explicit`).
/// So a sibling that an `if` shows or hides doesn't change the identity of
/// the views around it, and reordered `ForEach` rows keep theirs.
///
/// Backends build the path while rendering: `withViewPathComponent` around
/// each child they render, and `identifiedChildren(of:)` instead of
/// `children` to get each child's path. A host brackets a full structural
/// rebuild of its body with `ViewPassRecorder.beginPass()` / `endPass()`.
/// A narrow in-place update is not a pass and calls neither.
///
/// Render thread only, like the dependency-tracking stack.

// MARK: - Path

/// One step in a view's path.
public enum ViewPathComponent: Hashable, CustomStringConvertible {
    /// Position among a container's statements or tuple elements.
    case child(Int)
    /// The branch taken: 0 for `if` (and `if` without `else`), 1 for `else`.
    case branch(Int)
    /// A `ForEach` element, by its id.
    case element(AnyHashable)
    /// An explicit `.id(_:)`.
    case explicit(AnyHashable)

    public var description: String {
        switch self {
        case .child(let i): return "\(i)"
        case .branch(let b): return "?\(b)"
        case .element(let id): return "[\(id)]"
        case .explicit(let id): return "#\(id)"
        }
    }
}

/// A view's position in its host's view tree.
public struct ViewPath: Hashable, CustomStringConvertible {
    public private(set) var components: [ViewPathComponent]

    public init(_ components: [ViewPathComponent] = []) {
        self.components = components
    }

    public static let root = ViewPath()

    public func appending(_ component: ViewPathComponent) -> ViewPath {
        ViewPath(components + [component])
    }

    public static func + (lhs: ViewPath, rhs: ViewPath) -> ViewPath {
        ViewPath(lhs.components + rhs.components)
    }

    /// True when `prefix` is this path or one of its ancestors.
    public func hasPrefix(_ prefix: ViewPath) -> Bool {
        components.starts(with: prefix.components)
    }

    public var description: String {
        "/" + components.map(\.description).joined(separator: "/")
    }
}

/// A view's identity within its host: its path plus its type. A different
/// type at the same path is a different view.
public struct ViewIdentity: Hashable, CustomStringConvertible {
    public let path: ViewPath
    public let type: ObjectIdentifier
    private let typeName: String

    public init(path: ViewPath, type: Any.Type) {
        self.path = path
        self.type = ObjectIdentifier(type)
        self.typeName = String(describing: type)
    }

    public static func == (lhs: ViewIdentity, rhs: ViewIdentity) -> Bool {
        lhs.path == rhs.path && lhs.type == rhs.type
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(path)
        hasher.combine(type)
    }

    public var description: String { "\(path) \(typeName)" }
}

// MARK: - Path scopes

/// One scope per host pass in progress; the innermost is last. Each holds
/// the path from that host's root to the view being rendered.
private var _viewPathScopes: [[ViewPathComponent]] = []

/// Run `body` with `component` appended to the current path. Outside a
/// pass this only runs `body`, so backends can call it unconditionally.
public func withViewPathComponent<R>(_ component: ViewPathComponent, _ body: () throws -> R) rethrows -> R {
    guard !_viewPathScopes.isEmpty else { return try body() }
    let depth = _viewPathScopes.count
    _viewPathScopes[depth - 1].append(component)
    defer {
        // The scope is still there unless a nested pass was left open.
        if _viewPathScopes.count >= depth {
            _viewPathScopes[depth - 1].removeLast()
        }
    }
    return try body()
}

/// Run `body` with each component of `path` appended in turn.
public func withViewPath<R>(_ path: ViewPath, _ body: () throws -> R) rethrows -> R {
    func step(_ i: Int) throws -> R {
        guard i < path.components.count else { return try body() }
        return try withViewPathComponent(path.components[i]) { try step(i + 1) }
    }
    return try step(0)
}

/// The path of the view being rendered, relative to the innermost host
/// pass in progress. Empty outside a pass.
public var currentViewPath: ViewPath {
    ViewPath(_viewPathScopes.last ?? [])
}

// MARK: - Render pass

/// What changed between a host's last two passes.
public struct ViewPassResult: Equatable {
    /// Recorded in this pass, not present in the previous one.
    public var appeared: Set<ViewIdentity> = []
    /// Present in the previous pass, neither recorded nor pinned in this one.
    public var disappeared: Set<ViewIdentity> = []
    /// Everything present after this pass: recorded or pinned.
    public var present: Set<ViewIdentity> = []
    /// Recorded more than once in this pass. Two views claim the same
    /// identity, so a consumer must not restore or attribute anything to
    /// it (RFC #37: skip, never misattribute). They still count as present.
    public var collisions: Set<ViewIdentity> = []
}

/// Records the identities a host renders during one full structural
/// rebuild of its body (a pass), and compares them with the previous pass.
///
/// - `beginPass()` before evaluating the body; it opens a fresh path scope,
///   so paths are relative to this host.
/// - `record(_:)` for each view whose identity matters (a stateful child,
///   an `onAppear`, a restorable widget), while the backend renders it.
/// - `pinSubtree(_:)` for children that stay alive without being rendered
///   (an unselected tab, a pushed page, lazy rows out of range).
/// - `endPass()` after the body's native tree is built.
///
/// A narrow in-place update is not a pass: don't call any of these, and
/// `lastPass` stays as it was.
public final class ViewPassRecorder {
    /// The identities present after the last completed pass.
    public private(set) var lastPass: Set<ViewIdentity> = []

    private var recorded: [ViewIdentity: Int]?
    private var pinnedPrefixes: [ViewPath] = []
    private var scopeDepth = 0

    public init() {}

    public var isInPass: Bool { recorded != nil }

    /// Start a pass. A pass already in progress is abandoned.
    public func beginPass() {
        if isInPass { cancelPass() }
        recorded = [:]
        pinnedPrefixes = []
        _viewPathScopes.append([])
        scopeDepth = _viewPathScopes.count
    }

    /// Record a view of `type` at the current path. Returns its identity,
    /// or nil outside this host's pass or while a nested host's pass is in
    /// progress (that view belongs to the nested host).
    @discardableResult
    public func record(_ type: Any.Type) -> ViewIdentity? {
        guard recorded != nil, _viewPathScopes.count == scopeDepth else { return nil }
        let identity = ViewIdentity(path: currentViewPath, type: type)
        recorded![identity, default: 0] += 1
        return identity
    }

    /// How many times `identity` was recorded in the current pass (0
    /// outside one). More than 1 means two views claim it.
    public func timesRecorded(_ identity: ViewIdentity) -> Int {
        recorded?[identity] ?? 0
    }

    /// Keep every identity from the previous pass under `prefix` (relative
    /// to this host), though this pass doesn't render it.
    public func pinSubtree(_ prefix: ViewPath) {
        guard isInPass else { return }
        pinnedPrefixes.append(prefix)
    }

    /// Finish the pass, compare it with the previous one, and make it the
    /// new `lastPass`.
    @discardableResult
    public func endPass() -> ViewPassResult {
        guard let recorded else { return ViewPassResult(present: lastPass) }
        closeScope()
        self.recorded = nil

        var result = ViewPassResult()
        result.present = Set(recorded.keys)
        result.collisions = Set(recorded.filter { $0.value > 1 }.keys)
        for identity in lastPass where !result.present.contains(identity) {
            if pinnedPrefixes.contains(where: { identity.path.hasPrefix($0) }) {
                result.present.insert(identity)
            }
        }
        result.appeared = Set(recorded.keys).subtracting(lastPass)
        result.disappeared = lastPass.subtracting(result.present)
        lastPass = result.present
        pinnedPrefixes = []
        return result
    }

    /// Abandon the pass without changing `lastPass` (the body evaluation
    /// was skipped or failed).
    public func cancelPass() {
        guard recorded != nil else { return }
        closeScope()
        recorded = nil
        pinnedPrefixes = []
    }

    private func closeScope() {
        // Normally this pass's scope is the innermost. If a nested pass was
        // left open, close it too rather than leak its path into ours.
        if _viewPathScopes.count >= scopeDepth {
            _viewPathScopes.removeSubrange((scopeDepth - 1)...)
        }
    }
}
