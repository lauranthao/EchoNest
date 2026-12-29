import Foundation

/// One timed lyric line. Times are seconds from the start of the track.
public struct LyricLine: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(time)-\(text)" }
    public let time: Double
    public let text: String

    public init(time: Double, text: String) {
        self.time = time
        self.text = text
    }
}

/// Parsed LRC document: metadata tags plus time-sorted lines.
public struct Lyrics: Codable, Equatable, Sendable {
    public let title: String?
    public let artist: String?
    public let album: String?
    /// Value of the `[offset:]` tag in milliseconds, 0 when absent.
    /// Positive offset shifts lyrics earlier, per the LRC convention.
    public let offsetMilliseconds: Int
    public let lines: [LyricLine]
    /// 歌词原文（LRC / YRC / QRC / TTML 等），逐字渲染解析用；
    /// 结构化来源只有行数据时为 nil。旧存档没有这个字段。
    public let rawText: String?
    /// 歌词源自带译文原文（LRC 时间轴，如网易云 tlyric / QQ trans）。
    public let translatedRawText: String?
    /// true 才有真实时间轴（可高亮/点行 seek）；无时间戳的纯文本歌词
    /// isSynced=false，只静态展示，不伪造时间。
    public let isSynced: Bool

    public init(
        title: String? = nil,
        artist: String? = nil,
        album: String? = nil,
        offsetMilliseconds: Int = 0,
        lines: [LyricLine] = [],
        isSynced: Bool = true,
        rawText: String? = nil,
        translatedRawText: String? = nil
    ) {
        self.title = title
        self.artist = artist
        self.album = album
        self.offsetMilliseconds = offsetMilliseconds
        self.isSynced = isSynced
        self.rawText = rawText
        self.translatedRawText = translatedRawText
        // 同一时间戳的行（如原文+译文/多人对唱）保持文件里的先后顺序：
        // Swift 的 sort 不保证稳定，用原始下标做二次键。
        self.lines = isSynced
            ? lines.enumerated()
                .sorted { $0.element.time != $1.element.time
                    ? $0.element.time < $1.element.time
                    : $0.offset < $1.offset }
                .map(\.element)
            : lines
    }

    /// 补上原文（解析入口统一走这里，逐字时间不丢）。
    public func withRawText(_ text: String) -> Lyrics {
        Lyrics(title: title, artist: artist, album: album,
               offsetMilliseconds: offsetMilliseconds, lines: lines,
               isSynced: isSynced, rawText: text,
               translatedRawText: translatedRawText)
    }

    public func withTranslatedRawText(_ text: String?) -> Lyrics {
        Lyrics(title: title, artist: artist, album: album,
               offsetMilliseconds: offsetMilliseconds, lines: lines,
               isSynced: isSynced, rawText: rawText,
               translatedRawText: text)
    }

    private enum CodingKeys: String, CodingKey {
        case title, artist, album, offsetMilliseconds, lines, isSynced, rawText, translatedRawText
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        artist = try c.decodeIfPresent(String.self, forKey: .artist)
        album = try c.decodeIfPresent(String.self, forKey: .album)
        offsetMilliseconds = try c.decodeIfPresent(Int.self, forKey: .offsetMilliseconds) ?? 0
        lines = try c.decodeIfPresent([LyricLine].self, forKey: .lines) ?? []
        // 旧数据没有 isSynced：当时存的都是带时间戳的解析结果，按同步处理。
        isSynced = try c.decodeIfPresent(Bool.self, forKey: .isSynced) ?? true
        rawText = try c.decodeIfPresent(String.self, forKey: .rawText)
        translatedRawText = try c.decodeIfPresent(
            String.self, forKey: .translatedRawText)
    }

    /// 无时间戳纯文本歌词：静态展示用，行时间一律 0，不伪造时间轴。
    public static func plainText(_ text: String) -> Lyrics? {
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { LyricLine(time: 0, text: $0) }
        return lines.isEmpty ? nil : Lyrics(lines: lines, isSynced: false, rawText: text)
    }

    /// 先按 LRC 解析；没有时间戳就退回纯文本静态歌词。
    /// 原文一律保留：YRC / QRC / TTML 等逐字格式在这里看是
    /// 无时间戳文本，逐字解析在渲染层拿原文做，不在这里丢。
    public static func parseSyncedOrPlain(_ text: String) -> Lyrics? {
        let parsed = LyricsParser.parse(text)
        if !parsed.isEmpty { return parsed.withRawText(text) }
        return plainText(text)
    }

    public var isEmpty: Bool { lines.isEmpty }

    /// Index of the line active at `time`, or nil before the first line.
    public func activeLineIndex(at time: Double) -> Int? {
        guard isSynced, let first = lines.first, time >= first.time else { return nil }
        var low = 0
        var high = lines.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lines[mid].time <= time {
                low = mid
            } else {
                high = mid - 1
            }
        }
        return low
    }

    public func activeLine(at time: Double) -> LyricLine? {
        activeLineIndex(at: time).map { lines[$0] }
    }
}

