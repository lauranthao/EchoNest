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
    /// 单个文件失败不拖垮整批；全部失败才抛错并带原因。
    public func importFiles(_ urls: [URL]) async throws -> [Track] {
        let dir = Self.libraryDirectory
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var imported = 0
        var failures: [String] = []
        var skipped: [String] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
                failures.append("\(url.lastPathComponent)：文件不存在或还没从 iCloud 下载")
                continue
            }
            if isDirectory.boolValue {
                let folderName = url.lastPathComponent
                guard let enumerator = FileManager.default.enumerator(
                    at: url, includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]) else {
                    failures.append("\(folderName)：文件夹读不了")
                    continue
                }
                var folderAudio = 0
                for case let file as URL in enumerator {
                    let ext = file.pathExtension.lowercased()
                    guard Self.audioExtensions.contains(ext) || ext == "lrc" else {
                        if !ext.isEmpty { skipped.append("\(file.lastPathComponent)：不支持的格式 .\(ext)") }
                        continue
                    }
                    if ext != "lrc" { folderAudio += 1 }
                    let relative = Self.relativePath(of: file, in: url)
                    let dest = dir.appendingPathComponent(folderName)
                        .appendingPathComponent(relative)
                    do {
                        try Self.copyCoordinated(file, to: dest)
                        if ext != "lrc" {
                            if await Self.ensurePlayable(dest) { imported += 1 }
                            else { failures.append("\(file.lastPathComponent)：.\(ext) 格式系统解不了，没导入") }
                        }
                    } catch {
                        failures.append("\(file.lastPathComponent)：\(error.localizedDescription)")
                    }
                }
                if folderAudio == 0 {
                    failures.append("\(folderName)：文件夹里没有可导入的歌曲")
                }
            } else {
                let ext = url.pathExtension.lowercased()
                guard Self.audioExtensions.contains(ext) || ext == "lrc" else {
                    failures.append("\(url.lastPathComponent)：不支持的格式 .\(ext)")
                    continue
                }
                let dest = dir.appendingPathComponent(url.lastPathComponent)
                do {
                    try Self.copyCoordinated(url, to: dest)
                    if ext != "lrc" {
                        if await Self.ensurePlayable(dest) { imported += 1 }
                        else { failures.append("\(url.lastPathComponent)：.\(ext) 格式系统解不了，没导入") }
                    }
                } catch {
                    failures.append("\(url.lastPathComponent)：\(error.localizedDescription)")
                }
            }
        }
        if imported > 0 { failures += skipped }
        lastImportCount = imported
        lastImportFailures = failures
        if imported == 0 {
            let reasons = failures + skipped
            throw NSError(domain: "EchoNestImport", code: 1, userInfo: [
                NSLocalizedDescriptionKey: reasons.isEmpty
                    ? "没有可导入的歌曲（支持 mp3/m4a/aac/flac/wav/aiff/alac/m4b/caf）"
                    : reasons.prefix(3).joined(separator: "；")])
        }
        return await reload()
    }

    public private(set) var lastImportCount = 0
    public private(set) var lastImportFailures: [String] = []

    /// 探活：系统解不了的格式（如 ogg/opus）先试转 m4a，转不了删掉并由调用方报格式，
    /// 不让一首点开才失败的歌进曲库。照 Soda 导入探活做法。
    private static func ensurePlayable(_ dest: URL) async -> Bool {
        #if canImport(AVFoundation)
        let probe = AVURLAsset(url: dest)
        let playable = (try? await probe.load(.isPlayable)) ?? false
        let hasAudio = ((try? await probe.loadTracks(withMediaType: .audio)) ?? []).isEmpty == false
        if playable && hasAudio { return true }
        let converted = dest.deletingLastPathComponent().appendingPathComponent(
            dest.deletingPathExtension().lastPathComponent
                + "-" + String(UUID().uuidString.prefix(8)) + ".m4a")
        var convertedOK = false
        if let session = AVAssetExportSession(asset: probe, presetName: AVAssetExportPresetAppleM4A) {
            session.outputURL = converted
            session.outputFileType = .m4a
            convertedOK = await withCheckedContinuation { cont in
                session.exportAsynchronously {
                    cont.resume(returning: session.status == .completed)
                }
            }
        }
        try? FileManager.default.removeItem(at: dest)
        if convertedOK, FileManager.default.fileExists(atPath: converted.path) {
            return true
        }
        try? FileManager.default.removeItem(at: converted)
        return false
        #else
        return true
        #endif
    }

    /// iCloud 文件先协调下载再复制，直接 copyItem 会因未下载失败。
    private static func copyCoordinated(_ source: URL, to dest: URL) throws {
        if FileManager.default.isUbiquitousItem(at: source) {
            try? FileManager.default.startDownloadingUbiquitousItem(at: source)
        }
        var coordinatorError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinatorError) { readable in
            do { try copyReplacing(readable, to: dest) } catch { copyError = error }
        }
        if let copyError { throw copyError }
        if let coordinatorError { throw coordinatorError }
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

    /// picker 可选格式与这里必须一致；ogg/opus 系统解不了，导入时探活失败会明确报格式。
    static let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "flac", "wav", "aiff", "aif", "ogg", "opus", "alac", "m4b", "caf", "mp4"]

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
        if artist == "未知艺术家" {
            // 无元数据歌手时按文件名「歌手-歌名」解析（吴亦凡-大碗宽面）。
            let base = url.deletingPathExtension().lastPathComponent
            for separator in [" - ", " – ", " — ", "-", "–", "—"] {
                let parts = base.components(separatedBy: separator)
                guard parts.count >= 2 else { continue }
                let name = parts[0].trimmingCharacters(in: .whitespaces)
                let song = parts.dropFirst().joined(separator: separator)
                    .trimmingCharacters(in: .whitespaces)
                if !name.isEmpty, !song.isEmpty, name.count <= 40 {
                    artist = name
                    if title == base { title = song }
                }
                break
            }
        }
        return Track(sourceID: "local", sourceTrackID: sourceTrackID ?? url.lastPathComponent,
                     title: title, artist: artist, album: album, durationSeconds: duration)
    }
}
