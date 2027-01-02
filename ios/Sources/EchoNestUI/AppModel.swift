import Foundation
import PlaybackCore
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(Combine)
import Combine
import Network
import AVFoundation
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

/// 播放时钟单独发布：position 每 0.25 秒变一次，若挂在 AppModel 上，
/// 所有 @ObservedObject 页面（TabView 四页常驻）都会跟着重渲染，
/// 900 首列表每秒重排四次，整个 app 卡。只有播放页观察它。
@MainActor
public final class PlaybackClock: ObservableObject {
    @Published public var position: Double = 0
    @Published public var duration: Double = 0
    public init() {}
}

/// App 层状态：接 PlaybackCore，不重写核心。密码只进 Keychain，
/// UserDefaults 只存非秘密的服务器地址与偏好。
@MainActor
public final class AppModel: ObservableObject {
    public let clock = PlaybackClock()
    /// 歌词舞台桥：位置 tick 只进控制器，不发布 SwiftUI 状态，
    /// 900 首列表不跟着重排（与 PlaybackClock 同一条规矩）。
    let lyricsStage = MelismaLyricsBridge()
    private var suppressLyricsSync = false
    public var position: Double {
        get { clock.position }
        set {
            clock.position = newValue
            if !suppressLyricsSync { syncLyricsStage() }
        }
    }
    public var duration: Double {
        get { clock.duration }
        set {
            clock.duration = newValue
            lyricsStage.setDuration(newValue)
        }
    }
    @Published public private(set) var currentTrack: Track? {
        didSet {
            if oldValue?.id != currentTrack?.id {
                loadLyricsOffset()
                updateCurrentQuality()
            }
        }
    }
    /// 当前歌曲真实音质（实际流/文件参数探测，拿不到为 nil 不虚标）。
    @Published public internal(set) var currentQualityText: String?
    var qualityTask: Task<Void, Never>?
    /// 行音质缓存（所有来源真探测结果，落盘），列表行同步读。
    @Published public internal(set) var rowQualityCache: [String: String] = [:]
    var rowQualityInFlight: Set<String> = []
    var rowQualityQueue: [Track] = []
    var rowQualityQueued: Set<String> = []
    var rowQualityActive = 0
    var rowQualityNegativeUntil: [String: Date] = [:]
    var rowQualityCacheLoaded = false
    var rowQualitySaveTask: Task<Void, Never>?
    @Published public private(set) var isPlaying = false {
        didSet {
            syncLyricsStage()
        }
    }
    @Published public private(set) var isPreparing = false {
        didSet { syncLyricsStage() }
    }
    @Published public private(set) var isBuffering = false {
        didSet { syncLyricsStage() }
    }

    /// 歌词时钟的真实走停：缓冲/准备中不算在播。
    private var lyricsStagePlaying: Bool {
        isPlaying && !isBuffering && !isPreparing
    }

    /// Apple Music 走系统播放器、倍速不生效，歌词时钟按 1 倍走，
    /// 不然逐字高亮会跑在声音前面再被轮询拽回。
    private var lyricsStageRate: Double {
        currentTrack?.sourceID.hasPrefix("appleMusic:") == true
            ? 1 : playbackRate
    }

    private func syncLyricsStage(seek: Bool = false, cascade: Bool = false) {
        lyricsStage.sync(
            position: position, playing: lyricsStagePlaying,
            rate: lyricsStageRate, offset: lyricsTimeOffset,
            seek: seek, cascade: cascade)
    }
    @Published public private(set) var errorMessage: String? {
        didSet {
            // 切歌/切页取消旧任务不是错误，绝不显示黄字。
            if let errorMessage,
               errorMessage.isEmpty || errorMessage.contains("CancellationError") {
                self.errorMessage = nil
            }
        }
    }
    /// 播放专属错误，只给播放页橙字/歌词空态看。搜索、加服务器、云盘
    /// 扫描等非播放错误写 errorMessage/searchErrorMessage，绝不串进
    /// 播放页和迷你条（build55“没搜到”串到封面下和副标题的根因）。
    @Published public private(set) var playbackErrorMessage: String? {
        didSet {
            if let playbackErrorMessage,
               playbackErrorMessage.isEmpty
                || playbackErrorMessage.contains("CancellationError") {
                self.playbackErrorMessage = nil
            }
        }
    }
    /// 手动操作的结果提示（导入/保存/手动匹配等），根视图渲染成
    /// 顶部小条自动消失，不弹模态弹窗。后台完成（自动匹配、
    /// 下载队列下完）不写它，静默完成。
    @Published public var importNotice: String? {
        didSet {
            if let importNotice, importNotice.contains("CancellationError") {
                self.importNotice = nil
            }
        }
    }
    /// 搜索专属空态/失败文案，只给搜索页看。绝不写全局 errorMessage：
    /// 迷你条副标题和播放页都读 errorMessage，搜索“没搜到”会串过去
    /// 盖掉当前歌的歌手名（build55 真机 bug）。
    @Published public private(set) var searchErrorMessage: String?
    @Published public private(set) var searchResults: [Track] = []
    /// 搜索同歌多来源：preferred track.id -> 全部 variants（可切换来源）。
    @Published public private(set) var searchVariants: [String: [Track]] = [:]
    @Published public private(set) var activeDownloadTrack: Track?
    @Published public var localTracks: [Track] = [] {
        didSet {
            localTrackSourceIDs = Set(localTracks.map(\.sourceTrackID))
            invalidateDerivedLibrary()
        }
    }
    private var localTrackSourceIDs: Set<String> = []
    /// 本地封面变更计数：封面视图 task id 带上它，换封面后列表立刻刷新。
    @Published public private(set) var localCoverRevision = 0
    @Published public private(set) var albums: [Album] = [] { didSet { invalidateDerivedLibrary() } }
    @Published public private(set) var artists: [Artist] = [] { didSet { invalidateDerivedLibrary() } }
    @Published public private(set) var discoverSongs: [Track] = [] { didSet { cachedAllSongs = nil; cachedShufflePool = nil } }
    @Published public private(set) var searchAlbums: [Album] = []
    @Published public private(set) var searchArtists: [Artist] = []
    @Published public private(set) var searchPlaylists: [Playlist] = []
    @Published public private(set) var playlists: [Playlist] = []
    /// 主页货架（getAlbumList2 recent/frequent + getStarred2，Jellyfin 对应查询）。
    @Published public var recentlyPlayedAlbums: [Album] = []
    @Published public private(set) var frequentAlbums: [Album] = []
    @Published public private(set) var starredAlbums: [Album] = [] {
        didSet { cachedFavoriteAlbums = nil }
    }
    @Published public private(set) var starredArtists: [Artist] = [] {
        didSet { cachedFavoriteArtists = nil; cachedStationArtists = nil }
    }
    /// 曲库刷新失败提示（主页横幅+重试），成功刷新后清空。
    @Published public private(set) var libraryError: String?
    @Published public private(set) var isLoadingLyrics = false
    /// 专辑/歌手星标（本地记录 + 服务器 star 同步，刷新时与服务器对齐）。
    @Published public private(set) var favoriteAlbumIDs: Set<String> = [] {
        didSet { cachedFavoriteAlbums = nil }
    }
    @Published public private(set) var favoriteArtistIDs: Set<String> = [] {
        didSet { cachedFavoriteArtists = nil; cachedStationArtists = nil }
    }
    /// 离线模式：只显示/播放本地与已下载内容。
    @Published public var offlineMode: Bool {
        didSet {
            if oldValue && !offlineMode { Task { await autoRefreshIfNeeded() } }
            cachedShufflePool = nil
            cachedStationArtists = nil
            UserDefaults.standard.set(offlineMode, forKey: Self.offlineKey)
            // 关离线立刻补拉，不等用户下拉。
            if !offlineMode && restoreStarted {
                Task { await autoRefreshIfNeeded() }
            }
        }
    }
    @Published public private(set) var isDownloading = false
    @Published public var onboardingDone: Bool {
        didSet { UserDefaults.standard.set(onboardingDone, forKey: Self.onboardingKey) }
    }
    @Published public var favorites: [Track] = [] {
        didSet {
            favoriteTrackIDs = Set(favorites.map(\.id))
            cachedAllSongs = nil
            cachedShufflePool = nil
        }
    }
    private var favoriteTrackIDs: Set<String> = []
    @Published public var recent: [Track] = [] { didSet { cachedAllSongs = nil; cachedStationArtists = nil } }
    @Published public var lyrics: Lyrics? {
        didSet {
            lyricsStage.updateLyrics(
                lyrics, position: position, playing: lyricsStagePlaying,
                rate: lyricsStageRate, offset: lyricsTimeOffset,
                duration: duration)
            refreshLyricsTranslation()
        }
    }
    /// 歌词翻译开关（播放页/设置共用，默认开）。
    @Published public var lyricsTranslationEnabled: Bool {
        didSet {
            UserDefaults.standard.set(
                lyricsTranslationEnabled, forKey: Self.lyricsTranslationKey)
            refreshLyricsTranslation()
        }
    }
    /// 当前歌词译文（原文行 -> 译文），静态歌词列表用。
    @Published public private(set) var translatedLyricLines: [String: String] = [:]
    /// 当前这首歌有没有可显示的译文（源自带或已译出）。播放页的翻译
    /// 入口按它显隐：没有译文的歌不摆一个点了没反应的按钮。
    @Published public private(set) var lyricsTranslationAvailable = false
    /// 播放页/设置判断翻译入口用。
    public var hasLyricsTranslation: Bool { lyricsTranslationAvailable }
    private var translationTask: Task<Void, Never>?
    private var translationFingerprint = ""
    /// 这一份译文的机翻已经跑完（缓存命中才可直接复用，否则中途取消/
    /// 关开关后重新打开会永远补不上缺的行）。
    private var translationFinished = false

