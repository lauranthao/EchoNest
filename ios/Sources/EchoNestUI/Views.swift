import Foundation
import PlaybackCore
#if canImport(SwiftUI)
import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif
#if canImport(AVKit)
import AVKit
#endif

public struct RootView: View {
    @StateObject private var model = AppModel()
    @State private var showPlayer = false
    @State private var showSettings = false
    @State private var showOnboarding = false
    public init() {}
    public var body: some View {
        tabsWithMiniPlayer
        .fullScreenCover(isPresented: $showPlayer) {
            PlayerView(model: model)
        }
        .sheet(isPresented: $showSettings) { SettingsView(model: model) }
        .sheet(isPresented: $showOnboarding) {
            OnboardingView(model: model, showSettings: $showSettings)
        }
        .alert("本地导入", isPresented: Binding(
            get: { model.importNotice != nil },
            set: { if !$0 { model.clearImportNotice() } })) {
            Button("好", role: .cancel) { model.clearImportNotice() }
        } message: {
            Text(model.importNotice ?? "")
        }
        .task {
            await model.restore()
            if !model.onboardingDone && !model.hasServer && model.localTracks.isEmpty {
                showOnboarding = true
            }
        }
    }

    private var tabs: some View {
        TabView {
            HomeView(model: model, showSettings: $showSettings)
                .tabItem { Label("主页", systemImage: "house") }
            DiscoverView(model: model)
                .tabItem { Label("发现", systemImage: "sparkles") }
            LibraryView(model: model)
                .tabItem { Label("资料库", systemImage: "music.note.list") }
            SearchView(model: model)
                .tabItem { Label("搜索", systemImage: "magnifyingglass") }
        }
    }

    /// 迷你条：iOS 26.1 用系统 tab accessory（Minidisc 同款，系统负责
    /// 与玻璃底栏的间距，不重叠）；旧系统 safeAreaInset 并留出底栏高度。
    @ViewBuilder
    private var tabsWithMiniPlayer: some View {
        if #available(iOS 26.1, *) {
            tabs.tabViewBottomAccessory(isEnabled: model.currentTrack != nil) {
                if let track = model.currentTrack {
                    MiniPlayerBar(model: model, track: track, embedded: true) { showPlayer = true }
                }
            }
        } else {
            tabs.safeAreaInset(edge: .bottom) {
                if let track = model.currentTrack {
                    MiniPlayerBar(model: model, track: track) { showPlayer = true }
                        .padding(.horizontal, 12)
                        .padding(.bottom, 56)
                }
            }
        }
    }
}

/// 首次打开：选本地文件夹或连接服务器，两边共用同一套界面。
struct OnboardingView: View {
    @ObservedObject var model: AppModel
    @Binding var showSettings: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var importing = false
    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            Image(systemName: "waveform.circle.fill")
                .font(.system(size: 72)).foregroundStyle(.tint)
            Text("EchoNest").font(.largeTitle.weight(.bold))
            Text("你的本地歌曲和自建音乐服务器，放在同一个曲库里。没有账号，没有订阅，不追踪。")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
                .padding(.horizontal, 32)
            VStack(spacing: 12) {
                Button {
                    model.onboardingDone = true
                    dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        showSettings = true
                    }
                } label: {
                    Label("连接音乐服务器", systemImage: "server.rack")
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                Button {
                    importing = true
                } label: {
                    Label("导入本地歌曲或文件夹", systemImage: "folder")
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
                Button("先逛逛") {
                    model.onboardingDone = true
                    dismiss()
                }
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 32)
            Spacer()
        }
        .localImportPicker(isPresented: $importing) { urls in
            Task {
                await model.importLocal(urls)
                model.onboardingDone = true
                dismiss()
            }
        }
    }
}


// MARK: - 本地导入选择器
// SwiftUI fileImporter 在 iOS 26 上会让音频文件变灰选不了（Soda build200
// 同坑，Coda 也是因此改 UIKit）。统一用 UIDocumentPicker，文件和文件夹
// 都能多选，asCopy=false 拿到 security-scoped URL，复制进沙盒在
// LocalMusicSource.importFiles 里做。
#if canImport(UIKit)
struct DocumentPicker: UIViewControllerRepresentable {
    var onPick: ([URL]) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        var types: [UTType] = [.audio, .folder, .plainText]
        for ext in ["mp3", "m4a", "aac", "flac", "wav", "aiff", "aif", "ogg", "opus", "m4b", "caf", "lrc"] {
            if let type = UTType(filenameExtension: ext) { types.append(type) }
        }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: false)
        picker.allowsMultipleSelection = true
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void
        init(onPick: @escaping ([URL]) -> Void) { self.onPick = onPick }
        func documentPicker(_ controller: UIDocumentPickerViewController,
                            didPickDocumentsAt urls: [URL]) { onPick(urls) }
    }
}
#endif

extension View {
    /// 本地导入：UIKit 文档选择器，替代 SwiftUI fileImporter。
    @ViewBuilder
    func localImportPicker(isPresented: Binding<Bool>,
                           onPick: @escaping ([URL]) -> Void) -> some View {
        #if canImport(UIKit)
        sheet(isPresented: isPresented) {
            DocumentPicker(onPick: { urls in
                isPresented.wrappedValue = false
                onPick(urls)
            })
            .ignoresSafeArea()
        }
        #else
        self
        #endif
    }
}

// MARK: - 封面
// 下载走 AppModel.coverData（URLSession+重试+id 兜底+缓存），不用 AsyncImage
// 静默占位；task id 带 hasServer，服务器恢复后自动重跑（build5 全占位真因：
// recent/favorites 先于服务器恢复渲染，coverURL 拿到 nil 后再不重试）。

struct CoverView: View {
    @ObservedObject var model: AppModel
    let track: Track?
    var cornerRadius: CGFloat = 8
    @State private var data: Data?

