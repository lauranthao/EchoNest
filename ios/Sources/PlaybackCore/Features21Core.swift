import Foundation

// MARK: - 播放统计

/// 单首歌的累计播放统计。
public struct TrackPlayStat: Codable, Equatable, Sendable, Identifiable {
    public var id: String { trackID }
    public let trackID: String
    public var title: String
    public var artist: String
    public var playCount: Int
    public var totalListenedSeconds: Double
    public var lastPlayedAt: Date?

    public init(
        trackID: String,
        title: String,
        artist: String,
        playCount: Int = 0,
        totalListenedSeconds: Double = 0,
        lastPlayedAt: Date? = nil
    ) {
        self.trackID = trackID
        self.title = title
        self.artist = artist
        self.playCount = playCount
        self.totalListenedSeconds = totalListenedSeconds
        self.lastPlayedAt = lastPlayedAt
    }
}

/// 单个歌手的累计播放统计（由其全部歌曲汇总）。
public struct ArtistPlayStat: Codable, Equatable, Sendable, Identifiable {
    public var id: String { artist }
    public let artist: String
    public var playCount: Int
    public var totalListenedSeconds: Double
    public var trackCount: Int

    public init(artist: String, playCount: Int = 0, totalListenedSeconds: Double = 0, trackCount: Int = 0) {
        self.artist = artist
        self.playCount = playCount
        self.totalListenedSeconds = totalListenedSeconds
        self.trackCount = trackCount
    }
}

/// 某一天的播放汇总（最近 7 天图表用）。
public struct DayPlayStat: Codable, Equatable, Sendable, Identifiable {
    public var id: Date { date }
    /// 当天 00:00（按查询时传入的 Calendar）。
    public let date: Date
    public var playCount: Int
    public var totalListenedSeconds: Double

    public init(date: Date, playCount: Int = 0, totalListenedSeconds: Double = 0) {
        self.date = date
        self.playCount = playCount
        self.totalListenedSeconds = totalListenedSeconds
    }
}

/// 播放统计的 Codable 快照，持久化与备份共用。
public struct PlayStatsSnapshot: Codable, Equatable, Sendable {
    public var trackStats: [String: TrackPlayStat]
    /// key 为 "yyyy-MM-dd"（记录时的本地日期）。
    public var dailyStats: [String: DayPlayStat]

    public init(trackStats: [String: TrackPlayStat] = [:], dailyStats: [String: DayPlayStat] = [:]) {
        self.trackStats = trackStats
        self.dailyStats = dailyStats
    }

    private enum CodingKeys: String, CodingKey { case trackStats, dailyStats }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        trackStats = try c.decodeIfPresent([String: TrackPlayStat].self, forKey: .trackStats) ?? [:]
        dailyStats = try c.decodeIfPresent([String: DayPlayStat].self, forKey: .dailyStats) ?? [:]
    }
}

/// 播放次数 / 时长统计。纯逻辑、Foundation only，可单测。
///
/// 用法：
/// ```swift
/// let store = PlayStatsStore(fileURL: statsURL)   // 存在则自动读入
/// store.record(track: track, listenedSeconds: 187)
/// store.topTracks(limit: 10)
/// store.recentDays(7)
/// try store.save()
/// ```
/// `fileURL` 为 nil 时纯内存。记录后默认自动落盘（失败静默，
/// 需要感知错误时关掉 `autoSaves` 并手动 `save()`）。
public final class PlayStatsStore: @unchecked Sendable {
    public let fileURL: URL?
    public var autoSaves: Bool = true

    private let lock = NSLock()
    private var snapshot: PlayStatsSnapshot

