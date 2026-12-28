import Foundation
import PlaybackCore
#if canImport(SwiftUI)
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
#if canImport(CoreImage)
import CoreImage
#endif
#if os(iOS) && canImport(MediaPlayer)
import MediaPlayer
#endif

// 播放页与迷你条（Claude 方案，HAo 对照真实 AppModel/Track/Lyrics 类型适配）。
// 迷你条无进度条。

// MARK: - 迷你条（点按展开，横滑切歌，无进度条）

struct MiniPlayerBar: View {
    @ObservedObject var model: AppModel
    let track: Track
    /// iOS 26.1 tab accessory 自带玻璃容器，embedded 时不再叠自绘背景，
    /// 否则迷你条里多一层。旧系统 safeAreaInset 无容器，保留材质背景。
    var embedded = false
    let open: () -> Void
    @State private var drag: CGFloat = 0

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 12) {
                CoverView(model: model, track: track, cornerRadius: 6)
                    .frame(width: 38, height: 38)
                VStack(alignment: .leading, spacing: 1) {
                    Text(track.title).font(.footnote.weight(.semibold)).lineLimit(1)
                    Text(track.artist).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .offset(x: drag)
            .contentShape(Rectangle())
            .onTapGesture(perform: open)
            .gesture(DragGesture(minimumDistance: 20)
                .onChanged { drag = $0.translation.width * 0.4 }
                .onEnded { value in
                    let x = value.translation.width
                    if x < -50, model.hasNext { Task { await model.next() } }
                    if x > 50, model.hasPrevious { Task { await model.previous() } }
                    withAnimation(.spring()) { drag = 0 }
                })
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)

            if model.isPreparing || model.isBuffering {
                ProgressView().frame(width: 40, height: 44)
            } else {
                Button { Task { await model.toggle() } } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3).frame(width: 40, height: 44)
                }
                .accessibilityLabel(model.isPlaying ? "暂停" : "播放")
            }
            Button { Task { await model.next() } } label: {
                Image(systemName: "forward.fill").frame(width: 40, height: 44)
            }
            .disabled(!model.hasNext)
            .accessibilityLabel("下一首")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background {
            if !embedded {
                RoundedRectangle(cornerRadius: 14)
                    .fill(.regularMaterial)
                    .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
            }
        }
        .padding(.horizontal, embedded ? 0 : 10)
        .padding(.bottom, embedded ? 0 : 4)
    }
}

// MARK: - 播放页

public struct PlayerView: View {
    public init(model: AppModel) { self.model = model }
    private enum Page { case cover, lyrics, queue }

    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var page = Page.cover
    @State private var dismissDrag: CGFloat = 0
    @State private var tint = Color(white: 0.22)
    @State private var scrubbing: Double?
    @State private var coverDrag: CGFloat = 0

