import Foundation

/// 通用内存缓存：按 key 命中、按 cost 限额、LRU 淘汰、线程安全。
/// 列表封面用它做「URL 优先」的内存缓存；纯逻辑，Linux 也能单测。
public final class EchoMemoryCache<Key: Hashable, Value> {
    /// 允许占用的最大 cost，0 表示不缓存任何内容。
    public let limitCost: Int

    private var values: [Key: Value] = [:]
    private var costs: [Key: Int] = [:]
    /// 最近使用的排在末尾。
    private var recency: [Key] = []
    private var currentCost = 0
    private let lock = NSLock()

    public init(limitCost: Int) {
        self.limitCost = max(0, limitCost)
    }

    public var totalCost: Int {
        lock.lock(); defer { lock.unlock() }
        return currentCost
    }

    public var count: Int {
        lock.lock(); defer { lock.unlock() }
        return values.count
    }

    /// 命中会把该 key 标成最近使用。
    public func value(forKey key: Key) -> Value? {
        lock.lock(); defer { lock.unlock() }
        guard let value = values[key] else { return nil }
        if let index = recency.firstIndex(of: key) {
            recency.remove(at: index)
        }
        recency.append(key)
        return value
    }

    public func cost(forKey key: Key) -> Int? {
        lock.lock(); defer { lock.unlock() }
        return costs[key]
    }

    /// 写入并按 LRU 腾出空间；单项超过总上限时直接不缓存。
    public func insert(_ value: Value, cost: Int, forKey key: Key) {
        lock.lock(); defer { lock.unlock() }
        removeLocked(key)
        let normalized = max(0, cost)
        // 上限 0 表示关闭缓存：连 cost 0 的项也不收，免得无限增长。
        guard limitCost > 0, normalized <= limitCost else { return }
        values[key] = value
        costs[key] = normalized
        recency.append(key)
        currentCost += normalized
        while currentCost > limitCost, let oldest = recency.first {
            removeLocked(oldest)
        }
    }

    public func removeValue(forKey key: Key) {
        lock.lock(); defer { lock.unlock() }
        removeLocked(key)
    }

    public func removeAll() {
        lock.lock(); defer { lock.unlock() }
        values.removeAll()
        costs.removeAll()
        recency.removeAll()
        currentCost = 0
    }

    private func removeLocked(_ key: Key) {
        if let old = costs.removeValue(forKey: key) {
            currentCost = max(0, currentCost - old)
        }
        values.removeValue(forKey: key)
        if let index = recency.firstIndex(of: key) {
            recency.remove(at: index)
        }
    }
}

/// 封面内存缓存 key：有可用的远程封面 URL 时按 URL 命中
/// （同一张图换行、换列表都能复用），否则退回歌曲/专辑身份串。
public enum EchoCoverCacheKey {
    public static func isRemoteURL(_ value: String?) -> Bool {
        guard let value else { return false }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let scheme = URL(string: trimmed)?.scheme?.lowercased() else { return false }
        return (scheme == "http" || scheme == "https") && trimmed.contains("://")
    }

    public static func key(identity: String, remoteURL: String?) -> String {
        guard let remoteURL, isRemoteURL(remoteURL) else {
            return "id:" + identity
        }
        return "url:" + remoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 从 coverArtID 里识别直接的 http(s) 封面地址（Subsonic 的 coverArt id 不是 URL）。
    public static func remoteURL(fromCoverArtID coverArtID: String?) -> String? {
        guard let coverArtID, isRemoteURL(coverArtID) else { return nil }
        return coverArtID.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
