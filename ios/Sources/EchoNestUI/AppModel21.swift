import Foundation
#if canImport(Darwin)
import Darwin
#endif
import PlaybackCore
#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(WidgetKit)
import WidgetKit
#endif

/// 上次写给小组件的快照：去重时按它预测当前进度。
struct WidgetPublishSnapshot {
    var key: String
    var position: Double
    var duration: Double
    var at: Date
    var isPlaying: Bool
}

/// 小组件 App Group 运行时解析：不写死任何人的组名。
/// 自签/侧载时签名工具常把组名换成证书名下能签的那个
/// （AltStore/SideStore 写进 Info.plist 的 ALTAppGroups，
/// 其它签名工具只写进嵌入的 entitlement），代码里写死的
/// 原组名会被剥掉、容器拿不到。候选顺序：
/// ALTAppGroups → 自己 entitlement 里的 application-groups
/// → 写死的原组名；选第一个能拿到共享容器的。
/// 主 App 与小组件扩展各一份实现（扩展引用不了主模块），
/// 逻辑保持一致，两边才会解析到同一个组。
enum EchoWidgetAppGroup {
    static let fallbackID = "group.com.haostudio.echonest"

    /// 解析出的组名与共享容器；都拿不到时组名回退原组名、
    /// 容器为 nil（诊断如实显示签名未保留 App Group）。
    static func resolve() -> (id: String, container: URL?) {
        for candidate in candidates() {
            if let container = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: candidate) {
                return (candidate, container)
            }
        }
        return (fallbackID, nil)
    }

    private static func candidates() -> [String] {
        var result: [String] = []
        func add(_ groups: [String]) {
            for group in groups {
                let trimmed = group.trimmingCharacters(
                    in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, !result.contains(trimmed) {
                    result.append(trimmed)
                }
            }
        }
        // 1. AltStore/SideStore 重签时把实际授予的组名写进
        //    Info.plist 的 ALTAppGroups（数组，个别工具写单个字符串）。
        //    小组件的 Bundle.main 是 appex，再顺带看主 App 的
        //    Info.plist，以防签名工具只写了主 App 那份。
        var bundles = [Bundle.main]
        let bundleURL = Bundle.main.bundleURL
        if bundleURL.pathExtension == "appex" {
            let appURL = bundleURL
                .deletingLastPathComponent()
                .deletingLastPathComponent()
            if let appBundle = Bundle(url: appURL) {
                bundles.append(appBundle)
            }
        }
        for bundle in bundles {
            if let groups = bundle.object(
                forInfoDictionaryKey: "ALTAppGroups") as? [String] {
                add(groups)
            } else if let group = bundle.object(
                forInfoDictionaryKey: "ALTAppGroups") as? String {
                add([group])
            }
        }
        // 2. 自己签名里实际嵌入的 entitlement。
        add(entitlementGroups())
        // 3. 原组名：正常签名（组名未被换）走这里。
        add([fallbackID])
        return result
    }

    /// SecTaskCopyValueForEntitlement 读自己的
    /// com.apple.security.application-groups。iOS SDK 头文件里
    /// 没有 SecTask 声明，但 Security 框架运行时有这个符号，
    /// 用 dlsym 动态取，取不到就当没有，不影响链接与启动。
    private static func entitlementGroups() -> [String] {
        typealias CreateFromSelf = @convention(c) (
            CFAllocator?) -> UnsafeMutableRawPointer?
        typealias CopyValue = @convention(c) (
            UnsafeMutableRawPointer, CFString,
            UnsafeMutablePointer<Unmanaged<CFError>?>?)
            -> Unmanaged<CFTypeRef>?
        typealias Release = @convention(c) (UnsafeMutableRawPointer) -> Void
        // RTLD_DEFAULT
        guard let handle = UnsafeMutableRawPointer(bitPattern: -2),
              let createSymbol = dlsym(handle, "SecTaskCreateFromSelf"),
              let copySymbol = dlsym(
                handle, "SecTaskCopyValueForEntitlement"),
              let releaseSymbol = dlsym(handle, "CFRelease") else {
            return []
        }
        let create = unsafeBitCast(createSymbol, to: CreateFromSelf.self)
        let copy = unsafeBitCast(copySymbol, to: CopyValue.self)
        let release = unsafeBitCast(releaseSymbol, to: Release.self)
        guard let task = create(nil) else { return [] }
        defer { release(task) }
        guard let value = copy(
            task, "com.apple.security.application-groups" as CFString, nil)?
            .takeRetainedValue() else {
            return []
        }
        if let groups = value as? [String] { return groups }
        if let group = value as? String { return [group] }
        return []
    }
}

