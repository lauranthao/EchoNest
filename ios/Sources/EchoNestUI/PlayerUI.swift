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

// 播放页与迷你条（build15 第二批，对照 Minidisc 自写，iOS 16）。
// 迷你条无进度条（chen 规则，覆盖 Minidisc expanded 的进度线）。

// MARK: - 迷你条（封面30圆角8 / callout semibold / caption / title2 触控44）

struct MiniPlayerBar: View {
    @ObservedObject var model: AppModel
    let track: Track
    var embedded = false
    var inline = false
    var namespace: Namespace.ID?
    let open: () -> Void
    @State private var drag: CGFloat = 0
    @State private var flying = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    private var isWideBar: Bool { horizontalSizeClass == .regular && !inline }

    private var statusText: String? {
        if model.isPreparing { return "准备中…" }
        if model.isBuffering { return "缓冲中…" }
        if let error = model.errorMessage { return error }
        return nil
    }

    var body: some View {
        HStack(spacing: EchoSpace.m) {
            cover
            VStack(alignment: .leading, spacing: inline ? 1 : 2) {
                Text(track.title)
                    .font(inline ? .caption.weight(.semibold) : .echoCardTitle)
                    .lineLimit(1)
                Text(statusText ?? track.artist)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if isWideBar {
                Button {
                    echoHaptic()
                    Task { await model.previous() }
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.title2)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .disabled(!model.hasPrevious)
                .opacity(model.hasPrevious ? 1 : 0.3)
                .accessibilityLabel("上一首")
            }
            playPauseButton
            if !inline {
                Button {
                    echoHaptic()
                    Task { await model.next() }
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.title2)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .disabled(!model.hasNext)
                .opacity(model.hasNext ? 1 : 0.3)
                .accessibilityLabel("下一首")
            }
        }
        .buttonStyle(.plain)
        .padding(.leading, inline ? EchoSpace.m : EchoSpace.l)
        .padding(.trailing, EchoSpace.s)
        .padding(.vertical, inline ? EchoSpace.s : EchoSpace.m)
        .background {
            if !embedded {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.regularMaterial)
                    .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
            }
        }
        .offset(x: drag)
        .opacity(1 - min(abs(drag) / 200, 0.4))
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .gesture(swipeGesture)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(track.title)，\(track.artist)")
        .accessibilityHint("点按打开播放页，横滑切歌")
    }

    @ViewBuilder
    private var cover: some View {
        let side: CGFloat = isWideBar ? 38 : 30
        let base = CoverView(model: model, track: track, cornerRadius: EchoRadius.row)
            .frame(width: side, height: side)
        if let namespace {
            base.matchedGeometryEffect(id: "playerCover", in: namespace)
        } else {
            base
        }
    }

    /// 缓冲不换 spinner：播放键保持原图标，状态文案占歌手行。
    private var playPauseButton: some View {
        Button {
            echoHaptic()
            Task { await model.toggle() }
        } label: {
            Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                .font(.title2)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(model.isPlaying ? "暂停" : "播放")
    }

    /// 整条横滑切歌：跟手、过阈值飞出飞入 + 触感。
    private var swipeGesture: some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { value in
                guard !flying,
                      abs(value.translation.width) > abs(value.translation.height)
                else { return }
                drag = value.translation.width
            }
            .onEnded { value in
                let x = value.translation.width
                let velocity = value.predictedEndTranslation.width - x
                let goNext = (x < -70 || velocity < -220) && model.hasNext
                let goPrevious = (x > 70 || velocity > 220) && model.hasPrevious
                guard goNext || goPrevious else {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                        drag = 0
                    }
                    return
                }
                flying = true
                echoHaptic()
                let exit: CGFloat = goNext ? -420 : 420
                withAnimation(.easeIn(duration: 0.18)) { drag = exit }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                    Task {
                        if goNext { await model.next() } else { await model.previous() }
                        drag = -exit
                        withAnimation(.spring(response: 0.38, dampingFraction: 0.85)) {
                            drag = 0
                        }
                        flying = false
                    }
                }
            }
    }
}

/// iOS 26.1 accessory 两形态：inline 只播放键，expanded 播放+下一首。
@available(iOS 26.1, *)
struct MiniAccessoryContent: View {
    @ObservedObject var model: AppModel
    let track: Track
    var namespace: Namespace.ID?
    let open: () -> Void
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    var body: some View {
        MiniPlayerBar(model: model, track: track, embedded: true,
                      inline: placement == .inline,
                      namespace: namespace, open: open)
    }
}

// MARK: - 自绘滑杆（命中32 / 轨道5→12，进度与音量共用）

struct EchoSlider: View {
    var fraction: Double
    var onScrub: (Double) -> Void
    var onCommit: (Double) -> Void
    @State private var dragging = false

    var body: some View {
        GeometryReader { geo in
            let clamped = min(max(fraction, 0), 1)
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.28))
                Capsule().fill(.white)
                    .frame(width: max(geo.size.width * CGFloat(clamped), dragging ? 12 : 0))
            }
            .frame(height: dragging ? 12 : 5)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { gesture in
                    dragging = true
                    let ratio = min(max(gesture.location.x / max(geo.size.width, 1), 0), 1)
                    onScrub(ratio)
                }
                .onEnded { gesture in
                    let ratio = min(max(gesture.location.x / max(geo.size.width, 1), 0), 1)
                    onCommit(ratio)
                    dragging = false
                })
            .animation(.easeOut(duration: 0.15), value: dragging)
        }
        .frame(height: 32)
    }
}

#if os(iOS) && canImport(MediaPlayer)
/// 系统音量滑杆本体（照 Apple Music/Minidisc）：拖动即系统音量，
/// 硬件音量键变化系统自动同步显示，不自绘、不桥接。
private struct SystemVolumeSlider: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: .zero)
        view.showsRouteButton = false
        view.tintColor = .white
        view.setMinimumVolumeSliderImage(
            UIImage(systemName: "speaker.fill")?
                .withTintColor(.white.withAlphaComponent(0.6), renderingMode: .alwaysOriginal),
            for: .normal)
        view.setMaximumVolumeSliderImage(
            UIImage(systemName: "speaker.wave.3.fill")?
                .withTintColor(.white.withAlphaComponent(0.6), renderingMode: .alwaysOriginal),
            for: .normal)
        return view
    }
    func updateUIView(_ view: MPVolumeView, context: Context) {}
}
#endif

