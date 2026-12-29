import SwiftUI
import PlaybackCore
import UniformTypeIdentifiers

struct EQSettingsView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Form {
            Section {
                Toggle("启用均衡器", isOn: Binding(
                    get: { model.eqSettings.enabled },
                    set: { model.eqSettings = model.eqSettings.settingEnabled($0) }))
                Picker("预设", selection: Binding(
                    get: { model.eqSettings.presetName },
                    set: { name in
                        let next = model.eqSettings.selectingPreset(named: name)
                        if next != model.eqSettings { model.eqSettings = next }
                    })) {
                    ForEach(EQSettings.presets, id: \.presetName) {
                        Text($0.presetName).tag($0.presetName)
                    }
                    Text(EQSettings.customName).tag(EQSettings.customName)
                }
            }
            Section("10 段增益 (dB)") {
                ForEach(0..<EQSettings.bandCount, id: \.self) { band in
                    HStack {
                        Text(bandLabel(band)).font(.caption).frame(width: 52, alignment: .leading)
                        Slider(value: Binding(
                            get: { model.eqSettings.gains[band] },
                            set: { model.eqSettings = model.eqSettings.settingGain($0, band: band) }),
                               in: EQSettings.gainRange, step: 0.5)
                        Text("\(model.eqSettings.gains[band], specifier: "%.1f")")
                            .font(.caption.monospacedDigit()).frame(width: 36)
                    }
                }
            }
        }
        .echoFormBackdrop()
        .navigationTitle("均衡器").navigationBarTitleDisplayMode(.inline)
    }
    private func bandLabel(_ band: Int) -> String {
        let f = EQSettings.bandFrequencies[band]
        return f >= 1000 ? "\(Int(f / 1000))kHz" : "\(Int(f))Hz"
    }
}

struct SleepTimerView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Form {
            Section {
                if let end = model.sleepEndDate {
                    Text("将在 \(end, style: .time) 停止播放")
                    LabeledContent("剩余") { Text(end, style: .relative) }
                } else if model.sleepAfterTrack {
                    Text("当前歌曲播完后停止")
                } else {
                    Text("未开启").foregroundStyle(.secondary)
                }
            }
            Section {
                ForEach([5, 10, 15, 30, 45, 60, 90], id: \.self) { minutes in
                    Button("\(minutes) 分钟后停止") { model.setSleepTimer(minutes: minutes) }
                }
                Button("播完当前歌曲停止") { model.setSleepAfterTrack() }
                Button("关闭定时", role: .destructive) { model.setSleepTimer(minutes: nil) }
            }
        }
        .echoFormBackdrop()
        .navigationTitle("睡眠定时").navigationBarTitleDisplayMode(.inline)
    }
}

struct StatsView: View {
    @ObservedObject var model: AppModel
    @State private var period: StatsPeriod = .week
    /// 清空统计前的二次确认（不可撤销的破坏性操作）。
    @State private var confirmReset = false