    /// 歌词/开关变化时取译文：失败静默，原文照常显示。
    /// 关开关时保留数据只停显示——入口按「有没有译文」仍在，能再打开；
    /// 换歌时旧译文一并作废，不串台。
    private func refreshLyricsTranslation() {
        translationTask?.cancel()
        guard let lyrics, !lyrics.lines.isEmpty else {
            translatedLyricLines = [:]
            translationFingerprint = ""
            translationFinished = false
            lyricsTranslationAvailable = false
            lyricsStage.applyTranslations([:], enabled: false)
            return
        }
        let lines = lyrics.lines.map(\.text)
        let fingerprint = lines.joined(separator: "\n")
            + "|" + (lyrics.translatedRawText ?? "")
        // 同一首歌才沿用内存里的译文（可能已含机翻）。
        let sameSong = fingerprint == translationFingerprint
        // 换歌时旧译文/入口状态一并作废，不把上一首的「有译文」留给下一首。
        var pool: [String: String] = sameSong ? translatedLyricLines : [:]
        // 源自带译文先上（网易云 tlyric / QQ trans），不用等机器翻译。
        let native = LyricsTranslator.nativeMap(for: lyrics)
        for (k, v) in native { pool[k] = v }
        translatedLyricLines = pool
        translationFingerprint = fingerprint
        if sameSong {
            if !native.isEmpty { lyricsTranslationAvailable = true }
        } else {
            translationFinished = false
            lyricsTranslationAvailable = !native.isEmpty
        }
        guard lyricsTranslationEnabled else {
            // 关着：已有译文留着不显示，也不再机翻。
            lyricsStage.applyTranslations(pool, enabled: false)
            return
        }
        if sameSong, translationFinished {
            if !pool.isEmpty {
                lyricsStage.applyTranslations(pool, enabled: true)
            }
            return
        }
        translationFinished = false
        if !native.isEmpty {
            lyricsStage.applyTranslations(pool, enabled: true)
        }
        let missing = lines.filter {
            native[$0.trimmingCharacters(
                in: .whitespacesAndNewlines)] == nil
        }
        guard LyricsTranslator.needsTranslation(lines: missing) else {
            // 全部行都有源译文（或都是不需要翻译的行）：算跑完。
            translationFinished = true
            if !pool.isEmpty {
                lyricsTranslationAvailable = true
                lyricsStage.applyTranslations(pool, enabled: true)
            }
            return
        }
        // 播放即触发源译文快取（网易云/QQ 并行），不等整首匹配
        // 队列串行搜八源；当前行附近优先机翻，先出看得见的译文。
        let trackSnapshot = currentTrack
        let lyricsSnapshot = lyrics
        let activeIndex = lyrics.activeLineIndex(
            at: position + lyricsTimeOffset) ?? 0
        let orderedMissing = missing.sorted { a, b in
            let ia = lines.firstIndex(of: a) ?? 0
            let ib = lines.firstIndex(of: b) ?? 0
            return abs(ia - activeIndex) < abs(ib - activeIndex)
        }
        translationTask = Task { [weak self] in
            if native.isEmpty, let trackSnapshot {
                if let raw = await OnlineMetadataService()
                    .fastTranslatedLyrics(
                        title: trackSnapshot.title,
                        artist: trackSnapshot.artist,
                        album: trackSnapshot.album,
                        duration: trackSnapshot.durationSeconds.map(Double.init)),
                   let self, !Task.isCancelled,
                   self.translationFingerprint == fingerprint,
                   self.lyricsTranslationEnabled {
                    let fast = LyricsTranslator.nativeMap(
                        for: lyricsSnapshot.withTranslatedRawText(raw))
                    if !fast.isEmpty {
                        var merged = fast
                        for (k, v) in self.translatedLyricLines { merged[k] = v }
                        self.translatedLyricLines = merged
                        self.lyricsTranslationAvailable = true
                        self.lyricsStage.applyTranslations(merged, enabled: true)
                    }
                }
            }
            let map = await LyricsTranslator.translate(
                lines: orderedMissing,
                onPartial: { partial in
                    Task { @MainActor [weak self] in
                        guard let self,
                              self.translationFingerprint == fingerprint,
                              self.lyricsTranslationEnabled else { return }
                        var merged = native
                        for (k, v) in self.translatedLyricLines {
                            merged[k] = v
                        }
                        for (k, v) in partial { merged[k] = v }
                        self.translatedLyricLines = merged
                        self.lyricsTranslationAvailable = true
                        self.lyricsStage.applyTranslations(
                            merged, enabled: true)
                    }
                })
            guard let self, !Task.isCancelled,
                  self.translationFingerprint == fingerprint,
                  self.lyricsTranslationEnabled else { return }
            var merged = native
            for (k, v) in self.translatedLyricLines { merged[k] = v }
            for (k, v) in map { merged[k] = v }
            self.translatedLyricLines = merged
            self.translationFinished = true
            if !merged.isEmpty {
                self.lyricsTranslationAvailable = true
                self.lyricsStage.applyTranslations(merged, enabled: true)
            }
        }
    }
    /// 歌词时间偏移（秒，播放页更多菜单 ±0.2 调节）：高亮按
    /// position + offset 找行，点行 seek 到 line.time - offset。
    @Published public var lyricsTimeOffset: Double {
        didSet {
            saveLyricsOffset()
            syncLyricsStage(seek: true)
        }
    }
    @Published public private(set) var coverURL: URL?
    @Published public private(set) var coverData: Data? {
        didSet { lyricsStage.updateArtwork(data: coverData) }
    }
    @Published public private(set) var isSearching = false
    @Published public private(set) var isLoadingLibrary = false
    @Published public private(set) var serverStatus: String = "未配置服务器"
    /// Apple Music 授权/订阅状态文案（设置页显示）。
    @Published public private(set) var appleMusicStatus: String =
        AppleMusicSource.authorizationText()
    @Published public var shuffle: Bool {
        didSet {
            UserDefaults.standard.set(shuffle, forKey: Self.shuffleKey)
            // 开关随机都从新一轮开始，不沿用上一轮的已播记录。
            if shuffle != oldValue { shufflePlayed.removeAll() }
        }
    }
    @Published public var repeatMode: RepeatMode {
        didSet { UserDefaults.standard.set(repeatMode.rawValue, forKey: Self.repeatKey) }
    }
    @Published public var playbackRate: Double {
        didSet {
            UserDefaults.standard.set(playbackRate, forKey: Self.rateKey)
            syncLyricsStage()
            engine?.setRate(Float(playbackRate))
            engine?.eqSettings = eqSettings
            engine?.crossfadeSeconds = crossfadeSeconds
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
    @Published public private(set) var cloudTracks: [Track] = [] { didSet { invalidateDerivedLibrary() } }
    @Published public private(set) var scanningAccountIDs: Set<String> = []
    /// 兼容旧界面读法；多账号同时扫描时以 scanningAccountIDs 为准。
    public var scanningAccountID: String? { scanningAccountIDs.first }
    /// 音频缓存设置（默认开、默认上限 2GB），设置页可改。
    @Published public var audioCacheEnabled: Bool {
        didSet {
            UserDefaults.standard.set(audioCacheEnabled, forKey: Self.audioCacheEnabledKey)
            Task { await audioCache.configure(
                isEnabled: audioCacheEnabled, maxBytes: audioCacheMaxBytes) }
        }
    }
    @Published public var audioCacheMaxBytes: Int64 {
        didSet {
            UserDefaults.standard.set(audioCacheMaxBytes, forKey: Self.audioCacheMaxKey)
            Task { await audioCache.configure(
                isEnabled: audioCacheEnabled, maxBytes: audioCacheMaxBytes) }
        }
    }
    @Published public private(set) var audioCacheBytes: Int64 = 0
    // build21
    @Published public var eqSettings: EQSettings = .off { didSet { saveEQ() } }
    @Published public var sleepEndDate: Date?
    @Published public var sleepAfterTrack = false
    @Published public var crossfadeSeconds: Double = 0 { didSet { UserDefaults.standard.set(crossfadeSeconds, forKey: "echonest.crossfade"); engine?.crossfadeSeconds = crossfadeSeconds } }
    @Published public var gaplessEnabled: Bool = true { didSet { UserDefaults.standard.set(gaplessEnabled, forKey: "echonest.gapless") } }
    /// 智能 AutoMix：分析节拍/调性/能量选混音点与淡化时长。
    /// 开着时接管队列自动切歌过渡，固定秒数交叉淡化不再叠加。
    @Published public var autoMixEnabled: Bool = true { didSet { UserDefaults.standard.set(autoMixEnabled, forKey: "echonest.autoMix") } }
    /// 当前过渡计划说明（队列页显示，让用户知道这次怎么混）。
    @Published public private(set) var autoMixSummary: String?
    @Published public var themeAccent: ThemeAccent = .blue { didSet { UserDefaults.standard.set(themeAccent.rawValue, forKey: "echonest.accent") } }
    @Published public var downloadQueueTracks: [Track] = []
    @Published public var downloadsPaused = false
    @Published public var statsRevision = 0
    public let statsStore = PlayStatsStore(fileURL: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.appendingPathComponent("echonest-stats.json"))
    var sleepTask: Task<Void, Never>?
    var crossfadeTriggeredFor: String?
    var autoMixTriggeredFor: String?
    var autoMixPlanPair: String?
    var autoMixPlan: AutoMixPlan?
    var autoMixPreparingPair: String?
    var pendingAutoMixFade: Double = 0
    var preloadedFor: String?
    var statsSessionID: UUID?
    var statsLastPosition: Double?

    private static let serverURLKey = "echonest.serverURL"
    private static let legacyServerURLKey = "soda.serverURL"
    private static let shuffleKey = "echonest.shuffle"
    private static let repeatKey = "echonest.repeat"
    private static let rateKey = "echonest.rate"
    private static let favoritesKey = "echonest.favorites"
    private static let onboardingKey = "echonest.onboardingDone"
    private static let queueKey = "echonest.queueSnapshot"
    /// 本地歌曲断点续播（按歌 id 存上次位置；只服务本地文件源）。
    private static let resumeKey = "echonest.resumePositions"
    /// 播到一半时最多每 2 秒更新一次断点，避免每个时钟 tick 都写 UserDefaults。
    private static let resumeRecordInterval: TimeInterval = 2
    private static let recentKey = "echonest.recent"
    private static let serverAccountsKey = "echonest.serverAccounts"
    private static let groupHomeKey = "echonest.groupHomeByServer"
    private static let webdavURLKey = "echonest.webdavURL"
    private static let cloudAccountsKey = "echonest.cloudAccounts"
    private static let cloudIndexPrefix = "echonest.cloudIndex."
    private static let audioCacheEnabledKey = "echonest.audioCacheEnabled"
    private static let audioCacheMaxKey = "echonest.audioCacheMaxBytes"
    private static let downloadMapKey = "echonest.downloadMap"
    private static let offlineKey = "echonest.offlineMode"
    private static let favoriteAlbumsKey = "echonest.favoriteAlbumIDs"
    private static let favoriteArtistsKey = "echonest.favoriteArtistIDs"
    private static let lyricsOffsetKey = "echonest.lyricsOffsetByTrack"

    private var lyricsOffsetID: String? { currentTrack.map { "\($0.sourceID)|\($0.id)" } }

    private func saveLyricsOffset() {
        guard let id = lyricsOffsetID else { return }
        var table = UserDefaults.standard.dictionary(forKey: Self.lyricsOffsetKey) as? [String: Double] ?? [:]
        table[id] = abs(lyricsTimeOffset) > 0.01 ? lyricsTimeOffset : nil
        UserDefaults.standard.set(table, forKey: Self.lyricsOffsetKey)
    }

    private func loadLyricsOffset() {
        let table = UserDefaults.standard.dictionary(forKey: Self.lyricsOffsetKey) as? [String: Double] ?? [:]
        lyricsTimeOffset = lyricsOffsetID.flatMap { table[$0] } ?? 0
    }
    private static let lyricsTranslationKey = "echonest.lyricsTranslation"

    private let credentialStore = SubsonicCredentialStore()
    public let localSource = LocalMusicSource()
    var engine: AVPlayerEngine?
    private var coordinator: PlaybackCoordinator?
    /// 账号 id -> 服务器源，多个同时在线。
    private var serverSources: [String: any ServerMusicSource] = [:]
    private var cloudSources: [String: any CloudMusicSource] = [:]
    /// 派生专辑/歌手缓存：播放进度每 0.25 秒发布一次会让所有页面重渲染，
    /// allAlbums/allArtists 若每次现算（云盘上万首排序）整个 app 都卡。
    /// 只在曲库变化时失效重算。
    private var coverInFlight: [String: Task<Data?, Never>] = [:]
    private var cachedAllAlbums: [Album]?
    private var cachedAllArtists: [Artist]?
    private var cachedAllSongs: [Track]?
    private var cachedDownloadedTracks: [Track]?
    private var cachedFavoriteAlbums: [Album]?
    private var cachedFavoriteArtists: [Artist]?
    private var cachedRawArtistVariants: [Artist]?
    private var cachedStationArtists: [Artist]?
    private var cachedShufflePool: [Track]?
    private var cachedArtistAlbums: [String: [Album]] = [:]
    /// 高频货架缓存：输入（服务器 frequent / 最近播放 / 收藏）没变就
    /// 返回同一份，播放进度每 0.25 秒重渲染不重排，货架不乱跳。
    private var cachedFrequentShelf: [Album]?
    private var cachedFrequentShelfKey: String?
    private func invalidateDerivedLibrary() {
        cachedAllAlbums = nil
        cachedAllArtists = nil
        cachedAllSongs = nil
        cachedDownloadedTracks = nil
        cachedFavoriteAlbums = nil
        cachedFavoriteArtists = nil
        cachedRawArtistVariants = nil
        cachedStationArtists = nil
        cachedShufflePool = nil
        cachedArtistAlbums = [:]
    }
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
    private var playHistory: [String] = []
    /// 随机播放本轮已经播过的歌 id。不选重复模式时，一轮播完就停，
    /// 与顺序播放走到队尾的行为一致；只有 repeatMode == .all 才洗牌重来。
    private var shufflePlayed: Set<String> = []
    private var plannedNextID: String?

    /// 下一首：预览与 next() 共用。随机时先抽好并保持不变。
    public var upcomingTrack: Track? {
        guard !queue.isEmpty, queue.indices.contains(queueIndex) else { return nil }
        let currentID = queue[queueIndex].id
        if shuffle && queue.count > 1 {
            var remaining = queue.map(\.id).filter { $0 != currentID && !shufflePlayed.contains($0) }
            if remaining.isEmpty {
                guard repeatMode == .all else { return nil }
                remaining = queue.map(\.id).filter { $0 != currentID }
            }
            if plannedNextID.map({ !remaining.contains($0) }) ?? true {
                plannedNextID = remaining.randomElement()
            }
            return queue.first { $0.id == plannedNextID }
        }
        if queue.indices.contains(queueIndex + 1) { return queue[queueIndex + 1] }
        return repeatMode == .all && queue.count > 1 ? queue.first : nil
    }

    /// 上一首：预览与 skipToPrevious() 共用。
    public var historyTrack: Track? {
        for id in playHistory.reversed() where id != currentTrack?.id {
            if let track = queue.first(where: { $0.id == id }) { return track }
        }
        return queue.indices.contains(queueIndex - 1) ? queue[queueIndex - 1] : nil
    }
    private var pauseWhenReady = false
    /// Apple Music 系统播放器进度轮询任务。
    private var appleMusicPollTask: Task<Void, Never>?
    /// 中途失败自动续播只试一次的歌 id，防死循环。
    private var autoRetriedTrackID: String?
    /// 连续播放失败计数：自动跳下一首最多连跳 3 首，防整队坏歌死循环。
    /// 成功出声或用户手动点播/切歌即清零。
    private var consecutiveFailureCount = 0
    /// 搜索/刷新/扫描/恢复代次：旧请求回来时对不上就不回写。
    private var searchGeneration = 0
    private var searchTask: Task<Void, Never>?
    private var downloadWorkerTask: Task<Void, Never>?
    private var activeDownloadTask: Task<Void, Never>?
    private var refreshGeneration = 0
    /// 自动刷新状态：并发合并、过期判断、失败退避重试。
    /// 服务器/Apple Music 内容超过 5 分钟算过期；云盘全量扫描贵，
    /// 索引为空立即扫，过期阈值 12 小时，切页不全量重扫。
    private var libraryRefreshTask: Task<Void, Never>?
    private var libraryRefreshAgain = false
    private var libraryRefreshSourceSignature = ""
    private var lastLibraryRefreshAt: Date?
    private var lastLibraryAttemptAt: Date?
    private var libraryRetryTask: Task<Void, Never>?
    private var libraryRetryCount = 0
    private var lastSourceRestoreAttemptAt: Date?
    private var cloudScanTasks: [String: Task<Void, Never>] = [:]
    private var cloudScanAgain: Set<String> = []
    private var cloudScanRootSignatures: [String: String] = [:]
    private var lastCloudScanAttemptAt: [String: Date] = [:]
    private var cloudRetryTasks: [String: Task<Void, Never>] = [:]
    private var cloudRetryCounts: [String: Int] = [:]
    private var scanGenerations: [String: Int] = [:]
    private var restoreStarted = false
    /// 添加账号 in-flight 锁（规范化 key），防连点重复添加。
    private var addingServerKeys: Set<String> = []
    private var addingCloudKeys: Set<String> = []
    /// 星标同步串行链 + 每首歌的切换代次（失败回滚只回滚最新一次）。
    private var starSyncTask: Task<Void, Never>?
    private var starToggleGenerations: [String: Int] = [:]
    private var pendingStarSourceIDs: [String: Int] = [:]
    /// 下载队列：排队逐首下，不静默吞掉后点的。
    private var downloadQueue: [Track] = []
    /// 下载映射 track.id -> 本地 sourceTrackID（判已下载按这个，不按歌名）。
    var downloadMap: [String: String] = [:]
    /// 封面两级缓存（内存+磁盘 Caches），重启后列表封面直接读盘。
    private let coverCache = CoverCache()
    private let audioCache: AudioCache
    /// 设置页显示的封面缓存占用（字节），进设置页时刷新。
    @Published public private(set) var coverCacheBytes: Int64 = 0
    private var restoredPosition: Double?
    private var lastSnapshotSave: Date = .distantPast
    /// 队列快照按提交顺序写盘。
    private let snapshotWriter = DispatchQueue(label: "echonest.queue-snapshot", qos: .utility)
    private var resumeStore = EchoResumeStore()
    private var resumeStoreLoaded = false
    private var lastResumeRecordAt: Date = .distantPast
    private var lastResumeTrackID = ""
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
        let loadedFavorites = Self.loadTracks(Self.favoritesKey)
        favorites = loadedFavorites
        favoriteTrackIDs = Set(loadedFavorites.map(\.id))
        recent = Self.loadTracks(Self.recentKey)
        onboardingDone = defaults.bool(forKey: Self.onboardingKey)
        cloudAccounts = Self.loadCloudAccounts()
        serverAccounts = Self.loadServerAccounts()
        groupHomeByServer = defaults.bool(forKey: Self.groupHomeKey)
        let cacheEnabled = defaults.object(forKey: Self.audioCacheEnabledKey) as? Bool ?? true
        let savedMax = defaults.object(forKey: Self.audioCacheMaxKey) as? NSNumber
        let cacheMaxBytes = savedMax?.int64Value ?? AudioCache.defaultMaxBytes
        audioCacheEnabled = cacheEnabled
        audioCacheMaxBytes = cacheMaxBytes
        audioCache = AudioCache(isEnabled: cacheEnabled, maxBytes: cacheMaxBytes)
        downloadMap = defaults.dictionary(forKey: Self.downloadMapKey)
            as? [String: String] ?? [:]
        offlineMode = defaults.bool(forKey: Self.offlineKey)
        favoriteAlbumIDs = Set(defaults.stringArray(forKey: Self.favoriteAlbumsKey) ?? [])
        favoriteArtistIDs = Set(defaults.stringArray(forKey: Self.favoriteArtistsKey) ?? [])
        lyricsTimeOffset = 0
        lyricsTranslationEnabled = defaults.object(
            forKey: Self.lyricsTranslationKey) as? Bool ?? true
        if let data = defaults.data(forKey: "echonest.eq"),
           let saved = try? JSONDecoder().decode(EQSettings.self, from: data) { eqSettings = saved }
        crossfadeSeconds = defaults.double(forKey: "echonest.crossfade")
        gaplessEnabled = defaults.object(forKey: "echonest.gapless") as? Bool ?? true
        autoMixEnabled = defaults.object(forKey: "echonest.autoMix") as? Bool ?? true
        themeAccent = ThemeAccent(rawValue: defaults.string(forKey: "echonest.accent") ?? "") ?? .blue
    }
    func saveEQ() {
        if let data = try? JSONEncoder().encode(eqSettings) {
            UserDefaults.standard.set(data, forKey: "echonest.eq")
        }
        engine?.eqSettings = eqSettings
    }

    /// 云盘歌曲来源（WebDAV 或私有接口直连），不是服务器歌曲。
    static func isCloudSourceID(_ sourceID: String) -> Bool {
        sourceID.hasPrefix("webdav") || sourceID.hasPrefix("cloud:")
    }

    public var hasServer: Bool { !serverSources.isEmpty }

    /// 按 sourceID 找对应服务器源（收藏/最近/队列里的歌带服务器身份）。
    func serverSource(forSourceID sourceID: String) -> (any ServerMusicSource)? {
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
        mergedArtists(artists.filter { $0.sourceID == account.sourceID })
    }
    public func serverSongs(_ account: ServerAccount) -> [Track] {
        discoverSongs.filter { $0.sourceID == account.sourceID }
    }
    public var hasNext: Bool {
        if queue.isEmpty { return false }
        if shuffle && queue.count > 1 {
            if repeatMode == .all { return true }
            let currentID = currentTrack?.id
            return queue.contains { $0.id != currentID && !shufflePlayed.contains($0.id) }
        }
        return queue.indices.contains(queueIndex + 1) || repeatMode == .all
    }
    public var hasPrevious: Bool { queue.indices.contains(queueIndex - 1) || position > 3 }

    public func isFavorite(_ track: Track) -> Bool { favoriteTrackIDs.contains(track.id) }

    public func toggleFavorite(_ track: Track) {
        let nowFavorite = !isFavorite(track)
        if nowFavorite { favorites.insert(track, at: 0) }
        else { favorites.removeAll { $0.id == track.id } }
        Self.saveTracks(favorites, Self.favoritesKey)
        // 服务器歌曲同步星标：串行排队（连点不乱序），失败回滚本地
        // 并报错，不假装同步成功。
        guard let source = serverSource(forSourceID: track.sourceID) else { return }
        let generation = (starToggleGenerations[track.id] ?? 0) + 1
        starToggleGenerations[track.id] = generation
        pendingStarSourceIDs[track.sourceID, default: 0] += 1
        let previous = starSyncTask
        starSyncTask = Task { [weak self] in
            await previous?.value
            do {
                try await source.setStarred(track, starred: nowFavorite)
            } catch {
                guard let self else { return }
                // 期间又切换过就不回滚（后面那次同步会定最终状态）。
                if self.starToggleGenerations[track.id] == generation,
                   self.isFavorite(track) == nowFavorite {
                    if nowFavorite {
                        self.favorites.removeAll { $0.id == track.id }
                    } else if !self.isFavorite(track) {
                        self.favorites.insert(track, at: 0)
                    }
                    Self.saveTracks(self.favorites, Self.favoritesKey)
                }
                self.reportError(error, prefix: "星标同步失败：")
            }
            if let self {
                let remaining = (self.pendingStarSourceIDs[track.sourceID] ?? 1) - 1
                self.pendingStarSourceIDs[track.sourceID] = remaining > 0 ? remaining : nil
            }
        }
    }

    // MARK: - 统一曲库（本地 + 服务器同一套界面）

    public var localAlbums: [Album] {
        var seen: [String: Album] = [:]
        var counts: [String: Int] = [:]
        for track in localTracks {
            let title = track.album ?? "未知专辑"
            // 简繁归一：陳奕迅/陈奕迅 同一张专辑只出一条。
            let key = Self.simplifiedNormalized(track.artist)
                + "|" + Self.simplifiedNormalized(title)
            counts[key, default: 0] += 1
            if seen[key] == nil {
                seen[key] = Album(
                    sourceID: localSource.id, sourceAlbumID: key,
                    title: Self.simplifiedDisplayName(title),
                    artist: Self.simplifiedDisplayName(track.artist),
                    year: track.year)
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
        var displayNames: [String: String] = [:]
        for track in localTracks {
            let key = Self.simplifiedNormalized(track.artist)
            albumKeys[key, default: []].insert(
                Self.simplifiedNormalized(track.album ?? "未知专辑"))
            if displayNames[key] == nil {
                displayNames[key] = Self.simplifiedDisplayName(track.artist)
            }
        }
        return albumKeys.map {
            Artist(sourceID: localSource.id, sourceArtistID: $0.key,
                   name: displayNames[$0.key] ?? $0.key,
                   albumCount: $0.value.count)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public var cloudAlbums: [Album] {
        var seen: [String: Album] = [:]
        var counts: [String: Int] = [:]
        for track in cloudTracks {
            let title = track.album ?? "云盘"
            let key = "\(track.sourceID)|"
                + Self.simplifiedNormalized(track.artist)
                + "|" + Self.simplifiedNormalized(title)
            counts[key, default: 0] += 1
            if seen[key] == nil {
                seen[key] = Album(
                    sourceID: track.sourceID, sourceAlbumID: key,
                    title: Self.simplifiedDisplayName(title),
                    artist: Self.simplifiedDisplayName(track.artist))
            }
        }
        return seen.values.map {
            Album(sourceID: $0.sourceID, sourceAlbumID: $0.sourceAlbumID, title: $0.title,
                  artist: $0.artist, songCount: counts[$0.sourceAlbumID])
        }.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    public var allAlbums: [Album] {
        if let cachedAllAlbums { return cachedAllAlbums }
        let value = albums + localAlbums + cloudAlbums
        cachedAllAlbums = value
        return value
    }
    public var allArtists: [Artist] {
        if let cachedAllArtists { return cachedAllArtists }
        // 简繁/多来源同一歌手只出一条（陈奕迅 = 陳奕迅）。
        let value = mergedArtists(rawArtistVariants).sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        cachedAllArtists = value
        return value
    }

    public func isDownloaded(_ track: Track) -> Bool {
        if track.sourceID == localSource.id { return true }
        guard let localID = downloadMap[track.id] else { return false }
        return localTrackSourceIDs.contains(localID)
    }

    // MARK: - 启动 / 服务器

    public func restore() async {
        // 幂等闸门：重复调用不重复恢复/不重复拼索引。
        guard !restoreStarted else { return }
        restoreStarted = true
        startNetworkRecovery()
        startAudioResetRecovery()
        startMemoryWarningHandling()
        localTracks = await localSource.reload()
        await rebuildCoordinator()
        restoreQueueSnapshot()
        await restoreCloudAccounts()
        await restoreServers()
        // 迁移都完成后再清孤儿，避免把 legacy primary 的收藏误删。
        cleanupOrphanFavoritesAndRecent()
        // 启动后后台补匹配没封面/歌词的本地+云盘歌（已匹配/试过的
        // 自动跳过），不用等重新扫描，升级后旧歌也能补齐。
        scheduleAutoMatch(localTracks + cloudTracks + discoverSongs.filter { Self.isAppleMusicSourceID($0.sourceID) } + favorites.filter { Self.isAppleMusicSourceID($0.sourceID) } + recent.filter { Self.isAppleMusicSourceID($0.sourceID) })
        // 来源都恢复后再给恢复的当前歌补封面歌词（云盘/服务器都算）。
        if let currentTrack, coverData == nil || lyrics == nil {
            let generation = playGeneration
            Task { await loadArtworkAndLyrics(currentTrack, generation: generation) }
        }
    }

    /// 恢复所有服务器账号并同时在线；旧版单服务器自动迁移成 primary
    /// （sourceID/凭证键不变，旧收藏/最近/队列不断，不用重填密码）。
    private func restoreServers(refresh: Bool = true) async {
        if serverAccounts.isEmpty,
           let url = Self.validatedServerURL(serverURLText),
           let credentials = try? await credentialStore.load(for: "primary-subsonic") {
            serverAccounts = [ServerAccount(
                id: "primary", name: url.host ?? "音乐服务器",
                baseURLString: url.absoluteString, username: credentials.username)]
            saveServerAccounts()
        }
        for account in serverAccounts {
            if account.kind == .appleMusic {
                // Apple Music 靠系统授权，没有账号密码凭证。
                serverSources[account.id] = AppleMusicSource(id: account.sourceID)
                continue
            }
            guard let url = account.baseURL,
                  let credentials = try? await credentialStore.load(for: account.credentialKey),
                  let source = Self.makeServerSource(
                    account: account, url: url, credentials: credentials)
            else { continue }
            serverSources[account.id] = source
            if account.id == "primary" {
                usernameText = credentials.username
                serverURLText = account.baseURLString
            }
        }
        updateServerStatus()
        await rebuildCoordinator()
        if refresh && hasServer {
            await refreshLibrary()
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

    private nonisolated static func makeServerSource(
        account: ServerAccount, url: URL, credentials: SubsonicCredentials
    ) -> (any ServerMusicSource)? {
        switch account.kind {
        case .subsonic:
            return try? SubsonicMusicSource(
                id: account.sourceID, baseURL: url,
                username: credentials.username, password: credentials.password)
        case .jellyfin:
            return try? JellyfinMusicSource(
                id: account.sourceID, baseURL: url,
                username: credentials.username, password: credentials.password)
        case .emby:
            return try? JellyfinMusicSource(
                id: account.sourceID, baseURL: url,
                username: credentials.username, password: credentials.password,
                isEmby: true)
        case .feiniu:
            return try? FeiniuMusicSource(
                id: account.sourceID, baseURL: url,
                username: credentials.username, password: credentials.password)
        case .songloft:
            return try? SongloftMusicSource(
                id: account.sourceID, baseURL: url,
                username: credentials.username, password: credentials.password)
        case .audiobookshelf:
            return try? AudiobookshelfMusicSource(
                id: account.sourceID, baseURL: url,
                username: credentials.username, password: credentials.password)
        case .appleMusic:
            return AppleMusicSource(id: account.sourceID)
        case .plex:
            // Plex 用 token：密码栏填 X-Plex-Token，用户名任意填。
            return try? PlexMusicSource(
                id: account.sourceID, baseURL: url, token: credentials.password)
        case .smb:
            // 地址格式 smb://host/共享名/子目录 或 http://host/共享名
            let share = url.pathComponents.dropFirst().first ?? ""
            let root = url.pathComponents.dropFirst(2).joined(separator: "/")
            return try? SMBMusicSource(
                host: url.host ?? "", share: share,
                username: credentials.username, password: credentials.password,
                rootPath: root, sourceID: account.sourceID)
        case .nfs:
            // 地址格式 nfs://host/导出路径 或 http://host/导出路径
            return try? NFSMusicSource(
                host: url.host ?? "", exportPath: url.path,
                sourceID: account.sourceID)
        }
    }

    /// 查重规范化：scheme/host 小写、默认端口去掉、路径去尾斜杠、
    /// 用户名 trim+小写。同一台服务器换个写法填也不能重复添加。
    static func normalizedAccountKey(kind: String, url: URL, username: String) -> String {
        let scheme = url.scheme?.lowercased() ?? ""
        let host = url.host?.lowercased() ?? ""
        var port = url.port
        if (scheme == "https" && port == 443) || (scheme == "http" && port == 80) {
            port = nil
        }
        var path = url.path
        while path.hasSuffix("/") { path.removeLast() }
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(kind)|\(scheme)://\(host)\(port.map { ":\($0)" } ?? "")\(path)|\(user)"
    }

    /// 添加一台服务器：真 ping 测试、密码进 Keychain、立即上线并刷新曲库。
    /// 同地址同账号已存在时更新那台（改密码/改名），不重复添加。
    @discardableResult
    public func addServer(name: String, urlText: String, username: String,
                          password: String, kind: ServerKind = .subsonic) async -> Bool {
        errorMessage = nil
        guard let url = Self.validatedServerURL(urlText) else {
            errorMessage = "服务器地址不对：公网要用 https://，局域网可用 http://192.168.x.x"
            return false
        }
        let user = username.trimmingCharacters(in: .whitespaces)
        guard !user.isEmpty else {
            errorMessage = "先填用户名"
            return false
        }
        // in-flight 锁：连点/并发添加同一台只跑一次。
        let lockKey = Self.normalizedAccountKey(kind: kind.rawValue, url: url, username: user)
        guard addingServerKeys.insert(lockKey).inserted else {
            errorMessage = "正在添加这台服务器，别重复点"
            return false
        }
        defer { addingServerKeys.remove(lockKey) }
        do {
            // Jellyfin 允许空密码（demo/无密码账号）；Subsonic 空密码 ping 会被拒。
            let credentials = try SubsonicCredentials(
                username: user, password: password,
                allowEmptyPassword: kind == .jellyfin || kind == .emby)
            let existing = serverAccounts.first {
                $0.kind == kind
                    && Self.normalizedAccountKey(
                        kind: $0.kind.rawValue,
                        url: $0.baseURL ?? url, username: $0.username) == lockKey
            }
            // 新账号 id 永远 UUID；primary 只由旧版迁移产生并冻结，
            // 删掉后新账号不顶替，避免旧收藏/队列串台。
            let account = ServerAccount(
                id: existing?.id ?? UUID().uuidString,
                name: name.trimmingCharacters(in: .whitespaces).isEmpty
                    ? (url.host ?? "音乐服务器")
                    : name.trimmingCharacters(in: .whitespaces),
                baseURLString: url.absoluteString, username: user, kind: kind)
            guard let source = Self.makeServerSource(
                account: account, url: url, credentials: credentials) else {
                errorMessage = "服务器地址不对：公网要用 https://，局域网可用 http://192.168.x.x"
                return false
            }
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
            await rebuildCoordinator()
            await refreshLibrary()
            return true
        } catch {
            updateServerStatus()
            reportError(error)
            return false
        }
    }

    /// 授权 Apple Music 并作为一台服务器加入（系统授权，无密码）。
    @discardableResult
    public func authorizeAppleMusic() async -> Bool {
        errorMessage = nil
        let result = await AppleMusicSource.requestAuthorization()
        appleMusicStatus = result.message
        guard result.ok else {
            errorMessage = result.message
            return false
        }
        if let existing = serverAccounts.first(where: { $0.kind == .appleMusic }) {
            serverSources[existing.id] = AppleMusicSource(id: existing.sourceID)
        } else {
            let account = ServerAccount(
                id: UUID().uuidString, name: "Apple Music",
                baseURLString: "https://music.apple.com",
                username: "Apple Music", kind: .appleMusic)
            serverAccounts.append(account)
            serverSources[account.id] = AppleMusicSource(id: account.sourceID)
            saveServerAccounts()
        }
        updateServerStatus()
        await rebuildCoordinator()
        await refreshLibrary()
        return true
    }

    public func deleteServer(_ account: ServerAccount) async {
        // 正在播这台的歌先停，不留假播放状态。
        if currentTrack?.sourceID == account.sourceID {
            await stop()
        }
        var credentialError: Error?
        do {
            try await credentialStore.delete(for: account.credentialKey)
        } catch {
            credentialError = error
        }
        await clearSourceCaches(sourceID: account.sourceID)
        serverAccounts.removeAll { $0.id == account.id }
        serverSources[account.id] = nil
        removeSourceContent(sourceID: account.sourceID)
        if account.id == "primary" {
            // 清 legacy 键，防止下次启动把已删的 primary 迁移回来。
            UserDefaults.standard.removeObject(forKey: Self.serverURLKey)
            UserDefaults.standard.removeObject(forKey: Self.legacyServerURLKey)
            serverURLText = ""
            usernameText = ""
        }
        saveServerAccounts()
        updateServerStatus()
        await rebuildCoordinator()
        if let credentialError {
            reportError(credentialError, prefix: "账号已删除，但钥匙串凭证没删掉：")
        }
    }

    /// 删账号后清掉这个来源的全部残留：曲库货架、搜索、队列、快照、
    /// 收藏/最近（身份已不存在，留着也播不了还会串台）。
    private func removeSourceContent(sourceID: String) {
        albums.removeAll { $0.sourceID == sourceID }
        playlists.removeAll { $0.sourceID == sourceID }
        artists.removeAll { $0.sourceID == sourceID }
        discoverSongs.removeAll { $0.sourceID == sourceID }
        searchResults.removeAll { $0.sourceID == sourceID }
        searchAlbums.removeAll { $0.sourceID == sourceID }
        searchArtists.removeAll { $0.sourceID == sourceID }
        cloudTracks.removeAll { $0.sourceID == sourceID }
        let favoritesBefore = favorites.count
        favorites.removeAll { $0.sourceID == sourceID }
        if favorites.count != favoritesBefore {
            Self.saveTracks(favorites, Self.favoritesKey)
        }
        let recentBefore = recent.count
        recent.removeAll { $0.sourceID == sourceID }
        if recent.count != recentBefore {
            Self.saveTracks(recent, Self.recentKey)
        }
        if queue.contains(where: { $0.sourceID == sourceID }) {
            let remaining = queue.filter { $0.sourceID != sourceID }
            let currentID = currentTrack.flatMap { track in
                remaining.contains(where: { $0.id == track.id }) ? track.id : nil
            }
            setQueue(remaining, currentID: currentID)
            saveQueueSnapshot(force: true)
        }
    }

    private func saveServerAccounts() {
        if let existing = UserDefaults.standard.data(forKey: Self.serverAccountsKey),
           (try? JSONDecoder().decode([ServerAccount].self, from: existing)) == nil {
            Self.backupCorruptData(existing, forKey: Self.serverAccountsKey)
        }
        if let data = try? JSONEncoder().encode(serverAccounts) {
            UserDefaults.standard.set(data, forKey: Self.serverAccountsKey)
        }
    }

    private static func loadServerAccounts() -> [ServerAccount] {
        guard let data = UserDefaults.standard.data(forKey: serverAccountsKey)
        else { return [] }
        guard let accounts = try? JSONDecoder().decode([ServerAccount].self, from: data)
        else {
            backupCorruptData(data, forKey: serverAccountsKey)
            return []
        }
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
            var seenIDs = Set<String>()
            let indexed = Self.loadTracks(Self.cloudIndexPrefix + account.id)
                .filter { $0.sourceID == account.sourceID && seenIDs.insert($0.id).inserted }
            if !indexed.isEmpty {
                await source.setIndex(indexed)
                let existingIDs = Set(cloudTracks.map(\.id))
                cloudTracks += indexed.filter { !existingIDs.contains($0.id) }
            }
        }
        await rebuildCoordinator()
        // 索引为空或已过期（12 小时/从未记录扫描时间）的账号后台扫，
        // 不挡启动；索引新鲜不重扫。
        autoScanStaleCloudAccounts()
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
        let lockKey = Self.normalizedAccountKey(
            kind: "cloud", url: url, username: user)
        guard addingCloudKeys.insert(lockKey).inserted else {
            errorMessage = "正在添加这个云盘，别重复点"
            return nil
        }
        defer { addingCloudKeys.remove(lockKey) }
        if cloudAccounts.contains(where: { account in
            !account.isNative
                && Self.normalizedAccountKey(
                    kind: "cloud", url: account.baseURL ?? url,
                    username: account.username) == lockKey
        }) {
            errorMessage = "这个云盘已经添加过了（同地址同账号）"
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
            await rebuildCoordinator()
            return account
        } catch {
            reportError(error)
            return nil
        }
    }

    /// 私有接口直连添加：token/Cookie 进 Keychain，真连列一次根目录验证。
    private func addNativeCloudAccount(preset: CloudDrivePreset, name: String,
                                       username: String,
                                       credential: String) async -> CloudAccount? {
        var secret = credential.trimmingCharacters(in: .whitespacesAndNewlines)
        // 123 网盘账号密码登录：用户名+密码编码成一段凭证存钥匙串；
        // 抓到的 token 是单段长串，不编码。
        if preset.id == "pan123-direct", !username.isEmpty,
           !secret.contains("\n"), secret.count < 100 {
            secret = username + "\n" + secret
        }
        guard let provider = NativeCloudProvider(presetID: preset.id),
              !secret.isEmpty else {
            errorMessage = "先填 \(preset.passwordHint)"
            return nil
        }
        // in-flight 锁 + 同预设同凭证查重（凭证只比对不落日志）。
        let lockKey = "native|\(preset.id)|\(secret.hashValue)"
        guard addingCloudKeys.insert(lockKey).inserted else {
            errorMessage = "正在添加这个云盘，别重复点"
            return nil
        }
        defer { addingCloudKeys.remove(lockKey) }
        for existing in cloudAccounts where existing.presetID == preset.id {
            if let saved = try? await credentialStore.load(for: existing.credentialKey),
               saved.password == secret {
                errorMessage = "这个云盘已经添加过了（同凭证）"
                return nil
            }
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
            // ping 可能已轮换阿里 refresh_token：保存源里的当前凭证，
            // 不能用原始输入覆盖轮换后的新 token。
            let currentSecret = await source.currentCredential()
            let credentials = try SubsonicCredentials(
                username: account.username, password: currentSecret)
            try await credentialStore.save(credentials, for: account.credentialKey)
            cloudAccounts.append(account)
            cloudSources[account.id] = source
            saveCloudAccounts()
            await rebuildCoordinator()
            return account
        } catch {
            reportError(error)
            return nil
        }
    }

    public func deleteCloudAccount(_ account: CloudAccount) async {
        if currentTrack?.sourceID == account.sourceID {
            await stop()
        }
        // 扫描代次作废：正在扫的结果回来不许回写已删账号。
        scanGenerations[account.id, default: 0] += 1
        scanningAccountIDs.remove(account.id)
        var credentialError: Error?
        do {
            try await credentialStore.delete(for: account.credentialKey)
        } catch {
            credentialError = error
        }
        await clearSourceCaches(sourceID: account.sourceID)
        cloudAccounts.removeAll { $0.id == account.id }
        cloudSources[account.id] = nil
        removeSourceContent(sourceID: account.sourceID)
        Self.cancelPendingSaveTracks(Self.cloudIndexPrefix + account.id)
        UserDefaults.standard.removeObject(forKey: Self.cloudIndexPrefix + account.id)
        if account.id == "primary" {
            UserDefaults.standard.removeObject(forKey: Self.webdavURLKey)
        }
        saveCloudAccounts()
        await rebuildCoordinator()
        if let credentialError {
            reportError(credentialError, prefix: "云盘已删除，但钥匙串凭证没删掉：")
        }
    }

    /// 删账号同步清该来源的封面缓存与音频缓存。
    private func clearSourceCaches(sourceID: String) async {
        // 已知条目的封面 key（旧缓存没有来源标记，靠这个清）。
        var keys: [String] = []
        let knownTracks = (favorites + recent + queue + cloudTracks
            + discoverSongs + searchResults).filter { $0.sourceID == sourceID }
        for track in knownTracks {
            for size in [300, 600] {
                keys.append(coverCacheKey(
                    sourceID: track.sourceID, artID: track.coverArtID,
                    fallbackID: track.sourceTrackID, kind: "track", size: size,
                    identity: trackCoverIdentity(track)))
            }
        }
        for album in albums.filter({ $0.sourceID == sourceID }) {
            for size in [300, 600] {
                keys.append(coverCacheKey(
                    sourceID: album.sourceID, artID: album.coverArtID,
                    fallbackID: album.sourceAlbumID, kind: "album", size: size,
                    identity: "\(album.title)|\(album.artist)"))
            }
        }
        for playlist in playlists.filter({ $0.sourceID == sourceID }) {
            for size in [300, 600] {
                keys.append(coverCacheKey(
                    sourceID: playlist.sourceID, artID: playlist.coverArtID,
                    fallbackID: playlist.sourcePlaylistID, kind: "playlist",
                    size: size, identity: playlist.name))
            }
        }
        await coverCache.delete(forKeys: keys)
        await coverCache.deleteSource(sourceID: sourceID)
        await audioCache.deleteSource(sourceID: sourceID)
        await refreshAudioCacheSize()
        await refreshCoverCacheSize()
    }

    /// 保存选定目录并扫描建索引（只扫选的目录）。
    /// 添加云盘后没挑目录就关掉时，默认扫描整个云盘。
    public func scanWholeDriveIfUnchosen(_ accountID: String) async {
        guard let account = cloudAccounts.first(where: { $0.id == accountID }),
              account.selectedRoots.isEmpty else { return }
        await setCloudRoots([""], for: accountID)
    }

    public func setCloudRoots(_ roots: [String], for accountID: String) async {
        guard let index = cloudAccounts.firstIndex(where: { $0.id == accountID }) else { return }
        cloudAccounts[index].selectedRoots = cloudAccounts[index].isNative
            ? CloudAccount.normalizedNativeRoots(roots)
            : CloudAccount.normalizedRoots(roots)
        saveCloudAccounts()
        await scanCloudAccount(accountID)
    }

    /// 扫描并发合并：同一账号同时只扫一遍，后来者等同一遍；
    /// 扫描中途改了选定目录则扫完再补一遍，不丢新目录。
    public func scanCloudAccount(_ accountID: String) async {
        if let task = cloudScanTasks[accountID] {
            let roots = cloudAccounts.first { $0.id == accountID }?
                .selectedRoots.joined(separator: "\n") ?? ""
            if roots != cloudScanRootSignatures[accountID] {
                cloudScanAgain.insert(accountID)
            }
            await task.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            repeat {
                self.cloudScanAgain.remove(accountID)
                await self.performScanCloudAccount(accountID)
            } while self.cloudScanAgain.contains(accountID)
        }
        cloudScanTasks[accountID] = task
        await task.value
        if cloudScanTasks[accountID] == task {
            cloudScanTasks[accountID] = nil
            cloudScanRootSignatures[accountID] = nil
        }
    }

    private func performScanCloudAccount(_ accountID: String) async {
        guard let account = cloudAccounts.first(where: { $0.id == accountID }),
              let source = cloudSources[accountID] else { return }
        cloudScanRootSignatures[accountID] =
            account.selectedRoots.joined(separator: "\n")
        lastCloudScanAttemptAt[accountID] = Date()
        let generation = (scanGenerations[accountID] ?? 0) + 1
        scanGenerations[accountID] = generation
        scanningAccountIDs.insert(accountID)
        defer {
            if scanGenerations[accountID] == generation {
                scanningAccountIDs.remove(accountID)
            }
        }
        let result = await source.scan(roots: account.selectedRoots)
        // 回写前校验：账号还在、没被删/没被更新的扫描取代。
        guard scanGenerations[accountID] == generation,
              cloudAccounts.contains(where: { $0.id == accountID }) else { return }
        guard result.isComplete else {
            // 全失败/部分失败/截断/取消：保留旧索引，不落盘这次结果。
            let detail = result.failureMessages.first
                ?? (result.truncated ? "目录太多没扫完" : "扫描被取消")
            errorMessage = "云盘扫描没完成，旧索引保留：\(detail)"
            scheduleCloudRetryIfNeeded(accountID)
            return
        }
        cloudRetryCounts[accountID] = 0
        cloudRetryTasks[accountID]?.cancel()
        cloudRetryTasks[accountID] = nil
        var seenIDs = Set<String>()
        let tracks = result.tracks.filter { seenIDs.insert($0.id).inserted }
        cloudTracks.removeAll { $0.sourceID == account.sourceID }
        cloudTracks += tracks
        Self.saveTracks(tracks, Self.cloudIndexPrefix + accountID)
        // 扫描完后台自动匹配（逐首限速，已匹配/试过的跳过；全量排队，
        // 不截断，900 首也逐首补完）。
        scheduleAutoMatch(tracks)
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

    func cloudSource(for track: Track) -> (any CloudMusicSource)? {
        cloudSources.values.first { $0.id == track.sourceID }
    }

    /// AutoMix 分析取音频地址：本地/已下载/已缓存直接读文件；
    /// 服务器/云盘用直链+headers 读头尾；Apple Music 无 PCM 返回 nil。
    func autoMixAudioURL(for track: Track) async -> (URL, [String: String])? {
        if track.sourceID.hasPrefix("appleMusic:") { return nil }
        if track.sourceID == localSource.id {
            guard let url = try? await localSource.streamURL(for: track)
            else { return nil }
            return (url, [:])
        }
        if let cached = await audioCache.cachedURL(for: track) {
            return (cached, [:])
        }
        let source: (any MusicSource)?
        if Self.isCloudSourceID(track.sourceID) {
            source = cloudSource(for: track)
        } else {
            source = serverSource(forSourceID: track.sourceID)
        }
        guard let source,
              let url = try? await source.streamURL(for: track)
        else { return nil }
        return (url, await source.streamHeaders(for: track))
    }

    /// 提前分析当前+下一首并算好过渡计划（tick 在剩 75 秒时触发）。
    func prepareAutoMixPlan(current: Track, next: Track,
                            currentDuration: Double) {
        let pair = "\(current.id)->\(next.id)"
        guard autoMixPlanPair != pair, autoMixPreparingPair != pair
        else { return }
        autoMixPreparingPair = pair
        Task { [weak self] in
            guard let self else { return }
            async let currentProfile = AutoMixProfileStore.shared.profile(
                for: current) { [weak self] in
                    await self?.autoMixAudioURL(for: current)
                }
            async let nextProfile = AutoMixProfileStore.shared.profile(
                for: next) { [weak self] in
                    await self?.autoMixAudioURL(for: next)
                }
            let (currentResult, nextResult) = await (currentProfile, nextProfile)
            guard self.autoMixPreparingPair == pair else { return }
            self.autoMixPreparingPair = nil
            guard self.currentTrack?.id == current.id else { return }
            let plan = AutoMixPlanner.plan(
                current: currentResult, next: nextResult,
                currentDuration: currentDuration,
                currentIsAppleMusic: current.sourceID.hasPrefix("appleMusic:"),
                nextIsAppleMusic: next.sourceID.hasPrefix("appleMusic:"))
            self.autoMixPlanPair = pair
            self.autoMixPlan = plan
            self.autoMixSummary = plan.summary
        }
    }

    /// 无缝真预加载：解析下一首直链/缓存，交给引擎提前建 item 缓冲。
    func prepareNextTrack(_ track: Track) async {
        guard let engine else { return }
        if track.sourceID != localSource.id,
           let cached = await audioCache.cachedURL(for: track) {
            engine.prepare(url: cached, headers: [:])
            return
        }
        let source: (any MusicSource)?
        if track.sourceID == localSource.id { source = localSource }
        else if Self.isCloudSourceID(track.sourceID) { source = cloudSource(for: track) }
        else { source = serverSource(forSourceID: track.sourceID) }
        guard let source, let url = try? await source.streamURL(for: track) else { return }
        let headers = await source.streamHeaders(for: track)
        engine.prepare(url: url, headers: headers)
    }

    private func saveCloudAccounts() {
        if let existing = UserDefaults.standard.data(forKey: Self.cloudAccountsKey),
           (try? JSONDecoder().decode([CloudAccount].self, from: existing)) == nil {
            Self.backupCorruptData(existing, forKey: Self.cloudAccountsKey)
        }
        if let data = try? JSONEncoder().encode(cloudAccounts) {
            UserDefaults.standard.set(data, forKey: Self.cloudAccountsKey)
        }
    }

    private static func loadCloudAccounts() -> [CloudAccount] {
        guard let data = UserDefaults.standard.data(forKey: cloudAccountsKey)
        else { return [] }
        guard let accounts = try? JSONDecoder().decode([CloudAccount].self, from: data)
        else {
            backupCorruptData(data, forKey: cloudAccountsKey)
            return []
        }
        // 已下线云盘的旧账号直接过滤掉，不回退成通用 WebDAV 串台；
        // 它的收藏/最近由 cleanupOrphanFavoritesAndRecent 清理。
        return accounts.filter { $0.presetID != "cloud189-direct" }
    }


    // MARK: - 自动刷新（服务器 / Apple Music / 云盘）

    /// 内容为空或过期时自动补拉全部连接：启动恢复后、回前台、
    /// 进主页/资料库/发现页都走这里，用户不用手动下拉。
    /// 服务器/Apple Music 过期阈值 5 分钟；云盘只在索引为空或
    /// 超过 12 小时才扫。并发调用合并成一遍。
    public func autoRefreshIfNeeded() async {
        guard restoreStarted, !offlineMode else { return }
        appleMusicStatus = AppleMusicSource.authorizationText()
        await restoreMissingSourcesIfNeeded()
        autoScanStaleCloudAccounts()
        guard hasServer else { return }
        let now = Date()
        let contentEmpty = albums.isEmpty && playlists.isEmpty
            && artists.isEmpty && discoverSongs.isEmpty
        let attemptAge = lastLibraryAttemptAt.map { now.timeIntervalSince($0) }
            ?? .infinity
        let stale = lastLibraryRefreshAt.map { now.timeIntervalSince($0) > 300 }
            ?? true
        // 空内容/从未成功：30 秒冷却后重试；有内容只在过期时拉。
        let shouldRefresh = (contentEmpty || lastLibraryRefreshAt == nil)
            ? attemptAge > 30
            : stale
        guard shouldRefresh else { return }
        await refreshLibraryCoalesced(againIfSourcesChanged: false)
    }

    private var audioResetObserver: NSObjectProtocol?
    private var memoryWarningObserver: NSObjectProtocol?

    private func startMemoryWarningHandling() {
        #if os(iOS)
        guard memoryWarningObserver == nil else { return }
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { _ in
            echoRowImageCache.removeAll()
        }
        #endif
    }

    private func startAudioResetRecovery() {
        #if os(iOS)
        guard audioResetObserver == nil else { return }
        audioResetObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isPlaying, let track = self.currentTrack else { return }
                await self.playCurrent(track, startAt: self.position)
            }
        }
        #endif
    }

    private var pathMonitor: NWPathMonitor?
    private var networkWasDown = false

    /// 断网恢复后立刻重连缺失的来源并刷新曲库，不必重启或手动下拉。
    private func startNetworkRecovery() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in
                guard let self else { return }
                if !online {
                    self.networkWasDown = true
                } else if self.networkWasDown {
                    self.networkWasDown = false
                    self.lastSourceRestoreAttemptAt = nil
                    self.lastLibraryAttemptAt = nil
                    await self.autoRefreshIfNeeded()
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "echonest.network"))
        pathMonitor = monitor
    }

    /// 启动时凭证没读到/授权状态变化导致来源缺失时，冷却后重试恢复，
    /// 不用等重启 app。60 秒内最多试一次，防切页反复读钥匙串。
    private func restoreMissingSourcesIfNeeded() async {
        let serverMissing = serverSources.count < serverAccounts.count
        let cloudMissing = cloudSources.count < cloudAccounts.count
        guard serverMissing || cloudMissing else { return }
        let now = Date()
        if let last = lastSourceRestoreAttemptAt,
           now.timeIntervalSince(last) < 60 { return }
        lastSourceRestoreAttemptAt = now
        if cloudMissing { await restoreCloudAccounts() }
        if serverMissing { await restoreServers(refresh: false) }
    }

    /// 云盘自动扫描：选了目录、来源在线、没在扫，且索引为空或
    /// 上次扫描超过 12 小时（或从未记录）才扫；失败后有冷却，
    /// 不切一次页扫一次。
    private func autoScanStaleCloudAccounts() {
        guard !offlineMode else { return }
        let now = Date()
        for account in cloudAccounts
        where !account.selectedRoots.isEmpty
            && cloudSources[account.id] != nil
            && cloudScanTasks[account.id] == nil
            && !scanningAccountIDs.contains(account.id) {
            let hasTracks = cloudTracks.contains { $0.sourceID == account.sourceID }
            let scanAge = account.lastScanDate.map { now.timeIntervalSince($0) }
            let stale = scanAge.map { $0 > 12 * 3600 } ?? true
            guard !hasTracks || stale else { continue }
            let attemptAge = lastCloudScanAttemptAt[account.id]
                .map { now.timeIntervalSince($0) } ?? .infinity
            // 空索引失败后 60 秒冷却（另有退避重试）；有索引的
            // 过期重扫失败后 30 分钟内不再自动扫，旧内容照常显示。
            guard attemptAge > (hasTracks ? 1800 : 60) else { continue }
            Task { await scanCloudAccount(account.id) }
        }
    }

    /// 云盘扫描失败退避重试：只在该账号还没有任何歌时自动重试
    /// （有旧索引时等下次过期/手动重扫），最多 2 次。
    private func scheduleCloudRetryIfNeeded(_ accountID: String) {
        guard !offlineMode,
              let account = cloudAccounts.first(where: { $0.id == accountID }),
              !cloudTracks.contains(where: { $0.sourceID == account.sourceID })
        else { return }
        let count = cloudRetryCounts[accountID] ?? 0
        guard count < 2 else { return }
        cloudRetryCounts[accountID] = count + 1
        cloudRetryTasks[accountID]?.cancel()
        let delay: UInt64 = count == 0 ? 60 : 180
        cloudRetryTasks[accountID] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
            guard !Task.isCancelled, let self, !self.offlineMode else { return }
            self.cloudRetryTasks[accountID] = nil
            await self.scanCloudAccount(accountID)
        }
    }

    /// 曲库刷新失败退避重试（15/45/120 秒，最多 3 次）：
    /// 启动时网络还没就绪、Apple Music 资料库还没同步好，
    /// 不用等用户下拉，稍后自己补上。
    private func scheduleLibraryRetryIfNeeded(success: Bool) {
        if success {
            libraryRetryCount = 0
            libraryRetryTask?.cancel()
            libraryRetryTask = nil
            return
        }
        guard !offlineMode, libraryRetryCount < 3 else { return }
        let delays: [UInt64] = [15, 45, 120]
        let delay = delays[libraryRetryCount]
        libraryRetryCount += 1
        libraryRetryTask?.cancel()
        libraryRetryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
            guard !Task.isCancelled, let self, !self.offlineMode else { return }
            self.libraryRetryTask = nil
            await self.refreshLibraryCoalesced(againIfSourcesChanged: false)
        }
    }

    private var serverSourceSignature: String {
        serverAccounts.map(\.id).sorted().joined(separator: ",")
            + "|" + serverSources.keys.sorted().joined(separator: ",")
    }

    /// 刷新并发合并：同时只跑一遍，后来者等同一遍结果；
    /// 手动刷新/添加账号时若来源集合已变，跑完再补一遍，
    /// 新连接的内容不会被旧一遍吞掉。
    private func refreshLibraryCoalesced(againIfSourcesChanged: Bool) async {
        if let task = libraryRefreshTask {
            if againIfSourcesChanged
                && serverSourceSignature != libraryRefreshSourceSignature {
                libraryRefreshAgain = true
            }
            await task.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            repeat {
                self.libraryRefreshAgain = false
                self.libraryRefreshSourceSignature = self.serverSourceSignature
                let success = await self.performRefreshLibrary()
                self.scheduleLibraryRetryIfNeeded(success: success)
            } while self.libraryRefreshAgain
        }
        libraryRefreshTask = task
        await task.value
        if libraryRefreshTask == task { libraryRefreshTask = nil }
    }

    /// 手动/添加账号后的强制刷新（仍与进行中的一遍合并）。
    public func refreshLibrary() async {
        await refreshLibraryCoalesced(againIfSourcesChanged: true)
    }

    /// 所有服务器并发刷新，曲库合并；某台某类拉失败保留它旧的那份，
    /// 不被其他服务器冲掉。星标逐台并入我喜欢（带服务器身份）。
    /// 返回是否全部来源都拉成功（供自动重试判断）。
    private func performRefreshLibrary() async -> Bool {
        let online = serverAccounts.compactMap { account in
            serverSources[account.id].map { (account, $0) }
        }
        guard !online.isEmpty else { return true }
        lastLibraryAttemptAt = Date()
        refreshGeneration += 1
        let generation = refreshGeneration
        isLoadingLibrary = true
        defer {
            if refreshGeneration == generation { isLoadingLibrary = false }
        }
        struct Snapshot: Sendable {
            let sourceID: String
            let albums: [Album]?
            let playlists: [Playlist]?
            let artists: [Artist]?
            let discover: [Track]?
            let starred: [Track]?
            let recentPlayed: [Album]?
            let frequent: [Album]?
            let starredAlbums: [Album]?
            let starredArtists: [Artist]?
            let failure: String?
        }
        let credentialStore = self.credentialStore
        let snapshots = await withTaskGroup(of: Snapshot.self, returning: [Snapshot].self) { group in
            for (account, source) in online {
                group.addTask {
                    async let albumsTask = try? source.recentAlbums(limit: 30)
                    async let playlistsTask = try? source.playlists()
                    async let artistsTask = try? source.artists()
                    async let randomTask = try? source.randomSongs(limit: 30)
                    async let starredTask = try? source.starredTracks()
                    // 货架补充接口走 AppModel 直连（不改 PlaybackCore 协议）。
                    async let recentPlayedTask = try? Self.serverAlbumList(
                        account: account, store: credentialStore,
                        kind: .recentlyPlayed, limit: 30)
                    async let frequentTask = try? Self.serverAlbumList(
                        account: account, store: credentialStore,
                        kind: .frequent, limit: 30)
                    async let starredCatalogTask = try? Self.serverStarredCatalog(
                        account: account, store: credentialStore)
                    let albums = await albumsTask
                    let playlists = await playlistsTask
                    let artists = await artistsTask
                    let discover = await randomTask
                    let starred = await starredTask
                    let starredCatalog = await starredCatalogTask
                    let allFailed = albums == nil && playlists == nil
                        && artists == nil && discover == nil && starred == nil
                    return Snapshot(
                        sourceID: account.sourceID,
                        albums: albums, playlists: playlists,
                        artists: artists, discover: discover,
                        starred: starred,
                        recentPlayed: await recentPlayedTask,
                        frequent: await frequentTask,
                        starredAlbums: starredCatalog?.albums,
                        starredArtists: starredCatalog?.artists,
                        failure: allFailed ? account.name : nil)
                }
            }
            var collected: [Snapshot] = []
            for await snapshot in group { collected.append(snapshot) }
            return collected
        }
        // 旧刷新回来不回写（已被更新的刷新/删账号取代）。
        guard refreshGeneration == generation, !Task.isCancelled else { return false }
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
        let failures = snapshots.compactMap(\.failure)
        libraryError = failures.isEmpty ? nil
            : "\(failures.joined(separator: "、")) 刷新失败，显示的是上次内容"
        albums = merged(\.albums, old: albums) { $0.sourceID }
        recentlyPlayedAlbums = merged(\.recentPlayed, old: recentlyPlayedAlbums) { $0.sourceID }
        frequentAlbums = merged(\.frequent, old: frequentAlbums) { $0.sourceID }
        starredAlbums = merged(\.starredAlbums, old: starredAlbums) { $0.sourceID }
        starredArtists = merged(\.starredArtists, old: starredArtists) { $0.sourceID }
        // 星标专辑/歌手与服务器对齐（拉到才对齐，失败保留本地记录）。
        for account in serverAccounts {
            // Apple Music / Audiobookshelf 无星标接口，跳过对齐，
            // 不把本地收藏清掉。
            if account.kind == .appleMusic || account.kind == .audiobookshelf
                || account.kind == .feiniu || account.kind == .songloft {
                continue
            }
            guard let snapshot = snapshots.first(where: { $0.sourceID == account.sourceID })
            else { continue }
            if let serverStarred = snapshot.starredAlbums {
                favoriteAlbumIDs = favoriteAlbumIDs.filter {
                    !$0.hasPrefix("\(account.sourceID):album:")
                }.union(serverStarred.map(\.id))
            }
            if let serverStarred = snapshot.starredArtists {
                favoriteArtistIDs = favoriteArtistIDs.filter {
                    !$0.hasPrefix("\(account.sourceID):artist:")
                }.union(serverStarred.map(\.id))
            }
        }
        saveFavoriteIDs()
        playlists = merged(\.playlists, old: playlists) { $0.sourceID }
        artists = merged(\.artists, old: artists) { $0.sourceID }
        discoverSongs = merged(\.discover, old: discoverSongs) { $0.sourceID }
        // 收藏与服务器星标双向对齐：该服务器来源的收藏以服务器真星标
        // 为准——没星标的不进、已取消星标的移出。只有点喜欢（同步成功）
        // 或服务器真星标才留在我喜欢里。星标同步在途的来源先跳过，
        // 拉星标失败（starred=nil）的来源也跳过，不误删。
        var mergedFavorites = favorites
        var favoritesChanged = false
        for account in serverAccounts {
            if account.kind == .appleMusic || account.kind == .audiobookshelf {
                continue
            }
            guard let starred = snapshots.first(
                where: { $0.sourceID == account.sourceID })?.starred,
                  (pendingStarSourceIDs[account.sourceID] ?? 0) == 0
            else { continue }
            let starredIDs = Set(starred.map(\.id))
            let beforeCount = mergedFavorites.count
            mergedFavorites.removeAll {
                $0.sourceID == account.sourceID && !starredIDs.contains($0.id)
            }
            if mergedFavorites.count != beforeCount { favoritesChanged = true }
            for track in starred {
                if let index = mergedFavorites.firstIndex(where: { $0.id == track.id }) {
                    if mergedFavorites[index] != track {
                        mergedFavorites[index] = track
                        favoritesChanged = true
                    }
                } else {
                    mergedFavorites.append(track)
                    favoritesChanged = true
                }
            }
        }
        // 去重（旧数据可能有重复条目）。
        var seenFavoriteIDs = Set<String>()
        let deduped = mergedFavorites.filter { seenFavoriteIDs.insert($0.id).inserted }
        if deduped.count != mergedFavorites.count {
            mergedFavorites = deduped
            favoritesChanged = true
        }
        if favoritesChanged {
            favorites = mergedFavorites
            Self.saveTracks(favorites, Self.favoritesKey)
        }
        // 至少一台拉成功就算刷新过（过期判断用）；全成功才停重试。
        if failures.count < online.count {
            lastLibraryRefreshAt = Date()
        }
        // Apple Music 刷新出歌曲后后台批量补歌词/封面，不等逐首播放。
        scheduleAutoMatch(discoverSongs.filter {
            Self.isAppleMusicSourceID($0.sourceID)
        })
        return failures.isEmpty
    }

    /// 已污染收藏迁移清理：来源账号已不存在的收藏/最近（旧版删账号保留
    /// 收藏 + primary 身份复用串台留下的）直接清掉；本地歌保留，
    /// 账号还在的等刷新双向对齐按真星标定。
    private func cleanupOrphanFavoritesAndRecent() {
        let knownSourceIDs = Set(serverAccounts.map(\.sourceID)
            + cloudAccounts.map(\.sourceID) + [localSource.id])
        var seenIDs = Set<String>()
        let cleanedFavorites = favorites.filter {
            knownSourceIDs.contains($0.sourceID) && seenIDs.insert($0.id).inserted
        }
        if cleanedFavorites.count != favorites.count {
            favorites = cleanedFavorites
            Self.saveTracks(favorites, Self.favoritesKey)
        }
        seenIDs = []
        let cleanedRecent = recent.filter {
            knownSourceIDs.contains($0.sourceID) && seenIDs.insert($0.id).inserted
        }
        if cleanedRecent.count != recent.count {
            recent = cleanedRecent
            Self.saveTracks(recent, Self.recentKey)
        }
    }

    public func artistAlbums(_ artist: Artist) async -> [Album] {
        // 电台卡封面兜底每次进发现页都会问一遍，缓存住，
        // 不重复全表扫描+逐来源问服务器。曲库刷新时失效。
        let cacheKey = "\(artist.id)|\(artist.name)"
        if let cached = cachedArtistAlbums[cacheKey] { return cached }
        let value = await computeArtistAlbums(artist)
        cachedArtistAlbums[cacheKey] = value
        return value
    }

    private func computeArtistAlbums(_ artist: Artist) async -> [Album] {
        // 简繁/多来源归一聚合：陈奕迅与陳奕迅的专辑进同一歌手页，
        // 同名专辑（简繁标题）只出一条。
        let key = Self.simplifiedNormalized(artist.name)
        var result: [Album] = []
        var seen = Set<String>()
        func append(_ album: Album) {
            let albumKey = Self.simplifiedNormalized(album.title)
                + "|" + Self.simplifiedNormalized(album.artist)
            if seen.insert(albumKey).inserted { result.append(album) }
        }
        for album in allAlbums where
            Self.simplifiedNormalized(album.artist) == key {
            append(album)
        }
        // 各来源变体逐个问服务器补齐（本地/云盘已在 allAlbums 里）。
        var variants = rawArtistVariants.filter {
            Self.simplifiedNormalized($0.name) == key
        }
        if !variants.contains(where: { $0.id == artist.id }) {
            variants.append(artist)
        }
        for variant in variants
        where variant.sourceID != localSource.id
            && !Self.isCloudSourceID(variant.sourceID) {
            if let source = serverSource(forSourceID: variant.sourceID),
               let remote = try? await source.artistAlbums(variant) {
                for album in remote { append(album) }
            }
        }
        // 歌曲反推专辑兜底（专辑列表没拉到的来源也补上）。
        var counts: [String: Int] = [:]
        var synthesized: [String: Album] = [:]
        for track in allSongs where
            Self.simplifiedNormalized(track.artist) == key {
            let title = track.album ?? "未知专辑"
            let albumKey = Self.simplifiedNormalized(title)
            counts[albumKey, default: 0] += 1
            if synthesized[albumKey] == nil {
                synthesized[albumKey] = Album(
                    sourceID: track.sourceID,
                    sourceAlbumID: track.albumID ?? "library:\(title)",
                    title: Self.simplifiedDisplayName(title),
                    artist: Self.simplifiedDisplayName(track.artist),
                    year: track.year, coverArtID: track.coverArtID)
            }
        }
        for (albumKey, album) in synthesized {
            append(Album(
                sourceID: album.sourceID,
                sourceAlbumID: album.sourceAlbumID, title: album.title,
                artist: album.artist, year: album.year,
                coverArtID: album.coverArtID,
                songCount: counts[albumKey]))
        }
        return result
    }

    public func albumTracks(_ album: Album) async -> [Track] {
        if album.sourceID == localSource.id {
            return localTracks.filter {
                Self.simplifiedNormalized($0.artist)
                    == Self.simplifiedNormalized(album.artist)
                    && Self.simplifiedNormalized($0.album ?? "未知专辑")
                        == Self.simplifiedNormalized(album.title)
            }.sorted { ($0.trackNumber ?? 0) < ($1.trackNumber ?? 0) }
        }
        if Self.isCloudSourceID(album.sourceID) {
            return cloudTracks.filter {
                $0.sourceID == album.sourceID
                    && Self.simplifiedNormalized($0.artist)
                        == Self.simplifiedNormalized(album.artist)
                    && Self.simplifiedNormalized($0.album ?? "云盘")
                        == Self.simplifiedNormalized(album.title)
            }
        }
        guard let source = serverSource(forSourceID: album.sourceID) else { return [] }
        do { return try await source.albumTracks(album) }
        catch { reportError(error); return [] }
    }

    /// 读取歌单曲目；读取失败返回 nil，空歌单返回空数组。
    public func loadPlaylistTracks(_ playlist: Playlist) async -> [Track]? {
        guard let source = serverSource(forSourceID: playlist.sourceID) else { return nil }
        do { return try await source.playlistTracks(playlist) }
        catch { reportError(error); return nil }
    }

    public func playlistTracks(_ playlist: Playlist) async -> [Track] {
        guard let source = serverSource(forSourceID: playlist.sourceID) else { return [] }
        do { return try await source.playlistTracks(playlist) }
        catch { reportError(error); return [] }
    }

    public func coverURL(for track: Track, size: Int = 300) async -> URL? {
        guard let source = serverSource(forSourceID: track.sourceID) else { return nil }
        let artID = track.coverArtID ?? track.sourceTrackID
        guard !artID.isEmpty else { return nil }
        return await source.coverURL(coverArtID: artID, size: size)
    }

    // MARK: - 封面缓存

    /// 缓存 key：来源（服务器带主机名）+ 条目身份（歌名/歌手/
    /// 专辑/时长/id）+ coverArtID + 尺寸。旧 key 只带 coverArtID，
    /// 元数据纠正后同 id 还命中旧错图；build54 全量升版，
    /// 旧错图和旧负缓存一起失效重取。
    private func coverCacheKey(sourceID: String, artID: String?, fallbackID: String,
                               kind: String, size: Int,
                               identity: String = "") -> String {
        var source = sourceID
        if ServerAccount.isServerSourceID(sourceID) {
            let host = serverAccounts.first(where: { $0.sourceID == sourceID })?.host
                ?? (sourceID == "subsonic"
                    ? Self.validatedServerURL(serverURLText)?.host : nil)
            if let host { source = "\(sourceID)@\(host)" }
        }
        let art = (artID?.isEmpty == false) ? artID! : fallbackID
        return "v54|\(kind)|\(source)|\(fallbackID)|\(identity)|\(art)|\(size)"
    }

    private func trackCoverIdentity(_ track: Track) -> String {
        "\(track.title)|\(track.artist)|\(track.album ?? "")|\(track.durationSeconds ?? -1)"
    }

    public func refreshCoverCacheSize() async {
        coverCacheBytes = await coverCache.diskUsageBytes()
    }

    public func clearCoverCache() async {
        await coverCache.clear()
        #if canImport(UIKit)
        echoRowImageCache.removeAll()
        #endif
        coverCacheBytes = 0
    }

    public func refreshAudioCacheSize() async {
        audioCacheBytes = await audioCache.diskUsageBytes() + AudioTranscoder.cacheBytes()
    }

    public func clearAudioCache() async {
        await audioCache.clear()
        if currentTrack == nil { AudioTranscoder.clearCache(keeping: nil) }
        await refreshAudioCacheSize()
    }

    /// 封面获取统一走两级缓存：命中直接返回不请求；未命中才按来源取，
    /// 成功写盘，失败负缓存短时。来源还没就绪（服务器/云盘未恢复）时
    /// 不写负缓存，避免启动瞬间把封面毒化半小时。
    public func coverData(for track: Track, size: Int = 300,
                          forceRetry: Bool = false) async -> Data? {
        let key = coverCacheKey(sourceID: track.sourceID, artID: track.coverArtID,
                                fallbackID: track.sourceTrackID, kind: "track",
                                size: size, identity: trackCoverIdentity(track))
        if track.sourceID == localSource.id {
            // 本地不先读封面缓存：内嵌/手动封面每次现取（来源内
            // 有缓存），同名文件替换、封面纠正立刻生效，不串旧图。
            if let data = await localSource.artworkData(for: track) {
                return data
            }
            if let cached = await coverCache.data(forKey: key) { return cached }
            if !forceRetry, await coverCache.isNegativeCached(forKey: key) { return nil }
            let data = MatchedMetadataStore.shared.coverData(for: track)
            if let data { coverCache.store(data, forKey: key) }
            else { coverCache.storeNegative(forKey: key) }
            return data
        }
        if let cached = await coverCache.data(forKey: key) { return cached }
        // 另一尺寸缓存有图就先用：播放页 600 与列表 300 各存一份，
        // 一份被负缓存毒化时另一份常是好的（灵动岛有图播放页占位）。
        let altKey = coverCacheKey(sourceID: track.sourceID, artID: track.coverArtID,
                                   fallbackID: track.sourceTrackID, kind: "track",
                                   size: size == 600 ? 300 : 600,
                                   identity: trackCoverIdentity(track))
        if let alt = await coverCache.data(forKey: altKey) {
            coverCache.store(alt, forKey: key)
            return alt
        }
        if Self.isCloudSourceID(track.sourceID) {
            if let matched = MatchedMetadataStore.shared.coverData(for: track) {
                // 进两级缓存：不然每行出现都同步读一次匹配封面文件。
                coverCache.store(matched, forKey: key)
                return matched
            }
            guard let source = cloudSource(for: track) else { return nil }
            if !forceRetry, await coverCache.isNegativeCached(forKey: key) { return nil }
            // 单飞：列表滚动时同一首封面被多行同时请求，只拉一次，
            // 不让云盘接口被封面请求淹没拖卡整个 app。
            if let existing = coverInFlight[key] { return await existing.value }
            let task = Task<Data?, Never> { await source.coverData(for: track) }
            coverInFlight[key] = task
            let data = await task.value
            coverInFlight[key] = nil
            if let data { coverCache.store(data, forKey: key) }
            else { coverCache.storeNegative(forKey: key) }
            return data
        }
        // Apple Music 自带 artwork 优先于匹配网图；没有自带图
        // 才用严判过的匹配封面。
        let hasOwnArtwork = track.coverArtID?.hasPrefix("http") == true
        if Self.isAppleMusicSourceID(track.sourceID), !hasOwnArtwork,
           let matched = MatchedMetadataStore.shared.coverData(for: track) {
            coverCache.store(matched, forKey: key)
            return matched
        }
        // coverArtID 已给时只认它：失效就占位/走严判兜底，
        // 不拿歌曲 id/专辑 id 猜图（id 命名空间撞了就串图）。
        // 没给 coverArtID 才用歌曲 id（Subsonic getCoverArt 认歌曲 id）。
        let candidates: [String?]
        if Self.isAppleMusicSourceID(track.sourceID) {
            candidates = hasOwnArtwork
                ? [track.coverArtID]
                : [track.coverArtID, "am-song:\(track.sourceTrackID)",
                   track.albumID.map { "am-album:\($0)" }]
        } else if track.coverArtID?.isEmpty == false {
            candidates = [track.coverArtID]
        } else {
            candidates = [track.sourceTrackID]
        }
        if let data = await coverData(sourceID: track.sourceID,
                                      candidates: candidates,
                                      cacheKey: key, size: size,
                                      forceRetry: forceRetry) {
            return data
        }
        // 匹配封面再兜一次（严判过的记录），不只 Apple Music 无自带图时。
        if let matched = MatchedMetadataStore.shared.coverData(for: track) {
            coverCache.store(matched, forKey: key)
            return matched
        }
        guard Self.isAppleMusicSourceID(track.sourceID) else { return nil }
        return await appleMusicITunesCover(
            title: track.title, artist: track.artist, album: track.album,
            duration: track.durationSeconds.map(Double.init),
            cacheKey: key, size: size, forceRetry: forceRetry)
    }

    /// 专辑封面统一入口（列表/详情/歌手页都走这里）：
    /// 本地/云盘先借同专辑歌曲的封面，服务器/Apple Music 用
    /// 自带封面，都没有再全网按专辑名+歌手严判补图并缓存。
    public func coverData(for album: Album, size: Int = 300) async -> Data? {
        let key = coverCacheKey(sourceID: album.sourceID, artID: album.coverArtID,
                                fallbackID: album.sourceAlbumID, kind: "album",
                                size: size,
                                identity: "\(album.title)|\(album.artist)")
        if let cached = await coverCache.data(forKey: key) { return cached }
        if album.sourceID == localSource.id {
            if let track = localTracks.first(where: {
                Self.simplifiedNormalized($0.artist)
                    == Self.simplifiedNormalized(album.artist)
                    && Self.simplifiedNormalized($0.album ?? "未知专辑")
                        == Self.simplifiedNormalized(album.title)
            }), let data = await coverData(for: track, size: size) {
                coverCache.store(data, forKey: key)
                return data
            }
        } else if Self.isCloudSourceID(album.sourceID) {
            if let track = cloudTracks.first(where: {
                $0.sourceID == album.sourceID
                    && Self.simplifiedNormalized($0.artist)
                        == Self.simplifiedNormalized(album.artist)
                    && Self.simplifiedNormalized($0.album ?? "云盘")
                        == Self.simplifiedNormalized(album.title)
            }), let data = await coverData(for: track, size: size) {
                coverCache.store(data, forKey: key)
                return data
            }
        } else {
            let candidates: [String?] = Self.isAppleMusicSourceID(album.sourceID)
                ? (album.coverArtID?.hasPrefix("http") == true
                    ? [album.coverArtID]
                    : [album.coverArtID, "am-album:\(album.sourceAlbumID)"])
                : (album.coverArtID?.isEmpty == false
                    ? [album.coverArtID] : [album.sourceAlbumID])
            if let data = await coverData(sourceID: album.sourceID,
                                          candidates: candidates,
                                          cacheKey: key, size: size) {
                return data
            }
            if Self.isAppleMusicSourceID(album.sourceID),
               let data = await appleMusicITunesCover(
                title: album.title, artist: album.artist, album: album.title,
                albumOnly: true, cacheKey: key, size: size) {
                return data
            }
        }
        // 自带封面没有/失效：全网补（专辑名+歌手严判，见
        // OnlineMetadataService.albumArtworkURL）。单独负缓存
        // key + 单飞，列表滚动不反复全网搜同一张专辑。
        let webKey = key + "|web62"
        if await coverCache.isNegativeCached(forKey: webKey) { return nil }
        if let existing = coverInFlight[webKey] { return await existing.value }
        let task = Task<Data?, Never> {
            guard let url = await OnlineMetadataService()
                .albumArtworkURL(album: album.title, artist: album.artist),
                  let (data, response) = try? await SecureURLSession.shared
                    .data(from: url),
                  (response as? HTTPURLResponse).map(
                    { (200..<300).contains($0.statusCode) }) ?? false,
                  data.count > 100, data.count < 5_000_000,
                  Self.isImageData(data) else { return nil }
            return data
        }
        coverInFlight[webKey] = task
        let data = await task.value
        coverInFlight[webKey] = nil
        if let data { coverCache.store(data, forKey: key) }
        else { coverCache.storeNegative(forKey: webKey) }
        return data
    }

    public func coverData(for playlist: Playlist, size: Int = 300) async -> Data? {
        let key = coverCacheKey(sourceID: playlist.sourceID, artID: playlist.coverArtID,
                                fallbackID: playlist.sourcePlaylistID,
                                kind: "playlist", size: size,
                                identity: playlist.name)
        let candidates: [String?] = Self.isAppleMusicSourceID(playlist.sourceID)
            ? (playlist.coverArtID?.hasPrefix("http") == true
                ? [playlist.coverArtID]
                : [playlist.coverArtID, "am-playlist:\(playlist.sourcePlaylistID)"])
            : (playlist.coverArtID?.isEmpty == false
                ? [playlist.coverArtID] : [playlist.sourcePlaylistID])
        if let data = await coverData(sourceID: playlist.sourceID,
                                      candidates: candidates,
                                      cacheKey: key, size: size) {
            return data
        }
        // Apple Music 自建歌单常无封面：用歌单第一首歌的封面。
        guard Self.isAppleMusicSourceID(playlist.sourceID),
              let first = await playlistTracks(playlist).first,
              let data = await coverData(for: first, size: size) else { return nil }
        coverCache.store(data, forKey: key)
        return data
    }

    /// 服务器封面下载：coverArtID 为空/失效时依次用歌曲 id、专辑 id 兜底
    /// （Subsonic getCoverArt 的 id 可为歌曲/专辑 id），失败重试一次，
    /// 校验是真图片才返回，不把错误页当封面。成功写盘、失败负缓存。
    private func coverData(sourceID: String, candidates: [String?],
                           cacheKey: String, size: Int,
                           forceRetry: Bool = false) async -> Data? {
        if let cached = await coverCache.data(forKey: cacheKey) { return cached }
        guard let source = serverSource(forSourceID: sourceID) else { return nil }
        if !forceRetry, await coverCache.isNegativeCached(forKey: cacheKey) { return nil }
        var seen = Set<String>()
        for candidate in candidates {
            guard let candidate, !candidate.isEmpty, seen.insert(candidate).inserted,
                  let url = await source.coverURL(coverArtID: candidate, size: size)
            else { continue }
            for attempt in 0..<2 {
                if attempt > 0 { try? await Task.sleep(nanoseconds: 400_000_000) }
                var coverRequest = URLRequest(url: url)
                for (field, value) in await source.coverHeaders(coverArtID: candidate) {
                    coverRequest.setValue(value, forHTTPHeaderField: field)
                }
                guard let (data, response) = try? await SecureURLSession.shared.data(for: coverRequest),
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


    static func isAppleMusicSourceID(_ sourceID: String) -> Bool {
        sourceID.hasPrefix("appleMusic:")
    }

    /// Apple Music 封面兜底：先 MediaPlayer 本地资料库 artwork，
    /// 再 iTunes Search（美区优先）。匹配先繁转简（美区/台区歌名
    /// 多繁体、歌手常英文名如 Eason Chan，旧严格相等全灭是
    /// build50 封面全占位主因）：歌名简体相等 +（歌手简体相等
    /// 或专辑相等或 iTunes artistId 对上）才用，防串图。
    private var appleCoverMissUntil: [String: Date] = [:]
    private var appleArtistIDCache: [String: Int] = [:]

    /// 繁转简+折叠很贵（Hant-Hans transform），发现页每次渲染
    /// 都对全部歌手/专辑名跑一遍必卡（build57 简繁归一引入）。
    /// 结果按原文缓存，同一名字只算一次。
    private static var normalizedCache: [String: String] = [:]
    private static var displayNameCache: [String: String] = [:]

    private static func simplifiedNormalized(_ text: String?) -> String {
        let raw = text ?? ""
        if let hit = normalizedCache[raw] { return hit }
        let value = OnlineMetadataService.normalizedForMatching(raw)
            .replacingOccurrences(of: " ", with: "")
        if normalizedCache.count > 30000 { normalizedCache.removeAll() }
        normalizedCache[raw] = value
        return value
    }

    /// 歌手身份键：简繁归一（陈奕迅 = 陳奕迅），全 app 歌手
    /// 列表/搜索/详情/收藏都认这个键，不重复出现同一个人。
    public func artistIdentityKey(_ name: String) -> String {
        Self.simplifiedNormalized(name)
    }

    /// 显示名简体化（陳奕迅 -> 陈奕迅），英文名不变。
    static func simplifiedDisplayName(_ name: String) -> String {
        if let hit = displayNameCache[name] { return hit }
        let value = name.applyingTransform(
            StringTransform(rawValue: "Hant-Hans"), reverse: false) ?? name
        if displayNameCache.count > 30000 { displayNameCache.removeAll() }
        displayNameCache[name] = value
        return value
    }

    /// 同一歌手多来源/简繁写法合并成一条：代表条目优先有封面、
    /// 专辑多、名字已是简体的；专辑数按归一专辑名去重数。
    func mergedArtists(_ input: [Artist]) -> [Artist] {
        var groups: [String: [Artist]] = [:]
        var order: [String] = []
        for artist in input {
            let key = Self.simplifiedNormalized(artist.name)
            let groupKey = key.isEmpty ? artist.id : key
            if groups[groupKey] == nil { order.append(groupKey) }
            groups[groupKey, default: []].append(artist)
        }
        // 专辑名按歌手键一遍扫完建表：旧版每个歌手组都全表
        // filter allAlbums 并逐张繁转简，歌手×专辑平方级，
        // 发现页一进来算电台就卡主线程。
        var titlesByArtist: [String: Set<String>] = [:]
        for album in allAlbums {
            titlesByArtist[Self.simplifiedNormalized(album.artist),
                           default: []]
                .insert(Self.simplifiedNormalized(album.title))
        }
        return order.compactMap { groupKey in
            guard let variants = groups[groupKey], !variants.isEmpty
            else { return nil }
            let representative = variants.map { artist in
                (artist, (artist.coverArtID != nil ? 4 : 0)
                    + (artist.name == Self.simplifiedDisplayName(artist.name)
                       ? 2 : 0)
                    + min(artist.albumCount ?? 0, 99) / 100)
            }.sorted { lhs, rhs in
                if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
                return lhs.0.id < rhs.0.id
            }.first!.0
            let albumTitles = titlesByArtist[groupKey] ?? []
            let count = albumTitles.isEmpty
                ? variants.compactMap(\.albumCount).max()
                : albumTitles.count
            return Artist(
                sourceID: representative.sourceID,
                sourceArtistID: representative.sourceArtistID,
                name: Self.simplifiedDisplayName(representative.name),
                albumCount: count,
                coverArtID: representative.coverArtID
                    ?? variants.first(where: { $0.coverArtID != nil })?.coverArtID)
        }
    }

    /// 未合并的歌手变体（各来源原始条目），收藏/详情聚合用。
    var rawArtistVariants: [Artist] {
        if let cachedRawArtistVariants { return cachedRawArtistVariants }
        var result = artists + localArtists
        var seen = Set<String>()
        for track in cloudTracks {
            let key = "\(track.sourceID)|\(Self.simplifiedNormalized(track.artist))"
            guard seen.insert(key).inserted else { continue }
            result.append(Artist(
                sourceID: track.sourceID,
                sourceArtistID: track.artist,
                name: track.artist,
                coverArtID: track.coverArtID))
        }
        cachedRawArtistVariants = result
        return result
    }

    /// 发现页电台歌手（收藏歌手 + 最近播放歌手派生，去重前 10）。
    /// 结果缓存：页面每次重渲染只读缓存，不再对全部歌手逐个
    /// 繁转简线性查找（build57 起发现页卡的主因）。
    public var discoverStationArtists: [Artist] {
        if let cachedStationArtists { return cachedStationArtists }
        var seen = Set<String>()
        var result: [Artist] = []
        for artist in favoriteArtists {
            if result.count >= 10 { break }
            if seen.insert(artistIdentityKey(artist.name)).inserted {
                result.append(artist)
            }
        }
        if result.count < 10 {
            let byKey = Dictionary(
                allArtists.map { (artistIdentityKey($0.name), $0) },
                uniquingKeysWith: { first, _ in first })
            for track in recent {
                if result.count >= 10 { break }
                let key = artistIdentityKey(track.artist)
                guard seen.insert(key).inserted else { continue }
                result.append(byKey[key] ?? Artist(
                    sourceID: track.sourceID,
                    sourceArtistID: track.artistID ?? track.artist,
                    name: track.artist, coverArtID: track.coverArtID))
            }
        }
        cachedStationArtists = result
        return result
    }

    /// 发现页智能随机池（去重）。缓存同上，渲染不重拼大数组。
    public var discoverShufflePool: [Track] {
        if let cachedShufflePool { return cachedShufflePool }
        let pool = offlineMode
            ? localTracks + downloadedTracks
            : discoverSongs + favorites + localTracks
        var seen = Set<String>()
        let value = pool.filter { seen.insert($0.id).inserted }
        cachedShufflePool = value
        return value
    }

    private func appleMusicITunesCover(
        title: String?, artist: String, album: String?,
        duration: Double? = nil, albumOnly: Bool = false,
        cacheKey: String, size: Int, forceRetry: Bool = false
    ) async -> Data? {
        if !forceRetry, let until = appleCoverMissUntil[cacheKey], until > Date() {
            return nil
        }
        if let title, !albumOnly, let data = mediaPlayerArtwork(
            title: title, artist: artist, album: album,
            duration: duration, size: size) {
            coverCache.store(data, forKey: cacheKey)
            return data
        }
        struct Item: Decodable {
            let trackName: String?
            let collectionName: String?
            let artistName: String?
            let artistId: Int?
            let artworkUrl100: String?
            let trackTimeMillis: Int?
        }
        struct Response: Decodable { let results: [Item] }
        func fetch(_ components: URLComponents) async -> [Item] {
            guard let url = components.url,
                  let (data, response) = try? await SecureURLSession.shared
                    .data(from: url),
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let decoded = try? JSONDecoder().decode(
                    Response.self, from: data) else { return [] }
            return decoded.results
        }
        func search(term: String, entity: String, country: String,
                    limit: Int = 25) async -> [Item] {
            var components = URLComponents(
                string: "https://itunes.apple.com/search")
            components?.queryItems = [
                URLQueryItem(name: "term", value: term),
                URLQueryItem(name: "media", value: "music"),
                URLQueryItem(name: "entity", value: entity),
                URLQueryItem(name: "limit", value: String(limit)),
                URLQueryItem(name: "country", value: country),
            ]
            guard let components else { return [] }
            return await fetch(components)
        }
        func downloadArtwork(_ item: Item) async -> Data? {
            guard let artwork = item.artworkUrl100 else { return nil }
            var text = artwork
            if let range = text.range(of: "[0-9]+x[0-9]+bb",
                                      options: .regularExpression) {
                let px = max(60, size)
                text.replaceSubrange(range, with: "\(px)x\(px)bb")
            }
            guard let artworkURL = URL(string: text),
                  let (imageData, imageResponse) = try? await SecureURLSession
                    .shared.data(from: artworkURL),
                  let imageHTTP = imageResponse as? HTTPURLResponse,
                  (200..<300).contains(imageHTTP.statusCode),
                  imageData.count > 100, Self.isImageData(imageData)
            else { return nil }
            coverCache.store(imageData, forKey: cacheKey)
            appleCoverMissUntil[cacheKey] = nil
            return imageData
        }
        let wantedTitle = Self.simplifiedNormalized(title ?? album)
        let wantedArtist = Self.simplifiedNormalized(artist)
        let wantedAlbum = Self.simplifiedNormalized(album)
        let knownAlbum = OnlineMetadataService.knownAlbum(album) != nil
        func albumState(_ item: Item) -> Bool? {
            guard knownAlbum else { return nil }
            let found = Self.simplifiedNormalized(item.collectionName)
            return found.isEmpty ? nil : found == wantedAlbum
        }
        func durationOK(_ item: Item) -> Bool? {
            guard let duration, let millis = item.trackTimeMillis
            else { return nil }
            return abs(Double(millis) / 1000 - duration) <= 3
        }
        func itemMatches(_ item: Item, artistID: Int?) -> Bool {
            // 歌名必须全等（繁简规范化后），不再认「专辑名=歌名」；
            // 专辑封面只认专辑名全等。
            if albumOnly {
                guard Self.simplifiedNormalized(item.collectionName)
                        == wantedAlbum else { return false }
            } else if title != nil {
                guard Self.simplifiedNormalized(item.trackName) == wantedTitle
                else { return false }
            }
            // 专辑已知且不一致直接拒（同歌不同专辑图不同）。
            if albumState(item) == false { return false }
            if durationOK(item) == false { return false }
            let name = Self.simplifiedNormalized(item.artistName)
            if !name.isEmpty, name == wantedArtist { return true }
            // 歌手英文别名（陈奕迅/Eason Chan）：artistId 对上
            // 还要专辑对上或时长对上才认，防首条查错人串图。
            if let artistID, item.artistId == artistID {
                return albumState(item) == true || durationOK(item) == true
                    || (title == nil && album == nil)
            }
            return false
        }
        for country in ["US", "TW", "HK", "JP", "SG", "CN"] {
            // 先按歌手名查 iTunes artistId（陈奕迅 -> Eason Chan），
            // 后面歌名对上 + artistId 对上即认，不靠歌手名字符串。
            let artistKey = "\(country)|\(wantedArtist)"
            var artistID = appleArtistIDCache[artistKey]
            if artistID == nil {
                let found = await search(term: artist, entity: "musicArtist",
                                         country: country, limit: 5)
                // 搜索词就是歌手名，首条即该歌手（别名也算）。
                artistID = found.first?.artistId
                if let artistID { appleArtistIDCache[artistKey] = artistID }
            }
            let term = [artist, title ?? album].compactMap { $0 }
                .joined(separator: " ")
            let entity = albumOnly || (title == nil && album != nil)
                ? "album" : "song"
            let results = await search(term: term, entity: entity,
                                       country: country)
            // 多个不同专辑都过判且分不清时不套（宁可占位）。
            let matches = results.filter {
                itemMatches($0, artistID: artistID)
            }
            let matchAlbums = Set(matches.map {
                Self.simplifiedNormalized($0.collectionName)
            })
            if matchAlbums.count <= 1 || knownAlbum,
               let match = matches.first,
               let data = await downloadArtwork(match) {
                return data
            }
            // 歌手页（无歌名专辑）：用 artistId 查其歌曲取首图。
            if title == nil, album == nil, let artistID {
                var components = URLComponents(
                    string: "https://itunes.apple.com/lookup")
                components?.queryItems = [
                    URLQueryItem(name: "id", value: String(artistID)),
                    URLQueryItem(name: "entity", value: "song"),
                    URLQueryItem(name: "limit", value: "5"),
                    URLQueryItem(name: "country", value: country),
                ]
                if let components {
                    for item in await fetch(components) {
                        if let data = await downloadArtwork(item) {
                            return data
                        }
                    }
                }
            }
        }
        appleCoverMissUntil[cacheKey] = Date().addingTimeInterval(10 * 60)
        return nil
    }

    /// MediaPlayer 本地资料库 artwork（MusicKit artwork 为空时
    /// 系统媒体库里常有图）。按歌名查、歌手/专辑简体对上才用。
    private func mediaPlayerArtwork(
        title: String, artist: String, album: String?,
        duration: Double? = nil, size: Int
    ) -> Data? {
        #if os(iOS) && canImport(MediaPlayer) && canImport(UIKit)
        let query = MPMediaQuery.songs()
        query.addFilterPredicate(MPMediaPropertyPredicate(
            value: title, forProperty: MPMediaItemPropertyTitle))
        let wantedArtist = Self.simplifiedNormalized(artist)
        let wantedAlbum = Self.simplifiedNormalized(album)
        for item in query.items ?? [] {
            let itemArtist = Self.simplifiedNormalized(item.artist)
            let itemAlbum = Self.simplifiedNormalized(item.albumTitle)
            let albumOK = !wantedAlbum.isEmpty && itemAlbum == wantedAlbum
            let durationOK = duration.map {
                abs(item.playbackDuration - $0) <= 3
            } ?? false
            // 歌手对上才用；歌手别名时要专辑+时长都对上。
            guard itemArtist == wantedArtist || (albumOK && durationOK)
            else { continue }
            if !wantedAlbum.isEmpty, !itemAlbum.isEmpty, !albumOK {
                continue
            }
            let px = CGFloat(max(60, size))
            if let image = item.artwork?.image(at: CGSize(width: px, height: px)),
               let data = image.jpegData(compressionQuality: 0.9),
               data.count > 100 {
                return data
            }
        }
        return nil
        #else
        return nil
        #endif
    }

    static func isImageData(_ data: Data) -> Bool {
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
        searchTask?.cancel()
        let task = Task<Void, Never> { @MainActor [weak self] in
            _ = await self?.performSearch(query)
        }
        searchTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    public func selectSearchVariant(_ variant: Track, replacing track: Track) {
        guard let index = searchResults.firstIndex(where: { $0.id == track.id }) else { return }
        let variants = searchVariants[track.id] ?? [track]
        searchResults[index] = variant
        searchVariants[variant.id] = variants
        if variant.id != track.id { searchVariants[track.id] = nil }
    }

    private func performSearch(_ query: String) async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        searchGeneration += 1
        let generation = searchGeneration
        guard !q.isEmpty else {
            searchResults = []; searchAlbums = []; searchArtists = []
            searchPlaylists = []; searchVariants = [:]
            searchErrorMessage = nil
            isSearching = false
            return
        }
        isSearching = true
        // 只清搜索自己的文案，不动全局 errorMessage（播放错误与搜索无关）。
        searchErrorMessage = nil
        defer {
            if searchGeneration == generation { isSearching = false }
        }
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
                        } catch is CancellationError {
                            return CatalogResult(index: index, catalog: nil, errorText: nil)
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
            guard searchGeneration == generation, !Task.isCancelled else { return }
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
                searchErrorMessage = firstError
            }
        }
        var searchSources: [any MusicSource] = [localSource]
        // 每台服务器一个静态源，id 用各自 sourceID，去重不串台。
        for account in serverAccounts {
            searchSources.append(StaticMusicSource(
                id: account.sourceID,
                tracks: serverTracks.filter { $0.sourceID == account.sourceID }))
        }
        searchSources += cloudAccounts.compactMap { cloudSources[$0.id] }.map { $0 as any MusicSource }
        let library = UnifiedMusicLibrary(sources: searchSources)
        var results: [Track] = []
        var variants: [String: [Track]] = [:]
        if let merged = try? await library.search(q) {
            results = merged.map(\.preferredTrack)
            for item in merged where item.variants.count > 1 {
                variants[item.preferredTrack.id] = item.variants
            }
        } else {
            results = serverTracks
        }
        // 简繁归一、多词模糊搜：搜陈奕迅能找到陳奕迅，搜“taylor love”也能命中
        // “Taylor Swift - Love Story”，词序与是否相邻不限。
        let queryMatch = EchoSearchQuery(q)
        func matches(_ text: String) -> Bool { queryMatch.matches(text) }
        foundAlbums += localAlbums.filter {
            queryMatch.matchesAllFields([$0.title, $0.artist])
        }
        foundAlbums += cloudAlbums.filter {
            queryMatch.matchesAllFields([$0.title, $0.artist])
        }
        foundAlbums += allAlbums.filter {
            queryMatch.matchesAllFields([$0.title, $0.artist])
        }
        foundArtists += allArtists.filter { matches($0.name) }
        // 歌曲也归一补齐（服务器/本地按原文搜不到简繁另一写法或词序不同时）。
        var resultIDs = Set(results.map(\.id))
        for track in allSongs
        where queryMatch.matchesAllFields([track.title, track.artist, track.album ?? ""]) {
            if resultIDs.insert(track.id).inserted {
                results.append(track)
            }
        }
        guard searchGeneration == generation, !Task.isCancelled else { return }
        searchResults = results
        searchVariants = variants
        // 专辑简繁同名只出一条。
        var seenAlbumKeys = Set<String>()
        searchAlbums = foundAlbums.filter {
            seenAlbumKeys.insert(
                Self.simplifiedNormalized($0.title) + "|"
                    + Self.simplifiedNormalized($0.artist)).inserted
        }
        searchArtists = mergedArtists(foundArtists)
        searchPlaylists = playlists.filter { matches($0.name) }
        if results.isEmpty && foundAlbums.isEmpty && foundArtists.isEmpty
            && searchPlaylists.isEmpty && searchErrorMessage == nil {
            searchErrorMessage = hasServer ? "没搜到" : "没搜到。先在设置里配服务器，或导入本地歌曲"
        }
    }

    /// 下载歌曲到本地曲库，离线也能播。排队逐首下，后点的不会被
    /// 静默吞掉；已下载的直接提示。
    public func download(_ track: Track) async {
        guard track.sourceID != localSource.id else { return }
        if isDownloaded(track) {
            importNotice = "《\(track.title)》已经下载过了"
            return
        }
        guard activeDownloadTrack?.id != track.id,
              !downloadQueue.contains(where: { $0.id == track.id }) else {
            importNotice = "《\(track.title)》已在下载队列里"
            return
        }
        downloadQueue.append(track); downloadQueueTracks = downloadQueue
        guard downloadWorkerTask == nil else { return }
        isDownloading = true
        downloadWorkerTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !self.downloadQueue.isEmpty {
                while self.downloadsPaused && !self.downloadQueue.isEmpty {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
                guard !self.downloadQueue.isEmpty else { break }
                let next = self.downloadQueue.removeFirst()
                self.downloadQueueTracks = self.downloadQueue
                self.activeDownloadTrack = next
                let task = Task<Void, Never> { @MainActor [weak self] in
                    _ = await self?.performDownload(next)
                }
                self.activeDownloadTask = task
                await task.value
                self.activeDownloadTask = nil
                self.activeDownloadTrack = nil
            }
            self.isDownloading = false
            self.downloadWorkerTask = nil
        }
        await downloadWorkerTask?.value
    }

    /// 真取消：排队项删队列，正在下的取消任务（URLSession 随之取消）。
    public func cancelQueuedDownload(_ track: Track) {
        downloadQueue.removeAll { $0.id == track.id }
        downloadQueueTracks = downloadQueue
        if activeDownloadTrack?.id == track.id {
            activeDownloadTask?.cancel()
        }
    }

    private func performDownload(_ track: Track) async {
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("echonest-download-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        do {
            let mime: String?
            if Self.isCloudSourceID(track.sourceID) {
                guard let source = cloudSource(for: track) else {
                    throw MusicSourceError.unsupportedTrack
                }
                mime = try await source.downloadFile(for: track, to: temp)
            } else if let source = serverSource(forSourceID: track.sourceID) {
                let url = try await source.streamURL(for: track)
                var request = URLRequest(url: url)
                request.timeoutInterval = 120
                for (field, value) in await source.streamHeaders(for: track) {
                    request.setValue(value, forHTTPHeaderField: field)
                }
                mime = try await downloadToFile(request, to: temp)
            } else {
                throw MusicSourceError.unsupportedTrack
            }
            if let mime, mime.contains("text/html") || mime.contains("application/json") {
                throw MusicSourceError.malformedResponse
            }
            // 扩展名按 MIME 判，判不出退回文件名/路径扩展名。
            var ext = audioExtension(forMIMEType: mime)
            if ext == nil {
                let candidate = (track.sourceTrackID as NSString).pathExtension.lowercased()
                if WebDAVMusicSource.audioExtensions.contains(candidate) {
                    ext = candidate
                } else if let ref = NativeCloudRef.decode(track.sourceTrackID) {
                    let refExt = (ref.name as NSString).pathExtension.lowercased()
                    if WebDAVMusicSource.audioExtensions.contains(refExt) { ext = refExt }
                }
            }
            try Task.checkCancellation()
            let localID = try await installDownloadedFile(
                temp, suggestedName: "\(track.artist) - \(track.title).\(ext ?? "mp3")")
            downloadMap[track.id] = localID
            UserDefaults.standard.set(downloadMap, forKey: Self.downloadMapKey)
            // 下载队列后台下完静默完成，状态在下载页/资料库里看，
            // 不弹完成提示打断正在做的事。
        } catch is CancellationError {
            // 取消不报错。
        } catch {
            reportError(error, prefix: "下载失败：")
        }
    }

    /// 把下载好的临时文件装进本地曲库 Downloads/，返回本地
    /// sourceTrackID（相对路径），同名自动编号不覆盖。
    private func installDownloadedFile(_ temp: URL, suggestedName: String) async throws -> String {
        let dir = LocalMusicSource.libraryDirectory
            .appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = suggestedName
            .components(separatedBy: CharacterSet(charactersIn: "/\\:"))
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let base = safe.isEmpty ? "download.mp3" : safe
        var dest = dir.appendingPathComponent(base)
        if dest.pathExtension.isEmpty { dest = dest.appendingPathExtension("mp3") }
        var counter = 2
        while FileManager.default.fileExists(atPath: dest.path) {
            let stem = (base as NSString).deletingPathExtension
            dest = dir.appendingPathComponent("\(stem) \(counter).\(dest.pathExtension)")
            counter += 1
        }
        try FileManager.default.moveItem(at: temp, to: dest)
        localTracks = await localSource.reload()
        return "Downloads/\(dest.lastPathComponent)"
    }

    public func importLocal(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        let knownIDs = Set(localTracks.map(\.id))
        do {
            localTracks = try await localSource.importFiles(urls)
            // 新导入的歌后台自动匹配封面/歌词/信息（严格匹配才套）。
            scheduleAutoMatch(localTracks.filter { !knownIDs.contains($0.id) })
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
        let mapBefore = downloadMap.count
        downloadMap = downloadMap.filter { $0.value != track.sourceTrackID }
        if downloadMap.count != mapBefore {
            UserDefaults.standard.set(downloadMap, forKey: Self.downloadMapKey)
        }
        favorites.removeAll { $0.id == track.id }
        Self.saveTracks(favorites, Self.favoritesKey)
    }

    // MARK: - 本地歌自定义（歌词/歌手名/封面）

    /// 编辑后的本地曲目同步到收藏/最近/队列/当前曲/搜索结果，锁屏一起刷新。
    func syncEditedLocalTrack(_ updated: Track) {
        func replace(in list: inout [Track]) {
            for index in list.indices where list[index].id == updated.id {
                list[index] = updated
            }
        }
        replace(in: &favorites); Self.saveTracks(favorites, Self.favoritesKey)
        replace(in: &recent); Self.saveTracks(recent, Self.recentKey)
        replace(in: &searchResults)
        playbackQueue.replace(updated); syncQueue()
        if currentTrack?.id == updated.id {
            currentTrack = updated
            publishNowPlaying()
        }
        saveQueueSnapshot(force: true)
    }

    private func editedLocalTrack(_ track: Track) -> Track? {
        localTracks.first { $0.id == track.id }
    }

    public func editLocalMetadata(_ track: Track, title: String,
                                  artist: String, album: String) async {
        do {
            localTracks = try await localSource.updateMetadata(
                track, title: title, artist: artist, album: album)
            if let updated = editedLocalTrack(track) { syncEditedLocalTrack(updated) }
            importNotice = "已保存歌曲信息"
        } catch {
            importNotice = "保存失败：\(error.localizedDescription)"
        }
    }

    public func setLocalCover(_ track: Track, imageData: Data) async {
        do {
            localTracks = try await localSource.setCustomCover(track, imageData: imageData)
            await invalidateLocalCoverCache(track)
            if let updated = editedLocalTrack(track) { syncEditedLocalTrack(updated) }
            if currentTrack?.id == track.id {
                coverData = imageData
                publishNowPlaying()
            }
            importNotice = "封面已更新"
        } catch {
            importNotice = "封面保存失败：\(error.localizedDescription)"
        }
    }

    public func removeLocalCover(_ track: Track) async {
        do {
            localTracks = try await localSource.removeCustomCover(track)
            await invalidateLocalCoverCache(track)
            if currentTrack?.id == track.id {
                coverData = await coverData(for: track, size: 600)
                publishNowPlaying()
            }
            importNotice = "已恢复原封面"
        } catch {
            importNotice = "恢复封面失败：\(error.localizedDescription)"
        }
    }

    func invalidateLocalCoverCache(_ track: Track) async {
        let keys = [300, 600].map {
            coverCacheKey(sourceID: track.sourceID, artID: track.coverArtID,
                          fallbackID: track.sourceTrackID, kind: "track",
                          size: $0, identity: trackCoverIdentity(track))
        }
        await coverCache.delete(forKeys: keys)
        // 批量匹配期攒着，结束一次刷新列表，不逐首重渲染。
        if matchedBatchDepth > 0 { pendingCoverRevision = true }
        else { localCoverRevision += 1 }
    }

    /// 云盘歌匹配后回写：索引/收藏/最近/队列/当前曲一起换，索引落盘。
    /// 自动匹配批量期：逐首改 cloudTracks 会让所有页面逐首重渲染
    /// （900 首匹配期间整个 app 卡）。批量期只攒，结束一次套用。
    private var matchedBatchDepth = 0
    private var pendingCoverRevision = false
    private var pendingMatchedCloud: [String: Track] = [:]
    func beginMatchedBatch() { matchedBatchDepth += 1 }
    func endMatchedBatch() {
        matchedBatchDepth = max(0, matchedBatchDepth - 1)
        guard matchedBatchDepth == 0 else { return }
        if pendingCoverRevision {
            pendingCoverRevision = false
            localCoverRevision += 1
        }
        guard !pendingMatchedCloud.isEmpty else { return }
        let updates = pendingMatchedCloud
        pendingMatchedCloud = [:]
        applyMatchedCloudTracks(updates)
    }

    func applyMatchedCloudTrack(_ updated: Track) {
        if matchedBatchDepth > 0 {
            pendingMatchedCloud[updated.id] = updated
            if currentTrack?.id == updated.id {
                currentTrack = updated
                publishNowPlaying()
            }
            return
        }
        applyMatchedCloudTracks([updated.id: updated])
    }

    private func applyMatchedCloudTracks(_ updates: [String: Track]) {
        func replace(in list: inout [Track]) {
            for index in list.indices {
                if let updated = updates[list[index].id] {
                    list[index] = updated
                }
            }
        }
        replace(in: &cloudTracks)
        replace(in: &favorites); Self.saveTracks(favorites, Self.favoritesKey)
        replace(in: &recent); Self.saveTracks(recent, Self.recentKey)
        replace(in: &searchResults)
        for updated in updates.values { playbackQueue.replace(updated) }
        syncQueue()
        if let current = currentTrack, let updated = updates[current.id] {
            currentTrack = updated
            publishNowPlaying()
        }
        var savedSourceIDs = Set<String>()
        for updated in updates.values
        where savedSourceIDs.insert(updated.sourceID).inserted {
            if let account = cloudAccounts.first(where: { $0.sourceID == updated.sourceID }) {
                Self.saveTracks(cloudTracks.filter { $0.sourceID == updated.sourceID },
                                Self.cloudIndexPrefix + account.id)
            }
        }
        saveQueueSnapshot(force: true)
    }

    /// 匹配完正播的这首：封面/歌词立刻上屏，不等切歌。
    func applyMatchedToCurrent(trackID: String, coverData newCover: Data?,
                               lyrics newLyrics: Lyrics?) {
        guard currentTrack?.id == trackID else { return }
        if let newCover { coverData = newCover }
        if let newLyrics { lyrics = newLyrics }
        localCoverRevision += 1
        publishNowPlaying()
    }

    public func importLocalLyrics(_ track: Track, text: String) async {
        do {
            let parsed = try await localSource.importLyrics(track, text: text)
            if currentTrack?.id == track.id { lyrics = parsed }
            importNotice = parsed.isSynced ? "歌词已导入" : "歌词已导入（无时间戳，静态显示）"
        } catch {
            importNotice = "歌词导入失败：\(error.localizedDescription)"
        }
    }

    public func importLocalLyricsFile(_ track: Track, fileURL: URL) async {
        do {
            let parsed = try await localSource.importLyricsFile(track, fileURL: fileURL)
            if currentTrack?.id == track.id { lyrics = parsed }
            importNotice = parsed.isSynced ? "歌词已导入" : "歌词已导入（无时间戳，静态显示）"
        } catch {
            importNotice = "歌词导入失败：\(error.localizedDescription)"
        }
    }

    public func localLyricsText(_ track: Track) async -> String {
        await localSource.lyricsText(for: track)
    }

    public func deleteLocalLyrics(_ track: Track) async {
        await localSource.deleteLyrics(track)
        if currentTrack?.id == track.id { lyrics = nil }
        importNotice = "歌词已删除"
    }

    // MARK: - 播放

    public func play(_ track: Track, in list: [Track]) async {
        if offlineMode, track.sourceID != localSource.id, !isDownloaded(track) {
            playbackErrorMessage = "离线模式下只能播放本地和已下载的歌曲"
            return
        }
        // 单曲不在传入列表里（如从搜索结果点播但列表是另一批歌）时，
        // 把这首放在最前面，而不是退回去播列表第一首。
        let tracks = list.isEmpty
            ? [track]
            : (list.contains(where: { $0.id == track.id }) ? list : [track] + list)
        shufflePlayed.removeAll()
        consecutiveFailureCount = 0
        setQueue(tracks, currentID: track.id)
        await playCurrent(queue[queueIndex])
    }

    public func playQueueIndex(_ index: Int) async {
        guard queue.indices.contains(index) else { return }
        consecutiveFailureCount = 0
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

    /// 远程命令/外部调用用：幂等的「设为播放/暂停」，不能盲点 toggle。
    public func setPlaying(_ desired: Bool) async {
        if isPreparing {
            // 准备阶段还没真正出声，记住用户想要的最终状态即可。
            pauseWhenReady = !desired
            return
        }
        // 有恢复进度但尚未开播时 isPlaying 为 false，desired=true 仍需 toggle。
        if desired == isPlaying { return }
        await toggle()
    }

    public func toggle() async {
        guard let coordinator, let currentTrack else { return }
        if isPreparing { pauseWhenReady.toggle(); return }
        if let restoredPosition, !isPlaying {
            self.restoredPosition = nil
            let start = (duration > 0 && restoredPosition >= duration - 0.5) ? 0 : restoredPosition
            await playCurrent(currentTrack, startAt: start)
            return
        }
        if !isPlaying, duration > 0, position >= duration - 0.5 {
            await playCurrent(currentTrack); return
        }
        if currentTrack.sourceID.hasPrefix("appleMusic:") {
            if isPlaying {
                AppleMusicSource.pausePlayback()
                isPlaying = false
            } else {
                do {
                    try await AppleMusicSource.resumePlayback()
                    isPlaying = true
                } catch {
                    await playCurrent(currentTrack, startAt: position)
                    return
                }
            }
            saveQueueSnapshot(force: true)
            publishNowPlaying()
            return
        }
        // 以协调器实际结果回写，不假暂停/假播放；恢复不了（item 已失效）
        // 就重新播当前歌。
        if isPlaying {
            if await coordinator.pause() { isPlaying = false }
        } else if await coordinator.resume() {
            isPlaying = true
        } else {
            await playCurrent(currentTrack)
            return
        }
        saveQueueSnapshot(force: true)
        publishNowPlaying()
    }

    public func next(startAt: Double = 0, manual: Bool = true) async {
        if manual { consecutiveFailureCount = 0 }
        guard !queue.isEmpty else { return }
        let planned = upcomingTrack?.id
        if let current = currentTrack { playHistory.append(current.id) }
        if shuffle && queue.count > 1 {
            // 一轮内不重复（不含当前歌）。这一轮都播过了：
            // 列表循环才清空已播记录重洗，否则和顺序播放一样停在这里。
            var remaining = queue.map(\.id).filter {
                $0 != currentTrack?.id && !shufflePlayed.contains($0)
            }
            if remaining.isEmpty {
                guard repeatMode == .all else {
                    playHistory.removeLast()
                    return
                }
                shufflePlayed.removeAll()
                remaining = queue.map(\.id).filter { $0 != currentTrack?.id }
            }
            guard let nextID = planned.flatMap({ remaining.contains($0) ? $0 : nil })
                    ?? remaining.randomElement() else {
                playHistory.removeLast()
                return
            }
            shufflePlayed.insert(nextID)
            plannedNextID = nil
            setQueue(queue, currentID: nextID)
        } else if playbackQueue.advance(repeatAll: repeatMode == .all) != nil {
            syncQueue()
        } else {
            playHistory.removeLast()
            return
        }
        await playCurrent(queue[queueIndex], startAt: startAt)
    }

    public func previous() async {
        consecutiveFailureCount = 0
        if position > 3 { await seek(to: 0); return }
        await skipToPrevious()
    }

    /// 手势专用：不管播到哪里都回到上一首。
    public func skipToPrevious() async {
        consecutiveFailureCount = 0
        // 上一首按实际播放历史回退（随机时也对），没有历史退回队列顺序。
        while let lastID = playHistory.popLast() {
            if lastID == currentTrack?.id { continue }
            guard let previous = queue.first(where: { $0.id == lastID }) else { continue }
            setQueue(queue, currentID: previous.id)
            await playCurrent(previous)
            return
        }
        guard let previous = playbackQueue.previous() else { await seek(to: 0); return }
        setQueue(queue, currentID: previous.id)
        await playCurrent(previous)
    }

    public func seek(to seconds: Double, cascade: Bool = false) async {
        let target = EchoPlayerStatus.clampedSeekTarget(seconds, duration: duration)
        // 歌词先按跳转方式锚定（点行 cascade 波浪滚动），
        // 位置赋值不再重复同步，避免把级联动画压成硬跳。
        suppressLyricsSync = true
        position = target
        suppressLyricsSync = false
        syncLyricsStage(seek: true, cascade: cascade)
        if restoredPosition != nil { restoredPosition = target }
        if currentTrack?.sourceID.hasPrefix("appleMusic:") == true {
            AppleMusicSource.seekPlayback(to: target)
        } else {
            await coordinator?.seek(to: target)
        }
        saveQueueSnapshot(force: true)
        publishNowPlaying()
    }

    /// 长按快进/快退过程中的轻量落点：只挪进度时钟（歌词高亮不跟，
    /// 避免每一步都触发级联滚动再被真实播放位置拉回），不落盘、不刷锁屏。
    /// 播放时钟下一拍可能把位置写回真实播放位置，画面由调用方的目标值钉住，
    /// 松手时用 finishScrubSeek(_:) 一次真正跳转落定。
    public func scrubSeek(to seconds: Double) {
        let target = EchoPlayerStatus.clampedSeekTarget(seconds, duration: duration)
        suppressLyricsSync = true
        position = target
        suppressLyricsSync = false
        if restoredPosition != nil { restoredPosition = target }
    }

    /// 长按快进/快退松手：一次真正 seek（引擎/Apple Music）、落盘并刷新锁屏。
    public func finishScrubSeek(_ seconds: Double) async {
        await seek(to: seconds)
    }

    public func stop() async {
        if let track = currentTrack, track.sourceID == localSource.id {
            recordResume(id: track.id, position: position, duration: duration, force: true)
        }
        engine?.cancelTransitionAndStop()
        pendingAutoMixFade = 0
        endStatsSession()
        playGeneration += 1
        appleMusicPollTask?.cancel()
        appleMusicPollTask = nil
        AppleMusicSource.stopPlayback()
        await coordinator?.stop()
        isPlaying = false; isPreparing = false; isBuffering = false
        currentTrack = nil; position = 0; duration = 0
        restoredPosition = nil
        lyrics = nil; coverURL = nil; coverData = nil; isLoadingLyrics = false
        shufflePlayed.removeAll()
        setQueue([], currentID: nil)
        saveQueueSnapshot(force: true)
        publishNowPlaying()
    }

    private func handleFinished(trackID: String, token: String) async {
        // 身份校验：旧歌迟到的结束回调不许推进新歌的队列。
        guard currentTrack?.id == trackID,
              token == String(playGeneration) else { return }
        if let track = currentTrack,
           let source = serverSource(forSourceID: track.sourceID) {
            Task { await source.scrobble(track, submission: true) }
        }
        await coordinator?.markFinished(trackID: trackID, token: token)
        guard currentTrack?.id == trackID,
              token == String(playGeneration) else { return }
        endStatsSession()
        // 自然播完即清掉断点，下次重播从头上开始。
        clearResume(id: trackID)
        if sleepAfterTrack { sleepAfterTrack = false; isPlaying = false; publishNowPlaying(); return }
        if repeatMode == .one, let track = currentTrack {
            await playCurrent(track); return
        }
        if hasNext { await next(); return }
        isPlaying = false; isBuffering = false; position = duration
        saveQueueSnapshot(force: true)
        publishNowPlaying()
    }

    private func handleEngineError(trackID: String, token: String, message: String) async {
        guard currentTrack?.id == trackID,
              token == String(playGeneration), !isPreparing else { return }
        // 中途断多半是直链过期：同首只自动重取地址、从断点续一次。
        if let track = currentTrack, track.sourceID != localSource.id,
           autoRetriedTrackID != trackID {
            autoRetriedTrackID = trackID
            await playCurrent(track, startAt: position)
            return
        }
        await coordinator?.markFailed(trackID: trackID, token: token)
        isPlaying = false; isBuffering = false
        await handlePlaybackFailure(
            reason: "播放中断，已自动重取地址续播还是失败，检查网络或云盘登录")
        _ = message
    }

    /// 播放失败统一收尾：说明原因并自动跳下一首，不卡死在坏歌上。
    /// 连续失败最多自动跳 3 首；没下一首或连跳到上限就停下报错，
    /// 防整队都坏时无限循环。跳歌提示走顶部小条（importNotice），
    /// 不写 playbackErrorMessage——下一首开播会把它清掉，用户就看不到原因。
    private func handlePlaybackFailure(reason: String) async {
        consecutiveFailureCount += 1
        let title = currentTrack?.title ?? "这首歌"
        if hasNext, consecutiveFailureCount <= 3 {
            importNotice = "《\(title)》播放失败：\(reason)，已自动跳到下一首"
            await next(manual: false)
        } else {
            isPlaying = false; isBuffering = false
            playbackErrorMessage = consecutiveFailureCount > 3
                ? "连续 \(consecutiveFailureCount) 首播放失败，已停下：\(reason)"
                : "《\(title)》播放失败：\(reason)"
            publishNowPlaying()
        }
    }

    private func playCurrent(_ track: Track, startAt: Double = 0) async {
        guard let coordinator else { playbackErrorMessage = "播放器没初始化好"; return }
        // 离开本地歌前先记下听到哪儿（切歌/换源都记）；同一首重播不记。
        if let outgoing = currentTrack, outgoing.id != track.id,
           outgoing.sourceID == localSource.id {
            recordResume(id: outgoing.id, position: position, duration: duration, force: true)
        }
        // 显式 startAt 优先；否则本地歌若上次听到一半，从断点接着放。
        let effectiveStartAt = resolvedStartPosition(track: track, startAt: startAt)
        let previousWasAppleMusic =
            currentTrack?.sourceID.hasPrefix("appleMusic:") == true
        let autoMixFade = pendingAutoMixFade
        pendingAutoMixFade = 0
        autoMixPlanPair = nil
        autoMixPlan = nil
        endStatsSession()
        playGeneration += 1
        let generation = playGeneration
        currentTrack = track
        restoredPosition = nil
        isPreparing = true; isPlaying = false; isBuffering = false
        position = effectiveStartAt
        duration = Double(track.durationSeconds ?? 0)
        lyrics = nil; coverURL = nil; coverData = nil
        playbackErrorMessage = nil
        publishNowPlaying()
        Task { await loadArtworkAndLyrics(track, generation: generation) }
        // 预热：当前歌立刻匹配（不等批量队列），下一首提前排队，
        // 切歌时歌词/译文/封面已缓存。
        Task { [weak self] in _ = await self?.autoMatch(track) }
        if let next = queue.indices.contains(queueIndex + 1)
            ? queue[queueIndex + 1] : nil {
            scheduleAutoMatch([next])
        }
        if track.sourceID.hasPrefix("appleMusic:") {
            await playAppleMusic(track, startAt: effectiveStartAt, generation: generation,
                                 fadeOutPrevious: previousWasAppleMusic
                                     ? 0 : autoMixFade)
            return
        }
        appleMusicPollTask?.cancel()
        appleMusicPollTask = nil
        if previousWasAppleMusic, autoMixFade > 0 {
            // Apple Music → 本地/服务器：系统播放器音量不受控，
            // 这边淡入重叠，淡完再停系统播放器（单边淡化）。
            engine?.fadeInNext(seconds: autoMixFade)
            let delay = autoMixFade + 0.3
            Task { [weak self] in
                try? await Task.sleep(
                    nanoseconds: UInt64(delay * 1_000_000_000))
                // 期间又切了歌就不停（可能已经是新歌的系统播放）。
                guard self?.playGeneration == generation else { return }
                AppleMusicSource.stopPlayback()
            }
        } else {
            AppleMusicSource.stopPlayback()
        }
        do {
            try await coordinator.play(
                track, token: String(generation), startAt: effectiveStartAt)
            guard generation == playGeneration else { return }
            isPlaying = true
            consecutiveFailureCount = 0
            if pauseWhenReady {
                pauseWhenReady = false
                if await coordinator.pause() { isPlaying = false }
            }
            if autoRetriedTrackID != track.id { autoRetriedTrackID = nil }
            statsSessionID = statsStore.beginSession(track: track)
            statsLastPosition = position
            statsRevision += 1
            recent.removeAll { $0.id == track.id }
            recent.insert(track, at: 0)
            recent = Array(recent.prefix(50))
            Self.saveTracks(recent, Self.recentKey)
            saveQueueSnapshot(force: true)
            if let source = serverSource(forSourceID: track.sourceID) {
                Task { await source.scrobble(track, submission: false) }
            }
            // 云盘歌索引里没时长，批量匹配排不上；播放时拿到真实
            // 时长再匹配一次（歌手歌名反了也能反查纠正）。
            if track.sourceID == localSource.id
                || Self.isCloudSourceID(track.sourceID),
               matchedMetadata(for: track) == nil {
                let realDuration = engine?.duration ?? duration
                if realDuration > 0 {
                    Task { [weak self] in
                        guard let self,
                              await self.autoMatch(
                                track, durationOverride: realDuration),
                              generation == self.playGeneration,
                              self.currentTrack?.id == track.id,
                              let current = self.currentTrack else { return }
                        await self.loadArtworkAndLyrics(
                            current, generation: generation,
                            allowAutoMatch: false)
                    }
                }
            }
        } catch is CancellationError {
            // 切歌取消旧请求，不报错。
        } catch {
            guard generation == playGeneration else { return }
            engine?.cancelTransitionAndStop()
            isPlaying = false
            pauseWhenReady = false
            if startAt > 0 { restoredPosition = startAt }
            // 错误带来源账号名，定位是哪台服务器/哪个云盘出的问题。
            let prefix = sourceName(forSourceID: track.sourceID)
                .map { "来源「\($0)」：" } ?? ""
            if !Self.isCancellation(error) {
                if generation == playGeneration { isPreparing = false }
                await handlePlaybackFailure(
                    reason: prefix + Self.humanError(error))
                return
            }
        }
        if generation == playGeneration { isPreparing = false }
        publishNowPlaying()
    }

    /// Apple Music 歌曲走系统播放器：无直链，EQ/淡入淡出/倍速不生效。
    private func playAppleMusic(_ track: Track, startAt: Double,
                                generation: Int,
                                fadeOutPrevious: Double = 0) async {
        appleMusicPollTask?.cancel()
        if fadeOutPrevious <= 0 { await coordinator?.stop() }
        guard let source = serverSource(forSourceID: track.sourceID)
                as? AppleMusicSource else {
            isPreparing = false
            await handlePlaybackFailure(
                reason: "系统曲库未授权，先到设置里授权")
            return
        }
        do {
            try await source.playSong(
                sourceTrackID: track.sourceTrackID, startAt: startAt)
            guard generation == playGeneration else { return }
            if fadeOutPrevious > 0 {
                // 本地/服务器 → Apple Music：系统播放器全音量进来，
                // 旧歌等功率淡出重叠（单边淡化）。
                engine?.fadeOutCurrent(seconds: fadeOutPrevious)
                let delay = fadeOutPrevious + 0.3
                Task { [weak self] in
                    try? await Task.sleep(
                        nanoseconds: UInt64(delay * 1_000_000_000))
                    guard self?.playGeneration == generation else { return }
                    await self?.coordinator?.stop()
                }
            }
            isPlaying = true
            consecutiveFailureCount = 0
            if pauseWhenReady {
                pauseWhenReady = false
                AppleMusicSource.pausePlayback()
                isPlaying = false
            }
            statsSessionID = statsStore.beginSession(track: track)
            statsLastPosition = position
            statsRevision += 1
            recent.removeAll { $0.id == track.id }
            recent.insert(track, at: 0)
            recent = Array(recent.prefix(50))
            Self.saveTracks(recent, Self.recentKey)
            saveQueueSnapshot(force: true)
            // 轮询系统播放器进度，播完推进队列（与普通歌同规则）。
            appleMusicPollTask = Task { [weak self] in
                var sawPlaying = false
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    guard let self, generation == self.playGeneration,
                          self.currentTrack?.id == track.id else { return }
                    let snapshot = AppleMusicSource.playbackSnapshot()
                    if snapshot.isPlaying { sawPlaying = true }
                    if self.isPlaying {
                        self.position = snapshot.time
                        self.saveQueueSnapshot()
                        self.features21TimeTick(time: snapshot.time,
                                                total: self.duration)
                    }
                    let total = self.duration
                    if sawPlaying, !snapshot.isPlaying, total > 0,
                       snapshot.time >= total - 1.0 {
                        await self.handleFinished(
                            trackID: track.id, token: String(generation))
                        return
                    }
                }
            }
        } catch is CancellationError {
            // 切歌取消，不报错。
        } catch {
            guard generation == playGeneration else { return }
            isPlaying = false
            pauseWhenReady = false
            if !Self.isCancellation(error) {
                if generation == playGeneration { isPreparing = false }
                await handlePlaybackFailure(
                    reason: "系统曲库播放失败：\(error.localizedDescription)。"
                        + "确认有订阅且已授权；自签包可能缺 MusicKit entitlement")
                return
            }
        }
        if generation == playGeneration { isPreparing = false }
        publishNowPlaying()
    }

    /// 歌词加载失败/暂无时手动重试（播放页失败态重试钮）。
    public func reloadLyrics() {
        guard let track = currentTrack else { return }
        Task { await loadArtworkAndLyrics(track, generation: playGeneration) }
    }

    /// 播放失败态重试：重新播当前歌（直链现取），不是只重拉歌词。
    public func retryCurrent() {
        guard let track = currentTrack else { return }
        autoRetriedTrackID = nil
        consecutiveFailureCount = 0
        Task { await playCurrent(track) }
    }

    private func loadArtworkAndLyrics(_ track: Track, generation: Int,
                                      allowAutoMatch: Bool = true) async {
        isLoadingLyrics = true
        defer { if generation == playGeneration { isLoadingLyrics = false } }
        if track.sourceID == localSource.id {
            async let dataTask = coverData(for: track, size: 600)
            async let lyricsTask = localSource.lyrics(for: track)
            let (data, localLyrics) = await (dataTask, lyricsTask)
            guard generation == playGeneration, currentTrack?.id == track.id else { return }
            coverData = data; lyrics = localLyrics
        } else if Self.isCloudSourceID(track.sourceID), let source = cloudSource(for: track) {
            async let dataTask = coverData(for: track, size: 600)
            async let lyricsTask = source.lyrics(for: track)
            let (data, remoteLyrics) = await (dataTask, lyricsTask)
            guard generation == playGeneration, currentTrack?.id == track.id else { return }
            coverData = data; lyrics = remoteLyrics
        } else if let source = serverSource(forSourceID: track.sourceID) {
            async let lyricsTask = source.lyrics(for: track)
            let url = await coverURL(for: track, size: 600)
            let downloaded = await coverData(for: track, size: 600)
            guard generation == playGeneration, currentTrack?.id == track.id else { return }
            coverURL = url; coverData = downloaded
            publishNowPlaying()
            let remoteLyrics = await lyricsTask
            guard generation == playGeneration, currentTrack?.id == track.id else { return }
            lyrics = remoteLyrics
        } else {
            // 来源还没恢复出来也不能整页占位：直接走统一封面链路
            // （缓存/匹配/iTunes 兜底），歌词用已存匹配。
            let data = await coverData(for: track, size: 600)
            guard generation == playGeneration, currentTrack?.id == track.id else { return }
            coverData = data
            lyrics = MatchedMetadataStore.shared.lyrics(for: track.id)
        }
        publishNowPlaying()
        // 封面仍空：后台退避重试并绕负缓存，成功立刻上屏。
        // 以前只取一次，启动瞬间/网络抖动失败就整首占位。
        if coverData == nil {
            Task { [weak self] in
                for delay in [2.0, 6.0, 15.0] {
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    guard let self, generation == self.playGeneration,
                          self.currentTrack?.id == track.id,
                          self.coverData == nil else { return }
                    if let data = await self.coverData(
                        for: track, size: 600, forceRetry: true),
                       generation == self.playGeneration,
                       self.currentTrack?.id == track.id {
                        self.coverData = data
                        self.publishNowPlaying()
                        return
                    }
                }
            }
        }
        // 本地/云盘/Apple Music 歌缺歌词或封面：先用已存匹配，
        // 没有就后台严格匹配，匹配上立刻刷新这一页（不挡播放）。
        // Apple Music 本身不给歌词（MusicKit 无歌词接口），
        // 以前被排除在自动匹配外所以永远没歌词。
        let needsNativeTranslation = lyrics != nil
            && lyrics?.translatedRawText == nil
            && LyricsTranslator.needsTranslation(
                lines: lyrics?.lines.map(\.text) ?? [])
        if allowAutoMatch,
           track.sourceID == localSource.id
               || Self.isCloudSourceID(track.sourceID)
               || Self.isAppleMusicSourceID(track.sourceID),
           lyrics == nil || coverData == nil || needsNativeTranslation {
            if let matchedLyrics = MatchedMetadataStore.shared.lyrics(for: track.id),
               lyrics == nil {
                lyrics = matchedLyrics
            }
            if lyrics == nil || coverData == nil || needsNativeTranslation {
                Task { [weak self] in
                    guard let self, await self.autoMatch(track),
                          generation == self.playGeneration,
                          self.currentTrack?.id == track.id,
                          let current = self.currentTrack else { return }
                    await self.loadArtworkAndLyrics(
                        current, generation: generation, allowAutoMatch: false)
                }
            }
        }
    }

    // MARK: - 本地歌曲断点续播

    private func loadResumeStoreIfNeeded() {
        guard !resumeStoreLoaded else { return }
        resumeStoreLoaded = true
        guard let data = UserDefaults.standard.data(forKey: Self.resumeKey) else { return }
        if let decoded = try? EchoResumeStore(data: data) {
            resumeStore = decoded
        } else {
            Self.backupCorruptData(data, forKey: Self.resumeKey)
            UserDefaults.standard.removeObject(forKey: Self.resumeKey)
        }
    }

    private func persistResumeStore() {
        if let data = try? resumeStore.encoded() {
            UserDefaults.standard.set(data, forKey: Self.resumeKey)
        }
    }

    /// 记录断点（位置太靠前/已到结尾会清掉旧断点）。
    /// 非强制时同一首最多每 2 秒写一次盘；写盘失败或值没变则跳过。
    private func recordResume(id: String, position: Double, duration: Double,
                              force: Bool = false) {
        loadResumeStoreIfNeeded()
        let now = Date()
        if !force, id == lastResumeTrackID,
           now.timeIntervalSince(lastResumeRecordAt) < Self.resumeRecordInterval {
            return
        }
        if resumeStore.record(id: id, position: position, duration: duration, now: now) {
            lastResumeTrackID = id
            lastResumeRecordAt = now
            persistResumeStore()
        }
    }

    /// 听完/手动清掉某首歌的断点。
    private func clearResume(id: String) {
        loadResumeStoreIfNeeded()
        if resumeStore.clear(id: id) {
            persistResumeStore()
        }
        if lastResumeTrackID == id {
            lastResumeTrackID = ""
            lastResumeRecordAt = .distantPast
        }
    }

    /// 歌从头播时实际从哪一秒开始：显式 startAt 优先，其次本地断点。
    /// 服务器/云盘直链会过期，不在这里续，靠队列快照兜底。
    private func resolvedStartPosition(track: Track, startAt: Double) -> Double {
        guard startAt <= 0, track.sourceID == localSource.id else { return max(0, startAt) }
        loadResumeStoreIfNeeded()
        let known = track.durationSeconds.map { Double($0) }
        guard let point = resumeStore.resumePoint(for: track.id, duration: known),
              point.isFinite, point > 0 else { return max(0, startAt) }
        return point
    }

    /// 时钟回调里顺手记本地歌的断点（只记正在正常播放的本地歌）。
    private func recordPlaybackResume(time: Double, total: Double) {
        guard !isPreparing, let track = currentTrack,
              track.sourceID == localSource.id else { return }
        let known = total > 0 ? total : duration
        recordResume(id: track.id, position: time, duration: known)
    }

    // MARK: - 队列恢复（关掉 App 再打开接着听）

    private struct QueueSnapshot: Codable {
        let queue: [Track]
        let index: Int
        let position: Double
        /// 随机播放这一轮已播的歌 id（旧快照没有，解出来为空）。
        let shufflePlayed: [String]?
        /// 循环模式（off/all/one，旧快照没有则不动当前值）。
        let repeatMode: String?

        private enum CodingKeys: String, CodingKey {
            case queue, index, position, shufflePlayed, repeatMode
        }
        init(queue: [Track], index: Int, position: Double,
             shufflePlayed: [String]? = nil, repeatMode: String? = nil) {
            self.queue = queue; self.index = index; self.position = position
            self.shufflePlayed = shufflePlayed; self.repeatMode = repeatMode
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            queue = try c.decodeIfPresent([Track].self, forKey: .queue) ?? []
            index = try c.decodeIfPresent(Int.self, forKey: .index) ?? 0
            position = try c.decodeIfPresent(Double.self, forKey: .position) ?? 0
            shufflePlayed = try c.decodeIfPresent([String].self, forKey: .shufflePlayed)
            repeatMode = try c.decodeIfPresent(String.self, forKey: .repeatMode)
        }
    }

    private func saveQueueSnapshot(force: Bool = false) {
        // 队列空也要写空快照，清掉旧的恢复点，不复活已停的队列。
        if queue.isEmpty || currentTrack == nil {
            if force {
                let empty = QueueSnapshot(queue: [], index: 0, position: 0)
                writeSnapshot(empty, wait: true)
            }
            return
        }
        let now = Date()
        guard force || now.timeIntervalSince(lastSnapshotSave) > 5 else { return }
        lastSnapshotSave = now
        let snapshot = QueueSnapshot(
            queue: queue, index: queueIndex, position: position,
            shufflePlayed: shufflePlayed.isEmpty ? [] : shufflePlayed.sorted(),
            repeatMode: repeatMode.rawValue)
        writeSnapshot(snapshot, wait: force)
    }

    /// wait 为 true 时写完才返回（切后台、改队列），否则在后台编码。
    private func writeSnapshot(_ snapshot: QueueSnapshot, wait: Bool) {
        let key = Self.queueKey
        let work: @Sendable () -> Void = {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            UserDefaults.standard.set(data, forKey: key)
        }
        if wait {
            snapshotWriter.sync(execute: work)
        } else {
            snapshotWriter.async(execute: work)
        }
    }

    /// 退到后台/被系统挂起前落盘：队列快照+本地断点都强制写，
    /// 关 App 重开接着上次歌曲位置（启动 restoreQueueSnapshot 恢复）。
    public func persistPlaybackState() {
        if let track = currentTrack, track.sourceID == localSource.id {
            recordResume(id: track.id, position: position,
                         duration: duration, force: true)
        }
        saveQueueSnapshot(force: true)
    }

    private func restoreQueueSnapshot() {
        guard currentTrack == nil,
              let data = UserDefaults.standard.data(forKey: Self.queueKey) else { return }
        guard let snapshot = try? JSONDecoder().decode(QueueSnapshot.self, from: data) else {
            Self.backupCorruptData(data, forKey: Self.queueKey)
            UserDefaults.standard.removeObject(forKey: Self.queueKey)
            return
        }
        // 坏索引（越界/负值/空队列）与解码失败同样处理：先备份原数据再清掉，
        // 否则每次启动都会静默失败、反复读同一份坏快照，用户也永远等不到恢复。
        guard EchoQueueSnapshotCheck.isValid(count: snapshot.queue.count, index: snapshot.index) else {
            Self.backupCorruptData(data, forKey: Self.queueKey)
            UserDefaults.standard.removeObject(forKey: Self.queueKey)
            return
        }
        // 恢复循环模式与随机已播记录（旧快照没有就保持当前值）。
        if let raw = snapshot.repeatMode, let mode = RepeatMode(rawValue: raw) {
            repeatMode = mode
        }
        let savedPlayed = Set(snapshot.shufflePlayed ?? [])
        shufflePlayed = savedPlayed.filter { id in
            snapshot.queue.contains { $0.id == id }
        }
        setQueue(snapshot.queue, currentID: snapshot.queue[snapshot.index].id)
        let track = snapshot.queue[snapshot.index]
        currentTrack = track
        duration = Double(track.durationSeconds ?? 0)
        position = EchoQueueSnapshotCheck.restoredPosition(snapshot.position, duration: duration)
        restoredPosition = position
        isPlaying = false
        Task { await loadArtworkAndLyrics(track, generation: playGeneration) }
        publishNowPlaying()
    }

    /// 协调器单例：账号增删只更新源表，正在播的歌不受影响，
    /// 不换协调器造成假暂停/状态丢失。
    private func rebuildCoordinator() async {
        if engine == nil {
            engine = try? AVPlayerEngine()
            engine?.setRate(Float(playbackRate))
            engine?.eqSettings = eqSettings
            engine?.crossfadeSeconds = crossfadeSeconds
            engine?.onTimeUpdate = { [weak self] token, time, total in
                guard let self, token == String(self.playGeneration) else { return }
                if !self.isPreparing { self.position = time }
                if total > 0 { self.duration = total }
                self.saveQueueSnapshot()
                self.recordPlaybackResume(time: time, total: total)
                self.features21TimeTick(time: time, total: total)
            }
            engine?.onBufferingChange = { [weak self] token, buffering in
                guard let self, token == String(self.playGeneration) else { return }
                self.isBuffering = buffering && self.isPlaying
            }
            engine?.onFinish = { [weak self] token in
                guard let self, let trackID = self.currentTrack?.id else { return }
                Task { @MainActor in
                    await self.handleFinished(trackID: trackID, token: token)
                }
            }
            engine?.onError = { [weak self] token, message in
                guard let self, let trackID = self.currentTrack?.id else { return }
                Task { @MainActor in
                    await self.handleEngineError(
                        trackID: trackID, token: token, message: message)
                }
            }
        }
        guard let engine else { return }
        var sources: [any MusicSource] = [localSource]
        sources += serverAccounts.compactMap { serverSources[$0.id] }
            .map { $0 as any MusicSource }
        sources += cloudSources.values.map { $0 as any MusicSource }
        if let coordinator {
            await coordinator.updateSources(sources)
        } else {
            let coordinator = PlaybackCoordinator(
                sources: sources, engine: engine, audioCache: audioCache)
            self.coordinator = coordinator
            #if os(iOS)
            interruptionObserver = AudioSessionInterruptionObserver(player: coordinator)
            setupRemoteCommands()
            #endif
        }
    }

    // MARK: - 工具

    public static func validatedServerURL(_ text: String) -> URL? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard let url = URL(string: trimmed), SubsonicMusicSource.isAllowed(url) else { return nil }
        return url
    }

    /// 取消类错误不报错：切歌、切页、重复点都会取消旧任务。
    nonisolated static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError
            || (error as? URLError)?.code == .cancelled
    }

    func reportError(_ error: Error, prefix: String = "") {
        guard !Self.isCancellation(error) else { return }
        errorMessage = prefix + Self.humanError(error)
    }

    nonisolated static func humanError(_ error: Error) -> String {
        if isCancellation(error) { return "" }
        if let subscription = error as? AppleMusicSubscriptionRequired {
            return subscription.errorDescription ?? ""
        }
        switch error {
        case MusicSourceError.unauthorized: return "账号或密码不对，或登录态已失效，重新填 token / Cookie"
        case MusicSourceError.forbidden: return "没有权限访问（403），检查账号权限或目录共享设置"
        case MusicSourceError.notFound: return "找不到这个资源（404），地址或目录可能不对"
        case let MusicSourceError.httpStatus(code):
            return code >= 500
                ? "服务器出错（\(code)），稍后再试"
                : "请求失败（HTTP \(code)）"
        case MusicSourceError.invalidServerURL: return "服务器地址不对：公网 https，局域网 http"
        case MusicSourceError.serverUnavailable: return "连不上服务器，检查地址和网络"
        case MusicSourceError.malformedResponse: return "服务器返回看不懂，可能不是受支持的音乐服务"
        case MusicSourceError.unsupportedTrack: return "这首歌的来源不可用"
        case let MusicSourceError.staleStream(message):
            return "已自动刷新登录、重新取直链重试还是不行，检查这个云盘/服务器的登录状态。\(message)"
        case let MusicSourceError.unsupportedFormat(format):
            return "这首歌的格式（\(format.uppercased())）暂时解不了，已自动尝试转码还是失败。检查一下云盘里这个文件是否完整，或换一首试试"
        case let MusicSourceError.playbackFailed(message):
            return message
        case let MusicSourceError.providerError(code, message):
            if code == 40 { return "账号或密码不对" }
            return "服务器报错：\(message)"
        case AudioPlaybackEngineError.readinessTimedOut: return "歌曲加载超时，换一首或检查网络"
        case AudioPlaybackEngineError.itemFailed:
            return "这首歌放不了：已自动重新取地址重试还是失败。可能是云盘登录失效、文件被删，或格式系统解不了"
        case let urlError as URLError
            where [.serverCertificateUntrusted, .serverCertificateHasBadDate,
                   .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid]
                .contains(urlError.code):
            return "服务器 https 证书不受信任（多半是自签证书）。确认是自己的服务器后，添加云盘时打开「允许自签证书」再连"
        case let urlError as URLError:
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed,
                 .internationalRoamingOff:
                return "网络断开了，连上网后再试"
            case .timedOut:
                return "连接超时，服务器没响应，检查网络或稍后再试"
            case .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost:
                return "找不到服务器，检查地址和网络，确认服务已开启"
            case .secureConnectionFailed:
                return "加密连接失败（TLS 握手失败），检查服务器 https 配置或证书"
            default:
                return "连不上服务器，检查地址和网络"
            }
        default: return "出错了：\(error.localizedDescription)"
        }
    }

    /// 解码失败的原数据先备份到 <key>.corruptBackup（只备第一份），
    /// 不直接被空数据覆盖丢掉。
    static func backupCorruptData(_ data: Data, forKey key: String) {
        let backupKey = key + ".corruptBackup"
        if UserDefaults.standard.data(forKey: backupKey) == nil {
            UserDefaults.standard.set(data, forKey: backupKey)
        }
    }

    static func loadTracks(_ key: String) -> [Track] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        guard let tracks = try? JSONDecoder().decode([Track].self, from: data) else {
            backupCorruptData(data, forKey: key)
            return []
        }
        var seenIDs = Set<String>()
        return tracks.filter { seenIDs.insert($0.id).inserted }
    }
    /// 合并写：自动匹配逐首更新索引时，每首排一次全量编码+校验
    /// （900 首）会把后台队列堵满。只留每个 key 的最新一份，
    /// 停手 1 秒后写一次；校验只在每 key 首次写时做。
    private static var pendingSaveTracks: [String: [Track]] = [:]
    private static var saveTracksScheduled = false
    private static var validatedSaveKeys: Set<String> = []
    static func saveTracks(_ tracks: [Track], _ key: String) {
        saveTracksQueue.async {
            pendingSaveTracks[key] = tracks
            guard !saveTracksScheduled else { return }
            saveTracksScheduled = true
            saveTracksQueue.asyncAfter(deadline: .now() + 1) {
                saveTracksScheduled = false
                let pending = pendingSaveTracks
                pendingSaveTracks = [:]
                for (pendingKey, pendingTracks) in pending {
                    if !validatedSaveKeys.contains(pendingKey) {
                        validatedSaveKeys.insert(pendingKey)
                        if let existing = UserDefaults.standard.data(forKey: pendingKey),
                           (try? JSONDecoder().decode([Track].self, from: existing)) == nil {
                            backupCorruptData(existing, forKey: pendingKey)
                        }
                    }
                    if let data = try? JSONEncoder().encode(pendingTracks) {
                        UserDefaults.standard.set(data, forKey: pendingKey)
                    }
                }
            }
        }
    }
    static func cancelPendingSaveTracks(_ key: String) {
        saveTracksQueue.async { pendingSaveTracks[key] = nil }
    }
    private static let saveTracksQueue = DispatchQueue(
        label: "echonest.saveTracks", qos: .utility)

