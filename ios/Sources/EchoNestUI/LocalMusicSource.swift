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
    /// 封面来源：true=自动匹配套的，false=用户手动选的，
    /// nil=旧版记录分不清。手动封面优先于内嵌；自动/旧版
    /// 封面排在内嵌之后，内嵌封面永远不被自动匹配盖掉。
    public var coverIsAuto: Bool?
    public init(title: String? = nil, artist: String? = nil,
                album: String? = nil, coverFile: String? = nil,
                coverIsAuto: Bool? = nil) {
        self.title = title; self.artist = artist
        self.album = album; self.coverFile = coverFile
        self.coverIsAuto = coverIsAuto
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
    private var customCoverCache: [String: Data] = [:]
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
        // 同路径文件被替换（重新导入同名歌）时旧内嵌封面不能串。
        artworkCache = [:]
        customCoverCache = [:]
        let overrides = Self.loadOverrides()
        files = [:]
        // 最多同时读 4 个文件的元数据，结果按原顺序排列。
        let relatives = audio.map { Self.relativePath(of: $0, in: dir) }
        var slots = [Track?](repeating: nil, count: audio.count)
        await withTaskGroup(of: (Int, Track).self) { group in
            var next = 0
            while next < min(4, audio.count) {
                let index = next
                let url = audio[index]
                let relative = relatives[index]
                group.addTask { (index, await LocalMusicSource.makeTrack(url: url, sourceTrackID: relative)) }
                next += 1
            }
            while let result = await group.next() {
                slots[result.0] = result.1
                if next < audio.count {
                    let index = next
                    let url = audio[index]
                    let relative = relatives[index]
                    group.addTask { (index, await LocalMusicSource.makeTrack(url: url, sourceTrackID: relative)) }
                    next += 1
                }
            }
        }
        var loaded: [Track] = []
        loaded.reserveCapacity(audio.count)
        for (index, slot) in slots.enumerated() {
            guard var track = slot else { continue }
            if let override = overrides[relatives[index]] {
                track = override.applied(to: track)
            }
            files[track.sourceTrackID] = audio[index]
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
                    guard Self.audioExtensions.contains(ext)
                        || LyricsLoader.sidecarExtensions.contains(ext) else {
                        if !ext.isEmpty { skipped.append("\(file.lastPathComponent)：不支持的格式 .\(ext)") }
                        continue
                    }
                    if !LyricsLoader.sidecarExtensions.contains(ext) { folderAudio += 1 }
                    let relative = Self.relativePath(of: file, in: url)
                    let dest = dir.appendingPathComponent(folderName)
                        .appendingPathComponent(relative)
                    do {
                        try Self.place(file, at: dest)
                        if !LyricsLoader.sidecarExtensions.contains(ext) {
                            if await Self.ensurePlayable(dest) { imported += 1 }
                            else { failures.append("\(file.lastPathComponent)：.\(ext) 格式不支持，没导入") }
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
                guard Self.audioExtensions.contains(ext)
                        || LyricsLoader.sidecarExtensions.contains(ext) else {
                    failures.append("\(url.lastPathComponent)：不支持的格式 .\(ext)")
                    continue
                }
                let dest = dir.appendingPathComponent(url.lastPathComponent)
                do {
                    try Self.place(url, at: dest)
                    if !LyricsLoader.sidecarExtensions.contains(ext) {
                        if await Self.ensurePlayable(dest) { imported += 1 }
                        else { failures.append("\(url.lastPathComponent)：.\(ext) 格式不支持，没导入") }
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
                    ? "没有可导入的歌曲（常见音频格式都支持）"
                    : reasons.prefix(3).joined(separator: "；")])
        }
        return await reload()
    }

    public private(set) var lastImportCount = 0
    public private(set) var lastImportFailures: [String] = []

    /// 探活：认得的音频格式全收（系统解不了的播放时转码兜底），
    /// 不再导入时删歌。文件损坏的点开会报人话。
    private static func ensurePlayable(_ dest: URL) async -> Bool {
        audioExtensions.contains(dest.pathExtension.lowercased())
    }

    /// 同名且内容相同的音频不重复导入；同名但内容不同则编号保存，不覆盖原文件。
    /// 歌词等附属文件照常覆盖更新。
    private static func place(_ source: URL, at dest: URL) throws {
        let ext = dest.pathExtension.lowercased()
        guard audioExtensions.contains(ext) else { return try copyCoordinated(source, to: dest) }
        let files = FileManager.default
        let temp = files.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ext)
        defer { try? files.removeItem(at: temp) }
        try copyCoordinated(source, to: temp)
        let stem = dest.deletingPathExtension().lastPathComponent
        var candidate = dest
        var number = 2
        while files.fileExists(atPath: candidate.path) {
            if files.contentsEqual(atPath: temp.path, andPath: candidate.path) { return }
            candidate = dest.deletingLastPathComponent().appendingPathComponent("\(stem) \(number).\(dest.pathExtension)")
            number += 1
        }
        try files.createDirectory(at: candidate.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.moveItem(at: temp, to: candidate)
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
            // 同一首歌重复下载时沿用已有文件。
            if (try? Data(contentsOf: dest, options: .mappedIfSafe)) == data { return await reload() }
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
        // 同名侧车优先（用户导入/编辑的），没有再读文件内嵌歌词
        // （内嵌常是增强 LRC 逐字，原文保留走逐字解析）。
        if let sidecar = LyricsLoader.loadSidecar(forAudioURL: url) {
            return sidecar
        }
        return await Self.embeddedLyrics(url: url)
    }

    /// 内嵌歌词：扫全部元数据格式里歌词键的字符串值
    /// （iTunes ©lyr / ID3 USLT / Vorbis LYRICS 等）。
    private static func embeddedLyrics(url: URL) async -> Lyrics? {
        #if canImport(AVFoundation)
        let asset = AVURLAsset(url: url)
        guard let items = try? await asset.load(.metadata) else { return nil }
        for item in items {
            let key = item.identifier?.rawValue ?? ""
            let lowered = key.lowercased()
            guard lowered.contains("lyr") || lowered.contains("uslt")
            else { continue }
            guard let text = try? await item.load(.stringValue),
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let parsed = Lyrics.parseSyncedOrPlain(text)
            else { continue }
            return parsed
        }
        #endif
        return nil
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
    public func setCustomCover(_ track: Track, imageData: Data,
                               isAuto: Bool = false) async throws -> [Track] {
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
        entry.coverIsAuto = isAuto
        overrides[track.sourceTrackID] = entry
        try Self.saveOverrides(overrides)
        customCoverCache[name] = imageData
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
        entry.coverIsAuto = nil
        if entry.isEmpty { overrides[track.sourceTrackID] = nil }
        else { overrides[track.sourceTrackID] = entry }
        try Self.saveOverrides(overrides)
        customCoverCache[old] = nil
        return await reload()
    }

    /// 导入歌词文本（LRC / YRC / QRC / TTML 逐字格式或纯文本都行），
    /// 写同名 .lrc 侧车文件，内容自带格式标记，解析时按内容识别。
    @discardableResult
    public func importLyrics(_ track: Track, text: String) async throws -> Lyrics {
        guard let url = files[track.sourceTrackID] else {
            throw MusicSourceError.unsupportedTrack
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let parsed = Lyrics.parseSyncedOrPlain(trimmed) else {
            throw NSError(domain: "EchoNestEdit", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "歌词是空的，粘贴或选一个歌词文件"])
        }
        try trimmed.write(to: LyricsLoader.sidecarURL(forAudioURL: url),
                          atomically: true, encoding: .utf8)
        return parsed
    }

    /// 从选中的歌词文件导入（LRC/YRC/QRC/TTML 等，UTF-8/UTF-16/GB18030）。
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
              let sidecar = LyricsLoader.existingSidecarURL(forAudioURL: url),
              let data = try? Data(contentsOf: sidecar)
        else { return "" }
        for encoding in [String.Encoding.utf8, .utf16] {
            if let text = String(data: data, encoding: encoding) { return text }
        }
        return ""
    }

    public func deleteLyrics(_ track: Track) {
        guard let url = files[track.sourceTrackID] else { return }
        for ext in LyricsLoader.sidecarExtensions {
            try? FileManager.default.removeItem(
                at: url.deletingPathExtension().appendingPathExtension(ext))
        }
    }

    /// 本地封面优先级：用户手动选的 > 文件内嵌 > 自动匹配/旧版
    /// 自定义。自动匹配以前直接盖掉内嵌封面，是本地封面
    /// 对不上的主因；现在内嵌永远赢自动套的图。
    public func artworkData(for track: Track) async -> Data? {
        let override = Self.loadOverrides()[track.sourceTrackID]
        if let override, override.coverIsAuto == false,
           let data = customCoverData(override) {
            return data
        }
        if let embedded = await embeddedArtworkData(for: track) {
            return embedded
        }
        if let override, let data = customCoverData(override) {
            return data
        }
        return nil
    }

    /// 是否已有可信封面（手动或内嵌）：自动匹配据此决定
    /// 要不要套网图，不覆盖可信封面。
    public func hasTrustedCover(_ track: Track) async -> Bool {
        let override = Self.loadOverrides()[track.sourceTrackID]
        if let override, override.coverIsAuto == false,
           customCoverData(override) != nil {
            return true
        }
        return await embeddedArtworkData(for: track) != nil
    }

    private func customCoverData(_ override: LocalTrackOverride) -> Data? {
        guard let coverFile = override.coverFile else { return nil }
        if let cached = customCoverCache[coverFile] { return cached }
        guard let data = try? Data(contentsOf:
                Self.customCoversDirectory.appendingPathComponent(coverFile)),
              !data.isEmpty else { return nil }
        customCoverCache[coverFile] = data
        return data
    }

    /// 文件内嵌封面，读一次缓存（reload 时清，防同名替换串图）。
    public func embeddedArtworkData(for track: Track) async -> Data? {
        if let cached = artworkCache[track.sourceTrackID] { return cached }
        guard let url = files[track.sourceTrackID] else { return nil }
        #if canImport(AVFoundation)
        let asset = AVURLAsset(url: url)
        // 先 commonMetadata，再扫全部格式的 artwork 键
        // （FLAC/OGG 的内嵌图常不在 commonMetadata 里，
        // 以前读不到就被自动匹配的网图盖掉）。
        if let items = try? await asset.load(.commonMetadata) {
            for item in items where item.commonKey == .commonKeyArtwork {
                if let data = try? await item.load(.dataValue), !data.isEmpty {
                    artworkCache[track.sourceTrackID] = data
                    return data
                }
            }
        }
        if let items = try? await asset.load(.metadata) {
            for item in items {
                let key = (item.identifier?.rawValue ?? "").lowercased()
                guard key.contains("artwork") || key.contains("apic")
                        || key.contains("covr") || key.contains("picture")
                else { continue }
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
            for ext in LyricsLoader.sidecarExtensions {
                try? FileManager.default.removeItem(
                    at: url.deletingPathExtension().appendingPathExtension(ext))
            }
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

    /// picker 可选格式与这里必须一致；系统解不了的播放时转码。
    static let audioExtensions: Set<String> = AudioTranscoder.supportedExtensions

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
            // 无元数据歌手时按文件名解析（两种顺序都认，见解析器）。
            let base = url.deletingPathExtension().lastPathComponent
            let parsed = FilenameTrackParser.parse(
                base, fallbackArtist: "未知艺术家")
            if parsed.artist != "未知艺术家" {
                artist = parsed.artist
                if title == base { title = parsed.title }
            }
        }
        return Track(sourceID: "local", sourceTrackID: sourceTrackID ?? url.lastPathComponent,
                     title: title, artist: artist, album: album, durationSeconds: duration)
    }
}
