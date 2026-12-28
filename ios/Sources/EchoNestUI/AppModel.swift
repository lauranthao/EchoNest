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
    @Published public private(set) var importNotice: String?
    @Published public private(set) var searchResults: [Track] = []
    @Published public private(set) var localTracks: [Track] = []
    @Published public private(set) var albums: [Album] = []
    @Published public private(set) var artists: [Artist] = []
    @Published public private(set) var discoverSongs: [Track] = []
    @Published public private(set) var searchAlbums: [Album] = []
    @Published public private(set) var searchArtists: [Artist] = []
    @Published public private(set) var playlists: [Playlist] = []
    @Published public private(set) var isDownloading = false
    @Published public var onboardingDone: Bool {
        didSet { UserDefaults.standard.set(onboardingDone, forKey: Self.onboardingKey) }
    }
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
    @Published public var webdavURLText: String {
        didSet { UserDefaults.standard.set(webdavURLText, forKey: Self.webdavURLKey) }
    }
    @Published public var webdavUsernameText: String = ""
    @Published public private(set) var webdavStatus: String = "未配置云盘"

    private static let serverURLKey = "echonest.serverURL"
    private static let legacyServerURLKey = "soda.serverURL"
    private static let shuffleKey = "echonest.shuffle"
    private static let repeatKey = "echonest.repeat"
    private static let rateKey = "echonest.rate"
    private static let favoritesKey = "echonest.favorites"
    private static let onboardingKey = "echonest.onboardingDone"
    private static let queueKey = "echonest.queueSnapshot"
    private static let recentKey = "echonest.recent"
    private static let serverID = "primary-subsonic"
    private static let webdavURLKey = "echonest.webdavURL"
    private static let webdavID = "primary-webdav"

    private let credentialStore = SubsonicCredentialStore()
    public let localSource = LocalMusicSource()
    private var engine: AVPlayerEngine?
    private var coordinator: PlaybackCoordinator?
    private var subsonicSource: SubsonicMusicSource?
    private var webdavSource: WebDAVMusicSource?
    @Published public private(set) var queue: [Track] = []
    @Published public private(set) var queueIndex: Int = -1
    /// 队列的唯一数据源（GPT 的 PlaybackQueue）；queue/queueIndex 是它的发布镜像。
    private var playbackQueue = PlaybackQueue()

    private func syncQueue() {
        queue = playbackQueue.tracks
        queueIndex = playbackQueue.currentIndex ?? -1
    }
    private func setQueue(_ tracks: [Track], currentID: String?) {
        playbackQueue = PlaybackQueue(tracks: tracks, currentTrackID: currentID)
        syncQueue()
    }
    private var playGeneration = 0
    private var coverCache: [String: Data] = [:]
    private var restoredPosition: Double?
    private var lastSnapshotSave: Date = .distantPast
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
        onboardingDone = defaults.bool(forKey: Self.onboardingKey)
        webdavURLText = defaults.string(forKey: Self.webdavURLKey) ?? ""
    }

    public var hasServer: Bool { subsonicSource != nil }
    public var hasWebDAV: Bool { webdavSource != nil }
    public var hasNext: Bool { queue.indices.contains(queueIndex + 1) || repeatMode == .all }
    public var hasPrevious: Bool { queue.indices.contains(queueIndex - 1) || position > 3 }

    public func isFavorite(_ track: Track) -> Bool { favorites.contains { $0.id == track.id } }

    public func toggleFavorite(_ track: Track) {
        let nowFavorite = !isFavorite(track)
        if nowFavorite { favorites.insert(track, at: 0) }
        else { favorites.removeAll { $0.id == track.id } }
        Self.saveTracks(favorites, Self.favoritesKey)
        // 服务器歌曲同步星标；失败不回滚本地，联网后刷新会再对齐。
        if track.sourceID != localSource.id, track.sourceID != "webdav", let subsonicSource {
            Task { try? await subsonicSource.setStarred(track, starred: nowFavorite) }
        }
    }

    // MARK: - 统一曲库（本地 + 服务器同一套界面）

    public var localAlbums: [Album] {
        var seen: [String: Album] = [:]
        var counts: [String: Int] = [:]
        for track in localTracks {
            let title = track.album ?? "未知专辑"
            let key = "\(track.artist)|\(title)"
            counts[key, default: 0] += 1
            if seen[key] == nil {
                seen[key] = Album(sourceID: localSource.id, sourceAlbumID: key,
                                  title: title, artist: track.artist, year: track.year)
            }
        }
        return seen.values.map {
            Album(sourceID: $0.sourceID, sourceAlbumID: $0.sourceAlbumID, title: $0.title,
                  artist: $0.artist, year: $0.year,
                  songCount: counts[$0.sourceAlbumID])
        }.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    public var localArtists: [Artist] {
        var albumKeys: [String: Set<String>] = [:]
        for track in localTracks {
            albumKeys[track.artist, default: []].insert(track.album ?? "未知专辑")
        }
        return albumKeys.map {
            Artist(sourceID: localSource.id, sourceArtistID: $0.key, name: $0.key,
                   albumCount: $0.value.count)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public var allAlbums: [Album] { albums + localAlbums }
    public var allArtists: [Artist] {
        var merged = artists
        for artist in localArtists where !merged.contains(where: { $0.name == artist.name }) {
            merged.append(artist)
        }
        return merged.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func isDownloaded(_ track: Track) -> Bool {
        track.sourceID == localSource.id || localTracks.contains {
            $0.title == track.title && $0.artist == track.artist
        }
    }

    // MARK: - 启动 / 服务器

    public func restore() async {
        localTracks = await localSource.reload()
        rebuildCoordinator()
        restoreQueueSnapshot()
        if let davURL = Self.validatedServerURL(webdavURLText),
           let davCred = try? await credentialStore.load(for: Self.webdavID) {
            webdavUsernameText = davCred.username
            webdavSource = WebDAVMusicSource(baseURL: davURL,
                username: davCred.username, password: davCred.password)
            webdavStatus = "已保存云盘：\(davURL.host ?? "")"
            rebuildCoordinator()
        }
        guard let url = Self.validatedServerURL(serverURLText),
              let credentials = try? await credentialStore.load(for: Self.serverID) else { return }
        usernameText = credentials.username
        if let source = try? SubsonicMusicSource(
            baseURL: url, username: credentials.username, password: credentials.password) {
            subsonicSource = source
            serverStatus = "已保存服务器：\(url.host ?? "")"
            rebuildCoordinator()
            await refreshLibrary()
            if let currentTrack, coverData == nil {
                Task { await loadArtworkAndLyrics(currentTrack, generation: playGeneration) }
            }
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
        albums = []; playlists = []; artists = []; discoverSongs = []
        serverStatus = "未配置服务器"
        rebuildCoordinator()
    }

    public func saveAndTestWebDAV(password: String) async {
        errorMessage = nil
        guard let url = Self.validatedServerURL(webdavURLText) else {
            errorMessage = "云盘地址不对：公网要用 https://，局域网可用 http://192.168.x.x"
            return
        }
        do {
            let credentials = try SubsonicCredentials(
                username: webdavUsernameText.trimmingCharacters(in: .whitespaces),
                password: password)
            let source = WebDAVMusicSource(baseURL: url,
                username: credentials.username, password: credentials.password)
            webdavStatus = "正在测试连接…"
            try await source.ping()
            try await credentialStore.save(credentials, for: Self.webdavID)
            webdavSource = source
            rebuildCoordinator()
            webdavStatus = "连接正常：\(url.host ?? "")"
        } catch {
            webdavStatus = "连接失败"
            errorMessage = Self.humanError(error)
        }
    }

    public func deleteWebDAV() async {
        try? await credentialStore.delete(for: Self.webdavID)
        webdavSource = nil
        webdavUsernameText = ""
        webdavStatus = "未配置云盘"
        rebuildCoordinator()
    }

    /// 云盘目录浏览（资料库「云盘」入口）。
    public func webdavList(path: String) async throws -> [WebDAVEntry] {
        guard let webdavSource else { throw MusicSourceError.unsupportedTrack }
        return try await webdavSource.list(path: path)
    }

    public func webdavTrack(for entry: WebDAVEntry) async -> Track? {
        await webdavSource?.track(for: entry)
    }

    public func refreshLibrary() async {
        guard let subsonicSource else { return }
        isLoadingLibrary = true
        defer { isLoadingLibrary = false }
        async let albumsTask = try? subsonicSource.recentAlbums(limit: 30)
        async let playlistsTask = try? subsonicSource.playlists()
        async let artistsTask = try? subsonicSource.artists()
        async let randomTask = try? subsonicSource.randomSongs(limit: 30)
        async let starredTask = try? subsonicSource.starredTracks()
        albums = await albumsTask ?? albums
        playlists = await playlistsTask ?? playlists
        artists = await artistsTask ?? artists
        discoverSongs = await randomTask ?? discoverSongs
        if let starred = await starredTask {
            // 服务器星标并入我喜欢，本地喜欢保留。
            var merged = favorites
            for track in starred {
                if let index = merged.firstIndex(where: { $0.id == track.id }) {
                    merged[index] = track
                } else {
                    merged.append(track)
                }
            }
            favorites = merged
            Self.saveTracks(favorites, Self.favoritesKey)
        }
    }

    public func artistAlbums(_ artist: Artist) async -> [Album] {
        if artist.sourceID == localSource.id {
            return localAlbums.filter { $0.artist == artist.name }
        }
        guard let subsonicSource else { return [] }
        do { return try await subsonicSource.artistAlbums(artist) }
        catch { errorMessage = Self.humanError(error); return [] }
    }

    public func albumTracks(_ album: Album) async -> [Track] {
        if album.sourceID == localSource.id {
            return localTracks.filter {
                $0.artist == album.artist && ($0.album ?? "未知专辑") == album.title
            }.sorted { ($0.trackNumber ?? 0) < ($1.trackNumber ?? 0) }
        }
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
        guard let coverArtID, !coverArtID.isEmpty, let subsonicSource else { return nil }
        return await subsonicSource.coverURL(coverArtID: coverArtID, size: size)
    }

    /// 封面下载：coverArtID 为空/失效时依次用歌曲 id、专辑 id 兜底
    /// （Subsonic getCoverArt 的 id 可为歌曲/专辑 id），失败重试一次，
    /// 校验是真图片才返回，不把错误页当封面。结果进内存缓存。
    public func coverData(for track: Track, size: Int = 300) async -> Data? {
        if track.sourceID == localSource.id {
            return await localSource.artworkData(for: track)
        }
        if track.sourceID == "webdav", let webdavSource {
            let key = "track:\(track.id):\(size)"
            if let cached = coverCache[key] { return cached }
            let data = await webdavSource.coverData(for: track)
            if let data { coverCache[key] = data }
            return data
        }
        return await coverData(candidates: [track.coverArtID, track.sourceTrackID, track.albumID],
                               cacheKey: "track:\(track.id):\(size)", size: size)
    }

    public func coverData(for album: Album, size: Int = 300) async -> Data? {
        if album.sourceID == localSource.id {
            if let track = localTracks.first(where: {
                $0.artist == album.artist && ($0.album ?? "未知专辑") == album.title
            }) {
                return await localSource.artworkData(for: track)
            }
            return nil
        }
        return await coverData(candidates: [album.coverArtID, album.sourceAlbumID],
                               cacheKey: "album:\(album.id):\(size)", size: size)
    }

    public func coverData(for playlist: Playlist, size: Int = 300) async -> Data? {
        await coverData(candidates: [playlist.coverArtID, playlist.sourcePlaylistID],
                        cacheKey: "playlist:\(playlist.id):\(size)", size: size)
    }

    private func coverData(candidates: [String?], cacheKey: String, size: Int) async -> Data? {
        if let cached = coverCache[cacheKey] { return cached }
        guard let subsonicSource else { return nil }
        var seen = Set<String>()
        for candidate in candidates {
            guard let candidate, !candidate.isEmpty, seen.insert(candidate).inserted,
                  let url = await subsonicSource.coverURL(coverArtID: candidate, size: size)
            else { continue }
            for attempt in 0..<2 {
                if attempt > 0 { try? await Task.sleep(nanoseconds: 400_000_000) }
                guard let (data, response) = try? await URLSession.shared.data(from: url),
                      let http = response as? HTTPURLResponse,
                      (200..<300).contains(http.statusCode),
                      data.count > 100, data.count < 5_000_000,
                      Self.isImageData(data) else { continue }
                coverCache[cacheKey] = data
                return data
            }
        }
        return nil
    }

    private static func isImageData(_ data: Data) -> Bool {
        #if canImport(UIKit)
        return UIImage(data: data) != nil
        #else
        let head = [UInt8](data.prefix(4))
        return head.starts(with: [0xFF, 0xD8]) || head.starts(with: [0x89, 0x50, 0x4E, 0x47])
            || head.starts(with: [0x47, 0x49, 0x46])
        #endif
    }

    // MARK: - 搜索 / 本地

    public func search(_ query: String) async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            searchResults = []; searchAlbums = []; searchArtists = []; return
        }
        isSearching = true
        errorMessage = nil
        defer { isSearching = false }
        // 服务器只发一次 search3：专辑/艺人走 catalog，歌曲交给统一曲库
        // 与本地合并去重（同歌多来源只显示一行，播放用 preferredTrack）。
        var serverTracks: [Track] = []
        var foundAlbums: [Album] = []
        var foundArtists: [Artist] = []
        if let subsonicSource {
            do {
                let catalog = try await subsonicSource.searchCatalog(q)
                serverTracks = catalog.tracks
                foundAlbums += catalog.albums
                foundArtists += catalog.artists
            } catch { errorMessage = Self.humanError(error) }
        }
        var searchSources: [any MusicSource] = [
            localSource,
            StaticMusicSource(id: "search-server", tracks: serverTracks)
        ]
        if let webdavSource { searchSources.append(webdavSource) }
        let library = UnifiedMusicLibrary(sources: searchSources)
        var results: [Track] = []
        if let merged = try? await library.search(q) {
            results = merged.map(\.preferredTrack)
        } else {
            results = serverTracks
        }
        let needle = q.lowercased()
        foundAlbums += localAlbums.filter {
            $0.title.lowercased().contains(needle) || $0.artist.lowercased().contains(needle)
        }
        foundArtists += localArtists.filter { $0.name.lowercased().contains(needle) }
        searchResults = results
        searchAlbums = foundAlbums
        searchArtists = foundArtists
        if results.isEmpty && foundAlbums.isEmpty && foundArtists.isEmpty && errorMessage == nil {
            errorMessage = hasServer ? "没搜到" : "没搜到。先在设置里配服务器，或导入本地歌曲"
        }
    }

    /// 下载服务器歌曲到本地曲库，离线也能播。
    public func download(_ track: Track) async {
        guard track.sourceID != localSource.id, let subsonicSource, !isDownloading else { return }
        isDownloading = true
        defer { isDownloading = false }
        do {
            let url = try await subsonicSource.streamURL(for: track)
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode), !data.isEmpty else {
                throw MusicSourceError.serverUnavailable
            }
            let ext = http.mimeType?.contains("flac") == true ? "flac"
                : http.mimeType?.contains("mp4") == true ? "m4a" : "mp3"
            localTracks = try await localSource.saveDownloaded(
                data, suggestedName: "\(track.artist) - \(track.title).\(ext)")
        } catch {
            errorMessage = "下载失败：\(Self.humanError(error))"
        }
    }

    public func importLocal(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        do {
            localTracks = try await localSource.importFiles(urls)
            let count = await localSource.lastImportCount
            let failures = await localSource.lastImportFailures
            importNotice = failures.isEmpty
                ? "已导入 \(count) 首，在资料库和主页最近添加里"
                : "已导入 \(count) 首，\(failures.count) 个没进去：\(failures.prefix(3).joined(separator: "；"))"
        } catch {
            importNotice = "导入失败：\(error.localizedDescription)"
        }
    }

    public func clearImportNotice() { importNotice = nil }

    public func deleteLocal(_ track: Track) async {
        if currentTrack?.id == track.id { await stop() }
        localTracks = await localSource.delete(track)
        favorites.removeAll { $0.id == track.id }
        Self.saveTracks(favorites, Self.favoritesKey)
    }

    // MARK: - 播放

    public func play(_ track: Track, in list: [Track]) async {
        let tracks = list.isEmpty ? [track] : list
        setQueue(tracks, currentID: tracks.contains(where: { $0.id == track.id }) ? track.id : tracks[0].id)
        await playCurrent(queue[queueIndex])
    }

    public func playQueueIndex(_ index: Int) async {
        guard queue.indices.contains(index) else { return }
        setQueue(queue, currentID: queue[index].id)
        await playCurrent(queue[index])
    }

    public func playNext(_ track: Track) {
        if queue.isEmpty {
            Task { await play(track, in: [track]) }
            return
        }
        if track.id != currentTrack?.id { playbackQueue.remove(trackID: track.id) }
        playbackQueue.insertNext([track])
        syncQueue()
        saveQueueSnapshot(force: true)
    }

    public func addToQueue(_ track: Track) {
        if queue.isEmpty {
            Task { await play(track, in: [track]) }
            return
        }
        playbackQueue.append(contentsOf: [track])
        syncQueue()
        saveQueueSnapshot(force: true)
    }

    public func removeFromQueue(_ track: Track) {
        guard track.id != currentTrack?.id else { return }
        playbackQueue.remove(trackID: track.id)
        syncQueue()
        saveQueueSnapshot(force: true)
    }

    /// 队列拖拽排序（List onMove 的下标语义）。
    public func moveQueue(from source: IndexSet, to destination: Int) {
        var tracks = queue
        let moving = source.sorted().map { tracks[$0] }
        for index in source.sorted(by: >) { tracks.remove(at: index) }
        let insertAt = min(max(destination - source.filter { $0 < destination }.count, 0), tracks.count)
        tracks.insert(contentsOf: moving, at: insertAt)
        setQueue(tracks, currentID: currentTrack?.id)
        saveQueueSnapshot(force: true)
    }

    public func setRate(_ rate: Double) { playbackRate = rate }
    public func cycleRepeatMode() { repeatMode = repeatMode.next }

    public func toggle() async {
        guard let coordinator, let currentTrack else { return }
        if let restoredPosition {
            self.restoredPosition = nil
            await playCurrent(currentTrack)
            if restoredPosition > 1 { await seek(to: restoredPosition) }
            return
        }
        if !isPlaying, duration > 0, position >= duration - 0.5 {
            await playCurrent(currentTrack); return
        }
        if isPlaying { await coordinator.pause(); isPlaying = false }
        else { await coordinator.resume(); isPlaying = true }
        saveQueueSnapshot(force: true)
        publishNowPlaying()
    }

    public func next() async {
        guard !queue.isEmpty else { return }
        if shuffle && queue.count > 1 {
            var nextIndex = queueIndex
            while nextIndex == queueIndex { nextIndex = Int.random(in: queue.indices) }
            setQueue(queue, currentID: queue[nextIndex].id)
        } else if playbackQueue.advance(repeatAll: repeatMode == .all) != nil {
            syncQueue()
        } else { return }
        await playCurrent(queue[queueIndex])
    }

    public func previous() async {
        if position > 3 { await seek(to: 0); return }
        guard let previous = playbackQueue.previous() else { await seek(to: 0); return }
        setQueue(queue, currentID: previous.id)
        await playCurrent(previous)
    }

    public func seek(to seconds: Double) async {
        position = max(0, seconds)
        await coordinator?.seek(to: seconds)
        saveQueueSnapshot(force: true)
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
        if let track = currentTrack, track.sourceID != localSource.id, let subsonicSource {
            Task { await subsonicSource.scrobble(track, submission: true) }
        }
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
            saveQueueSnapshot(force: true)
            if track.sourceID != localSource.id, let subsonicSource {
                Task { await subsonicSource.scrobble(track, submission: false) }
            }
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
        } else if track.sourceID == "webdav", let webdavSource {
            let data = await webdavSource.coverData(for: track)
            let remoteLyrics = await webdavSource.lyrics(for: track)
            guard generation == playGeneration else { return }
            coverData = data; lyrics = remoteLyrics
        } else if let subsonicSource {
            let url = await coverURL(for: track.coverArtID ?? track.sourceTrackID, size: 600)
            let remoteLyrics = await subsonicSource.lyrics(for: track)
            let downloaded = await coverData(for: track, size: 600)
            guard generation == playGeneration else { return }
            coverURL = url; coverData = downloaded; lyrics = remoteLyrics
        }
        publishNowPlaying()
    }

    // MARK: - 队列恢复（关掉 App 再打开接着听）

    private struct QueueSnapshot: Codable {
        let queue: [Track]
        let index: Int
        let position: Double
    }

    private func saveQueueSnapshot(force: Bool = false) {
        guard !queue.isEmpty, currentTrack != nil else { return }
        let now = Date()
        guard force || now.timeIntervalSince(lastSnapshotSave) > 5 else { return }
        lastSnapshotSave = now
        let snapshot = QueueSnapshot(queue: queue, index: queueIndex, position: position)
        if let data = try? JSONEncoder().encode(snapshot) {
            UserDefaults.standard.set(data, forKey: Self.queueKey)
        }
    }

    private func restoreQueueSnapshot() {
        guard currentTrack == nil,
              let data = UserDefaults.standard.data(forKey: Self.queueKey),
              let snapshot = try? JSONDecoder().decode(QueueSnapshot.self, from: data),
              snapshot.queue.indices.contains(snapshot.index) else { return }
        setQueue(snapshot.queue, currentID: snapshot.queue[snapshot.index].id)
        let track = snapshot.queue[snapshot.index]
        currentTrack = track
        duration = Double(track.durationSeconds ?? 0)
        position = min(snapshot.position, duration > 0 ? duration : snapshot.position)
        restoredPosition = position
        isPlaying = false
        Task { await loadArtworkAndLyrics(track, generation: playGeneration) }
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
                self.saveQueueSnapshot()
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
        if let webdavSource { sources.append(webdavSource) }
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

/// 把一次 catalog 搜索的歌曲结果喂给 UnifiedMusicLibrary，避免服务器重复请求。
private struct StaticMusicSource: MusicSource {
    let id: String
    let tracks: [Track]
    func search(_ query: String) async throws -> [Track] { tracks }
    func streamURL(for track: Track) async throws -> URL {
        throw MusicSourceError.unsupportedTrack
    }
}