    // MARK: - 锁屏 / 远程控制

    private func publishNowPlaying() {
        #if os(iOS) && canImport(MediaPlayer)
        guard let track = currentTrack else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            applyRemoteAvailability()
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            // 副标题带队列位置「第 n / m 首 · 歌手」，单曲时只显示歌手。
            MPMediaItemPropertyArtist: EchoRemoteCommands.nowPlayingSubtitle(
                artist: track.artist, queueIndex: queueIndex, queueCount: queue.count),
            MPNowPlayingInfoPropertyPlaybackRate: EchoRemoteCommands.playbackRate(
                isPlaying: isPlaying, rate: playbackRate),
            MPNowPlayingInfoPropertyDefaultPlaybackRate: EchoRemoteCommands.defaultRate(playbackRate),
            MPNowPlayingInfoPropertyElapsedPlaybackTime: EchoRemoteCommands.elapsed(
                position: position, duration: duration)
        ]
        if let position = EchoRemoteCommands.queuePosition(
            index: queueIndex, count: queue.count) {
            info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = position.index
            info[MPNowPlayingInfoPropertyPlaybackQueueCount] = position.count
        }
        if let album = track.album { info[MPMediaItemPropertyAlbumTitle] = album }
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        #if canImport(UIKit)
        if let coverData, let image = UIImage(data: coverData) {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        #endif
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        applyRemoteAvailability()
        #endif
    }

