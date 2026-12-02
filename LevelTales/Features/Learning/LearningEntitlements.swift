struct LearningEntitlementState {
    struct Entry {
        enum Ownership {
            case purchased
            case familyShared
            case unsupported
        }

        let id: UInt64
        let isRevoked: Bool
        let ownership: Ownership
    }

    private var active = Set<UInt64>()
    private var revoked = Set<UInt64>()

    var isUnlocked: Bool { !active.isEmpty }

    mutating func apply(_ entry: Entry, familySharingAllowed: Bool) {
        if entry.isRevoked {
            revoked.insert(entry.id)
            active.remove(entry.id)
            return
        }

        let allowed = entry.ownership == .purchased || (familySharingAllowed && entry.ownership == .familyShared)
        guard allowed, !revoked.contains(entry.id) else { return }
        active.insert(entry.id)
    }

    mutating func replace(with entries: [Entry], familySharingAllowed: Bool) {
        active.removeAll()
        for entry in entries {
            apply(entry, familySharingAllowed: familySharingAllowed)
        }
    }
}
