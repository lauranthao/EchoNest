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

    /// 文件头嗅探结果：远程直链常无扩展名（服务器/云盘取流接口），
    /// 只看扩展名会误判「未知格式」；真实格式以文件头为准。
    private struct Sniff {
        var ext: String = "audio"
        var formatName: String = "未知"
        /// 系统播放器能直放的扩展名（下载后改对扩展名即可播，不必转码）。
        var playableExt: String?
        /// FFmpeg 强制输入格式名（文件头残缺时兜底）。
        var forcedFormat: String?
        /// 不是音频（错误页/加密文件等）时的人话原因。
        var problem: String?
        /// problem 是否源于直链过期/登录失效（错误页）：是则抛
        /// staleStream，协调器刷新凭证重取直链；加密文件等重试无用。
        var problemIsStale: Bool = false
    }

    private static func sniff(_ data: Data, contentType: String?,
                              suggestedFilename: String?) -> Sniff {
        let b = [UInt8](data.prefix(4096))
        func has(_ bytes: [UInt8], at offset: Int = 0) -> Bool {
            guard b.count >= offset + bytes.count else { return false }
            return Array(b[offset..<(offset + bytes.count)]) == bytes
        }
        func ascii(_ text: String, at offset: Int = 0) -> Bool {
            has(Array(text.utf8), at: offset)
        }
        let headText = String(decoding: data.prefix(512), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // 错误页：登录失效/直链过期时服务器常回 200 + 网页或 JSON。
        if headText.hasPrefix("<!doctype") || headText.hasPrefix("<html")
            || headText.hasPrefix("<?xml") || headText.hasPrefix("{")
            || headText.hasPrefix("[") {
            return Sniff(problem: "服务器返回的不是音频文件，像是登录失效或直链过期", problemIsStale: true)
        }
        if headText.hasPrefix("#extm3u") {
            return Sniff(ext: "m3u8", formatName: "HLS", forcedFormat: "hls")
        }
        if ascii("fLaC") { return Sniff(ext: "flac", formatName: "FLAC", playableExt: "flac", forcedFormat: "flac") }
        if ascii("OggS") {
            // Ogg 容器里可能是 Vorbis/Opus/FLAC，看前段标记。
            let text = String(decoding: data.prefix(4096), as: UTF8.self)
            if text.contains("OpusHead") {
                return Sniff(ext: "opus", formatName: "Opus", forcedFormat: "ogg")
            }
            return Sniff(ext: "ogg", formatName: "Ogg", forcedFormat: "ogg")
        }
        if ascii("ID3") || (b.count > 1 && b[0] == 0xFF && (b[1] & 0xE0) == 0xE0) {
            // MP3 帧同步与 ADTS 都是 0xFFF 开头，layer 位区分。
            if b.count > 1, (b[1] & 0x06) == 0 {
                return Sniff(ext: "aac", formatName: "AAC", playableExt: "aac", forcedFormat: "aac")
            }
            return Sniff(ext: "mp3", formatName: "MP3", playableExt: "mp3", forcedFormat: "mp3")
        }
        if ascii("RIFF") && ascii("WAVE", at: 8) {
            return Sniff(ext: "wav", formatName: "WAV", playableExt: "wav", forcedFormat: "wav")
        }
        if ascii("FORM") && (ascii("AIFF", at: 8) || ascii("AIFC", at: 8)) {
            return Sniff(ext: "aiff", formatName: "AIFF", playableExt: "aiff", forcedFormat: "aiff")
        }
        if b.count > 12, ascii("ftyp", at: 4) {
            let brand = String(decoding: data[8..<min(12, data.count)], as: UTF8.self)
            if brand.hasPrefix("M4") || brand.hasPrefix("mp4")
                || brand.hasPrefix("isom") || brand.hasPrefix("iso") {
                return Sniff(ext: "m4a", formatName: "M4A", playableExt: "m4a", forcedFormat: "mov")
            }
            return Sniff(ext: "mp4", formatName: "MP4", forcedFormat: "mov")
        }
        if ascii("MAC ") { return Sniff(ext: "ape", formatName: "APE", forcedFormat: "ape") }
        if has([0x30, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11]) {
            return Sniff(ext: "wma", formatName: "WMA", forcedFormat: "asf")
        }
        if ascii("DSD ") || ascii("FRM8") {
            return Sniff(ext: "dsf", formatName: "DSD", forcedFormat: "dsf")
        }
        if ascii("wvpk") { return Sniff(ext: "wv", formatName: "WavPack", forcedFormat: "wv") }
        if ascii("TTA1") { return Sniff(ext: "tta", formatName: "TTA", forcedFormat: "tta") }
        if ascii("MPCK") || ascii("MP+") {
            return Sniff(ext: "mpc", formatName: "Musepack", forcedFormat: "mpc")
        }
        if ascii("#!AMR") { return Sniff(ext: "amr", formatName: "AMR", forcedFormat: "amr") }
        if ascii("caff") { return Sniff(ext: "caf", formatName: "CAF", playableExt: "caf", forcedFormat: "caf") }
        if has([0x0B, 0x77]) { return Sniff(ext: "ac3", formatName: "AC-3", forcedFormat: "ac3") }
        if ascii("CTENFDAM") {
            return Sniff(ext: "ncm", formatName: "NCM",
                         problem: "这个文件是加密格式（NCM），解不开。在云盘里换一份普通音频文件（mp3/flac/m4a）再试")
        }
        // 文件头认不出时退到 Content-Type / 下载文件名扩展名。
        if let name = suggestedFilename {
            let ext = (name as NSString).pathExtension.lowercased()
            if supportedExtensions.contains(ext) {
                let playable = ["mp3", "m4a", "aac", "flac", "wav", "aiff", "caf"]
                    .contains(ext) ? ext : nil
                return Sniff(ext: ext, formatName: ext.uppercased(),
                             playableExt: playable)
            }
        }
        if let type = contentType?.lowercased() {
            let map: [(String, String, String?)] = [
                ("audio/mpeg", "mp3", "mp3"), ("audio/mp4", "m4a", "m4a"),
                ("audio/x-m4a", "m4a", "m4a"), ("audio/aac", "aac", "aac"),
                ("audio/flac", "flac", "flac"), ("audio/x-flac", "flac", "flac"),
                ("audio/wav", "wav", "wav"), ("audio/x-wav", "wav", "wav"),
                ("audio/ogg", "ogg", nil), ("audio/opus", "opus", nil),
                ("audio/x-ape", "ape", nil), ("audio/x-ms-wma", "wma", nil),
            ]
            for (mime, ext, playable) in map where type.contains(mime) {
                return Sniff(ext: ext, formatName: ext.uppercased(),
                             playableExt: playable)
            }
            if type.contains("text/html") || type.contains("application/json") {
                return Sniff(problem: "服务器返回的不是音频文件，像是登录失效或直链过期", problemIsStale: true)
            }
        }
        return Sniff()
    }

    private static func headData(of file: URL, limit: Int = 131072) -> Data {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return Data() }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: limit)) ?? Data()
    }

    private static func fileSize(_ file: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size]
            as? NSNumber)?.int64Value ?? 0
    }

    /// 转成可播的本地文件。远程文件先带 headers 下载落盘，嗅探真实
    /// 格式：能直放的改对扩展名直接播；解不了的多档 FFmpeg 转码。
    /// forceTranscode=true 时跳过直放（直放已失败过）。
    public static func transcode(url: URL, headers: [String: String],
                                 forceTranscode: Bool = false) async throws -> URL {
        #if canImport(ffmpegkit)
        let dir = cacheDirectory
        try FileManager.default.createDirectory(at: dir,
                                                withIntermediateDirectories: true)
        let key = cacheKey(url: url)
        let output = dir.appendingPathComponent(key + ".m4a")
        if fileSize(output) > 0 { return output }
        if !forceTranscode {
            for ext in ["mp3", "m4a", "aac", "flac", "wav", "aiff", "caf"] {
                let cached = dir.appendingPathComponent(key + "." + ext)
                if fileSize(cached) > 0 { return cached }
            }
        }

        var input = url
        var downloaded: URL?
        var sniffed = Sniff()
        if url.isFileURL {
            sniffed = sniff(headData(of: url), contentType: nil,
                            suggestedFilename: url.lastPathComponent)
        } else {
            // 下载，拿到错误页时换 Accept 头重试一次（有些云盘按
            // Accept 决定回音频还是网页）。
            var lastProblem: String?
            for attempt in 0..<2 {
                var request = URLRequest(url: url)
                request.cachePolicy = .reloadIgnoringLocalCacheData
                for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
                if attempt == 1 {
                    request.setValue("audio/*,*/*;q=0.8",
                                     forHTTPHeaderField: "Accept")
                }
                let (temp, response) = try await URLSession.shared.download(for: request)
                if let http = response as? HTTPURLResponse,
                   !(200..<300).contains(http.statusCode) {
                    try? FileManager.default.removeItem(at: temp)
                    throw MusicSourceError.httpStatus(http.statusCode)
                }
                let result = sniff(headData(of: temp),
                                   contentType: response.mimeType,
                                   suggestedFilename: response.suggestedFilename)
                if let problem = result.problem {
                    lastProblem = problem
                    try? FileManager.default.removeItem(at: temp)
                    continue
                }
                sniffed = result
                let ext = result.ext == "audio" && !url.pathExtension.isEmpty
                    ? url.pathExtension.lowercased() : result.ext
                let staged = dir.appendingPathComponent(
                    "in-\(UUID().uuidString).\(ext)")
                try FileManager.default.moveItem(at: temp, to: staged)
                input = staged
                downloaded = staged
                break
            }
            guard downloaded != nil else {
                throw MusicSourceError.staleStream(
                    lastProblem ?? "服务器返回的不是音频文件，像是登录失效或直链过期")
            }
        }
        defer { if let downloaded { try? FileManager.default.removeItem(at: downloaded) } }
        if let problem = sniffed.problem {
            if sniffed.problemIsStale {
                throw MusicSourceError.staleStream(problem)
            }
            throw MusicSourceError.playbackFailed(problem)
        }
        let inputSize = fileSize(input)
        if inputSize > 0, inputSize < 1024 {
            throw MusicSourceError.staleStream(
                "这首歌只下载到 \(inputSize) 字节，像是没下完整或直链已过期")
        }
        // 真实格式能直放：改对扩展名落缓存直接播（无扩展名直链
        // 之前就是栽在这里，被当未知格式）。
        if !forceTranscode, let playable = sniffed.playableExt {
            let direct = dir.appendingPathComponent(key + "." + playable)
            if fileSize(direct) == 0 {
                try? FileManager.default.removeItem(at: direct)
                try FileManager.default.copyItem(at: input, to: direct)
                trimCache()
            }
            return direct
        }

        // 多档转码：ALAC 无损 → AAC 立体声 48k → 不指定流映射 →
        // 强制输入格式 → 全流映射 → MP3。采样/声道/容器怪异逐档兜。
        let probe = ["-probesize", "50M", "-analyzeduration", "100M",
                     "-fflags", "+genpts+discardcorrupt",
                     "-err_detect", "ignore_err"]
        func args(_ extra: [String], out: URL) -> [String] {
            ["-y"] + probe + extra + [out.path]
        }
        var attempts: [(args: [String], ext: String)] = [
            (args(["-i", input.path, "-vn", "-map", "0:a:0",
                   "-c:a", "alac", "-movflags", "+faststart"],
                  out: dir.appendingPathComponent("out-\(UUID().uuidString).m4a")), "m4a"),
            (args(["-i", input.path, "-vn", "-map", "0:a:0",
                   "-af", "aresample=48000:async=1:first_pts=0", "-ac", "2",
                   "-c:a", "aac", "-b:a", "320k", "-movflags", "+faststart"],
                  out: dir.appendingPathComponent("out-\(UUID().uuidString).m4a")), "m4a"),
            (args(["-i", input.path, "-vn",
                   "-af", "aresample=44100:async=1:first_pts=0", "-ac", "2",
                   "-c:a", "aac", "-b:a", "256k", "-movflags", "+faststart"],
                  out: dir.appendingPathComponent("out-\(UUID().uuidString).m4a")), "m4a"),
        ]
        if let forced = sniffed.forcedFormat {
            attempts.append(
                (args(["-f", forced, "-i", input.path, "-vn", "-map", "0:a:0",
                       "-ac", "2", "-ar", "48000",
                       "-c:a", "aac", "-b:a", "320k", "-movflags", "+faststart"],
                      out: dir.appendingPathComponent("out-\(UUID().uuidString).m4a")), "m4a"))
        }
        attempts.append(
            (args(["-i", input.path, "-vn", "-map", "0",
                   "-ac", "2", "-ar", "48000",
                   "-c:a", "aac", "-b:a", "320k", "-movflags", "+faststart"],
                  out: dir.appendingPathComponent("out-\(UUID().uuidString).m4a")), "m4a"))
        attempts.append(
            (args(["-i", input.path, "-vn", "-map", "0:a:0",
                   "-ac", "2", "-ar", "44100",
                   "-c:a", "libmp3lame", "-b:a", "320k"],
                  out: dir.appendingPathComponent("out-\(UUID().uuidString).mp3")), "mp3"))
        // HLS 播放列表下载落盘后分片相对地址失效，让 FFmpeg 带
        // headers 直接拉原地址。
        if sniffed.ext == "m3u8", !url.isFileURL {
            var headerArgs: [String] = []
            if !headers.isEmpty {
                let joined = headers.map { "\($0.key): \($0.value)" }
                    .joined(separator: "\r\n") + "\r\n"
                headerArgs = ["-headers", joined]
            }
            attempts.insert(
                (args(headerArgs + ["-i", url.absoluteString, "-vn",
                                    "-map", "0:a:0", "-ac", "2", "-ar", "48000",
                                    "-c:a", "aac", "-b:a", "320k",
                                    "-movflags", "+faststart"],
                      out: dir.appendingPathComponent("out-\(UUID().uuidString).m4a")), "m4a"),
                at: 0)
        }

        var lastLog = ""
        for attempt in attempts {
            try Task.checkCancellation()
            let staging = URL(fileURLWithPath: attempt.args.last!)
            let result = await Task.detached(priority: .userInitiated) {
                let session = FFmpegKit.executeWithArguments(attempt.args)
                let ok = ReturnCode.isSuccess(session.getReturnCode())
                return (ok, ok ? "" : (session.getAllLogsAsString() ?? ""))
            }.value
            if result.0, fileSize(staging) > 0 {
                let final = dir.appendingPathComponent(key + "." + attempt.ext)
                try? FileManager.default.removeItem(at: final)
                try FileManager.default.moveItem(at: staging, to: final)
                trimCache()
                return final
            }
            if !result.1.isEmpty { lastLog = result.1 }
            try? FileManager.default.removeItem(at: staging)
        }
        let tail = lastLog.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("frame=")
                      && !$0.hasPrefix("size=") }
            .suffix(2).joined(separator: "；")
        let sizeText = inputSize > 0
            ? String(format: "%.1f MB", Double(inputSize) / 1_048_576) : "大小未知"
        throw MusicSourceError.playbackFailed(
            "这首歌识别为 \(sniffed.formatName)（\(sizeText)），已自动多档转码还是解不开。"
            + (tail.isEmpty ? "文件可能不完整或已损坏，检查云盘里这个文件，或换一首试试"
                            : "转码报错：\(tail)"))
        #else
        throw MusicSourceError.unsupportedFormat(url.pathExtension.lowercased())
        #endif
    }

    /// 转码缓存上限 1GB，按修改时间从旧删。
    private static func trimCache() {
        let dir = cacheDirectory
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        var files: [(URL, Int64, Date)] = names.compactMap { name in
            guard [".m4a", ".mp3", ".aac", ".flac", ".wav", ".aiff", ".caf"]
                .contains(where: name.hasSuffix) else { return nil }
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