    /// 按当前队列/播放状态开关锁屏与耳机的播放、切歌、拖动进度按钮。
    private func applyRemoteAvailability() {
        #if os(iOS) && canImport(MediaPlayer)
        let center = MPRemoteCommandCenter.shared()
        let availability = EchoRemoteCommands.availability(
            queueCount: queue.count, queueIndex: queueIndex,
            repeatAll: repeatMode == .all, isPlaying: isPlaying,
            position: position, duration: duration)
        center.playCommand.isEnabled = availability.canPlay
        center.pauseCommand.isEnabled = availability.canPause
        center.togglePlayPauseCommand.isEnabled = availability.canPlay || availability.canPause
        center.nextTrackCommand.isEnabled = availability.canNext
        center.previousTrackCommand.isEnabled = availability.canPrevious
        center.changePlaybackPositionCommand.isEnabled = availability.canSeek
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
            Task { @MainActor in await self?.setPlaying(true) }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in await self?.setPlaying(false) }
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
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let target = event.positionTime
            Task { @MainActor in
                guard let self else { return }
                let clamped = EchoRemoteCommands.seekTarget(target, duration: self.duration)
                await self.seek(to: clamped)
            }
            return .success
        }
        applyRemoteAvailability()
    }
    #endif
}

/// 把一次 catalog 搜索的歌曲结果喂给 UnifiedMusicLibrary，避免服务器重复请求。

