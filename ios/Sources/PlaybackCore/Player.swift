import Foundation

public enum AudioPlaybackEngineError: Error, Equatable {
    case itemFailed(String)
    case readinessTimedOut
}

@MainActor
// 实现都是 @MainActor 类，天然 Sendable；协议带上约束，
// PlaybackCoordinator（actor）跨隔离调用 engine 才不报 Sendable 错。
public protocol AudioPlaybackEngine: AnyObject, Sendable {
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
    /// 柔和停止：交叉淡化开启且正在播放时保留旧歌，等下一次
    /// play 接续淡出（过渡切歌用）。用户停止/失败清理必须用
    /// `stopImmediately()`，否则旧歌不会停。
    func stop()
    /// 立刻停止所有声音（包括交叉淡化中的旧播放器），并清掉
    /// 待生效的淡入/过渡状态。
    func stopImmediately()
    func seek(to seconds: Double) async
    var currentTime: Double { get }
    var duration: Double { get }
    var onTimeUpdate: (@MainActor (String, Double, Double) -> Void)? { get set }
    var onFinish: (@MainActor (String) -> Void)? { get set }
    var onError: (@MainActor (String, String) -> Void)? { get set }
    var onBufferingChange: (@MainActor (String, Bool) -> Void)? { get set }
}

public extension AudioPlaybackEngine {
    /// 测试替身/简单引擎默认退化为 stop()。
    func stopImmediately() { stop() }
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
    /// 云盘整首下载路由的临时文件，播完/切歌/stop 时清理。
    private var tempDownloadURL: URL?

    public init(sources: [any MusicSource], engine: any AudioPlaybackEngine,
                audioCache: AudioCache? = nil) {
        self.sources = Dictionary(sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.engine = engine
        self.audioCache = audioCache
    }

    /// 清掉云盘整首下载的临时文件。
    private func discardTempDownload() {
        if let old = tempDownloadURL {
            try? FileManager.default.removeItem(at: old)
            tempDownloadURL = nil
        }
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
        discardTempDownload()
        guard activeAttempt == attempt else { throw CancellationError() }

        do {
            // 云盘/服务器直链会过期、token 会失效、缓存文件也可能坏：
            // 取流/播放失败自动删缓存、刷新凭证、重新向来源取新鲜
            // 直链+headers 重试（最多 3 遍），不让用户手动重播或
            // 重新连接。本地文件失败不重试（重试也不会变）。
            var lastError: Error?
            for round in 0..<3 {
                do {
                    try await attemptOnce(track, token: token,
                                          startAt: startAt, attempt: attempt,
                                          allowCache: round == 0, round: round)
                    lastError = nil
                    break
                } catch {
                    lastError = error
                    guard track.sourceID != "local",
                          round < 2, Self.isRetryable(error),
                          activeAttempt == attempt else { throw error }
                    await audioCache?.delete(track)
                    await engine.stop()
                    guard activeAttempt == attempt else {
                        throw CancellationError()
                    }
                    // 刷新凭证（云盘 token 轮换/服务器重登/WebDAV
                    // Digest 重新挑战），下一遍现取直链与 headers。
                    await sources[track.sourceID]?.refreshCredentials()
                    guard activeAttempt == attempt else {
                        throw CancellationError()
                    }
                    try? await Task.sleep(
                        nanoseconds: UInt64(round + 1) * 600_000_000)
                    guard activeAttempt == attempt else {
                        throw CancellationError()
                    }
                }
            }
            if let lastError { throw lastError }
        } catch {
            // 已被新一次播放/stop 取代：不碰引擎（那是新歌的），直接抛。
            guard activeAttempt == attempt else { throw error }
            // 失败必须硬停：交叉淡化开着时 stop() 会把旧歌留在后台
            // 一直播，界面却已经显示失败。
            await engine.stopImmediately()
            discardTempDownload()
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

    /// 值得自动重试的失败：直链过期（错误页）、鉴权失效、HTTP 错误、
    /// 服务器/网络抖动、引擎解不了。文件不存在/来源不支持/加密格式
    /// 重试也不会变，直接报。
    private static func isRetryable(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        if error is AudioPlaybackEngineError { return true }
        if let urlError = error as? URLError {
            return urlError.code != .cancelled
        }
        guard let sourceError = error as? MusicSourceError else {
            return false
        }
        switch sourceError {
        case .staleStream, .unauthorized, .forbidden, .httpStatus,
             .serverUnavailable, .malformedResponse, .providerError:
            return true
        case .unsupportedTrack, .unsupportedFormat, .playbackFailed,
             .invalidServerURL, .notFound:
            return false
        }
    }

    private func attemptOnce(_ track: Track, token: String,
                             startAt: Double, attempt: UUID,
                             allowCache: Bool, round: Int) async throws {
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
        // 第二遍起云盘换一条完全不同的路由：走来源自带下载
        // （它自己的 headers/Digest 重试/重定向策略），整首落盘
        // 播本地文件。直链+转码下载那条路若因 UA/Cookie/重定向
        // 被云盘回错误页，这条路经常能通，反之亦然。
        if round >= 1, let cloud = source as? CloudMusicSource {
            let ext = (track.sourceTrackID as NSString).pathExtension
            let temp = FileManager.default.temporaryDirectory
                .appendingPathComponent(
                    "echonest-cloud-\(UUID().uuidString)"
                    + (ext.isEmpty ? "" : ".\(ext)"))
            do {
                _ = try await cloud.downloadFile(for: track, to: temp)
            } catch {
                try? FileManager.default.removeItem(at: temp)
                throw error
            }
            guard activeAttempt == attempt else {
                try? FileManager.default.removeItem(at: temp)
                throw CancellationError()
            }
            // 下载到的若是错误页，报 staleStream 走下一遍，不播假文件。
            if let handle = try? FileHandle(forReadingFrom: temp) {
                let head = (try? handle.read(upToCount: 4096)) ?? Data()
                try? handle.close()
                if let problem = AudioTranscoder.headProblem(head) {
                    try? FileManager.default.removeItem(at: temp)
                    throw MusicSourceError.staleStream(
                        problem + "（云盘整首下载路由）")
                }
            }
            if let old = tempDownloadURL {
                try? FileManager.default.removeItem(at: old)
            }
            tempDownloadURL = temp
            try await engine.play(url: temp, headers: [:],
                                  token: token, startAt: startAt)
            guard activeAttempt == attempt else { throw CancellationError() }
            stateMachine.force(.playing(trackID: track.id))
            return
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
        // 防止重复结束回调，也避免已播完的歌继续被当作当前曲目。
        currentTrackID = nil
        currentToken = nil
        discardTempDownload()
        stateMachine.force(.idle)
    }

    public func markFailed(trackID: String, token: String) async {
        guard currentTrackID == trackID, currentToken == token else { return }
        resumeAfterInterruption = false
        activeAttempt = UUID()
        currentTrackID = nil
        currentToken = nil
        await engine.stopImmediately()
        discardTempDownload()
        stateMachine.force(.failed(trackID: trackID, reason: .invalidAudioResponse))
    }

    public func stop() async {
        activeAttempt = UUID()
        currentTrackID = nil
        currentToken = nil
        resumeAfterInterruption = false
        await engine.stopImmediately()
        discardTempDownload()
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
            await engine.stopImmediately()
            discardTempDownload()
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
