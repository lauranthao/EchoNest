import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// 播放过的歌的磁盘音频缓存：Caches/EchoNestAudio。
/// key = sourceID + sourceTrackID 哈希（不含会过期的直链，签名直链
/// 过期不影响已缓存的歌）；上限可设（默认 2GB），超限按修改时间
/// LRU 清理，命中刷新时间。写入走 URLSession 下载落盘，不整首进
/// 内存；失败/取消/清除后不留残文件。本地歌不进缓存（调用方判断）。
public actor AudioCache {
    public static let defaultMaxBytes: Int64 = 2 * 1024 * 1024 * 1024

    private let directory: URL
    public private(set) var isEnabled: Bool
    public private(set) var maxBytes: Int64
    /// clear 代次：清除前开始的下载完成后不许再写回。
    private var generation = 0
    /// 正在下载的 key，避免同一首歌重复拉流。
    private var inFlight: Set<String> = []

    public init(directory: URL? = nil, isEnabled: Bool = true,
                maxBytes: Int64 = AudioCache.defaultMaxBytes) {
        if let directory {
            self.directory = directory
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.directory = caches.appendingPathComponent("EchoNestAudio", isDirectory: true)
        }
        self.isEnabled = isEnabled
        self.maxBytes = max(0, maxBytes)
    }

    public func configure(isEnabled: Bool, maxBytes: Int64) async {
        self.isEnabled = isEnabled
        self.maxBytes = max(0, maxBytes)
        if isEnabled { await trimIfNeeded() }
    }

    static func cacheKey(sourceID: String, sourceTrackID: String) -> String {
        let raw = sourceID + "\u{1}" + sourceTrackID
        #if canImport(CryptoKit)
        let digest = SHA256.hash(data: Data(raw.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
        #else
        var hash: UInt64 = 14695981039346656037
        for byte in raw.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return String(format: "%016llx", hash)
        #endif
    }

    private func cachedFileURL(forKey key: String) -> URL? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where (name == key || name.hasPrefix(key + "."))
            && !name.hasSuffix(".json") {
            let url = directory.appendingPathComponent(name)
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]
                as? NSNumber)?.int64Value ?? 0
            if size > 0 { return url }
            try? FileManager.default.removeItem(at: url)
        }
        return nil
    }

    /// 命中返回本地文件（并刷新 LRU 时间）；未命中/已关闭返回 nil。
    public func cachedURL(for track: Track, version: String? = nil) -> URL? {
        guard isEnabled else { return nil }
        let key = Self.cacheKey(sourceID: track.sourceID, sourceTrackID: track.sourceTrackID)
        guard let url = cachedFileURL(forKey: key) else { return nil }
        // 毒缓存自愈：以前存进来的错误页删掉重取，不让重试一直
        // 播同一份错误页。
        if let handle = try? FileHandle(forReadingFrom: url) {
            let head = (try? handle.read(upToCount: 4096)) ?? Data()
            try? handle.close()
            if AudioTranscoder.headProblem(head) != nil {
                try? FileManager.default.removeItem(at: url)
                try? FileManager.default.removeItem(
                    at: directory.appendingPathComponent("\(key).json"))
                return nil
            }
        }
        if let version {
            let markerURL = directory.appendingPathComponent("\(key).json")
            let marker = (try? Data(contentsOf: markerURL)).flatMap {
                try? JSONSerialization.jsonObject(with: $0) as? [String: String]
            }
            if marker?["version"] != version {
                try? FileManager.default.removeItem(at: url)
                try? FileManager.default.removeItem(at: markerURL)
                return nil
            }
        }
        try? FileManager.default.setAttributes(
            [.modificationDate: Date()], ofItemAtPath: url.path)
        return url
    }

    public func isCached(_ track: Track) -> Bool {
        let key = Self.cacheKey(sourceID: track.sourceID, sourceTrackID: track.sourceTrackID)
        return cachedFileURL(forKey: key) != nil
    }

    /// 后台把这首歌的直链下载落盘进缓存。已缓存/正在下/已关闭直接跳过；
    /// 失败静默（播放本身不受影响）且不留残文件。
    public func storeInBackground(track: Track, url: URL, headers: [String: String], version: String? = nil) {
        guard isEnabled, !url.isFileURL else { return }
        let key = Self.cacheKey(sourceID: track.sourceID, sourceTrackID: track.sourceTrackID)
        guard !inFlight.contains(key), cachedFileURL(forKey: key) == nil else { return }
        inFlight.insert(key)
        let gen = generation
        Task { [weak self] in
            await self?.download(track: track, key: key, url: url,
                                 headers: headers, generation: gen, version: version)
        }
    }

    private func download(track: Track, key: String, url: URL,
                          headers: [String: String], generation gen: Int,
                          version: String? = nil) async {
        defer { inFlight.remove(key) }
        var request = URLRequest(url: url)
        request.timeoutInterval = 120
        for (field, value) in headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("echonest-audio-\(UUID().uuidString)")
        let mime: String?
        do {
            mime = try await downloadToFile(request, to: temp)
        } catch {
            try? FileManager.default.removeItem(at: temp)
            return
        }
        // 下载期间被清除/关闭：丢弃，不写回。
        guard generation == gen, isEnabled else {
            try? FileManager.default.removeItem(at: temp)
            return
        }
        // 错误页不是音频，不缓存。只看 MIME 不够（有的云盘错误页
        // 也回 audio/*），文件头嗅探为准。
        if let mime, mime.contains("text/html") || mime.contains("application/json") {
            try? FileManager.default.removeItem(at: temp)
            return
        }
        if let handle = try? FileHandle(forReadingFrom: temp) {
            let head = (try? handle.read(upToCount: 4096)) ?? Data()
            try? handle.close()
            if AudioTranscoder.headProblem(head) != nil {
                try? FileManager.default.removeItem(at: temp)
                return
            }
        }
        let ext = audioExtension(forMIMEType: mime)
            ?? Self.knownExtension(url.pathExtension)
            ?? Self.knownExtension((track.sourceTrackID as NSString).pathExtension)
            ?? "mp3"
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true)
            if let existing = cachedFileURL(forKey: key) {
                try? FileManager.default.removeItem(at: existing)
            }
            let destination = directory.appendingPathComponent("\(key).\(ext)")
            try FileManager.default.moveItem(at: temp, to: destination)
            // 来源标记：删账号时按来源清音频缓存。
            var marker: [String: String] = [
                "sourceID": track.sourceID,
                "sourceTrackID": track.sourceTrackID
            ]
            if let version { marker["version"] = version }
            if let markerData = try? JSONSerialization.data(withJSONObject: marker) {
                try? markerData.write(
                    to: directory.appendingPathComponent("\(key).json"),
                    options: .atomic)
            }
        } catch {
            try? FileManager.default.removeItem(at: temp)
            return
        }
        await trimIfNeeded()
    }

    private static func knownExtension(_ ext: String) -> String? {
        let lowered = ext.lowercased()
        return WebDAVMusicSource.audioExtensions.contains(lowered) ? lowered : nil
    }

    public func diskUsageBytes() -> Int64 {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        var total: Int64 = 0
        for name in names {
            let url = directory.appendingPathComponent(name)
            total += (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]
                as? NSNumber)?.int64Value ?? 0
        }
        return total
    }

    /// 删一首的缓存（缓存文件坏了播不了时自愈：删掉重取直链）。
    public func delete(_ track: Track) {
        let key = Self.cacheKey(sourceID: track.sourceID,
                                sourceTrackID: track.sourceTrackID)
        if let url = cachedFileURL(forKey: key) {
            try? FileManager.default.removeItem(at: url)
        }
        try? FileManager.default.removeItem(
            at: directory.appendingPathComponent("\(key).json"))
    }

    /// 删账号时清该来源的全部音频缓存。
    public func deleteSource(sourceID: String) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasSuffix(".json") {
            let markerURL = directory.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: markerURL),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: String],
                  json["sourceID"] == sourceID else { continue }
            let stem = String(name.dropLast(5))
            for candidate in names where candidate == stem || candidate.hasPrefix(stem + ".") {
                try? FileManager.default.removeItem(
                    at: directory.appendingPathComponent(candidate))
            }
        }
    }

    public func clear() {
        generation += 1
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
    }

    /// 超上限按修改时间从旧到新删到上限的 90%。
    private func trimIfNeeded() async {
        guard maxBytes > 0 else {
            clear()
            return
        }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        var files: [(url: URL, modified: Date, size: Int64)] = []
        var total: Int64 = 0
        for name in names where !name.hasSuffix(".json") {
            let url = directory.appendingPathComponent(name)
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            let modified = (attrs?[.modificationDate] as? Date) ?? .distantPast
            files.append((url, modified, size))
            total += size
        }
        guard total > maxBytes else { return }
        let target = maxBytes * 9 / 10
        files.sort { $0.modified < $1.modified }
        var remaining = total
        for file in files {
            if remaining <= target { break }
            if (try? FileManager.default.removeItem(at: file.url)) != nil {
                remaining -= file.size
                let stem = file.url.deletingPathExtension().lastPathComponent
                try? FileManager.default.removeItem(
                    at: directory.appendingPathComponent("\(stem).json"))
            }
        }
    }
}