// MARK: - UI 补齐接口（build15 第二批）
// PlaybackCore 协议没有的接口（getAlbumList2 recent/frequent、getStarred2
// 专辑/歌手、歌单增删改、专辑/歌手星标、歌手简介）在这里用已存凭证直连
// Subsonic / Jellyfin，不改核心协议。凭证只从 Keychain 读，不落盘不打日志。

enum AlbumListKind { case recentlyPlayed, frequent }

extension AppModel {
    // MARK: 派生曲库

    /// 已下载到本地的歌曲（Downloads 目录 + 下载映射命中的本地文件）。
    public var downloadedTracks: [Track] {
        if let cachedDownloadedTracks { return cachedDownloadedTracks }
        let value = localTracks.filter {
            $0.sourceTrackID.hasPrefix("Downloads/")
        }
        cachedDownloadedTracks = value
        return value
    }

    /// 全部歌曲（本地 + 云盘 + 随机推荐 + 收藏 + 最近，去重）。
    /// 服务器没有全量歌曲接口，这里是已拉到内容的合并，不假装全库。
    public var allSongs: [Track] {
        if let cachedAllSongs { return cachedAllSongs }
        var seen = Set<String>()
        let value = (localTracks + cloudTracks + discoverSongs + favorites + recent)
            .filter { seen.insert($0.id).inserted }
        cachedAllSongs = value
        return value
    }

