#if canImport(AVFoundation)
import Foundation
import AVFoundation

@MainActor
public final class AVPlayerEngine: AudioPlaybackEngine {
    private var player: AVPlayer?

    public init() throws {
        #if os(iOS) || os(tvOS)
        try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [])
        try AVAudioSession.sharedInstance().setActive(true)
        #endif
    }

    public func play(url: URL) throws {
        player?.pause()
        player = AVPlayer(url: url)
        player?.play()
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
