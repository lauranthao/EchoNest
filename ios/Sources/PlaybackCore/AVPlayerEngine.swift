#if canImport(AVFoundation)
import Foundation
import AVFoundation

/// deinit 清理用的盒子：@MainActor 类的 deinit 不能碰隔离状态，
/// 观察者/player 镜像一份在这里，deinit 时统一拆。
private final class EngineTeardownBox: @unchecked Sendable {
    var player: AVPlayer?
    var timeObserver: Any?
    var observers: [NSObjectProtocol] = []
    var observations: [NSKeyValueObservation] = []

    /// preservePlayer: 只拆观察者，保留播放器继续出声（交给淡出任务收尾）。
    func cleanup(preservePlayer: Bool = false) {
        if let timeObserver, let player {
            player.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers = []
        for observation in observations { observation.invalidate() }
        observations = []
        if !preservePlayer {
            player?.pause()
            player?.replaceCurrentItem(with: nil)
        }
        player = nil
    }
}

@MainActor
public final class AVPlayerEngine: AudioPlaybackEngine {
    private var player: AVPlayer?
    private let readinessTimeout: TimeInterval
    private var rate: Float = 1
    private var currentToken: String?
    private let teardownBox = EngineTeardownBox()
    public var eqSettings: EQSettings = .off { didSet { eqTap.update(settings: eqSettings) } }
    public var crossfadeSeconds: Double = 0
    /// 一次性过渡淡化（智能 AutoMix 算好的秒数），下一次切歌消费。
    public var transitionFadeSeconds: Double = 0
    private var pendingFadeInSeconds: Double = 0
    /// 睡眠定时渐弱用的输出音量倍率（1=正常）。新播放器创建时套用，
    /// 恢复播放/新开播前由 AppModel 调 setOutputVolume(1) 还原。
    private var outputVolume: Float = 1
    public func setOutputVolume(_ volume: Float) {
        outputVolume = min(1, max(0, volume))
        player?.volume = outputVolume
    }
    private var awaitingTransition = false
    private let eqTap = EQTapController()
    private var fadingPlayers: [AVPlayer] = []
    private var fadeTasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var fadeInTask: Task<Void, Never>?
    private var preparedItem: AVPlayerItem?
    private var preparedURL: URL?
    private var preparedHeaders: [String: String] = [:]
    public func prepare(url: URL, headers: [String: String]) {
        guard !AudioTranscoder.needsTranscode(url: url) else { return }
        guard preparedURL != url || preparedHeaders != headers else { return }
        let asset = headers.isEmpty || url.isFileURL ? AVURLAsset(url: url)
            : AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        let item: AVPlayerItem
        item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 10
        if eqSettings.enabled { _ = eqTap.apply(to: item, settings: eqSettings) }
        preparedItem = item; preparedURL = url; preparedHeaders = headers
        Task { _ = try? await asset.load(.duration) }
    }

