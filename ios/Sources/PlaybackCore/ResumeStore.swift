import Foundation

/// 本地歌曲断点续播记录：按歌曲 id 存上次停下的位置。
/// 只服务本地文件源（服务器/云盘直链会过期，断点由队列快照兜底）。
/// 纯逻辑、可 Codable 落盘，Linux 可单测。
public struct EchoResumeStore: Codable, Equatable, Sendable {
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
        self.entries = entries
    }

    public init(data: Data) throws {
        self = try JSONDecoder().decode(EchoResumeStore.self, from: data)
    }

    public func encoded() throws -> Data {
        try JSONEncoder().encode(self)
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
        let oldest = entries.sorted {
            if $0.value.updatedAt == $1.value.updatedAt { return $0.key < $1.key }
            return $0.value.updatedAt < $1.value.updatedAt
        }
        for (key, _) in oldest.prefix(entries.count - Self.maxEntries) {
            entries.removeValue(forKey: key)
        }
    }
}