    public var body: some View {
        VStack(spacing: 18) {
            // 抓手：全屏页下滑关闭（Minidisc overlay 同款手势）
            Capsule().fill(.white.opacity(0.4)).frame(width: 36, height: 5)
                .frame(maxWidth: .infinity, minHeight: 28)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 8)
                    .onChanged { dismissDrag = max(0, $0.translation.height) }
                    .onEnded { value in
                        if value.translation.height > 110
                            || value.predictedEndTranslation.height > 320 {
                            dismiss()
                        }
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                            dismissDrag = 0
                        }
                    })
                .accessibilityLabel("关闭播放页")
                .accessibilityAddTraits(.isButton)
                .onTapGesture { dismiss() }
            if let track = model.currentTrack {
                if page != .cover { header(track, compact: true) }
                Group {
                    switch page {
                    case .cover: cover(track)
                    case .lyrics: lyrics
                    case .queue: queue
                    }
                }
                .frame(maxHeight: .infinity)
                if page == .cover { header(track, compact: false) }
                if let message = model.errorMessage {
                    Text(message).font(.footnote).foregroundStyle(.orange)
                }
                progress
                controls
                volume
                switcher
            } else {
                Spacer()
                Text("没有正在播放的歌曲")
                Spacer()
            }
        }
        .padding(.horizontal, 26)
        .padding(.top, 4)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .offset(y: dismissDrag)
        .foregroundStyle(.white)
        .tint(.white)
        .background(LinearGradient(colors: [tint, .black], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .task(id: colorKey) { await updateTint() }
    }

    private func cover(_ track: Track) -> some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            CoverView(model: model, track: track, cornerRadius: 10)
                .frame(width: side, height: side)
                .shadow(color: .black.opacity(0.35), radius: 22, y: 12)
                .scaleEffect(model.isPlaying ? 1 : 0.85)
                .offset(x: coverDrag)
                .animation(.spring(response: 0.4, dampingFraction: 0.75), value: model.isPlaying)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 24)
                    .onChanged { value in
                        guard abs(value.translation.width) > abs(value.translation.height)
                        else { return }
                        coverDrag = value.translation.width * 0.45
                    }
                    .onEnded { value in
                        let x = value.translation.width
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                            coverDrag = 0
                        }
                        guard abs(x) > abs(value.translation.height) else { return }
                        if x < -60, model.hasNext { Task { await model.next() } }
                        if x > 60, model.hasPrevious { Task { await model.previous() } }
                    })
        }
    }

    private func header(_ track: Track, compact: Bool) -> some View {
        HStack(spacing: 12) {
            if compact {
                CoverView(model: model, track: track, cornerRadius: 6).frame(width: 52, height: 52)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(track.title).font(compact ? .headline : .title2.bold()).lineLimit(1)
                Text(track.artist).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button { model.toggleFavorite(track) } label: {
                Image(systemName: model.isFavorite(track) ? "heart.fill" : "heart")
                    .foregroundStyle(model.isFavorite(track) ? .pink : .white.opacity(0.85))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel(model.isFavorite(track) ? "取消收藏" : "收藏")
            Menu {
                Button { model.toggleFavorite(track) } label: {
                    Label(model.isFavorite(track) ? "取消收藏" : "收藏",
                          systemImage: model.isFavorite(track) ? "heart.slash" : "heart")
                }
                Button { model.playNext(track) } label: {
                    Label("下一首播放", systemImage: "text.insert")
                }
                Button { model.addToQueue(track) } label: {
                    Label("添加到队列末尾", systemImage: "text.append")
                }
                if track.sourceID != model.localSource.id && !model.isDownloaded(track) {
                    Button { Task { await model.download(track) } } label: {
                        Label("下载到本地", systemImage: "arrow.down.circle")
                    }
                }
                Menu("播放速度") {
                    ForEach([0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { rate in
                        Button("\(rate.formatted())×") { model.setRate(rate) }
                    }
                }
                Text([track.album, track.sourceID == model.localSource.id ? "本地" : (model.sourceName(forSourceID: track.sourceID) ?? "服务器")].compactMap { $0 }.joined(separator: " · "))
            } label: {
                Image(systemName: "ellipsis.circle.fill").font(.title2).frame(width: 44, height: 44)
            }
            .accessibilityLabel("更多")
        }
    }

    // MARK: 歌词（model.lyrics: Lyrics?，lines: [LyricLine]）

    private var lyrics: some View {
        let lines = Array((model.lyrics?.lines ?? []).enumerated())
        // 无时间戳歌词静态展示：不高亮、不点行 seek、不自动滚动。
        let synced = model.lyrics?.isSynced ?? false
        let active = synced
            ? lines.last { $0.element.time <= model.position }?.offset : nil
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    if lines.isEmpty { Text("暂无歌词").foregroundStyle(.white.opacity(0.6)) }
                    ForEach(lines, id: \.offset) { item in
                        Button {
                            if synced { Task { await model.seek(to: item.element.time) } }
                        } label: {
                            Text(item.element.text)
                                .font(.title2.bold())
                                .multilineTextAlignment(.leading)
                                .foregroundStyle(.white.opacity(
                                !synced || item.offset == active ? 1 : 0.35))
                        }
                        .buttonStyle(.plain)
                        .id(item.offset)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .mask(LinearGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: 0.12),
                .init(color: .black, location: 0.82),
                .init(color: .clear, location: 1)
            ], startPoint: .top, endPoint: .bottom))
            .onAppear { if let active { proxy.scrollTo(active, anchor: .center) } }
            .onChange(of: active) { index in
                if let index { withAnimation { proxy.scrollTo(index, anchor: .center) } }
            }
        }
    }

    private var queue: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                queuePill("shuffle", "随机", on: model.shuffle) { model.shuffle.toggle() }
                queuePill(model.repeatMode == .one ? "repeat.1" : "repeat",
                          model.repeatMode == .off ? "循环关"
                              : model.repeatMode == .all ? "列表循环" : "单曲循环",
                          on: model.repeatMode != .off) { model.cycleRepeatMode() }
                Spacer()
                Text("\(model.queue.count) 首").font(.caption)
                    .foregroundStyle(.white.opacity(0.6))
            }
        List {
            ForEach(Array(model.queue.enumerated()), id: \.offset) { index, item in
                Button { Task { await model.playQueueIndex(index) } } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(item.title).lineLimit(1)
                            Text(item.artist).font(.caption).foregroundStyle(.white.opacity(0.6))
                        }
                        Spacer()
                        if index == model.queueIndex { Image(systemName: "speaker.wave.2.fill") }
                    }
                }
                .listRowBackground(Color.clear)
            }
            .onMove { model.moveQueue(from: $0, to: $1) }
            .onDelete { offsets in
                for index in offsets where model.queue.indices.contains(index) {
                    model.removeFromQueue(model.queue[index])
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        }
    }

    private func queuePill(_ icon: String, _ label: String, on: Bool,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(label, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.white.opacity(on ? 0.28 : 0.12), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var progress: some View {
        let value = scrubbing ?? model.position
        let total = max(model.duration, 1)
        return VStack(spacing: 6) {
            GeometryReader { geo in
                let fraction = min(max(value / total, 0), 1)
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.28))
                    Capsule().fill(.white)
                        .frame(width: max(geo.size.width * fraction, scrubbing == nil ? 0 : 6))
                }
                .frame(height: scrubbing == nil ? 5 : 11)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        let ratio = min(max(gesture.location.x / max(geo.size.width, 1), 0), 1)
                        scrubbing = ratio * total
                    }
                    .onEnded { _ in
                        if let target = scrubbing {
                            Task { await model.seek(to: target) }
                        }
                        scrubbing = nil
                    })
                .animation(.easeOut(duration: 0.15), value: scrubbing == nil)
            }
            .frame(height: 24)
            HStack {
                Text(clock(value))
                Spacer()
                Text("−" + clock(model.duration - value))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.white.opacity(0.6))
        }
    }

    private var volume: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill").font(.caption)
                .foregroundStyle(.white.opacity(0.6)).frame(width: 20)
            #if os(iOS) && canImport(MediaPlayer)
            SystemVolumeView().frame(height: 24)
            #else
            Capsule().fill(.white.opacity(0.28)).frame(height: 5)
            #endif
            Image(systemName: "speaker.wave.3.fill").font(.caption)
                .foregroundStyle(.white.opacity(0.6)).frame(width: 20)
        }
        .accessibilityLabel("音量")
    }

    private var controls: some View {
        HStack(spacing: 56) {
            Button { Task { await model.previous() } } label: { Image(systemName: "backward.fill") }
                .disabled(!model.hasPrevious)
                .accessibilityLabel("上一首")
            Button { Task { await model.toggle() } } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 46)).frame(width: 56, height: 56)
            }
            .overlay { if model.isPreparing || model.isBuffering { ProgressView().offset(y: 40) } }
            .accessibilityLabel(model.isPlaying ? "暂停" : "播放")
            Button { Task { await model.next() } } label: { Image(systemName: "forward.fill") }
                .disabled(!model.hasNext)
                .accessibilityLabel("下一首")
        }
        .font(.title)
    }

    private var switcher: some View {
        HStack {
            toggleButton("quote.bubble", "歌词", on: page == .lyrics) {
                page = page == .lyrics ? .cover : .lyrics
            }
            Spacer()
            #if canImport(AVKit) && os(iOS)
            AirPlayButton().frame(width: 44, height: 44)
            #endif
            Spacer()
            toggleButton("list.bullet", "队列", on: page == .queue) {
                page = page == .queue ? .cover : .queue
            }
        }
    }

    private func toggleButton(_ icon: String, _ label: String, on: Bool,
                              action: @escaping () -> Void) -> some View {
        Button { withAnimation { action() } } label: {
            Image(systemName: icon)
                .frame(width: 44, height: 44)
                .background(.white.opacity(on ? 0.22 : 0), in: Circle())
        }
        .accessibilityLabel(label)
    }

    private func clock(_ seconds: Double) -> String {
        let n = seconds.isFinite ? Int(max(seconds, 0)) : 0
        return String(format: "%d:%02d", n / 60, n % 60)
    }

    // MARK: 封面取色

    private var colorKey: String {
        "\(model.currentTrack.map { "\($0.id)" } ?? "")|\(model.coverData?.count ?? 0)|\(model.coverURL?.absoluteString ?? "")"
    }

    private func updateTint() async {
        var data = model.coverData
        if data == nil, let url = model.coverURL {
            data = try? await URLSession.shared.data(from: url).0
        }
        guard !Task.isCancelled else { return }
        guard let data, let input = CIImage(data: data),
              let output = CIFilter(name: "CIAreaAverage", parameters: [
                kCIInputImageKey: input,
                kCIInputExtentKey: CIVector(cgRect: input.extent)])?.outputImage
        else {
            tint = Color(white: 0.22)
            return
        }
        var p = [UInt8](repeating: 0, count: 4)
        CIContext().render(output, toBitmap: &p, rowBytes: 4,
                           bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                           format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        // 压暗，保证白字可读
        withAnimation(.easeInOut(duration: 0.4)) {
            tint = Color(red: Double(p[0]) / 255 * 0.65,
                         green: Double(p[1]) / 255 * 0.65,
                         blue: Double(p[2]) / 255 * 0.65)
        }
    }
}

#if os(iOS) && canImport(MediaPlayer)
/// 系统音量条（Minidisc VolumeSection 同款做法，MPVolumeView 自写封装）。
private struct SystemVolumeView: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: .zero)
        view.showsRouteButton = false
        view.tintColor = .white
        return view
    }
    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}
#endif

#endif