    var body: some View {
        ZStack {
            LinearGradient(colors: [.indigo.opacity(0.75), .teal.opacity(0.75)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            if let effectiveData, let image = platformImage(effectiveData) {
                image.resizable().scaledToFill()
            } else { placeholder }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
        .task(id: "\(track?.id ?? "")|\(model.hasServer)") {
            data = nil
            guard let track else { return }
            data = await model.coverData(for: track)
        }
    }
    private var isCurrent: Bool { track != nil && track?.id == model.currentTrack?.id }
    private var effectiveData: Data? { data ?? (isCurrent ? model.coverData : nil) }
    private var placeholder: some View {
        Image(systemName: "music.note").font(.title2)
            .foregroundStyle(.white.opacity(0.85))
    }
    private func platformImage(_ data: Data) -> Image? {
        #if canImport(UIKit)
        guard let ui = UIImage(data: data) else { return nil }
        return Image(uiImage: ui)
        #else
        return nil
        #endif
    }
}

struct AlbumCoverView: View {
    @ObservedObject var model: AppModel
    let album: Album
    @State private var data: Data?
    var body: some View {
        coverImage(data: data, icon: "opticaldisc")
            .task(id: "\(album.id)|\(model.hasServer)") {
                data = await model.coverData(for: album)
            }
    }
}

struct PlaylistCoverView: View {
    @ObservedObject var model: AppModel
    let playlist: Playlist
    @State private var data: Data?
    var body: some View {
        coverImage(data: data, icon: "music.note.list")
            .task(id: "\(playlist.id)|\(model.hasServer)") {
                data = await model.coverData(for: playlist)
            }
    }
}

@ViewBuilder
private func coverImage(data: Data?, icon: String) -> some View {
    ZStack {
        LinearGradient(colors: [.purple.opacity(0.7), .blue.opacity(0.7)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
        #if canImport(UIKit)
        if let data, let ui = UIImage(data: data) {
            Image(uiImage: ui).resizable().scaledToFill()
        } else {
            Image(systemName: icon).foregroundStyle(.white.opacity(0.85))
        }
        #else
        Image(systemName: icon).foregroundStyle(.white.opacity(0.85))
        #endif
    }
    .clipShape(RoundedRectangle(cornerRadius: 10))
}

#if canImport(AVKit) && os(iOS)
struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .secondaryLabel
        view.activeTintColor = .systemBlue
        return view
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
#endif

struct QueueView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                ForEach(Array(model.queue.enumerated()), id: \.element.id) { index, track in
                    TrackRow(model: model, track: track,
                             isCurrent: index == model.queueIndex) {
                        Task { await model.playQueueIndex(index) }
                    }
                }
                .onMove { model.moveQueue(from: $0, to: $1) }
                .onDelete { offsets in
                    for index in offsets where model.queue.indices.contains(index) {
                        model.removeFromQueue(model.queue[index])
                    }
                }
            }
            .navigationTitle("播放队列")
            .toolbar { Button("完成") { dismiss() } }
            .overlay {
                if model.queue.isEmpty {
                    EmptyState(icon: "list.bullet", title: "队列是空的", message: "播放一首歌后这里会显示队列")
                }
            }
        }
    }
}

// 迷你条与播放页在 PlayerUI.swift。

// MARK: - 主页（Minidisc 货架堆叠：横滑货架 + 标题进全列表 + 骨架）

struct HomeView: View {
    @ObservedObject var model: AppModel
    @Binding var showSettings: Bool
    @State private var importing = false

