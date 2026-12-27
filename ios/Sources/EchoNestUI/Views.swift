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
        .safeAreaInset(edge: .bottom) {
            if let track = model.currentTrack {
                MiniPlayerBar(model: model, track: track) { showPlayer = true }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 4)
            }
        }
        .sheet(isPresented: $showPlayer) {
            PlayerView(model: model).presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showSettings) { SettingsView(model: model) }
        .sheet(isPresented: $showOnboarding) {
            OnboardingView(model: model, showSettings: $showSettings)
        }
        .task {
            await model.restore()
            if !model.onboardingDone && !model.hasServer && model.localTracks.isEmpty {
                showOnboarding = true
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
        .fileImporter(isPresented: $importing,
                      allowedContentTypes: [.audio, .folder, .plainText,
                                            UTType(filenameExtension: "lrc") ?? .data],
                      allowsMultipleSelection: true) { result in
            if case let .success(urls) = result {
                Task {
                    await model.importLocal(urls)
                    model.onboardingDone = true
                    dismiss()
                }
            }
        }
    }
}

// MARK: - 封面

struct CoverView: View {
    @ObservedObject var model: AppModel
    let track: Track?
    var cornerRadius: CGFloat = 8
    @State private var url: URL?
    @State private var data: Data?

    var body: some View {
        ZStack {
            LinearGradient(colors: [.indigo.opacity(0.75), .teal.opacity(0.75)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            if let effectiveData, let image = platformImage(effectiveData) {
                image.resizable().scaledToFill()
            } else if let effectiveURL {
                AsyncImage(url: effectiveURL) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() }
                    else { placeholder }
                }
            } else { placeholder }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
        .task(id: track?.id) {
            url = nil; data = nil
            guard let track else { return }
            if track.id == model.currentTrack?.id {
                url = model.coverURL; data = model.coverData
                if url != nil || data != nil { return }
            }
            if track.sourceID == model.localSource.id {
                data = await model.localSource.artworkData(for: track)
            } else {
                url = await model.coverURL(for: track.coverArtID)
            }
        }
    }
    private var isCurrent: Bool { track != nil && track?.id == model.currentTrack?.id }
    private var effectiveData: Data? { data ?? (isCurrent ? model.coverData : nil) }
    private var effectiveURL: URL? { url ?? (isCurrent ? model.coverURL : nil) }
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
    @State private var url: URL?
    @State private var data: Data?
    var body: some View {
        ZStack {
            LinearGradient(colors: [.purple.opacity(0.7), .blue.opacity(0.7)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            if let data {
                #if canImport(UIKit)
                if let ui = UIImage(data: data) {
                    Image(uiImage: ui).resizable().scaledToFill()
                } else {
                    Image(systemName: "opticaldisc").foregroundStyle(.white.opacity(0.85))
                }
                #else
                Image(systemName: "opticaldisc").foregroundStyle(.white.opacity(0.85))
                #endif
            } else if let url {
                AsyncImage(url: url) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() }
                    else { Image(systemName: "opticaldisc").foregroundStyle(.white.opacity(0.85)) }
                }
            } else {
                Image(systemName: "opticaldisc").foregroundStyle(.white.opacity(0.85))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .task(id: album.id) {
            if album.sourceID == model.localSource.id {
                if let track = model.localTracks.first(where: {
                    $0.artist == album.artist && ($0.album ?? "未知专辑") == album.title
                }) {
                    data = await model.localSource.artworkData(for: track)
                }
            } else {
                url = await model.coverURL(for: album.coverArtID)
            }
        }
    }
}

// MARK: - 迷你播放条（无进度条）

struct MiniPlayerBar: View {
    @ObservedObject var model: AppModel
    let track: Track
    let onTap: () -> Void
    var body: some View {
        HStack(spacing: 12) {
            Button(action: onTap) {
                HStack(spacing: 10) {
                    CoverView(model: model, track: track, cornerRadius: 6)
                        .frame(width: 44, height: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title).lineLimit(1).font(.subheadline.weight(.semibold))
                        Text(model.isPreparing ? "加载中…" : track.artist)
                            .lineLimit(1).font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .buttonStyle(.plain)
            if model.isPreparing || model.isBuffering { ProgressView() }
            Button { Task { await model.toggle() } } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title3).frame(width: 44, height: 44)
            }
            Button { Task { await model.next() } } label: {
                Image(systemName: "forward.fill").frame(width: 44, height: 44)
            }
            .disabled(!model.hasNext)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
    }
}

// MARK: - 播放页

public struct PlayerView: View {
    @ObservedObject var model: AppModel
    @State private var showLyrics = false
    @State private var showQueue = false
    @State private var scrubValue: Double?
    @Environment(\.dismiss) private var dismiss
    public init(model: AppModel) { self.model = model }

    public var body: some View {
        ZStack {
            LinearGradient(colors: [Color.indigo.opacity(0.35), Color.clear],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
            VStack(spacing: 18) {
                HStack {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.down")
                            .font(.body.weight(.semibold))
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("关闭播放页")
                    Spacer()
                }
                .padding(.horizontal, 12)
                if showLyrics, let lyrics = model.lyrics {
                    LyricsView(lyrics: lyrics, currentTime: model.position) { time in
                        Task { await model.seek(to: time) }
                    }
                    .frame(maxHeight: .infinity)
                } else {
                    Spacer(minLength: 8)
                    CoverView(model: model, track: model.currentTrack, cornerRadius: 16)
                        .aspectRatio(1, contentMode: .fit)
                        .padding(.horizontal, 36)
                        .shadow(color: .black.opacity(0.25), radius: 24, y: 12)
                        .scaleEffect(model.isPlaying ? 1 : 0.92)
                        .animation(.spring(response: 0.4), value: model.isPlaying)
                        .onTapGesture { if model.lyrics != nil { showLyrics = true } }
                    Spacer(minLength: 8)
                }
                VStack(spacing: 4) {
                    Text(model.currentTrack?.title ?? "没在播放")
                        .font(.title3.weight(.bold)).lineLimit(2).multilineTextAlignment(.center)
                    Text(model.currentTrack?.artist ?? "")
                        .foregroundStyle(.secondary).lineLimit(1)
                    if let album = model.currentTrack?.album {
                        Text(album).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                    }
                    if let error = model.errorMessage {
                        Text(error).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
                    }
                }
                .padding(.horizontal, 28)

                VStack(spacing: 2) {
                    Slider(value: Binding(
                        get: { scrubValue ?? model.position },
                        set: { scrubValue = $0 }),
                        in: 0...max(1, model.duration),
                        onEditingChanged: { editing in
                            if !editing, let value = scrubValue {
                                scrubValue = nil
                                Task { await model.seek(to: value) }
                            }
                        })
                    HStack {
                        Text(timeText(scrubValue ?? model.position))
                        Spacer()
                        Text("-" + timeText(max(0, model.duration - (scrubValue ?? model.position))))
                    }
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 28)

                HStack(spacing: 34) {
                    Button { Task { await model.previous() } } label: {
                        Image(systemName: "backward.fill").font(.title).frame(width: 56, height: 56)
                    }
                    Button { Task { await model.toggle() } } label: {
                        if model.isPreparing {
                            ProgressView().frame(width: 72, height: 72)
                        } else {
                            Image(systemName: model.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                                .font(.system(size: 72))
                        }
                    }
                    Button { Task { await model.next() } } label: {
                        Image(systemName: "forward.fill").font(.title).frame(width: 56, height: 56)
                    }
                    .disabled(!model.hasNext)
                }

                HStack(spacing: 8) {
                    iconButton("shuffle", active: model.shuffle) { model.shuffle.toggle() }
                    iconButton(model.repeatMode == .one ? "repeat.1" : "repeat",
                               active: model.repeatMode != .off) {
                        model.repeatMode = model.repeatMode.next
                    }
                    if let track = model.currentTrack {
                        iconButton(model.isFavorite(track) ? "heart.fill" : "heart",
                                   active: model.isFavorite(track)) { model.toggleFavorite(track) }
                    }
                    iconButton("text.quote", active: showLyrics) {
                        showLyrics.toggle()
                    }
                    .disabled(model.lyrics == nil)
                    iconButton("list.bullet", active: false) { showQueue = true }
                    #if canImport(AVKit) && os(iOS)
                    AirPlayButton().frame(width: 48, height: 44)
                    #endif
                    Menu {
                        ForEach([0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { rate in
                            Button {
                                model.playbackRate = rate
                            } label: {
                                if model.playbackRate == rate {
                                    Label("\(rate, specifier: "%.2g")×", systemImage: "checkmark")
                                } else { Text("\(rate, specifier: "%.2g")×") }
                            }
                        }
                    } label: {
                        Text("\(model.playbackRate, specifier: "%.2g")×")
                            .font(.subheadline.weight(.semibold))
                            .frame(width: 48, height: 44)
                    }
                }
                .padding(.bottom, 12)
            }
        }
        .sheet(isPresented: $showQueue) { QueueView(model: model) }
        .onChange(of: model.currentTrack?.id) { _ in showLyrics = false }
    }

    private func iconButton(_ name: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .foregroundStyle(active ? Color.accentColor : Color.secondary)
                .frame(width: 48, height: 44)
        }
    }
    private func timeText(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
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

// MARK: - 主页

struct HomeView: View {
    @ObservedObject var model: AppModel
    @Binding var showSettings: Bool
    @State private var importing = false
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    if !model.recent.isEmpty {
                        sectionTitle("继续听")
                        trackList(Array(model.recent.prefix(5)))
                    }
                    if !model.albums.isEmpty {
                        sectionTitle("最近专辑")
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 14) {
                                ForEach(model.albums) { album in
                                    NavigationLink {
                                        AlbumDetailView(model: model, album: album)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 6) {
                                            AlbumCoverView(model: model, album: album)
                                                .frame(width: 150, height: 150)
                                            Text(album.title).font(.subheadline.weight(.semibold))
                                                .lineLimit(1).foregroundStyle(.primary)
                                            Text(album.artist).font(.caption)
                                                .foregroundStyle(.secondary).lineLimit(1)
                                        }
                                        .frame(width: 150, alignment: .leading)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 20)
                        }
                    }
                    if !model.playlists.isEmpty {
                        sectionTitle("歌单")
                        VStack(spacing: 0) {
                            ForEach(model.playlists) { playlist in
                                NavigationLink {
                                    PlaylistDetailView(model: model, playlist: playlist)
                                } label: {
                                    HStack(spacing: 12) {
                                        RoundedRectangle(cornerRadius: 8)
                                            .fill(.quaternary)
                                            .overlay(Image(systemName: "music.note.list")
                                                .foregroundStyle(.secondary))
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
                    if !model.discoverSongs.isEmpty {
                        sectionTitle("随便听听")
                        trackList(Array(model.discoverSongs.prefix(5)))
                    }
                    if !model.localTracks.isEmpty {
                        sectionTitle("本地歌曲")
                        trackList(Array(model.localTracks.prefix(5)))
                    }
                    if model.albums.isEmpty && model.playlists.isEmpty && model.recent.isEmpty
                        && model.localTracks.isEmpty {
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
                .padding(.vertical, 16)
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
            .fileImporter(isPresented: $importing,
                          allowedContentTypes: [.audio, .folder, .plainText,
                                                UTType(filenameExtension: "lrc") ?? .data],
                          allowsMultipleSelection: true) { result in
                if case let .success(urls) = result {
                    Task { await model.importLocal(urls) }
                }
            }
        }
    }
    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(.title3.weight(.bold)).padding(.horizontal, 20)
    }
    private func trackList(_ tracks: [Track]) -> some View {
        VStack(spacing: 0) {
            ForEach(tracks) { track in
                TrackRow(model: model, track: track,
                         isCurrent: track.id == model.currentTrack?.id) {
                    Task { await model.play(track, in: tracks) }
                }
                .padding(.horizontal, 20).padding(.vertical, 4)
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
                    if model.discoverSongs.isEmpty && model.allAlbums.isEmpty {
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
            .overlay {
                if model.searchResults.isEmpty && model.searchAlbums.isEmpty
                    && model.searchArtists.isEmpty && !model.isSearching {
                    EmptyState(icon: "magnifyingglass", title: "搜你的服务器和本地歌曲",
                               message: model.errorMessage ?? "输入歌名回车搜索，本地和服务器一起搜")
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
            .fileImporter(isPresented: $importing,
                          allowedContentTypes: [.audio, .folder, .plainText,
                                                UTType(filenameExtension: "lrc") ?? .data],
                          allowsMultipleSelection: true) { result in
                if case let .success(urls) = result {
                    Task { await model.importLocal(urls) }
                }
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
                    Text(track.artist).lineLimit(1)
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if isCurrent {
                    Image(systemName: model.isPlaying ? "speaker.wave.2.fill" : "pause.fill")
                        .foregroundStyle(.tint)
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
    @State private var password = ""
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
                        Text(model.hasServer ? "已连接" : "未连接").foregroundStyle(.secondary)
                    }
                    Text("本地和服务器共用同一套界面、搜索和播放队列。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("音乐服务器（Subsonic / Navidrome）") {
                    TextField("https://music.example.com 或 http://192.168.1.10:4533",
                              text: $model.serverURLText)
                        .textContentType(.URL)
                        #if os(iOS)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                    TextField("用户名", text: $model.usernameText)
                        .textContentType(.username)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                    SecureField("密码", text: $password)
                        .textContentType(.password)
                    Button("保存并测试连接") {
                        Task {
                            await model.saveAndTestServer(password: password)
                            password = ""
                        }
                    }
                    .disabled(model.serverURLText.isEmpty || model.usernameText.isEmpty || password.isEmpty)
                    if model.hasServer {
                        Button("刷新专辑和歌单") { Task { await model.refreshLibrary() } }
                        Button("删除服务器", role: .destructive) {
                            Task { await model.deleteServer() }
                        }
                    }
                    Text(model.serverStatus).font(.footnote).foregroundStyle(.secondary)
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
                Section {
                    Text("密码只存在这台设备的钥匙串里，不上传。公网服务器要用 https，局域网可用 http。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text("EchoNest 0.1.0 build 4").font(.footnote).foregroundStyle(.tertiary)
                }
                if let error = model.errorMessage {
                    Section { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle("设置")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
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
