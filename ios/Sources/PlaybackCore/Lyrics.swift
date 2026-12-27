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

    public init(
        title: String? = nil,
        artist: String? = nil,
        album: String? = nil,
        offsetMilliseconds: Int = 0,
        lines: [LyricLine] = []
    ) {
        self.title = title
        self.artist = artist
        self.album = album
        self.offsetMilliseconds = offsetMilliseconds
        self.lines = lines.sorted { $0.time < $1.time }
    }

    public var isEmpty: Bool { lines.isEmpty }

    /// Index of the line active at `time`, or nil before the first line.
    public func activeLineIndex(at time: Double) -> Int? {
        guard let first = lines.first, time >= first.time else { return nil }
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
        let parts = tag.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return nil }

        var total = 0.0
        for (index, part) in parts.enumerated() {
            let isLast = index == parts.count - 1
            if isLast {
                guard let seconds = Double(part), seconds >= 0, seconds < 60 else { return nil }
                total += seconds
            } else {
                guard let value = Int(part), value >= 0 else { return nil }
                total = total * 60 + Double(value) * 60
            }
        }
        return total
    }
}

public enum LyricsLoader {
    /// URL of the sidecar `.lrc` file sitting next to a local audio file.
    public static func sidecarURL(forAudioURL audioURL: URL) -> URL {
        audioURL.deletingPathExtension().appendingPathExtension("lrc")
    }

    /// Loads and parses the sidecar `.lrc` for a local audio file.
    /// Returns nil when no sidecar exists or it cannot be read as text.
    /// UTF-8 is tried first, then UTF-16, then GB18030 for legacy files.
    public static func loadSidecar(forAudioURL audioURL: URL) -> Lyrics? {
        let url = sidecarURL(forAudioURL: audioURL)
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        let encodings: [String.Encoding] = [
            .utf8,
            .utf16,
            String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            ))
        ]
        for encoding in encodings {
            if let text = String(data: data, encoding: encoding) {
                let lyrics = LyricsParser.parse(text)
                if !lyrics.isEmpty { return lyrics }
            }
        }
        return nil
    }
}