    /// 缓存 formatter：DateFormatter 初始化很贵，逐行新建会拖慢列表滚动。
    private static let monthlyFormatter = makeFormatter("yyyy 年 M 月")
    private static let dailyFormatter = makeFormatter("M 月 d 日 EEE")
    private static func makeFormatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = format
        return formatter
    }

    /// 总览统计块：彩色图标 + 圆体数字 + 说明文字。
    private func statTile(_ icon: String, _ tint: Color,
                          _ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            EchoGlyphTile(systemName: icon, tint: tint, side: 26)
            Text(value)
                .font(.system(.title3, design: .rounded, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(EchoTheme.surface,
                    in: RoundedRectangle(cornerRadius: EchoTheme.radiusTile,
                                         style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: EchoTheme.radiusTile, style: .continuous)
                .strokeBorder(EchoTheme.hairline, lineWidth: 0.6)
        }
        .accessibilityElement(children: .combine)
    }

    var body: some View {
        let store = model.statsStore
        let summary = store.summary(period: period)
        Form {
            Section {
                Picker("周期", selection: $period) {
                    ForEach(StatsPeriod.allCases, id: \.self) { item in
                        Text(item.displayName).tag(item)
                    }
                }
                .pickerStyle(.segmented)
            }
            if summary.playCount == 0 {
                Section {
                    Text("\(period.displayName)还没有播放记录，听歌后这里按真实记录统计。")
                        .foregroundStyle(.secondary)
                }
            } else {
                Section("总览") {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10),
                                        GridItem(.flexible(), spacing: 10)],
                              spacing: 10) {
                        statTile("clock.fill", Color(red: 0.20, green: 0.56, blue: 0.92),
                                 durationText(summary.listenedSeconds), "听歌时长")
                        statTile("play.circle.fill", Color(red: 0.95, green: 0.36, blue: 0.36),
                                 "\(summary.playCount) 次", "播放次数")
                        statTile("music.note", Color(red: 0.66, green: 0.36, blue: 0.90),
                                 "\(summary.distinctTracks) 首", "听过的歌")
                        statTile("person.2.fill", Color(red: 0.22, green: 0.72, blue: 0.46),
                                 "\(summary.distinctArtists) 位", "听过的歌手")
                        statTile("calendar", Color(red: 0.97, green: 0.64, blue: 0.16),
                                 "\(summary.activeDays) 天", "听歌天数")
                    }
                    .padding(.vertical, 4)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16,
                                              bottom: 4, trailing: 16))
                }
                Section(summary.bucketsAreMonthly ? "逐月" : "逐日") {
                    ForEach(summary.buckets) { bucket in
                        HStack {
                            Text(bucketLabel(bucket.date, monthly: summary.bucketsAreMonthly))
                            Spacer()
                            Text(bucket.playCount == 0 ? "—"
                                 : "\(bucket.playCount) 次 · \(durationText(bucket.totalListenedSeconds))")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Section("最常听的歌") {
                    ForEach(Array(summary.topTracks.enumerated()), id: \.element.id) { index, stat in
                        HStack {
                            Text("\(index + 1)").foregroundStyle(.secondary)
                                .frame(width: 24, alignment: .leading)
                            VStack(alignment: .leading) {
                                Text(stat.title).lineLimit(1)
                                Text(stat.artist).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("\(stat.playCount) 次 · \(durationText(stat.totalListenedSeconds))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Section("最常听的歌手") {
                    ForEach(Array(summary.topArtists.enumerated()), id: \.element.id) { index, stat in
                        HStack {
                            Text("\(index + 1)").foregroundStyle(.secondary)
                                .frame(width: 24, alignment: .leading)
                            VStack(alignment: .leading) {
                                Text(stat.artist).lineLimit(1)
                                Text("\(stat.trackCount) 首歌").font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("\(stat.playCount) 次 · \(durationText(stat.totalListenedSeconds))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if !summary.topAlbums.isEmpty {
                    Section("最常听的专辑") {
                        ForEach(Array(summary.topAlbums.enumerated()), id: \.element.id) { index, stat in
                            HStack {
                                Text("\(index + 1)").foregroundStyle(.secondary)
                                    .frame(width: 24, alignment: .leading)
                                VStack(alignment: .leading) {
                                    Text(stat.album).lineLimit(1)
                                    Text(stat.artist).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("\(stat.playCount) 次 · \(durationText(stat.totalListenedSeconds))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            Section {
                Text("口径：歌曲实际开始播放记 1 次；时长只算实际播放推进的秒数，暂停、缓冲和拖动跳过的部分不计。数据只存在本机。")
                    .font(.caption).foregroundStyle(.secondary)
                if store.legacyStatsDiscarded {
                    Text("旧版本统计口径有误，旧数据已备份并清零，从现在起按真实记录统计。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button("清空统计", role: .destructive) {
                    confirmReset = true
                }
                .frame(minHeight: 44)
                .accessibilityHint("清空前会先确认")
            }
        }
        .echoFormBackdrop()
        .navigationTitle("听歌报告").navigationBarTitleDisplayMode(.inline)
        .id(model.statsRevision)
        .confirmationDialog("清空全部听歌统计？", isPresented: $confirmReset,
                            titleVisibility: .visible) {
            Button("清空统计", role: .destructive) {
                store.reset()
                model.statsRevision += 1
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("所有周期的播放次数与时长记录都会清除，无法恢复。")
        }
    }

    private func bucketLabel(_ date: Date, monthly: Bool) -> String {
        let formatter = monthly ? Self.monthlyFormatter : Self.dailyFormatter
        return formatter.string(from: date)
    }

    private func durationText(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        if total < 60 { return "\(total) 秒" }
        if total < 3600 { return "\(total / 60) 分钟" }
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        return minutes == 0 ? "\(hours) 小时" : "\(hours) 小时 \(minutes) 分钟"
    }
}

struct FolderBrowseView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        List { folderRows(model.localFolderTree, depth: 0) }
            .echoFormBackdrop()
            .navigationTitle("文件夹").navigationBarTitleDisplayMode(.inline)
            .overlay {
                if model.localTracks.isEmpty {
                    Text("还没有本地歌曲").foregroundStyle(.secondary)
                }
            }
    }
    private func folderRows(_ node: AppModel.FolderNode, depth: Int) -> AnyView {
        AnyView(folderRowsContent(node, depth: depth))
    }
    @ViewBuilder
    private func folderRowsContent(_ node: AppModel.FolderNode, depth: Int) -> some View {
        ForEach(node.folders) { folder in
            DisclosureGroup {
                folderRows(folder, depth: depth + 1)
            } label: {
                Label(folder.name, systemImage: "folder")
            }
        }
        ForEach(node.tracks) { track in
            Button {
                Task { await model.play(track, in: node.tracks) }
            } label: {
                HStack {
                    Image(systemName: "music.note").foregroundStyle(.secondary)
                    VStack(alignment: .leading) {
                        Text(track.title).lineLimit(1)
                        Text("\(track.artist) · \(model.rowQualityText(for: track))").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

struct BatchEditView: View {
    @ObservedObject var model: AppModel
    @State private var selected: Set<String> = []
    @State private var artist = ""
    @State private var album = ""
    var body: some View {
        Form {
            Section("改成（留空不改）") {
                TextField("歌手", text: $artist)
                TextField("专辑", text: $album)
                Button("应用到选中的 \(selected.count) 首") {
                    let tracks = model.localTracks.filter { selected.contains($0.id) }
                    Task {
                        await model.batchEditLocal(
                            tracks: tracks,
                            artist: artist.isEmpty ? nil : artist,
                            album: album.isEmpty ? nil : album)
                        // 应用完成后的曲目 id 可能因标签变化而变化，旧选择作废。
                        selected.removeAll()
                    }
                }
                .disabled(selected.isEmpty || (artist.isEmpty && album.isEmpty))
            }
            Section("本地歌曲") {
                ForEach(model.localTracks) { track in
                    Button {
                        if selected.contains(track.id) { selected.remove(track.id) }
                        else { selected.insert(track.id) }
                    } label: {
                        HStack {
                            Image(systemName: selected.contains(track.id)
                                  ? "checkmark.circle.fill" : "circle")
                            VStack(alignment: .leading) {
                                Text(track.title).lineLimit(1)
                                Text("\(track.artist) · \(model.rowQualityText(for: track))").font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .echoFormBackdrop()
        .navigationTitle("批量编辑标签").navigationBarTitleDisplayMode(.inline)
    }
}

struct DownloadsManageView: View {
    @ObservedObject var model: AppModel
    @State private var downloadedBytes: Int64 = 0
    var body: some View {
        Form {
            Section("已下载") {
                LabeledContent("歌曲", value: "\(model.downloadedTracks.count) 首")
                LabeledContent("占用", value: ByteCountFormatter.string(
                    fromByteCount: downloadedBytes, countStyle: .file))
                ForEach(model.downloadedTracks) { track in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(track.title).lineLimit(1)
                            Text("\(track.artist) · \(model.rowQualityText(for: track))").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(role: .destructive) {
                            Task { await model.deleteLocal(track) }
                        } label: {
                            Image(systemName: "trash")
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("删除下载 \(track.title)")
                    }
                }
            }
            Section("下载队列") {
                Toggle("暂停下载", isOn: $model.downloadsPaused)
                if let active = model.activeDownloadTrack {
                    HStack {
                        Text("正在下载：\(active.title)").lineLimit(1); Spacer()
                        Button("取消") { model.cancelQueuedDownload(active) }
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                }
                if model.downloadQueueTracks.isEmpty && model.activeDownloadTrack == nil {
                    Text("队列为空").foregroundStyle(.secondary)
                }
                ForEach(model.downloadQueueTracks) { track in
                    HStack {
                        Text(track.title).lineLimit(1); Spacer()
                        Button("取消") { model.cancelQueuedDownload(track) }
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                }
            }
        }
        .echoFormBackdrop()
        .navigationTitle("离线下载").navigationBarTitleDisplayMode(.inline)
        .task(id: model.downloadedTracks.map(\.id).joined(separator: "|")) {
            downloadedBytes = model.downloadedBytes
        }
    }
}

struct BackupM3UView: View {
    @ObservedObject var model: AppModel
    @State private var exportingM3U = false
    @State private var exportingBackup = false
    @State private var importing = false
    var body: some View {
        Form {
            Section("歌单 m3u") {
                Button("导出我喜欢为 m3u") { exportingM3U = true }
                Button("导入 m3u 并播放匹配到的歌") { importing = true }
                Text("导入按路径或歌名+歌手匹配曲库里已有的歌，匹配不到的跳过。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("备份恢复") {
                Button("导出备份（收藏/最近/设置）") { exportingBackup = true }
                Button("导入备份恢复") { importing = true }
            }
        }
        .echoFormBackdrop()
        .navigationTitle("导入导出与备份").navigationBarTitleDisplayMode(.inline)
        .fileExporter(isPresented: $exportingM3U,
                      document: TextDocument(text: model.exportM3U(tracks: model.favorites)),
                      contentType: .plainText, defaultFilename: "echonest-favorites.m3u") { _ in }
        .fileExporter(isPresented: $exportingBackup,
                      document: TextDocument(text: (try? model.makeBackup().encode())
                          .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"),
                      contentType: .json, defaultFilename: "echonest-backup.json") { _ in }
        .fileImporter(isPresented: $importing,
                      allowedContentTypes: [.plainText, .json, .data]) { result in
            guard let url = try? result.get() else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else { return }
            if let backup = try? BackupData.decode(from: data) {
                model.restoreBackup(backup)
            } else if let text = String(data: data, encoding: .utf8) {
                let matched = model.importM3U(text: text)
                if let first = matched.first {
                    Task { await model.play(first, in: matched) }
                } else {
                    model.importNotice = "m3u 里没有匹配到曲库中的歌"
                }
            }
        }
    }
}

struct TextDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText, .json] }
    var text: String
    init(text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws {
        text = configuration.file.regularFileContents
            .flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

struct WiFiTransferView: View {
    @ObservedObject var model: AppModel
    @StateObject private var server = WiFiTransferServer()
    /// 点了开启后等监听就绪的过渡态：避免用户面对一个没反应的按钮连点。
    @State private var starting = false
    /// 开启尝试的代次：延时兜底只认最后一次尝试。
    @State private var startAttempt = 0
    var body: some View {
        Form {
            Section {
                if server.isRunning {
                    if server.urlText.isEmpty {
                        Label("没找到局域网地址，确认手机已连上 Wi-Fi 再试",
                              systemImage: "wifi.exclamationmark")
                            .foregroundStyle(.orange)
                        Text("访问码 \(server.accessCode)").foregroundStyle(.secondary)
                    } else {
                        Text("在同一 Wi-Fi 的电脑/手机浏览器打开：")
                        Text(server.urlText).font(.headline.monospaced())
                            .textSelection(.enabled)
                        Text("访问码 \(server.accessCode)").foregroundStyle(.secondary)
                    }
                    Button("停止", role: .destructive) {
                        startAttempt += 1
                        starting = false
                        server.stop()
                    }
                } else {
                    Button {
                        starting = true
                        startAttempt += 1
                        let attempt = startAttempt
                        server.start { urls in
                            Task { @MainActor in await model.importLocal(urls) }
                        }
                        // 监听起不来（端口被占等）时服务端不会回调，这里兜底复位。
                        // 只复位本次尝试，避免上一次的延时把新一轮「正在开启」提前关掉。
                        Task { @MainActor in
                            try? await Task.sleep(for: .seconds(3))
                            if attempt == startAttempt { starting = false }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            if starting {
                                ProgressView()
                            }
                            Text(starting ? "正在开启…" : "开启 Wi-Fi 传歌")
                        }
                    }
                    .disabled(starting)
                    Text("地址带 6 位访问码，没码传不进来。用完记得关。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .onChange(of: server.isRunning) { _, running in
            if running {
                startAttempt += 1
                starting = false
            }
        }
        .echoFormBackdrop()
        .navigationTitle("Wi-Fi 传歌").navigationBarTitleDisplayMode(.inline)
        .onDisappear {
            startAttempt += 1
            starting = false
            server.stop()
        }
    }
}

/// 候选封面小图：行里只拉缩略图（网易云 param=200、iTunes
/// 200x200），自下载+缩略图解码+失败重试一次。以前 AsyncImage
/// 直接拉 3000px 原图，整列候选全灰半天出不来（真机 bug）。
private struct CandidateArtworkView: View {
    let url: URL
    @State private var image: Image?
    @State private var loadedFor: URL?

    private var thumbnailURL: URL {
        var text = url.absoluteString
        if text.hasPrefix("http://") {
            text = "https://" + text.dropFirst(7)
        }
        if let host = url.host, host.hasSuffix("music.126.net") {
            if let range = text.range(
                of: "param=[0-9]+y[0-9]+", options: .regularExpression) {
                text.replaceSubrange(range, with: "param=200y200")
            } else {
                text += (text.contains("?") ? "&" : "?") + "param=200y200"
            }
        } else if let range = text.range(
            of: "[0-9]+x[0-9]+bb", options: .regularExpression) {
            text.replaceSubrange(range, with: "200x200bb")
        }
        return URL(string: text) ?? url
    }

    var body: some View {
        Color.clear
            .overlay {
                ZStack {
                    Color.secondary.opacity(0.2)
                    if let image, loadedFor == url {
                        image.resizable().scaledToFill()
                    } else {
                        Image(systemName: "music.note")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .task(id: url) {
                image = nil
                loadedFor = nil
                let wanted = url
                for attempt in 0..<2 {
                    if attempt > 0 {
                        try? await Task.sleep(
                            nanoseconds: 1_000_000_000)
                    }
                    guard !Task.isCancelled else { return }
                    if let (data, response) = try? await URLSession.shared
                        .data(from: thumbnailURL),
                       (response as? HTTPURLResponse)
                           .map({ (200..<300).contains($0.statusCode) })
                           ?? true,
                       !data.isEmpty {
                        #if canImport(UIKit)
                        let decoded = await Task.detached(priority: .utility) {
                            echoThumbnail(data, maxPixel: 200)
                        }.value
                        guard !Task.isCancelled else { return }
                        if let decoded {
                            image = Image(uiImage: decoded)
                            loadedFor = wanted
                            return
                        }
                        #else
                        _ = data
                        #endif
                    }
                }
            }
    }
}

/// 匹配歌曲页：播放页更多菜单 / 设置共用。歌名歌手可改（云盘歌
/// 文件名解析不准时手动纠），打开自动搜，点候选即套用封面/歌词/信息。
struct MatchSongView: View {
    @ObservedObject var model: AppModel
    let track: Track
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var artist: String
    @State private var candidates: [MetadataCandidate] = []
    @State private var searching = false
    @State private var applyingID: String?
    @State private var message: String?

    init(model: AppModel, track: Track) {
        self.model = model
        self.track = track
        let query = AppModel.matchQuery(for: track)
        _title = State(initialValue: query?.title ?? track.title)
        _artist = State(initialValue: query?.artist ?? track.artist)
    }

    var body: some View {
        Form {
            Section("这首歌") {
                TextField("歌名", text: $title)
                    .submitLabel(.search)
                    .onSubmit { if canSearch { search() } }
                TextField("歌手", text: $artist)
                    .submitLabel(.search)
                    .onSubmit { if canSearch { search() } }
                if let matched = model.matchedMetadata(for: track) {
                    Text("已匹配：\(matched.candidate.artist) - \(matched.candidate.title)"
                         + (matched.auto ? "（自动）" : "（手动）"))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Button(searching ? "搜索中…" : "搜索匹配") { search() }
                    .disabled(!canSearch)
                Text("自动匹配多源查找（iTunes、Deezer、MusicBrainz、LRCLIB），判定同歌才套；手动点候选按你选的套，封面、歌词、专辑一起补。")
                    .font(.footnote).foregroundStyle(.secondary)
                if let message { Text(message).foregroundStyle(.secondary) }
            }
            Section("候选") {
                if candidates.isEmpty, !searching {
                    Text("暂无候选，改歌名/歌手再搜。").foregroundStyle(.secondary)
                }
                ForEach(candidates) { candidate in
                    Button {
                        applyingID = candidate.id
                        Task {
                            let ok = await model.applyOnlineCandidate(
                                candidate, to: track)
                            applyingID = nil
                            if ok { dismiss() }
                            else { message = "匹配失败，再试一次" }
                        }
                    } label: {
                        HStack(spacing: 12) {
                            if let url = candidate.artworkURL {
                                CandidateArtworkView(url: url)
                                    .frame(width: 48, height: 48)
                            } else {
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(Color.secondary.opacity(0.2))
                                    .frame(width: 48, height: 48)
                                    .overlay {
                                        Image(systemName: "music.note")
                                            .foregroundStyle(.secondary)
                                    }
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(candidate.title).lineLimit(1)
                                Text(candidate.artist
                                     + (candidate.album.map { " · \($0)" }
                                        ?? ""))
                                    .font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Text(candidate.source.displayName
                                     + durationText(candidate)
                                     + (isStrict(candidate)
                                        ? " · 可自动匹配" : " · 手动确认"))
                                    .font(.caption2)
                                    .foregroundStyle(isStrict(candidate)
                                                     ? .green : .orange)
                            }
                            Spacer()
                            if applyingID == candidate.id {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(applyingID != nil)
                }
            }
        }
        .echoFormBackdrop()
        .navigationTitle("匹配歌曲").navigationBarTitleDisplayMode(.inline)
        .task { if candidates.isEmpty { search() } }
    }

    private var canSearch: Bool {
        !searching
            && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func search() {
        guard canSearch || searching else { return }
        searching = true; message = nil
        let queryTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let queryArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            do {
                candidates = try await OnlineMetadataService().searchCandidates(
                    title: queryTitle, artist: queryArtist,
                    duration: track.durationSeconds.map(Double.init),
                    album: track.album)
                if candidates.isEmpty { message = "没找到候选" }
            } catch {
                message = "搜索失败，检查网络再试"
            }
            searching = false
        }
    }

    private func durationText(_ candidate: MetadataCandidate) -> String {
        guard let seconds = candidate.durationSeconds else { return "" }
        let total = Int(seconds.rounded())
        return String(format: " · %d:%02d", total / 60, total % 60)
    }

    private func isStrict(_ candidate: MetadataCandidate) -> Bool {
        OnlineMetadataService.isAutoMatch(
            candidate, title: title, artist: artist,
            duration: track.durationSeconds.map(Double.init))
    }
}

struct OnlineMetadataView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        if let track = model.currentTrack {
            MatchSongView(model: model, track: track)
        } else {
            Form {
                Text("先播放一首歌，再来匹配。").foregroundStyle(.secondary)
            }
            .echoFormBackdrop()
            .navigationTitle("匹配歌曲").navigationBarTitleDisplayMode(.inline)
        }
    }
}
