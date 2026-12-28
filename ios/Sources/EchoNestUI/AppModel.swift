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
    /// 多服务器账号（密码在 Keychain，这里只有非秘密信息），可同时在线。
    @Published public private(set) var serverAccounts: [ServerAccount] = []
    /// 主页货架按服务器分区（关=所有服务器合并货架）。
    @Published public var groupHomeByServer: Bool {
        didSet { UserDefaults.standard.set(groupHomeByServer, forKey: Self.groupHomeKey) }
    }
    /// 多云盘账号（密码在 Keychain，这里只有非秘密信息）。
    @Published public private(set) var cloudAccounts: [CloudAccount] = []
    /// 所有云盘选定目录扫描出的歌曲索引。
    @Published public private(set) var cloudTracks: [Track] = []
    @Published public private(set) var scanningAccountID: String?

    private static let serverURLKey = "echonest.serverURL"
    private static let legacyServerURLKey = "soda.serverURL"
    private static let shuffleKey = "echonest.shuffle"
    private static let repeatKey = "echonest.repeat"
    private static let rateKey = "echonest.rate"
    private static let favoritesKey = "echonest.favorites"
    private static let onboardingKey = "echonest.onboardingDone"
    private static let queueKey = "echonest.queueSnapshot"
    private static let recentKey = "echonest.recent"
    private static let serverAccountsKey = "echonest.serverAccounts"
    private static let groupHomeKey = "echonest.groupHomeByServer"
    private static let webdavURLKey = "echonest.webdavURL"
    private static let cloudAccountsKey = "echonest.cloudAccounts"
    private static let cloudIndexPrefix = "echonest.cloudIndex."

    private let credentialStore = SubsonicCredentialStore()
    public let localSource = LocalMusicSource()
    private var engine: AVPlayerEngine?
    private var coordinator: PlaybackCoordinator?
    /// 账号 id -> 服务器源，多个同时在线。
    private var serverSources: [String: SubsonicMusicSource] = [:]
    private var cloudSources: [String: any CloudMusicSource] = [:]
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
    /// 封面两级缓存（内存+磁盘 Caches），重启后列表封面直接读盘。
    private let coverCache = CoverCache()
    /// 设置页显示的封面缓存占用（字节），进设置页时刷新。
    @Published public private(set) var coverCacheBytes: Int64 = 0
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
        cloudAccounts = Self.loadCloudAccounts()
        serverAccounts = Self.loadServerAccounts()
        groupHomeByServer = defaults.bool(forKey: Self.groupHomeKey)
    }

    /// 云盘歌曲来源（WebDAV 或私有接口直连），不是服务器歌曲。
    static func isCloudSourceID(_ sourceID: String) -> Bool {
        sourceID.hasPrefix("webdav") || sourceID.hasPrefix("cloud:")
    }

    public var hasServer: Bool { !serverSources.isEmpty }

    /// 按 sourceID 找对应服务器源（收藏/最近/队列里的歌带服务器身份）。
    private func serverSource(forSourceID sourceID: String) -> SubsonicMusicSource? {
        guard let account = serverAccounts.first(where: { $0.sourceID == sourceID })
        else { return nil }
        return serverSources[account.id]
    }

    /// 来源显示名：多服务器/多云盘时行里标记是哪台的。
    public func sourceName(forSourceID sourceID: String) -> String? {
        if let account = serverAccounts.first(where: { $0.sourceID == sourceID }) {
            return account.name
        }
        if let account = cloudAccounts.first(where: { $0.sourceID == sourceID }) {
            return account.name
        }
        return nil
    }

    /// 是否需要显示来源标记（多于一个远程来源时才标，免得单服务器也吵）。
    public var showsSourceNames: Bool {
        serverAccounts.count + cloudAccounts.count > 1
    }

    // 单台服务器分区内容（主页分区货架 / 资料库每台入口）。
    public func serverAlbums(_ account: ServerAccount) -> [Album] {
        albums.filter { $0.sourceID == account.sourceID }
    }
    public func serverPlaylists(_ account: ServerAccount) -> [Playlist] {
        playlists.filter { $0.sourceID == account.sourceID }
    }
    public func serverArtists(_ account: ServerAccount) -> [Artist] {
        artists.filter { $0.sourceID == account.sourceID }
    }
    public func serverSongs(_ account: ServerAccount) -> [Track] {
        discoverSongs.filter { $0.sourceID == account.sourceID }
    }
    public var hasWebDAV: Bool { !cloudAccounts.isEmpty }
    public var hasNext: Bool { queue.indices.contains(queueIndex + 1) || repeatMode == .all }
    public var hasPrevious: Bool { queue.indices.contains(queueIndex - 1) || position > 3 }

    public func isFavorite(_ track: Track) -> Bool { favorites.contains { $0.id == track.id } }

    public func toggleFavorite(_ track: Track) {
        let nowFavorite = !isFavorite(track)
        if nowFavorite { favorites.insert(track, at: 0) }
        else { favorites.removeAll { $0.id == track.id } }
        Self.saveTracks(favorites, Self.favoritesKey)
        // 服务器歌曲同步星标；失败不回滚本地，联网后刷新会再对齐。
        if let source = serverSource(forSourceID: track.sourceID) {
            Task { try? await source.setStarred(track, starred: nowFavorite) }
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

    public var cloudAlbums: [Album] {
        var seen: [String: Album] = [:]
        var counts: [String: Int] = [:]
        for track in cloudTracks {
            let title = track.album ?? "云盘"
            let key = "\(track.sourceID)|\(track.artist)|\(title)"
            counts[key, default: 0] += 1
            if seen[key] == nil {
                seen[key] = Album(sourceID: track.sourceID, sourceAlbumID: key,
                                  title: title, artist: track.artist)
            }
        }
        return seen.values.map {
            Album(sourceID: $0.sourceID, sourceAlbumID: $0.sourceAlbumID, title: $0.title,
                  artist: $0.artist, songCount: counts[$0.sourceAlbumID])
        }.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    public var allAlbums: [Album] { albums + localAlbums + cloudAlbums }
    public var allArtists: [Artist] {
        var merged = artists
        for artist in localArtists where !merged.contains(where: { $0.name == artist.name }) {
            merged.append(artist)
        }
        // 多云盘歌手带各自 sourceID，不再写死 webdav 串账号。
        var cloudArtistAlbums: [String: Set<String>] = [:]
        for track in cloudTracks {
            cloudArtistAlbums["\(track.sourceID)|\(track.artist)", default: []]
                .insert(track.album ?? "云盘")
        }
        for (key, albumSet) in cloudArtistAlbums {
            let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
            guard parts.count == 2,
                  !merged.contains(where: { $0.sourceID == parts[0] && $0.name == parts[1] })
            else { continue }
            merged.append(Artist(sourceID: parts[0], sourceArtistID: parts[1],
                                 name: parts[1], albumCount: albumSet.count))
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
        await restoreCloudAccounts()
        await restoreServers()
    }

    /// 恢复所有服务器账号并同时在线；旧版单服务器自动迁移成 primary
    /// （sourceID/凭证键不变，旧收藏/最近/队列不断，不用重填密码）。
    private func restoreServers() async {
        if serverAccounts.isEmpty,
           let url = Self.validatedServerURL(serverURLText),
           let credentials = try? await credentialStore.load(for: "primary-subsonic") {
            serverAccounts = [ServerAccount(
                id: "primary", name: url.host ?? "音乐服务器",
                baseURLString: url.absoluteString, username: credentials.username)]
            saveServerAccounts()
        }
        for account in serverAccounts {
            guard let url = account.baseURL,
                  let credentials = try? await credentialStore.load(for: account.credentialKey),
                  let source = try? SubsonicMusicSource(
                    id: account.sourceID, baseURL: url,
                    username: credentials.username, password: credentials.password)
            else { continue }
            serverSources[account.id] = source
            if account.id == "primary" {
                usernameText = credentials.username
                serverURLText = account.baseURLString
            }
        }
        updateServerStatus()
        rebuildCoordinator()
        if hasServer {
            await refreshLibrary()
            if let currentTrack, coverData == nil {
                Task { await loadArtworkAndLyrics(currentTrack, generation: playGeneration) }
            }
        }
    }

    private func updateServerStatus() {
        if serverAccounts.isEmpty {
            serverStatus = "未配置服务器"
        } else if serverSources.count == serverAccounts.count {
            serverStatus = serverAccounts.count == 1
                ? "已保存服务器：\(serverAccounts[0].host)"
                : "\(serverAccounts.count) 台服务器同时在线"
        } else {
            serverStatus = "\(serverSources.count)/\(serverAccounts.count) 台服务器在线，其余凭证读不到"
        }
    }

    /// 添加一台服务器：真 ping 测试、密码进 Keychain、立即上线并刷新曲库。
    /// 同地址同账号已存在时更新那台（改密码/改名），不重复添加。
    @discardableResult
    public func addServer(name: String, urlText: String, username: String,
                          password: String) async -> Bool {
        errorMessage = nil
        guard let url = Self.validatedServerURL(urlText) else {
            errorMessage = "服务器地址不对：公网要用 https://，局域网可用 http://192.168.x.x"
            return false
        }
        let user = username.trimmingCharacters(in: .whitespaces)
        do {
            let credentials = try SubsonicCredentials(username: user, password: password)
            let existing = serverAccounts.first {
                $0.baseURLString == url.absoluteString && $0.username == user
            }
            let account = ServerAccount(
                id: existing?.id ?? (serverAccounts.isEmpty ? "primary" : UUID().uuidString),
                name: name.trimmingCharacters(in: .whitespaces).isEmpty
                    ? (url.host ?? "音乐服务器")
                    : name.trimmingCharacters(in: .whitespaces),
                baseURLString: url.absoluteString, username: user)
            let source = try SubsonicMusicSource(
                id: account.sourceID, baseURL: url,
                username: user, password: password)
            serverStatus = "正在测试连接…"
            try await source.ping()
            try await credentialStore.save(credentials, for: account.credentialKey)
            if let index = serverAccounts.firstIndex(where: { $0.id == account.id }) {
                serverAccounts[index] = account
            } else {
                serverAccounts.append(account)
            }
            serverSources[account.id] = source
            if account.id == "primary" {
                serverURLText = account.baseURLString
                usernameText = user
            }
            saveServerAccounts()
            updateServerStatus()
            rebuildCoordinator()
            await refreshLibrary()
            return true
        } catch {
            updateServerStatus()
            errorMessage = Self.humanError(error)
            return false
        }
    }

    /// 兼容旧入口：保存并测试第一台服务器。
    public func saveAndTestServer(password: String) async {
        await addServer(name: "", urlText: serverURLText,
                        username: usernameText, password: password)
    }

    public func deleteServer(_ account: ServerAccount) async {
        try? await credentialStore.delete(for: account.credentialKey)
        serverAccounts.removeAll { $0.id == account.id }
        serverSources[account.id] = nil
        // 曲库里这台的内容去掉；收藏/最近保留并带服务器身份，
        // 重新加回同一台（primary）还能播。
        albums.removeAll { $0.sourceID == account.sourceID }
        playlists.removeAll { $0.sourceID == account.sourceID }
        artists.removeAll { $0.sourceID == account.sourceID }
        discoverSongs.removeAll { $0.sourceID == account.sourceID }
        searchResults.removeAll { $0.sourceID == account.sourceID }
        searchAlbums.removeAll { $0.sourceID == account.sourceID }
        searchArtists.removeAll { $0.sourceID == account.sourceID }
        saveServerAccounts()
        updateServerStatus()
        rebuildCoordinator()
    }

    /// 兼容旧入口：删除第一台服务器。
    public func deleteServer() async {
        if let first = serverAccounts.first { await deleteServer(first) }
    }

    private func saveServerAccounts() {
        if let data = try? JSONEncoder().encode(serverAccounts) {
            UserDefaults.standard.set(data, forKey: Self.serverAccountsKey)
        }
    }

    private static func loadServerAccounts() -> [ServerAccount] {
        guard let data = UserDefaults.standard.data(forKey: serverAccountsKey),
              let accounts = try? JSONDecoder().decode([ServerAccount].self, from: data)
        else { return [] }
        return accounts
    }

    // MARK: - 云盘（多云盘账号）

    private func restoreCloudAccounts() async {
        // 旧版单云盘迁移：地址在 UserDefaults、密码在 Keychain primary-webdav，
        // 迁成 primary 账号（sourceID 仍 "webdav"，旧收藏/队列不断），默认扫整个云盘。
        if cloudAccounts.isEmpty,
           let legacyText = UserDefaults.standard.string(forKey: Self.webdavURLKey),
           let legacyURL = Self.validatedServerURL(legacyText),
           let legacyCred = try? await credentialStore.load(for: "primary-webdav") {
            cloudAccounts = [CloudAccount(
                id: "primary", presetID: "generic", name: "云盘",
                baseURLString: legacyURL.absoluteString,
                username: legacyCred.username, selectedRoots: [""])]
            saveCloudAccounts()
        }
        for account in cloudAccounts {
            guard let cred = try? await credentialStore.load(for: account.credentialKey)
            else { continue }
            if account.isNative {
                guard let provider = NativeCloudProvider(presetID: account.presetID)
                else { continue }
                cloudSources[account.id] = NativeCloudMusicSource(
                    provider: provider, credential: cred.password,
                    sourceID: account.sourceID,
                    onCredentialRotated: Self.rotationSaver(
                        store: credentialStore, key: account.credentialKey,
                        username: cred.username))
            } else {
                guard let url = account.baseURL else { continue }
                cloudSources[account.id] = WebDAVMusicSource(
                    baseURL: url, username: cred.username, password: cred.password,
                    sourceID: account.sourceID,
                    allowSelfSigned: account.allowSelfSigned)
            }
            guard let source = cloudSources[account.id] else { continue }
            let indexed = Self.loadTracks(Self.cloudIndexPrefix + account.id)
            if !indexed.isEmpty {
                await source.setIndex(indexed)
                cloudTracks += indexed
            }
        }
        rebuildCoordinator()
        // 没索引但选了目录的账号后台扫一遍，不挡启动。
        for account in cloudAccounts where !account.selectedRoots.isEmpty
            && Self.loadTracks(Self.cloudIndexPrefix + account.id).isEmpty {
            Task { await scanCloudAccount(account.id) }
        }
    }

    /// 阿里 refresh_token 轮换后写回 Keychain 的回调。
    private static func rotationSaver(
        store: SubsonicCredentialStore, key: String, username: String
    ) -> @Sendable (String) async -> Void {
        { rotated in
            if let credentials = try? SubsonicCredentials(
                username: username, password: rotated) {
                try? await store.save(credentials, for: key)
            }
        }
    }

    /// 添加云盘：按预设拼地址、真连测试、密码进 Keychain。成功返回账号，
    /// 调用方接着让用户选目录。失败把人话错误放 errorMessage 并返回 nil。
    public func addCloudAccount(preset: CloudDrivePreset, name: String,
                                serverText: String, username: String,
                                password: String,
                                allowSelfSigned: Bool) async -> CloudAccount? {
        errorMessage = nil
        let user = username.trimmingCharacters(in: .whitespaces)
        if preset.isNative {
            return await addNativeCloudAccount(
                preset: preset, name: name, username: user, credential: password)
        }
        guard let url = preset.resolvedURL(serverText: serverText, username: user),
              Self.validatedServerURL(url.absoluteString) != nil else {
            errorMessage = "云盘地址不对：公网要用 https://，局域网可用 http://192.168.x.x"
            return nil
        }
        do {
            let credentials = try SubsonicCredentials(username: user, password: password)
            let accountID = UUID().uuidString
            let account = CloudAccount(
                id: accountID, presetID: preset.id,
                name: name.trimmingCharacters(in: .whitespaces).isEmpty
                    ? preset.name : name.trimmingCharacters(in: .whitespaces),
                baseURLString: url.absoluteString, username: user,
                allowSelfSigned: allowSelfSigned)
            let source = WebDAVMusicSource(
                baseURL: url, username: user, password: password,
                sourceID: account.sourceID, allowSelfSigned: allowSelfSigned)
            try await source.ping()
            try await credentialStore.save(credentials, for: account.credentialKey)
            cloudAccounts.append(account)
            cloudSources[account.id] = source
            saveCloudAccounts()
            rebuildCoordinator()
            return account
        } catch {
            errorMessage = Self.humanError(error)
            return nil
        }
    }

    /// 私有接口直连添加：token/Cookie 进 Keychain，真连列一次根目录验证。
    private func addNativeCloudAccount(preset: CloudDrivePreset, name: String,
                                       username: String,
                                       credential: String) async -> CloudAccount? {
        let secret = credential.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let provider = NativeCloudProvider(presetID: preset.id),
              !secret.isEmpty else {
            errorMessage = "先填 \(preset.passwordHint)"
            return nil
        }
        do {
            let account = CloudAccount(
                id: UUID().uuidString, presetID: preset.id,
                name: name.trimmingCharacters(in: .whitespaces).isEmpty
                    ? preset.name : name.trimmingCharacters(in: .whitespaces),
                baseURLString: "",
                username: username.isEmpty ? preset.name : username)
            let source = NativeCloudMusicSource(
                provider: provider, credential: secret,
                sourceID: account.sourceID,
                onCredentialRotated: Self.rotationSaver(
                    store: credentialStore, key: account.credentialKey,
                    username: account.username))
            try await source.ping()
            let credentials = try SubsonicCredentials(
                username: account.username, password: secret)
            try await credentialStore.save(credentials, for: account.credentialKey)
            cloudAccounts.append(account)
            cloudSources[account.id] = source
            saveCloudAccounts()
            rebuildCoordinator()
            return account
        } catch {
            errorMessage = Self.humanError(error)
            return nil
        }
    }

    public func deleteCloudAccount(_ account: CloudAccount) async {
        try? await credentialStore.delete(for: account.credentialKey)
        cloudAccounts.removeAll { $0.id == account.id }
        cloudSources[account.id] = nil
        cloudTracks.removeAll { $0.sourceID == account.sourceID }
        UserDefaults.standard.removeObject(forKey: Self.cloudIndexPrefix + account.id)
        saveCloudAccounts()
        rebuildCoordinator()
    }

    /// 保存选定目录并扫描建索引（只扫选的目录）。
    public func setCloudRoots(_ roots: [String], for accountID: String) async {
        guard let index = cloudAccounts.firstIndex(where: { $0.id == accountID }) else { return }
        cloudAccounts[index].selectedRoots = cloudAccounts[index].isNative
            ? CloudAccount.normalizedNativeRoots(roots)
            : CloudAccount.normalizedRoots(roots)
        saveCloudAccounts()
        await scanCloudAccount(accountID)
    }

    public func scanCloudAccount(_ accountID: String) async {
        guard let account = cloudAccounts.first(where: { $0.id == accountID }),
              let source = cloudSources[accountID] else { return }
        scanningAccountID = accountID
        defer { scanningAccountID = nil }
        let tracks = await source.scan(roots: account.selectedRoots)
        cloudTracks.removeAll { $0.sourceID == account.sourceID }
        cloudTracks += tracks
        Self.saveTracks(tracks, Self.cloudIndexPrefix + accountID)
        if let index = cloudAccounts.firstIndex(where: { $0.id == accountID }) {
            cloudAccounts[index].lastScanCount = tracks.count
            cloudAccounts[index].lastScanDate = Date()
            saveCloudAccounts()
        }
    }

    /// 云盘目录浏览（资料库入口 / 选目录）。
    public func cloudList(accountID: String, path: String) async throws -> [WebDAVEntry] {
        guard let source = cloudSources[accountID] else {
            throw MusicSourceError.unsupportedTrack
        }
        return try await source.list(path: path)
    }

    public func cloudTrack(accountID: String, entry: WebDAVEntry) async -> Track? {
        await cloudSources[accountID]?.track(for: entry)
    }

    private func cloudSource(for track: Track) -> (any CloudMusicSource)? {
        cloudSources.values.first { $0.id == track.sourceID }
    }

    private func saveCloudAccounts() {
        if let data = try? JSONEncoder().encode(cloudAccounts) {
            UserDefaults.standard.set(data, forKey: Self.cloudAccountsKey)
        }
    }

    private static func loadCloudAccounts() -> [CloudAccount] {
        guard let data = UserDefaults.standard.data(forKey: cloudAccountsKey),
              let accounts = try? JSONDecoder().decode([CloudAccount].self, from: data)
        else { return [] }
        return accounts
    }

    /// 所有服务器并发刷新，曲库合并；某台某类拉失败保留它旧的那份，
    /// 不被其他服务器冲掉。星标逐台并入我喜欢（带服务器身份）。
    public func refreshLibrary() async {
        let online = serverAccounts.compactMap { account in
            serverSources[account.id].map { (account, $0) }
        }
        guard !online.isEmpty else { return }
        isLoadingLibrary = true
        defer { isLoadingLibrary = false }
        struct Snapshot: Sendable {
            let sourceID: String
            let albums: [Album]?
            let playlists: [Playlist]?
            let artists: [Artist]?
            let discover: [Track]?
            let starred: [Track]?
        }
        let snapshots = await withTaskGroup(of: Snapshot.self, returning: [Snapshot].self) { group in
            for (account, source) in online {
                group.addTask {
                    async let albumsTask = try? source.recentAlbums(limit: 30)
                    async let playlistsTask = try? source.playlists()
                    async let artistsTask = try? source.artists()
                    async let randomTask = try? source.randomSongs(limit: 30)
                    async let starredTask = try? source.starredTracks()
                    return Snapshot(
                        sourceID: account.sourceID,
                        albums: await albumsTask, playlists: await playlistsTask,
                        artists: await artistsTask, discover: await randomTask,
                        starred: await starredTask)
                }
            }
            var collected: [Snapshot] = []
            for await snapshot in group { collected.append(snapshot) }
            return collected
        }
        // 按账号顺序合并，货架顺序稳定。
        func merged<T>(_ keyPath: KeyPath<Snapshot, [T]?>,
                       old: [T], sourceID: (T) -> String) -> [T] {
            var result: [T] = []
            for account in serverAccounts {
                guard let snapshot = snapshots.first(where: { $0.sourceID == account.sourceID })
                else {
                    result += old.filter { sourceID($0) == account.sourceID }
                    continue
                }
                result += snapshot[keyPath: keyPath]
                    ?? old.filter { sourceID($0) == account.sourceID }
            }
            return result
        }
        albums = merged(\.albums, old: albums) { $0.sourceID }
        playlists = merged(\.playlists, old: playlists) { $0.sourceID }
        artists = merged(\.artists, old: artists) { $0.sourceID }
        discoverSongs = merged(\.discover, old: discoverSongs) { $0.sourceID }
        var mergedFavorites = favorites
        var favoritesChanged = false
        for account in serverAccounts {
            guard let starred = snapshots.first(where: { $0.sourceID == account.sourceID })?.starred
            else { continue }
            for track in starred {
                if let index = mergedFavorites.firstIndex(where: { $0.id == track.id }) {
                    mergedFavorites[index] = track
                } else {
                    mergedFavorites.append(track)
                }
                favoritesChanged = true
            }
        }
        if favoritesChanged {
            favorites = mergedFavorites
            Self.saveTracks(favorites, Self.favoritesKey)
        }
    }

    public func artistAlbums(_ artist: Artist) async -> [Album] {
        if artist.sourceID == localSource.id {
            return localAlbums.filter { $0.artist == artist.name }
        }
        if Self.isCloudSourceID(artist.sourceID) {
            return cloudAlbums.filter { $0.artist == artist.name }
        }
        guard let source = serverSource(forSourceID: artist.sourceID) else { return [] }
        do { return try await source.artistAlbums(artist) }
        catch { errorMessage = Self.humanError(error); return [] }
    }

    public func albumTracks(_ album: Album) async -> [Track] {
        if album.sourceID == localSource.id {
            return localTracks.filter {
                $0.artist == album.artist && ($0.album ?? "未知专辑") == album.title
            }.sorted { ($0.trackNumber ?? 0) < ($1.trackNumber ?? 0) }
        }
        if Self.isCloudSourceID(album.sourceID) {
            return cloudTracks.filter {
                $0.sourceID == album.sourceID && $0.artist == album.artist
                    && ($0.album ?? "云盘") == album.title
            }
        }
        guard let source = serverSource(forSourceID: album.sourceID) else { return [] }
        do { return try await source.albumTracks(album) }
        catch { errorMessage = Self.humanError(error); return [] }
    }

    public func playlistTracks(_ playlist: Playlist) async -> [Track] {
        guard let source = serverSource(forSourceID: playlist.sourceID) else { return [] }
        do { return try await source.playlistTracks(playlist) }
        catch { errorMessage = Self.humanError(error); return [] }
    }

    public func coverURL(for track: Track, size: Int = 300) async -> URL? {
        guard let source = serverSource(forSourceID: track.sourceID) else { return nil }
        let artID = track.coverArtID ?? track.sourceTrackID
        guard !artID.isEmpty else { return nil }
        return await source.coverURL(coverArtID: artID, size: size)
    }

    // MARK: - 封面缓存

    /// 缓存 key：来源（服务器带主机名，换服务器不串图）+ coverArtID/歌曲 id + 尺寸。
    /// serverURLText 在 init 就从 UserDefaults 读好，服务器还没恢复时
    /// key 也稳定，启动列表能直接命中磁盘缓存。
    private func coverCacheKey(sourceID: String, artID: String?, fallbackID: String,
                               kind: String, size: Int) -> String {
        var source = sourceID
        if ServerAccount.isServerSourceID(sourceID) {
            // 每台服务器带自己的主机名，封面不串；primary 主机名与旧版
            // serverURLText 相同，旧缓存 key 不变、照样命中。账号还没恢复
            // 时 primary 回退读 serverURLText，启动列表先命中磁盘。
            let host = serverAccounts.first(where: { $0.sourceID == sourceID })?.host
                ?? (sourceID == "subsonic"
                    ? Self.validatedServerURL(serverURLText)?.host : nil)
            if let host { source = "\(sourceID)@\(host)" }
        }
        let art = (artID?.isEmpty == false) ? artID! : fallbackID
        return "v1|\(kind)|\(source)|\(art)|\(size)"
    }

    public func refreshCoverCacheSize() async {
        coverCacheBytes = await coverCache.diskUsageBytes()
    }

    public func clearCoverCache() async {
        await coverCache.clear()
        coverCacheBytes = 0
    }

    /// 封面获取统一走两级缓存：命中直接返回不请求；未命中才按来源取，
    /// 成功写盘，失败负缓存短时。来源还没就绪（服务器/云盘未恢复）时
    /// 不写负缓存，避免启动瞬间把封面毒化半小时。
    public func coverData(for track: Track, size: Int = 300) async -> Data? {
        let key = coverCacheKey(sourceID: track.sourceID, artID: track.coverArtID,
                                fallbackID: track.sourceTrackID, kind: "track", size: size)
        if let cached = await coverCache.data(forKey: key) { return cached }
        if track.sourceID == localSource.id {
            if coverCache.isNegativeCached(forKey: key) { return nil }
            let data = await localSource.artworkData(for: track)
            if let data { coverCache.store(data, forKey: key) }
            else { coverCache.storeNegative(forKey: key) }
            return data
        }
        if Self.isCloudSourceID(track.sourceID) {
            guard let source = cloudSource(for: track) else { return nil }
            if coverCache.isNegativeCached(forKey: key) { return nil }
            let data = await source.coverData(for: track)
            if let data { coverCache.store(data, forKey: key) }
            else { coverCache.storeNegative(forKey: key) }
            return data
        }
        return await coverData(sourceID: track.sourceID,
                               candidates: [track.coverArtID, track.sourceTrackID, track.albumID],
                               cacheKey: key, size: size)
    }

    public func coverData(for album: Album, size: Int = 300) async -> Data? {
        if album.sourceID == localSource.id {
            if let track = localTracks.first(where: {
                $0.artist == album.artist && ($0.album ?? "未知专辑") == album.title
            }) {
                return await coverData(for: track, size: size)
            }
            return nil
        }
        if Self.isCloudSourceID(album.sourceID),
           let track = cloudTracks.first(where: {
               $0.sourceID == album.sourceID && $0.artist == album.artist
                   && ($0.album ?? "云盘") == album.title
           }) {
            return await coverData(for: track, size: size)
        }
        let key = coverCacheKey(sourceID: album.sourceID, artID: album.coverArtID,
                                fallbackID: album.sourceAlbumID, kind: "album", size: size)
        return await coverData(sourceID: album.sourceID,
                               candidates: [album.coverArtID, album.sourceAlbumID],
                               cacheKey: key, size: size)
    }

    public func coverData(for playlist: Playlist, size: Int = 300) async -> Data? {
        let key = coverCacheKey(sourceID: playlist.sourceID, artID: playlist.coverArtID,
                                fallbackID: playlist.sourcePlaylistID, kind: "playlist", size: size)
        return await coverData(sourceID: playlist.sourceID,
                               candidates: [playlist.coverArtID, playlist.sourcePlaylistID],
                               cacheKey: key, size: size)
    }

    /// 服务器封面下载：coverArtID 为空/失效时依次用歌曲 id、专辑 id 兜底
    /// （Subsonic getCoverArt 的 id 可为歌曲/专辑 id），失败重试一次，
    /// 校验是真图片才返回，不把错误页当封面。成功写盘、失败负缓存。
    private func coverData(sourceID: String, candidates: [String?],
                           cacheKey: String, size: Int) async -> Data? {
        if let cached = await coverCache.data(forKey: cacheKey) { return cached }
        guard let source = serverSource(forSourceID: sourceID) else { return nil }
        if coverCache.isNegativeCached(forKey: cacheKey) { return nil }
        var seen = Set<String>()
        for candidate in candidates {
            guard let candidate, !candidate.isEmpty, seen.insert(candidate).inserted,
                  let url = await source.coverURL(coverArtID: candidate, size: size)
            else { continue }
            for attempt in 0..<2 {
                if attempt > 0 { try? await Task.sleep(nanoseconds: 400_000_000) }
                guard let (data, response) = try? await URLSession.shared.data(from: url),
                      let http = response as? HTTPURLResponse,
                      (200..<300).contains(http.statusCode),
                      data.count > 100, data.count < 5_000_000,
                      Self.isImageData(data) else { continue }
                coverCache.store(data, forKey: cacheKey)
                return data
            }
        }
        coverCache.storeNegative(forKey: cacheKey)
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
        // 每台服务器各发一次 search3 并发搜：一台挂了不影响其他台和
        // 本地/云盘。专辑/艺人走 catalog 合并，歌曲交给统一曲库与
        // 本地/多云盘合并去重（同歌多来源只显示一行，带来源标记）。
        var serverTracks: [Track] = []
        var foundAlbums: [Album] = []
        var foundArtists: [Artist] = []
        let online = serverAccounts.compactMap { account in
            serverSources[account.id].map { (account, $0) }
        }
        if !online.isEmpty {
            struct CatalogResult: Sendable {
                let index: Int
                let catalog: SearchCatalog?
                let errorText: String?
            }
            let catalogResults = await withTaskGroup(
                of: CatalogResult.self, returning: [CatalogResult].self
            ) { group in
                for (index, pair) in online.enumerated() {
                    group.addTask {
                        do {
                            return CatalogResult(
                                index: index,
                                catalog: try await pair.1.searchCatalog(q),
                                errorText: nil)
                        } catch {
                            return CatalogResult(
                                index: index, catalog: nil,
                                errorText: AppModel.humanError(error))
                        }
                    }
                }
                var collected: [CatalogResult] = []
                for await result in group { collected.append(result) }
                return collected.sorted { $0.index < $1.index }
            }
            for result in catalogResults {
                if let catalog = result.catalog {
                    serverTracks += catalog.tracks
                    foundAlbums += catalog.albums
                    foundArtists += catalog.artists
                }
            }
            // 全部服务器都失败才报错；部分失败不挡其他来源结果。
            if catalogResults.allSatisfy({ $0.catalog == nil }),
               let firstError = catalogResults.first?.errorText {
                errorMessage = firstError
            }
        }
        var searchSources: [any MusicSource] = [localSource]
        // 每台服务器一个静态源，id 用各自 sourceID，去重不串台。
        for account in serverAccounts {
            searchSources.append(StaticMusicSource(
                id: account.sourceID,
                tracks: serverTracks.filter { $0.sourceID == account.sourceID }))
        }
        searchSources += cloudSources.values.map { $0 as any MusicSource }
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
        foundAlbums += cloudAlbums.filter {
            $0.title.lowercased().contains(needle) || $0.artist.lowercased().contains(needle)
        }
        foundArtists += localArtists.filter { $0.name.lowercased().contains(needle) }
        var seenCloudArtists = Set<String>()
        for track in cloudTracks where track.artist.lowercased().contains(needle)
            && seenCloudArtists.insert("\(track.sourceID)|\(track.artist)").inserted
            && !foundArtists.contains(where: {
                $0.sourceID == track.sourceID && $0.name == track.artist
            }) {
            foundArtists.append(Artist(sourceID: track.sourceID,
                                       sourceArtistID: track.artist,
                                       name: track.artist))
        }
        searchResults = results
        searchAlbums = foundAlbums
        searchArtists = foundArtists
        if results.isEmpty && foundAlbums.isEmpty && foundArtists.isEmpty && errorMessage == nil {
            errorMessage = hasServer ? "没搜到" : "没搜到。先在设置里配服务器，或导入本地歌曲"
        }
    }

    /// 下载服务器歌曲到本地曲库，离线也能播。
    public func download(_ track: Track) async {
        guard track.sourceID != localSource.id, !isDownloading else { return }
        if Self.isCloudSourceID(track.sourceID) {
            guard let source = cloudSource(for: track) else { return }
            isDownloading = true
            defer { isDownloading = false }
            do {
                let data = try await source.downloadData(for: track)
                var ext = (track.sourceTrackID as NSString).pathExtension
                if ext.isEmpty, let ref = NativeCloudRef.decode(track.sourceTrackID) {
                    ext = (ref.name as NSString).pathExtension
                }
                localTracks = try await localSource.saveDownloaded(
                    data, suggestedName: "\(track.artist) - \(track.title).\(ext.isEmpty ? "mp3" : ext)")
            } catch {
                errorMessage = "下载失败：\(Self.humanError(error))"
            }
            return
        }
        guard let source = serverSource(forSourceID: track.sourceID) else { return }
        isDownloading = true
        defer { isDownloading = false }
        do {
            let url = try await source.streamURL(for: track)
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
        if let track = currentTrack,
           let source = serverSource(forSourceID: track.sourceID) {
            Task { await source.scrobble(track, submission: true) }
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
            if let source = serverSource(forSourceID: track.sourceID) {
                Task { await source.scrobble(track, submission: false) }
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
            let data = await coverData(for: track, size: 600)
            let localLyrics = await localSource.lyrics(for: track)
            guard generation == playGeneration else { return }
            coverData = data; lyrics = localLyrics
        } else if Self.isCloudSourceID(track.sourceID), let source = cloudSource(for: track) {
            let data = await coverData(for: track, size: 600)
            let remoteLyrics = await source.lyrics(for: track)
            guard generation == playGeneration else { return }
            coverData = data; lyrics = remoteLyrics
        } else if let source = serverSource(forSourceID: track.sourceID) {
            let url = await coverURL(for: track, size: 600)
            let remoteLyrics = await source.lyrics(for: track)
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
        // 所有服务器 + 所有云盘同时在线，播放按 track.sourceID 路由。
        sources += serverAccounts.compactMap { serverSources[$0.id] }
            .map { $0 as any MusicSource }
        sources += cloudSources.values.map { $0 as any MusicSource }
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

    nonisolated static func humanError(_ error: Error) -> String {
        switch error {
        case MusicSourceError.unauthorized: return "账号或密码不对，或登录态已失效，重新填 token / Cookie"
        case MusicSourceError.invalidServerURL: return "服务器地址不对：公网 https，局域网 http"
        case MusicSourceError.serverUnavailable: return "连不上服务器，检查地址和网络"
        case MusicSourceError.malformedResponse: return "服务器返回看不懂，可能不是 Subsonic 服务"
        case MusicSourceError.unsupportedTrack: return "这首歌的来源不可用"
        case let MusicSourceError.providerError(code, message):
            return code == 40 ? "账号或密码不对" : "服务器报错：\(message)"
        case AudioPlaybackEngineError.readinessTimedOut: return "歌曲加载超时，换一首或检查网络"
        case AudioPlaybackEngineError.itemFailed: return "这首歌放不了，音频地址或格式有问题"
        case let urlError as URLError
            where [.serverCertificateUntrusted, .serverCertificateHasBadDate,
                   .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid]
                .contains(urlError.code):
            return "服务器 https 证书不受信任（多半是自签证书）。确认是自己的服务器后，添加云盘时打开「允许自签证书」再连"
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
