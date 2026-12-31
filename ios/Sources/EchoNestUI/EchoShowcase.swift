import PlaybackCore
#if canImport(SwiftUI)
import SwiftUI

/// 主页头图卡：封面模糊铺底，大封面做主角。
struct EchoFeatureCard: View {
    @ObservedObject var model: AppModel
    let track: Track
    let list: [Track]
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button { Task { await model.play(track, in: list) } } label: {
            let stack = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
                : AnyLayout(HStackLayout(spacing: 20))
            stack {
                CoverView(model: model, track: track, cornerRadius: 12)
                    .frame(width: 136, height: 136)
                    .shadow(color: .black.opacity(0.35), radius: 18, y: 10)
                VStack(alignment: .leading, spacing: 6) {
                    Text("继续聆听").font(.footnote.weight(.semibold)).opacity(0.75)
                    Text(track.title).font(.title2.bold()).lineLimit(2)
                    Text(track.artist).font(.subheadline).opacity(0.8).lineLimit(1)
                    Label("播放", systemImage: "play.fill")
                        .font(.subheadline.weight(.bold))
                        .padding(.horizontal, 20).frame(minHeight: 44)
                        .background(.white.opacity(0.22), in: Capsule())
                        .padding(.top, 6)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white)
            .multilineTextAlignment(.leading)
            .padding(20)
            .background {
                ZStack {
                    CoverView(model: model, track: track, cornerRadius: 0)
                        .scaleEffect(1.8)
                        .blur(radius: 50)
                    Color.black.opacity(0.42)
                }
                .accessibilityHidden(true)
            }
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 16, y: 8)
            .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

/// 资料库入口卡片。
struct EchoLibraryTile: View {
    let icon: String
    let title: String
    let count: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: icon).font(.title2.weight(.semibold)).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(LocalizedStringKey(title)).font(.headline).foregroundStyle(.primary)
                Text("\(count)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 96, alignment: .leading)
        .padding(16)
        .background(EchoTheme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

/// 搜索首页与设置顶部用的彩色大卡。
struct EchoColorCard: View {
    let title: String
    let detail: String
    let icon: String
    let colors: [Color]

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(LocalizedStringKey(title)).font(.title3.bold())
                Text(detail).font(.footnote.weight(.medium)).opacity(0.85)
            }
            Spacer(minLength: 12)
            Image(systemName: icon).font(.system(size: 52, weight: .semibold)).opacity(0.45)
                .rotationEffect(.degrees(14))
                .accessibilityHidden(true)
        }
        .foregroundStyle(.white)
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: 116)
        .background(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

struct EchoSettingsHeader: View {
    let title: String
    let detail: String
    let icon: String
    let colors: [Color]

    var body: some View {
        Section {
            EchoColorCard(title: title, detail: String(localized: String.LocalizationValue(detail)),
                          icon: icon, colors: colors)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
        }
    }
}
#endif
