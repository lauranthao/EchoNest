import Foundation

// MARK: - 播放统计（真实事件记录）
//
// 口径（界面上同步写明，不编数）：
// - 播放次数：歌曲实际开始播放记 1 次（beginSession / record 各记一个事件）。
// - 听歌时长：只累加实际播放推进的秒数（addListened），暂停/缓冲/拖动不计，
//   不拿歌曲总时长冒充已听时长。
// - 每个事件带开始时间，周/月/年按本地日历周期从事件汇总，不存预聚合的假数。
// 旧版（无 version 字段）每秒 +1 次、开播记整首时长，数据已失真：
// 载入时把旧文件备份为 *.legacy.json 后清零重记，legacyStatsDiscarded 供界面说明。

/// 一次实际播放事件。
public struct PlayEvent: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let trackID: String
    public var title: String
    public var artist: String
    public var album: String
    public let startedAt: Date
    /// 实际听了多少秒（播放推进累计）。
    public var listenedSeconds: Double

    public init(id: UUID = UUID(), trackID: String, title: String, artist: String,
                album: String = "", startedAt: Date = Date(), listenedSeconds: Double = 0) {
        self.id = id
        self.trackID = trackID
        self.title = title
        self.artist = artist
        self.album = album
        self.startedAt = startedAt
        self.listenedSeconds = max(0, listenedSeconds)
    }
}

/// 单首歌在某周期内的汇总。
public struct TrackPlayStat: Codable, Equatable, Sendable, Identifiable {
    public var id: String { trackID }
    public let trackID: String
    public var title: String
    public var artist: String
    public var playCount: Int
    public var totalListenedSeconds: Double
    public var lastPlayedAt: Date?

    public init(trackID: String, title: String, artist: String,
                playCount: Int = 0, totalListenedSeconds: Double = 0,
                lastPlayedAt: Date? = nil) {
        self.trackID = trackID
        self.title = title
        self.artist = artist
        self.playCount = playCount
        self.totalListenedSeconds = totalListenedSeconds
        self.lastPlayedAt = lastPlayedAt
    }
}

/// 单个歌手在某周期内的汇总。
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

/// 单张专辑在某周期内的汇总。
public struct AlbumPlayStat: Codable, Equatable, Sendable, Identifiable {
    public var id: String { artist + "\u{1}" + album }
    public let album: String
    public let artist: String
    public var playCount: Int
    public var totalListenedSeconds: Double

    public init(album: String, artist: String, playCount: Int = 0, totalListenedSeconds: Double = 0) {
        self.album = album
        self.artist = artist
        self.playCount = playCount
        self.totalListenedSeconds = totalListenedSeconds
    }
}

/// 某一天（或某个月，date 为该月 1 日）的汇总。
public struct DayPlayStat: Codable, Equatable, Sendable, Identifiable {
    public var id: Date { date }
    public let date: Date
    public var playCount: Int
    public var totalListenedSeconds: Double

    public init(date: Date, playCount: Int = 0, totalListenedSeconds: Double = 0) {
        self.date = date
        self.playCount = playCount
        self.totalListenedSeconds = totalListenedSeconds
    }
}

/// 统计周期。week/month/year 为本地日历的本周/本月/今年。
public enum StatsPeriod: String, CaseIterable, Sendable {
    case week, month, year, all

    public var displayName: String {
        switch self {
        case .week: return "本周"
        case .month: return "本月"
        case .year: return "今年"
        case .all: return "全部"
        }
    }
}

/// 一个周期的完整汇总，全部由事件现算。
public struct StatsSummary: Equatable, Sendable {
    public var playCount: Int = 0
    public var listenedSeconds: Double = 0
    public var distinctTracks: Int = 0
    public var distinctArtists: Int = 0
    /// 有播放记录的天数。
    public var activeDays: Int = 0
    public var topTracks: [TrackPlayStat] = []
    public var topArtists: [ArtistPlayStat] = []
    public var topAlbums: [AlbumPlayStat] = []
    /// 逐日（year/all 为逐月）明细，从旧到新，空缺补 0（all 只给有记录的月份）。
    public var buckets: [DayPlayStat] = []
    public var bucketsAreMonthly: Bool = false
}

