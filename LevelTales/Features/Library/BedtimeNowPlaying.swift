import MediaPlayer
import UIKit

/// Owns only the targets this reader registers. An inactive reader leaves the shared command center alone.
@MainActor
final class BedtimeNowPlaying {
    private let commands = MPRemoteCommandCenter.shared()
    private var targets: [(MPRemoteCommand, Any)] = []
    private var cover: MPMediaItemArtwork?
    private var lastUpdate = Date.distantPast
    var isConnected: Bool { !targets.isEmpty }

    func connect(artwork: UIImage?, play: @escaping @MainActor @Sendable () -> Void,
                 pause: @escaping @MainActor @Sendable () -> Void,
                 toggle: @escaping @MainActor @Sendable () -> Void,
                 previous: @escaping @MainActor @Sendable () -> Void,
                 next: @escaping @MainActor @Sendable () -> Void) {
        disconnect()
        if let artwork {
            let handler = Self.artworkHandler(SendableArtwork(image: artwork))
            cover = MPMediaItemArtwork(boundsSize: artwork.size, requestHandler: handler)
        }
        register(commands.playCommand, action: play)
        register(commands.pauseCommand, action: pause)
        register(commands.togglePlayPauseCommand, action: toggle)
        register(commands.previousTrackCommand, action: previous)
        register(commands.nextTrackCommand, action: next)
    }

    private struct SendableArtwork: @unchecked Sendable {
        // UIImage is immutable and the handler never draws or mutates it.
        let image: UIImage
    }

    // MediaPlayer may request artwork or deliver commands from its own queue.
    private nonisolated static func artworkHandler(_ artwork: SendableArtwork) -> @Sendable (CGSize) -> UIImage {
        { _ in artwork.image }
    }

    private nonisolated static func commandHandler(
        _ action: @escaping @MainActor @Sendable () -> Void
    ) -> @Sendable (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        { _ in
            Task { @MainActor in action() }
            return .success
        }
    }

    func update(title: String, page: Int, pageCount: Int, elapsed: Double, duration: Double?,
                playing: Bool, interrupted: Bool, force: Bool = false, rate: Double = 1) {
        guard !targets.isEmpty else { return }
        let now = Date.now
        guard force || now.timeIntervalSince(lastUpdate) >= 1 else { return }
        lastUpdate = now
        commands.playCommand.isEnabled = !playing && !interrupted
        commands.pauseCommand.isEnabled = playing
        commands.togglePlayPauseCommand.isEnabled = !interrupted
        commands.previousTrackCommand.isEnabled = page > 0
        commands.nextTrackCommand.isEnabled = page + 1 < pageCount

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: "第 \(page + 1) 页 / 共 \(pageCount) 页",
            MPNowPlayingInfoPropertyPlaybackQueueIndex: page,
            MPNowPlayingInfoPropertyPlaybackQueueCount: pageCount,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? rate : 0.0
        ]
        if let duration, duration.isFinite, duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = min(max(0, elapsed), duration)
        }
        if let cover { info[MPMediaItemPropertyArtwork] = cover }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    func disconnect() {
        guard !targets.isEmpty else { return }
        for (command, token) in targets {
            command.removeTarget(token)
            command.isEnabled = false
        }
        targets = []
        cover = nil
        lastUpdate = .distantPast
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func register(_ command: MPRemoteCommand, action: @escaping @MainActor @Sendable () -> Void) {
        let handler = Self.commandHandler(action)
        let token = command.addTarget(handler: handler)
        targets.append((command, token))
    }
}
