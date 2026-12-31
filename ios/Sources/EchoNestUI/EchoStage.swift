import PlaybackCore
#if canImport(SwiftUI)
import SwiftUI

/// 发现页：整屏宽的专辑大图轮播，iPad 一屏多张。
struct EchoDiscoverCarousel: View {
    @ObservedObject var model: AppModel
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        let albums = Array(model.allAlbums.prefix(8))
        if !albums.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 14) {
                    ForEach(albums) { album in
                        NavigationLink(value: EchoDestination.album(album)) { card(album) }
                            .buttonStyle(EchoCardPressStyle())
                            .containerRelativeFrame(.horizontal, count: sizeClass == .regular ? 2 : 1, spacing: 14)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .contentMargins(.horizontal, 20, for: .scrollContent)
            .frame(height: 340)
        }
    }

    private func card(_ album: Album) -> some View {
        Color.clear
            .overlay {
                AlbumCoverView(model: model, album: album)
                    .aspectRatio(1, contentMode: .fill)
                    .accessibilityHidden(true)
            }
            .overlay {
                LinearGradient(colors: [.clear, .black.opacity(0.82)], startPoint: .center, endPoint: .bottom)
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("精选专辑").font(.footnote.weight(.bold)).opacity(0.7)
                    Text(album.title).font(.title.bold()).lineLimit(2)
                    Text(album.artist).font(.subheadline).opacity(0.85).lineLimit(1)
                }
                .foregroundStyle(.white)
                .multilineTextAlignment(.leading)
                .padding(20)
            }
            .frame(height: 340)
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}

/// 资料库顶部大横幅：总览加播放全部、随机播放。
struct EchoLibraryBanner: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let songs = model.allSongs
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(songs.count) 首歌曲").font(.largeTitle.bold().monospacedDigit())
                Text("\(model.allAlbums.count) 张专辑 · \(model.allArtists.count) 位歌手")
                    .font(.subheadline.weight(.medium)).opacity(0.85)
            }
            if let first = songs.first {
                HStack(spacing: 12) {
                    action("播放全部", "play.fill") { await model.play(first, in: songs) }
                    action("随机播放", "shuffle") { await model.playShuffled(songs) }
                }
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(22)
        .background(LinearGradient(colors: [EchoTheme.accent, .purple],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 26, style: .continuous))
    }

    private func action(_ title: String, _ icon: String, _ run: @escaping () async -> Void) -> some View {
        Button { Task { await run() } } label: {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.bold))
                .frame(maxWidth: .infinity, minHeight: 46)
                .background(.white.opacity(0.22), in: Capsule())
        }
        .buttonStyle(EchoCardPressStyle())
    }
}

/// 详情页头图面板：封面铺满模糊背景，内容固定用深色外观保证白字可读。
struct EchoHeroPanel<Cover: View>: ViewModifier {
    let cover: () -> Cover

    func body(content: Content) -> some View {
        content
            .environment(\.colorScheme, .dark)
            .padding(.bottom, 18)
            .frame(maxWidth: .infinity)
            .background {
                ZStack {
                    Color(white: 0.16)
                    cover().scaledToFill().blur(radius: 55, opaque: true)
                    LinearGradient(colors: [.black.opacity(0.35), .black.opacity(0.72)],
                                   startPoint: .top, endPoint: .bottom)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
            .padding(.horizontal, 10)
    }
}

/// 设置页数字概览。
struct EchoStatTiles: View {
    let values: [(String, Int)]

    var body: some View {
        HStack(spacing: 10) {
            ForEach(values, id: \.0) { item in
                VStack(spacing: 2) {
                    Text("\(item.1)").font(.title2.bold().monospacedDigit()).minimumScaleFactor(0.6).lineLimit(1)
                    Text(LocalizedStringKey(item.0)).font(.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 68)
                .background(EchoTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
    }
}
#endif
