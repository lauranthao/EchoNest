import PlaybackCore
#if canImport(SwiftUI)
import SwiftUI

// MARK: - 资料库

struct EchoLibraryShortcuts: View {
    @ObservedObject var model: AppModel

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 10)], spacing: 10) {
            chip(.favorites, "收藏", "star.fill", model.favorites.count)
            chip(.downloads, "已下载", "arrow.down.circle.fill", model.downloadedTracks.count)
            chip(.recentTracks, "最近播放", "clock.fill", model.recent.count)
            chip(.localTracks, "本地歌曲", "folder.fill", model.localTracks.count)
            chip(.favoriteAlbums, "收藏专辑", "heart.square.fill", nil)
        }
    }

    private func chip(_ destination: EchoDestination, _ title: String, _ icon: String, _ count: Int?) -> some View {
        NavigationLink(value: destination) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.title3).foregroundStyle(.tint).frame(width: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(LocalizedStringKey(title)).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    if let count { Text("\(count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 60)
            .background(EchoTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(EchoCardPressStyle())
    }
}

struct EchoLibraryBrowser: View {
    @ObservedObject var model: AppModel
    @AppStorage("echonest.library.tab") private var tab = "albums"
    @AppStorage("echonest.library.grid") private var grid = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let limit = 30

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("浏览资料库").font(.title.bold())
                Spacer()
                if tab != "songs" {
                    Button {
                        withAnimation(reduceMotion ? nil : EchoMotionToken.standard) { grid.toggle() }
                    } label: {
                        Image(systemName: grid ? "list.bullet" : "square.grid.2x2")
                            .font(.headline).frame(width: 44, height: 44)
                    }
                    .accessibilityLabel(grid ? "切换为列表" : "切换为网格")
                }
            }
            Picker("分类", selection: $tab) {
                Text("歌单").tag("playlists")
                Text("专辑").tag("albums")
                Text("歌手").tag("artists")
                Text("歌曲").tag("songs")
            }
            .pickerStyle(.segmented)
            content
        }
    }

    @ViewBuilder private var content: some View {
        switch tab {
        case "playlists":
            collection(Array(model.playlists.prefix(limit)), total: model.playlists.count, all: .playlists) { item in
                cell(.playlist(item), item.name, item.songCount.map { "\($0) 首" } ?? "歌单") {
                    PlaylistCoverView(model: model, playlist: item)
                }
            }
        case "artists":
            let artists = model.allArtists
            collection(Array(artists.prefix(limit)), total: artists.count, all: .artists) { item in
                cell(.artist(item), item.name, "歌手") {
                    ArtistCoverView(model: model, artist: item, cornerRadius: grid ? 100 : 28)
                        .clipShape(Circle())
                }
            }
        case "songs":
            let songs = model.allSongs
            if songs.isEmpty {
                empty
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(songs.prefix(limit))) { track in
                        TrackRow(model: model, track: track, isCurrent: track.id == model.currentTrack?.id) {
                            Task { await model.play(track, in: songs) }
                        }
                        Divider().padding(.leading, 60)
                    }
                }
                more(.songs, songs.count)
            }
        default:
            let albums = model.allAlbums
            collection(Array(albums.prefix(limit)), total: albums.count, all: .albums) { item in
                cell(.album(item), item.title, item.artist) {
                    AlbumCoverView(model: model, album: item)
                }
            }
        }
    }

    private var empty: some View {
        EmptyState(icon: "music.note.house", title: "这里还没有内容",
                   message: "导入本地歌曲或连接服务器后会显示在这里")
            .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func collection<Item: Identifiable, Cell: View>(
        _ items: [Item], total: Int, all: EchoDestination,
        @ViewBuilder cell: @escaping (Item) -> Cell
    ) -> some View {
        if items.isEmpty {
            empty
        } else {
            if grid {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 16)],
                          alignment: .leading, spacing: 20) {
                    ForEach(items) { cell($0) }
                }
            } else {
                LazyVStack(spacing: 10) { ForEach(items) { cell($0) } }
            }
            more(all, total)
        }
    }

    private func cell<Cover: View>(_ destination: EchoDestination, _ title: String, _ subtitle: String,
                                   @ViewBuilder cover: () -> Cover) -> some View {
        let layout = grid ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                          : AnyLayout(HStackLayout(spacing: 14))
        let art = cover()
        return NavigationLink(value: destination) {
            layout {
                art
                    .aspectRatio(1, contentMode: .fit)
                    .frame(width: grid ? nil : 64, height: grid ? nil : 64)
                    .shadow(color: .black.opacity(0.16), radius: 8, y: 5)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                    Text(subtitle).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
                if !grid { Spacer(minLength: 0) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(EchoCardPressStyle())
    }

    @ViewBuilder private func more(_ destination: EchoDestination, _ total: Int) -> some View {
        NavigationLink(value: destination) {
            Text("查看全部 \(total) 项").font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(EchoTheme.surface, in: Capsule())
        }
    }
}

enum EchoMotionToken {
    static let standard = Animation.spring(response: 0.38, dampingFraction: 0.82)
}

// MARK: - 搜索框

struct EchoSearchField: View {
    @Binding var text: String
    let submit: () -> Void
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(focused ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                TextField("歌名、歌手、专辑或歌单", text: $text)
                    .focused($focused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .onSubmit {
                        focused = false
                        submit()
                    }
                    .frame(minHeight: 44)
                if !text.isEmpty {
                    Button {
                        text = ""
                        focused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除")
                }
            }
            .padding(.leading, 14)
            .background(.regularMaterial, in: Capsule())
            .overlay {
                Capsule().strokeBorder(focused ? Color.accentColor.opacity(0.7) : Color.primary.opacity(0.08),
                                       lineWidth: focused ? 1.5 : 0.6)
                    .allowsHitTesting(false)
            }
            if focused || !text.isEmpty {
                Button("取消") {
                    text = ""
                    focused = false
                }
                .frame(minWidth: 44, minHeight: 44)
                .buttonStyle(.plain)
                .foregroundStyle(.tint)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: 760)
        .animation(reduceMotion ? nil : EchoMotionToken.standard, value: focused)
        .onDisappear { focused = false }
    }
}

/// 搜索首页的“最近在听”。
struct EchoSearchPicks: View {
    @ObservedObject var model: AppModel

    var body: some View {
        if !model.recent.isEmpty {
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(Array(model.recent.prefix(12))) { track in
                            Button { Task { await model.play(track, in: model.recent) } } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    CoverView(model: model, track: track, cornerRadius: 12)
                                        .frame(width: 128, height: 128)
                                    Text(track.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                    Text(track.artist).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                                }
                                .frame(width: 128, alignment: .leading)
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.primary)
                        }
                    }
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } header: {
                Text("最近在听").font(.title2.bold()).foregroundStyle(.primary).textCase(nil)
            }
        }
    }
}

// MARK: - 设置

struct EchoSettingsItem: Identifiable {
    let id: String
    let title: String
    let icon: String
    let detail: String
    let tint: Color
}

struct EchoSettingsRowLabel: View {
    let item: EchoSettingsItem
    var selected = false

    var body: some View {
        HStack(spacing: 14) {
            EchoGlyphTile(systemName: item.icon, tint: item.tint, side: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(LocalizedStringKey(item.title)).font(.body.weight(.medium)).foregroundStyle(.primary)
                if !item.detail.isEmpty {
                    Text(item.detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 60)
        .background(selected ? Color.accentColor.opacity(0.16) : Color.clear)
        .contentShape(Rectangle())
    }
}

/// 歌词区限宽并做上下渐隐。
struct EchoLyricsFrame: ViewModifier {
    func body(content: Content) -> some View {
        content
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.04),
                                         .init(color: .black, location: 0.94), .init(color: .clear, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
    }
}
#endif
