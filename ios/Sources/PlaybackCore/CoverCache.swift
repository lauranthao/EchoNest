import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// 封面两级缓存：内存 NSCache + 磁盘 Caches/EchoNestCovers。
/// 重启后列表封面先读磁盘命中直接显示，不再每首重新请求；
/// 下载成功写盘；失败负缓存短时（.miss 标记文件），避免反复打挂掉的线路。
/// 磁盘上限默认 500MB，超限按文件修改时间 LRU 清理（命中会刷新时间）。
/// 所有磁盘操作走串行队列，不堵主线程。
public final class CoverCache: @unchecked Sendable {
    public static let defaultMaxDiskBytes: Int64 = 500 * 1024 * 1024
    public static let defaultNegativeTTL: TimeInterval = 30 * 60

    private let directory: URL
    private let maxDiskBytes: Int64
    private let negativeTTL: TimeInterval
    private let memory = NSCache<NSString, NSData>()
    private let queue = DispatchQueue(label: "echonest.cover-cache", qos: .utility)
    private let lock = NSLock()
    private var negativeMemory: [String: Date] = [:]
    /// clear 代次：clear 之前排队的写/读在 clear 之后一律作废，
    /// 不能把刚清掉的封面又写回来。
    private var generation = 0
    /// 磁盘总字节数（queue 上维护，nil 表示还没扫描过）。
    private var trackedDiskBytes: Int64?

    public init(directory: URL? = nil,
                maxDiskBytes: Int64 = CoverCache.defaultMaxDiskBytes,
                negativeTTL: TimeInterval = CoverCache.defaultNegativeTTL,
                memoryLimitBytes: Int = 64 * 1024 * 1024) {
        if let directory {
            self.directory = directory
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.directory = caches.appendingPathComponent("EchoNestCovers", isDirectory: true)
        }
        self.maxDiskBytes = maxDiskBytes
        self.negativeTTL = negativeTTL
        memory.totalCostLimit = memoryLimitBytes
        let dir = self.directory
        queue.async {
            try? FileManager.default.createDirectory(at: dir,
                                                     withIntermediateDirectories: true)
        }
    }

    // MARK: - 读