    /// 收藏专辑：服务器星标 + 本地星标记录命中的专辑。
    public var favoriteAlbums: [Album] {
        if let cachedFavoriteAlbums { return cachedFavoriteAlbums }
        var seen = Set<String>()
        let value = (starredAlbums
            + allAlbums.filter { favoriteAlbumIDs.contains($0.id) })
            .filter { seen.insert($0.id).inserted }
        cachedFavoriteAlbums = value
        return value
    }

    public var favoriteArtists: [Artist] {
        if let cachedFavoriteArtists { return cachedFavoriteArtists }
        // 简繁变体收藏的是同一个人，只出一条。
        let value = mergedArtists(
            starredArtists
                + rawArtistVariants.filter {
                    favoriteArtistIDs.contains($0.id)
                })
        cachedFavoriteArtists = value
        return value
    }

    /// 最近播放专辑（服务器 recent 货架为空时按最近播放歌曲派生）。
    public var recentPlayedAlbumShelf: [Album] {
        if !recentlyPlayedAlbums.isEmpty { return recentlyPlayedAlbums }
        var seen = Set<String>()
        var result: [Album] = []
        for track in recent {
            guard let title = track.album, !title.isEmpty else { continue }
            let key = "\(track.sourceID)|\(track.artist)|\(title)"
            guard seen.insert(key).inserted else { continue }
            result.append(Album(sourceID: track.sourceID,
                                sourceAlbumID: track.albumID ?? key,
                                title: title, artist: track.artist,
                                year: track.year, coverArtID: track.coverArtID))
        }
        return result
    }