    private var hasContent: Bool {
        !model.playlists.isEmpty || !model.favorites.isEmpty || !model.recent.isEmpty
            || !model.localTracks.isEmpty || !model.albums.isEmpty || !model.discoverSongs.isEmpty
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 30) {
                    if model.isLoadingLibrary && !hasContent {
                        skeletonShelf("歌单")
                        skeletonShelf("最近播放")
                        skeletonShelf("最近专辑")
                    }
                    if model.groupHomeByServer && model.serverAccounts.count > 1 {
                        ForEach(model.serverAccounts) { account in
                            if !model.serverPlaylists(account).isEmpty {
                                shelfHeader("歌单 · \(account.name)") {
                                    PlaylistsListView(model: model)
                                }
                                playlistShelf(model.serverPlaylists(account))
                            }
                            if !model.serverAlbums(account).isEmpty {
                                shelfHeader("最近专辑 · \(account.name)") {
                                    AlbumsListView(model: model)
                                }
                                albumShelf(model.serverAlbums(account))
                            }
                            if !model.serverSongs(account).isEmpty {
                                shelfHeader("随便听听 · \(account.name)") {
                                    DiscoverSongsListView(model: model)
                                }
                                trackShelf(model.serverSongs(account))
                            }
                        }
                    } else if !model.playlists.isEmpty {
                        shelfHeader("歌单") { PlaylistsListView(model: model) }
                        playlistShelf(model.playlists)
                    }
                    if !model.favorites.isEmpty {
                        shelfHeader("收藏歌曲") { FavoritesListView(model: model) }
                        trackShelf(model.favorites)
                    }
                    if !model.recent.isEmpty {
                        shelfHeader("最近播放") { RecentTracksListView(model: model) }
                        trackShelf(model.recent)
                    }
                    if !model.localTracks.isEmpty {
                        shelfHeader("最近添加") { LocalTracksListView(model: model) }
                        trackShelf(Array(model.localTracks.prefix(20)))
                    }
                    if !(model.groupHomeByServer && model.serverAccounts.count > 1) {
                        if !model.albums.isEmpty {
                            shelfHeader("最近专辑") { AlbumsListView(model: model) }
                            albumShelf(model.albums)
                        }
                        if !model.discoverSongs.isEmpty {
                            shelfHeader("随便听听") { DiscoverSongsListView(model: model) }
                            trackShelf(model.discoverSongs)
                        }
                    }
                    if !hasContent && !model.isLoadingLibrary {
                        emptyState
                    }
                }
                .padding(.vertical, 16)
                .padding(.bottom, model.currentTrack == nil ? 0 : 76)
            }
            .navigationTitle("主页")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("设置")
                }
            }
            .refreshable { await model.refreshLibrary() }
            .localImportPicker(isPresented: $importing) { urls in
                Task { await model.importLocal(urls) }
            }
        }
    }

    private func shelfHeader<Destination: View>(
        _ title: String, @ViewBuilder destination: () -> Destination
    ) -> some View {
        NavigationLink(destination: destination) {
            HStack(spacing: 4) {
                Text(title).font(.title3.weight(.bold)).foregroundStyle(.primary)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20)
        .padding(.bottom, -14)
    }

    private func skeletonShelf(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title3.weight(.bold)).padding(.horizontal, 20)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(0..<4, id: \.self) { _ in
                        VStack(alignment: .leading, spacing: 6) {
                            RoundedRectangle(cornerRadius: 10).fill(.quaternary)
                                .frame(width: 148, height: 148)
                            RoundedRectangle(cornerRadius: 4).fill(.quaternary)
                                .frame(width: 110, height: 14)
                            RoundedRectangle(cornerRadius: 4).fill(.quaternary)
                                .frame(width: 72, height: 12)
                        }
                    }
                }
                .padding(.horizontal, 20)
            }
        }
        .redacted(reason: .placeholder)
        .accessibilityHidden(true)
    }

    private func playlistShelf(_ playlists: [Playlist]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(playlists) { playlist in
                    NavigationLink {
                        PlaylistDetailView(model: model, playlist: playlist)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            PlaylistCoverView(model: model, playlist: playlist)
                                .frame(width: 148, height: 148)
                            Text(playlist.name).font(.subheadline.weight(.semibold))
                                .lineLimit(1).foregroundStyle(.primary)
                            Text(playlist.songCount.map { "\($0) 首" } ?? "歌单")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(width: 148, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20)
        }
    }

    private func trackShelf(_ tracks: [Track]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(tracks) { track in
                    let isCurrent = track.id == model.currentTrack?.id
                    Button {
                        Task { await model.play(track, in: tracks) }
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            CoverView(model: model, track: track, cornerRadius: 10)
                                .frame(width: 148, height: 148)
                                .overlay(alignment: .bottomTrailing) {
                                    if isCurrent {
                                        Image(systemName: model.isPlaying
                                              ? "speaker.wave.2.fill" : "play.fill")
                                            .font(.caption.weight(.bold))
                                            .foregroundStyle(.white)
                                            .padding(6)
                                            .background(.black.opacity(0.55), in: Circle())
                                            .padding(8)
                                    }
                                }
                            Text(track.title)
                                .font(.subheadline.weight(isCurrent ? .bold : .semibold))
                                .lineLimit(1).foregroundStyle(.primary)
                            Text(track.artist).font(.caption)
                                .foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(width: 148, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button { model.playNext(track) } label: {
                            Label("下一首播放", systemImage: "text.insert")
                        }
                        Button { model.addToQueue(track) } label: {
                            Label("加入队列", systemImage: "text.append")
                        }
                        Button { model.toggleFavorite(track) } label: {
                            Label(model.isFavorite(track) ? "取消喜欢" : "喜欢",
                                  systemImage: model.isFavorite(track) ? "heart.slash" : "heart")
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
        }
    }

    private func albumShelf(_ albums: [Album]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(albums) { album in
                    NavigationLink {
                        AlbumDetailView(model: model, album: album)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            AlbumCoverView(model: model, album: album)
                                .frame(width: 148, height: 148)
                            Text(album.title).font(.subheadline.weight(.semibold))
                                .lineLimit(1).foregroundStyle(.primary)
                            Text(album.artist).font(.caption)
                                .foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(width: 148, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            EmptyState(icon: "music.note.house", title: "EchoNest",
                       message: model.hasServer
                           ? "服务器里还没有专辑，导入本地歌曲或搜索试试"
                           : "连接你的音乐服务器，或导入本地歌曲，开始听")
            if !model.hasServer {
                Button {
                    showSettings = true
                } label: {
                    Label("连接音乐服务器", systemImage: "server.rack")
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
            }
            Button {
                importing = true
            } label: {
                Label("导入本地歌曲或文件夹", systemImage: "folder")
                    .frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.bordered)
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity)
        .padding(.top, 40)
    }
}

struct DiscoverSongsListView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        List {
            ForEach(model.discoverSongs) { track in
                TrackRow(model: model, track: track,
                         isCurrent: track.id == model.currentTrack?.id) {
                    Task { await model.play(track, in: model.discoverSongs) }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("随便听听")
    }
}

struct LocalTracksListView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        List {
            ForEach(model.localTracks) { track in
                TrackRow(model: model, track: track,
                         isCurrent: track.id == model.currentTrack?.id) {
                    Task { await model.play(track, in: model.localTracks) }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("最近添加")
        .overlay {
            if model.localTracks.isEmpty {
                EmptyState(icon: "folder", title: "还没有本地歌曲",
                           message: "在资料库导入文件或整个文件夹")
            }
        }
    }
}

struct RecentTracksListView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        List {
            ForEach(model.recent) { track in
                TrackRow(model: model, track: track,
                         isCurrent: track.id == model.currentTrack?.id) {
                    Task { await model.play(track, in: model.recent) }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("最近播放")
        .overlay {
            if model.recent.isEmpty {
                EmptyState(icon: "clock.arrow.circlepath", title: "还没有最近播放",
                           message: "播放一首歌后这里会显示")
            }
        }
    }
}

// MARK: - 发现 / 浏览

struct DiscoverView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    if !model.discoverSongs.isEmpty {
                        HStack {
                            Text("随机推荐").font(.title3.weight(.bold))
                            Spacer()
                            Button {
                                model.shuffle = true
                                if let first = model.discoverSongs.randomElement() {
                                    Task { await model.play(first, in: model.discoverSongs) }
                                }
                            } label: { Label("随机播放", systemImage: "shuffle") }
                            .font(.subheadline.weight(.semibold))
                        }
                        .padding(.horizontal, 20)
                        VStack(spacing: 0) {
                            ForEach(model.discoverSongs) { track in
                                TrackRow(model: model, track: track,
                                         isCurrent: track.id == model.currentTrack?.id) {
                                    Task { await model.play(track, in: model.discoverSongs) }
                                }
                                .padding(.horizontal, 20).padding(.vertical, 4)
                            }
                        }
                    }
                    if !model.allAlbums.isEmpty {
                        Text("专辑").font(.title3.weight(.bold)).padding(.horizontal, 20)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16)],
                                  spacing: 20) {
                            ForEach(model.allAlbums) { album in
                                NavigationLink {
                                    AlbumDetailView(model: model, album: album)
                                } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        AlbumCoverView(model: model, album: album)
                                            .aspectRatio(1, contentMode: .fit)
                                        Text(album.title).font(.subheadline.weight(.semibold))
                                            .lineLimit(1).foregroundStyle(.primary)
                                        Text(album.artist).font(.caption)
                                            .foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 20)
                    }
                    if !model.playlists.isEmpty {
                        Text("歌单").font(.title3.weight(.bold)).padding(.horizontal, 20)
                        VStack(spacing: 0) {
                            ForEach(model.playlists) { playlist in
                                NavigationLink {
                                    PlaylistDetailView(model: model, playlist: playlist)
                                } label: {
                                    HStack(spacing: 12) {
                                        PlaylistCoverView(model: model, playlist: playlist)
                                            .frame(width: 48, height: 48)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(playlist.name).foregroundStyle(.primary).lineLimit(1)
                                            if let count = playlist.songCount {
                                                Text("\(count) 首").font(.caption).foregroundStyle(.secondary)
                                            }
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.caption).foregroundStyle(.tertiary)
                                    }
                                    .padding(.horizontal, 20).padding(.vertical, 6)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    if !model.localTracks.isEmpty {
                        Text("本地歌曲").font(.title3.weight(.bold)).padding(.horizontal, 20)
                        VStack(spacing: 0) {
                            ForEach(Array(model.localTracks.prefix(10))) { track in
                                TrackRow(model: model, track: track,
                                         isCurrent: track.id == model.currentTrack?.id) {
                                    Task { await model.play(track, in: model.localTracks) }
                                }
                                .padding(.horizontal, 20).padding(.vertical, 4)
                            }
                        }
                    }
                    if model.discoverSongs.isEmpty && model.allAlbums.isEmpty
                        && model.playlists.isEmpty && model.localTracks.isEmpty {
                        EmptyState(icon: "sparkles", title: "还没有可发现的",
                                   message: model.hasServer
                                       ? "下拉刷新，或往服务器里加些歌"
                                       : "连接服务器后这里会有随机推荐，本地歌曲在资料库")
                            .frame(maxWidth: .infinity).padding(.top, 40)
                    }
                }
                .padding(.vertical, 16)
            }
            .navigationTitle("发现")
            .navigationBarTitleDisplayMode(.large)
            .refreshable { await model.refreshLibrary() }
        }
    }
}

struct ArtistsListView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        List(model.allArtists) { artist in
            NavigationLink {
                ArtistDetailView(model: model, artist: artist)
            } label: {
                HStack(spacing: 12) {
                    Circle().fill(.quaternary)
                        .overlay(Image(systemName: "person.fill").foregroundStyle(.secondary))
                        .frame(width: 48, height: 48)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(artist.name).lineLimit(1)
                        if let count = artist.albumCount {
                            Text("\(count) 张专辑").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    sourceBadge(isLocal: artist.sourceID == model.localSource.id)
                }
            }
        }
        .navigationTitle("歌手")
        .overlay {
            if model.allArtists.isEmpty {
                EmptyState(icon: "person", title: "还没有歌手",
                           message: "连接服务器或导入本地歌曲后这里会出现")
            }
        }
    }
}

struct ArtistDetailView: View {
    @ObservedObject var model: AppModel
    let artist: Artist
    @State private var albums: [Album] = []
    @State private var loaded = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(spacing: 8) {
                    Circle().fill(.quaternary)
                        .overlay(Image(systemName: "person.fill")
                            .font(.largeTitle).foregroundStyle(.secondary))
                        .frame(width: 120, height: 120)
                    Text(artist.name).font(.title2.weight(.bold))
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 12)
                if !albums.isEmpty {
                    Text("专辑").font(.title3.weight(.bold)).padding(.horizontal, 20)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16)],
                              spacing: 20) {
                        ForEach(albums) { album in
                            NavigationLink {
                                AlbumDetailView(model: model, album: album)
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    AlbumCoverView(model: model, album: album)
                                        .aspectRatio(1, contentMode: .fit)
                                    Text(album.title).font(.subheadline.weight(.semibold))
                                        .lineLimit(1).foregroundStyle(.primary)
                                    if let year = album.year {
                                        Text(String(year)).font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 20)
                } else if loaded {
                    EmptyState(icon: "opticaldisc", title: "没有专辑",
                               message: "这个歌手暂时没有专辑信息")
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.vertical, 16)
        }
        .navigationTitle(artist.name)
        .navigationBarTitleDisplayMode(.inline)
        .task { albums = await model.artistAlbums(artist); loaded = true }
    }
}

struct AlbumsListView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        List(model.allAlbums) { album in
            NavigationLink {
                AlbumDetailView(model: model, album: album)
            } label: {
                HStack(spacing: 12) {
                    AlbumCoverView(model: model, album: album).frame(width: 52, height: 52)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(album.title).lineLimit(1)
                        Text(album.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    sourceBadge(isLocal: album.sourceID == model.localSource.id)
                }
            }
        }
        .navigationTitle("专辑")
        .overlay {
            if model.allAlbums.isEmpty {
                EmptyState(icon: "opticaldisc", title: "还没有专辑",
                           message: "连接服务器或导入本地歌曲后这里会出现")
            }
        }
    }
}

struct PlaylistsListView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        List(model.playlists) { playlist in
            NavigationLink {
                PlaylistDetailView(model: model, playlist: playlist)
            } label: {
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 8).fill(.quaternary)
                        .overlay(Image(systemName: "music.note.list").foregroundStyle(.secondary))
                        .frame(width: 52, height: 52)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(playlist.name).lineLimit(1)
                        if let count = playlist.songCount {
                            Text("\(count) 首").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("歌单")
        .overlay {
            if model.playlists.isEmpty {
                EmptyState(icon: "music.note.list", title: "还没有歌单",
                           message: model.hasServer ? "服务器里还没有歌单" : "连接服务器后这里会出现歌单")
            }
        }
    }
}

func sourceBadge(isLocal: Bool) -> some View {
    Image(systemName: isLocal ? "folder" : "server.rack")
        .font(.caption).foregroundStyle(.tertiary)
}

struct AlbumDetailView: View {
    @ObservedObject var model: AppModel
    let album: Album
    @State private var tracks: [Track] = []
    @State private var loaded = false
    var body: some View {
        List {
            Section {
                HStack(spacing: 16) {
                    AlbumCoverView(model: model, album: album).frame(width: 96, height: 96)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(album.title).font(.headline)
                        Text(album.artist).foregroundStyle(.secondary)
                        if let year = album.year {
                            Text(String(year)).font(.caption).foregroundStyle(.tertiary)
                        }
                    }
                }
                if !tracks.isEmpty {
                    Button {
                        Task { await model.play(tracks[0], in: tracks) }
                    } label: { Label("播放全部", systemImage: "play.fill") }
                }
            }
            ForEach(tracks) { track in
                TrackRow(model: model, track: track,
                         isCurrent: track.id == model.currentTrack?.id) {
                    Task { await model.play(track, in: tracks) }
                }
            }
        }
        .navigationTitle(album.title)
        .overlay {
            if loaded && tracks.isEmpty {
                EmptyState(icon: "opticaldisc", title: "专辑是空的", message: "服务器没有返回歌曲")
            }
        }
        .task { tracks = await model.albumTracks(album); loaded = true }
    }
}

