import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(ffmpegkit)
import ffmpegkit
#endif

/// 全格式兜底：系统播放器解不了的音频（ogg/opus/ape/wma/dsd/wavpack/
/// tta/mpc/ac3/dts/amr 等）先用 FFmpeg 转成 m4a（ALAC 无损，失败退
/// AAC 320k）再交给 AVPlayer。转码结果落缓存，同一首不重复转。
public enum AudioTranscoder {
    /// 曲库扫描/导入认的全部音频扩展名。
    public static let supportedExtensions: Set<String> = [
        "mp3", "mp2", "mp1", "m4a", "m4b", "m4r", "aac", "flac", "wav",
        "wave", "aiff", "aif", "aifc", "alac", "caf", "ogg", "oga", "ogx",
        "opus", "spx", "ape", "wma", "asf", "dsf", "dff", "wv", "tta",
        "mpc", "mp+", "mpp", "shn", "tak", "ofr", "ofs", "ac3", "eac3",
        "dts", "amr", "awb", "ra", "ram", "au", "snd", "voc", "vox",
        "mka", "mkv", "webm", "mp4", "3gp", "3ga", "aa", "aax", "at3",
        "at9", "oma", "mpc", "flac", "oga", "w64", "rf64", "bwf", "caf"
    ]

    /// AVPlayer 大概率解不了、直接走转码的扩展名。其余先直放，
    /// 失败再转码兜底（容器里装了怪编码也救得回来）。
    public static let needsTranscodeExtensions: Set<String> = [
        "ogg", "oga", "ogx", "opus", "spx", "ape", "wma", "asf", "dsf",
        "dff", "wv", "tta", "mpc", "mp+", "mpp", "shn", "tak", "ofr",
        "ofs", "ac3", "eac3", "dts", "amr", "awb", "ra", "ram", "voc",
        "vox", "mka", "mkv", "webm", "3ga", "aa", "aax", "at3", "at9",
        "oma", "w64", "rf64"
    ]

    public static func needsTranscode(url: URL) -> Bool {
        needsTranscodeExtensions.contains(url.pathExtension.lowercased())
    }

    private static var cacheDirectory: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory,
                                              in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("EchoNestTranscoded",
                                             isDirectory: true)
    }

    private static func cacheKey(url: URL) -> String {
        var raw = url.absoluteString
        if url.isFileURL {
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            let mtime = (attrs?[.modificationDate] as? Date)?
                .timeIntervalSince1970 ?? 0
            raw += "|\(size)|\(mtime)"
        } else if var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            // 直链签名参数会过期，key 只认主机+路径，同一首歌命中缓存。
            comps.query = nil
            comps.fragment = nil
            raw = comps.string ?? raw
        }
        #if canImport(CryptoKit)
        return SHA256.hash(data: Data(raw.utf8))
            .map { String(format: "%02x", $0) }.joined()
        #else
        return String(abs(raw.hashValue), radix: 16)
        #endif
    }

    /// 转成可播的本地 m4a。远程文件先带 headers 下载落盘再转。
    public static func transcode(url: URL,
                                 headers: [String: String]) async throws -> URL {
        #if canImport(ffmpegkit)
        let dir = cacheDirectory
        try FileManager.default.createDirectory(at: dir,
                                                withIntermediateDirectories: true)
        let output = dir.appendingPathComponent(cacheKey(url: url) + ".m4a")
        if let size = (try? FileManager.default.attributesOfItem(
            atPath: output.path))?[.size] as? NSNumber, size.int64Value > 0 {
            return output
        }

        var input = url
        var downloaded: URL?
        if !url.isFileURL {
            var request = URLRequest(url: url)
            for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
            let (temp, response) = try await URLSession.shared.download(for: request)
            if let http = response as? HTTPURLResponse,
               !(200..<300).contains(http.statusCode) {
                try? FileManager.default.removeItem(at: temp)
                throw MusicSourceError.httpStatus(http.statusCode)
            }
            let ext = url.pathExtension.isEmpty ? "audio" : url.pathExtension
            let staged = dir.appendingPathComponent(
                "in-\(UUID().uuidString).\(ext)")
            try FileManager.default.moveItem(at: temp, to: staged)
            input = staged
            downloaded = staged
        }
        defer { if let downloaded { try? FileManager.default.removeItem(at: downloaded) } }

        let staging = dir.appendingPathComponent("out-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: staging) }
        // 先 ALAC 无损（保留原音质）；采样率/声道怪异转不了再退 AAC 320k。
        let attempts: [[String]] = [
            ["-y", "-i", input.path, "-vn", "-map", "0:a:0",
             "-c:a", "alac", "-movflags", "+faststart", staging.path],
            ["-y", "-i", input.path, "-vn", "-map", "0:a:0",
             "-c:a", "aac", "-b:a", "320k", "-ar", "48000",
             "-movflags", "+faststart", staging.path]
        ]
        for args in attempts {
            try Task.checkCancellation()
            let ok = await Task.detached(priority: .userInitiated) {
                let session = FFmpegKit.executeWithArguments(args)
                return ReturnCode.isSuccess(session.getReturnCode())
            }.value
            if ok,
               let size = (try? FileManager.default.attributesOfItem(
                   atPath: staging.path))?[.size] as? NSNumber,
               size.int64Value > 0 {
                try? FileManager.default.removeItem(at: output)
                try FileManager.default.moveItem(at: staging, to: output)
                trimCache()
                return output
            }
            try? FileManager.default.removeItem(at: staging)
        }
        throw MusicSourceError.unsupportedFormat(
            url.pathExtension.isEmpty ? "未知" : url.pathExtension.lowercased())
        #else
        throw MusicSourceError.unsupportedFormat(url.pathExtension.lowercased())
        #endif
    }

    /// 转码缓存上限 1GB，按修改时间从旧删。
    private static func trimCache() {
        let dir = cacheDirectory
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        var files: [(URL, Int64, Date)] = names.compactMap { name in
            guard name.hasSuffix(".m4a") else { return nil }
            let url = dir.appendingPathComponent(name)
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            let date = (attrs?[.modificationDate] as? Date) ?? .distantPast
            return (url, size, date)
        }.sorted { $0.2 < $1.2 }
        var total = files.reduce(Int64(0)) { $0 + $1.1 }
        while total > 1024 * 1024 * 1024, let first = files.first {
            try? FileManager.default.removeItem(at: first.0)
            total -= first.1
            files.removeFirst()
        }
    }
}