    /// 高频专辑（服务器 frequent 为空时按最近播放出现次数派生）。
    /// 顺序必须确定且稳定：旧实现只按次数排序、并列靠字典迭代顺序，
    /// 每播一首 recent 顺序一变并列项就整排洗牌，看着一直乱跳。
    /// 现在次数降序、并列按标题/歌手/来源固定排序，且结果缓存，
    /// 输入没变时每次渲染返回同一份。
    public var frequentAlbumShelf: [Album] {
        let key = frequentAlbums.map(\.id).joined(separator: ",")
            + "#" + recent.map(\.id).joined(separator: ",")
            + "#" + favorites.map(\.id).joined(separator: ",")
        if key == cachedFrequentShelfKey, let cachedFrequentShelf {
            return cachedFrequentShelf
        }
        let result: [Album]
        if !frequentAlbums.isEmpty {
            // 服务器列表去重保序：重复 id 会让 ForEach 身份冲突乱跳。
            var seen = Set<String>()
            result = frequentAlbums.filter { seen.insert($0.id).inserted }
        } else {
            var counts: [String: Int] = [:]
            var albumsByKey: [String: Album] = [:]
            var orderedKeys: [String] = []
            for track in recent + favorites {
                guard let title = track.album, !title.isEmpty else { continue }
                let albumKey = "\(track.sourceID)|\(track.artist)|\(title)"
                counts[albumKey, default: 0] += 1
                if albumsByKey[albumKey] == nil {
                    albumsByKey[albumKey] = Album(
                        sourceID: track.sourceID,
                        sourceAlbumID: track.albumID ?? albumKey,
                        title: title, artist: track.artist,
                        year: track.year, coverArtID: track.coverArtID)
                    orderedKeys.append(albumKey)
                }
            }
            result = orderedKeys.compactMap { albumsByKey[$0] }.sorted { lhs, rhs in
                let lhsCount = counts["\(lhs.sourceID)|\(lhs.artist)|\(lhs.title)"] ?? 0
                let rhsCount = counts["\(rhs.sourceID)|\(rhs.artist)|\(rhs.title)"] ?? 0
                if lhsCount != rhsCount { return lhsCount > rhsCount }
                let titleOrder = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
                if titleOrder != .orderedSame { return titleOrder == .orderedAscending }
                let artistOrder = lhs.artist.localizedCaseInsensitiveCompare(rhs.artist)
                if artistOrder != .orderedSame { return artistOrder == .orderedAscending }
                return lhs.id < rhs.id
            }
        }
        cachedFrequentShelfKey = key
        cachedFrequentShelf = result
        return result
    }

    public func isFavorite(album: Album) -> Bool { favoriteAlbumIDs.contains(album.id) }
    public func isFavorite(artist: Artist) -> Bool {
        if favoriteArtistIDs.isEmpty { return false }
        if favoriteArtistIDs.contains(artist.id) { return true }
        // 任一简繁/来源变体收藏过，就是收藏了这个歌手。
        let key = Self.simplifiedNormalized(artist.name)
        return rawArtistVariants.contains {
            Self.simplifiedNormalized($0.name) == key
                && favoriteArtistIDs.contains($0.id)
        }
    }

    func saveFavoriteIDs() {
        UserDefaults.standard.set(Array(favoriteAlbumIDs), forKey: Self.favoriteAlbumsKey)
        UserDefaults.standard.set(Array(favoriteArtistIDs), forKey: Self.favoriteArtistsKey)
    }

    public func toggleFavorite(album: Album) {
        let now = !isFavorite(album: album)
        if now { favoriteAlbumIDs.insert(album.id) } else { favoriteAlbumIDs.remove(album.id) }
        if now, !starredAlbums.contains(where: { $0.id == album.id }) {
            starredAlbums.insert(album, at: 0)
        }
        if !now { starredAlbums.removeAll { $0.id == album.id } }
        saveFavoriteIDs()
        syncStar(sourceID: album.sourceID, itemID: album.sourceAlbumID,
                 kind: .album, starred: now) { [weak self] in
            guard let self, self.isFavorite(album: album) == now else { return }
            if now { self.favoriteAlbumIDs.remove(album.id) }
            else { self.favoriteAlbumIDs.insert(album.id) }
            self.saveFavoriteIDs()
        }
    }

    public func toggleFavorite(artist: Artist) {
        let now = !isFavorite(artist: artist)
        let key = Self.simplifiedNormalized(artist.name)
        if now {
            favoriteArtistIDs.insert(artist.id)
        } else {
            // 取消时简繁各变体的收藏记录一起清，不留影子收藏。
            for variant in rawArtistVariants where
                Self.simplifiedNormalized(variant.name) == key {
                favoriteArtistIDs.remove(variant.id)
            }
            favoriteArtistIDs.remove(artist.id)
        }
        if now, !starredArtists.contains(where: {
            Self.simplifiedNormalized($0.name) == key
        }) {
            starredArtists.insert(artist, at: 0)
        }
        if !now {
            starredArtists.removeAll {
                Self.simplifiedNormalized($0.name) == key
            }
        }
        saveFavoriteIDs()
        syncStar(sourceID: artist.sourceID, itemID: artist.sourceArtistID,
                 kind: .artist, starred: now) { [weak self] in
            guard let self, self.isFavorite(artist: artist) == now else { return }
            if now { self.favoriteArtistIDs.remove(artist.id) }
            else { self.favoriteArtistIDs.insert(artist.id) }
            self.saveFavoriteIDs()
        }
    }

    private enum StarKind { case album, artist }

    private func syncStar(sourceID: String, itemID: String, kind: StarKind,
                          starred: Bool, rollback: @escaping () -> Void) {
        guard let account = serverAccounts.first(where: { $0.sourceID == sourceID }),
              !itemID.isEmpty else { return }
        let store = credentialStore
        Task { [weak self] in
            do {
                try await Self.serverSetStarred(account: account, store: store,
                                                itemID: itemID, isAlbum: kind == .album,
                                                starred: starred)
            } catch {
                rollback()
                self?.reportError(error, prefix: "星标同步失败：")
            }
        }
    }

    // MARK: 歌手 / 专辑解析（播放页与歌曲菜单跳转）

    /// 按来源路由解析歌手：有 artistID 直接用，没有按名在已拉歌手里找，
    /// 再没有走服务器搜索精确匹配，最后构造同名歌手页（本地/云盘按名聚合）。
    public func resolveArtist(for track: Track) async -> Artist {
        // 简繁归一：陳奕迅的歌也进陈奕迅歌手页（同来源优先）。
        let artistKey = Self.simplifiedNormalized(track.artist)
        if let found = allArtists.first(where: {
            $0.sourceID == track.sourceID
                && (track.artistID != nil && $0.sourceArtistID == track.artistID
                    || Self.simplifiedNormalized($0.name) == artistKey)
        }) ?? allArtists.first(where: {
            Self.simplifiedNormalized($0.name) == artistKey
        }) { return found }
        if let artistID = track.artistID, !artistID.isEmpty {
            return Artist(sourceID: track.sourceID, sourceArtistID: artistID,
                          name: track.artist, coverArtID: track.coverArtID)
        }
        if !Self.isAppleMusicSourceID(track.sourceID),
           let source = serverSource(forSourceID: track.sourceID),
           let catalog = try? await source.searchCatalog(track.artist),
           let exact = catalog.artists.first(where: {
               Self.simplifiedNormalized($0.name) == artistKey
           }) {
            return mergedArtists([exact]).first ?? exact
        }
        return Artist(sourceID: track.sourceID,
                      sourceArtistID: Self.isAppleMusicSourceID(track.sourceID)
                          ? "library:\(track.artist)" : track.artist,
                      name: Self.simplifiedDisplayName(track.artist),
                      coverArtID: track.coverArtID)
    }

    public func resolveAlbum(for track: Track) async -> Album? {
        guard let title = track.album, !title.isEmpty else { return nil }
        if let found = allAlbums.first(where: {
            $0.sourceID == track.sourceID
                && (track.albumID != nil && $0.sourceAlbumID == track.albumID
                    || Self.simplifiedNormalized($0.title)
                        == Self.simplifiedNormalized(title)
                        && Self.simplifiedNormalized($0.artist)
                            == Self.simplifiedNormalized(track.artist))
        }) ?? allAlbums.first(where: {
            Self.simplifiedNormalized($0.title)
                == Self.simplifiedNormalized(title)
                && Self.simplifiedNormalized($0.artist)
                    == Self.simplifiedNormalized(track.artist)
        }) { return found }
        if track.sourceID == localSource.id {
            return Album(sourceID: track.sourceID,
                         sourceAlbumID: "\(track.artist)|\(title)",
                         title: title, artist: track.artist, year: track.year)
        }
        if Self.isCloudSourceID(track.sourceID) {
            return Album(sourceID: track.sourceID,
                         sourceAlbumID: "\(track.sourceID)|\(track.artist)|\(title)",
                         title: title, artist: track.artist, year: track.year)
        }
        if let albumID = track.albumID, !albumID.isEmpty {
            return Album(sourceID: track.sourceID, sourceAlbumID: albumID,
                         title: title, artist: track.artist, year: track.year,
                         coverArtID: track.coverArtID)
        }
        if let source = serverSource(forSourceID: track.sourceID),
           let catalog = try? await source.searchCatalog(title),
           let exact = catalog.albums.first(where: {
               Self.simplifiedNormalized($0.title)
                   == Self.simplifiedNormalized(title)
                   && Self.simplifiedNormalized($0.artist)
                       == Self.simplifiedNormalized(track.artist)
           }) {
            return exact
        }
        return Album(sourceID: track.sourceID, sourceAlbumID: title,
                     title: title, artist: track.artist, year: track.year,
                     coverArtID: track.coverArtID)
    }

    public func resolveArtist(for album: Album) async -> Artist {
        let artistKey = Self.simplifiedNormalized(album.artist)
        if let found = allArtists.first(where: {
            $0.sourceID == album.sourceID
                && Self.simplifiedNormalized($0.name) == artistKey
        }) ?? allArtists.first(where: {
            Self.simplifiedNormalized($0.name) == artistKey
        }) { return found }
        if !Self.isAppleMusicSourceID(album.sourceID),
           let source = serverSource(forSourceID: album.sourceID),
           let catalog = try? await source.searchCatalog(album.artist),
           let exact = catalog.artists.first(where: {
               Self.simplifiedNormalized($0.name) == artistKey
           }) {
            return mergedArtists([exact]).first ?? exact
        }
        return Artist(sourceID: album.sourceID,
                      sourceArtistID: Self.isAppleMusicSourceID(album.sourceID)
                          ? "library:\(album.artist)" : album.artist,
                      name: Self.simplifiedDisplayName(album.artist),
                      coverArtID: album.coverArtID)
    }

    /// 热门单曲：本地/云盘按歌手聚合；服务器先搜歌手名精确过滤，
    /// 搜不到再用专辑曲目兜底。不编播放量排序，顺序即服务器返回顺序。
    public func artistTopTracks(_ artist: Artist, albums: [Album]) async -> [Track] {
        // 简繁/多来源归一：同一歌手的歌全进一个列表，
        // 同一首歌简繁标题重复只留一首（代表来源优先）。
        let key = Self.simplifiedNormalized(artist.name)
        var result: [Track] = []
        var seenIDs = Set<String>()
        var seenSongs = Set<String>()
        func append(_ track: Track) {
            let songKey = Self.simplifiedNormalized(track.title)
                + "|" + Self.simplifiedNormalized(track.artist)
            guard seenIDs.insert(track.id).inserted,
                  seenSongs.insert(songKey).inserted else { return }
            result.append(track)
        }
        let matching = allSongs.filter {
            Self.simplifiedNormalized($0.artist) == key
        }
        for track in matching where track.sourceID == artist.sourceID {
            append(track)
        }
        for track in matching { append(track) }
        // Apple Music iTunes 兜底补热门（美区优先，来源内已做）。
        let variants = rawArtistVariants.filter {
            Self.simplifiedNormalized($0.name) == key
        }
        let appleVariant = variants.first {
            Self.isAppleMusicSourceID($0.sourceID)
        } ?? (Self.isAppleMusicSourceID(artist.sourceID) ? artist : nil)
        if let appleVariant,
           let source = serverSource(forSourceID: appleVariant.sourceID),
           let catalog = try? await source.searchCatalog(artist.name) {
            let albumTitles = Set(albums.map {
                Self.simplifiedNormalized($0.title)
            })
            for track in catalog.tracks {
                let sameArtist = Self.simplifiedNormalized(track.artist) == key
                let sameAlbum = track.album.map {
                    albumTitles.contains(Self.simplifiedNormalized($0))
                } ?? false
                if sameArtist || sameAlbum || result.isEmpty {
                    append(track)
                }
            }
        }
        if !result.isEmpty { return result }
        // 服务器搜歌手名兜底（本地没聚合到时）。
        for variant in variants + [artist]
        where variant.sourceID != localSource.id
            && !Self.isCloudSourceID(variant.sourceID)
            && !Self.isAppleMusicSourceID(variant.sourceID) {
            if let source = serverSource(forSourceID: variant.sourceID),
               let catalog = try? await source.searchCatalog(variant.name) {
                for track in catalog.tracks where
                    Self.simplifiedNormalized(track.artist) == key {
                    append(track)
                }
            }
            if !result.isEmpty { return result }
        }
        for album in albums.prefix(3) {
            for track in await albumTracks(album) { append(track) }
        }
        return result
    }

    /// 歌手封面：歌手 coverArtID 优先，没有用其专辑封面（真封面，不用灰圆）。
    public func coverData(for artist: Artist, size: Int = 600) async -> Data? {
        let key = coverCacheKey(sourceID: artist.sourceID, artID: artist.coverArtID,
                                fallbackID: artist.sourceArtistID,
                                kind: "artist", size: size,
                                identity: artist.name)
        if let cached = await coverCache.data(forKey: key) { return cached }
        let candidates: [String?] = Self.isAppleMusicSourceID(artist.sourceID)
            ? [artist.coverArtID, "am-artist:\(artist.sourceArtistID)"]
            : [artist.coverArtID]
        if let data = await coverData(sourceID: artist.sourceID,
                                      candidates: candidates,
                                      cacheKey: key, size: size) {
            return data
        }
        let albums = await artistAlbums(artist)
        if let first = albums.first,
           let data = await coverData(for: first, size: size) {
            coverCache.store(data, forKey: key)
            return data
        }
        if let track = allSongs.first(where: {
            Self.simplifiedNormalized($0.artist)
                == Self.simplifiedNormalized(artist.name)
        }),
           let data = await coverData(for: track, size: size) {
            coverCache.store(data, forKey: key)
            return data
        }
        guard Self.isAppleMusicSourceID(artist.sourceID) else { return nil }
        return await appleMusicITunesCover(
            title: nil, artist: artist.name, album: nil,
            cacheKey: key, size: size)
    }

    /// 歌手简介：服务器简介优先，没有再 amp-api editorialNotes
    /// （美区优先简中，Apple Music/本地/云盘歌手也都有得查），
    /// 都没有就 nil，界面如实空态，不编简介。
    public func artistBiography(_ artist: Artist) async -> String? {
        if let account = serverAccounts.first(where: {
            $0.sourceID == artist.sourceID
        }) {
            let server = try? await Self.serverArtistBiography(
                account: account, store: credentialStore, artist: artist)
            if let server = server ?? nil, !server.isEmpty {
                return server
            }
        }
        return await AppleCatalogService.shared.artistBiography(
            name: artist.name, sourceArtistID: artist.sourceArtistID)
    }

    // MARK: 队列小接口（撤销移除 / 插入）

    @discardableResult
    public func removeQueueItem(at index: Int) -> Track? {
        guard queue.indices.contains(index), index != queueIndex else { return nil }
        let track = queue[index]
        removeFromQueue(track)
        return track
    }

    public func insertInQueue(_ track: Track, at index: Int) {
        guard !queue.contains(where: { $0.id == track.id }) else { return }
        var tracks = queue
        tracks.insert(track, at: min(max(index, 0), tracks.count))
        setQueue(tracks, currentID: currentTrack?.id)
        saveQueueSnapshot(force: true)
    }

    /// 随机播放一组歌（开随机并从随机一首开始，队列保持原序）。
    public func playShuffled(_ tracks: [Track]) async {
        guard let first = tracks.randomElement() else { return }
        shuffle = true
        await play(first, in: tracks)
    }

    /// 批量下载（走现有下载队列逐首下）。
    public func downloadAll(_ tracks: [Track]) {
        for track in tracks where track.sourceID != localSource.id && !isDownloaded(track) {
            Task { await download(track) }
        }
    }

    // MARK: 歌单增删改（Subsonic / Jellyfin 直连）

