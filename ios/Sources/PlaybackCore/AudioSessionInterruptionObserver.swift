#if os(iOS) && canImport(AVFoundation)
import Foundation
import AVFoundation

@MainActor
public final class AudioSessionInterruptionObserver {
    private let player: any Player
    private var token: NSObjectProtocol?

    public init(player: any Player) {
        self.player = player
        token = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            switch type {
            case .began:
                Task { @MainActor [weak self] in
                    await self?.player.handleInterruptionBegan()
                }
            case .ended:
                let optionsRaw = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw)
                Task { @MainActor [weak self] in
                    await self?.player.handleInterruptionEnded(shouldResume: options.contains(.shouldResume))
                }
            @unknown default:
                break
            }
        }
    }

    deinit {
        if let token { NotificationCenter.default.removeObserver(token) }
    }
}
#endif
