import Foundation
import PlaybackCore
#if canImport(Combine)
import Combine
#endif
#if os(iOS) && canImport(MediaPlayer)
import MediaPlayer
#endif
#if canImport(UIKit)
import UIKit
#endif

public enum RepeatMode: String, CaseIterable, Sendable {
    case off, all, one
    public var next: RepeatMode {
        switch self { case .off: return .all; case .all: return .one; case .one: return .off }
    }
}

/// App 层状态：接 PlaybackCore，不重写核心。密码只进 Keychain，
/// UserDefaults 只存非秘密的服务器地址与偏好。
@MainActor
public final class AppModel: ObservableObject {
    @Published public private(set) var currentTrack: Track?
    @Published public private(set) var isPlaying = false
    @Published public private(set) var isPreparing = false
    @Published public private(set) var isBuffering = false
    @Published public private(set) var position: Double = 0
    @Published public private(set) var duration: Double = 0
    @Published public private(set) var errorMessage: String?
    @Published public private(set) var searchResults: [Track] = []
    @Published public private(set) var localTracks: [Track] = []
    @Published public private(set) var albums: [Album] = []
    @Published public private(set) var playlists: [Playlist] = []
    @Published public private(set) var favorites: [Track] = []
    @Published public private(set) var recent: [Track] = []
    @Published public private(set) var lyrics: Lyrics?
    @Published public private(set) var coverURL: URL?
    @Published public private(set) var coverData: Data?
    @Published public private(set) var isSearching = false
    @Published public private(set) var isLoadingLibrary = false
    @Published public private(set) var serverStatus: String = "未配置服务器"
    @Published public var shuffle: Bool {
        didSet { UserDefaults.standard.set(shuffle, forKey: Self.shuffleKey) }
    }
    @Published public var repeatMode: RepeatMode {
        didSet { UserDefaults.standard.set(repeatMode.rawValue, forKey: Self.repeatKey) }
    }
    @Published public var playbackRate: Double {
        didSet {
            UserDefaults.standard.set(playbackRate, forKey: Self.rateKey)
            engine?.setRate(Float(playbackRate))
        }
    }
    @Published public var serverURLText: String {
        didSet { UserDefaults.standard.set(serverURLText, forKey: Self.serverURLKey) }
    }
    @Published public var usernameText: String = ""

    private static let serverURLKey = "echonest.serverURL"
    private static let legacyServerURLKey = "soda.serverURL"
    private static let shuffleKey = "echonest.shuffle"
    private static let repeatKey = "echonest.repeat"
    private static let rateKey = "echonest.rate"
    private static let favoritesKey = "echonest.favorites"
    private static let recentKey = "echonest.recent"
    private static let serverID = "primary-subsonic"

    private let credentialStore = SubsonicCredentialStore()
    public let localSource = LocalMusicSource()
    private var engine: AVPlayerEngine?
    private var coordinator: PlaybackCoordinator?
    private var subsonicSource: SubsonicMusicSource?
    @Published public private(set) var queue: [Track] = []
    @Published public private(set) var queueIndex: Int = -1
    private var playGeneration = 0
    #if os(iOS)
    private var interruptionObserver: AudioSessionInterruptionObserver?
    #endif

    public init() {
        let defaults = UserDefaults.standard
        serverURLText = defaults.string(forKey: Self.serverURLKey)
            ?? defaults.string(forKey: Self.legacyServerURLKey) ?? ""
        shuffle = defaults.bool(forKey: Self.shuffleKey)
        repeatMode = RepeatMode(rawValue: defaults.string(forKey: Self.repeatKey) ?? "") ?? .off
        let savedRate = defaults.double(forKey: Self.rateKey)
        playbackRate = savedRate > 0 ? savedRate : 1
        favorites = Self.loadTracks(Self.favoritesKey)
        recent = Self.loadTracks(Self.recentKey)
    }

    public var hasServer: Bool { subsonicSource != nil }
    public var hasNext: Bool { queue.indices.contains(queueIndex + 1) || repeatMode == .all }
    public var hasPrevious: Bool { queue.indices.contains(queueIndex - 1) || position > 3 }

    public func isFavorite(_ track: Track) -> Bool { favorites.contains { $0.id == track.id } }

    public func toggleFavorite(_ track: Track) {
        if isFavorite(track) { favorites.removeAll { $0.id == track.id } }
        else { favorites.insert(track, at: 0) }
        Self.saveTracks(favorites, Self.favoritesKey)
    }

    // MARK: - 启动 / 服务器

    public func restore() async {
        localTracks = await localSource.reload()
        rebuildCoordinator()
        guard let url = Self.validatedServerURL(serverURLText),
              let credentials = try? await credentialStore.load(for: Self.serverID) else { return }
        usernameText = credentials.username
        if let source = try? SubsonicMusicSource(
            baseURL: url, username: credentials.username, password: credentials.password) {
            subsonicSource = source
            serverStatus = "已保存服务器：\(url.host ?? "")"
            rebuildCoordinator()
            await refreshLibrary()
        }
    }