struct PlaylistDetailView: View {
    @ObservedObject var model: AppModel
    let playlist: Playlist
    @State private var tracks: [Track] = []
    @State private var loaded = false
    var body: some View {
        List {
            if !tracks.isEmpty {
                Section {
                    Button {
                        Task { await model.play(tracks[0], in: tracks) }
                    } label: { Label("播放全部", systemImage: "play.fill") }
                }
            }
            ForEach(tracks) { track in
                TrackRow(model: model, track: track,
                         isCurrent: track.id == model.currentTrack?.id) {
                    Task { await model.play(track, in: tracks) }
                }
            }
        }
        .navigationTitle(playlist.name)
        .overlay {
            if loaded && tracks.isEmpty {
                EmptyState(icon: "music.note.list", title: "歌单是空的", message: "服务器没有返回歌曲")
            }
        }
        .task { tracks = await model.playlistTracks(playlist); loaded = true }
    }
}

// MARK: - 搜索 / 资料库

struct SearchView: View {
    @ObservedObject var model: AppModel
    @State private var query = ""
    var body: some View {
        NavigationStack {
            List {
                if model.isSearching { HStack { ProgressView(); Text("搜索中…") } }
                if !model.searchArtists.isEmpty {
                    Section("歌手") {
                        ForEach(model.searchArtists) { artist in
                            NavigationLink {
                                ArtistDetailView(model: model, artist: artist)
                            } label: {
                                HStack(spacing: 12) {
                                    Circle().fill(.quaternary)
                                        .overlay(Image(systemName: "person.fill")
                                            .foregroundStyle(.secondary))
                                        .frame(width: 44, height: 44)
                                    Text(artist.name).lineLimit(1)
                                    Spacer()
                                    sourceBadge(isLocal: artist.sourceID == model.localSource.id)
                                }
                            }
                        }
                    }
                }
                if !model.searchAlbums.isEmpty {
                    Section("专辑") {
                        ForEach(model.searchAlbums) { album in
                            NavigationLink {
                                AlbumDetailView(model: model, album: album)
                            } label: {
                                HStack(spacing: 12) {
                                    AlbumCoverView(model: model, album: album)
                                        .frame(width: 48, height: 48)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(album.title).lineLimit(1)
                                        Text(album.artist).font(.caption)
                                            .foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer()
                                    sourceBadge(isLocal: album.sourceID == model.localSource.id)
                                }
                            }
                        }
                    }
                }
                if !model.searchResults.isEmpty {
                    Section("歌曲") {
                        ForEach(model.searchResults) { track in
                            TrackRow(model: model, track: track,
                                     isCurrent: track.id == model.currentTrack?.id) {
                                Task { await model.play(track, in: model.searchResults) }
                            }
                        }
                    }
                }
            }
            .navigationTitle("搜索")
            .navigationBarTitleDisplayMode(.large)
            .searchable(text: $query, prompt: "歌名、歌手或专辑")
            .onSubmit(of: .search) { Task { await model.search(query) } }
            .task(id: query) {
                let q = query.trimmingCharacters(in: .whitespaces)
                guard !q.isEmpty else { return }
                try? await Task.sleep(nanoseconds: 450_000_000)
                guard !Task.isCancelled else { return }
                await model.search(q)
            }
            .overlay {
                if model.searchResults.isEmpty && model.searchAlbums.isEmpty
                    && model.searchArtists.isEmpty && !model.isSearching {
                    EmptyState(icon: "magnifyingglass", title: "搜你的服务器和本地歌曲",
                               message: model.errorMessage ?? "输入歌名就搜，本地、服务器和云盘一起搜")
                        .allowsHitTesting(false)
                }
            }
        }
    }
}

