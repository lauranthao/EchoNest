import Foundation
import PlaybackCore
#if canImport(Combine)
import Combine
#endif
#if os(iOS) && canImport(MediaPlayer)
import MediaPlayer
#endif

/// App 层状态：接 PlaybackCore，不重写核心。密码只进 Keychain，
/// UserDefaults 只存非秘密的服务器地址。
@MainActor
public final class AppModel: ObservableObject {
    @Published public private(set) var currentTrack: Track?
    @Published public private(set) var isPlaying = false
    @Published public private(set) var isPreparing = false
    @Published public private(set) var errorMessage: String?
    @Published public private(set) var searchResults: [Track] = []
    @Published public private(set) var localTracks: [Track] = []
    @Published public private(set) var isSearching = false
    @Published public private(set) var serverStatus: String = "未配置服务器"
    @Published public var serverURLText: String {
        didSet { UserDefaults.standard.set(serverURLText, forKey: Self.serverURLKey) }
    }
    @Published public var usernameText: String = ""

    private static let serverURLKey = "soda.serverURL"
    private static let serverID = "primary-subsonic"

    private let credentialStore = SubsonicCredentialStore()
    public let localSource = LocalMusicSource()
    private var engine: AVPlayerEngine?
    private var coordinator: PlaybackCoordinator?
    private var subsonicSource: SubsonicMusicSource?
    private var queue: [Track] = []
    private var queueIndex: Int = -1
    #if os(iOS)
    private var interruptionObserver: AudioSessionInterruptionObserver?
    #endif

    public init() {
        serverURLText = UserDefaults.standard.string(forKey: Self.serverURLKey) ?? ""
    }

    public var hasServer: Bool { subsonicSource != nil }

    /// 启动恢复：本地曲库 + 已保存的服务器凭证。
    public func restore() async {
        localTracks = await localSource.reload()
        rebuildCoordinator()
        guard let url = Self.validatedServerURL(serverURLText),
              let credentials = try? await credentialStore.load(for: Self.serverID) else {
            return
        }
        usernameText = credentials.username
        if let source = try? SubsonicMusicSource(
            baseURL: url, username: credentials.username, password: credentials.password) {
            subsonicSource = source
            serverStatus = "已保存服务器：\(url.host ?? "")"
            rebuildCoordinator()
        }
    }

    /// 保存并测试连接。测试用一次真实搜索，失败原因人话显示。
    public func saveAndTestServer(password: String) async {
        errorMessage = nil
        guard let url = Self.validatedServerURL(serverURLText) else {
            errorMessage = "服务器地址不对，要 https:// 开头（本机调试可用 http://localhost）"
            return
        }
        do {
            let credentials = try SubsonicCredentials(
                username: usernameText.trimmingCharacters(in: .whitespaces),
                password: password)
            try await credentialStore.save(credentials, for: Self.serverID)
            let source = try SubsonicMusicSource(
                baseURL: url, username: credentials.username, password: credentials.password)
            subsonicSource = source
            rebuildCoordinator()
            serverStatus = "正在测试连接…"
            _ = try await source.search("music")
            serverStatus = "连接正常：\(url.host ?? "")"
        } catch {
            serverStatus = "连接失败"
            errorMessage = Self.humanError(error)
        }
    }

    public func deleteServer() async {
        try? await credentialStore.delete(for: Self.serverID)
        subsonicSource = nil
        usernameText = ""
        serverStatus = "未配置服务器"
        rebuildCoordinator()
    }