    public func saveAndTestServer(password: String) async {
        errorMessage = nil
        guard let url = Self.validatedServerURL(serverURLText) else {
            errorMessage = "服务器地址不对：公网要用 https://，局域网可用 http://192.168.x.x"
            return
        }
        do {
            let credentials = try SubsonicCredentials(
                username: usernameText.trimmingCharacters(in: .whitespaces), password: password)
            let source = try SubsonicMusicSource(
                baseURL: url, username: credentials.username, password: credentials.password)
            serverStatus = "正在测试连接…"
            try await source.ping()
            try await credentialStore.save(credentials, for: Self.serverID)
            subsonicSource = source
            rebuildCoordinator()
            serverStatus = "连接正常：\(url.host ?? "")"
            await refreshLibrary()
        } catch {
            serverStatus = "连接失败"
            errorMessage = Self.humanError(error)
        }
    }

    public func deleteServer() async {
        try? await credentialStore.delete(for: Self.serverID)
        subsonicSource = nil
        usernameText = ""
        albums = []; playlists = []
        serverStatus = "未配置服务器"
        rebuildCoordinator()
    }

    public func refreshLibrary() async {
        guard let subsonicSource else { return }
        isLoadingLibrary = true
        defer { isLoadingLibrary = false }
        async let albumsTask = try? subsonicSource.recentAlbums(limit: 30)
        async let playlistsTask = try? subsonicSource.playlists()
        albums = await albumsTask ?? []
        playlists = await playlistsTask ?? []
    }

    public func albumTracks(_ album: Album) async -> [Track] {
        guard let subsonicSource else { return [] }
        do { return try await subsonicSource.albumTracks(album) }
        catch { errorMessage = Self.humanError(error); return [] }
    }

    public func playlistTracks(_ playlist: Playlist) async -> [Track] {
        guard let subsonicSource else { return [] }
        do { return try await subsonicSource.playlistTracks(playlist) }
        catch { errorMessage = Self.humanError(error); return [] }
    }

    public func coverURL(for coverArtID: String?, size: Int = 300) async -> URL? {
        guard let coverArtID, let subsonicSource else { return nil }
        return await subsonicSource.coverURL(coverArtID: coverArtID, size: size)
    }

