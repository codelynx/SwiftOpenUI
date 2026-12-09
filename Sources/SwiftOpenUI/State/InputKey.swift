/// Which input a native control is, across its host's rebuilds (#291,
/// docs/proposals/focus-restore-by-identity.md): the lifecycle whose pass
/// rendered it, and its identity in that pass.
///
/// Lifecycles (a host, a stateful child, a lazy row) outlive their
/// parents' rebuilds, so a backend that keys its inputs this way finds the
/// focused one again after a rebuild by the view it belongs to, not by its
/// position among similar controls.
public struct InputKey {
    /// Held weakly: a key whose lifecycle is gone matches nothing, even if
    /// a new lifecycle reuses its address.
    public private(set) weak var owner: AnyObject?
    public let identity: ViewIdentity

    public init(owner: AnyObject, identity: ViewIdentity) {
        self.owner = owner
        self.identity = identity
    }

    /// The same input: the same live lifecycle, the same identity.
    public func matches(_ other: InputKey) -> Bool {
        guard let owner, let otherOwner = other.owner else { return false }
        return owner === otherOwner && identity == other.identity
    }
}
