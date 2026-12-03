struct SleepPlaybackState {
    static let fadeSeconds = 10.0

    static func fadeVolume(remaining: Double) -> Float {
        Float(min(1, max(0, remaining / fadeSeconds)))
    }
    enum Status: Equatable { case stopped, playing, paused }
    enum PageEnd: Equatable { case ignore, stop, advance(to: Int), finish }

    private(set) var status: Status = .stopped
    private(set) var interrupted = false

    mutating func start() -> Bool {
        guard !interrupted, status != .playing else { return false }
        status = .playing
        return true
    }

    mutating func pause() {
        if status == .playing { status = .paused }
    }

    mutating func stop() { status = .stopped }

    mutating func interruptionBegan() {
        interrupted = true
        pause()
    }

    mutating func interruptionEnded() {
        interrupted = false
    }

    func pageEnd(completed: Int, current: Int, pageCount: Int, advances: Bool) -> PageEnd {
        guard status == .playing, completed == current, current >= 0, current < pageCount else { return .ignore }
        guard advances else { return .stop }
        return current == pageCount - 1 ? .finish : .advance(to: current + 1)
    }

    static func adjacentPage(_ delta: Int, current: Int, pageCount: Int) -> Int? {
        guard delta == -1 || delta == 1, current >= 0, current < pageCount else { return nil }
        let next = current + delta
        return (0..<pageCount).contains(next) ? next : nil
    }
}
