import Foundation

public enum AudioPlaybackEngineError: Error, Equatable {
    case itemFailed(String)
    case readinessTimedOut
}

@MainActor
public protocol AudioPlaybackEngine: AnyObject {
    /// Returns only after the underlying player item is ready to begin playback.
    /// startAt > 0 时先 seek 到该位置再出声（恢复播放用）。
    /// token 是这次播放的身份，onFinish/onError/onBufferingChange/
    /// onTimeUpdate 都带 token 回调，旧歌的回调不会串到新歌。
    func play(url: URL, headers: [String: String], token: String,
              startAt: Double) async throws
    /// 返回是否真的暂停/恢复了（没有可播 item 时 false），调用方
    /// 按实际结果回写状态，不假装已暂停。
    @discardableResult func pause() -> Bool
    @discardableResult func resume() -> Bool
    func stop()
    func seek(to seconds: Double) async
    var currentTime: Double { get }
    var duration: Double { get }
    var onTimeUpdate: (@MainActor (String, Double, Double) -> Void)? { get set }
    var onFinish: (@MainActor (String) -> Void)? { get set }
    var onError: (@MainActor (String, String) -> Void)? { get set }
    var onBufferingChange: (@MainActor (String, Bool) -> Void)? { get set }
}

public extension AudioPlaybackEngine {
    func play(url: URL, headers: [String: String], token: String,
              startAt: Double) async throws {
        try await play(url: url)
    }
    func play(url: URL) async throws {}
    func play(url: URL, headers: [String: String]) async throws {
        try await play(url: url)
    }
    func seek(to seconds: Double) async {}
    var currentTime: Double { 0 }
    var duration: Double { 0 }
    var onTimeUpdate: (@MainActor (String, Double, Double) -> Void)? {
        get { nil } set {}
    }
    var onFinish: (@MainActor (String) -> Void)? {
        get { nil } set {}
    }
    var onError: (@MainActor (String, String) -> Void)? {
        get { nil } set {}
    }
    var onBufferingChange: (@MainActor (String, Bool) -> Void)? {
        get { nil } set {}
    }
}

public protocol Player: Sendable {
    func play(_ track: Track, token: String, startAt: Double) async throws
    @discardableResult func pause() async -> Bool
    @discardableResult func resume() async -> Bool
    func stop() async
    func handleInterruptionBegan() async
    func handleInterruptionEnded(shouldResume: Bool) async
    func handleRouteChangeOldDeviceUnavailable() async
    func seek(to seconds: Double) async
    /// 播放自然结束：必须带 trackID+token 校验是当前歌才生效。
    func markFinished(trackID: String, token: String) async
    func markFailed(trackID: String, token: String) async
}

public extension Player {
    func play(_ track: Track) async throws {
        try await play(track, token: UUID().uuidString, startAt: 0)
    }
}