struct LibraryView: View {
    @ObservedObject var model: AppModel
    @State private var importing = false
    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink { ArtistsListView(model: model) } label: {
                        browseRow("person.2", "歌手", count: model.allArtists.count)
                    }
                    NavigationLink { AlbumsListView(model: model) } label: {
                        browseRow("opticaldisc", "专辑", count: model.allAlbums.count)
                    }
                    NavigationLink { PlaylistsListView(model: model) } label: {
                        browseRow("music.note.list", "歌单", count: model.playlists.count)
                    }
                    NavigationLink { FavoritesListView(model: model) } label: {
                        browseRow("heart", "我喜欢", count: model.favorites.count)
                    }
                    ForEach(model.serverAccounts) { account in
                        NavigationLink {
                            ServerLibraryView(model: model, account: account)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "server.rack")
                                    .foregroundStyle(.tint).frame(width: 28)
                                Text(account.name)
                                Spacer()
                                Text(account.host).foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    ForEach(model.cloudAccounts) { account in
                        NavigationLink {
                            WebDAVBrowserView(model: model, accountID: account.id,
                                              path: "", title: account.name)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "cloud").foregroundStyle(.tint).frame(width: 28)
                                Text(account.name)
                                Spacer()
                                Text(account.preset.name).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if !model.cloudTracks.isEmpty {
                        NavigationLink { CloudTracksView(model: model) } label: {
                            browseRow("cloud.fill", "云盘歌曲", count: model.cloudTracks.count)
                        }
                    }
                }
                Section("本地歌曲") {
                    ForEach(model.localTracks) { track in
                        TrackRow(model: model, track: track,
                                 isCurrent: track.id == model.currentTrack?.id) {
                            Task { await model.play(track, in: model.localTracks) }
                        }
                        .swipeActions {
                            Button(role: .destructive) {
                                Task { await model.deleteLocal(track) }
                            } label: { Label("删除", systemImage: "trash") }
                        }
                    }
                    if model.localTracks.isEmpty {
                        Text("还没有本地歌曲，点右上角 + 导入文件或整个文件夹")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("资料库")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { importing = true } label: { Label("导入", systemImage: "plus") }
                }
            }
            .localImportPicker(isPresented: $importing) { urls in
                Task { await model.importLocal(urls) }
            }
        }
    }
    private func browseRow(_ icon: String, _ title: String, count: Int) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(.tint).frame(width: 28)
            Text(title)
            Spacer()
            Text("\(count)").foregroundStyle(.secondary)
        }
    }
}

struct CloudTracksView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        List {
            ForEach(model.cloudTracks) { track in
                TrackRow(model: model, track: track,
                         isCurrent: track.id == model.currentTrack?.id) {
                    Task { await model.play(track, in: model.cloudTracks) }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("云盘歌曲")
    }
}

struct WebDAVBrowserView: View {
    @ObservedObject var model: AppModel
    let accountID: String
    let path: String
    let title: String
    @State private var entries: [WebDAVEntry] = []
    @State private var tracks: [String: Track] = [:]
    @State private var loading = true
    @State private var errorText: String?

    private var audioTracks: [Track] {
        entries.filter { !$0.isDirectory && WebDAVMusicSource.isAudio($0.name) }
            .compactMap { tracks[$0.path] }
    }