extension AppModel {
    /// 结束当前听歌统计事件并落盘（切歌/播完/停止时）。
    func endStatsSession() {
        statsStore.endSession(sessionID: statsSessionID)
        statsSessionID = nil
        statsLastPosition = nil
        statsRevision += 1
    }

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
        // 听歌时长：只累加实际播放推进的秒数。tick 每 0.25 秒一次，
        // 正常推进增量 <= 播放倍速*0.25；拖动/跳播的大跳变和倒退不计，
        // 暂停/缓冲时位置不动自然不计。次数在开播时记 1 次，不在这里记。
        if isPlaying, let sessionID = statsSessionID {
            if let last = statsLastPosition {
                let delta = time - last
                if delta > 0, delta <= max(1.0, playbackRate) {
                    statsStore.addListened(sessionID: sessionID, seconds: delta)
                }
            }
            statsLastPosition = time
        } else {
            statsLastPosition = time
        }
        guard total > 0, isPlaying, hasNext else { return }
        let remaining = total - time
        // 无缝：提前 20 秒预加载下一首
        if gaplessEnabled, remaining < 20, let next = nextTrackPreview(),
           preloadedFor != next.id {
            preloadedFor = next.id
            Task { await preloadNext(next) }
        }
        // 智能 AutoMix：剩 75 秒开始分析当前+下一首算计划，
        // 到混音点切歌（引擎等功率淡出/淡入，下一首跳前奏起播）。
        // 随机播放下一首未知、单曲循环不切歌，都不混。
        if autoMixEnabled, !shuffle, repeatMode != .one,
           let track = currentTrack, let next = nextTrackPreview(),
           next.id != track.id {
            if remaining < 75 {
                prepareAutoMixPlan(current: track, next: next,
                                   currentDuration: total)
            }
            let pair = "\(track.id)->\(next.id)"
            if autoMixPlanPair == pair, let plan = autoMixPlan,
               remaining <= plan.triggerRemaining, remaining > 0,
               autoMixTriggeredFor != track.id {
                autoMixTriggeredFor = track.id
                pendingAutoMixFade = plan.fadeSeconds
                engine?.transitionFadeSeconds = plan.fadeSeconds
                Task { await self.next(startAt: plan.nextStartAt) }
            } else if autoMixPlanPair != pair, remaining <= 4,
                      remaining > 0, autoMixTriggeredFor != track.id {
                // 分析还没回来歌就要完了：保守短淡化，不硬切。
                autoMixTriggeredFor = track.id
                pendingAutoMixFade = 4
                engine?.transitionFadeSeconds = 4
                Task { await self.next() }
            }
        } else if crossfadeSeconds > 0, remaining <= crossfadeSeconds,
                  remaining > 0,
                  let track = currentTrack,
                  crossfadeTriggeredFor != track.id {
            // 固定秒数交叉淡化（AutoMix 关时才用，不叠加）。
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
        await prepareNextTrack(track)
    }
    // 小组件数据（App Group；自签剥权限时读不到，只显示占位）
    public func publishWidgetState(force: Bool = false) {
        // tick 每 0.25 秒调一次。进度靠 position+updatedAt 让小组件
        // 用 ProgressView(timerInterval:) 自己走，不需要每秒 reload
        // （WidgetKit 刷新预算耗不起）。同曲同状态时先按上次快照
        // 预测当前位置，误差 <2 秒说明只是正常播放推进，跳过；
        // seek/切歌/播放暂停/时长刚拿到都会让预测对不上，立即发。
        let now = Date()
        let pos = position.isFinite ? max(0, position) : 0
        let dur = duration.isFinite ? max(0, duration) : 0
        let key = "\(currentTrack?.id ?? "")|\(currentTrack?.title ?? "")|\(currentTrack?.artist ?? "")|\(isPlaying)"
        if !force, let last = lastWidgetPublish,
           last.key == key, last.isPlaying == isPlaying,
           abs(last.duration - dur) < 1 {
            let predicted = isPlaying
                ? last.position + now.timeIntervalSince(last.at)
                : last.position
            if abs(predicted - pos) < 2 { return }
        }
        lastWidgetPublish = WidgetPublishSnapshot(
            key: key, position: pos, duration: dur, at: now,
            isPlaying: isPlaying)
        let group = EchoWidgetAppGroup.resolve()
        let defaults = UserDefaults(suiteName: group.id)
        defaults?.set(currentTrack?.title ?? "", forKey: "echonest.widget.title")
        defaults?.set(currentTrack?.artist ?? "", forKey: "echonest.widget.artist")
        defaults?.set(isPlaying, forKey: "echonest.widget.isPlaying")
        defaults?.set(pos, forKey: "echonest.widget.position")
        defaults?.set(dur, forKey: "echonest.widget.duration")
        defaults?.set(now.timeIntervalSince1970,
                      forKey: "echonest.widget.updatedAt")
        // 第二通道：同一份数据再写共享容器文件。小组件先读 defaults、
        // 读不到再读文件；容器拿不到（自签剥 App Group）时两条都断，
        // 关于页「小组件诊断」会如实显示。
        if let container = group.container {
            let payload: [String: Any] = [
                "title": currentTrack?.title ?? "",
                "artist": currentTrack?.artist ?? "",
                "isPlaying": isPlaying,
                "position": pos,
                "duration": dur,
                "updatedAt": now.timeIntervalSince1970,
            ]
            if let data = try? JSONSerialization.data(withJSONObject: payload) {
                try? data.write(
                    to: container.appendingPathComponent("widget-state.json"),
                    options: .atomic)
            }
        }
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

    // 真实音质：实际文件/流参数探测，拿不到就不标，绝不按扩展名虚标无损。

    /// 歌曲信息页音质：本地/已下载读文件，服务器/云盘探实际流，
    /// Apple Music 按系统可用变体如实标（不冒充正在播的档位）。
    public func audioFormatText(for track: Track) async -> String {
        if let text = await probeQualityText(for: track) { return text }
        // 探测不到只给容器格式名（文件名能确认的），不带无损字样。
        let ext = (track.sourceTrackID as NSString).pathExtension
        let info = AudioFormatInfo(fileExtension: ext)
        return info.formatName
    }

    /// 播放页当前音质：切歌后探测实际播放来源。
    func updateCurrentQuality() {
        qualityTask?.cancel()
        guard let track = currentTrack else {
            currentQualityText = nil
            return
        }
        // 播放页先用列表同一标签，永不空白，再探测更新。
        currentQualityText = rowQualityText(for: track)
        qualityTask = Task { [weak self] in
            guard let self else { return }
            // 等直链/缓存就绪再探；探不到自动重试几次，
            // 失败保留诚实标签，不清空。
            for attempt in 0..<4 {
                try? await Task.sleep(
                    nanoseconds: attempt == 0 ? 600_000_000 : 3_000_000_000)
                guard !Task.isCancelled,
                      self.currentTrack?.id == track.id else { return }
                if let text = await self.probeQualityText(for: track),
                   !text.isEmpty {
                    self.currentQualityText = text
                    let key = Self.rowQualityKey(track)
                    if Self.isCompleteQualityText(text) {
                        self.rowQualityCache[key] = text
                        self.rowQualityNegativeUntil[key] = nil
                        self.scheduleRowQualitySave()
                    }
                    if Self.isCompleteQualityText(text) { return }
                }
            }
        }
    }

    /// 标签是否已是真实档位（占位/未知不算，要继续重试）。
    static func isCompleteQualityText(_ text: String) -> Bool {
        !text.contains("探测中") && !text.contains("未知")
            && text != "Apple Music"
    }

    /// 所有歌曲行音质：所有来源都标。缓存命中直接出；未命中先出
    /// 容器/来源占位并入后台队列真探测（限 3 并发，只探已显示行，
    /// 不卡列表），探到真实参数后原地更新并落盘缓存。
    public func rowQualityText(for track: Track) -> String {
        if !rowQualityCacheLoaded {
            // 行渲染中不能同步改 @Published，异步加载后行自动更新。
            rowQualityCacheLoaded = true
            Task { [weak self] in self?.loadRowQualityCache() }
        }
        let key = Self.rowQualityKey(track)
        if let until = rowQualityNegativeUntil[key], until <= Date() {
            rowQualityNegativeUntil[key] = nil
            rowQualityCache[key] = nil
        }
        if let cached = rowQualityCache[key] { return cached }
        enqueueRowQuality(track, key: key)
        return Self.rowQualityPlaceholder(track)
    }

    private static func rowQualityKey(_ track: Track) -> String {
        track.sourceID + "\u{1f}" + track.sourceTrackID
    }

    private static func rowQualityPlaceholder(_ track: Track) -> String {
        if track.sourceID.hasPrefix("appleMusic:") {
            return "Apple Music · 档位探测中"
        }
        let ext = (track.sourceTrackID as NSString).pathExtension
            .lowercased()
        let known = ["flac", "alac", "m4a", "aac", "mp3", "ogg", "opus",
                     "wav", "aiff", "aif", "ape", "wma", "dsf", "dff",
                     "mqa", "webm", "mka", "tta", "wv", "mpc", "amr"]
        return known.contains(ext) ? ext.uppercased() : "未知格式 · 探测中"
    }

    private func enqueueRowQuality(_ track: Track, key: String) {
        guard rowQualityCache[key] == nil,
              !rowQualityInFlight.contains(key),
              !rowQualityQueued.contains(key) else { return }
        if let until = rowQualityNegativeUntil[key], until > Date() {
            return
        }
        // 队列封顶防快速滑动堆积；滚回去会重新入队。
        guard rowQualityQueue.count < 240 else { return }
        rowQualityQueue.append(track)
        rowQualityQueued.insert(key)
        pumpRowQualityQueue()
    }

    private func pumpRowQualityQueue() {
        while rowQualityActive < 3, !rowQualityQueue.isEmpty {
            let track = rowQualityQueue.removeFirst()
            let key = Self.rowQualityKey(track)
            rowQualityQueued.remove(key)
            guard rowQualityCache[key] == nil else { continue }
            rowQualityActive += 1
            rowQualityInFlight.insert(key)
            Task { [weak self] in
                guard let self else { return }
                let text = await self.probeQualityWithTimeout(track)
                self.rowQualityInFlight.remove(key)
                self.rowQualityActive -= 1
                if let text, !text.isEmpty,
                   Self.isCompleteQualityText(text) {
                    self.rowQualityCache[key] = text
                    self.scheduleRowQualitySave()
                } else {
                    // 探不到也给行一个诚实标签，10 分钟后可重试。
                    self.rowQualityNegativeUntil[key] =
                        Date().addingTimeInterval(600)
                    // 失败也给诚实标签，负缓存到期自动重试。
                    self.rowQualityCache[key] =
                        Self.rowQualityPlaceholder(track)
                            .replacingOccurrences(
                                of: "探测中", with: "未知")
                }
                self.pumpRowQualityQueue()
            }
        }
    }

    /// 单首探测 12 秒超时，慢服务器不占队列槽。
    private func probeQualityWithTimeout(_ track: Track) async -> String? {
        await withTaskGroup(of: String?.self) { group in
            group.addTask { await self.probeQualityText(for: track) }
            group.addTask {
                try? await Task.sleep(nanoseconds: 12_000_000_000)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private nonisolated static var rowQualityCacheURL: URL? {
        FileManager.default.urls(for: .cachesDirectory,
                                 in: .userDomainMask).first?
            .appendingPathComponent("row-quality-v55.json")
    }

    private func loadRowQualityCache() {
        guard let url = Self.rowQualityCacheURL,
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder()
                .decode([String: String].self, from: data)
        else { return }
        for (key, value) in decoded where rowQualityCache[key] == nil {
            rowQualityCache[key] = value
        }
    }

    private func scheduleRowQualitySave() {
        rowQualitySaveTask?.cancel()
        let negative = Set(rowQualityNegativeUntil.keys)
        let snapshot = rowQualityCache.filter { !negative.contains($0.key) }
        rowQualitySaveTask = Task.detached(priority: .background) {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled,
                  let url = AppModel.rowQualityCacheURL else { return }
            var trimmed = snapshot
            if trimmed.count > 6000 {
                trimmed = Dictionary(
                    uniqueKeysWithValues: Array(trimmed.prefix(6000)))
            }
            if let data = try? JSONEncoder().encode(trimmed) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    private func probeQualityText(for track: Track) async -> String? {
        if track.sourceID.hasPrefix("appleMusic:") {
            // MusicKit audioVariants 自签常为空，amp-api audioTraits
            // 实测有真实档位，优先它。
            if let text = await AppleCatalogService.shared
                .audioTraitsText(for: track) { return text }
            if let source = serverSource(forSourceID: track.sourceID)
                as? AppleMusicSource {
                let text = await source.qualityText(
                    sourceTrackID: track.sourceTrackID)
                return Self.isCompleteQualityText(text) ? text : nil
            }
            return nil
        }
        // 本地或已下载：读本地文件真实参数。
        if track.sourceID == localSource.id || isDownloaded(track) {
            let localTrack = track.sourceID == localSource.id
                ? track
                : localTracks.first {
                    $0.sourceTrackID == downloadMap[track.id]
                } ?? track
            if let url = try? await localSource.streamURL(for: localTrack) {
                let size = (try? FileManager.default
                    .attributesOfItem(atPath: url.path))?[.size]
                    as? NSNumber
                return await Self.probeAssetQuality(
                    url: url, headers: [:],
                    fileSize: size?.int64Value,
                    durationSeconds: track.durationSeconds)
            }
            return nil
        }
        // 服务器/云盘：实际流直链 + 鉴权头探头部参数。
        let source: (any MusicSource)?
        if Self.isCloudSourceID(track.sourceID) {
            source = cloudSource(for: track)
        } else {
            source = serverSource(forSourceID: track.sourceID)
        }
        guard let source,
              let url = try? await source.streamURL(for: track)
        else { return nil }
        if url.isFileURL {
            return await Self.probeAssetQuality(
                url: url, headers: [:], fileSize: nil,
                durationSeconds: track.durationSeconds)
        }
        let headers = await source.streamHeaders(for: track)
        return await Self.probeAssetQuality(
            url: url, headers: headers, fileSize: nil,
            durationSeconds: track.durationSeconds)
    }

    /// AVAsset 读真实编码/采样率/位深/声道/码率，拼显示文案。
    private static func probeAssetQuality(
        url: URL, headers: [String: String],
        fileSize: Int64?, durationSeconds: Int?
    ) async -> String? {
        #if canImport(AVFoundation)
        let options: [String: Any] = headers.isEmpty ? [:] : [
            "AVURLAssetHTTPHeaderFieldsKey": headers
        ]
        let asset = AVURLAsset(url: url, options: options)
        guard let audioTrack = try? await asset.loadTracks(
                withMediaType: .audio).first,
              let desc = try? await audioTrack.load(
                .formatDescriptions).first
        else { return nil }
        let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?
            .pointee
        let codec = Self.codecName(
            formatID: asbd?.mFormatID ?? 0, url: url)
        var parts: [String] = []
        if let codec { parts.append(codec) }
        if Self.losslessCodecs.contains(codec ?? "") {
            parts.append("无损")
        }
        if let rate = asbd?.mSampleRate, rate > 0 {
            parts.append(rate.truncatingRemainder(dividingBy: 1000) == 0
                ? String(format: "%.0f kHz", rate / 1000)
                : String(format: "%.1f kHz", rate / 1000))
        }
        if let bits = asbd?.mBitsPerChannel, bits > 0 {
            parts.append("\(bits) bit")
        }
        if let channels = asbd?.mChannelsPerFrame, channels > 2 {
            parts.append("\(channels) 声道")
        }
        var kbps: Int?
        if let fileSize, let durationSeconds, durationSeconds > 0 {
            kbps = Int(fileSize * 8 / Int64(durationSeconds) / 1000)
        } else {
            let estimated = (try? await audioTrack.load(
                .estimatedDataRate)) ?? 0
            if estimated > 0 { kbps = Int(estimated / 1000) }
        }
        if let kbps, kbps > 0 { parts.append("\(kbps) kbps") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
        #else
        return nil
        #endif
    }

    private static let losslessCodecs: Set<String> = [
        "FLAC", "ALAC", "WAV", "AIFF", "APE", "DSD"
    ]

    private static func codecName(formatID: UInt32, url: URL) -> String? {
        func fourCC(_ string: String) -> UInt32 {
            string.unicodeScalars.reduce(0) { ($0 << 8) + $1.value }
        }
        switch formatID {
        case fourCC("alac"): return "ALAC"
        case fourCC("flac"), fourCC("fLaC"): return "FLAC"
        case fourCC("aac "), fourCC("mp4a"): return "AAC"
        case fourCC(".mp3"), fourCC("mp3 "): return "MP3"
        case fourCC("opus"): return "Opus"
        case fourCC("vorb"): return "Vorbis"
        case fourCC("lpcm"), fourCC("sowt"), fourCC("twos"),
             fourCC("in24"), fourCC("in32"), fourCC("fl32"),
             fourCC("fl64"):
            return url.pathExtension.lowercased() == "aiff"
                || url.pathExtension.lowercased() == "aif"
                ? "AIFF" : "WAV"
        case fourCC("ec-3"): return "杜比全景声"
        case fourCC("ac-3"): return "杜比数字"
        case fourCC("samr"): return "AMR"
        case fourCC("WMA "): return "WMA"
        default:
            let ext = url.pathExtension.lowercased()
            let known = ["flac": "FLAC", "m4a": "AAC", "aac": "AAC",
                         "mp3": "MP3", "ogg": "Vorbis", "opus": "Opus",
                         "wav": "WAV", "aiff": "AIFF", "ape": "APE",
                         "wma": "WMA", "dsf": "DSD", "dff": "DSD"]
            return known[ext]
        }
    }

    // m3u 导出/导入
    public func exportM3U(tracks: [Track]) -> String {
        M3UPlaylist.generate(tracks: tracks) { $0.sourceTrackID }
    }
    public func importM3U(text: String) -> [Track] {
        let entries = M3UPlaylist.parse(text)
        var matched: [Track] = []
        var seen = Set<String>()
        for entry in entries {
            if let hit = allSongs.first(where: {
                $0.sourceTrackID == entry.path
                    || ($0.title == entry.title && (entry.artist.isEmpty || $0.artist == entry.artist))
            }), seen.insert(hit.id).inserted {
                // 同一首在 m3u 里重复出现只保留一次。
                matched.append(hit)
            }
        }
        return matched
    }

    // 备份/恢复
    public func makeBackup() -> BackupData {
        var settings: [String: String] = [
            "accent": themeAccent.rawValue,
            "crossfade": String(crossfadeSeconds),
            "eq": eqSettings.presetName,
            "gapless": gaplessEnabled ? "1" : "0",
            "autoMix": autoMixEnabled ? "1" : "0"
        ]
        if let data = try? JSONEncoder().encode(eqSettings),
           let json = String(data: data, encoding: .utf8) {
            settings["eqSettings"] = json
        }
        return BackupData(favorites: favorites, recent: recent,
                          playlists: [BackupPlaylist(name: "我喜欢", tracks: favorites)],
                          settings: settings)
    }
    public func restoreBackup(_ backup: BackupData) {
        favorites = backup.favorites
        recent = backup.recent
        Self.saveTracks(favorites, "echonest.favorites")
        Self.saveTracks(recent, "echonest.recent")
        if let accent = backup.settings["accent"],
           let value = ThemeAccent(rawValue: accent) { themeAccent = value }
        if let raw = backup.settings["crossfade"], let value = Double(raw),
           value.isFinite {
            // 与设置页可选范围一致，防止坏文件写入离谱秒数。
            crossfadeSeconds = min(max(value, 0), 12)
        }
        if let json = backup.settings["eqSettings"],
           let data = json.data(using: .utf8),
           let restored = try? JSONDecoder().decode(EQSettings.self, from: data) {
            eqSettings = restored
        } else if let name = backup.settings["eq"],
                  // 旧备份只有预设名：按名字还原内置预设。
                  let preset = EQSettings.preset(named: name) {
            eqSettings = preset
        }
        if let raw = backup.settings["gapless"] { gaplessEnabled = raw == "1" }
        if let raw = backup.settings["autoMix"] { autoMixEnabled = raw == "1" }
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

    // 下载管理（cancelQueuedDownload 在 AppModel 真取消）
    public var downloadedBytes: Int64 {
        downloadedTracks.reduce(0) { sum, track in
            let url = LocalMusicSource.libraryDirectory
                .appendingPathComponent(track.sourceTrackID)
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            return sum + size
        }
    }
}

extension AppModel {
    // MARK: - 自动/手动匹配（导入、云盘、播放页）

    /// 匹配查询：歌手未知（云盘歌常见 artist=云盘/未知艺术家）时
    /// 按文件名「歌手-歌名」拆；歌名带歌手前缀时去掉前缀。
    public static func matchQuery(for track: Track) -> (title: String, artist: String)? {
        var title = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
        var artist = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let unknownArtists: Set<String> = ["", "未知艺术家", "未知歌手", "云盘",
                                           "Unknown Artist", "unknown"]
        if unknownArtists.contains(artist) {
            artist = ""
            for separator in [" - ", " – ", " — ", "-", "–", "—"] {
                let parts = title.components(separatedBy: separator)
                guard parts.count >= 2 else { continue }
                let name = parts[0].trimmingCharacters(in: .whitespaces)
                let song = parts.dropFirst().joined(separator: separator)
                    .trimmingCharacters(in: .whitespaces)
                if !name.isEmpty, !song.isEmpty, name.count <= 40 {
                    artist = name; title = song
                }
                break
            }
        } else {
            for separator in [" - ", " – ", " — ", "-", "–", "—"] {
                let prefix = artist + separator
                if title.hasPrefix(prefix) {
                    title = String(title.dropFirst(prefix.count))
                        .trimmingCharacters(in: .whitespaces)
                    break
                }
            }
        }
        // 「歌手《歌名》」写法
        if let open = title.range(of: "《"), let close = title.range(of: "》"),
           open.lowerBound < close.lowerBound {
            let inside = String(title[open.upperBound..<close.lowerBound])
                .trimmingCharacters(in: .whitespaces)
            let before = String(title[..<open.lowerBound])
                .trimmingCharacters(in: CharacterSet.whitespaces
                    .union(CharacterSet(charactersIn: "-–—")))
            if !inside.isEmpty {
                if artist.isEmpty, !before.isEmpty { artist = before }
                title = inside
            }
        }
        guard !title.isEmpty, !artist.isEmpty else { return nil }
        return (title, artist)
    }

    public func matchedMetadata(for track: Track) -> MatchedMetadata? {
        MatchedMetadataStore.shared.matched(for: track.id)
    }

    /// 批量自动匹配（导入/云盘扫描后）：后台逐首、分级判定过才套，
    /// 没时长也匹配（云盘歌大量没时长，以前整批被跳过是没封面主因）；
    /// 已完整匹配的跳过，只补到封面没歌词的（partial 且自动套的）
    /// 允许再试补歌词；近 7 天试过的由尝试记录拦，不重复打接口。
    public func scheduleAutoMatch(_ tracks: [Track]) {
        let eligible = tracks.filter { track in
            guard track.sourceID == localSource.id
                    || Self.isCloudSourceID(track.sourceID)
                    || Self.isAppleMusicSourceID(track.sourceID),
                  Self.matchQuery(for: track) != nil else { return false }
            guard let matched = matchedMetadata(for: track) else { return true }
            // 已有歌词但没自带译文的外文歌也再匹配补译文；
            // 旧错封面已失效（coverFile 被清）的重新全网搜封面。
            return (matched.partial == true && matched.auto)
                || (matched.auto && matched.coverFile == nil)
                || (matched.auto && matched.lyricsTranslationText == nil
                    && matched.lyricsText != nil)
        }
        guard !eligible.isEmpty else { return }
        MatchedMetadataStore.shared.enqueueAutoMatch(eligible) { [weak self] batch in
            guard let self else { return 0 }
            var matched = 0
            self.beginMatchedBatch()
            for track in batch {
                if await self.autoMatch(track) { matched += 1 }
                try? await Task.sleep(nanoseconds: 350_000_000)
            }
            self.endMatchedBatch()
            MatchedMetadataStore.shared.flushPersist()
            // 后台自动匹配静默完成：封面/歌词补上后列表自己刷新，
            // 不弹完成提示（以前每批都弹“本地导入”弹窗，很烦）。
            return matched
        }
    }

    /// 单首自动匹配：分级判定（见 OnlineMetadataService.autoMatchTier），
    /// 没时长也判；整首判定不过时退封面兜底（歌名核心+主歌手对上
    /// 就先把封面补上，记 partial，之后还能再补歌词）。
    /// 查不到记一次尝试，7 天内不重试（手动匹配不受限）。
    /// 指纹带匹配规则版本，规则升级后旧失败记录自动失效全量重试。
    @discardableResult
    public func autoMatch(_ track: Track,
                          durationOverride: Double? = nil) async -> Bool {
        guard track.sourceID == localSource.id
                || Self.isCloudSourceID(track.sourceID)
                || Self.isAppleMusicSourceID(track.sourceID),
              let query = Self.matchQuery(for: track) else { return false }
        if let matched = matchedMetadata(for: track),
           !((matched.partial == true && matched.auto)
             || (matched.auto && matched.coverFile == nil)
             || (matched.auto && matched.lyricsTranslationText == nil
                 && matched.lyricsText != nil)) { return false }
        let duration = durationOverride ?? track.durationSeconds.map(Double.init)
        let fingerprint = "v55-cover|\(query.artist)|\(query.title)|\(track.album ?? "")|\(duration.map { Int($0.rounded()) } ?? -1)"
        if MatchedMetadataStore.shared.recentlyAttempted(
            trackID: track.id, fingerprint: fingerprint) { return false }
        MatchedMetadataStore.shared.recordAttempt(
            trackID: track.id, fingerprint: fingerprint)
        let service = OnlineMetadataService()
        guard let candidates = try? await service.searchCandidates(
            title: query.title, artist: query.artist, duration: duration,
            album: track.album)
        else { return false }
        if let candidate = OnlineMetadataService.autoMatchCandidate(
            title: query.title, artist: query.artist,
            duration: duration, album: track.album, from: candidates) {
            return await applyOnlineCandidate(candidate, to: track, auto: true,
                                              quiet: true, coverPool: candidates)
        }
        // 文件名/标签把歌手歌名写反的（歌名=歌手名、歌手=歌名）：
        // 反过来查，判定过才套用纠正，查不中不动。
        if let swappedCandidates = try? await service.searchCandidates(
                title: query.artist, artist: query.title, duration: duration),
           let swapped = OnlineMetadataService.autoMatchCandidate(
                title: query.artist, artist: query.title,
                duration: duration, from: swappedCandidates) {
            return await applyOnlineCandidate(swapped, to: track, auto: true, quiet: true)
        }
        // 封面兜底：整首没判过也先补封面，不让列表一片空白。
        if matchedMetadata(for: track)?.coverFile == nil,
           let cover = OnlineMetadataService.coverCandidate(
                title: query.title, artist: query.artist,
                duration: duration, album: track.album, from: candidates) {
            return await applyOnlineCandidate(cover, to: track, auto: true,
                                              quiet: true, coverPool: candidates)
        }
        return false
    }

    /// 套用候选（手动选的或自动严格匹配的）：歌词+封面+信息一起补。
    /// 本地歌写覆盖层/自定义封面/同名 .lrc；云盘歌写匹配记录+
    /// 更新索引里的歌名/歌手/专辑，封面歌词存本机，下次直接用。
    @discardableResult
    public func applyOnlineCandidate(_ candidate: MetadataCandidate, to track: Track,
                                     auto: Bool = false, quiet: Bool = false,
                                     coverPool: [MetadataCandidate]? = nil) async -> Bool {
        let service = OnlineMetadataService()
        let online = try? await service.lyrics(for: candidate)
        let existing = matchedMetadata(for: track)
        // 再匹配补歌词时别把已有的歌词/封面冲掉。
        let lyricsText = online?.syncedLyrics ?? online?.plainLyrics
            ?? existing?.lyricsText
        let lyricsTranslationText = online?.translatedLyrics
            ?? existing?.lyricsTranslationText
        func downloadCover(_ url: URL) async -> Data? {
            guard let (data, response) = try? await URLSession.shared.data(from: url),
                  (response as? HTTPURLResponse).map(
                    { (200..<300).contains($0.statusCode) }) ?? false,
                  data.count > 100, data.count < 5_000_000,
                  Self.isImageData(data) else { return nil }
            return data
        }
        // 封面单独严判：自动套时候选自己的图也要过 coverCandidate
        // （专辑/时长/歧义），不过就从全网候选池里另挑严判过的，
        // 还没有就占位，绝不拿近似图凑。手动选的按用户选择。
        var coverImageData: Data?
        if auto {
            let pool = coverPool ?? [candidate]
            if let cover = OnlineMetadataService.coverCandidate(
                    title: candidate.title, artist: candidate.artist,
                    duration: track.durationSeconds.map(Double.init)
                        ?? candidate.durationSeconds,
                    album: track.album ?? candidate.album, from: pool),
               let url = cover.artworkURL {
                coverImageData = await downloadCover(url)
            }
            if coverImageData == nil, coverPool == nil,
               let candidates = try? await service.searchCandidates(
                    title: candidate.title, artist: candidate.artist,
                    duration: candidate.durationSeconds, album: track.album),
               let cover = OnlineMetadataService.coverCandidate(
                    title: candidate.title, artist: candidate.artist,
                    duration: candidate.durationSeconds, album: track.album,
                    from: candidates),
               let url = cover.artworkURL {
                coverImageData = await downloadCover(url)
            }
        } else {
            // 手动选的候选没封面（LRCLIB 等）或封面下载失败：
            // 按候选歌名+歌手+专辑+时长全网找同歌封面补上。
            if let url = candidate.artworkURL {
                coverImageData = await downloadCover(url)
            }
            if coverImageData == nil,
               let candidates = try? await service.searchCandidates(
                    title: candidate.title, artist: candidate.artist,
                    duration: candidate.durationSeconds,
                    album: candidate.album ?? track.album) {
                let cover = OnlineMetadataService.coverCandidate(
                        title: candidate.title, artist: candidate.artist,
                        duration: candidate.durationSeconds,
                        album: candidate.album ?? track.album,
                        from: candidates)
                    ?? OnlineMetadataService.artworkDonor(
                        for: candidate, from: candidates)
                if let url = cover?.artworkURL {
                    coverImageData = await downloadCover(url)
                }
            }
        }
        var coverFile: String? = existing?.coverFile
        if track.sourceID == localSource.id {
            if let updated = try? await localSource.updateMetadata(
                track, title: candidate.title, artist: candidate.artist,
                album: candidate.album ?? track.album) {
                localTracks = updated
            }
            if let coverImageData {
                // 本地内嵌/手动封面优先：自动匹配的网图不盖可信封面，
                // 只存匹配记录备查；没可信封面才套网图（标 auto）。
                coverFile = MatchedMetadataStore.shared.saveCover(
                    coverImageData, trackID: track.id)
                let trustedCover = auto ? await localSource.hasTrustedCover(track) : false
                if !trustedCover {
                    if let updated = try? await localSource.setCustomCover(
                        track, imageData: coverImageData, isAuto: auto) {
                        localTracks = updated
                    }
                }
                await invalidateLocalCoverCache(track)
            }
            if let lyricsText {
                _ = try? await localSource.importLyrics(track, text: lyricsText)
            }
            if let updated = localTracks.first(where: { $0.id == track.id }) {
                syncEditedLocalTrack(updated)
            }
        } else if Self.isCloudSourceID(track.sourceID) {
            if let coverImageData {
                coverFile = MatchedMetadataStore.shared.saveCover(
                    coverImageData, trackID: track.id)
            }
            coverFile = coverFile ?? existing?.coverFile
            let updated = Track(
                id: track.id, title: candidate.title, artist: candidate.artist,
                sourceID: track.sourceID, sourceTrackID: track.sourceTrackID,
                album: candidate.album ?? track.album,
                durationSeconds: track.durationSeconds,
                coverArtID: track.coverArtID, albumID: track.albumID,
                artistID: track.artistID,
                trackNumber: candidate.trackNumber ?? track.trackNumber,
                year: candidate.releaseYear ?? track.year,
                genre: candidate.genre ?? track.genre)
            applyMatchedCloudTrack(updated)
        } else if Self.isAppleMusicSourceID(track.sourceID) {
            // Apple Music 不改曲目信息，歌词/封面存本机匹配记录，
            // 下次播放/列表直接用（落到下面统一 save）。
            if let coverImageData {
                coverFile = MatchedMetadataStore.shared.saveCover(
                    coverImageData, trackID: track.id)
            }
            coverFile = coverFile ?? existing?.coverFile
        } else {
            // 服务器歌不改信息，只在正播时补歌词。
            if currentTrack?.id == track.id, let online {
                applyMatchedToCurrent(trackID: track.id,
                                      coverData: coverImageData,
                                      lyrics: online.lyrics)
            }
            if !quiet {
                importNotice = lyricsText != nil
                    ? "已匹配歌词：\(candidate.artist) - \(candidate.title)"
                    : "已匹配：\(candidate.artist) - \(candidate.title)（无歌词）"
            }
            return true
        }
        MatchedMetadataStore.shared.save(MatchedMetadata(
            candidate: candidate, lyricsText: lyricsText,
            lyricsTranslationText: lyricsTranslationText,
            coverFile: coverFile, auto: auto, date: Date(),
            // 没补到歌词记 partial，自动套的之后允许再匹配补齐。
            partial: lyricsText == nil,
            coverRuleVersion: 54), for: track.id)
        if !quiet { MatchedMetadataStore.shared.flushPersist() }
        if coverImageData != nil {
            // 清封面负缓存并刷列表，不然刚补的封面半小时内不显示。
            await invalidateLocalCoverCache(track)
        }
        if currentTrack?.id == track.id {
            applyMatchedToCurrent(trackID: track.id,
                                  coverData: coverImageData,
                                  lyrics: online?.lyrics)
        }
        if !quiet {
            importNotice = lyricsText != nil
                ? "已匹配：\(candidate.artist) - \(candidate.title)（含歌词）"
                : "已匹配：\(candidate.artist) - \(candidate.title)（无歌词）"
        }
        return true
    }
}

/// 一首歌的匹配结果（云盘歌封面/歌词存本机，重启还在）。
public struct MatchedMetadata: Codable, Equatable {
    public var candidate: MetadataCandidate
    public var lyricsText: String?
    /// 源自带译文 LRC（tlyric/trans），重启还在。
    public var lyricsTranslationText: String?
    public var coverFile: String?
    public var auto: Bool
    public var date: Date
    /// 只补到一部分（没歌词）：自动套的允许之后再匹配补齐。
    public var partial: Bool?
    /// 封面判定规则版本：旧规则自动套的封面可能串图，
    /// 版本不对的自动封面失效重搜（手动选的不动）。
    public var coverRuleVersion: Int?
}

/// 匹配记录存储：Documents/echonest-matched.json + 封面目录。
/// 只在主线程用（AppModel 是 MainActor）。
@MainActor
final class MatchedMetadataStore {
    static let shared = MatchedMetadataStore()

    private struct Attempt: Codable {
        var fingerprint: String
        var date: Date
    }
    private struct FileData: Codable {
        var matched: [String: MatchedMetadata] = [:]
        var attempts: [String: Attempt] = [:]
    }

    private var data: FileData
    private var pending: [Track] = []
    private var worker: Task<Void, Never>?

    private static var fileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("echonest-matched.json")
    }
    private static var coversDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("echonest-matched-covers", isDirectory: true)
    }

    private init() {
        if let raw = try? Data(contentsOf: Self.fileURL),
           let decoded = try? JSONDecoder().decode(FileData.self, from: raw) {
            data = decoded
        } else {
            data = FileData()
        }
        // 旧规则自动套的封面可能串图：失效重搜（歌词保留，
        // 手动选的封面不动）。尝试记录一并清，升级后立刻重匹配。
        var migrated = false
        for (trackID, matched) in data.matched
        where matched.auto && matched.coverRuleVersion != 54
            && matched.coverFile != nil {
            if let file = matched.coverFile {
                try? FileManager.default.removeItem(
                    at: Self.coversDirectory.appendingPathComponent(file))
            }
            data.matched[trackID]?.coverFile = nil
            migrated = true
        }
        if migrated {
            data.attempts = [:]
            persist()
        }
    }

    /// 落盘合并+后台：自动匹配逐首 recordAttempt/save，若每首在
    /// 主线程全量编码写盘（记录带歌词，900 首越写越大）界面必卡。
    private var persistTask: Task<Void, Never>?
    private let persistQueue = DispatchQueue(
        label: "echonest.matched-persist", qos: .utility)
    private func persist() {
        persistTask?.cancel()
        persistTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            self?.writePersisted()
        }
    }
    func flushPersist() {
        persistTask?.cancel()
        persistTask = nil
        writePersisted()
    }
    private func writePersisted() {
        let snapshot = data
        let url = Self.fileURL
        persistQueue.async {
            if let raw = try? JSONEncoder().encode(snapshot) {
                try? raw.write(to: url, options: .atomic)
            }
        }
    }

    func matched(for trackID: String) -> MatchedMetadata? { data.matched[trackID] }

    func save(_ matched: MatchedMetadata, for trackID: String) {
        data.matched[trackID] = matched
        // partial 保留尝试记录，7 天后再补歌词，不每次扫描都打接口。
        if matched.partial != true { data.attempts[trackID] = nil }
        albumCoverIndex = nil
        persist()
    }

    func recentlyAttempted(trackID: String, fingerprint: String) -> Bool {
        guard let attempt = data.attempts[trackID],
              attempt.fingerprint == fingerprint else { return false }
        return Date().timeIntervalSince(attempt.date) < 7 * 24 * 3600
    }

    func recordAttempt(trackID: String, fingerprint: String) {
        data.attempts[trackID] = Attempt(fingerprint: fingerprint, date: Date())
        persist()
    }

    func saveCover(_ imageData: Data, trackID: String) -> String? {
        let dir = Self.coversDirectory
        do {
            try FileManager.default.createDirectory(
                at: dir, withIntermediateDirectories: true)
        } catch { return nil }
        // 文件名用 trackID 的 FNV-1a 哈希：旧版把标点全换下划线，
        // 云盘路径 a/b 与 a_b 会撞同一文件串图。
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in trackID.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        let name = String(hash, radix: 16) + ".img"
        do {
            try imageData.write(
                to: dir.appendingPathComponent(name), options: .atomic)
        } catch { return nil }
        return name
    }

    func coverData(for trackID: String) -> Data? {
        guard let file = data.matched[trackID]?.coverFile else { return nil }
        return coverFileData(file)
    }

    private func coverFileData(_ file: String) -> Data? {
        guard let image = try? Data(contentsOf:
                Self.coversDirectory.appendingPathComponent(file)),
              !image.isEmpty else { return nil }
        return image
    }

    /// 封面复用索引：只给同歌手+同专辑的其他歌用（专辑封面
    /// 本来就同图）；同专辑出现多张不同图时歧义不用。
    /// 以前「歌手只有一个封面就给该歌手所有歌」是串图来源，已删。
    private var albumCoverIndex: [String: String]?
    private func rebuildCoverIndex() {
        var filesByAlbum: [String: Set<String>] = [:]
        for matched in data.matched.values {
            guard let file = matched.coverFile,
                  !matched.auto || matched.coverRuleVersion == 54,
                  let albumName = matched.candidate.album,
                  OnlineMetadataService.knownAlbum(albumName) != nil
            else { continue }
            let artist = OnlineMetadataService.normalizedForMatching(
                matched.candidate.artist)
            guard !artist.isEmpty else { continue }
            let key = artist + "|" + OnlineMetadataService
                .normalizedForMatching(albumName)
            filesByAlbum[key, default: []].insert(file)
        }
        albumCoverIndex = filesByAlbum.compactMapValues {
            $0.count == 1 ? $0.first : nil
        }
    }

    func coverData(for track: Track) -> Data? {
        if let own = coverData(for: track.id) { return own }
        guard let albumName = track.album,
              OnlineMetadataService.knownAlbum(albumName) != nil
        else { return nil }
        if albumCoverIndex == nil { rebuildCoverIndex() }
        let artist = OnlineMetadataService.normalizedForMatching(track.artist)
        guard !artist.isEmpty,
              let file = albumCoverIndex?[
                artist + "|" + OnlineMetadataService
                    .normalizedForMatching(albumName)]
        else { return nil }
        return coverFileData(file)
    }

    func lyrics(for trackID: String) -> Lyrics? {
        guard let matched = data.matched[trackID],
              let text = matched.lyricsText,
              !text.isEmpty else { return nil }
        return Lyrics.parseSyncedOrPlain(text)?
            .withTranslatedRawText(matched.lyricsTranslationText)
    }

    /// 自动匹配队列：一次跑一批，跑的时候新来的排队，不并发打接口。
    func enqueueAutoMatch(_ tracks: [Track],
                          work: @escaping @MainActor ([Track]) async -> Int) {
        let known = Set(pending.map(\.id))
        pending += tracks.filter { !known.contains($0.id) }
        guard worker == nil else { return }
        worker = Task { @MainActor [weak self] in
            while let self, !self.pending.isEmpty {
                let batch = self.pending
                self.pending = []
                _ = await work(batch)
            }
            self?.worker = nil
        }
    }
}
