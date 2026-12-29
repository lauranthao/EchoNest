import Foundation

/// 本地歌曲断点续播记录：按歌曲 id 存上次停下的位置。
/// 只服务本地文件源（服务器/云盘直链会过期，断点由队列快照兜底）。
/// 纯逻辑、可 Codable 落盘，Linux 可单测。
public struct EchoResumeStore: Codable, Equatable, Sendable {
    /// 存档格式版本（旧存档没有该字段按 1 处理）。
    public static let currentVersion = 1
    public private(set) var version: Int

    public struct Entry: Codable, Equatable, Sendable {
        public var position: Double
        public var duration: Double
        public var updatedAt: Date

        public init(position: Double, duration: Double, updatedAt: Date) {
            self.position = position
            self.duration = duration
            self.updatedAt = updatedAt
        }

        private enum CodingKeys: String, CodingKey {
            case position, duration, updatedAt
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            position = try c.decodeIfPresent(Double.self, forKey: .position) ?? 0
            duration = try c.decodeIfPresent(Double.self, forKey: .duration) ?? 0
            updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date(timeIntervalSince1970: 0)
        }
    }

    /// 最多保留多少首的断点，超出按最久未更新淘汰。
    public static let maxEntries = 200
    /// 没听够 10 秒不记断点（也清掉旧断点）。
    public static let minResumeSeconds: Double = 10
    /// 距结尾 10 秒内视为听完，不再续播。
    public static let endMarginSeconds: Double = 10
    /// 结尾至少要剩 15 秒才值得续播，避免刚播就完。
    public static let minRemainingSeconds: Double = 15

    public private(set) var entries: [String: Entry]

    public init(entries: [String: Entry] = [:]) {
        self.version = Self.currentVersion
        self.entries = entries
    }

    public init(data: Data) throws {
        self = try JSONDecoder().decode(EchoResumeStore.self, from: data)
    }

    public func encoded() throws -> Data {
        try JSONEncoder().encode(self)
    }

    private enum CodingKeys: String, CodingKey {
        case version, entries
    }

    /// 容错解码：整份坏掉才抛错（由调用方备份清掉）；单条记录字段坏了只丢那一条，
    /// 不连累其它歌的断点。读入后按当前规则裁剪：去掉过短/已播完的无效记录，
    /// 超过上限的按最久未更新淘汰。
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // 更高版本的存档：字段只多不少，能认出的记录照常读，不当作损坏丢掉。
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
        let raw = try c.decodeIfPresent([String: LossyEntry].self, forKey: .entries) ?? [:]
        var cleaned: [String: Entry] = [:]
        for (id, boxed) in raw {
            guard let entry = boxed.entry, Self.isUsable(entry, id: id) else { continue }
            cleaned[id] = entry
        }
        entries = Self.trimmed(cleaned)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.currentVersion, forKey: .version)
        try c.encode(entries, forKey: .entries)
    }

    /// 单条记录解不出来时变 nil（而不是让整个字典解码失败）。
    private struct LossyEntry: Decodable {
        let entry: Entry?
        init(from decoder: Decoder) throws {
            entry = try? Entry(from: decoder)
        }
    }

    /// 载入时的有效性检查：位置要有限且够长，有总时长时不能已到结尾。
    private static func isUsable(_ entry: Entry, id: String) -> Bool {
        guard !id.isEmpty, entry.position.isFinite, entry.position >= minResumeSeconds else {
            return false
        }
        // 总时长未知（0/非有限）时只按位置判断。
        guard entry.duration.isFinite, entry.duration > 0 else { return true }
        return entry.duration - entry.position > endMarginSeconds
            && entry.position < entry.duration - 0.5
    }

    /// 超过上限时按最久未更新淘汰（同一时间按 key 排，结果确定）。
    private static func trimmed(_ entries: [String: Entry]) -> [String: Entry] {
        guard entries.count > maxEntries else { return entries }
        let oldest = entries.sorted {
            if $0.value.updatedAt == $1.value.updatedAt { return $0.key < $1.key }
            return $0.value.updatedAt < $1.value.updatedAt
        }
        let keep = Set(oldest.suffix(maxEntries).map(\.key))
        return entries.filter { keep.contains($0.key) }
    }

    /// 记录一首歌的断点。返回是否有变化（没变化就不用写盘）。
    /// 位置太靠前或太靠后都会移除旧断点。
    @discardableResult
    public mutating func record(id: String, position: Double, duration: Double,
                                now: Date = Date()) -> Bool {
        guard !id.isEmpty, position.isFinite, duration.isFinite else { return false }
        guard position >= Self.minResumeSeconds else {
            return clear(id: id)
        }
        // 已到结尾（或没有时长但位置异常）不记；有总时长时按剩余判断。
        if duration > 0, duration - position <= Self.endMarginSeconds
            || position >= duration - 0.5 {
            return clear(id: id)
        }
        if let existing = entries[id],
           abs(existing.position - position) < 1.0,
           existing.duration == duration {
            return false
        }
        entries[id] = Entry(position: position, duration: max(0, duration), updatedAt: now)
        trimIfNeeded()
        return true
    }

    @discardableResult
    public mutating func clear(id: String) -> Bool {
        entries.removeValue(forKey: id) != nil
    }

    /// 取这首歌应该从哪儿接着播；nil 表示从头播。
    /// duration 传当前已知的总时长（0 表示未知，直接用记录的位置）。
    public func resumePoint(for id: String, duration: Double? = nil) -> Double? {
        guard let entry = entries[id] else { return nil }
        let position = entry.position
        guard position.isFinite, position >= Self.minResumeSeconds else { return nil }
        let total = duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? entry.duration
        if total > 0 {
            guard total - position > Self.minRemainingSeconds else { return nil }
            return min(position, total - 1)
        }
        return position
    }

    private mutating func trimIfNeeded() {
        guard entries.count > Self.maxEntries else { return }
        entries = Self.trimmed(entries)
    }
}
