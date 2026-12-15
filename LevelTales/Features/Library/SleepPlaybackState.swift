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

enum ReadAlongNarrationRecovery {
    static func requestedEdition(explicit: String?, hasReadingPosition: Bool, previous: String?, preferred: String?) -> String? {
        if let explicit { return explicit }
        if hasReadingPosition { return previous ?? "device" }
        return preferred ?? previous
    }

    static func sentenceToResume(highlighted: Int?, pending: Int?) -> Int? {
        highlighted ?? pending
    }

    static func message(sentence: Int?) -> String {
        if sentence != nil {
            return "家庭旁白暂时不可用，已保留本页。重试，或选择其他旁白；没有可用的句子时间轴时从本页开头播放。"
        }
        return "家庭旁白暂时不可用，已保留本页。可以重试，或选择其他旁白从本页开头播放。"
    }
}

/// Missing assets and an invalid family edition both need an explicit choice.
enum ReadAlongTransportAction {
    case cancel, pause, chooseAlternative, retry, temporary, play

    static func resolve(active: Bool, preparing: Bool, blocked: Bool, retryable: Bool,
                        needsDeviceConsent: Bool) -> Self {
        if active { return preparing ? .cancel : .pause }
        if blocked { return .chooseAlternative }
        if retryable { return .retry }
        return needsDeviceConsent ? .temporary : .play
    }
}