    /// 内存命中同步返回；否则读磁盘（后台队列），命中提升到内存并刷新
    /// 修改时间（LRU 依据）。都没命中返回 nil。
    public func data(forKey key: String) async -> Data? {
        if let hit = memory.object(forKey: key as NSString) {
            return hit as Data
        }
        let file = fileURL(forKey: key)
        let gen = currentGeneration()
        let data: Data? = await withCheckedContinuation { continuation in
            queue.async { [self] in
                let stale = isStale(gen)
                if stale { continuation.resume(returning: nil); return }
                let loaded = try? Data(contentsOf: file)
                if let loaded, !loaded.isEmpty {
                    // 刷新 mtime，常用封面不被 LRU 先清掉。
                    try? FileManager.default.setAttributes(
                        [.modificationDate: Date()], ofItemAtPath: file.path)
                    continuation.resume(returning: loaded)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
        if let data {
            if isStale(gen) { return nil }
            memory.setObject(data as NSData, forKey: key as NSString, cost: data.count)
        }
        return data
    }

    /// 该 key 是否在负缓存期内（刚失败过，先别重试）。
    /// 磁盘检查走后台队列，不在主线程做 IO。
    public func isNegativeCached(forKey key: String) async -> Bool {
        if consumeNegativeMemory(forKey: key) { return true }
        let miss = missURL(forKey: key)
        let ttl = negativeTTL
        let until: Date? = await withCheckedContinuation { continuation in
            queue.async {
                guard let attrs = try? FileManager.default.attributesOfItem(atPath: miss.path),
                      let modified = attrs[.modificationDate] as? Date else {
                    continuation.resume(returning: nil)
                    return
                }
                if Date().timeIntervalSince(modified) < ttl {
                    continuation.resume(returning: modified.addingTimeInterval(ttl))
                } else {
                    try? FileManager.default.removeItem(at: miss)
                    continuation.resume(returning: nil)
                }
            }
        }
        if let until {
            rememberNegative(until, forKey: key)
            return true
        }
        return false
    }

    // MARK: - 写

    /// 下载/提取成功：进内存 + 写盘（原子写），清掉负缓存标记，超限 LRU 清理。
    public func store(_ data: Data, forKey key: String) {
        guard !data.isEmpty else { return }
        memory.setObject(data as NSData, forKey: key as NSString, cost: data.count)
        lock.lock()
        negativeMemory.removeValue(forKey: key)
        lock.unlock()
        let file = fileURL(forKey: key)
        let miss = missURL(forKey: key)
        lock.lock(); let gen = generation; lock.unlock()
        queue.async { [self] in
            lock.lock(); let stale = generation != gen; lock.unlock()
            guard !stale else { return }
            let oldSize = fileSize(at: file)
            try? FileManager.default.createDirectory(at: directory,
                                                     withIntermediateDirectories: true)
            // 来源标记 sidecar：删账号时按来源清封面（key 里带 sourceID）。
            try? Data(key.utf8).write(
                to: directory.appendingPathComponent(
                    Self.fileName(forKey: key) + ".key"), options: .atomic)
            if (try? data.write(to: file, options: .atomic)) != nil {
                if var tracked = trackedDiskBytes {
                    tracked += Int64(data.count) - oldSize
                    trackedDiskBytes = tracked
                }
            }
            try? FileManager.default.removeItem(at: miss)
            trimIfNeededLocked()
        }
    }

    /// 失败负缓存：内存记到期时间，磁盘留 .miss 标记（重启后仍生效到过期）。
    public func storeNegative(forKey key: String) {
        lock.lock()
        negativeMemory[key] = Date().addingTimeInterval(negativeTTL)
        lock.unlock()
        let miss = missURL(forKey: key)
        lock.lock(); let gen = generation; lock.unlock()
        queue.async { [self] in
            lock.lock(); let stale = generation != gen; lock.unlock()
            guard !stale else { return }
            try? FileManager.default.createDirectory(at: directory,
                                                     withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: miss.path) {
                FileManager.default.createFile(atPath: miss.path, contents: nil)
            } else {
                try? FileManager.default.setAttributes(
                    [.modificationDate: Date()], ofItemAtPath: miss.path)
            }
        }
    }

    // MARK: - 大小 / 清理

    public func diskUsageBytes() async -> Int64 {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                continuation.resume(returning: scanDiskBytesLocked())
            }
        }
    }

    /// 清空内存、负缓存和磁盘全部封面（设置里的清除按钮）。
    public func clear() async {
        memory.removeAllObjects()
        bumpGenerationAndClearNegative()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                try? FileManager.default.removeItem(at: directory)
                try? FileManager.default.createDirectory(at: directory,
                                                         withIntermediateDirectories: true)
                trackedDiskBytes = 0
                continuation.resume()
            }
        }
    }

    /// 按 key 删封面（删账号时清已知条目，含无来源标记的旧缓存）。
    public func delete(forKeys keys: [String]) async {
        guard !keys.isEmpty else { return }
        for key in keys {
            memory.removeObject(forKey: key as NSString)
            removeNegative(forKey: key)
        }
        let files = keys.flatMap { key in
            [fileURL(forKey: key), missURL(forKey: key),
             directory.appendingPathComponent(Self.fileName(forKey: key) + ".key")]
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                for file in files {
                    let size = fileSize(at: file)
                    if (try? FileManager.default.removeItem(at: file)) != nil,
                       file.pathExtension == "img", var tracked = trackedDiskBytes {
                        tracked -= size
                        trackedDiskBytes = max(0, tracked)
                    }
                }
                continuation.resume()
            }
        }
    }

    /// 按来源删封面：靠 store 时写的 .key 标记匹配 sourceID。
    public func deleteSource(sourceID: String) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                let names = (try? FileManager.default.contentsOfDirectory(
                    atPath: directory.path)) ?? []
                for name in names where name.hasSuffix(".key") {
                    let keyURL = directory.appendingPathComponent(name)
                    guard let data = try? Data(contentsOf: keyURL),
                          let key = String(data: data, encoding: .utf8),
                          key.contains("|\(sourceID)|")
                            || key.contains("|\(sourceID)@") else { continue }
                    let stem = String(name.dropLast(4))
                    for ext in ["img", "miss", "key"] {
                        let file = directory.appendingPathComponent("\(stem).\(ext)")
                        let size = fileSize(at: file)
                        if (try? FileManager.default.removeItem(at: file)) != nil,
                           ext == "img", var tracked = trackedDiskBytes {
                            tracked -= size
                            trackedDiskBytes = max(0, tracked)
                        }
                    }
                }
                continuation.resume()
            }
        }
    }

    // MARK: - 内部（Locked = 在 queue 上执行）

    // NSLock 不能在 async 上下文直接用，锁操作全收进同步助手。
    private func currentGeneration() -> Int {
        lock.withLock { generation }
    }

    private func isStale(_ gen: Int) -> Bool {
        lock.withLock { generation != gen }
    }

    private func consumeNegativeMemory(forKey key: String) -> Bool {
        lock.withLock {
            guard let until = negativeMemory[key] else { return false }
            if until > Date() { return true }
            negativeMemory.removeValue(forKey: key)
            return false
        }
    }

    private func rememberNegative(_ until: Date, forKey key: String) {
        lock.withLock { negativeMemory[key] = until }
    }

    private func removeNegative(forKey key: String) {
        _ = lock.withLock { negativeMemory.removeValue(forKey: key) }
    }

    private func bumpGenerationAndClearNegative() {
        lock.withLock {
            generation += 1
            negativeMemory.removeAll()
        }
    }

    private func fileURL(forKey key: String) -> URL {
        directory.appendingPathComponent(Self.fileName(forKey: key) + ".img")
    }

    private func missURL(forKey key: String) -> URL {
        directory.appendingPathComponent(Self.fileName(forKey: key) + ".miss")
    }

    /// key 含来源/coverArtID/尺寸，哈希成文件名，避免路径字符和超长名。
    static func fileName(forKey key: String) -> String {
        #if canImport(CryptoKit)
        let digest = SHA256.hash(data: Data(key.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
        #else
        var hash: UInt64 = 14695981039346656037
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return String(format: "%016llx", hash)
        #endif
    }

    private func fileSize(at url: URL) -> Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }

    private func scanDiskBytesLocked() -> Int64 {
        var total: Int64 = 0
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasSuffix(".img") {
            total += fileSize(at: directory.appendingPathComponent(name))
        }
        trackedDiskBytes = total
        return total
    }

    /// 超上限时按修改时间从旧到新删到上限的 90%，避免每写一张就清理。
    private func trimIfNeededLocked() {
        let total = trackedDiskBytes ?? scanDiskBytesLocked()
        guard total > maxDiskBytes else { return }
        let target = maxDiskBytes * 9 / 10
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        var files: [(url: URL, modified: Date, size: Int64)] = []
        for name in names where name.hasSuffix(".img") || name.hasSuffix(".miss") {
            let url = directory.appendingPathComponent(name)
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            let modified = (attrs?[.modificationDate] as? Date) ?? .distantPast
            files.append((url, modified, fileSize(at: url)))
        }
        files.sort { $0.modified < $1.modified }
        var remaining = total
        for file in files {
            if remaining <= target { break }
            if (try? FileManager.default.removeItem(at: file.url)) != nil {
                remaining -= file.size
            }
        }
        trackedDiskBytes = remaining
    }
}
