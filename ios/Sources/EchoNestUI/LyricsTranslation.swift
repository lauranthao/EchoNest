import Foundation
import PlaybackCore

/// 歌词逐行翻译：自动识别语言，外文译简体中文、中文译英文。
/// 免费接口多路兜底：Google 翻译免费端点（gtx）→ MyMemory →
/// Argos（LibreTranslate 公开实例）。全部失败就返回空，不报错、
/// 不挡原文。结果按歌词指纹落盘缓存，重复行只译一次。
enum LyricsTranslator {
    /// 源自带译文（网易云 tlyric / QQ trans 的 LRC）按时间戳对行，
    /// 优先于机器翻译。返回 原文行 -> 译文。
    static func nativeMap(for lyrics: Lyrics) -> [String: String] {
        guard let raw = lyrics.translatedRawText, !raw.isEmpty else {
            return [:]
        }
        let translated = LyricsParser.parse(raw).lines
            .filter { !$0.text.trimmingCharacters(
                in: .whitespaces).isEmpty }
        guard !translated.isEmpty else { return [:] }
        var map: [String: String] = [:]
        for line in lyrics.lines {
            let key = line.text.trimmingCharacters(
                in: .whitespacesAndNewlines)
            guard !key.isEmpty, map[key] == nil else { continue }
            // 最近时间戳（≤2 秒）对行；译文行时间常与原文差几百毫秒。
            var best: (diff: Double, text: String)?
            for candidate in translated {
                let diff = abs(candidate.time - line.time)
                if diff <= 2, best == nil || diff < best!.diff {
                    best = (diff, candidate.text)
                }
            }
            if let best {
                let text = best.text.trimmingCharacters(
                    in: .whitespacesAndNewlines)
                if !text.isEmpty, text != key { map[key] = text }
            }
        }
        return map
    }

    /// 这批歌词是否需要翻译（外文为主）。
    static func needsTranslation(lines: [String]) -> Bool {
        let target = targetLanguage(for: lines)
        return lines.contains { needsTranslation($0, target: target) }
    }

    /// 返回 原文行 -> 译文。已是目标语言的行、空行、纯符号行不进表。
    /// 分块并行、多路竞速，译出一块就回调一块，不等全部；
    /// 旧版逐行串行兜底，一路不通每行等满超时，整首永远出不来。
    static func translate(
        lines: [String],
        onPartial: (@Sendable ([String: String]) -> Void)? = nil
    ) async -> [String: String] {
        let unique = Array(Set(lines.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        })).filter { !$0.isEmpty }
        guard !unique.isEmpty else { return [:] }
        let target = targetLanguage(for: unique)
        let source = sourceLanguage(for: unique)
        let wanted = unique.filter { needsTranslation($0, target: target) }
        guard !wanted.isEmpty else { return [:] }

        let cacheKey = fingerprint(wanted, target: target)
        if let cached = loadCache(cacheKey), !cached.isEmpty {
            return cached
        }

        // 按原文顺序分块（每块约 10 行），4 块并行。
        var chunks: [[String]] = []
        var current: [String] = []
        var length = 0
        for line in lines {
            let trimmed = line.trimmingCharacters(
                in: .whitespacesAndNewlines)
            guard wanted.contains(trimmed), !current.contains(trimmed)
            else { continue }
            if current.count >= 10 || length + trimmed.count > 900 {
                chunks.append(current); current = []; length = 0
            }
            current.append(trimmed); length += trimmed.count + 1
        }
        if !current.isEmpty { chunks.append(current) }

