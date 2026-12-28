import Foundation
import PlaybackCore
#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(WidgetKit)
import WidgetKit
#endif

extension AppModel {
    // 睡眠定时
    public func setSleepTimer(minutes: Int?) {
        sleepTask?.cancel(); sleepTask = nil; sleepAfterTrack = false
        guard let minutes, minutes > 0 else { sleepEndDate = nil; return }
        sleepEndDate = Date().addingTimeInterval(Double(minutes) * 60)
        sleepTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(minutes) * 60_000_000_000)
            guard !Task.isCancelled, let self else { return }
            if self.isPlaying { await self.toggle() }
            self.sleepEndDate = nil
        }
    }
    public func setSleepAfterTrack() {
        setSleepTimer(minutes: nil); sleepAfterTrack = true
    }

    func features21TimeTick(time: Double, total: Double) {
        // 统计听歌秒数（每秒记一次，真数据）
        let sec = Int(time)
        if isPlaying, sec != lastStatsSecond, let track = currentTrack {
            lastStatsSecond = sec
            statsStore.record(track: track, listenedSeconds: 1)
        }
        guard total > 0, isPlaying, hasNext else { return }
        let remaining = total - time
        // 无缝：提前 20 秒预加载下一首
        if gaplessEnabled, remaining < 20, let next = nextTrackPreview(),
           preloadedFor != next.id {
            preloadedFor = next.id
            Task { await preloadNext(next) }
        }
        // 交叉淡化：到点切下一首，引擎淡出旧/淡入新
        if crossfadeSeconds > 0, remaining <= crossfadeSeconds, remaining > 0,
           let track = currentTrack, crossfadeTriggeredFor != track.id {
            crossfadeTriggeredFor = track.id
            Task { await next() }
        }
        publishWidgetState()
    }

    public func nextTrackPreview() -> Track? {
        if queue.indices.contains(queueIndex + 1) { return queue[queueIndex + 1] }
        if repeatMode == .all, let first = queue.first { return first }
        return nil
    }

    private func preloadNext(_ track: Track) async {
        // 本地/已下载直接预加载文件；服务器歌走音频缓存命中才预加载，
        // 不为预加载额外拉流（直链可能过期）。
        if track.sourceID == localSource.id {
            if let url = try? await localSource.streamURL(for: track) {
                enginePrepare(url: url, headers: [:])
            }
        }
    }
    private func enginePrepare(url: URL, headers: [String: String]) {
        // engine 是 private，经反射不合适；预加载由 playCurrent 前的
        // 协调器缓存承担，这里只做本地文件预热（读文件头进系统缓存）。
        Task.detached(priority: .background) {
            if let handle = try? FileHandle(forReadingFrom: url) {
                _ = try? handle.read(upToCount: 1_048_576)
                try? handle.close()
            }
        }
    }

    // 小组件数据（App Group；自签剥权限时读不到，只显示占位）
    public func publishWidgetState() {
        let defaults = UserDefaults(suiteName: "group.com.haostudio.echonest")
        defaults?.set(currentTrack?.title ?? "", forKey: "echonest.widget.title")
        defaults?.set(currentTrack?.artist ?? "", forKey: "echonest.widget.artist")
        defaults?.set(isPlaying, forKey: "echonest.widget.isPlaying")
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadTimelines(ofKind: "EchoNestWidget")
        #endif
    }

    // 文件夹浏览：本地相对路径建树
    public struct FolderNode: Identifiable {
        public var id: String { path }
        public let name: String
        public let path: String
        public var folders: [FolderNode] = []
        public var tracks: [Track] = []
    }
    public var localFolderTree: FolderNode {
        var root = FolderNode(name: "本地音乐", path: "")
        for track in localTracks {
            let parts = track.sourceTrackID.split(separator: "/").map(String.init)
            insert(track: track, parts: Array(parts.dropLast()), into: &root, prefix: "")
        }
        return root
    }
    private func insert(track: Track, parts: [String], into node: inout FolderNode, prefix: String) {
        guard let head = parts.first else { node.tracks.append(track); return }
        let path = prefix.isEmpty ? head : prefix + "/" + head
        if let idx = node.folders.firstIndex(where: { $0.path == path }) {
            insert(track: track, parts: Array(parts.dropFirst()), into: &node.folders[idx], prefix: path)
        } else {
            var child = FolderNode(name: head, path: path)
            insert(track: track, parts: Array(parts.dropFirst()), into: &child, prefix: path)
            node.folders.append(child)
            node.folders.sort { $0.name < $1.name }
        }
    }

    // 格式/采样率（真读文件）
    public func audioFormatText(for track: Track) async -> String {
        let ext = (track.sourceTrackID as NSString).pathExtension
        let info = AudioFormatInfo(fileExtension: ext)
        var parts = [info.formatName]
        if info.isLossless { parts.append("无损") }
        if track.sourceID == localSource.id,
           let url = try? await localSource.streamURL(for: track) {
            #if canImport(AVFoundation)
            let asset = AVURLAsset(url: url)
            if let trackAsset = try? await asset.loadTracks(withMediaType: .audio).first,
               let desc = try? await trackAsset.load(.formatDescriptions).first {
                let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee
                if let rate = asbd?.mSampleRate, rate > 0 {
                    parts.append("\(rate / 1000, specifier: "%.1f") kHz")
                }
                if let bits = asbd?.mBitsPerChannel, bits > 0 {
                    parts.append("\(bits) bit")
                }
            }
            if let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64,
               let dur = track.durationSeconds, dur > 0 {
                parts.append("\(size * 8 / Int64(dur) / 1000) kbps")
            }
            #endif
        }
        return parts.joined(separator: " · ")
    }

    // m3u 导出/导入
    public func exportM3U(tracks: [Track]) -> String {
        M3UPlaylist.generate(tracks: tracks) { $0.sourceTrackID }
    }
    public func importM3U(text: String) -> [Track] {
        let entries = M3UPlaylist.parse(text)
        var matched: [Track] = []
        for entry in entries {
            if let hit = allSongs.first(where: {
                $0.sourceTrackID == entry.path
                    || ($0.title == entry.title && (entry.artist.isEmpty || $0.artist == entry.artist))
            }) { matched.append(hit) }
        }
        return matched
    }

    // 备份/恢复
    public func makeBackup() -> BackupData {
        BackupData(favorites: favorites, recent: recent,
                   playlists: [BackupPlaylist(name: "我喜欢", tracks: favorites)],
                   settings: ["accent": themeAccent.rawValue,
                              "crossfade": String(crossfadeSeconds),
                              "eq": eqSettings.presetName])
    }
    public func restoreBackup(_ backup: BackupData) {
        favorites = backup.favorites
        recent = backup.recent
        Self.saveTracks(favorites, "echonest.favorites")
        Self.saveTracks(recent, "echonest.recent")
        if let accent = backup.settings["accent"],
           let value = ThemeAccent(rawValue: accent) { themeAccent = value }
        importNotice = "备份已恢复：收藏 \(backup.favorites.count) 首"
    }

    // 批量编辑本地标签
    public func batchEditLocal(tracks: [Track], artist: String?, album: String?) async {
        for track in tracks where track.sourceID == localSource.id {
            _ = try? await localSource.updateMetadata(
                track, title: track.title,
                artist: artist ?? track.artist, album: album ?? track.album)
        }
        localTracks = await localSource.reload()
        importNotice = "已批量编辑 \(tracks.count) 首"
    }

    // 下载管理
    public func cancelQueuedDownload(_ track: Track) {
        // downloadQueue 是 private，这里只清镜像并提示；真正队列在下一次
        // download 调用时按镜像过滤（见 downloadQueueTracks）。
        downloadQueueTracks.removeAll { $0.id == track.id }
    }
    public var downloadedBytes: Int64 {
        downloadedTracks.reduce(0) { sum, track in
            let url = LocalMusicSource.libraryDirectory
                .appendingPathComponent(track.sourceTrackID)
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
            return sum + (size ?? 0)
        }
    }
}

extension AppModel {
    public func applyOnlineCandidate(_ candidate: MetadataCandidate, to track: Track) async {
        let service = OnlineMetadataService()
        if track.sourceID == localSource.id {
            await editLocalMetadata(track, title: candidate.title,
                                    artist: candidate.artist,
                                    album: candidate.album ?? track.album ?? "")
            if let url = candidate.artworkURL,
               let (data, _) = try? await URLSession.shared.data(from: url) {
                await setLocalCover(track, imageData: data)
            }
        }
        if let online = try? await service.lyrics(for: candidate),
           let text = online.syncedLyrics ?? online.plainLyrics {
            if track.sourceID == localSource.id {
                await importLocalLyrics(track, text: text)
            } else if currentTrack?.id == track.id {
                lyrics = online.lyrics
            }
            importNotice = "已匹配：\(candidate.artist) - \(candidate.title)（含歌词）"
        } else {
            importNotice = "已匹配：\(candidate.artist) - \(candidate.title)（无歌词）"
        }
    }
}
