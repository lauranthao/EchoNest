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

// 播放页与迷你条（Claude 方案，HAo 对照真实 AppModel/Track/Lyrics 类型适配）。
// 迷你条无进度条。

// MARK: - 迷你条（点按展开，横滑切歌，无进度条）

struct MiniPlayerBar: View {
    @ObservedObject var model: AppModel
    let track: Track
    let open: () -> Void
    @State private var drag: CGFloat = 0

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 12) {
                CoverView(model: model, track: track, cornerRadius: 6)
                    .frame(width: 42, height: 42)
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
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
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
        .padding(.horizontal, 10)
        .padding(.bottom, 4)
    }
}

// MARK: - 播放页

public struct PlayerView: View {
    public init(model: AppModel) { self.model = model }
    private enum Page { case cover, lyrics, queue }

    @ObservedObject var model: AppModel
    @State private var page = Page.cover
    @State private var tint = Color(white: 0.22)
    @State private var scrubbing: Double?

    public var body: some View {
        VStack(spacing: 18) {
            Capsule().fill(.white.opacity(0.4)).frame(width: 36, height: 5)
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
                switcher
            } else {
                Spacer()
                Text("没有正在播放的歌曲")
                Spacer()
            }
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 12)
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
                .animation(.spring(response: 0.4, dampingFraction: 0.75), value: model.isPlaying)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 30).onEnded { value in
                    let x = value.translation.width
                    guard abs(x) > abs(value.translation.height) else { return }
                    if x < -50, model.hasNext { Task { await model.next() } }
                    if x > 50, model.hasPrevious { Task { await model.previous() } }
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
            Menu {
                Button { model.toggleFavorite(track) } label: {
                    Label(model.isFavorite(track) ? "取消收藏" : "收藏",
                          systemImage: model.isFavorite(track) ? "heart.slash" : "heart")
                }
                Button { model.addToQueue(track) } label: {
                    Label("添加到队列末尾", systemImage: "text.append")
                }
                Menu("播放速度") {
                    ForEach([0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { rate in
                        Button("\(rate.formatted())×") { model.setRate(rate) }
                    }
                }
                Text([track.album, track.sourceID == model.localSource.id ? "本地" : "服务器"].compactMap { $0 }.joined(separator: " · "))
            } label: {
                Image(systemName: "ellipsis.circle.fill").font(.title2).frame(width: 44, height: 44)
            }
            .accessibilityLabel("更多")
        }
    }

    // MARK: 歌词（model.lyrics: Lyrics?，lines: [LyricLine]）

    private var lyrics: some View {
        let lines = Array((model.lyrics?.lines ?? []).enumerated())
        let active = lines.last { $0.element.time <= model.position }?.offset
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    if lines.isEmpty { Text("暂无歌词").foregroundStyle(.white.opacity(0.6)) }
                    ForEach(lines, id: \.offset) { item in
                        Button { Task { await model.seek(to: item.element.time) } } label: {
                            Text(item.element.text)
                                .font(.title2.bold())
                                .multilineTextAlignment(.leading)
                                .foregroundStyle(.white.opacity(item.offset == active ? 1 : 0.35))
                        }
                        .buttonStyle(.plain)
                        .id(item.offset)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onAppear { if let active { proxy.scrollTo(active, anchor: .center) } }
            .onChange(of: active) { index in
                if let index { withAnimation { proxy.scrollTo(index, anchor: .center) } }
            }
        }
    }

    private var queue: some View {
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

    private var progress: some View {
        let value = scrubbing ?? model.position
        return VStack(spacing: 2) {
            Slider(value: Binding(get: { min(value, max(model.duration, 1)) },
                                  set: { scrubbing = $0 }),
                   in: 0...max(model.duration, 1)) { editing in
                if !editing, let target = scrubbing {
                    Task { await model.seek(to: target) }
                    scrubbing = nil
                }
            }
            HStack {
                Text(clock(value))
                Spacer()
                Text("−" + clock(model.duration - value))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.white.opacity(0.6))
        }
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
            toggleButton("shuffle", "随机", on: model.shuffle) { model.shuffle.toggle() }
            Spacer()
            toggleButton(model.repeatMode == .one ? "repeat.1" : "repeat", "切换循环模式", on: model.repeatMode != .off) { model.cycleRepeatMode() }
            Spacer()
            toggleButton("list.bullet", "队列", on: page == .queue) {
                page = page == .queue ? .cover : .queue
            }
            #if canImport(AVKit) && os(iOS)
            AirPlayButton().frame(width: 44, height: 44)
            #endif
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

#endif