        var result: [String: String] = [:]
        await withTaskGroup(of: [String: String].self) { group in
            var index = 0
            func addNext() {
                guard index < chunks.count else { return }
                let chunk = chunks[index]; index += 1
                group.addTask {
                    await translateChunk(chunk, source: source,
                                         target: target)
                }
            }
            for _ in 0..<min(4, chunks.count) { addNext() }
            while let partial = await group.next() {
                if Task.isCancelled { group.cancelAll(); break }
                for (key, value) in partial { result[key] = value }
                if !partial.isEmpty { onPartial?(result) }
                addNext()
            }
        }
        result = result.filter {
            !$0.value.isEmpty
                && $0.value.caseInsensitiveCompare($0.key) != .orderedSame
        }
        if !result.isEmpty { saveCache(cacheKey, result) }
        return result
    }

    /// 一块多路竞速：Google 批量 / Argos 批量先到先得，
    /// 都不行再逐行并行补（MyMemory / Google 单行）。
    private static func translateChunk(
        _ chunk: [String], source: String, target: String
    ) async -> [String: String] {
        let batch = await withTaskGroup(
            of: [String: String]?.self) { group in
            group.addTask {
                await googleTranslate(chunk, target: target)
            }
            group.addTask {
                await argosBatch(chunk, source: source, target: target)
            }
            var best: [String: String] = [:]
            while let candidate = await group.next() {
                if let candidate, candidate.count > best.count {
                    best = candidate
                }
                if best.count >= chunk.count { group.cancelAll(); break }
            }
            return best
        }
        var result = batch
        let missing = chunk.filter { result[$0] == nil }
        if !missing.isEmpty, !Task.isCancelled {
            await withTaskGroup(of: (String, String?).self) { group in
                for line in missing {
                    group.addTask {
                        if let text = await myMemoryTranslate(
                            line, source: source, target: target) {
                            return (line, text)
                        }
                        return (line, await googleRequest(
                            line, target: target))
                    }
                }
                for await (line, text) in group {
                    if let text {
                        let trimmed = text.trimmingCharacters(
                            in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { result[line] = trimmed }
                    }
                }
            }
        }
        return result
    }

    /// Argos 批量（LibreTranslate q 传数组）。
    private static func argosBatch(_ lines: [String], source: String,
                                   target: String) async -> [String: String]? {
        guard let url = URL(
            string: "https://translate.argosopentech.com/translate")
        else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json",
                         forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "q": lines,
            "source": source == "zh-CN" ? "zh" : source,
            "target": target == "zh-CN" ? "zh" : target,
            "format": "text"
        ]
        request.httpBody = try? JSONSerialization.data(
            withJSONObject: body)
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any],
              let texts = root["translatedText"] as? [String],
              texts.count == lines.count else { return nil }
        var result: [String: String] = [:]
        for (line, text) in zip(lines, texts) {
            let trimmed = text.trimmingCharacters(
                in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { result[line] = trimmed }
        }
        return result.isEmpty ? nil : result
    }

    // MARK: 语言判断（按文字系统计数，不靠接口）

    private struct ScriptCounts {
        var han = 0, kana = 0, hangul = 0, latin = 0, other = 0
    }

    private static func counts(_ lines: [String]) -> ScriptCounts {
        var c = ScriptCounts()
        for scalar in lines.joined().unicodeScalars {
            switch scalar.value {
            case 0x4E00...0x9FFF, 0x3400...0x4DBF: c.han += 1
            case 0x3040...0x30FF: c.kana += 1
            case 0xAC00...0xD7AF: c.hangul += 1
            case 0x41...0x5A, 0x61...0x7A, 0xC0...0x24F: c.latin += 1
            default:
                if scalar.properties.isAlphabetic { c.other += 1 }
            }
        }
        return c
    }

    /// 中文歌（汉字为主且无假名/谚文）译英文，其余译简体中文。
    private static func targetLanguage(for lines: [String]) -> String {
        let c = counts(lines)
        let isChinese = c.han > 0 && c.kana == 0 && c.hangul == 0
            && c.han >= c.latin
        return isChinese ? "en" : "zh-CN"
    }

    private static func sourceLanguage(for lines: [String]) -> String {
        let c = counts(lines)
        if c.kana > 0 { return "ja" }
        if c.hangul > 0 { return "ko" }
        if c.han > 0 && c.han >= c.latin { return "zh-CN" }
        return "auto"
    }

    private static func needsTranslation(_ line: String,
                                         target: String) -> Bool {
        let c = counts([line])
        guard c.han + c.kana + c.hangul + c.latin + c.other > 0
        else { return false }
        if target == "zh-CN" {
            // 已是中文的行（汉字且无假名/谚文）不用译。
            return !(c.han > 0 && c.kana == 0 && c.hangul == 0)
        }
        // 译英文：纯拉丁行不用译。
        return c.han + c.kana + c.hangul + c.other > 0
    }

    // MARK: Google 翻译免费端点（gtx）

    private static func googleTranslate(_ lines: [String],
                                        target: String) async -> [String: String] {
        var result: [String: String] = [:]
        var chunk: [String] = []
        var chunkLength = 0
        func flush() async {
            guard !chunk.isEmpty else { return }
            let batch = chunk
            chunk = []
            chunkLength = 0
            if let translated = await googleRequest(
                batch.joined(separator: "\n"), target: target) {
                let parts = translated.components(separatedBy: "\n")
                if parts.count == batch.count {
                    for (line, text) in zip(batch, parts) {
                        let trimmed = text.trimmingCharacters(
                            in: .whitespaces)
                        if !trimmed.isEmpty { result[line] = trimmed }
                    }
                    return
                }
            }
            // 批量行数对不上或失败：逐行再试。
            for line in batch {
                if Task.isCancelled { return }
                if let text = await googleRequest(line, target: target) {
                    let trimmed = text.trimmingCharacters(
                        in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { result[line] = trimmed }
                }
            }
        }
        for line in lines {
            if chunkLength + line.count > 1200, !chunk.isEmpty {
                await flush()
            }
            chunk.append(line)
            chunkLength += line.count + 1
        }
        await flush()
        return result
    }

    private static func googleRequest(_ text: String,
                                      target: String) async -> String? {
        var components = URLComponents(
            string: "https://translate.googleapis.com/translate_a/single")
        components?.queryItems = [
            URLQueryItem(name: "client", value: "gtx"),
            URLQueryItem(name: "sl", value: "auto"),
            URLQueryItem(name: "tl", value: target),
            URLQueryItem(name: "dt", value: "t"),
            URLQueryItem(name: "q", value: text)
        ]
        guard let url = components?.url else { return nil }
        // 主机被挡时换 translate.google.com 同接口再试。
        for candidate in [url, URL(string: url.absoluteString
            .replacingOccurrences(of: "translate.googleapis.com",
                                  with: "translate.google.com"))!]
        {
            if let text = await googleFetch(candidate) { return text }
        }
        return nil
    }

    private static func googleFetch(_ url: URL) async -> String? {
        guard let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data)
                as? [Any],
              let segments = root.first as? [Any] else { return nil }
        var joined = ""
        for segment in segments {
            if let parts = segment as? [Any],
               let piece = parts.first as? String {
                joined += piece
            }
        }
        return joined.isEmpty ? nil : joined
    }

    // MARK: MyMemory 免费接口

    private static func myMemoryTranslate(_ line: String, source: String,
                                          target: String) async -> String? {
        var components = URLComponents(
            string: "https://api.mymemory.translated.net/get")
        components?.queryItems = [
            URLQueryItem(name: "q", value: String(line.prefix(480))),
            URLQueryItem(name: "langpair",
                         value: "\(source)|\(target)")
        ]
        guard let url = components?.url,
              let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any],
              let responseData = root["responseData"] as? [String: Any],
              let text = responseData["translatedText"] as? String,
              !text.contains("MYMEMORY WARNING"),
              !text.contains("INVALID") else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: Argos / LibreTranslate 公开实例

    private static func argosTranslate(_ line: String, source: String,
                                       target: String) async -> String? {
        guard let url = URL(
            string: "https://translate.argosopentech.com/translate")
        else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json",
                         forHTTPHeaderField: "Content-Type")
        let body: [String: String] = [
            "q": line,
            "source": source == "zh-CN" ? "zh" : source,
            "target": target == "zh-CN" ? "zh" : target,
            "format": "text"
        ]
        request.httpBody = try? JSONSerialization.data(
            withJSONObject: body)
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any],
              let text = root["translatedText"] as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        return URLSession(configuration: config)
    }()

    // MARK: 落盘缓存

    private static func fingerprint(_ lines: [String],
                                    target: String) -> String {
        var hash: UInt64 = 1469598103934665603
        for byte in (target + "\n" + lines.sorted().joined(separator: "\n"))
            .utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return String(hash, radix: 16)
    }

    private static func cacheURL(_ key: String) -> URL? {
        guard let caches = FileManager.default.urls(
            for: .cachesDirectory, in: .userDomainMask).first
        else { return nil }
        let dir = caches.appendingPathComponent(
            "lyrics-translation", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("\(key).json")
    }

    private static func loadCache(_ key: String) -> [String: String]? {
        guard let url = cacheURL(key),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode([String: String].self, from: data)
    }

    private static func saveCache(_ key: String, _ map: [String: String]) {
        guard let url = cacheURL(key),
              let data = try? JSONEncoder().encode(map) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