    public func createPlaylist(name: String, account: ServerAccount,
                               tracks: [Track] = []) async -> Playlist? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            errorMessage = "歌单名称不能为空"
            return nil
        }
        do {
            let playlist = try await Self.serverCreatePlaylist(
                account: account, store: credentialStore,
                name: name, trackIDs: tracks.map(\.sourceTrackID))
            playlists.append(playlist)
            return playlist
        } catch {
            reportError(error, prefix: "新建歌单失败：")
            return nil
        }
    }

    public func renamePlaylist(_ playlist: Playlist, name: String) async -> Bool {
        guard let account = serverAccounts.first(where: { $0.sourceID == playlist.sourceID })
        else { return false }
        do {
            try await Self.serverRenamePlaylist(
                account: account, store: credentialStore,
                playlist: playlist, name: name)
            if let index = playlists.firstIndex(where: { $0.id == playlist.id }) {
                playlists[index] = Playlist(
                    sourceID: playlist.sourceID,
                    sourcePlaylistID: playlist.sourcePlaylistID,
                    name: name, songCount: playlist.songCount,
                    coverArtID: playlist.coverArtID)
            }
            return true
        } catch {
            reportError(error, prefix: "重命名失败：")
            return false
        }
    }

    public func deletePlaylist(_ playlist: Playlist) async -> Bool {
        guard let account = serverAccounts.first(where: { $0.sourceID == playlist.sourceID })
        else { return false }
        do {
            try await Self.serverDeletePlaylist(
                account: account, store: credentialStore, playlist: playlist)
            playlists.removeAll { $0.id == playlist.id }
            return true
        } catch {
            reportError(error, prefix: "删除歌单失败：")
            return false
        }
    }

    public func addToPlaylist(_ playlist: Playlist, tracks: [Track]) async -> Bool {
        guard let account = serverAccounts.first(where: { $0.sourceID == playlist.sourceID })
        else { return false }
        let trackIDs = tracks.filter { $0.sourceID == playlist.sourceID }
            .map(\.sourceTrackID)
        guard !trackIDs.isEmpty else {
            // 不同来源的歌服务器不认，别发空请求再假装成功。
            errorMessage = "只能添加与歌单同一来源的歌曲"
            return false
        }
        do {
            try await Self.serverAddToPlaylist(
                account: account, store: credentialStore, playlist: playlist,
                trackIDs: trackIDs)
            await refreshLibrary()
            return true
        } catch {
            reportError(error, prefix: "加入歌单失败：")
            return false
        }
    }

    public func removeFromPlaylist(_ playlist: Playlist, at index: Int) async -> Bool {
        guard let account = serverAccounts.first(where: { $0.sourceID == playlist.sourceID })
        else { return false }
        do {
            try await Self.serverRemoveFromPlaylist(
                account: account, store: credentialStore,
                playlist: playlist, index: index)
            await refreshLibrary()
            return true
        } catch {
            reportError(error, prefix: "移出歌单失败：")
            return false
        }
    }

    /// 可加入的歌单（与歌曲同来源的服务器歌单）。
    public func playlists(for track: Track) -> [Playlist] {
        playlists.filter { $0.sourceID == track.sourceID }
    }

    public func account(forSourceID sourceID: String) -> ServerAccount? {
        serverAccounts.first { $0.sourceID == sourceID }
    }

    // MARK: 直连传输

    private nonisolated static func credentials(
        account: ServerAccount, store: SubsonicCredentialStore
    ) async throws -> SubsonicCredentials {
        guard let credentials = try await store.load(for: account.credentialKey) else {
            throw MusicSourceError.unauthorized
        }
        return credentials
    }

    private nonisolated static func subsonicRequest(
        account: ServerAccount, store: SubsonicCredentialStore,
        path: String, parameters: [URLQueryItem]
    ) async throws -> [String: Any] {
        guard let base = account.baseURL else { throw MusicSourceError.invalidServerURL }
        let credentials = try await credentials(account: account, store: store)
        let salt = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        #if canImport(CryptoKit)
        let digest = Insecure.MD5.hash(data: Data((credentials.password + salt).utf8))
        let token = digest.map { String(format: "%02x", $0) }.joined()
        #else
        let token = ""
        #endif
        var components = URLComponents(
            url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "u", value: credentials.username),
            URLQueryItem(name: "t", value: token),
            URLQueryItem(name: "s", value: salt),
            URLQueryItem(name: "v", value: "1.16.1"),
            URLQueryItem(name: "c", value: "EchoNest"),
            URLQueryItem(name: "f", value: "json")
        ] + parameters
        guard let url = components?.url else { throw MusicSourceError.invalidServerURL }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await SecureURLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw MusicSourceError.malformedResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw MusicSourceError.forHTTPStatus(http.statusCode)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let envelope = json["subsonic-response"] as? [String: Any] else {
            throw MusicSourceError.malformedResponse
        }
        if (envelope["status"] as? String) != "ok" {
            let error = envelope["error"] as? [String: Any]
            throw MusicSourceError.providerError(
                code: (error?["code"] as? NSNumber)?.intValue ?? 0,
                message: error?["message"] as? String ?? "服务器返回错误")
        }
        return envelope
    }

    private struct JellyfinSession: Sendable {
        let base: URL; let token: String; let userID: String
    }

    private nonisolated static func jellyfinSession(
        account: ServerAccount, store: SubsonicCredentialStore
    ) async throws -> JellyfinSession {
        guard let rawBase = account.baseURL else { throw MusicSourceError.invalidServerURL }
        let base = account.kind == .emby
            && rawBase.lastPathComponent.lowercased() != "emby"
            ? rawBase.appendingPathComponent("emby") : rawBase
        let credentials = try await credentials(account: account, store: store)
        var request = URLRequest(url: base.appendingPathComponent("Users/AuthenticateByName"))
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let header = "MediaBrowser Client=\"EchoNest\", Device=\"iPhone\", "
            + "DeviceId=\"echonest-ui\", Version=\"0.1.0\""
        request.setValue(header, forHTTPHeaderField: "Authorization")
        request.setValue(header, forHTTPHeaderField: "X-Emby-Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "Username": credentials.username, "Pw": credentials.password
        ])
        let (data, response) = try await SecureURLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = json["AccessToken"] as? String,
              let user = json["User"] as? [String: Any],
              let userID = user["Id"] as? String else {
            throw MusicSourceError.unauthorized
        }
        return JellyfinSession(base: base, token: token, userID: userID)
    }

    private nonisolated static func jellyfinRequest(
        account: ServerAccount, store: SubsonicCredentialStore,
        method: String, path: String, query: [URLQueryItem] = [],
        body: [String: Any]? = nil, session existing: JellyfinSession? = nil
    ) async throws -> Any? {
        let session: JellyfinSession
        if let existing { session = existing }
        else { session = try await jellyfinSession(account: account, store: store) }
        var url = session.base
        for part in path.split(separator: "/") { url.appendPathComponent(String(part)) }
        if !query.isEmpty, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.queryItems = query
            url = components.url ?? url
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue(session.token, forHTTPHeaderField: "X-Emby-Token")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await SecureURLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw MusicSourceError.malformedResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw MusicSourceError.forHTTPStatus(http.statusCode)
        }
        if data.isEmpty { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    private nonisolated static func jellyfinItems(
        account: ServerAccount, store: SubsonicCredentialStore,
        query: [URLQueryItem]
    ) async throws -> [[String: Any]] {
        let session = try await jellyfinSession(account: account, store: store)
        let result = try await jellyfinRequest(
            account: account, store: store, method: "GET",
            path: "Users/\(session.userID)/Items", query: query, session: session)
        guard let json = result as? [String: Any],
              let items = json["Items"] as? [[String: Any]] else {
            throw MusicSourceError.malformedResponse
        }
        return items
    }

    private nonisolated static func albumFromSubsonic(
        _ value: [String: Any], sourceID: String
    ) -> Album? {
        guard let id = value["id"] as? String else { return nil }
        return Album(sourceID: sourceID, sourceAlbumID: id,
                     title: value["name"] as? String ?? value["album"] as? String ?? "未知专辑",
                     artist: value["artist"] as? String ?? "未知艺术家",
                     year: (value["year"] as? NSNumber)?.intValue,
                     coverArtID: value["coverArt"] as? String,
                     songCount: (value["songCount"] as? NSNumber)?.intValue)
    }

    private nonisolated static func albumFromJellyfin(
        _ value: [String: Any], sourceID: String
    ) -> Album? {
        guard let id = value["Id"] as? String else { return nil }
        return Album(sourceID: sourceID, sourceAlbumID: id,
                     title: value["Name"] as? String ?? "未知专辑",
                     artist: value["AlbumArtist"] as? String
                         ?? (value["Artists"] as? [String])?.first ?? "未知艺术家",
                     year: (value["ProductionYear"] as? NSNumber)?.intValue,
                     coverArtID: id,
                     songCount: (value["ChildCount"] as? NSNumber)?.intValue)
    }

    private nonisolated static func serverSource(
        account: ServerAccount, store: SubsonicCredentialStore
    ) async throws -> any ServerMusicSource {
        guard let url = account.baseURL else {
            throw MusicSourceError.invalidServerURL
        }
        let credentials = try await credentials(account: account, store: store)
        guard let source = makeServerSource(
            account: account, url: url, credentials: credentials) else {
            throw MusicSourceError.invalidServerURL
        }
        return source
    }

    nonisolated static func serverAlbumList(
        account: ServerAccount, store: SubsonicCredentialStore,
        kind: AlbumListKind, limit: Int
    ) async throws -> [Album] {
        switch account.kind {
        case .subsonic:
            let envelope = try await subsonicRequest(
                account: account, store: store, path: "rest/getAlbumList2.view",
                parameters: [
                    URLQueryItem(name: "type",
                                 value: kind == .recentlyPlayed ? "recent" : "frequent"),
                    URLQueryItem(name: "size", value: String(limit))
                ])
            let list = (envelope["albumList2"] as? [String: Any])?["album"]
                as? [[String: Any]] ?? []
            return list.compactMap { albumFromSubsonic($0, sourceID: account.sourceID) }
        case .jellyfin, .emby:
            let items = try await jellyfinItems(
                account: account, store: store, query: [
                    URLQueryItem(name: "Recursive", value: "true"),
                    URLQueryItem(name: "IncludeItemTypes", value: "MusicAlbum"),
                    URLQueryItem(name: "SortBy",
                                 value: kind == .recentlyPlayed ? "DatePlayed" : "PlayCount"),
                    URLQueryItem(name: "SortOrder", value: "Descending"),
                    URLQueryItem(name: "Limit", value: String(limit)),
                    URLQueryItem(name: "Fields", value: "ProductionYear,ChildCount")
                ])
            return items.compactMap { albumFromJellyfin($0, sourceID: account.sourceID) }
        case .feiniu:
            let source = try await serverSource(account: account, store: store)
            guard let feiniu = source as? FeiniuMusicSource else { return [] }
            return try await feiniu.historyAlbums(
                frequent: kind == .frequent, limit: limit)
        case .songloft:
            let source = try await serverSource(account: account, store: store)
            guard let songloft = source as? SongloftMusicSource else { return [] }
            return try await songloft.historyAlbums(
                frequent: kind == .frequent, limit: limit)
        case .plex, .smb, .nfs, .audiobookshelf, .appleMusic:
            return []
        }
    }

    nonisolated static func serverStarredCatalog(
        account: ServerAccount, store: SubsonicCredentialStore
    ) async throws -> (albums: [Album], artists: [Artist]) {
        switch account.kind {
        case .subsonic:
            let envelope = try await subsonicRequest(
                account: account, store: store, path: "rest/getStarred2.view",
                parameters: [])
            let starred = envelope["starred2"] as? [String: Any] ?? [:]
            let albums = (starred["album"] as? [[String: Any]] ?? [])
                .compactMap { albumFromSubsonic($0, sourceID: account.sourceID) }
            let artists = (starred["artist"] as? [[String: Any]] ?? []).compactMap {
                value -> Artist? in
                guard let id = value["id"] as? String else { return nil }
                return Artist(sourceID: account.sourceID, sourceArtistID: id,
                              name: value["name"] as? String ?? "未知艺术家",
                              albumCount: (value["albumCount"] as? NSNumber)?.intValue,
                              coverArtID: value["coverArt"] as? String)
            }
            return (albums, artists)
        case .jellyfin, .emby:
            async let albumItems = jellyfinItems(
                account: account, store: store, query: [
                    URLQueryItem(name: "Recursive", value: "true"),
                    URLQueryItem(name: "IncludeItemTypes", value: "MusicAlbum"),
                    URLQueryItem(name: "Filters", value: "IsFavorite"),
                    URLQueryItem(name: "Fields", value: "ProductionYear,ChildCount")
                ])
            async let artistItems = jellyfinItems(
                account: account, store: store, query: [
                    URLQueryItem(name: "Recursive", value: "true"),
                    URLQueryItem(name: "IncludeItemTypes", value: "MusicArtist"),
                    URLQueryItem(name: "Filters", value: "IsFavorite")
                ])
            let albums = try await albumItems
                .compactMap { albumFromJellyfin($0, sourceID: account.sourceID) }
            let artists = try await artistItems.compactMap { value -> Artist? in
                guard let id = value["Id"] as? String else { return nil }
                return Artist(sourceID: account.sourceID, sourceArtistID: id,
                              name: value["Name"] as? String ?? "未知艺术家",
                              coverArtID: id)
            }
            return (albums, artists)
        case .feiniu, .songloft:
            // 无专辑/歌手星标接口：从收藏歌曲推导货架，不造假。
            let source = try await serverSource(account: account, store: store)
            let starred = try await source.starredTracks()
            var seenAlbums = Set<String>()
            var albums: [Album] = []
            var seenArtists = Set<String>()
            var artists: [Artist] = []
            for track in starred {
                if let albumID = track.albumID, seenAlbums.insert(albumID).inserted {
                    albums.append(Album(
                        sourceID: account.sourceID, sourceAlbumID: albumID,
                        title: track.album ?? "未知专辑", artist: track.artist,
                        coverArtID: track.coverArtID))
                }
                if seenArtists.insert(track.artist).inserted {
                    artists.append(Artist(
                        sourceID: account.sourceID,
                        sourceArtistID: track.artistID ?? track.artist,
                        name: track.artist, coverArtID: track.coverArtID))
                }
            }
            return (albums, artists)
        case .plex, .smb, .nfs, .audiobookshelf, .appleMusic:
            return ([], [])
        }
    }

    private nonisolated static func serverSetStarred(
        account: ServerAccount, store: SubsonicCredentialStore,
        itemID: String, isAlbum: Bool, starred: Bool
    ) async throws {
        switch account.kind {
        case .subsonic:
            _ = try await subsonicRequest(
                account: account, store: store,
                path: starred ? "rest/star.view" : "rest/unstar.view",
                parameters: [URLQueryItem(name: isAlbum ? "albumId" : "artistId",
                                          value: itemID)])
        case .jellyfin, .emby:
            let session = try await jellyfinSession(account: account, store: store)
            _ = try await jellyfinRequest(
                account: account, store: store,
                method: starred ? "POST" : "DELETE",
                path: "Users/\(session.userID)/FavoriteItems/\(itemID)", session: session)
        case .feiniu, .songloft, .audiobookshelf, .appleMusic:
            // 无专辑/歌手星标接口：只记本地，不报错回滚。
            return
        case .plex, .smb, .nfs:
            throw MusicSourceError.unsupportedTrack
        }
    }

    private nonisolated static func serverArtistBiography(
        account: ServerAccount, store: SubsonicCredentialStore, artist: Artist
    ) async throws -> String? {
        switch account.kind {
        case .subsonic:
            let envelope = try await subsonicRequest(
                account: account, store: store, path: "rest/getArtistInfo2.view",
                parameters: [URLQueryItem(name: "id", value: artist.sourceArtistID)])
            let info = envelope["artistInfo2"] as? [String: Any]
            let biography = (info?["biography"] as? String)?
                .replacingOccurrences(of: "<[^>]+>", with: "",
                                      options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return biography?.isEmpty == false ? biography : nil
        case .jellyfin, .emby:
            let result = try await jellyfinRequest(
                account: account, store: store, method: "GET",
                path: "Artists/\(artist.sourceArtistID)")
            let overview = (result as? [String: Any])?["Overview"] as? String
            return overview?.isEmpty == false ? overview : nil
        case .plex, .smb, .nfs, .feiniu, .songloft, .audiobookshelf, .appleMusic:
            return nil
        }
    }

    private nonisolated static func serverCreatePlaylist(
        account: ServerAccount, store: SubsonicCredentialStore,
        name: String, trackIDs: [String]
    ) async throws -> Playlist {
        switch account.kind {
        case .subsonic:
            var parameters = [URLQueryItem(name: "name", value: name)]
            parameters += trackIDs.map { URLQueryItem(name: "songId", value: $0) }
            let envelope = try await subsonicRequest(
                account: account, store: store, path: "rest/createPlaylist.view",
                parameters: parameters)
            guard let value = envelope["playlist"] as? [String: Any],
                  let id = value["id"] as? String else {
                throw MusicSourceError.malformedResponse
            }
            return Playlist(sourceID: account.sourceID, sourcePlaylistID: id,
                            name: value["name"] as? String ?? name,
                            songCount: (value["songCount"] as? NSNumber)?.intValue
                                ?? trackIDs.count,
                            coverArtID: value["coverArt"] as? String)
        case .jellyfin, .emby:
            let session = try await jellyfinSession(account: account, store: store)
            let result = try await jellyfinRequest(
                account: account, store: store, method: "POST", path: "Playlists",
                body: ["Name": name, "Ids": trackIDs, "UserId": session.userID,
                       "MediaType": "Audio"], session: session)
            guard let json = result as? [String: Any],
                  let id = json["Id"] as? String else {
                throw MusicSourceError.malformedResponse
            }
            return Playlist(sourceID: account.sourceID, sourcePlaylistID: id,
                            name: name, songCount: trackIDs.count, coverArtID: id)
        case .feiniu:
            let source = try await serverSource(account: account, store: store)
            guard let feiniu = source as? FeiniuMusicSource else {
                throw MusicSourceError.unsupportedTrack
            }
            return try await feiniu.createPlaylist(name: name, trackIDs: trackIDs)
        case .songloft:
            let source = try await serverSource(account: account, store: store)
            guard let songloft = source as? SongloftMusicSource else {
                throw MusicSourceError.unsupportedTrack
            }
            return try await songloft.createPlaylist(name: name, trackIDs: trackIDs)
        case .plex, .smb, .nfs, .audiobookshelf, .appleMusic:
            throw MusicSourceError.unsupportedTrack
        }
    }

    private nonisolated static func serverRenamePlaylist(
        account: ServerAccount, store: SubsonicCredentialStore,
        playlist: Playlist, name: String
    ) async throws {
        switch account.kind {
        case .subsonic:
            _ = try await subsonicRequest(
                account: account, store: store, path: "rest/updatePlaylist.view",
                parameters: [
                    URLQueryItem(name: "playlistId", value: playlist.sourcePlaylistID),
                    URLQueryItem(name: "name", value: name)
                ])
        case .jellyfin, .emby:
            let session = try await jellyfinSession(account: account, store: store)
            let result = try await jellyfinRequest(
                account: account, store: store, method: "GET",
                path: "Users/\(session.userID)/Items/\(playlist.sourcePlaylistID)", session: session)
            guard var item = result as? [String: Any] else {
                throw MusicSourceError.malformedResponse
            }
            item["Name"] = name
            _ = try await jellyfinRequest(
                account: account, store: store, method: "POST",
                path: "Items/\(playlist.sourcePlaylistID)", body: item, session: session)
        case .feiniu:
            let source = try await serverSource(account: account, store: store)
            guard let feiniu = source as? FeiniuMusicSource else {
                throw MusicSourceError.unsupportedTrack
            }
            try await feiniu.renamePlaylist(playlist, name: name)
        case .songloft:
            let source = try await serverSource(account: account, store: store)
            guard let songloft = source as? SongloftMusicSource else {
                throw MusicSourceError.unsupportedTrack
            }
            try await songloft.renamePlaylist(playlist, name: name)
        case .plex, .smb, .nfs, .audiobookshelf, .appleMusic:
            throw MusicSourceError.unsupportedTrack
        }
    }

    private nonisolated static func serverDeletePlaylist(
        account: ServerAccount, store: SubsonicCredentialStore, playlist: Playlist
    ) async throws {
        switch account.kind {
        case .subsonic:
            _ = try await subsonicRequest(
                account: account, store: store, path: "rest/deletePlaylist.view",
                parameters: [URLQueryItem(name: "id", value: playlist.sourcePlaylistID)])
        case .jellyfin, .emby:
            _ = try await jellyfinRequest(
                account: account, store: store, method: "DELETE",
                path: "Items/\(playlist.sourcePlaylistID)")
        case .feiniu:
            let source = try await serverSource(account: account, store: store)
            guard let feiniu = source as? FeiniuMusicSource else {
                throw MusicSourceError.unsupportedTrack
            }
            try await feiniu.deletePlaylist(playlist)
        case .songloft:
            let source = try await serverSource(account: account, store: store)
            guard let songloft = source as? SongloftMusicSource else {
                throw MusicSourceError.unsupportedTrack
            }
            try await songloft.deletePlaylist(playlist)
        case .plex, .smb, .nfs, .audiobookshelf, .appleMusic:
            throw MusicSourceError.unsupportedTrack
        }
    }

    private nonisolated static func serverAddToPlaylist(
        account: ServerAccount, store: SubsonicCredentialStore,
        playlist: Playlist, trackIDs: [String]
    ) async throws {
        guard !trackIDs.isEmpty else { throw MusicSourceError.unsupportedTrack }
        switch account.kind {
        case .subsonic:
            var parameters = [URLQueryItem(name: "playlistId",
                                           value: playlist.sourcePlaylistID)]
            parameters += trackIDs.map { URLQueryItem(name: "songIdToAdd", value: $0) }
            _ = try await subsonicRequest(
                account: account, store: store, path: "rest/updatePlaylist.view",
                parameters: parameters)
        case .jellyfin, .emby:
            let session = try await jellyfinSession(account: account, store: store)
            _ = try await jellyfinRequest(
                account: account, store: store, method: "POST",
                path: "Playlists/\(playlist.sourcePlaylistID)/Items",
                query: [
                    URLQueryItem(name: "Ids", value: trackIDs.joined(separator: ",")),
                    URLQueryItem(name: "UserId", value: session.userID)
                ], session: session)
        case .feiniu:
            let source = try await serverSource(account: account, store: store)
            guard let feiniu = source as? FeiniuMusicSource else {
                throw MusicSourceError.unsupportedTrack
            }
            try await feiniu.addToPlaylist(
                playlistID: playlist.sourcePlaylistID, trackIDs: trackIDs)
        case .songloft:
            let source = try await serverSource(account: account, store: store)
            guard let songloft = source as? SongloftMusicSource else {
                throw MusicSourceError.unsupportedTrack
            }
            try await songloft.addToPlaylist(
                playlistID: playlist.sourcePlaylistID, trackIDs: trackIDs)
        case .plex, .smb, .nfs, .audiobookshelf, .appleMusic:
            throw MusicSourceError.unsupportedTrack
        }
    }

    private nonisolated static func serverRemoveFromPlaylist(
        account: ServerAccount, store: SubsonicCredentialStore,
        playlist: Playlist, index: Int
    ) async throws {
        switch account.kind {
        case .subsonic:
            _ = try await subsonicRequest(
                account: account, store: store, path: "rest/updatePlaylist.view",
                parameters: [
                    URLQueryItem(name: "playlistId", value: playlist.sourcePlaylistID),
                    URLQueryItem(name: "songIndexToRemove", value: String(index))
                ])
        case .jellyfin, .emby:
            let session = try await jellyfinSession(account: account, store: store)
            let result = try await jellyfinRequest(
                account: account, store: store, method: "GET",
                path: "Playlists/\(playlist.sourcePlaylistID)/Items",
                query: [URLQueryItem(name: "UserId", value: session.userID)], session: session)
            guard let json = result as? [String: Any],
                  let items = json["Items"] as? [[String: Any]],
                  items.indices.contains(index),
                  let entryID = items[index]["PlaylistItemId"] as? String else {
                throw MusicSourceError.notFound
            }
            _ = try await jellyfinRequest(
                account: account, store: store, method: "DELETE",
                path: "Playlists/\(playlist.sourcePlaylistID)/Items",
                query: [URLQueryItem(name: "EntryIds", value: entryID)])
        case .feiniu:
            let source = try await serverSource(account: account, store: store)
            guard let feiniu = source as? FeiniuMusicSource else {
                throw MusicSourceError.unsupportedTrack
            }
            try await feiniu.removeFromPlaylist(playlist, index: index)
        case .songloft:
            let source = try await serverSource(account: account, store: store)
            guard let songloft = source as? SongloftMusicSource else {
                throw MusicSourceError.unsupportedTrack
            }
            try await songloft.removeFromPlaylist(playlist, index: index)
        case .plex, .smb, .nfs, .audiobookshelf, .appleMusic:
            throw MusicSourceError.unsupportedTrack
        }
    }
}

private struct StaticMusicSource: MusicSource {
    let id: String
    let tracks: [Track]
    func search(_ query: String) async throws -> [Track] { tracks }
    func streamURL(for track: Track) async throws -> URL {
        throw MusicSourceError.unsupportedTrack
    }
}

// MARK: - CI 截图演示数据（仅 -echonest-screenshot 启动参数时注入，不落盘）
extension AppModel {
    public func seedScreenshotDemo() {
        onboardingDone = true
        let demo: [(String, String, String, Int)] = [
            ("海阔天空", "Beyond", "乐与怒", 326),
            ("晴天", "周杰伦", "叶惠美", 269),
            ("夜曲", "周杰伦", "十一月的萧邦", 226),
            ("光辉岁月", "Beyond", "命运派对", 298),
            ("成都", "赵雷", "无法长大", 328),
            ("平凡之路", "朴树", "猎户星座", 302),
            ("Lemon", "米津玄师", "STRAY SHEEP", 256),
            ("Shape of You", "Ed Sheeran", "÷", 234),
            ("起风了", "买辣椒也用券", "起风了", 325),
            ("光年之外", "邓紫棋", "光年之外", 235),
            ("稻香", "周杰伦", "魔杰座", 223),
            ("理想三旬", "陈鸿宇", "浓烟下的诗歌电台", 344),
        ]
        let tracks = demo.enumerated().map { index, item in
            Track(id: "local:demo-\(index)", title: item.0, artist: item.1,
                  album: item.2, durationSeconds: item.3,
                  albumID: "album-\(item.2)", trackNumber: index + 1, year: 2024)
        }
        localTracks = tracks
        favorites = Array(tracks.prefix(6))
        recent = Array(tracks.prefix(8))
        discoverSongs = Array(tracks.shuffled().prefix(10))
        searchResults = Array(tracks.prefix(6))
        var seenAlbums = Set<String>()
        albums = tracks.compactMap { track in
            guard let album = track.album, seenAlbums.insert(album).inserted else { return nil }
            return Album(sourceID: "local", sourceAlbumID: album, title: album,
                         artist: track.artist, year: 2024, songCount: 10)
        }
        recentlyPlayedAlbums = albums
        frequentAlbums = Array(albums.reversed())
        starredAlbums = Array(albums.prefix(4))
        var seenArtists = Set<String>()
        artists = tracks.compactMap { track in
            guard seenArtists.insert(track.artist).inserted else { return nil }
            return Artist(sourceID: "local", sourceArtistID: track.artist,
                          name: track.artist, albumCount: 3)
        }
        playlists = [
            Playlist(sourceID: "local", sourcePlaylistID: "p1", name: "夜晚循环", songCount: 24),
            Playlist(sourceID: "local", sourcePlaylistID: "p2", name: "通勤路上", songCount: 18),
            Playlist(sourceID: "local", sourcePlaylistID: "p3", name: "华语经典", songCount: 42),
            Playlist(sourceID: "local", sourcePlaylistID: "p4", name: "专注工作", songCount: 15),
        ]
        queue = tracks
        queueIndex = 1
        currentTrack = tracks[1]
        position = 72
        duration = Double(tracks[1].durationSeconds ?? 269)
        isPlaying = false
        lyrics = Lyrics(title: "晴天", artist: "周杰伦", album: "叶惠美",
                        offsetMilliseconds: 0,
                        lines: [
                            LyricLine(time: 0, text: "故事的小黄花"),
                            LyricLine(time: 24, text: "从出生那年就飘着"),
                            LyricLine(time: 48, text: "童年的荡秋千"),
                            LyricLine(time: 72, text: "随记忆一直晃到现在"),
                            LyricLine(time: 96, text: "刮风这天我试过握着你手"),
                            LyricLine(time: 120, text: "但偏偏雨渐渐大到我看你不见"),
                        ], isSynced: true)
        statsStore.autoSaves = false
        statsStore.reset()
        for (offset, track) in tracks.enumerated() {
            for day in 0..<(offset % 5 + 2) {
                statsStore.record(track: track, listenedSeconds: Double(track.durationSeconds ?? 200),
                                  at: Date().addingTimeInterval(Double(-day * 86400 - offset * 3600)))
            }
        }
        statsRevision += 1
    }
}