/// 播放协调器是单例：账号增删只 updateSources 换源表，不换协调器，
/// 正在播的歌不会因为加/删账号假暂停或状态丢失。
public actor PlaybackCoordinator: Player {
    public private(set) var stateMachine = PlaybackStateMachine()

    private var sources: [String: any MusicSource]
    private let engine: any AudioPlaybackEngine
    private let audioCache: AudioCache?
    private var activeAttempt = UUID()
    private var currentTrackID: String?
    private var currentToken: String?
    private var resumeAfterInterruption = false

    public init(sources: [any MusicSource], engine: any AudioPlaybackEngine,
                audioCache: AudioCache? = nil) {
        self.sources = Dictionary(sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.engine = engine
        self.audioCache = audioCache
    }

    /// 只更新源表，播放状态/引擎不动。
    public func updateSources(_ newSources: [any MusicSource]) {
        sources = Dictionary(newSources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    public func play(_ track: Track, token: String, startAt: Double) async throws {
        let attempt = UUID()
        activeAttempt = attempt
        currentTrackID = track.id
        currentToken = token
        resumeAfterInterruption = false
        stateMachine.force(.preparing(trackID: track.id))
        await engine.stop()
        guard activeAttempt == attempt else { throw CancellationError() }

        do {
            if let format = Self.unplayableFormat(for: track) {
                throw MusicSourceError.unsupportedFormat(format)
            }
            do {
                try await attemptOnce(track, token: token,
                                      startAt: startAt, attempt: attempt,
                                      allowCache: true)
            } catch let error as AudioPlaybackEngineError
                where track.sourceID != "local" {
                // 云盘/服务器直链会过期、缓存文件也可能坏：删缓存、
                // 重新取一条新直链自动再试一次，不让用户手动重播。
                guard activeAttempt == attempt else { throw error }
                await audioCache?.delete(track)
                await engine.stop()
                guard activeAttempt == attempt else {
                    throw CancellationError()
                }
                try await attemptOnce(track, token: token,
                                      startAt: startAt, attempt: attempt,
                                      allowCache: false)
            }
        } catch {
            // 已被新一次播放/stop 取代：不碰引擎（那是新歌的），直接抛。
            guard activeAttempt == attempt else { throw error }
            await engine.stop()
            let failure: PlaybackFailure
            if error is CancellationError {
                failure = .cancelled
            } else if error is AudioPlaybackEngineError {
                failure = .invalidAudioResponse
            } else {
                failure = .resolveFailed
            }
            stateMachine.force(.failed(trackID: track.id, reason: failure))
            throw error
        }
    }

    /// 系统播放器解不了的格式：扫描时 ogg/opus 会进曲库（本地导入有
    /// 探活转码，云盘没有），点开才失败。先按文件名认出来报格式名，
    /// 不再笼统报「地址或格式有问题」。
    static func unplayableFormat(for track: Track) -> String? {
        let unplayable: Set<String> = [
            "ogg", "opus", "ape", "wma", "dsf", "dff", "mka", "tta", "wv"
        ]
        var name = track.sourceTrackID
        if let ref = NativeCloudRef.decode(track.sourceTrackID) {
            name = ref.name
        }
        let ext = (name as NSString).pathExtension.lowercased()
        return unplayable.contains(ext) ? ext : nil
    }

    private func attemptOnce(_ track: Track, token: String,
                             startAt: Double, attempt: UUID,
                             allowCache: Bool) async throws {
        // 音频缓存命中直接播本地文件，不拉流、直链过期也不受影响；
        // 本地歌本身就是文件，不重复缓存。
        let cacheSource = sources[track.sourceID]
        let cacheVersion = await cacheSource?.cacheVersion(for: track)
        if allowCache, track.sourceID != "local", let audioCache,
           let cached = await audioCache.cachedURL(for: track, version: cacheVersion) {
            guard activeAttempt == attempt else { throw CancellationError() }
            try await engine.play(url: cached, headers: [:],
                                  token: token, startAt: startAt)
            guard activeAttempt == attempt else { throw CancellationError() }
            stateMachine.force(.playing(trackID: track.id))
            return
        }
        guard let source = sources[track.sourceID] else {
            throw MusicSourceError.unsupportedTrack
        }
        // 直链每次现取，不存旧地址（各家签名直链几小时就过期）。
        let url = try await source.streamURL(for: track)
        try Task.checkCancellation()
        guard activeAttempt == attempt else { throw CancellationError() }
        let headers = await source.streamHeaders(for: track)
        guard activeAttempt == attempt else { throw CancellationError() }
        try await engine.play(url: url, headers: headers,
                              token: token, startAt: startAt)
        guard activeAttempt == attempt else { throw CancellationError() }
        stateMachine.force(.playing(trackID: track.id))
        // 播起来后后台把这首落盘缓存，下次直接播本地。
        if track.sourceID != "local", let audioCache {
            await audioCache.storeInBackground(track: track, url: url, headers: headers, version: cacheVersion)
        }
    }

    @discardableResult
    public func pause() async -> Bool {
        // 手动操作清除中断恢复标志，之后中断结束不自动恢复。
        resumeAfterInterruption = false
        guard case let .playing(trackID) = stateMachine.state else { return false }
        let attempt = activeAttempt
        let didPause = await engine.pause()
        guard activeAttempt == attempt, currentTrackID == trackID else { return false }
        if didPause {
            stateMachine.force(.paused(trackID: trackID))
        }
        return didPause
    }

    @discardableResult
    public func resume() async -> Bool {
        resumeAfterInterruption = false
        guard case let .paused(trackID) = stateMachine.state else { return false }
        let attempt = activeAttempt
        let didResume = await engine.resume()
        guard activeAttempt == attempt, currentTrackID == trackID else { return false }
        if didResume {
            stateMachine.force(.playing(trackID: trackID))
        }
        return didResume
    }

    public func seek(to seconds: Double) async {
        let attempt = activeAttempt
        let duration = await engine.duration
        guard activeAttempt == attempt else { return }
        var target = max(0, seconds.isFinite ? seconds : 0)
        if duration > 0 { target = min(target, duration) }
        await engine.seek(to: target)
    }

    /// Playback reached the end of the current item.
    /// 身份对不上（旧歌迟到的回调）直接忽略。
    public func markFinished(trackID: String, token: String) async {
        guard currentTrackID == trackID, currentToken == token else { return }
        resumeAfterInterruption = false
        stateMachine.force(.idle)
    }

    public func markFailed(trackID: String, token: String) async {
        guard currentTrackID == trackID, currentToken == token else { return }
        resumeAfterInterruption = false
        activeAttempt = UUID()
        await engine.stop()
        stateMachine.force(.failed(trackID: trackID, reason: .invalidAudioResponse))
    }

    public func stop() async {
        activeAttempt = UUID()
        currentTrackID = nil
        currentToken = nil
        resumeAfterInterruption = false
        await engine.stop()
        stateMachine.force(.idle)
    }

    public func handleInterruptionBegan() async {
        switch stateMachine.state {
        case let .playing(trackID):
            resumeAfterInterruption = true
            _ = await engine.pause()
            stateMachine.force(.paused(trackID: trackID))
        case let .preparing(trackID):
            resumeAfterInterruption = false
            activeAttempt = UUID()
            currentTrackID = nil
            currentToken = nil
            stateMachine.force(.failed(trackID: trackID, reason: .cancelled))
            await engine.stop()
        default:
            resumeAfterInterruption = false
        }
    }

    public func handleInterruptionEnded(shouldResume: Bool) async {
        guard resumeAfterInterruption, shouldResume,
              case let .paused(trackID) = stateMachine.state else {
            resumeAfterInterruption = false
            return
        }
        resumeAfterInterruption = false
        if await engine.resume() {
            stateMachine.force(.playing(trackID: trackID))
        }
    }

    /// 拔耳机/断开蓝牙：暂停且不自动恢复。
    public func handleRouteChangeOldDeviceUnavailable() async {
        resumeAfterInterruption = false
        guard case let .playing(trackID) = stateMachine.state else { return }
        _ = await engine.pause()
        stateMachine.force(.paused(trackID: trackID))
    }
}