/// 播放统计快照 v2：只存事件。
public struct PlayStatsSnapshot: Codable, Equatable, Sendable {
    public var version: Int
    public var events: [PlayEvent]

    public static let currentVersion = 2

    public init(version: Int = PlayStatsSnapshot.currentVersion, events: [PlayEvent] = []) {
        self.version = version
        self.events = events
    }

    private enum CodingKeys: String, CodingKey { case version, events }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        events = try c.decodeIfPresent([PlayEvent].self, forKey: .events) ?? []
    }
}

/// 播放统计存储。纯逻辑、Foundation only，可单测。
/// 记录后节流落盘（累计满 10 秒或 endSession 时写），不再每秒写整份 JSON。
public final class PlayStatsStore: @unchecked Sendable {
    public let fileURL: URL?
    public var autoSaves: Bool = true
    /// 旧版失真数据已被备份并清零（界面说明用）。
    public private(set) var legacyStatsDiscarded = false
    /// 启动时统计文件损坏/截断读不出来，原文件已备份为 *.corrupt.json 并重新开始记。
    public private(set) var corruptStatsBackedUp = false

    private let lock = NSLock()
    private var snapshot: PlayStatsSnapshot
    private var unsavedListenedSeconds: Double = 0

    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL
        var loaded = PlayStatsSnapshot()
        var discarded = false
        var corrupted = false
        if let fileURL, let data = try? Data(contentsOf: fileURL) {
            if let decoded = try? Self.makeDecoder().decode(PlayStatsSnapshot.self, from: data) {
                if decoded.version >= PlayStatsSnapshot.currentVersion {
                    loaded = decoded
                } else {
                    // 旧口径失真：备份原文件，清零重记，不拿假数继续算。
                    let backup = fileURL.deletingPathExtension()
                        .appendingPathExtension("legacy.json")
                    if !FileManager.default.fileExists(atPath: backup.path) {
                        try? data.write(to: backup, options: .atomic)
                    }
                    discarded = true
                }
            } else {
                // 文件损坏/被截断（如写到一半崩溃）：先备份原文件再清零，
                // 不让下一次落盘把仅有的数据直接覆盖掉。
                let backup = fileURL.deletingPathExtension()
                    .appendingPathExtension("corrupt.json")
                if !FileManager.default.fileExists(atPath: backup.path) {
                    try? data.write(to: backup, options: .atomic)
                }
                corrupted = true
            }
        }
        snapshot = loaded
        legacyStatsDiscarded = discarded
        corruptStatsBackedUp = corrupted
    }

    public init(fileURL: URL? = nil, snapshot: PlayStatsSnapshot) {
        self.fileURL = fileURL
        self.snapshot = snapshot
    }

    // MARK: 记录

    /// 歌曲实际开始播放时调用：记 1 次，时长从 0 累计。返回事件 id。
    @discardableResult
    public func beginSession(track: Track, at date: Date = Date()) -> UUID {
        let event = PlayEvent(trackID: track.id, title: track.title,
                              artist: track.artist, album: track.album ?? "",
                              startedAt: date)
        lock.lock()
        snapshot.events.append(event)
        lock.unlock()
        if autoSaves { scheduleSave() }
        return event.id
    }

    /// 累加实际播放推进的秒数（暂停/缓冲/拖动跳过的部分不要传进来）。
    public func addListened(sessionID: UUID, seconds: Double) {
        guard seconds > 0, seconds.isFinite else { return }
        lock.lock()
        guard let index = snapshot.events.lastIndex(where: { $0.id == sessionID }) else {
            lock.unlock()
            return
        }
        snapshot.events[index].listenedSeconds += seconds
        unsavedListenedSeconds += seconds
        let shouldSave = autoSaves && unsavedListenedSeconds >= 10
        if shouldSave { unsavedListenedSeconds = 0 }
        lock.unlock()
        if shouldSave { scheduleSave() }
    }

    /// 一次播放结束（切歌/播完/停止）：落盘。
    public func endSession(sessionID: UUID?) {
        guard sessionID != nil else { return }
        lock.lock()
        unsavedListenedSeconds = 0
        lock.unlock()
        if autoSaves { scheduleSave() }
    }

    /// 一次性记录一个完整事件（测试/演示注入用）。listenedSeconds 是实际听的秒数，
    /// 不传记 0，不拿歌曲总时长冒充。
    public func record(track: Track, listenedSeconds: Double = 0, at date: Date = Date()) {
        let event = PlayEvent(trackID: track.id, title: track.title,
                              artist: track.artist, album: track.album ?? "",
                              startedAt: date, listenedSeconds: listenedSeconds)
        lock.lock()
        snapshot.events.append(event)
        lock.unlock()
        if autoSaves { scheduleSave() }
    }

    // MARK: 查询

    public var totalPlayCount: Int {
        lock.lock(); defer { lock.unlock() }
        return snapshot.events.count
    }

    public var totalListenedSeconds: Double {
        lock.lock(); defer { lock.unlock() }
        return snapshot.events.reduce(0) { $0 + $1.listenedSeconds }
    }

    public func summary(period: StatsPeriod, now: Date = Date(),
                        calendar: Calendar = .current, topLimit: Int = 10) -> StatsSummary {
        lock.lock()
        let all = snapshot.events
        lock.unlock()

        let range: (start: Date, end: Date)?
        switch period {
        case .week:
            range = calendar.dateInterval(of: .weekOfYear, for: now)
                .map { ($0.start, $0.end) }
        case .month:
            range = calendar.dateInterval(of: .month, for: now)
                .map { ($0.start, $0.end) }
        case .year:
            range = calendar.dateInterval(of: .year, for: now)
                .map { ($0.start, $0.end) }
        case .all:
            range = nil
        }
        let events = all.filter { event in
            guard let range else { return true }
            return event.startedAt >= range.start && event.startedAt < range.end
        }.sorted { $0.startedAt < $1.startedAt }

        var result = StatsSummary()
        result.playCount = events.count
        result.listenedSeconds = events.reduce(0) { $0 + $1.listenedSeconds }
        result.distinctTracks = Set(events.map(\.trackID)).count
        result.distinctArtists = Set(events.map { Self.artistKey($0.artist) }).count
        result.activeDays = Set(events.map { calendar.startOfDay(for: $0.startedAt) }).count
        result.topTracks = Array(Self.trackStats(events).prefix(max(0, topLimit)))
        result.topArtists = Array(Self.artistStats(events).prefix(max(0, topLimit)))
        result.topAlbums = Array(Self.albumStats(events).prefix(max(0, topLimit)))

        switch period {
        case .week, .month:
            guard let range else { break }
            result.buckets = Self.dailyBuckets(events, from: range.start,
                                              to: min(range.end, calendar.startOfDay(for: now)
                                                  .addingTimeInterval(86400)),
                                              calendar: calendar)
            result.bucketsAreMonthly = false
        case .year:
            result.buckets = Self.monthlyBuckets(events, yearOf: now, calendar: calendar)
            result.bucketsAreMonthly = true
        case .all:
            result.buckets = Self.monthlyBuckets(events, yearOf: nil, calendar: calendar)
            result.bucketsAreMonthly = true
        }
        return result
    }

    /// 自定义时间段汇总：只统计 [range.start, range.end) 内开始的事件。
    /// 跨度不超过 62 天逐日分桶（空档补 0），更长按月分桶。
    /// 时间段为空/反向时返回空汇总，不报错。
    public func summary(range: EchoStatsRange, calendar: Calendar = .current,
                        topLimit: Int = 10) -> StatsSummary {
        lock.lock()
        let all = snapshot.events
        lock.unlock()

        var result = StatsSummary()
        let start = range.start
        let end = range.end
        guard start.timeIntervalSinceReferenceDate.isFinite,
              end.timeIntervalSinceReferenceDate.isFinite,
              end > start else { return result }
        let events = all.filter { $0.startedAt >= start && $0.startedAt < end }
            .sorted { $0.startedAt < $1.startedAt }

        result.playCount = events.count
        result.listenedSeconds = events.reduce(0) { $0 + $1.listenedSeconds }
        result.distinctTracks = Set(events.map(\.trackID)).count
        result.distinctArtists = Set(events.map { Self.artistKey($0.artist) }).count
        result.activeDays = Set(events.map { calendar.startOfDay(for: $0.startedAt) }).count
        result.topTracks = Array(Self.trackStats(events).prefix(max(0, topLimit)))
        result.topArtists = Array(Self.artistStats(events).prefix(max(0, topLimit)))
        result.topAlbums = Array(Self.albumStats(events).prefix(max(0, topLimit)))

        if range.dayCount(calendar: calendar) > 62 {
            result.buckets = Self.rangeMonthlyBuckets(events, from: start, to: end,
                                                      calendar: calendar)
            result.bucketsAreMonthly = true
        } else {
            result.buckets = Self.dailyBuckets(events, from: start, to: end,
                                               calendar: calendar)
            result.bucketsAreMonthly = false
        }
        return result
    }

    public func topTracks(limit: Int = 10) -> [TrackPlayStat] {
        summary(period: .all, topLimit: limit).topTracks
    }

    public func topArtists(limit: Int = 10) -> [ArtistPlayStat] {
        summary(period: .all, topLimit: limit).topArtists
    }

    /// 最近 `days` 天（含今天）逐日汇总，没听的天补 0。
    public func recentDays(_ days: Int = 7, endingAt end: Date = Date(),
                           calendar: Calendar = .current) -> [DayPlayStat] {
        lock.lock()
        let all = snapshot.events
        lock.unlock()
        let today = calendar.startOfDay(for: end)
        guard days > 0,
              let start = calendar.date(byAdding: .day, value: -(days - 1), to: today)
        else { return [] }
        return Self.dailyBuckets(all, from: start,
                                 to: today.addingTimeInterval(86400),
                                 calendar: calendar)
    }

    public func recent7Days(endingAt end: Date = Date(),
                            calendar: Calendar = .current) -> [DayPlayStat] {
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
        unsavedListenedSeconds = 0
        lock.unlock()
        if autoSaves { scheduleSave() }
    }

    public func reset() {
        restore(PlayStatsSnapshot())
        legacyStatsDiscarded = false
        corruptStatsBackedUp = false
    }

    /// 自动落盘走后台串行队列合并：播放中每 10 秒在主线程全量
    /// 编码事件写盘会顿一下。手动 save() 仍同步。
    private let saveQueue = DispatchQueue(
        label: "echonest.stats-save", qos: .utility)
    private var saveScheduled = false
    /// 一次自动落盘失败后还能重试几次（写盘失败常见于临时空间不足/文件被占用）。
    private static let maxSaveRetries = 3
    /// 重试间隔（秒）。
    static let saveRetryDelay: TimeInterval = 2
    private var saveRetriesLeft = 0

    private func scheduleSave() {
        lock.lock()
        guard !saveScheduled else { lock.unlock(); return }
        saveScheduled = true
        saveRetriesLeft = Self.maxSaveRetries
        lock.unlock()
        saveQueue.async { [weak self] in
            self?.performScheduledSave()
        }
    }

    /// 后台串行队列上的实际落盘：失败不丢重试机会，隔一会儿拿最新快照再写；
    /// 重试用尽就等下一次记录或手动 save，失败不弹窗、不阻塞播放。
    private func performScheduledSave() {
        lock.lock()
        saveScheduled = false
        let snapshot = self.snapshot
        lock.unlock()
        guard let fileURL = self.fileURL else { return }
        if (try? Self.writeSnapshot(snapshot, to: fileURL)) != nil { return }
        lock.lock()
        let left = saveRetriesLeft
        if left > 0 { saveRetriesLeft = left - 1 }
        let shouldRetry = left > 0
        let alreadyScheduled = saveScheduled
        if shouldRetry && !alreadyScheduled { saveScheduled = true }
        lock.unlock()
        guard shouldRetry, !alreadyScheduled else { return }
        saveQueue.asyncAfter(deadline: .now() + Self.saveRetryDelay) { [weak self] in
            self?.performScheduledSave()
        }
    }

    /// 编码并原子写入一份统计快照；目录不存在会先建。失败抛错（供自动落盘判断是否重试）。
    @discardableResult
    static func writeSnapshot(_ snapshot: PlayStatsSnapshot, to fileURL: URL) throws -> Data {
        let data = try makeEncoder().encode(snapshot)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
        return data
    }

    public func save() throws {
        guard let fileURL else { throw PlayStatsError.noFileURL }
        try save(to: fileURL)
    }

    public func save(to url: URL) throws {
        try Self.writeSnapshot(currentSnapshot(), to: url)
    }

    public enum PlayStatsError: Error, Equatable {
        case noFileURL
    }

    // MARK: 汇总内部

    private static func artistKey(_ artist: String) -> String {
        let name = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "未知艺术家" : name
    }

    private static func trackStats(_ events: [PlayEvent]) -> [TrackPlayStat] {
        var byID: [String: TrackPlayStat] = [:]
        for event in events {
            var stat = byID[event.trackID] ?? TrackPlayStat(
                trackID: event.trackID, title: event.title, artist: event.artist)
            stat.title = event.title
            stat.artist = event.artist
            stat.playCount += 1
            stat.totalListenedSeconds += event.listenedSeconds
            if stat.lastPlayedAt == nil || event.startedAt > stat.lastPlayedAt! {
                stat.lastPlayedAt = event.startedAt
            }
            byID[event.trackID] = stat
        }
        return byID.values.sorted {
            if $0.playCount != $1.playCount { return $0.playCount > $1.playCount }
            if $0.totalListenedSeconds != $1.totalListenedSeconds {
                return $0.totalListenedSeconds > $1.totalListenedSeconds
            }
            return $0.title < $1.title
        }
    }

    private static func artistStats(_ events: [PlayEvent]) -> [ArtistPlayStat] {
        var byArtist: [String: ArtistPlayStat] = [:]
        var tracksByArtist: [String: Set<String>] = [:]
        for event in events {
            let key = artistKey(event.artist)
            var agg = byArtist[key] ?? ArtistPlayStat(artist: key)
            agg.playCount += 1
            agg.totalListenedSeconds += event.listenedSeconds
            byArtist[key] = agg
            tracksByArtist[key, default: []].insert(event.trackID)
        }
        for (key, ids) in tracksByArtist { byArtist[key]?.trackCount = ids.count }
        return byArtist.values.sorted {
            if $0.playCount != $1.playCount { return $0.playCount > $1.playCount }
            if $0.totalListenedSeconds != $1.totalListenedSeconds {
                return $0.totalListenedSeconds > $1.totalListenedSeconds
            }
            return $0.artist < $1.artist
        }
    }

    private static func albumStats(_ events: [PlayEvent]) -> [AlbumPlayStat] {
        var byAlbum: [String: AlbumPlayStat] = [:]
        for event in events {
            let album = event.album.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !album.isEmpty else { continue }
            let artist = artistKey(event.artist)
            let key = artist + "\u{1}" + album
            var agg = byAlbum[key] ?? AlbumPlayStat(album: album, artist: artist)
            agg.playCount += 1
            agg.totalListenedSeconds += event.listenedSeconds
            byAlbum[key] = agg
        }
        return byAlbum.values.sorted {
            if $0.playCount != $1.playCount { return $0.playCount > $1.playCount }
            if $0.totalListenedSeconds != $1.totalListenedSeconds {
                return $0.totalListenedSeconds > $1.totalListenedSeconds
            }
            return $0.album < $1.album
        }
    }

    private static func dailyBuckets(_ events: [PlayEvent], from start: Date,
                                     to end: Date, calendar: Calendar) -> [DayPlayStat] {
        var buckets: [DayPlayStat] = []
        var day = calendar.startOfDay(for: start)
        while day < end {
            let next = calendar.date(byAdding: .day, value: 1, to: day)
                ?? day.addingTimeInterval(86400)
            let dayEvents = events.filter { $0.startedAt >= day && $0.startedAt < next }
            buckets.append(DayPlayStat(
                date: day,
                playCount: dayEvents.count,
                totalListenedSeconds: dayEvents.reduce(0) { $0 + $1.listenedSeconds }))
            day = next
        }
        return buckets
    }

    /// 任意闭开区间的逐月分桶：从 start 所在月的 1 号起，到 end 所在月为止，
    /// 没记录的月份补 0。事件已先按区间过滤，桶内只数落在区间里的事件。
    private static func rangeMonthlyBuckets(_ events: [PlayEvent], from start: Date,
                                            to end: Date, calendar: Calendar) -> [DayPlayStat] {
        guard let firstMonth = calendar.dateInterval(of: .month, for: start)?.start
        else { return dailyBuckets(events, from: start, to: end, calendar: calendar) }
        var buckets: [DayPlayStat] = []
        var month = firstMonth
        // 防御异常区间：最多 480 个月（40 年）。
        var guardCount = 0
        while month < end, guardCount < 480 {
            guardCount += 1
            let next = calendar.date(byAdding: .month, value: 1, to: month)
                ?? month.addingTimeInterval(86400 * 30)
            let monthEvents = events.filter { $0.startedAt >= month && $0.startedAt < next }
            buckets.append(DayPlayStat(
                date: month, playCount: monthEvents.count,
                totalListenedSeconds: monthEvents.reduce(0) { $0 + $1.listenedSeconds }))
            month = next
        }
        return buckets
    }

    private static func monthlyBuckets(_ events: [PlayEvent], yearOf yearDate: Date?,
                                       calendar: Calendar) -> [DayPlayStat] {
        if let yearDate {
            guard let year = calendar.dateInterval(of: .year, for: yearDate) else { return [] }
            var buckets: [DayPlayStat] = []
            var month = year.start
            while month < year.end {
                let next = calendar.date(byAdding: .month, value: 1, to: month)
                    ?? month.addingTimeInterval(86400 * 30)
                let monthEvents = events.filter { $0.startedAt >= month && $0.startedAt < next }
                buckets.append(DayPlayStat(
                    date: month,
                    playCount: monthEvents.count,
                    totalListenedSeconds: monthEvents.reduce(0) { $0 + $1.listenedSeconds }))
                month = next
            }
            return buckets
        }
        var byMonth: [Date: DayPlayStat] = [:]
        for event in events {
            guard let month = calendar.dateInterval(of: .month, for: event.startedAt)?.start
            else { continue }
            var agg = byMonth[month] ?? DayPlayStat(date: month)
            agg.playCount += 1
            agg.totalListenedSeconds += event.listenedSeconds
            byMonth[month] = agg
        }
        return byMonth.values.sorted { $0.date < $1.date }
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
/// 备份文件读不出来时的原因（给人看的文案）。
public enum BackupDataError: Error, Equatable, LocalizedError, Sendable {
    /// 内容不是 EchoNest 备份（比如随手选的 JSON、m3u 文本）。
    case notABackup
    /// 备份来自更新版本的 App，当前版本不认识它的格式，宁可拒绝也不乱恢复。
    case unsupportedVersion(Int)

    public var errorDescription: String? {
        switch self {
        case .notABackup:
            return "这不是 EchoNest 的备份文件"
        case .unsupportedVersion(let version):
            return "这份备份来自更新版本的 EchoNest（备份版本 \(version)），当前版本无法恢复，请先更新 App"
        }
    }
}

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
        // 宽松解码只对“缺字段的旧备份”宽松；随便一份 JSON（如 {}）不能当成
        // 合法备份，否则恢复时会把收藏/最近播放静默清空。至少要带一个内容字段。
        guard c.contains(.favorites) || c.contains(.recent)
                || c.contains(.playlists) || c.contains(.settings) else {
            throw BackupDataError.notABackup
        }
        let rawVersion = try c.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
        guard rawVersion >= 1, rawVersion <= Self.currentVersion else {
            throw BackupDataError.unsupportedVersion(rawVersion)
        }
        version = rawVersion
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
        // 先用 JSONSerialization 做一遍结构预检：不依赖各平台 JSONDecoder 对
        // init(from:) 自定义错误的包装方式，结果确定。
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw BackupDataError.notABackup
        }
        let payloadKeys = ["favorites", "recent", "playlists", "settings"]
        guard payloadKeys.contains(where: { root[$0] != nil }) else {
            throw BackupDataError.notABackup
        }
        if let rawVersion = root["version"] {
            guard let version = rawVersion as? Int, version >= 1 else {
                throw BackupDataError.notABackup
            }
            guard version <= Self.currentVersion else {
                throw BackupDataError.unsupportedVersion(version)
            }
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(BackupData.self, from: data)
        } catch let error as BackupDataError {
            throw error
        } catch let DecodingError.dataCorrupted(context) {
            // init(from:) 里抛的自定义错误会被 JSONDecoder 包一层，能还原就还原。
            if let underlying = context.underlyingError as? BackupDataError {
                throw underlying
            }
            throw BackupDataError.notABackup
        } catch {
            // 字段类型不对（如 favorites 不是数组）等：同样不是可用备份，不再半截恢复。
            throw BackupDataError.notABackup
        }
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