    var body: some View {
        List {
            ForEach(entries) { entry in
                if entry.isDirectory {
                    NavigationLink {
                        WebDAVBrowserView(model: model, accountID: accountID, path: entry.path, title: entry.name)
                    } label: {
                        Label(entry.name, systemImage: "folder")
                    }
                } else if WebDAVMusicSource.isAudio(entry.name),
                          let track = tracks[entry.path] {
                    TrackRow(model: model, track: track,
                             isCurrent: track.id == model.currentTrack?.id) {
                        Task { await model.play(track, in: audioTracks) }
                    }
                } else {
                    Label(entry.name, systemImage: "doc")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle(title)
        .overlay {
            if loading { ProgressView("正在打开云盘…") }
            else if let errorText {
                EmptyState(icon: "cloud.slash", title: "打不开这个目录", message: errorText)
            } else if entries.isEmpty {
                EmptyState(icon: "folder", title: "空目录", message: "这里没有文件")
            }
        }
        .task {
            do {
                entries = try await model.cloudList(accountID: accountID, path: path)
                for entry in entries where !entry.isDirectory
                    && WebDAVMusicSource.isAudio(entry.name) {
                    if let track = await model.cloudTrack(accountID: accountID, entry: entry) {
                        tracks[entry.path] = track
                    }
                }
            } catch {
                errorText = AppModel.humanError(error)
            }
            loading = false
        }
    }
}

/// 单台服务器的分区曲库（多服务器时资料库里每台一个入口）。
struct ServerLibraryView: View {
    @ObservedObject var model: AppModel
    let account: ServerAccount
    private var albums: [Album] { model.serverAlbums(account) }
    private var playlists: [Playlist] { model.serverPlaylists(account) }
    private var artists: [Artist] { model.serverArtists(account) }
    private var songs: [Track] { model.serverSongs(account) }
    var body: some View {
        List {
            if !playlists.isEmpty {
                Section("歌单") {
                    ForEach(playlists) { playlist in
                        NavigationLink {
                            PlaylistDetailView(model: model, playlist: playlist)
                        } label: {
                            HStack(spacing: 12) {
                                PlaylistCoverView(model: model, playlist: playlist)
                                    .frame(width: 52, height: 52)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(playlist.name).lineLimit(1)
                                    if let count = playlist.songCount {
                                        Text("\(count) 首").font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            if !albums.isEmpty {
                Section("最近专辑") {
                    ForEach(albums) { album in
                        NavigationLink {
                            AlbumDetailView(model: model, album: album)
                        } label: {
                            HStack(spacing: 12) {
                                AlbumCoverView(model: model, album: album)
                                    .frame(width: 52, height: 52)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(album.title).lineLimit(1)
                                    Text(album.artist).font(.caption)
                                        .foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                        }
                    }
                }
            }
            if !artists.isEmpty {
                Section("歌手") {
                    ForEach(artists) { artist in
                        NavigationLink {
                            ArtistDetailView(model: model, artist: artist)
                        } label: {
                            Text(artist.name).lineLimit(1)
                        }
                    }
                }
            }
            if !songs.isEmpty {
                Section("随便听听") {
                    ForEach(songs) { track in
                        TrackRow(model: model, track: track,
                                 isCurrent: track.id == model.currentTrack?.id) {
                            Task { await model.play(track, in: songs) }
                        }
                    }
                }
            }
        }
        .navigationTitle(account.name)
        .overlay {
            if albums.isEmpty && playlists.isEmpty && artists.isEmpty && songs.isEmpty {
                EmptyState(icon: "server.rack", title: "这台服务器还没拉到内容",
                           message: "下拉主页刷新，或检查这台服务器连通性")
            }
        }
        .refreshable { await model.refreshLibrary() }
    }
}

struct FavoritesListView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        List {
            ForEach(model.favorites) { track in
                TrackRow(model: model, track: track,
                         isCurrent: track.id == model.currentTrack?.id) {
                    Task { await model.play(track, in: model.favorites) }
                }
                .swipeActions {
                    Button(role: .destructive) {
                        model.toggleFavorite(track)
                    } label: { Label("取消喜欢", systemImage: "heart.slash") }
                }
            }
        }
        .navigationTitle("我喜欢")
        .overlay {
            if model.favorites.isEmpty {
                EmptyState(icon: "heart", title: "还没有喜欢的歌",
                           message: "长按一首歌点喜欢，服务器歌曲会同步星标")
            }
        }
    }
}

struct TrackRow: View {
    @ObservedObject var model: AppModel
    let track: Track
    let isCurrent: Bool
    let onTap: () -> Void
    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                CoverView(model: model, track: track, cornerRadius: 6)
                    .frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title).lineLimit(1)
                        .fontWeight(isCurrent ? .bold : .regular)
                        .foregroundStyle(.primary)
                    Text(model.showsSourceNames
                         ? (model.sourceName(forSourceID: track.sourceID)
                            .map { "\(track.artist) · \($0)" } ?? track.artist)
                         : track.artist)
                        .lineLimit(1)
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if isCurrent {
                    // 与迷你条同源同态：播放中波形，暂停显示播放三角（build5 行里
                    // 暂停图标与迷你条播放三角并存，看着像状态不一致）。
                    if model.isPreparing || model.isBuffering {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: model.isPlaying ? "speaker.wave.2.fill" : "play.fill")
                            .foregroundStyle(.tint)
                    }
                }
                if model.isFavorite(track) {
                    Image(systemName: "heart.fill").font(.caption).foregroundStyle(.pink)
                }
                if track.sourceID != model.localSource.id && model.isDownloaded(track) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.caption).foregroundStyle(.secondary)
                }
                sourceBadge(isLocal: track.sourceID == model.localSource.id)
                if let duration = track.durationSeconds {
                    Text(String(format: "%d:%02d", duration / 60, duration % 60))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { model.playNext(track) } label: {
                Label("下一首播放", systemImage: "text.insert")
            }
            Button { model.addToQueue(track) } label: {
                Label("加入队列", systemImage: "text.append")
            }
            Button { model.toggleFavorite(track) } label: {
                Label(model.isFavorite(track) ? "取消喜欢" : "喜欢",
                      systemImage: model.isFavorite(track) ? "heart.slash" : "heart")
            }
            if track.sourceID != model.localSource.id && !model.isDownloaded(track) {
                Button { Task { await model.download(track) } } label: {
                    Label("下载到本地", systemImage: "arrow.down.circle")
                }
            }
        }
    }
}

// MARK: - 设置

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var addingServer = false
    @State private var addingCloud = false
    @State private var pickingAccount: CloudAccount?
    @State private var checkingUpdate = false
    @State private var updateStatus: String?
    @State private var updatePageURL: URL?
    @State private var pendingDeleteServer: ServerAccount?
    @State private var pendingDeleteCloud: CloudAccount?
    var body: some View {
        NavigationStack {
            Form {
                Section("曲库来源") {
                    HStack {
                        Label("本地歌曲", systemImage: "folder")
                        Spacer()
                        Text("\(model.localTracks.count) 首").foregroundStyle(.secondary)
                    }
                    HStack {
                        Label("音乐服务器", systemImage: "server.rack")
                        Spacer()
                        Text(model.serverAccounts.isEmpty ? "未连接"
                             : "\(model.serverAccounts.count) 台")
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Label("云盘", systemImage: "cloud")
                        Spacer()
                        Text(model.cloudAccounts.isEmpty ? "未连接"
                             : "\(model.cloudAccounts.count) 个 · \(model.cloudTracks.count) 首")
                            .foregroundStyle(.secondary)
                    }
                    Text("本地和服务器共用同一套界面、搜索和播放队列。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("音乐服务器") {
                    ForEach(model.serverAccounts) { account in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Label(account.name, systemImage: "server.rack")
                                Spacer()
                                Text(account.host).foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Text("\(account.kind.displayName) · \(account.username) · \(account.baseURLString)")
                                .font(.footnote).foregroundStyle(.secondary)
                                .lineLimit(1)
                            HStack(spacing: 16) {
                                Button("刷新曲库") {
                                    Task { await model.refreshLibrary() }
                                }
                                Button("删除", role: .destructive) {
                                    pendingDeleteServer = account
                                }
                            }
                            .font(.footnote)
                        }
                    }
                    Button { addingServer = true } label: {
                        Label("添加服务器", systemImage: "plus.circle")
                    }
                    if model.serverAccounts.count > 1 {
                        Toggle("主页按服务器分区", isOn: $model.groupHomeByServer)
                    }
                    Text(model.serverStatus).font(.footnote).foregroundStyle(.secondary)
                    Text("可添加多台服务器同时在线（Subsonic / Navidrome / Jellyfin 原生协议），曲库和搜索合并，歌曲会标记来自哪台；资料库里每台也有单独入口。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("云盘") {
                    ForEach(model.cloudAccounts) { account in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Label(account.name, systemImage: "cloud")
                                Spacer()
                                if model.scanningAccountIDs.contains(account.id) {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Text("\(account.lastScanCount) 首")
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Text(account.isNative
                                 ? "\(account.preset.name) · 目录 \(account.selectedRoots.count) 个"
                                 : "\(account.preset.name) · \(account.baseURL?.host ?? "") · 目录 \(account.selectedRoots.count) 个")
                                .font(.footnote).foregroundStyle(.secondary)
                            HStack(spacing: 16) {
                                Button("选择目录") { pickingAccount = account }
                                Button("重新扫描") {
                                    Task { await model.scanCloudAccount(account.id) }
                                }
                                Button("删除", role: .destructive) {
                                    pendingDeleteCloud = account
                                }
                            }
                            .font(.footnote)
                        }
                    }
                    Button { addingCloud = true } label: {
                        Label("添加云盘", systemImage: "plus.circle")
                    }
                    Text("坚果云、Nextcloud、群晖、AList 走 WebDAV 直连；阿里云盘、百度网盘、夸克、115、天翼云盘可用自己的 refresh_token / Cookie 私有接口直连（非官方接口，可能失效或触发风控）；OneDrive、Google Drive 经 AList 桥接。连上后选目录，只扫选的目录进曲库和搜索。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("缓存") {
                    HStack {
                        Label("封面缓存", systemImage: "photo.on.rectangle")
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: model.coverCacheBytes,
                                                       countStyle: .file))
                            .foregroundStyle(.secondary)
                    }
                    Button("清除封面缓存", role: .destructive) {
                        Task { await model.clearCoverCache() }
                    }
                    .disabled(model.coverCacheBytes == 0)
                    Text("封面会缓存在本机，重新打开不用再加载；超过 500 MB 自动清理最久没看的。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Toggle("缓存播放过的歌曲", isOn: $model.audioCacheEnabled)
                    HStack {
                        Label("音频缓存", systemImage: "music.note")
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: model.audioCacheBytes,
                                                       countStyle: .file))
                            .foregroundStyle(.secondary)
                    }
                    Picker("音频缓存上限", selection: $model.audioCacheMaxBytes) {
                        Text("500 MB").tag(Int64(500 * 1024 * 1024))
                        Text("1 GB").tag(Int64(1024 * 1024 * 1024))
                        Text("2 GB").tag(Int64(2 * 1024 * 1024 * 1024))
                        Text("5 GB").tag(Int64(5 * 1024 * 1024 * 1024))
                        Text("10 GB").tag(Int64(10 * 1024 * 1024 * 1024))
                    }
                    Button("清除音频缓存", role: .destructive) {
                        Task { await model.clearAudioCache() }
                    }
                    .disabled(model.audioCacheBytes == 0)
                    Text("播过的歌会缓存到本机，下次直接播本地文件不拉流；超过上限自动清理最久没播的。本地歌曲不重复缓存。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("播放") {
                    Toggle("随机播放", isOn: $model.shuffle)
                    Picker("循环", selection: $model.repeatMode) {
                        Text("关闭").tag(RepeatMode.off)
                        Text("列表循环").tag(RepeatMode.all)
                        Text("单曲循环").tag(RepeatMode.one)
                    }
                    Picker("倍速", selection: $model.playbackRate) {
                        ForEach([0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { rate in
                            Text("\(rate, specifier: "%.2g")×").tag(rate)
                        }
                    }
                }
                Section("关于") {
                    NavigationLink {
                        AboutView()
                    } label: {
                        Label("关于 EchoNest", systemImage: "info.circle")
                    }
                    HStack {
                        Label("当前版本", systemImage: "number")
                        Spacer()
                        Text("\(AboutView.currentVersion) build \(AboutView.currentBuild)")
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        checkingUpdate = true
                        updateStatus = nil
                        updatePageURL = nil
                        Task {
                            let result = await UpdateChecker.check(
                                currentVersion: AboutView.currentVersion,
                                currentBuild: AboutView.currentBuild)
                            switch result {
                            case .upToDate(let tag):
                                updateStatus = "已是最新，公开源最新为 \(tag)。"
                            case .updateAvailable(let tag, let pageURL):
                                updateStatus = "有新版本 \(tag)，当前 \(AboutView.currentVersion) build \(AboutView.currentBuild)。"
                                updatePageURL = pageURL ?? UpdateSource.releasesPageURL
                            case .unavailable(let reason):
                                updateStatus = reason
                            }
                            checkingUpdate = false
                        }
                    } label: {
                        HStack {
                            Label("检测更新", systemImage: "arrow.triangle.2.circlepath")
                            if checkingUpdate {
                                Spacer()
                                ProgressView().controlSize(.small)
                            }
                        }
                    }
                    .disabled(checkingUpdate)
                    if let updateStatus {
                        Text(updateStatus).font(.footnote).foregroundStyle(.secondary)
                    }
                    if let updatePageURL {
                        Link("打开下载页", destination: updatePageURL)
                    }
                    Text("密码只存在这台设备的钥匙串里，不上传。公网服务器要用 https，局域网可用 http。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let error = model.errorMessage {
                    Section { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle("设置")
            .task {
                await model.refreshCoverCacheSize()
                await model.refreshAudioCacheSize()
            }
            .confirmationDialog(
                "删除这台服务器？",
                isPresented: Binding(
                    get: { pendingDeleteServer != nil },
                    set: { if !$0 { pendingDeleteServer = nil } }),
                titleVisibility: .visible
            ) {
                Button("删除并清数据", role: .destructive) {
                    if let account = pendingDeleteServer {
                        pendingDeleteServer = nil
                        Task { await model.deleteServer(account) }
                    }
                }
                Button("取消", role: .cancel) { pendingDeleteServer = nil }
            } message: {
                Text("会同步清掉这台服务器的曲库内容、我喜欢和最近播放里它的歌、队列里它的歌、封面与音频缓存、钥匙串凭证。本地歌曲和已下载到本地的歌不受影响。")
            }
            .confirmationDialog(
                "删除这个云盘？",
                isPresented: Binding(
                    get: { pendingDeleteCloud != nil },
                    set: { if !$0 { pendingDeleteCloud = nil } }),
                titleVisibility: .visible
            ) {
                Button("删除并清数据", role: .destructive) {
                    if let account = pendingDeleteCloud {
                        pendingDeleteCloud = nil
                        Task { await model.deleteCloudAccount(account) }
                    }
                }
                Button("取消", role: .cancel) { pendingDeleteCloud = nil }
            } message: {
                Text("会同步清掉这个云盘的曲库索引、我喜欢和最近播放里它的歌、队列里它的歌、封面与音频缓存、钥匙串凭证。本地歌曲和已下载到本地的歌不受影响。")
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $addingServer) {
                AddServerView(model: model)
            }
            .sheet(isPresented: $addingCloud) {
                AddCloudView(model: model)
            }
            .sheet(item: $pickingAccount) { account in
                CloudDirectoryPickerView(model: model, account: account)
            }
        }
    }
}


// MARK: - 添加服务器

struct AddServerView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var urlText = ""
    @State private var username = ""
    @State private var password = ""
    @State private var kind: ServerKind = .subsonic
    @State private var connecting = false
    var body: some View {
        NavigationStack {
            Form {
                Section("服务器") {
                    Picker("类型", selection: $kind) {
                        ForEach(ServerKind.allCases, id: \.self) { item in
                            Text(item.displayName).tag(item)
                        }
                    }
                    TextField("名称（可空，如 家里 / 公司）", text: $name)
                    TextField("https://music.example.com 或 http://192.168.1.10:4533",
                              text: $urlText)
                        .textContentType(.URL)
                        #if os(iOS)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                    TextField("用户名", text: $username)
                        .textContentType(.username)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                    SecureField(kind == .jellyfin ? "密码（无密码账号可留空）" : "密码",
                                text: $password)
                        .textContentType(.password)
                }
                Section {
                    Button {
                        connecting = true
                        Task {
                            let ok = await model.addServer(
                                name: name, urlText: urlText,
                                username: username, password: password,
                                kind: kind)
                            connecting = false
                            if ok { dismiss() }
                        }
                    } label: {
                        if connecting {
                            HStack { ProgressView(); Text("正在测试连接…") }
                        } else {
                            Text("保存并测试连接")
                        }
                    }
                    .disabled(connecting || urlText.isEmpty || username.isEmpty)
                    Text("Subsonic / Navidrome / Jellyfin 服务器，可添加多台同时在线。密码只存在这台设备的钥匙串里；Jellyfin 无密码账号密码可留空。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if let error = model.errorMessage {
                        Text(error).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("添加服务器")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}

// MARK: - 添加云盘 / 选目录

struct AddCloudView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var preset = CloudDrivePreset.all[0]
    @State private var name = ""
    @State private var serverText = ""
    @State private var username = ""
    @State private var password = ""
    @State private var allowSelfSigned = false
    @State private var connecting = false
    @State private var createdAccount: CloudAccount?

    var body: some View {
        NavigationStack {
            Form {
                Section("云盘类型") {
                    Picker("类型", selection: $preset) {
                        ForEach(CloudDrivePreset.all) { item in
                            Text("\(item.name)（\(supportText(item.support))）").tag(item)
                        }
                    }
                    Text(preset.hint).font(.footnote).foregroundStyle(.secondary)
                }
                Section("连接") {
                    TextField("名称（可空）", text: $name)
                    if preset.isNative {
                        EmptyView() // 私有接口直连不用填地址，下面填 token / Cookie
                    } else if preset.fixedURL == nil {
                        TextField(preset.urlPlaceholder ?? "https://dav.example.com/dav/",
                                  text: $serverText)
                            .textContentType(.URL)
                            #if os(iOS)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            #endif
                            .autocorrectionDisabled()
                    } else {
                        HStack {
                            Text("地址")
                            Spacer()
                            Text(preset.fixedURL ?? "").foregroundStyle(.secondary)
                                .font(.footnote)
                        }
                    }
                    TextField(preset.usernameHint, text: $username)
                        .textContentType(.username)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                    SecureField(preset.passwordHint, text: $password)
                        .textContentType(.password)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                    if preset.isNative {
                        Text("只存在这台设备的钥匙串里，不上传、不进日志。非官方接口，可能随时失效或触发账号风控，失效后删掉重新添加。")
                            .font(.footnote).foregroundStyle(.orange)
                    } else {
                        Toggle("允许自签证书", isOn: $allowSelfSigned)
                    }
                    if allowSelfSigned && !preset.isNative {
                        Text("只对这个云盘的主机放行自签 https 证书。确认是自己的服务器再打开；自签云盘播放时整首下载到缓存再播。")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                }
                if let error = model.errorMessage {
                    Section { Text(error).foregroundStyle(.red) }
                }
                Section {
                    Button {
                        connecting = true
                        Task {
                            let account = await model.addCloudAccount(
                                preset: preset, name: name, serverText: serverText,
                                username: username, password: password,
                                allowSelfSigned: allowSelfSigned)
                            connecting = false
                            if let account { createdAccount = account }
                        }
                    } label: {
                        if connecting {
                            HStack { ProgressView(); Text("正在连接…") }
                        } else {
                            Text("连接并选择目录")
                        }
                    }
                    .disabled(connecting || password.isEmpty
                              || (!preset.isNative && username.isEmpty)
                              || (!preset.isNative && preset.fixedURL == nil
                                  && serverText.isEmpty))
                }
            }
            .navigationTitle("添加云盘")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .sheet(item: $createdAccount) { account in
                CloudDirectoryPickerView(model: model, account: account) {
                    dismiss()
                }
            }
        }
    }

    private func supportText(_ support: CloudDriveSupport) -> String {
        switch support {
        case .direct: return "直连"
        case .native: return "直连·私有接口"
        case .bridge: return "桥接"
        case .unsupported: return "暂不支持"
        }
    }
}

/// 选目录：可多选，只扫选的目录。浏览子目录时选择状态不丢。
struct CloudDirectoryPickerView: View {
    @ObservedObject var model: AppModel
    let account: CloudAccount
    var onDone: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<String> = []
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            CloudDirectoryListView(model: model, accountID: account.id,
                                   path: "", title: account.name,
                                   selected: $selected)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(selected.isEmpty ? "先选目录" : "完成并扫描（\(selected.count)）") {
                            Task {
                                await model.setCloudRoots(Array(selected), for: account.id)
                                dismiss()
                                onDone?()
                            }
                        }
                        .disabled(selected.isEmpty)
                    }
                }
        }
        .onAppear {
            if !loaded {
                loaded = true
                selected = Set(account.selectedRoots)
            }
        }
    }
}

struct CloudDirectoryListView: View {
    @ObservedObject var model: AppModel
    let accountID: String
    let path: String
    let title: String
    @Binding var selected: Set<String>
    @State private var entries: [WebDAVEntry] = []
    @State private var loading = true
    @State private var errorText: String?

    var body: some View {
        List {
            Section {
                Button {
                    toggle(path)
                } label: {
                    HStack {
                        Image(systemName: selected.contains(path)
                              ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selected.contains(path) ? Color.accentColor : Color.secondary)
                        Text(path.isEmpty ? "整个云盘" : "选此目录（\(title)）")
                    }
                }
            } footer: {
                Text("勾选要加入曲库的目录，可多选；只扫描选的目录。选了上级目录就不用再选它的子目录。")
            }
            Section("子目录") {
                ForEach(entries.filter(\.isDirectory)) { entry in
                    HStack {
                        Button {
                            toggle(entry.path)
                        } label: {
                            Image(systemName: selected.contains(entry.path)
                                  ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selected.contains(entry.path)
                                                 ? Color.accentColor : Color.secondary)
                        }
                        .buttonStyle(.plain)
                        NavigationLink {
                            CloudDirectoryListView(model: model, accountID: accountID,
                                                   path: entry.path, title: entry.name,
                                                   selected: $selected)
                        } label: {
                            Label(entry.name, systemImage: "folder")
                        }
                    }
                }
                if !loading && entries.filter(\.isDirectory).isEmpty {
                    Text("没有子目录").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(title)
        .overlay {
            if loading { ProgressView("正在打开云盘…") }
            else if let errorText {
                EmptyState(icon: "cloud.slash", title: "打不开这个目录", message: errorText)
            }
        }
        .task {
            do {
                entries = try await model.cloudList(accountID: accountID, path: path)
            } catch {
                errorText = AppModel.humanError(error)
            }
            loading = false
        }
    }

    private func toggle(_ path: String) {
        if selected.contains(path) { selected.remove(path) }
        else { selected.insert(path) }
    }
}

struct EmptyState: View {
    let icon: String
    let title: String
    let message: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.largeTitle).foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(message).font(.footnote).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(32)
    }
}
#endif
