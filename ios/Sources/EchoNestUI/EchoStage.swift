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

/// 资料库的播放全部与随机播放。
struct EchoLibraryActions: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let songs = model.allSongs
        if let first = songs.first {
            HStack(spacing: 12) {
                action("播放", "play.fill") { await model.play(first, in: songs) }
                action("随机播放", "shuffle") { await model.playShuffled(songs) }
            }
        }
    }

    private func action(_ title: String, _ icon: String, _ run: @escaping () async -> Void) -> some View {
        Button { Task { await run() } } label: {
            Label(title, systemImage: icon)
                .font(.headline)
                .foregroundStyle(.tint)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(EchoCardPressStyle())
    }
}

/// 详情页整页取色背景：封面颜色铺满整个页面，向下过渡到页面底色。
struct EchoDetailBackdrop<Cover: View>: View {
    @ViewBuilder let cover: () -> Cover
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { geo in
            let side = max(geo.size.width, geo.size.height)
            ZStack {
                EchoTheme.pageBase
                cover()
                    .frame(width: side / 4, height: side / 4)
                    .blur(radius: 20, opaque: true)
                    .scaleEffect(4)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
                LinearGradient(colors: [EchoTheme.pageBase.opacity(scheme == .dark ? 0.30 : 0.45),
                                        EchoTheme.pageBase.opacity(scheme == .dark ? 0.68 : 0.80)],
                               startPoint: .top, endPoint: .bottom)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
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

/// 搜索页分类卡：纯色底，左下角标题，右下角斜放一张专辑封面。
struct EchoBrowseTile<Art: View>: View {
    let title: String
    let color: Color
    @ViewBuilder let art: () -> Art

    var body: some View {
        Rectangle()
            .fill(color.gradient)
            .frame(height: 108)
            .overlay(alignment: .bottomTrailing) {
                art()
                    .aspectRatio(1, contentMode: .fit)
                    .frame(width: 70, height: 70)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .rotationEffect(.degrees(22))
                    .offset(x: 12, y: 8)
                    .shadow(color: .black.opacity(0.25), radius: 6, y: 3)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .overlay(alignment: .bottomLeading) {
                Text(LocalizedStringKey(title))
                    .font(.headline)
                    .foregroundStyle(.white)
                    .padding(12)
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
#endif
