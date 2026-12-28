import Foundation
import PlaybackCore
#if canImport(AVFoundation)
import AVFoundation
#endif

/// 本地歌自定义信息（歌名/歌手/专辑/封面），按相对路径存覆盖层，
/// 不改音频文件本身；重启、重新扫描都保留。空字段=用文件元数据。
public struct LocalTrackOverride: Codable, Equatable, Sendable {
    public var title: String?
    public var artist: String?
    public var album: String?
    /// 自定义封面文件名（在 .echonest-covers 目录里）。
    public var coverFile: String?
    public init(title: String? = nil, artist: String? = nil,
                album: String? = nil, coverFile: String? = nil) {
        self.title = title; self.artist = artist
        self.album = album; self.coverFile = coverFile
    }
    public var isEmpty: Bool {
        title == nil && artist == nil && album == nil && coverFile == nil
    }
    public func applied(to track: Track) -> Track {
        Track(sourceID: track.sourceID, sourceTrackID: track.sourceTrackID,
              title: title ?? track.title, artist: artist ?? track.artist,
              album: album ?? track.album, durationSeconds: track.durationSeconds,
              coverArtID: track.coverArtID, albumID: track.albumID,
              artistID: track.artistID, trackNumber: track.trackNumber,
              year: track.year, genre: track.genre)
    }
    static func cleaned(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed?.isEmpty ?? true) ? nil : trimmed
    }
}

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
        let overrides = Self.loadOverrides()
        var loaded: [Track] = []
        files = [:]
        for url in audio {
            let relative = Self.relativePath(of: url, in: dir)
            var track = await Self.makeTrack(url: url, sourceTrackID: relative)
            if let override = overrides[relative] {
                track = override.applied(to: track)
            }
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

    // MARK: - 自定义信息 / 封面 / 歌词

    static var overridesURL: URL {
        libraryDirectory.appendingPathComponent(".echonest-overrides.json")
    }
    static var customCoversDirectory: URL {
        libraryDirectory.appendingPathComponent(".echonest-covers", isDirectory: true)
    }

    static func loadOverrides() -> [String: LocalTrackOverride] {
        guard let data = try? Data(contentsOf: overridesURL),
              let decoded = try? JSONDecoder().decode(
                [String: LocalTrackOverride].self, from: data) else { return [:] }
        return decoded
    }

    private static func saveOverrides(_ overrides: [String: LocalTrackOverride]) throws {
        try FileManager.default.createDirectory(
            at: libraryDirectory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(overrides)
        try data.write(to: overridesURL, options: .atomic)
    }

    public func override(for track: Track) -> LocalTrackOverride? {
        Self.loadOverrides()[track.sourceTrackID]
    }

    /// 编辑歌名/歌手/专辑；字段留空恢复文件元数据。返回刷新后的曲库。
    @discardableResult
    public func updateMetadata(_ track: Track, title: String?,
                               artist: String?, album: String?) async throws -> [Track] {
        var overrides = Self.loadOverrides()
        var entry = overrides[track.sourceTrackID] ?? LocalTrackOverride()
        entry.title = LocalTrackOverride.cleaned(title)
        entry.artist = LocalTrackOverride.cleaned(artist)
        entry.album = LocalTrackOverride.cleaned(album)
        if entry.isEmpty { overrides[track.sourceTrackID] = nil }
        else { overrides[track.sourceTrackID] = entry }
        try Self.saveOverrides(overrides)
        return await reload()
    }

    /// 自定义封面：图片数据存沙盒，覆盖层记文件名；旧封面文件删掉。
    @discardableResult
    public func setCustomCover(_ track: Track, imageData: Data) async throws -> [Track] {
        guard !imageData.isEmpty else {
            throw NSError(domain: "EchoNestEdit", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "选的图片读不出来，换一张试试"])
        }
        let dir = Self.customCoversDirectory
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var overrides = Self.loadOverrides()
        var entry = overrides[track.sourceTrackID] ?? LocalTrackOverride()
        if let old = entry.coverFile {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(old))
        }
        let name = UUID().uuidString + ".img"
        try imageData.write(to: dir.appendingPathComponent(name), options: .atomic)
        entry.coverFile = name
        overrides[track.sourceTrackID] = entry
        try Self.saveOverrides(overrides)
        artworkCache[track.sourceTrackID] = imageData
        return await reload()
    }

    @discardableResult
    public func removeCustomCover(_ track: Track) async throws -> [Track] {
        var overrides = Self.loadOverrides()
        guard var entry = overrides[track.sourceTrackID], let old = entry.coverFile else {
            return tracks
        }
        try? FileManager.default.removeItem(
            at: Self.customCoversDirectory.appendingPathComponent(old))
        entry.coverFile = nil
        if entry.isEmpty { overrides[track.sourceTrackID] = nil }
        else { overrides[track.sourceTrackID] = entry }
        try Self.saveOverrides(overrides)
        artworkCache[track.sourceTrackID] = nil
        return await reload()
    }

    /// 导入歌词文本（带时间戳 LRC 或纯文本都行），写同名 .lrc 侧车文件。
    @discardableResult
    public func importLyrics(_ track: Track, text: String) async throws -> Lyrics {
        guard let url = files[track.sourceTrackID] else {
            throw MusicSourceError.unsupportedTrack
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let parsed = Lyrics.parseSyncedOrPlain(trimmed) else {
            throw NSError(domain: "EchoNestEdit", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "歌词是空的，粘贴或选一个 .lrc 文件"])
        }
        try trimmed.write(to: LyricsLoader.sidecarURL(forAudioURL: url),
                          atomically: true, encoding: .utf8)
        return parsed
    }

    /// 从选中的 .lrc/.txt 文件导入歌词（UTF-8/UTF-16/GB18030）。
    @discardableResult
    public func importLyricsFile(_ track: Track, fileURL: URL) async throws -> Lyrics {
        let scoped = fileURL.startAccessingSecurityScopedResource()
        defer { if scoped { fileURL.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else {
            throw NSError(domain: "EchoNestEdit", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "歌词文件读不出来，换一个试试"])
        }
        let encodings: [String.Encoding] = [
            .utf8, .utf16,
            String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))]
        for encoding in encodings {
            if let text = String(data: data, encoding: encoding),
               Lyrics.parseSyncedOrPlain(text) != nil {
                return try await importLyrics(track, text: text)
            }
        }
        throw NSError(domain: "EchoNestEdit", code: 4, userInfo: [
            NSLocalizedDescriptionKey: "这个文件里没有能识别的歌词"])
    }

    /// 现有歌词原文（编辑页预填），没有返回空串。
    public func lyricsText(for track: Track) -> String {
        guard let url = files[track.sourceTrackID],
              let data = try? Data(contentsOf: LyricsLoader.sidecarURL(forAudioURL: url))
        else { return "" }
        for encoding in [String.Encoding.utf8, .utf16] {
            if let text = String(data: data, encoding: encoding) { return text }
        }
        return ""
    }

    public func deleteLyrics(_ track: Track) {
        guard let url = files[track.sourceTrackID] else { return }
        try? FileManager.default.removeItem(
            at: LyricsLoader.sidecarURL(forAudioURL: url))
    }

    /// Embedded cover image data, read once and cached. 自定义封面优先。
    public func artworkData(for track: Track) async -> Data? {
        if let coverFile = Self.loadOverrides()[track.sourceTrackID]?.coverFile,
           let data = try? Data(contentsOf:
                Self.customCoversDirectory.appendingPathComponent(coverFile)),
           !data.isEmpty {
            return data
        }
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
        var overrides = Self.loadOverrides()
        if let entry = overrides.removeValue(forKey: track.sourceTrackID) {
            if let coverFile = entry.coverFile {
                try? FileManager.default.removeItem(
                    at: Self.customCoversDirectory.appendingPathComponent(coverFile))
            }
            try? Self.saveOverrides(overrides)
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