public enum LyricsParser {
    /// Parses LRC text. Supports multiple timestamps per line
    /// (`[00:10.00][01:20.00]text`), metadata tags (`ti`/`ar`/`al`),
    /// `[offset:±ms]`, and timestamps with or without fractional seconds
    /// (`[mm:ss]`, `[mm:ss.xx]`, `[mm:ss.xxx]`, `[hh:mm:ss.xx]`).
    /// Lines without a valid timestamp are ignored. Empty timed lines are
    /// kept, since they mark instrumental breaks.
    public static func parse(_ text: String) -> Lyrics {
        var title: String?
        var artist: String?
        var album: String?
        var offsetMilliseconds = 0
        var rawLines: [(time: Double, text: String)] = []

        for rawLine in text.components(separatedBy: .newlines) {
            var rest = Substring(rawLine.trimmingCharacters(in: .whitespaces))
            var times: [Double] = []

            while rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
                let tag = rest[rest.index(after: rest.startIndex)..<close]
                if let time = parseTimestamp(tag) {
                    times.append(time)
                } else if let colon = tag.firstIndex(of: ":") {
                    let key = tag[..<colon].lowercased()
                    let value = tag[tag.index(after: colon)...]
                        .trimmingCharacters(in: .whitespaces)
                    switch key {
                    case "ti": title = value
                    case "ar": artist = value
                    case "al": album = value
                    case "offset": offsetMilliseconds = Int(value) ?? 0
                    default: break
                    }
                }
                rest = rest[rest.index(after: close)...]
            }

            guard !times.isEmpty else { continue }
            let lyricText = rest.trimmingCharacters(in: .whitespaces)
            for time in times {
                rawLines.append((time: time, text: lyricText))
            }
        }

        let shift = Double(offsetMilliseconds) / 1000.0
        let lines = rawLines.map {
            LyricLine(time: max(0, $0.time - shift), text: $0.text)
        }
        return Lyrics(
            title: title,
            artist: artist,
            album: album,
            offsetMilliseconds: offsetMilliseconds,
            lines: lines
        )
    }

    /// Parses `mm:ss`, `mm:ss.xx`, `mm:ss.xxx` or `hh:mm:ss.xx`.
    /// Returns nil for anything else, including metadata tags.
    static func parseTimestamp(_ tag: Substring) -> Double? {
        // 容忍标签里的空格（`[ 00:12.00 ]`）；所有段都必须是数字，
        // `[length:03:45]` 这类元数据标签因首段不是数字而不会被当成时间戳。
        let parts = tag.trimmingCharacters(in: .whitespaces)
            .split(separator: ":", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2 || parts.count == 3 else { return nil }

        var total = 0.0
        for (index, part) in parts.enumerated() {
            let isLast = index == parts.count - 1
            if isLast {
                guard !part.isEmpty, part.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }),
                      let seconds = Double(part), seconds.isFinite,
                      seconds >= 0, seconds < 60 else { return nil }
                total += seconds
            } else {
                guard !part.isEmpty, part.allSatisfy(\.isASCII), part.allSatisfy(\.isNumber),
                      let value = Int(part), value >= 0 else { return nil }
                total = total * 60 + Double(value) * 60
            }
        }
        return total
    }
}

public enum LyricsLoader {
    /// 同名侧车歌词扩展名（逐字格式也在内，内容自带格式标记）。
    public static let sidecarExtensions = [
        "lrc", "yrc", "qrc", "ttml", "lys", "lyl", "lqe", "txt"
    ]

    /// URL of the sidecar `.lrc` file sitting next to a local audio file.
    public static func sidecarURL(forAudioURL audioURL: URL) -> URL {
        audioURL.deletingPathExtension().appendingPathExtension("lrc")
    }

    /// 已存在的同名侧车歌词文件（按扩展名顺序找第一个）。
    public static func existingSidecarURL(forAudioURL audioURL: URL) -> URL? {
        for ext in sidecarExtensions {
            let url = audioURL.deletingPathExtension()
                .appendingPathExtension(ext)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    /// Loads and parses the sidecar lyrics for a local audio file.
    /// Returns nil when no sidecar exists or it cannot be read as text.
    /// UTF-8 is tried first, then UTF-16, then GB18030 for legacy files.
    public static func loadSidecar(forAudioURL audioURL: URL) -> Lyrics? {
        guard let url = existingSidecarURL(forAudioURL: audioURL),
              let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        let encodings: [String.Encoding] = [
            .utf8,
            .utf16,
            String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            ))
        ]
        for encoding in encodings {
            if let text = String(data: data, encoding: encoding),
               let lyrics = Lyrics.parseSyncedOrPlain(text) {
                return lyrics
            }
        }
        return nil
    }
}