    // MARK: - 搜索 / 本地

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
        } catch { errorMessage = "导入失败：\(error.localizedDescription)" }
    }

    public func deleteLocal(_ track: Track) async {
        if currentTrack?.id == track.id { await stop() }
        localTracks = await localSource.delete(track)
        favorites.removeAll { $0.id == track.id }
        Self.saveTracks(favorites, Self.favoritesKey)
    }

    // MARK: - 播放

    public func play(_ track: Track, in list: [Track]) async {
        queue = list.isEmpty ? [track] : list
        queueIndex = queue.firstIndex(where: { $0.id == track.id }) ?? 0
        await playCurrent(queue[queueIndex])
    }

    public func playQueueIndex(_ index: Int) async {
        guard queue.indices.contains(index) else { return }
        queueIndex = index
        await playCurrent(queue[index])
    }

    public func toggle() async {
        guard let coordinator, currentTrack != nil else { return }
        if !isPlaying, duration > 0, position >= duration - 0.5, let track = currentTrack {
            await playCurrent(track); return
        }
        if isPlaying { await coordinator.pause(); isPlaying = false }
        else { await coordinator.resume(); isPlaying = true }
        publishNowPlaying()
    }

    public func next() async {
        guard !queue.isEmpty else { return }
        if shuffle && queue.count > 1 {
            var nextIndex = queueIndex
            while nextIndex == queueIndex { nextIndex = Int.random(in: queue.indices) }
            queueIndex = nextIndex
        } else if queue.indices.contains(queueIndex + 1) {
            queueIndex += 1
        } else if repeatMode == .all {
            queueIndex = 0
        } else { return }
        await playCurrent(queue[queueIndex])
    }

    public func previous() async {
        if position > 3 { await seek(to: 0); return }
        guard queue.indices.contains(queueIndex - 1) else { await seek(to: 0); return }
        queueIndex -= 1
        await playCurrent(queue[queueIndex])
    }

    public func seek(to seconds: Double) async {
        position = max(0, seconds)
        await coordinator?.seek(to: seconds)
        publishNowPlaying()
    }

    public func stop() async {
        playGeneration += 1
        await coordinator?.stop()
        isPlaying = false; isPreparing = false; isBuffering = false
        currentTrack = nil; position = 0; duration = 0
        lyrics = nil; coverURL = nil; coverData = nil
        publishNowPlaying()
    }

    private func handleFinished() async {
        await coordinator?.markFinished()
        if repeatMode == .one, let track = currentTrack {
            await playCurrent(track); return
        }
        if hasNext { await next(); return }
        isPlaying = false; position = duration
        publishNowPlaying()
    }

    private func playCurrent(_ track: Track) async {
        guard let coordinator else { errorMessage = "播放器没初始化好"; return }
        playGeneration += 1
        let generation = playGeneration
        currentTrack = track
        isPreparing = true; isPlaying = false; isBuffering = false
        position = 0
        duration = Double(track.durationSeconds ?? 0)
        lyrics = nil; coverURL = nil; coverData = nil
        errorMessage = nil
        publishNowPlaying()
        Task { await loadArtworkAndLyrics(track, generation: generation) }
        do {
            try await coordinator.play(track)
            guard generation == playGeneration else { return }
            isPlaying = true
            recent.removeAll { $0.id == track.id }
            recent.insert(track, at: 0)
            recent = Array(recent.prefix(50))
            Self.saveTracks(recent, Self.recentKey)
        } catch is CancellationError {
            // 切歌取消旧请求，不报错。
        } catch {
            guard generation == playGeneration else { return }
            isPlaying = false
            errorMessage = Self.humanError(error)
        }
        if generation == playGeneration { isPreparing = false }
        publishNowPlaying()
    }

    private func loadArtworkAndLyrics(_ track: Track, generation: Int) async {
        if track.sourceID == localSource.id {
            let data = await localSource.artworkData(for: track)
            let localLyrics = await localSource.lyrics(for: track)
            guard generation == playGeneration else { return }
            coverData = data; lyrics = localLyrics
        } else if let subsonicSource {
            let url = await coverURL(for: track.coverArtID, size: 600)
            let remoteLyrics = await subsonicSource.lyrics(for: track)
            var downloaded: Data?
            if let url, let (data, _) = try? await URLSession.shared.data(from: url),
               data.count < 5_000_000 { downloaded = data }
            guard generation == playGeneration else { return }
            coverURL = url; coverData = downloaded; lyrics = remoteLyrics
        }
        publishNowPlaying()
    }

    private func rebuildCoordinator() {
        if engine == nil {
            engine = try? AVPlayerEngine()
            engine?.setRate(Float(playbackRate))
            engine?.onTimeUpdate = { [weak self] time, total in
                guard let self else { return }
                if !self.isPreparing { self.position = time }
                if total > 0 { self.duration = total }
            }
            engine?.onBufferingChange = { [weak self] buffering in
                self?.isBuffering = buffering && (self?.isPlaying ?? false)
            }
            engine?.onFinish = { [weak self] in
                Task { @MainActor in await self?.handleFinished() }
            }
        }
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

    // MARK: - 工具

    public static func validatedServerURL(_ text: String) -> URL? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard let url = URL(string: trimmed), SubsonicMusicSource.isAllowed(url) else { return nil }
        return url
    }

    static func humanError(_ error: Error) -> String {
        switch error {
        case MusicSourceError.unauthorized: return "账号或密码不对"
        case MusicSourceError.invalidServerURL: return "服务器地址不对：公网 https，局域网 http"
        case MusicSourceError.serverUnavailable: return "连不上服务器，检查地址和网络"
        case MusicSourceError.malformedResponse: return "服务器返回看不懂，可能不是 Subsonic 服务"
        case MusicSourceError.unsupportedTrack: return "这首歌的来源不可用"
        case let MusicSourceError.providerError(code, message):
            return code == 40 ? "账号或密码不对" : "服务器报错：\(message)"
        case AudioPlaybackEngineError.readinessTimedOut: return "歌曲加载超时，换一首或检查网络"
        case AudioPlaybackEngineError.itemFailed: return "这首歌放不了，音频地址或格式有问题"
        default: return "出错了：\(error.localizedDescription)"
        }
    }

    private static func loadTracks(_ key: String) -> [Track] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let tracks = try? JSONDecoder().decode([Track].self, from: data) else { return [] }
        return tracks
    }
    private static func saveTracks(_ tracks: [Track], _ key: String) {
        if let data = try? JSONEncoder().encode(tracks) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    // MARK: - 锁屏 / 远程控制

    private func publishNowPlaying() {
        #if os(iOS) && canImport(MediaPlayer)
        guard let track = currentTrack else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? playbackRate : 0.0,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position
        ]
        if let album = track.album { info[MPMediaItemPropertyAlbumTitle] = album }
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        #if canImport(UIKit)
        if let coverData, let image = UIImage(data: coverData) {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        #endif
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
        center.changePlaybackPositionCommand.removeTarget(nil)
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
        center.changePlaybackPositionCommand.isEnabled = true
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in await self?.seek(to: event.positionTime) }
            return .success
        }
    }
    #endif
}
