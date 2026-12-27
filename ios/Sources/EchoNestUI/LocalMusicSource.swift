import Foundation
import PlaybackCore
#if canImport(AVFoundation)
import AVFoundation
#endif

/// 本地文件来源：导入时复制到 App 沙盒，播放直接用文件 URL。
public actor LocalMusicSource: MusicSource {
    public nonisolated let id = "local"
    private var files: [String: URL] = [:]
    private var artworkCache: [String: Data] = [:]
    public private(set) var tracks: [Track] = []

    public init() {}

    public static var libraryDirectory: URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("ImportedMusic", isDirectory: true)
    }

    /// 扫描已导入目录（包含子文件夹），刷新曲目列表。
    /// 本地文件夹和服务器曲库共用同一套界面、搜索和播放队列。
    @discardableResult
    public func reload() async -> [Track] {
        let dir = Self.libraryDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var audio: [URL] = []
        if let enumerator = FileManager.default.enumerator(
            at: dir, includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]) {
            for case let url as URL in enumerator
            where Self.audioExtensions.contains(url.pathExtension.lowercased()) {
                audio.append(url)
            }
        }
        audio.sort { $0.path < $1.path }
        var loaded: [Track] = []
        files = [:]
        for url in audio {
            let relative = Self.relativePath(of: url, in: dir)
            let track = await Self.makeTrack(url: url, sourceTrackID: relative)
            files[track.sourceTrackID] = url
            loaded.append(track)
        }
        tracks = loaded
        return loaded
    }

    static func relativePath(of url: URL, in directory: URL) -> String {
        let base = directory.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        if path.hasPrefix(base + "/") { return String(path.dropFirst(base.count + 1)) }
        return url.lastPathComponent
    }

    /// 复制外部文件或整个文件夹进沙盒（保留文件夹结构），返回导入后的曲目。
    public func importFiles(_ urls: [URL]) async throws -> [Track] {
        let dir = Self.libraryDirectory
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { continue }
            if isDirectory.boolValue {
                let folderName = url.lastPathComponent
                if let enumerator = FileManager.default.enumerator(
                    at: url, includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]) {
                    for case let file as URL in enumerator {
                        let ext = file.pathExtension.lowercased()
                        guard Self.audioExtensions.contains(ext) || ext == "lrc" else { continue }
                        let relative = Self.relativePath(of: file, in: url)
                        let dest = dir.appendingPathComponent(folderName)
                            .appendingPathComponent(relative)
                        try Self.copyReplacing(file, to: dest)
                    }
                }
            } else {
                try Self.copyReplacing(url, to: dir.appendingPathComponent(url.lastPathComponent))
            }
        }
        return await reload()
    }

    private static func copyReplacing(_ source: URL, to dest: URL) throws {
        try FileManager.default.createDirectory(
            at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: dest.path) {
            try FileManager.default.removeItem(at: dest)
        }
        try FileManager.default.copyItem(at: source, to: dest)
    }

    /// 保存一首从服务器下载的歌到本地曲库（离线播放），同名自动编号不覆盖。
    public func saveDownloaded(_ data: Data, suggestedName: String) async throws -> [Track] {
        let dir = Self.libraryDirectory.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = suggestedName
            .components(separatedBy: CharacterSet(charactersIn: "/\\:"))
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let base = safe.isEmpty ? "download" : safe
        var dest = dir.appendingPathComponent(base)
        if dest.pathExtension.isEmpty { dest = dest.appendingPathExtension("mp3") }
        var counter = 2
        while FileManager.default.fileExists(atPath: dest.path) {
            let stem = (base as NSString).deletingPathExtension
            let ext = dest.pathExtension
            dest = dir.appendingPathComponent("\(stem) \(counter).\(ext)")
            counter += 1
        }
        try data.write(to: dest, options: .atomic)
        return await reload()
    }

    public func search(_ query: String) async throws -> [Track] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return tracks }
        return tracks.filter {
            $0.title.lowercased().contains(q) || $0.artist.lowercased().contains(q)
                || ($0.album?.lowercased().contains(q) ?? false)
        }
    }

    public func streamURL(for track: Track) async throws -> URL {
        guard track.sourceID == id, let url = files[track.sourceTrackID] else {
            throw MusicSourceError.unsupportedTrack
        }
        return url
    }

    public func lyrics(for track: Track) async -> Lyrics? {
        guard let url = files[track.sourceTrackID] else { return nil }
        return LyricsLoader.loadSidecar(forAudioURL: url)
    }

    /// Embedded cover image data, read once and cached.
    public func artworkData(for track: Track) async -> Data? {
        if let cached = artworkCache[track.sourceTrackID] { return cached }
        guard let url = files[track.sourceTrackID] else { return nil }
        #if canImport(AVFoundation)
        let asset = AVURLAsset(url: url)
        if let items = try? await asset.load(.commonMetadata) {
            for item in items where item.commonKey == .commonKeyArtwork {
                if let data = try? await item.load(.dataValue), !data.isEmpty {
                    artworkCache[track.sourceTrackID] = data
                    return data
                }
            }
        }
        #endif
        return nil
    }

    @discardableResult
    public func delete(_ track: Track) async -> [Track] {
        if let url = files[track.sourceTrackID] {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: LyricsLoader.sidecarURL(forAudioURL: url))
        }
        artworkCache[track.sourceTrackID] = nil
        return await reload()
    }

    static let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "flac", "wav", "aiff", "ogg", "opus"]

    static func makeTrack(url: URL, sourceTrackID: String? = nil) async -> Track {
        var title = url.deletingPathExtension().lastPathComponent
        var artist = "未知艺术家"
        var album: String?
        var duration: Int?
        #if canImport(AVFoundation)
        let asset = AVURLAsset(url: url)
        if let seconds = try? await asset.load(.duration).seconds, seconds.isFinite, seconds > 0 {
            duration = Int(seconds.rounded())
        }
        if let items = try? await asset.load(.commonMetadata) {
            for item in items {
                guard let key = item.commonKey,
                      let value = try? await item.load(.stringValue),
                      !value.isEmpty else { continue }
                switch key {
                case .commonKeyTitle: title = value
                case .commonKeyArtist: artist = value
                case .commonKeyAlbumName: album = value
                default: break
                }
            }
        }
        #endif
        return Track(sourceID: "local", sourceTrackID: sourceTrackID ?? url.lastPathComponent,
                     title: title, artist: artist, album: album, durationSeconds: duration)
    }
}