    /// - Parameter fileURL: 持久化位置；文件存在且可解码时自动载入，
    ///   不存在或损坏时从空统计开始（不抛错、不删原文件）。
    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL
        if let fileURL,
           let data = try? Data(contentsOf: fileURL),
           let decoded = try? Self.makeDecoder().decode(PlayStatsSnapshot.self, from: data) {
            snapshot = decoded
        } else {
            snapshot = PlayStatsSnapshot()
        }
    }

    public init(fileURL: URL? = nil, snapshot: PlayStatsSnapshot) {
        self.fileURL = fileURL
        self.snapshot = snapshot
    }

    /// 从指定文件载入一个新 store；文件不存在/损坏时抛错。
    public static func load(from url: URL) throws -> PlayStatsStore {
        let data = try Data(contentsOf: url)
        let snapshot = try makeDecoder().decode(PlayStatsSnapshot.self, from: data)
        return PlayStatsStore(fileURL: url, snapshot: snapshot)
    }

    // MARK: 记录

    /// 记录一次播放。`listenedSeconds` 为 nil 时用歌曲时长（未知则记 0 秒，
    /// 次数照常 +1）。负数按 0 处理。
    public func record(track: Track, listenedSeconds: Double? = nil, at date: Date = Date()) {
        record(
            trackID: track.id,
            title: track.title,
            artist: track.artist,
            listenedSeconds: listenedSeconds ?? Double(track.durationSeconds ?? 0),
            at: date
        )
    }

    public func record(
        trackID: String,
        title: String,
        artist: String,
        listenedSeconds: Double,
        at date: Date = Date()
    ) {
        let seconds = max(0, listenedSeconds)
        lock.lock()
        var stat = snapshot.trackStats[trackID]
            ?? TrackPlayStat(trackID: trackID, title: title, artist: artist)
        stat.title = title
        stat.artist = artist
        stat.playCount += 1
        stat.totalListenedSeconds += seconds
        if stat.lastPlayedAt == nil || date > stat.lastPlayedAt! {
            stat.lastPlayedAt = date
        }
        snapshot.trackStats[trackID] = stat

        let key = Self.dayKey(for: date, calendar: .current)
        var day = snapshot.dailyStats[key]
            ?? DayPlayStat(date: Calendar.current.startOfDay(for: date))
        day.playCount += 1
        day.totalListenedSeconds += seconds
        snapshot.dailyStats[key] = day
        lock.unlock()

        if autoSaves { try? save() }
    }

    // MARK: 查询

    public var totalPlayCount: Int {
        lock.lock(); defer { lock.unlock() }
        return snapshot.trackStats.values.reduce(0) { $0 + $1.playCount }
    }

    /// 累计收听总时长（秒）。
    public var totalListenedSeconds: Double {
        lock.lock(); defer { lock.unlock() }
        return snapshot.trackStats.values.reduce(0) { $0 + $1.totalListenedSeconds }
    }

    public func playCount(forTrackID trackID: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        return snapshot.trackStats[trackID]?.playCount ?? 0
    }

    public func stat(forTrackID trackID: String) -> TrackPlayStat? {
        lock.lock(); defer { lock.unlock() }
        return snapshot.trackStats[trackID]
    }

    public func lastPlayedAt(forTrackID trackID: String) -> Date? {
        stat(forTrackID: trackID)?.lastPlayedAt
    }

    /// 全部歌曲统计，按播放次数降序（并列时总时长降序、歌名升序，结果稳定）。
    public var allTrackStats: [TrackPlayStat] {
        lock.lock(); defer { lock.unlock() }
        return Self.sorted(Array(snapshot.trackStats.values))
    }

    /// 最常听的歌曲。
    public func topTracks(limit: Int = 10) -> [TrackPlayStat] {
        Array(allTrackStats.prefix(max(0, limit)))
    }

    /// 最常听的歌手（空歌手名归入「未知艺术家」）。
    public func topArtists(limit: Int = 10) -> [ArtistPlayStat] {
        lock.lock()
        var byArtist: [String: ArtistPlayStat] = [:]
        for stat in snapshot.trackStats.values {
            let name = stat.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = name.isEmpty ? "未知艺术家" : name
            var agg = byArtist[key] ?? ArtistPlayStat(artist: key)
            agg.playCount += stat.playCount
            agg.totalListenedSeconds += stat.totalListenedSeconds
            agg.trackCount += 1
            byArtist[key] = agg
        }
        lock.unlock()
        let sorted = byArtist.values.sorted {
            if $0.playCount != $1.playCount { return $0.playCount > $1.playCount }
            if $0.totalListenedSeconds != $1.totalListenedSeconds {
                return $0.totalListenedSeconds > $1.totalListenedSeconds
            }
            return $0.artist < $1.artist
        }
        return Array(sorted.prefix(max(0, limit)))
    }

    /// 最近 `days` 天（含今天）的逐日汇总，从旧到新，没听的天补 0。
    public func recentDays(
        _ days: Int = 7,
        endingAt end: Date = Date(),
        calendar: Calendar = .current
    ) -> [DayPlayStat] {
        let count = max(0, days)
        lock.lock()
        let daily = snapshot.dailyStats
        lock.unlock()
        let today = calendar.startOfDay(for: end)
        return (0..<count).reversed().compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: -offset, to: today) else {
                return nil
            }
            let key = Self.dayKey(for: date, calendar: calendar)
            if let stat = daily[key] {
                return DayPlayStat(
                    date: date,
                    playCount: stat.playCount,
                    totalListenedSeconds: stat.totalListenedSeconds
                )
            }
            return DayPlayStat(date: date)
        }
    }

    /// 最近 7 天（含今天）。
    public func recent7Days(endingAt end: Date = Date(), calendar: Calendar = .current) -> [DayPlayStat] {
        recentDays(7, endingAt: end, calendar: calendar)
    }

    // MARK: 持久化

    public func currentSnapshot() -> PlayStatsSnapshot {
        lock.lock(); defer { lock.unlock() }
        return snapshot
    }

    public func restore(_ snapshot: PlayStatsSnapshot) {
        lock.lock()
        self.snapshot = snapshot
        lock.unlock()
        if autoSaves { try? save() }
    }

    public func reset() {
        restore(PlayStatsSnapshot())
    }

    /// 保存到初始化时给定的 URL；未给定 URL 时抛 `PlayStatsError.noFileURL`。
    public func save() throws {
        guard let fileURL else { throw PlayStatsError.noFileURL }
        try save(to: fileURL)
    }

    public func save(to url: URL) throws {
        let data = try Self.makeEncoder().encode(currentSnapshot())
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url, options: .atomic)
    }

    public enum PlayStatsError: Error, Equatable {
        case noFileURL
    }

    // MARK: 内部

    private static func sorted(_ stats: [TrackPlayStat]) -> [TrackPlayStat] {
        stats.sorted {
            if $0.playCount != $1.playCount { return $0.playCount > $1.playCount }
            if $0.totalListenedSeconds != $1.totalListenedSeconds {
                return $0.totalListenedSeconds > $1.totalListenedSeconds
            }
            return $0.title < $1.title
        }
    }

    private static func dayKey(for date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

// MARK: - M3U 歌单

/// M3U 里的一条曲目。
public struct M3UEntry: Equatable, Sendable {
    public var title: String
    public var artist: String
    /// 秒；未知为 nil（生成时写 -1）。
    public var durationSeconds: Int?
    /// 文件路径或 URL，原样保留。
    public var path: String

    public init(title: String, artist: String = "", durationSeconds: Int? = nil, path: String) {
        self.title = title
        self.artist = artist
        self.durationSeconds = durationSeconds
        self.path = path
    }

    public init(track: Track, path: String) {
        self.init(
            title: track.title,
            artist: track.artist,
            durationSeconds: track.durationSeconds,
            path: path
        )
    }

    /// "歌手 - 歌名"；无歌手时只有歌名。
    public var displayTitle: String {
        artist.isEmpty ? title : "\(artist) - \(title)"
    }
}

/// M3U / M3U8 文本的解析与生成。纯函数。
public enum M3UPlaylist {
    /// 解析 M3U 文本。容错：BOM、CRLF、空行、未知 `#` 指令、
    /// 无 EXTINF 的裸路径（歌名取文件名去扩展名）、
    /// EXTINF 时长 -1/缺失记 nil、标题里带逗号。
    public static func parse(_ text: String) -> [M3UEntry] {
        var entries: [M3UEntry] = []
        var pending: (title: String, artist: String, duration: Int?)?

        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        for rawLine in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(rawLine).trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("\u{FEFF}") { line.removeFirst() }
            if line.isEmpty { continue }

            if line.hasPrefix("#") {
                if line.uppercased().hasPrefix("#EXTINF:") {
                    pending = parseEXTINF(String(line.dropFirst("#EXTINF:".count)))
                }
                continue
            }

            if let info = pending {
                entries.append(M3UEntry(
                    title: info.title.isEmpty ? titleFromPath(line) : info.title,
                    artist: info.artist,
                    durationSeconds: info.duration,
                    path: line
                ))
                pending = nil
            } else {
                entries.append(M3UEntry(title: titleFromPath(line), path: line))
            }
        }
        return entries
    }

    /// 生成带 `#EXTM3U` 头与 `#EXTINF` 的 M3U 文本（LF 换行，末尾带换行）。
    public static func generate(entries: [M3UEntry]) -> String {
        var lines = ["#EXTM3U"]
        for entry in entries {
            let duration = entry.durationSeconds.map { String(max(0, $0)) } ?? "-1"
            lines.append("#EXTINF:\(duration),\(sanitized(entry.displayTitle))")
            lines.append(sanitized(entry.path))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// 由 Track 列表生成；`pathForTrack` 给出每首歌写入的路径/URL。
    public static func generate(tracks: [Track], pathForTrack: (Track) -> String) -> String {
        generate(entries: tracks.map { M3UEntry(track: $0, path: pathForTrack($0)) })
    }

    // MARK: 内部

    /// 解析 EXTINF 冒号后的部分，如 `213,歌手 - 歌名`。
    private static func parseEXTINF(_ body: String) -> (title: String, artist: String, duration: Int?) {
        guard let comma = body.firstIndex(of: ",") else {
            return (title: body.trimmingCharacters(in: .whitespaces), artist: "", duration: nil)
        }
        // 时长段可能带属性（tvg-id=... 等），只取第一个空白前的 token。
        let durationToken = body[..<comma]
            .split(separator: " ", maxSplits: 1)
            .first.map(String.init) ?? ""
        let durationValue = Double(durationToken).map { Int($0.rounded()) }
        let duration = (durationValue ?? 0) > 0 ? durationValue : nil

        let rest = String(body[body.index(after: comma)...])
            .trimmingCharacters(in: .whitespaces)
        if let separator = rest.range(of: " - ") {
            let artist = String(rest[..<separator.lowerBound])
                .trimmingCharacters(in: .whitespaces)
            let title = String(rest[separator.upperBound...])
                .trimmingCharacters(in: .whitespaces)
            return (title: title, artist: artist, duration: duration)
        }
        return (title: rest, artist: "", duration: duration)
    }

    private static func titleFromPath(_ path: String) -> String {
        let last = path.split(separator: "/").last.map(String.init) ?? path
        let decoded = last.removingPercentEncoding ?? last
        if let dot = decoded.lastIndex(of: "."), dot != decoded.startIndex {
            return String(decoded[..<dot])
        }
        return decoded
    }

    private static func sanitized(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
    }
}

// MARK: - 音频格式

/// 由扩展名判断音频格式名与是否无损。纯查表。
public struct AudioFormatInfo: Equatable, Sendable {
    /// 规范化扩展名：小写、无点，如 "flac"。
    public let fileExtension: String
    /// 展示名，如 "FLAC"、"MP3"；未知扩展名为大写扩展名，空扩展名为「未知格式」。
    public let formatName: String
    public let isLossless: Bool
    /// 是否为已知音频扩展名。
    public let isKnown: Bool

    public init(fileExtension: String) {
        let ext = Self.normalized(fileExtension)
        self.fileExtension = ext
        if let known = Self.table[ext] {
            formatName = known.name
            isLossless = known.lossless
            isKnown = true
        } else {
            formatName = ext.isEmpty ? "未知格式" : ext.uppercased()
            isLossless = false
            isKnown = false
        }
    }

    public static func info(forExtension ext: String) -> AudioFormatInfo {
        AudioFormatInfo(fileExtension: ext)
    }

    public static func info(for url: URL) -> AudioFormatInfo {
        AudioFormatInfo(fileExtension: url.pathExtension)
    }

    public static func info(forPath path: String) -> AudioFormatInfo {
        AudioFormatInfo(fileExtension: (path as NSString).pathExtension)
    }

    public static func formatName(forExtension ext: String) -> String {
        AudioFormatInfo(fileExtension: ext).formatName
    }

    public static func isLossless(extension ext: String) -> Bool {
        AudioFormatInfo(fileExtension: ext).isLossless
    }

    public static var knownExtensions: Set<String> { Set(table.keys) }

    public static var losslessExtensions: Set<String> {
        Set(table.filter { $0.value.lossless }.keys)
    }

    private static func normalized(_ ext: String) -> String {
        var value = ext.trimmingCharacters(in: .whitespaces).lowercased()
        while value.hasPrefix(".") { value.removeFirst() }
        return value
    }

    /// 注意：m4a/mp4 容器可能是 ALAC，仅凭扩展名无法确认，按有损（AAC）标；
    /// 真无损判断须看实际编码，不要拿这里的结论虚标音质。
    private static let table: [String: (name: String, lossless: Bool)] = [
        "mp3": ("MP3", false),
        "aac": ("AAC", false),
        "m4a": ("AAC", false),
        "mp4": ("AAC", false),
        "ogg": ("Ogg Vorbis", false),
        "oga": ("Ogg Vorbis", false),
        "opus": ("Opus", false),
        "wma": ("WMA", false),
        "amr": ("AMR", false),
        "flac": ("FLAC", true),
        "alac": ("ALAC", true),
        "wav": ("WAV", true),
        "wave": ("WAV", true),
        "aiff": ("AIFF", true),
        "aif": ("AIFF", true),
        "aifc": ("AIFF", true),
        "ape": ("APE", true),
        "dsf": ("DSD", true),
        "dff": ("DSD", true),
        "caf": ("CAF", true),
        "mka": ("Matroska Audio", false),
        "mid": ("MIDI", false),
        "midi": ("MIDI", false),
    ]
}

// MARK: - 备份数据

/// 备份里的一个歌单（名字 + 曲目）。
public struct BackupPlaylist: Codable, Equatable, Sendable {
    public var name: String
    public var tracks: [Track]

    public init(name: String, tracks: [Track] = []) {
        self.name = name
        self.tracks = tracks
    }

    private enum CodingKeys: String, CodingKey { case name, tracks }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "未命名歌单"
        tracks = try c.decodeIfPresent([Track].self, forKey: .tracks) ?? []
    }
}

/// 整体备份：收藏 / 最近播放 / 歌单 / 设置。Codable，缺字段容错解码。
public struct BackupData: Codable, Equatable, Sendable {
    /// 备份格式版本，当前 1。
    public var version: Int
    public var exportedAt: Date
    /// 收藏（我喜欢）。
    public var favorites: [Track]
    /// 最近播放。
    public var recent: [Track]
    public var playlists: [BackupPlaylist]
    /// 设置字典（字符串值；布尔/数字由调用方转字符串存取）。
    public var settings: [String: String]

    public static let currentVersion = 1

    public init(
        version: Int = BackupData.currentVersion,
        exportedAt: Date = Date(),
        favorites: [Track] = [],
        recent: [Track] = [],
        playlists: [BackupPlaylist] = [],
        settings: [String: String] = [:]
    ) {
        self.version = version
        self.exportedAt = exportedAt
        self.favorites = favorites
        self.recent = recent
        self.playlists = playlists
        self.settings = settings
    }

    private enum CodingKeys: String, CodingKey {
        case version, exportedAt, favorites, recent, playlists, settings
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
        favorites = try c.decodeIfPresent([Track].self, forKey: .favorites) ?? []
        recent = try c.decodeIfPresent([Track].self, forKey: .recent) ?? []
        playlists = try c.decodeIfPresent([BackupPlaylist].self, forKey: .playlists) ?? []
        settings = try c.decodeIfPresent([String: String].self, forKey: .settings) ?? [:]
        // exportedAt 兼容 ISO8601 字符串与时间戳两种写法。
        if let string = try? c.decode(String.self, forKey: .exportedAt),
           let date = ISO8601DateFormatter().date(from: string) {
            exportedAt = date
        } else if let date = try? c.decode(Date.self, forKey: .exportedAt) {
            exportedAt = date
        } else if let interval = try? c.decode(Double.self, forKey: .exportedAt) {
            exportedAt = Date(timeIntervalSinceReferenceDate: interval)
        } else {
            exportedAt = Date()
        }
    }

    /// 编码为 JSON（ISO8601 日期、键排序、美化输出，人可读）。
    public func encode() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    public static func decode(from data: Data) throws -> BackupData {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(BackupData.self, from: data)
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try encode().write(to: url, options: .atomic)
    }

    public static func load(from url: URL) throws -> BackupData {
        try decode(from: Data(contentsOf: url))
    }
}

// MARK: - 主题强调色

/// 主题强调色选项。纯数据，UI 层用 `hex` / `rgb` 转 Color。
public enum ThemeAccent: String, CaseIterable, Codable, Sendable {
    case teal
    case blue
    case purple
    case pink
    case orange
    case green

    public var displayName: String {
        switch self {
        case .teal: return "青"
        case .blue: return "蓝"
        case .purple: return "紫"
        case .pink: return "粉"
        case .orange: return "橙"
        case .green: return "绿"
        }
    }

    /// "#RRGGBB" 形式。
    public var hex: String {
        switch self {
        case .teal: return "#14B8A6"
        case .blue: return "#0A84FF"
        case .purple: return "#AF52DE"
        case .pink: return "#FF375F"
        case .orange: return "#FF9F0A"
        case .green: return "#30D158"
        }
    }

    /// 0xRRGGBB 数值形式。
    public var hexValue: UInt32 {
        switch self {
        case .teal: return 0x14B8A6
        case .blue: return 0x0A84FF
        case .purple: return 0xAF52DE
        case .pink: return 0xFF375F
        case .orange: return 0xFF9F0A
        case .green: return 0x30D158
        }
    }

    /// 0...1 的 RGB 分量。
    public var rgb: (red: Double, green: Double, blue: Double) {
        let value = hexValue
        return (
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }
}
