#if os(iOS) && canImport(AVFoundation)
import Foundation
import AVFoundation

@MainActor
public final class AudioSessionInterruptionObserver {
    private let player: any Player
    private var tokens: [NSObjectProtocol] = []

    public init(player: any Player) {
        self.player = player
        let center = NotificationCenter.default
        tokens.append(center.addObserver(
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
        })
        // 拔耳机/断开蓝牙音箱：暂停，不外放、不自动恢复。
        tokens.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            guard let raw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: raw),
                  reason == .oldDeviceUnavailable else { return }
            Task { @MainActor [weak self] in
                await self?.player.handleRouteChangeOldDeviceUnavailable()
            }
        })
    }

    deinit {
        for token in tokens {
            NotificationCenter.default.removeObserver(token)
        }
    }
}
#endif
