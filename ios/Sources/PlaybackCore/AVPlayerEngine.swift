#if canImport(AVFoundation)
import Foundation
import AVFoundation

@MainActor
public final class AVPlayerEngine: AudioPlaybackEngine {
    private var player: AVPlayer?
    private let readinessTimeout: TimeInterval

    public init(readinessTimeout: TimeInterval = 12) throws {
        self.readinessTimeout = max(1, readinessTimeout)
        #if os(iOS) || os(tvOS)
        try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [])
        try AVAudioSession.sharedInstance().setActive(true)
        #endif
    }

    public func play(url: URL) async throws {
        stop()
        let item = AVPlayerItem(url: url)
        let candidate = AVPlayer(playerItem: item)
        player = candidate

        do {
            let deadline = Date().addingTimeInterval(readinessTimeout)
            while item.status == .unknown {
                try Task.checkCancellation()
                guard player === candidate else { throw CancellationError() }
                guard Date() < deadline else {
                    throw AudioPlaybackEngineError.readinessTimedOut
                }
                try await Task.sleep(nanoseconds: 100_000_000)
            }

            guard player === candidate else { throw CancellationError() }
            switch item.status {
            case .readyToPlay:
                // Do not ask AVPlayer to start buffering/playing until the item is playable.
                candidate.play()
                return
            case .failed:
                let message = item.error.map { String(describing: $0) } ?? "Unknown AVPlayerItem failure"
                throw AudioPlaybackEngineError.itemFailed(message)
            case .unknown:
                throw AudioPlaybackEngineError.readinessTimedOut
            @unknown default:
                throw AudioPlaybackEngineError.itemFailed("Unsupported AVPlayerItem status")
            }
        } catch {
            discard(candidate)
            throw error
        }
    }

    private func discard(_ candidate: AVPlayer) {
        candidate.pause()
        candidate.replaceCurrentItem(with: nil)
        if player === candidate { player = nil }
    }

    public func pause() { player?.pause() }
    public func resume() { player?.play() }
    public func stop() {
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
    }
}
#endif