    public func search(_ query: String) async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { searchResults = []; return }
        isSearching = true
        errorMessage = nil
        defer { isSearching = false }
        var results: [Track] = []
        if let subsonicSource {
            do { results += try await subsonicSource.search(q) }
            catch { errorMessage = Self.humanError(error) }
        }
        if let local = try? await localSource.search(q) { results += local }
        searchResults = results
        if results.isEmpty && errorMessage == nil {
            errorMessage = hasServer ? "没搜到" : "没搜到。先在设置里配服务器，或导入本地歌曲"
        }
    }

    public func importLocal(_ urls: [URL]) async {
        do {
            localTracks = try await localSource.importFiles(urls)
            rebuildCoordinator()
        } catch {
            errorMessage = "导入失败：\(error.localizedDescription)"
        }
    }

    public func play(_ track: Track, in list: [Track]) async {
        queue = list
        queueIndex = list.firstIndex(where: { $0.id == track.id }) ?? -1
        await playCurrent(track)
    }

    public func toggle() async {
        guard let coordinator, currentTrack != nil else { return }
        if isPlaying {
            await coordinator.pause()
            isPlaying = false
        } else {
            await coordinator.resume()
            isPlaying = true
        }
        publishNowPlaying()
    }

    public func next() async {
        guard queue.indices.contains(queueIndex + 1) else { return }
        queueIndex += 1
        await playCurrent(queue[queueIndex])
    }

    public func previous() async {
        guard queue.indices.contains(queueIndex - 1) else { return }
        queueIndex -= 1
        await playCurrent(queue[queueIndex])
    }

    public func stop() async {
        await coordinator?.stop()
        isPlaying = false
        isPreparing = false
        currentTrack = nil
        publishNowPlaying()
    }

    private func playCurrent(_ track: Track) async {
        guard let coordinator else {
            errorMessage = "播放器没初始化好"
            return
        }
        currentTrack = track
        isPreparing = true
        isPlaying = false
        errorMessage = nil
        publishNowPlaying()
        do {
            try await coordinator.play(track)
            isPlaying = true
        } catch is CancellationError {
            // 切歌取消旧请求，不报错。
        } catch {
            isPlaying = false
            errorMessage = Self.humanError(error)
        }
        isPreparing = false
        publishNowPlaying()
    }

    private func rebuildCoordinator() {
        if engine == nil { engine = try? AVPlayerEngine() }
        guard let engine else { return }
        var sources: [any MusicSource] = [localSource]
        if let subsonicSource { sources.append(subsonicSource) }
        let coordinator = PlaybackCoordinator(sources: sources, engine: engine)
        self.coordinator = coordinator
        #if os(iOS)
        interruptionObserver = AudioSessionInterruptionObserver(player: coordinator)
        setupRemoteCommands()
        #endif
    }

    public static func validatedServerURL(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              url.host != nil else { return nil }
        if scheme == "https" { return url }
        if scheme == "http", let host = url.host?.lowercased(),
           host == "localhost" || host == "127.0.0.1" || host == "::1" { return url }
        return nil
    }

    static func humanError(_ error: Error) -> String {
        switch error {
        case MusicSourceError.unauthorized: return "账号或密码不对"
        case MusicSourceError.invalidServerURL: return "服务器地址不对，要 https:// 开头"
        case MusicSourceError.serverUnavailable: return "连不上服务器，检查地址和网络"
        case MusicSourceError.malformedResponse: return "服务器返回看不懂，可能不是 Subsonic 服务"
        case MusicSourceError.unsupportedTrack: return "这首歌的来源不可用"
        case let MusicSourceError.providerError(_, message): return "服务器报错：\(message)"
        case AudioPlaybackEngineError.readinessTimedOut: return "歌曲加载超时，换一首或检查网络"
        case AudioPlaybackEngineError.itemFailed: return "这首歌放不了，音频地址或格式有问题"
        default: return "出错了：\(error.localizedDescription)"
        }
    }

    // MARK: - 锁屏 / 远程控制（iOS）

    private func publishNowPlaying() {
        #if os(iOS) && canImport(MediaPlayer)
        guard let track = currentTrack else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]
        if let album = track.album { info[MPMediaItemPropertyAlbumTitle] = album }
        if let duration = track.durationSeconds {
            info[MPMediaItemPropertyPlaybackDuration] = Double(duration)
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        #endif
    }

    #if os(iOS) && canImport(MediaPlayer)
    private func setupRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.removeTarget(nil)
        center.pauseCommand.removeTarget(nil)
        center.togglePlayPauseCommand.removeTarget(nil)
        center.nextTrackCommand.removeTarget(nil)
        center.previousTrackCommand.removeTarget(nil)
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in if self?.isPlaying == false { await self?.toggle() } }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in if self?.isPlaying == true { await self?.toggle() } }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in await self?.toggle() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in await self?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in await self?.previous() }
            return .success
        }
    }
    #endif
}