    public var onTimeUpdate: (@MainActor (String, Double, Double) -> Void)?
    public var onFinish: (@MainActor (String) -> Void)?
    public var onError: (@MainActor (String, String) -> Void)?
    public var onBufferingChange: (@MainActor (String, Bool) -> Void)?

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
        // 只设 category，首次真正播放时才激活会话，不抢其他 App 的音频。
        try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [])
        #endif
    }

    deinit {
        teardownBox.cleanup()
    }

    public func play(url: URL, headers: [String: String], token: String,
                     startAt: Double) async throws {
        // 系统解不了的格式直接转码；其余先直放，失败再转码兜底一次。
        if AudioTranscoder.needsTranscode(url: url) {
            let local = try await AudioTranscoder.transcode(url: url, headers: headers)
            try await playDirect(url: local, headers: [:], token: token, startAt: startAt)
            return
        }
        do {
            try await playDirect(url: url, headers: headers, token: token, startAt: startAt)
        } catch let error as AudioPlaybackEngineError {
            // 直放失败或超时（服务器对 Range 慢/不回）都走下载嗅探
            // 转码兜底，不直接报错。
            // 本地文件下载嗅探没意义（就是它自己），直接抛。
            guard !url.isFileURL else { throw error }
            // 下载嗅探真实格式：能直放的改对扩展名播；直放还失败
            // 就强制转码再试一次，不直接报错给用户。
            let local = try await AudioTranscoder.transcode(url: url, headers: headers)
            do {
                try await playDirect(url: local, headers: [:], token: token, startAt: startAt)
            } catch let retryError as AudioPlaybackEngineError {
                guard case .itemFailed = retryError else { throw retryError }
                let transcoded = try await AudioTranscoder.transcode(
                    url: url, headers: headers, forceTranscode: true)
                try await playDirect(url: transcoded, headers: [:],
                                     token: token, startAt: startAt)
            }
        }
    }

    private func playDirect(url: URL, headers: [String: String], token: String,
                            startAt: Double) async throws {
        stopInternal()
        currentToken = token
        #if os(iOS) || os(tvOS)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        let asset: AVURLAsset
        if headers.isEmpty || url.isFileURL {
            asset = AVURLAsset(url: url)
        } else {
            asset = AVURLAsset(url: url, options: [
                "AVURLAssetHTTPHeaderFieldsKey": headers
            ])
        }
        let item: AVPlayerItem
        if let preparedItem, preparedURL == url, preparedHeaders == headers {
            item = preparedItem; self.preparedItem = nil; preparedURL = nil; preparedHeaders = [:]
        } else {
            item = AVPlayerItem(asset: asset)
            item.preferredForwardBufferDuration = 10
        }
        if eqSettings.enabled { _ = eqTap.apply(to: item, settings: eqSettings) }
        let candidate = AVPlayer(playerItem: item)
        candidate.volume = outputVolume
        candidate.automaticallyWaitsToMinimizeStalling = false
        player = candidate
        teardownBox.player = candidate
        installObservers(player: candidate, item: item, token: token)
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
                // 恢复位置：出声前先 seek，不先播开头再跳。
                if startAt > 0.5 {
                    let target = duration > 0 ? min(startAt, duration) : startAt
                    await candidate.seek(
                        to: CMTime(seconds: target, preferredTimescale: 600),
                        toleranceBefore: .zero, toleranceAfter: .zero)
                    guard player === candidate else { throw CancellationError() }
                }
                let fadeIn = pendingFadeInSeconds > 0
                    ? pendingFadeInSeconds
                    : (crossfadeSeconds > 0 && !fadingPlayers.isEmpty
                       ? crossfadeSeconds : 0)
                pendingFadeInSeconds = 0
                if fadeIn > 0 {
                    candidate.volume = 0
                    candidate.playImmediately(atRate: rate)
                    let seconds = fadeIn
                    fadeInTask?.cancel()
                    fadeInTask = Task { @MainActor [weak self, weak candidate] in
                        // 等功率曲线：淡入 sin、淡出 cos，叠加响度不凹陷。
                        let steps = 40
                        for i in 1...steps {
                            if Task.isCancelled { return }
                            let t = Double(i) / Double(steps)
                            candidate?.volume = Float(sin(t * .pi / 2)) * (self?.outputVolume ?? 1)
                            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000 / Double(steps)))
                        }
                        if !Task.isCancelled, self?.player === candidate {
                            candidate?.volume = self?.outputVolume ?? 1
                        }
                    }
                } else {
                    candidate.playImmediately(atRate: rate)
                }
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

    private func installObservers(player candidate: AVPlayer, item: AVPlayerItem,
                                  token: String) {
        let timeObserver = candidate.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.currentToken == token,
                      self.player === candidate else { return }
                self.emitTime()
            }
        }
        teardownBox.timeObserver = timeObserver

        let center = NotificationCenter.default
        teardownBox.observers.append(center.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.currentToken == token,
                      self.player?.currentItem === item else { return }
                self.onFinish?(token)
            }
        })
        // 播放中途失败/停滞也要透传，不能假装还在播。
        teardownBox.observers.append(center.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main
        ) { [weak self] notification in
            let message = (notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey]
                as? Error).map { String(describing: $0) } ?? "播放失败"
            Task { @MainActor in
                guard let self, self.currentToken == token,
                      self.player?.currentItem === item else { return }
                self.onError?(token, message)
            }
        })
        teardownBox.observers.append(center.addObserver(
            forName: .AVPlayerItemPlaybackStalled, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.currentToken == token,
                      self.player?.currentItem === item else { return }
                self.onBufferingChange?(token, true)
            }
        })
        teardownBox.observations.append(
            item.observe(\.isPlaybackLikelyToKeepUp, options: [.new]) { [weak self] item, _ in
                Task { @MainActor in
                    guard let self, self.currentToken == token,
                          self.player?.currentItem === item else { return }
                    self.onBufferingChange?(token, !item.isPlaybackLikelyToKeepUp)
                }
            })
        teardownBox.observations.append(
            item.observe(\.status, options: [.new]) { [weak self] item, _ in
                guard item.status == .failed else { return }
                let message = item.error.map { String(describing: $0) } ?? "播放失败"
                Task { @MainActor in
                    guard let self, self.currentToken == token,
                          self.player?.currentItem === item else { return }
                    self.onError?(token, message)
                }
            })
    }

    private func emitTime() {
        guard let currentToken else { return }
        onTimeUpdate?(currentToken, currentTime, duration)
    }

    private func discard(_ candidate: AVPlayer) {
        candidate.pause()
        candidate.replaceCurrentItem(with: nil)
        if player === candidate {
            teardownBox.cleanup()
            player = nil
            currentToken = nil
        }
    }

    @discardableResult
    public func pause() -> Bool {
        guard let player, player.currentItem != nil else { return false }
        player.pause()
        emitTime()
        return true
    }

    @discardableResult
    public func resume() -> Bool {
        guard let player, let item = player.currentItem,
              item.status != .failed else { return false }
        #if os(iOS) || os(tvOS)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        player.playImmediately(atRate: rate)
        return true
    }

    public func setRate(_ newRate: Float) {
        rate = min(2, max(0.5, newRate))
        if let player, player.timeControlStatus == .playing { player.rate = rate }
    }

    public func seek(to seconds: Double) async {
        guard let player else { return }
        var target = max(0, seconds.isFinite ? seconds : 0)
        if duration > 0 { target = min(target, duration) }
        await player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                          toleranceBefore: .zero, toleranceAfter: .zero)
        emitTime()
    }

    /// 下一首淡入（上一首是系统播放器、这边只有淡入能控时用）。
    public func fadeInNext(seconds: Double) {
        pendingFadeInSeconds = max(0, seconds)
    }

    /// 当前歌立刻开始等功率淡出（下一首是系统播放器时用），
    /// 淡完自己停，不等新歌。
    public func fadeOutCurrent(seconds: Double) {
        guard seconds > 0, let old = player,
              old.timeControlStatus == .playing else { return }
        awaitingTransition = false
        transitionFadeSeconds = 0
        startFadeOut(old, seconds: seconds)
        // 只拆观察者，不 pause/清 item：旧歌还要淡出。
        teardownBox.cleanup(preservePlayer: true)
        player = nil
        currentToken = nil
    }

    /// 用户明确停止：取消待过渡，连淡出中的一起停。
    /// 注意不能走 stop()：交叉淡化开启时它会保留正在播的旧歌。
    public func cancelTransitionAndStop() {
        stopImmediately()
    }

    private func startFadeOut(_ old: AVPlayer, seconds: Double) {
        fadingPlayers.append(old)
        let key = ObjectIdentifier(old)
        fadeTasks[key]?.cancel()
        fadeTasks[key] = Task { @MainActor [weak self, weak old] in
            let steps = 40
            for i in 1...steps {
                if Task.isCancelled { return }
                let t = Double(i) / Double(steps)
                old?.volume = Float(cos(t * .pi / 2))
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000 / Double(steps)))
            }
            if Task.isCancelled { return }
            old?.pause(); old?.replaceCurrentItem(with: nil)
            self?.fadingPlayers.removeAll { $0 === old }
            self?.fadeTasks[key] = nil
        }
    }

    public func stop() {
        // 过渡切歌时协调器会先 stop 再取下一首直链：这时不能掐掉
        // 正在播的旧歌（以前交叉淡化就是这么被掐没的），先留着
        // 全音量播，等新歌真正出声那一刻再等功率淡出。
        if (transitionFadeSeconds > 0 || crossfadeSeconds > 0),
           let player, player.timeControlStatus == .playing {
            awaitingTransition = true
            return
        }
        stopImmediately()
    }

    /// 硬停：取消所有淡化任务、停掉（含正在淡出的）全部播放器，
    /// 清空过渡状态并释放音频会话。
    public func stopImmediately() {
        fadeInTask?.cancel(); fadeInTask = nil
        for task in fadeTasks.values { task.cancel() }
        fadeTasks.removeAll()
        for old in fadingPlayers {
            old.pause()
            old.replaceCurrentItem(with: nil)
        }
        fadingPlayers.removeAll()
        pendingFadeInSeconds = 0
        transitionFadeSeconds = 0
        awaitingTransition = false
        teardownBox.cleanup()
        player = nil
        currentToken = nil
        #if os(iOS) || os(tvOS)
        // 释放音频会话，让其他 App 恢复。
        try? AVAudioSession.sharedInstance().setActive(
            false, options: [.notifyOthersOnDeactivation])
        #endif
    }

    private func stopInternal() {
        // 旧的一次性淡入任务（若有）随这次切歌作废，不能继续改旧播放器音量。
        fadeInTask?.cancel(); fadeInTask = nil
        let fade = transitionFadeSeconds > 0
            ? transitionFadeSeconds : crossfadeSeconds
        if fade > 0, let old = player,
           old.timeControlStatus == .playing {
            startFadeOut(old, seconds: fade)
            pendingFadeInSeconds = fade
            // 新播放器音量渐入在 play 里处理；旧观察者拆掉，
            // 但播放器本体保留淡出（preservePlayer 不会 pause/清 item）。
            teardownBox.cleanup(preservePlayer: true)
        } else {
            teardownBox.cleanup()
        }
        transitionFadeSeconds = 0
        awaitingTransition = false
        player = nil
        currentToken = nil
    }
}
#endif
