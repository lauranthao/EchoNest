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
                    set: { var s = model.eqSettings; s.enabled = $0; model.eqSettings = s }))
                Picker("预设", selection: Binding(
                    get: { model.eqSettings.presetName },
                    set: { name in
                        if let preset = EQSettings.preset(named: name) {
                            var s = preset; s.enabled = model.eqSettings.enabled
                            model.eqSettings = s
                        }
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
        .navigationTitle("睡眠定时").navigationBarTitleDisplayMode(.inline)
    }
}

struct StatsView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        let store = model.statsStore
        Form {
            Section("总览") {
                LabeledContent("播放次数", value: "\(store.totalPlayCount)")
                LabeledContent("听歌时长", value: hours(store.totalListenedSeconds))
            }
            Section("最近 7 天") {
                ForEach(store.recent7Days()) { day in
                    HStack {
                        Text(day.date, style: .date)
                        Spacer()
                        Text("\(day.playCount) 次 · \(hours(day.totalListenedSeconds))")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Section("最常听的歌") {
                ForEach(store.topTracks(limit: 10)) { stat in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(stat.title).lineLimit(1)
                            Text(stat.artist).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(); Text("\(stat.playCount) 次").foregroundStyle(.secondary)
                    }
                }
            }
            Section("最常听的歌手") {
                ForEach(store.topArtists(limit: 10)) { stat in
                    HStack {
                        Text(stat.artist); Spacer()
                        Text("\(stat.playCount) 次").foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                Button("清空统计", role: .destructive) {
                    store.reset(); model.statsRevision += 1
                }
            }
        }
        .navigationTitle("听歌报告").navigationBarTitleDisplayMode(.inline)
        .id(model.statsRevision)
    }
    private func hours(_ seconds: Double) -> String {
        seconds < 3600 ? "\(Int(seconds / 60)) 分钟"
            : String(format: "%.1f 小时", seconds / 3600)
    }
}

struct FolderBrowseView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        List { folderRows(model.localFolderTree, depth: 0) }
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
                        Text(track.artist).font(.caption).foregroundStyle(.secondary)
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
                                Text(track.artist).font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("批量编辑标签").navigationBarTitleDisplayMode(.inline)
    }
}

struct DownloadsManageView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Form {
            Section("已下载") {
                LabeledContent("歌曲", value: "\(model.downloadedTracks.count) 首")
                LabeledContent("占用", value: ByteCountFormatter.string(
                    fromByteCount: model.downloadedBytes, countStyle: .file))
                ForEach(model.downloadedTracks) { track in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(track.title).lineLimit(1)
                            Text(track.artist).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(role: .destructive) {
                            Task { await model.deleteLocal(track) }
                        } label: { Image(systemName: "trash") }
                    }
                }
            }
            Section("下载队列") {
                Toggle("暂停下载", isOn: $model.downloadsPaused)
                if let active = model.activeDownloadTrack {
                    HStack {
                        Text("正在下载：\(active.title)").lineLimit(1); Spacer()
                        Button("取消") { model.cancelQueuedDownload(active) }
                    }
                }
                if model.downloadQueueTracks.isEmpty && model.activeDownloadTrack == nil {
                    Text("队列为空").foregroundStyle(.secondary)
                }
                ForEach(model.downloadQueueTracks) { track in
                    HStack {
                        Text(track.title).lineLimit(1); Spacer()
                        Button("取消") { model.cancelQueuedDownload(track) }
                    }
                }
            }
        }
        .navigationTitle("离线下载").navigationBarTitleDisplayMode(.inline)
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
    var body: some View {
        Form {
            Section {
                if server.isRunning {
                    Text("在同一 Wi-Fi 的电脑/手机浏览器打开：")
                    Text(server.urlText).font(.headline.monospaced())
                        .textSelection(.enabled)
                    Text("访问码 \(server.accessCode)").foregroundStyle(.secondary)
                    Button("停止", role: .destructive) { server.stop() }
                } else {
                    Button("开启 Wi-Fi 传歌") {
                        server.start { urls in
                            Task { @MainActor in await model.importLocal(urls) }
                        }
                    }
                    Text("地址带 6 位访问码，没码传不进来。用完记得关。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Wi-Fi 传歌").navigationBarTitleDisplayMode(.inline)
        .onDisappear { server.stop() }
    }
}

struct OnlineMetadataView: View {
    @ObservedObject var model: AppModel
    @State private var candidates: [MetadataCandidate] = []
    @State private var searching = false
    @State private var message: String?
    var body: some View {
        Form {
            Section {
                if let track = model.currentTrack {
                    Text("\(track.artist) - \(track.title)")
                    Button(searching ? "搜索中…" : "搜索在线封面/歌词/信息") {
                        searching = true; message = nil
                        Task {
                            do {
                                candidates = try await OnlineMetadataService()
                                    .searchCandidates(
                                        title: track.title, artist: track.artist,
                                        duration: track.durationSeconds.map(Double.init))
                                if candidates.isEmpty { message = "没找到候选" }
                            } catch {
                                message = "搜索失败：\(error.localizedDescription)"
                            }
                            searching = false
                        }
                    }
                    .disabled(searching)
                    Text("严格匹配歌手+歌名+时长（差≤3秒）才标「严格匹配」；其余需手动确认，匹配不上不套。")
                        .font(.footnote).foregroundStyle(.secondary)
                } else {
                    Text("先播放一首歌，再来匹配。").foregroundStyle(.secondary)
                }
                if let message { Text(message).foregroundStyle(.secondary) }
            }
            Section("候选") {
                ForEach(candidates) { candidate in
                    Button {
                        if let track = model.currentTrack {
                            Task { await model.applyOnlineCandidate(candidate, to: track) }
                        }
                    } label: {
                        HStack(spacing: 12) {
                            if let url = candidate.artworkURL {
                                AsyncImage(url: url) { image in
                                    image.resizable().scaledToFill()
                                } placeholder: { Color.secondary.opacity(0.2) }
                                .frame(width: 48, height: 48)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(candidate.title).lineLimit(1)
                                Text("\(candidate.artist) · \(candidate.album ?? "")")
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                Text(candidate.source.displayName
                                     + (isStrict(candidate) ? " · 严格匹配" : " · 手动确认"))
                                    .font(.caption2)
                                    .foregroundStyle(isStrict(candidate) ? .green : .orange)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("在线匹配").navigationBarTitleDisplayMode(.inline)
    }
    private func isStrict(_ candidate: MetadataCandidate) -> Bool {
        guard let track = model.currentTrack else { return false }
        return OnlineMetadataService.isStrictMatch(
            candidate, title: track.title, artist: track.artist,
            duration: track.durationSeconds.map(Double.init))
    }
}