// MARK: - 跑马灯（长歌名/歌手滚动，短文本静止）

struct MarqueeText: View {
    let text: String
    var font: Font = .title2.bold()
    var color: Color = .white
    @State private var textWidth: CGFloat = 0
    @State private var containerWidth: CGFloat = 0
    @State private var offset: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            let needsScroll = textWidth > geo.size.width && geo.size.width > 0
            HStack(spacing: 48) {
                label
                if needsScroll { label }
            }
            .offset(x: needsScroll ? offset : 0)
            .frame(width: geo.size.width, alignment: .leading)
            .clipped()
            .onAppear { containerWidth = geo.size.width }
            .onChange(of: geo.size.width) { containerWidth = $0 }
            .task(id: "\(text)|\(Int(textWidth))|\(Int(containerWidth))") {
                offset = 0
                guard needsScroll else { return }
                let distance = textWidth + 48
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    guard !Task.isCancelled else { return }
                    withAnimation(.linear(duration: Double(distance) / 42)) {
                        offset = -distance
                    }
                    try? await Task.sleep(
                        nanoseconds: UInt64(Double(distance) / 42 * 1_000_000_000))
                    offset = 0
                }
            }
        }
        .frame(height: 30)
        .accessibilityLabel(text)
    }

    private var label: some View {
        Text(text)
            .font(font)
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize()
            .background(GeometryReader { geo in
                Color.clear.onAppear { textWidth = geo.size.width }
                    .onChange(of: geo.size.width) { textWidth = $0 }
            })
    }
}

// MARK: - 播放页
// 间距照 Coda portraitLayout：横边距统一24 / 封面按剩余高度占满上方 /
// 歌名歌手行 / 进度·控制·音量 / 底栏左 AirPlay 右组歌词·睡眠·EQ·队列 /
// 歌词页小封面72头、控制浮动3秒自动隐藏点空白显隐 / 暂停封面缩0.74。

public struct PlayerView: View {
    public init(model: AppModel) {
        self.model = model
        self.namespace = nil
        self.onClose = nil
        self.onNavigate = nil
    }
    init(model: AppModel, namespace: Namespace.ID?,
         onClose: @escaping () -> Void,
         onNavigate: @escaping (EchoDestination) -> Void) {
        self.model = model
        self.namespace = namespace
        self.onClose = onClose
        self.onNavigate = onNavigate
    }

    private enum Page { case cover, lyrics, queue }
    private static let sharedCIContext = CIContext()

    @ObservedObject var model: AppModel
    private let namespace: Namespace.ID?
    private let onClose: (() -> Void)?
    private let onNavigate: ((EchoDestination) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var page = Page.cover
    @State private var lyricsFullscreen = false
    @State private var lyricsControlsVisible = true
    @State private var lyricsControlsTask: Task<Void, Never>?
    @State private var dismissDrag: CGFloat = 0
    @State private var backgroundColors: [Color] = Array(
        repeating: Color(white: 0.22), count: 4)
    @State private var scrubbing: Double?
    @State private var seekHold: Double?
    @State private var coverDrag: CGFloat = 0
    @State private var coverFlying = false
    @State private var showAddToPlaylist = false
    @State private var showInfo = false
    @State private var showEdit = false
    @State private var showSleepTimer = false
    @State private var showEQ = false
    @State private var undoToast: (track: Track, index: Int)?
    @State private var toastTask: Task<Void, Never>?

    /// ignoresSafeArea 下 GeometryReader 可能报 0，兜底读窗口真实安全区
    /// （状态栏/灵动岛高度），顶部内容不与时间重叠。
    private static var windowInsets: UIEdgeInsets {
        #if canImport(UIKit)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first { $0.isKeyWindow }
            ?? scenes.flatMap(\.windows).first
        return window?.safeAreaInsets ?? .zero
        #else
        return .zero
        #endif
    }

    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }

    /// 点封面进歌词（双栏时歌词常驻右栏，点封面直接全屏歌词）。
    private func openLyrics(fullscreen: Bool = false) {
        echoHaptic()
        withAnimation(.easeInOut(duration: 0.28)) {
            page = .lyrics
            lyricsFullscreen = fullscreen
        }
        showLyricsControls()
    }

    /// 关闭歌词回封面（同时退出全屏歌词）。
    private func closeLyrics() {
        echoHaptic()
        lyricsControlsTask?.cancel()
        lyricsControlsVisible = true
        withAnimation(.easeInOut(duration: 0.28)) {
            page = .cover
            lyricsFullscreen = false
        }
    }

    private func toggleLyricsFullscreen() {
        echoHaptic()
        withAnimation(.easeInOut(duration: 0.28)) {
            lyricsFullscreen.toggle()
            if lyricsFullscreen { page = .lyrics }
        }
        showLyricsControls()
    }

    // MARK: 歌词页控制浮动显隐（照 Coda：3秒自动隐藏，点空白显隐；
    // 关闭/全屏键常显不藏，免得藏起来回不去）

    private func showLyricsControls() {
        withAnimation(.easeInOut(duration: 0.25)) {
            lyricsControlsVisible = true
        }
        scheduleLyricsControlsHide()
    }

