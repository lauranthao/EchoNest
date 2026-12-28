#if canImport(AVFoundation)
import Foundation
import AVFoundation

@MainActor
public final class AVPlayerEngine: AudioPlaybackEngine {
    private var player: AVPlayer?
    private let readinessTimeout: TimeInterval
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var bufferObservation: NSKeyValueObservation?
    private var rate: Float = 1

    public var onTimeUpdate: (@MainActor (Double, Double) -> Void)?
    public var onFinish: (@MainActor () -> Void)?
    public var onBufferingChange: (@MainActor (Bool) -> Void)?

    public var currentTime: Double {
        let t = player?.currentTime().seconds ?? 0
        return t.isFinite ? max(0, t) : 0
    }
    public var duration: Double {
        let d = player?.currentItem?.duration.seconds ?? 0
        return d.isFinite && d > 0 ? d : 0
    }

    public init(readinessTimeout: TimeInterval = 12) throws {
        self.readinessTimeout = max(1, readinessTimeout)
        #if os(iOS) || os(tvOS)
        try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [])
        try AVAudioSession.sharedInstance().setActive(true)
        #endif
    }

    public func play(url: URL) async throws { try await play(url: url, headers: [:]) }

    public func play(url: URL, headers: [String: String]) async throws {
        stop()
        #if os(iOS) || os(tvOS)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        let asset: AVURLAsset
        if headers.isEmpty {
            asset = AVURLAsset(url: url)
        } else {
            asset = AVURLAsset(url: url, options: [
                "AVURLAssetHTTPHeaderFieldsKey": headers
            ])
        }
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 10
        let candidate = AVPlayer(playerItem: item)
        candidate.automaticallyWaitsToMinimizeStalling = false
        player = candidate
        installObservers(player: candidate, item: item)
        do {
            let deadline = Date().addingTimeInterval(readinessTimeout)
            while item.status == .unknown {
                try Task.checkCancellation()
                guard player === candidate else { throw CancellationError() }
                guard Date() < deadline else { throw AudioPlaybackEngineError.readinessTimedOut }
                try await Task.sleep(nanoseconds: 80_000_000)
            }
            guard player === candidate else { throw CancellationError() }
            switch item.status {
            case .readyToPlay:
                candidate.playImmediately(atRate: rate)
                emitTime()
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

    private func installObservers(player candidate: AVPlayer, item: AVPlayerItem) {
        timeObserver = candidate.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.emitTime() }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.player?.currentItem === item else { return }
                self.onFinish?()
            }
        }
        bufferObservation = item.observe(\.isPlaybackLikelyToKeepUp, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in self?.onBufferingChange?(!item.isPlaybackLikelyToKeepUp) }
        }
    }

    private func emitTime() { onTimeUpdate?(currentTime, duration) }

    private func discard(_ candidate: AVPlayer) {
        candidate.pause()
        candidate.replaceCurrentItem(with: nil)
        if player === candidate { teardownObservers(); player = nil }
    }

    private func teardownObservers() {
        if let timeObserver, let player { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        bufferObservation?.invalidate(); bufferObservation = nil
    }

    public func pause() { player?.pause(); emitTime() }
    public func resume() {
        #if os(iOS) || os(tvOS)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        player?.playImmediately(atRate: rate)
    }
    public func setRate(_ newRate: Float) {
        rate = min(2, max(0.5, newRate))
        if let player, player.timeControlStatus == .playing { player.rate = rate }
    }
    public func seek(to seconds: Double) async {
        guard let player else { return }
        let target = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        await player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        emitTime()
    }
    public func stop() {
        teardownObservers()
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
    }
}
#endif
