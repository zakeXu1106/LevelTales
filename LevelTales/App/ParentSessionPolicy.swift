struct ParentSessionPolicy {
    typealias Instant = ContinuousClock.Instant
    private var unlockedAt: Instant?
    private var backgroundedAt: Instant?

    mutating func unlock(at now: Instant) {
        unlockedAt = now
        backgroundedAt = nil
    }

    mutating func background(at now: Instant) {
        if backgroundedAt == nil { backgroundedAt = now }
    }

    mutating func resume(at now: Instant) {
        if !isOpen(at: now) { unlockedAt = nil }
        backgroundedAt = nil
    }

    func isOpen(at now: Instant) -> Bool {
        guard let unlockedAt, now < unlockedAt.advanced(by: .seconds(300)) else { return false }
        guard let backgroundedAt else { return true }
        return now < backgroundedAt.advanced(by: .seconds(60))
    }
}