    private func scheduleLyricsControlsHide() {
        lyricsControlsTask?.cancel()
        lyricsControlsTask = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, page == .lyrics else { return }
            // 正在拖进度就不藏，松手后再计3秒。
            if scrubbing != nil {
                scheduleLyricsControlsHide()
                return
            }
            withAnimation(.easeInOut(duration: 0.25)) {
                lyricsControlsVisible = false
            }
        }
    }

    private func toggleLyricsControls() {
        if lyricsControlsVisible {
            lyricsControlsTask?.cancel()
            withAnimation(.easeInOut(duration: 0.25)) {
                lyricsControlsVisible = false
            }
        } else {
            showLyricsControls()
        }
    }

    /// 双栏右栏歌词常驻不藏控制（closable=false）；紧凑/全屏才浮动显隐。
    private func lyricsView(fullscreen: Bool, closable: Bool = true) -> some View {
        LyricsPage(model: model,
                   onClose: closable ? closeLyrics : nil,
                   isFullscreen: fullscreen,
                   onToggleFullscreen: toggleLyricsFullscreen,
                   controlsVisible: closable ? lyricsControlsVisible : true,
                   onTapBlank: closable ? toggleLyricsControls : nil,
                   onControlsInteract: closable
                       ? scheduleLyricsControlsHide : nil)
    }

    public var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                background
                content(size: geo.size,
                        topInset: max(geo.safeAreaInsets.top, Self.windowInsets.top),
                        bottomInset: max(geo.safeAreaInsets.bottom, Self.windowInsets.bottom),
                        leadingInset: max(geo.safeAreaInsets.leading, Self.windowInsets.left),
                        trailingInset: max(geo.safeAreaInsets.trailing, Self.windowInsets.right))
                    .offset(y: dismissDrag)
                    .scaleEffect(1 - min(dismissDrag / 2400, 0.06), anchor: .top)
                grabber.padding(.top, max(geo.safeAreaInsets.top, Self.windowInsets.top))
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .shadow(color: .black.opacity(dismissDrag > 0 ? 0.35 : 0),
                    radius: 24, y: 8)
            .simultaneousGesture(dismissGesture(screenHeight: geo.size.height))
        }
        .ignoresSafeArea()
        .foregroundStyle(.white)
        .tint(.white)
        .environment(\.colorScheme, .dark)
        .task(id: colorKey) { await updateBackground() }
        .onChange(of: model.currentTrack?.id) { _ in
            scrubbing = nil
            seekHold = nil
        }
        .overlay(alignment: .bottom) {
            if let undoToast {
                HStack(spacing: EchoSpace.m) {
                    Text("已从队列移除《\(undoToast.track.title)》")
                        .font(.subheadline).lineLimit(1)
                    Button("撤销") {
                        model.insertInQueue(undoToast.track, at: undoToast.index)
                        self.undoToast = nil
                        toastTask?.cancel()
                    }
                    .font(.subheadline.weight(.bold))
                }
                .padding(.horizontal, EchoSpace.l)
                .padding(.vertical, EchoSpace.m)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(.bottom, 96)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: undoToast?.track.id)
        .sheet(isPresented: $showSleepTimer) {
            NavigationStack {
                SleepTimerView(model: model)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { showSleepTimer = false }
                        }
                    }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .tint(.accentColor)
        }
        .sheet(isPresented: $showEQ) {
            NavigationStack {
                EQSettingsView(model: model)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { showEQ = false }
                        }
                    }
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
            .tint(.accentColor)
        }
    }

    private var background: some View {
        LinearGradient(
            stops: [
                .init(color: backgroundColors[0], location: 0),
                .init(color: backgroundColors[1], location: 0.38),
                .init(color: backgroundColors[2], location: 0.72),
                .init(color: backgroundColors[3], location: 1)
            ],
            startPoint: .topLeading, endPoint: .bottomTrailing)
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.45), value: backgroundColors)
    }

    private var grabber: some View {
        Capsule().fill(.white.opacity(0.4))
            .frame(width: 60, height: 5)
            .frame(maxWidth: .infinity, minHeight: 36)
            .contentShape(Rectangle())
            .onTapGesture { close() }
            .accessibilityLabel("关闭播放页")
            .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder
    private func content(size: CGSize, topInset: CGFloat, bottomInset: CGFloat,
                         leadingInset: CGFloat, trailingInset: CGFloat) -> some View {
        if let track = model.currentTrack {
            let layout = EchoAdaptiveLayout(size: size)
            if page == .lyrics && lyricsFullscreen {
                // 全屏歌词：隐藏封面/进度/播放控制/音量/底栏，
                // 只留歌词与右上角关闭/退出全屏键。
                VStack(spacing: 0) {
                    Color.clear.frame(height: max(topInset, 20) + 28)
                    lyricsView(fullscreen: true)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    Color.clear.frame(height: max(bottomInset, EchoSpace.l))
                }
            } else if layout.playerTwoColumn {
                wideContent(track, layout: layout, topInset: topInset,
                            bottomInset: bottomInset,
                            leadingInset: leadingInset, trailingInset: trailingInset)
            } else {
                compactContent(track, topInset: topInset, bottomInset: bottomInset)
            }
        } else {
            VStack {
                Spacer()
                Text("没有正在播放的歌曲")
                Spacer()
            }
        }
    }

    /// 大屏/折叠展开/横屏双栏：左封面+控制，右歌词/队列常驻，
    /// 中间 gutter 避开折叠中缝，左右吃真实安全区。
    private func wideContent(_ track: Track, layout: EchoAdaptiveLayout,
                             topInset: CGFloat, bottomInset: CGFloat,
                             leadingInset: CGFloat, trailingInset: CGFloat) -> some View {
        HStack(alignment: .top, spacing: layout.playerColumnGutter) {
            VStack(spacing: 0) {
                coverPager(track)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                header(track)
                    .padding(.top, EchoSpace.l)
                if let message = model.errorMessage {
                    Text(message).font(.footnote).foregroundStyle(.orange)
                        .padding(.top, EchoSpace.s)
                        .multilineTextAlignment(.center)
                }
                progress.padding(.top, EchoSpace.m)
                controls.padding(.top, EchoSpace.l)
                volumeRow.padding(.top, EchoSpace.l)
                bottomBar.padding(.top, EchoSpace.s)
            }
            .frame(maxWidth: layout.playerLeftColumnMaxWidth)
            VStack(spacing: EchoSpace.m) {
                Picker("歌词或队列", selection: Binding(
                    get: { page == .queue ? Page.queue : Page.lyrics },
                    set: { page = $0 })) {
                    Text("歌词").tag(Page.lyrics)
                    Text("队列").tag(Page.queue)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 320)
                if page == .queue {
                    queuePage
                } else {
                    lyricsView(fullscreen: false, closable: false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(EchoSpace.l)
            .background(.white.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .padding(.top, max(topInset, 20) + 28)
        .padding(.bottom, max(bottomInset, EchoSpace.l))
        .padding(.leading, max(leadingInset, layout.pagePadding))
        .padding(.trailing, max(trailingInset, layout.pagePadding))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $showAddToPlaylist) {
            AddToPlaylistSheet(model: model, tracks: [track])
        }
        .sheet(isPresented: $showInfo) {
            TrackInfoSheet(model: model, track: track)
        }
        .sheet(isPresented: $showEdit) {
            LocalTrackEditView(model: model, track: track)
        }
    }

    private func compactContent(_ track: Track, topInset: CGFloat,
                                bottomInset: CGFloat) -> some View {
            VStack(spacing: 0) {
                Color.clear.frame(height: max(topInset, 20) + 28)
                if page != .cover {
                    compactHeader(track,
                                  coverSide: page == .lyrics ? 72 : 56)
                        .padding(.horizontal, 24)
                        .padding(.bottom, EchoSpace.s)
                }
                Group {
                    switch page {
                    case .cover: coverPager(track)
                    case .lyrics: lyricsView(fullscreen: false)
                    case .queue: queuePage
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if page == .cover {
                    header(track)
                        .padding(.horizontal, 24)
                        .padding(.top, EchoSpace.l)
                }
                if let message = model.errorMessage, page == .cover {
                    Text(message).font(.footnote).foregroundStyle(.orange)
                        .padding(.horizontal, 24)
                        .padding(.top, EchoSpace.s)
                        .multilineTextAlignment(.center)
                }
                if page != .lyrics {
                    // 封面/队列页控制常显排版；歌词页控制浮动覆盖（见下）。
                    bottomControls(bottomInset: bottomInset, floating: false)
                }
            }
            .overlay(alignment: .bottom) {
                if page == .lyrics {
                    bottomControls(bottomInset: bottomInset, floating: true)
                        .opacity(lyricsControlsVisible ? 1 : 0)
                        .offset(y: lyricsControlsVisible ? 0 : 24)
                        .allowsHitTesting(lyricsControlsVisible)
                        .animation(.easeInOut(duration: 0.25),
                                   value: lyricsControlsVisible)
                }
            }
            .sheet(isPresented: $showAddToPlaylist) {
                AddToPlaylistSheet(model: model, tracks: [track])
            }
            .sheet(isPresented: $showInfo) {
                TrackInfoSheet(model: model, track: track)
            }
            .sheet(isPresented: $showEdit) {
                LocalTrackEditView(model: model, track: track)
            }
    }

    /// 全页下滑关闭：纵向占优才跟手，歌词/队列滚动页不抢，投影过半屏关闭。
    private func dismissGesture(screenHeight: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 24)
            .onChanged { value in
                guard page == .cover else { return }
                let dy = value.translation.height
                guard dy > 0, dy > abs(value.translation.width) * 1.4 else { return }
                dismissDrag = dy
            }
            .onEnded { value in
                guard page == .cover, dismissDrag > 0 else { return }
                let projected = value.translation.height
                    + max(value.predictedEndTranslation.height
                          - value.translation.height, 0) / 3
                if projected > screenHeight / 2 {
                    close()
                }
                withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                    dismissDrag = 0
                }
            }
    }

    // MARK: 封面三页预览横滑

    private var previousTrack: Track? {
        model.queue.indices.contains(model.queueIndex - 1)
            ? model.queue[model.queueIndex - 1] : nil
    }
    private var nextTrack: Track? {
        model.queue.indices.contains(model.queueIndex + 1)
            ? model.queue[model.queueIndex + 1] : nil
    }

    private func coverPager(_ track: Track) -> some View {
        GeometryReader { geo in
            // 封面按剩余高度定边长：宽留左右各24，高吃满上方剩余空间。
            let side = max(min(geo.size.width - 48, geo.size.height), 0)
            let spacing: CGFloat = 24
            HStack(spacing: spacing) {
                coverPage(previousTrack, side: side, isCurrent: false)
                coverPage(track, side: side, isCurrent: true,
                          tapOpensFullscreen: geo.size.width >= 760)
                coverPage(nextTrack, side: side, isCurrent: false)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .offset(x: coverDrag)
            .contentShape(Rectangle())
            .gesture(coverSwipeGesture(side: side, spacing: spacing))
        }
        .clipped()
    }

    @ViewBuilder
    private func coverPage(_ track: Track?, side: CGFloat,
                           isCurrent: Bool,
                           tapOpensFullscreen: Bool = false) -> some View {
        Group {
            if let track {
                let base = CoverView(model: model, track: track,
                                     cornerRadius: EchoRadius.hero)
                    .frame(width: side, height: side)
                    .shadow(color: .black.opacity(isCurrent ? 0.32 : 0.18),
                            radius: 18, y: 10)
                    .scaleEffect(isCurrent && !model.isPlaying ? 0.74 : 1)
                    .animation(.spring(response: 0.42, dampingFraction: 0.78),
                               value: model.isPlaying)
                if isCurrent, let namespace {
                    base.matchedGeometryEffect(id: "playerCover", in: namespace)
                } else {
                    base
                }
            } else {
                Color.clear.frame(width: side, height: side)
            }
        }
        .frame(width: side, height: side)
        .contentShape(Rectangle())
        .onTapGesture {
            // 点当前封面进歌词；横滑切歌走 coverSwipeGesture（最小距离18），不冲突。
            if isCurrent { openLyrics(fullscreen: tapOpensFullscreen) }
        }
        .accessibilityAddTraits(isCurrent ? .isButton : [])
        .accessibilityLabel(isCurrent ? "封面，点按打开歌词" : "")
    }

    private func coverSwipeGesture(side: CGFloat, spacing: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 18)
            .onChanged { value in
                guard !coverFlying,
                      abs(value.translation.width) > abs(value.translation.height)
                else { return }
                var x = value.translation.width
                if (x < 0 && nextTrack == nil) || (x > 0 && previousTrack == nil) {
                    x *= 0.3
                }
                coverDrag = x
            }
            .onEnded { value in
                let x = value.translation.width
                let velocity = value.predictedEndTranslation.width - x
                let goNext = (x < -60 || velocity < -260) && nextTrack != nil
                let goPrevious = (x > 60 || velocity > 260) && previousTrack != nil
                guard goNext || goPrevious else {
                    withAnimation(.spring(response: 0.36, dampingFraction: 0.82)) {
                        coverDrag = 0
                    }
                    return
                }
                coverFlying = true
                echoHaptic()
                withAnimation(.easeInOut(duration: 0.24)) {
                    coverDrag = goNext ? -(side + spacing) : (side + spacing)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) {
                    Task {
                        if goNext { await model.next() } else { await model.previous() }
                        coverDrag = 0
                        coverFlying = false
                    }
                }
            }
    }

    // MARK: 歌名 / 歌手（点歌手跳歌手页，点专辑跳专辑页）

    private func header(_ track: Track) -> some View {
        HStack(alignment: .center, spacing: EchoSpace.m) {
            VStack(alignment: .leading, spacing: EchoSpace.xs) {
                MarqueeText(text: track.title, font: .title2.bold())
                Button {
                    Task {
                        let artist = await model.resolveArtist(for: track)
                        onNavigate?(.artist(artist))
                    }
                } label: {
                    Text(track.artist)
                        .font(.title3)
                        .foregroundStyle(.white.opacity(0.65))
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("打开歌手页：\(track.artist)")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .offset(x: coverDrag * 0.35)
            Button {
                echoHaptic()
                model.toggleFavorite(track)
            } label: {
                Image(systemName: model.isFavorite(track) ? "star.fill" : "star")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(model.isFavorite(track) ? .yellow : .white)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(model.isFavorite(track) ? "取消收藏" : "收藏")
            moreMenu(track)
        }
    }

    private func compactHeader(_ track: Track,
                               coverSide: CGFloat = 56) -> some View {
        HStack(spacing: EchoSpace.m) {
            CoverView(model: model, track: track, cornerRadius: EchoRadius.row)
                .frame(width: coverSide, height: coverSide)
                .contentShape(Rectangle())
                .onTapGesture { closeLyrics() }
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel("回到封面")
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.system(.headline, design: .rounded, weight: .semibold))
                    .lineLimit(1)
                Button {
                    Task {
                        let artist = await model.resolveArtist(for: track)
                        onNavigate?(.artist(artist))
                    }
                } label: {
                    Text(track.artist).font(.subheadline)
                        .foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
            Button { model.toggleFavorite(track) } label: {
                Image(systemName: model.isFavorite(track) ? "star.fill" : "star")
                    .foregroundStyle(model.isFavorite(track) ? .yellow : .white)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel(model.isFavorite(track) ? "取消收藏" : "收藏")
            moreMenu(track)
        }
    }

    /// 裸 ellipsis 菜单（无圆底）：去歌手/去专辑/加入歌单/分享/信息/倍速。
    private func moreMenu(_ track: Track) -> some View {
        Menu {
            Button {
                Task {
                    let artist = await model.resolveArtist(for: track)
                    onNavigate?(.artist(artist))
                }
            } label: { Label("去歌手", systemImage: "music.mic") }
            if track.album != nil {
                Button {
                    Task {
                        if let album = await model.resolveAlbum(for: track) {
                            onNavigate?(.album(album))
                        }
                    }
                } label: { Label("去专辑", systemImage: "opticaldisc") }
            }
            Divider()
            Button { showAddToPlaylist = true } label: {
                Label("加入歌单", systemImage: "music.note.list")
            }
            Button { model.playNext(track) } label: {
                Label("下一首播放", systemImage: "text.insert")
            }
            if track.sourceID != model.localSource.id && !model.isDownloaded(track) {
                Button { Task { await model.download(track) } } label: {
                    Label("下载到本地", systemImage: "arrow.down.circle")
                }
            }
            Menu("播放速度") {
                ForEach([0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { rate in
                    Button {
                        model.setRate(rate)
                    } label: {
                        if model.playbackRate == rate {
                            Label("\(rate.formatted())×", systemImage: "checkmark")
                        } else {
                            Text("\(rate.formatted())×")
                        }
                    }
                }
            }
            ShareLink(item: "\(track.title) - \(track.artist)\n来自 EchoNest") {
                Label("分享", systemImage: "square.and.arrow.up")
            }
            Button { showInfo = true } label: {
                Label("歌曲信息", systemImage: "info.circle")
            }
            if track.sourceID == model.localSource.id {
                Button { showEdit = true } label: {
                    Label("编辑歌曲（歌手/封面/歌词）", systemImage: "pencil")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.title2.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("更多选项")
    }

    // MARK: 进度 / 控制 / 音量 / 底栏

    /// 底部控制块（进度/播放控制/音量/底栏），横边距统一24。
    /// floating=true 为歌词页浮动版：渐变垫底保歌词上可读，
    /// 操作任意控件重置3秒自动隐藏计时。
    private func bottomControls(bottomInset: CGFloat,
                                floating: Bool) -> some View {
        VStack(spacing: 0) {
            progress
                .padding(.horizontal, 24)
                .padding(.top, floating ? EchoSpace.xxl : EchoSpace.m)
            controls
                .padding(.top, EchoSpace.xl)
            volumeRow
                .padding(.horizontal, 24)
                .padding(.top, EchoSpace.xl)
            Color.clear.frame(height: page == .cover ? EchoSpace.l
                               : EchoSpace.xs)
            bottomBar
                .padding(.horizontal, 24)
                .padding(.top, EchoSpace.s)
                .padding(.bottom, max(bottomInset, EchoSpace.l))
        }
        .background {
            if floating {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black.opacity(0.38), location: 0.35),
                        .init(color: .black.opacity(0.55), location: 1)
                    ],
                    startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(edges: .bottom)
            }
        }
        .simultaneousGesture(
            TapGesture().onEnded {
                if floating { scheduleLyricsControlsHide() }
            })
    }

    private var progress: some View {
        let total = max(model.duration, 1)
        let value = scrubbing ?? seekHold ?? model.position
        return VStack(spacing: EchoSpace.xs) {
            EchoSlider(
                fraction: value / total,
                onScrub: { scrubbing = $0 * total },
                onCommit: { ratio in
                    let target = ratio * total
                    scrubbing = nil
                    // seek 确认不回跳：先钉住目标值，等播放器位置追上再放。
                    seekHold = target
                    Task {
                        await model.seek(to: target)
                        try? await Task.sleep(nanoseconds: 900_000_000)
                        if seekHold == target { seekHold = nil }
                    }
                })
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
        HStack(spacing: 48) {
            Button {
                echoHaptic()
                Task { await model.previous() }
            } label: {
                Image(systemName: "backward.fill")
                    .font(.title)
                    .frame(width: 56, height: 56)
                    .contentShape(Rectangle())
            }
            .disabled(!model.hasPrevious)
            .opacity(model.hasPrevious ? 1 : 0.35)
            .accessibilityLabel("上一首")
            Button {
                echoHaptic()
                Task { await model.toggle() }
            } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 44))
                    .frame(width: 80, height: 80)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(model.isPlaying ? "暂停" : "播放")
            Button {
                echoHaptic()
                Task { await model.next() }
            } label: {
                Image(systemName: "forward.fill")
                    .font(.title)
                    .frame(width: 56, height: 56)
                    .contentShape(Rectangle())
            }
            .disabled(!model.hasNext)
            .opacity(model.hasNext ? 1 : 0.35)
            .accessibilityLabel("下一首")
        }
        .buttonStyle(.plain)
    }

    private var volumeRow: some View {
        #if os(iOS) && canImport(MediaPlayer)
        SystemVolumeSlider()
            .frame(height: 32)
            .accessibilityLabel("音量")
        #else
        EmptyView()
        #endif
    }

    /// 底栏照 Coda：左 AirPlay，右组 歌词 / 睡眠定时 / 均衡器 / 队列
    /// （五键保留），激活 accent，队列键带随机/循环模式角标。
    private var bottomBar: some View {
        HStack(spacing: 0) {
            #if canImport(AVKit) && os(iOS)
            AirPlayButton().frame(width: 44, height: 44)
            #else
            bottomButton("airplayaudio", "隔空播放", active: false) {}
            #endif
            Spacer(minLength: EchoSpace.m)
            HStack(spacing: EchoSpace.s) {
                bottomButton("quote.bubble", "歌词", active: page == .lyrics) {
                    if page == .lyrics {
                        closeLyrics()
                    } else {
                        openLyrics()
                    }
                }
                bottomButton("moon.zzz", "睡眠定时",
                             active: model.sleepEndDate != nil
                                 || model.sleepAfterTrack) {
                    echoHaptic()
                    showSleepTimer = true
                }
                bottomButton("slider.vertical.3", "均衡器",
                             active: model.eqSettings.enabled) {
                    echoHaptic()
                    showEQ = true
                }
                bottomButton("list.bullet", "队列", active: page == .queue,
                             badge: queueBadge) {
                    lyricsControlsTask?.cancel()
                    lyricsControlsVisible = true
                    withAnimation(.easeInOut(duration: 0.25)) {
                        page = page == .queue ? .cover : .queue
                        lyricsFullscreen = false
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var queueBadge: String? {
        if model.shuffle { return "shuffle" }
        switch model.repeatMode {
        case .off: return nil
        case .all: return "repeat"
        case .one: return "repeat.1"
        }
    }

    private func bottomButton(_ icon: String, _ label: String, active: Bool,
                              badge: String? = nil,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(active ? Color.accentColor : .white.opacity(0.85))
                .frame(width: 44, height: 44)
                .background(.white.opacity(active ? 0.16 : 0), in: Circle())
                .overlay(alignment: .topTrailing) {
                    if let badge {
                        Image(systemName: badge)
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Color.accentColor)
                            .padding(3)
                            .background(.white.opacity(0.9), in: Circle())
                            .offset(x: 4, y: -2)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? [.isSelected] : [])
    }

    // MARK: 队列（只列接下来 / 当前 compact 头 / pills 等宽纯图标）

    private var queuePage: some View {
        VStack(spacing: EchoSpace.m) {
            HStack(spacing: EchoSpace.m) {
                queuePill("shuffle", "随机播放", on: model.shuffle) {
                    model.shuffle.toggle()
                    echoHaptic()
                }
                queuePill(model.repeatMode == .one ? "repeat.1" : "repeat",
                          model.repeatMode == .off ? "循环关"
                              : model.repeatMode == .all ? "列表循环" : "单曲循环",
                          on: model.repeatMode != .off) {
                    model.cycleRepeatMode()
                    echoHaptic()
                }
            }
            .padding(.horizontal, 24)
            if upNext.isEmpty {
                VStack(spacing: EchoSpace.m) {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 40)).foregroundStyle(.white.opacity(0.5))
                    Text("接下来没有歌曲").font(.echoDetailTitle)
                    Text(model.repeatMode == .all
                         ? "列表循环开着，会从头继续播"
                         : "这是队列的最后一首")
                        .font(.caption).foregroundStyle(.white.opacity(0.6))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(Array(upNext.enumerated()), id: \.element.id) { offset, track in
                        let index = model.queueIndex + 1 + offset
                        QueueRow(model: model, track: track, onNavigate: onNavigate) {
                            Task { await model.playQueueIndex(index) }
                        }
                        .listRowBackground(Color.clear)
                        .listRowSeparatorTint(.white.opacity(0.14))
                        .swipeActions(edge: .leading, allowsFullSwipe: true) {
                            Button { model.playNext(track); echoHaptic() } label: {
                                Label("下一首", systemImage: "text.insert")
                            }
                            .tint(.indigo)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                removeQueue(track: track, index: index)
                            } label: { Label("移除", systemImage: "trash") }
                        }
                    }
                    .onMove { source, destination in
                        let base = model.queueIndex + 1
                        model.moveQueue(
                            from: IndexSet(source.map { $0 + base }),
                            to: destination + base)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .environment(\.editMode, .constant(.active))
            }
        }
    }

    private var upNext: [Track] {
        guard model.queueIndex >= 0,
              model.queueIndex + 1 < model.queue.count else { return [] }
        return Array(model.queue[(model.queueIndex + 1)...])
    }

    private func removeQueue(track: Track, index: Int) {
        guard let removed = model.removeQueueItem(at: index) else { return }
        echoHaptic()
        undoToast = (removed, index)
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            undoToast = nil
        }
    }

    private func queuePill(_ icon: String, _ label: String, on: Bool,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(on ? Color.accentColor : .white.opacity(0.85))
                .frame(maxWidth: .infinity)
                .frame(height: 40)
                .background(.white.opacity(on ? 0.24 : 0.12), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }

    private func clock(_ seconds: Double) -> String {
        let n = seconds.isFinite ? Int(max(seconds, 0)) : 0
        return String(format: "%d:%02d", n / 60, n % 60)
    }

    // MARK: 背景四段取色（封面四象限平均，亮度封顶保白字可读）

    private var colorKey: String {
        "\(model.currentTrack?.id ?? "")|\(model.coverData?.count ?? 0)"
    }

    private func updateBackground() async {
        var data = model.coverData
        if data == nil, let track = model.currentTrack {
            data = await model.coverData(for: track, size: 300)
        }
        guard !Task.isCancelled else { return }
        guard let data, let input = CIImage(data: data) else {
            backgroundColors = Array(repeating: Color(white: 0.22), count: 4)
            return
        }
        let extent = input.extent
        let halfW = extent.width / 2
        let halfH = extent.height / 2
        // CIImage 坐标原点左下：上半 y 大。
        let quadrants = [
            CGRect(x: extent.minX, y: extent.minY + halfH, width: halfW, height: halfH),
            CGRect(x: extent.minX + halfW, y: extent.minY + halfH, width: halfW, height: halfH),
            CGRect(x: extent.minX, y: extent.minY, width: halfW, height: halfH),
            CGRect(x: extent.minX + halfW, y: extent.minY, width: halfW, height: halfH)
        ]
        let context = Self.sharedCIContext
        var colors: [Color] = []
        for rect in quadrants {
            guard let output = CIFilter(name: "CIAreaAverage", parameters: [
                kCIInputImageKey: input,
                kCIInputExtentKey: CIVector(cgRect: rect)])?.outputImage
            else {
                colors.append(Color(white: 0.22))
                continue
            }
            var pixel = [UInt8](repeating: 0, count: 4)
            context.render(output, toBitmap: &pixel, rowBytes: 4,
                           bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                           format: .RGBA8,
                           colorSpace: CGColorSpaceCreateDeviceRGB())
            var r = Double(pixel[0]) / 255
            var g = Double(pixel[1]) / 255
            var b = Double(pixel[2]) / 255
            // 亮度封顶 0.42，整体压暗到白字可读。
            let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
            let scale = luminance > 0.42 ? 0.42 / luminance : 0.82
            r *= scale; g *= scale; b *= scale
            colors.append(Color(red: r, green: g, blue: b))
        }
        // 末段再压向黑，底部控制区更稳。
        if colors.count == 4 {
            backgroundColors = colors
        }
    }
}

/// 队列行：封面44、拖拽手柄常显（editMode active）、长按菜单。
struct QueueRow: View {
    @ObservedObject var model: AppModel
    let track: Track
    var onNavigate: ((EchoDestination) -> Void)?
    let onTap: () -> Void
    @State private var showAdd = false
    @State private var showInfo = false
    var body: some View {
        Button(action: onTap) {
            HStack(spacing: EchoSpace.m) {
                CoverView(model: model, track: track, cornerRadius: EchoRadius.row)
                    .frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title).font(.echoCardTitle).lineLimit(1)
                        .foregroundStyle(.white)
                    Text(track.artist).font(.caption)
                        .foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                }
                Spacer(minLength: 0)
                if let duration = echoClock(track.durationSeconds) {
                    Text(duration).font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            TrackMenuItems(model: model, track: track,
                           onAddToPlaylist: { showAdd = true },
                           onInfo: { showInfo = true },
                           navigateOverride: onNavigate)
        }
        .sheet(isPresented: $showAdd) {
            AddToPlaylistSheet(model: model, tracks: [track])
        }
        .sheet(isPresented: $showInfo) {
            TrackInfoSheet(model: model, track: track)
        }
    }
}

// MARK: - 歌词页
// 行距32 / title rounded bold / 距离分级模糊透明缩放 / 上下 padding200 /
// 手动滚动暂停跟随3秒恢复 / 自动滚动开关 / 四态 / 隐藏滚动条。

struct LyricsPage: View {
    @ObservedObject var model: AppModel
    /// 关闭歌词回封面（nil 时不显示关闭键，如独立预览）。
    var onClose: (() -> Void)? = nil
    var isFullscreen = false
    var onToggleFullscreen: (() -> Void)? = nil
    /// 控制显隐（自动滚动键随之藏；关闭/全屏常显保留）。
    var controlsVisible = true
    /// 点空白显隐控制（歌词行点按跳转优先，不触发此回调）。
    var onTapBlank: (() -> Void)? = nil
    /// 操作控制后重置自动隐藏计时。
    var onControlsInteract: (() -> Void)? = nil
    @State private var autoScroll = true
    @State private var userScrollingUntil: Date?
    @State private var resumeTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            content
        }
    }

    /// 歌词工具栏：静态标记 / 自动滚动随控制3秒自动隐藏，
    /// 全屏切换 / 关闭回封面常显保留（加载中/无歌词也能关）。
    /// 整条可下拉关闭，不与歌词滚动抢手势。
    private var toolbar: some View {
        HStack(spacing: EchoSpace.s) {
            if let lyrics = model.lyrics, !lyrics.lines.isEmpty, !lyrics.isSynced {
                Label("静态歌词", systemImage: "doc.text")
                    .font(.caption).foregroundStyle(.white.opacity(0.65))
                    .opacity(controlsVisible ? 1 : 0)
            }
            Spacer()
            if model.lyrics?.isSynced == true {
                toolbarButton(autoScroll
                              ? "arrow.up.arrow.down.circle.fill"
                              : "arrow.up.arrow.down.circle",
                              autoScroll ? "关闭自动滚动" : "开启自动滚动",
                              active: autoScroll) {
                    autoScroll.toggle()
                    echoHaptic()
                    onControlsInteract?()
                }
                .opacity(controlsVisible ? 1 : 0)
                .allowsHitTesting(controlsVisible)
            }
            if let onToggleFullscreen {
                toolbarButton(isFullscreen
                              ? "arrow.down.right.and.arrow.up.left"
                              : "arrow.up.left.and.arrow.down.right",
                              isFullscreen ? "退出全屏歌词" : "全屏歌词",
                              active: isFullscreen,
                              action: onToggleFullscreen)
            }
            if let onClose {
                toolbarButton("chevron.down.circle.fill", "关闭歌词，回到封面",
                              active: false, action: onClose)
            }
        }
        .padding(.horizontal, 24)
        .frame(minHeight: 44)
        .animation(.easeInOut(duration: 0.25), value: controlsVisible)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 24)
                .onEnded { value in
                    // 工具栏下拉回封面（全屏时同样直接回封面）。
                    if value.translation.height > 56,
                       value.translation.height > abs(value.translation.width) {
                        onClose?()
                    }
                })
    }

    private func toolbarButton(_ icon: String, _ label: String, active: Bool,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(active ? Color.accentColor : .white.opacity(0.85))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? [.isSelected] : [])
    }

    @ViewBuilder
    private var content: some View {
        Group {
            if model.isLoadingLyrics && model.lyrics == nil {
                VStack(spacing: EchoSpace.l) {
                    ProgressView().tint(.white)
                    Text("歌词加载中…").foregroundStyle(.white.opacity(0.7))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let lyrics = model.lyrics, !lyrics.lines.isEmpty {
                loaded(lyrics)
            } else if model.currentTrack?.sourceID == model.localSource.id {
                stateView(icon: "doc.text", title: "本地歌曲没有歌词",
                          message: "把同名 .lrc 文件和歌曲一起导入就能显示")
            } else if model.errorMessage != nil {
                stateView(icon: "exclamationmark.octagon", title: "歌词加载失败",
                          message: model.errorMessage ?? "")
            } else {
                stateView(icon: "music.note.list", title: "暂无歌词",
                          message: "服务器没有提供这首歌的歌词")
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { onTapBlank?() }
    }

    private func stateView(icon: String, title: String, message: String) -> some View {
        VStack(spacing: EchoSpace.l) {
            Image(systemName: icon).font(.system(size: 40))
                .foregroundStyle(.white.opacity(0.5))
            Text(title)
                .font(.system(.title2, design: .rounded, weight: .semibold))
            Text(message).font(.callout)
                .foregroundStyle(.white.opacity(0.65))
                .multilineTextAlignment(.center)
        }
        .padding(EchoSpace.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func loaded(_ lyrics: Lyrics) -> some View {
        let lines = Array(lyrics.lines.enumerated())
        let synced = lyrics.isSynced
        let active = synced
            ? lines.last { $0.element.time <= model.position }?.offset : nil
        return ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 32) {
                        ForEach(lines, id: \.offset) { item in
                            lyricLine(item.element.text, index: item.offset,
                                      active: active, synced: synced) {
                                if synced {
                                    Task { await model.seek(to: item.element.time) }
                                }
                            }
                            .id(item.offset)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 200)
                }
                .padding(.horizontal, 16)
                .mask(LinearGradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black, location: 0.1),
                    .init(color: .black, location: 0.8),
                    .init(color: .clear, location: 1)
                ], startPoint: .top, endPoint: .bottom))
                .simultaneousGesture(
                    DragGesture(minimumDistance: 12)
                        .onChanged { _ in pauseFollow() }
                        .onEnded { _ in scheduleResume() })
                .onAppear {
                    if let active { proxy.scrollTo(active, anchor: .center) }
                }
                .onChange(of: active) { index in
                    guard autoScroll, let index else { return }
                    if let until = userScrollingUntil, until > Date() { return }
                    withAnimation(.easeInOut(duration: 0.3)) {
                        proxy.scrollTo(index, anchor: .center)
                    }
                }
                .onChange(of: autoScroll) { enabled in
                    if enabled, let active {
                        userScrollingUntil = nil
                        withAnimation(.easeInOut(duration: 0.3)) {
                            proxy.scrollTo(active, anchor: .center)
                        }
                    }
                }
        }
    }

    private func pauseFollow() {
        userScrollingUntil = Date().addingTimeInterval(3)
        resumeTask?.cancel()
    }

    private func scheduleResume() {
        userScrollingUntil = Date().addingTimeInterval(3)
        resumeTask?.cancel()
        resumeTask = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            userScrollingUntil = nil
        }
    }

    private func lyricLine(_ text: String, index: Int, active: Int?,
                           synced: Bool, onTap: @escaping () -> Void) -> some View {
        let distance = active.map { abs(index - $0) } ?? 0
        let blur: CGFloat = {
            guard synced, active != nil else { return 0 }
            switch distance {
            case 0: return 0
            case 1: return 1.5
            case 2: return 3.5
            default: return 6
            }
        }()
        let opacity: Double = {
            guard synced, active != nil else { return 1 }
            switch distance {
            case 0: return 1
            case 1: return 0.7
            case 2: return 0.4
            default: return 0.25
            }
        }()
        return Text(text.isEmpty ? " " : text)
            .font(.system(isFullscreen ? .largeTitle : .title,
                          design: .rounded, weight: .bold))
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(.white.opacity(opacity))
            .blur(radius: blur)
            .scaleEffect(synced && distance == 0 ? 1.05 : 1, anchor: .leading)
            .animation(.easeInOut(duration: 0.25), value: active)
            .contentShape(Rectangle())
            .onTapGesture(perform: onTap)
    }
}

#endif
