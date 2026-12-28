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
#if os(iOS) && canImport(AVFoundation)
import AVFoundation
#endif
#if os(iOS) && canImport(AVKit)
import AVKit
#endif

// 播放页与迷你条（照 Coda NowPlaying 数值自写，iOS 16）。
// 迷你条无进度条（chen 规则）。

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

// MARK: - 播放页共享小件

/// iOS 17 smooth，iOS 16 用无回弹 spring 近似。
private func echoSmooth(duration: Double) -> Animation {
    if #available(iOS 17, macOS 14, *) { return .smooth(duration: duration) }
    return .spring(response: duration, dampingFraction: 1)
}

/// 图标按压反馈：缩放 0.9 + 变暗 0.7，快速点按也看得见。
private struct EchoPressableStyle: PrimitiveButtonStyle {
    func makeBody(configuration: PrimitiveButtonStyleConfiguration) -> some View {
        EchoPressableBody(configuration: configuration)
    }

    private struct EchoPressableBody: View {
        let configuration: PrimitiveButtonStyleConfiguration
        @State private var pressed = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .scaleEffect(pressed && !reduceMotion ? 0.9 : 1)
                .opacity(pressed ? 0.7 : 1)
                .animation(reduceMotion ? nil
                           : .easeOut(duration: pressed ? 0.1 : 0.24),
                           value: pressed)
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        if !pressed { pressed = true }
                    }
                    .onEnded { value in
                        pressed = false
                        if abs(value.translation.width) < 60,
                           abs(value.translation.height) < 60 {
                            configuration.trigger()
                        }
                    })
        }
    }
}

/// 传输键按压：缩放 0.9 + 白 0.1 圆底。
private struct EchoTransportButtonStyle: ButtonStyle {
    var diameter: CGFloat = 44
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.9 : 1)
            .background {
                Circle()
                    .fill(.white.opacity(configuration.isPressed ? 0.1 : 0))
                    .frame(width: diameter, height: diameter)
                    .scaleEffect(configuration.isPressed && !reduceMotion ? 0.94 : 1)
            }
            .animation(reduceMotion ? nil
                       : .easeOut(duration: configuration.isPressed ? 0.1 : 0.24),
                       value: configuration.isPressed)
    }
}

/// SF Symbol 切换动画（iOS 17+），低版本直接换图。
private struct EchoSymbolTransition: ViewModifier {
    let symbol: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 17, macOS 14, *), !reduceMotion {
            content.contentTransition(.symbolEffect(.replace))
        } else {
            content
        }
    }
}

/// 与迷你条封面的 matchedGeometry 飞行（namespace 为空时不挂）。
private struct EchoMatchedCover: ViewModifier {
    var namespace: Namespace.ID?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let namespace {
            content.matchedGeometryEffect(id: "playerCover", in: namespace)
        } else {
            content
        }
    }
}

/// 控制块尺寸节奏：scale 随控制宽缩放，整块高 280*scale。
private struct ControlMetrics {
    let scale: CGFloat
    init(width: CGFloat) { scale = min(1.15, max(0.95, width / 356)) }
    init(scale: CGFloat) { self.scale = scale }
    var progressHeight: CGFloat { 52 * scale }
    var progressGap: CGFloat { 24 * scale }
    var transportHeight: CGFloat { 82 * scale }
    var transportGap: CGFloat { 36 * scale }
    var volumeHeight: CGFloat { 32 * scale }
    var utilityGap: CGFloat { 4 * scale }
    var utilityHeight: CGFloat { 50 * scale }
    var trackHeight: CGFloat { 7 * scale }
    var totalHeight: CGFloat { 280 * scale }
}

/// 封面飞行占位框测量（大封面 / 歌词头小封面）。
private struct BigCoverFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next.width > 0, next.height > 0 { value = next }
    }
}

private struct HeaderCoverFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next.width > 0, next.height > 0 { value = next }
    }
}

// MARK: - 自绘滑杆（轨道白0.25 / 填充白 / 拖动显 13 白 thumb，轨道不加粗）

struct EchoSlider: View {
    var fraction: Double
    var trackHeight: CGFloat = 7
    var onScrub: (Double) -> Void
    var onCommit: (Double) -> Void
    var onDragChanged: ((Bool) -> Void)? = nil
    @State private var dragging = false
    @State private var accepted = false

    var body: some View {
        GeometryReader { geo in
            let clamped = fraction.isFinite ? min(max(fraction, 0), 1) : 0
            let filled = geo.size.width * CGFloat(clamped)
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.25))
                    .frame(height: trackHeight)
                Capsule().fill(.white)
                    .frame(width: filled, height: trackHeight)
                    .opacity(clamped > 0 ? 1 : 0)
                Circle().fill(.white)
                    .frame(width: 13, height: 13)
                    .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                    .offset(x: filled - 6.5)
                    .opacity(dragging ? 1 : 0)
                    .animation(.spring(response: 0.24, dampingFraction: 0.72),
                               value: dragging)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { gesture in
                    if !accepted {
                        guard CGRect(origin: .zero, size: geo.size)
                            .contains(gesture.startLocation) else { return }
                        accepted = true
                        dragging = true
                        onDragChanged?(true)
                    }
                    let ratio = min(max(gesture.location.x / max(geo.size.width, 1), 0), 1)
                    onScrub(ratio)
                }
                .onEnded { gesture in
                    if accepted {
                        let ratio = min(max(gesture.location.x / max(geo.size.width, 1), 0), 1)
                        onCommit(ratio)
                    }
                    accepted = false
                    dragging = false
                    onDragChanged?(false)
                })
        }
    }
}

// MARK: - 系统音量（自绘轨道 + 透明 MPVolumeView 底层 + 电平图标）

#if os(iOS) && canImport(MediaPlayer) && canImport(AVFoundation)
private final class EchoSystemVolume: ObservableObject {
    @Published var fraction = Double(AVAudioSession.sharedInstance().outputVolume)
    private var observation: NSKeyValueObservation?

    init() {
        observation = AVAudioSession.sharedInstance()
            .observe(\.outputVolume, options: [.initial, .new]) { [weak self] _, _ in
                DispatchQueue.main.async {
                    self?.fraction = Double(AVAudioSession.sharedInstance().outputVolume)
                }
            }
    }
}

/// MPVolumeView 本体全透明，只负责系统音量触摸序列与 VoiceOver 调节；
/// 轨道由 SwiftUI 自绘。滑杆矩形向外扩半个 thumb，使 thumb 中心
/// 正好落在 fraction * 宽处，与自绘轨道对齐。
private final class EchoVolumeView: MPVolumeView {
    var onTrackingChanged: ((Bool) -> Void)?
    var onValueChanged: ((Double) -> Void)?
    private weak var trackedSlider: UISlider?

    init() {
        super.init(frame: .zero)
        showsRouteButton = false
        backgroundColor = .clear
        let clearTrack = UIGraphicsImageRenderer(size: CGSize(width: 3, height: 1))
            .image { _ in }
            .resizableImage(withCapInsets: UIEdgeInsets(top: 0, left: 1, bottom: 0, right: 1))
        let clearThumb = UIGraphicsImageRenderer(size: CGSize(width: 19, height: 19))
            .image { _ in }
        for state: UIControl.State in [.normal, .highlighted, .disabled] {
            setMinimumVolumeSliderImage(clearTrack, for: state)
            setMaximumVolumeSliderImage(clearTrack, for: state)
            setVolumeThumbImage(clearThumb, for: state)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func volumeSliderRect(forBounds bounds: CGRect) -> CGRect {
        bounds.insetBy(dx: -9.5, dy: 0)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let slider = volumeSlider, slider !== trackedSlider {
            trackedSlider = slider
            slider.addTarget(self, action: #selector(sliderChanged), for: .valueChanged)
            slider.accessibilityLabel = "音量"
        }
    }

    private var volumeSlider: UISlider? {
        subviews.compactMap { $0 as? UISlider }.first
    }

    @objc private func sliderChanged() {
        if let slider = volumeSlider {
            onValueChanged?(Double(slider.value))
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        onTrackingChanged?(true)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        onTrackingChanged?(false)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        onTrackingChanged?(false)
    }
}

private struct EchoVolumeBridge: UIViewRepresentable {
    var onTrackingChanged: (Bool) -> Void
    var onValueChanged: (Double) -> Void

    func makeUIView(context: Context) -> EchoVolumeView {
        let view = EchoVolumeView()
        view.onTrackingChanged = onTrackingChanged
        view.onValueChanged = onValueChanged
        return view
    }

    func updateUIView(_ view: EchoVolumeView, context: Context) {
        view.onTrackingChanged = onTrackingChanged
        view.onValueChanged = onValueChanged
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: EchoVolumeView,
                      context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 200, height: proposal.height ?? 32)
    }
}

private struct EchoVolumeRow: View {
    var trackHeight: CGFloat
    @StateObject private var volume = EchoSystemVolume()
    @State private var dragging = false

    private var levelSymbol: String {
        switch volume.fraction {
        case ...0.001: return "speaker.slash.fill"
        case ..<0.35: return "speaker.wave.1.fill"
        case ..<0.7: return "speaker.wave.2.fill"
        default: return "speaker.wave.3.fill"
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill")
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.6))
                .accessibilityHidden(true)
            ZStack {
                EchoVolumeBridge(
                    onTrackingChanged: { dragging = $0 },
                    onValueChanged: { volume.fraction = $0 })
                rail.allowsHitTesting(false)
            }
            Image(systemName: levelSymbol)
                .font(.system(size: 15))
                .foregroundStyle(.white.opacity(0.6))
                .frame(width: 22)
                .modifier(EchoSymbolTransition(symbol: levelSymbol))
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
    }

    private var rail: some View {
        GeometryReader { geo in
            let fraction = volume.fraction.isFinite
                ? min(max(volume.fraction, 0), 1) : 0
            let filled = geo.size.width * CGFloat(fraction)
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.25))
                    .frame(height: trackHeight)
                Capsule().fill(.white)
                    .frame(width: filled, height: trackHeight)
                    .opacity(fraction > 0 ? 1 : 0)
                Circle().fill(.white)
                    .frame(width: 13, height: 13)
                    .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                    .offset(x: filled - 6.5)
                    .opacity(dragging ? 1 : 0)
                    .animation(.spring(response: 0.24, dampingFraction: 0.72),
                               value: dragging)
            }
            .frame(maxHeight: .infinity)
        }
        .accessibilityHidden(true)
    }
}
#endif

// MARK: - 控制触摸观察（触摸控制重置歌词自动隐藏计时）

#if os(iOS)
/// 在窗口上挂不拦截触摸的长按识别器，只报告控制区内的触摸起止；
/// 控件本身的触摸序列不受影响（音量滑杆、菜单都算）。
private struct EchoTouchObserver: UIViewRepresentable {
    var isEnabled: Bool
    var onInteractionChange: (Bool) -> Void

    func makeUIView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.isUserInteractionEnabled = false
        view.isEnabled = isEnabled
        view.onInteractionChange = onInteractionChange
        return view
    }

    func updateUIView(_ view: ObserverView, context: Context) {
        view.isEnabled = isEnabled
        view.onInteractionChange = onInteractionChange
    }

    static func dismantleUIView(_ view: ObserverView, coordinator: ()) {
        view.detach()
    }

    final class ObserverView: UIView, UIGestureRecognizerDelegate {
        var isEnabled = true
        var onInteractionChange: ((Bool) -> Void)?
        private var tracking = false
        private weak var observedWindow: UIWindow?
        private lazy var recognizer: UILongPressGestureRecognizer = {
            let gesture = UILongPressGestureRecognizer(
                target: self, action: #selector(touchChanged(_:)))
            gesture.minimumPressDuration = 0
            gesture.allowableMovement = .greatestFiniteMagnitude
            gesture.cancelsTouchesInView = false
            gesture.delaysTouchesBegan = false
            gesture.delaysTouchesEnded = false
            gesture.delegate = self
            return gesture
        }()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            if let window {
                window.addGestureRecognizer(recognizer)
                observedWindow = window
            }
        }

        func detach() {
            observedWindow?.removeGestureRecognizer(recognizer)
            observedWindow = nil
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldReceive touch: UITouch) -> Bool {
            guard isEnabled, window != nil else { return false }
            return bounds.contains(touch.location(in: self))
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool { true }

        @objc private func touchChanged(_ gesture: UILongPressGestureRecognizer) {
            switch gesture.state {
            case .began:
                tracking = true
                onInteractionChange?(true)
            case .ended, .cancelled, .failed:
                guard tracking else { return }
                tracking = false
                onInteractionChange?(false)
            default:
                break
            }
        }
    }
}
#endif

#if os(iOS) && canImport(AVKit)
/// 底栏 AirPlay（白图标，照播放页深色底）。
private struct EchoAirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .white.withAlphaComponent(0.65)
        view.activeTintColor = .white
        return view
    }
    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}
#endif

// MARK: - 播放页
// 照 Coda：控制宽 min(宽-64, 420) 居中，封面/面板 24 边距；
// 封面页大封面占满上方剩余高度，歌词页小封面 72 头 + 控制浮动
// 3 秒自动隐藏（仅歌词页有歌词且播放中），队列页标题待播清单；
// 双栏左封面+控制、右歌词/队列常驻（手机横屏控制浮在右栏）；
// 封面在大小位置间飞行，歌词/队列切换并入底栏。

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
    private enum PanelPage { case lyrics, queue }
    private static let sharedCIContext = CIContext()

    @ObservedObject var model: AppModel
    private let namespace: Namespace.ID?
    private let onClose: (() -> Void)?
    private let onNavigate: ((EchoDestination) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(iOS)
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    #else
    private var voiceOverEnabled: Bool { false }
    #endif

    /// 记住封面/歌词选择（队列不记）。
    @AppStorage("echonest.player.showsLyrics") private var showsLyrics = false
    @State private var panelPage = PanelPage.lyrics
    @State private var lyricsFullscreen = false
    @State private var controlsCollapsed = false
    @State private var controlsGeneration = 0
    @State private var controlsInteractionActive = false
    @State private var autoHidePageActive = false
    @State private var dismissDrag: CGFloat = 0
    @State private var backgroundColors: [Color] = Array(
        repeating: Color(white: 0.22), count: 4)
    #if canImport(UIKit)
    @State private var backgroundImage: UIImage?
    #endif
    @State private var scrubbing: Double?
    @State private var seekHold: Double?
    @State private var coverDrag: CGFloat = 0
    @State private var coverFlying = false
    @State private var coverBounce: CGFloat = 1
    @State private var bigCoverFrame: CGRect = .zero
    @State private var headerCoverFrame: CGRect = .zero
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

    private var compactPage: Page {
        if panelPage == .queue { return .queue }
        return showsLyrics ? .lyrics : .cover
    }

    private var hasLyricsLines: Bool {
        model.lyrics?.lines.isEmpty == false
    }

    private func isTwoColumn(size: CGSize) -> Bool {
        EchoAdaptiveLayout(size: size).playerTwoColumn
            || (size.width > size.height && size.height < 430 && size.width >= 560)
    }

    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }

    // MARK: 页面切换

    /// 点封面进歌词（双栏点封面直接全屏歌词，见 coverPager）。
    private func openLyrics() {
        echoHaptic()
        withAnimation(reduceMotion ? nil : echoSmooth(duration: 0.30)) {
            panelPage = .lyrics
            showsLyrics = true
        }
        registerControlsActivity()
    }

    /// 关闭歌词回封面（同时退出全屏歌词）。
    private func goCover() {
        echoHaptic()
        withAnimation(reduceMotion ? nil : echoSmooth(duration: 0.30)) {
            panelPage = .lyrics
            showsLyrics = false
            lyricsFullscreen = false
        }
        controlsCollapsed = false
        controlsGeneration += 1
    }

    private func toggleLyricsFullscreen() {
        echoHaptic()
        withAnimation(.easeInOut(duration: 0.28)) {
            lyricsFullscreen.toggle()
            if lyricsFullscreen {
                panelPage = .lyrics
                showsLyrics = true
            }
        }
        registerControlsActivity()
    }

    private func toggleLyricsCompact() {
        if panelPage == .queue || !showsLyrics {
            openLyrics()
        } else {
            goCover()
        }
    }

    private func toggleQueueCompact() {
        echoHaptic()
        withAnimation(reduceMotion ? nil : echoSmooth(duration: 0.30)) {
            panelPage = panelPage == .queue ? .lyrics : .queue
        }
    }

    private func selectPanelWide(_ page: PanelPage) {
        echoHaptic()
        withAnimation(.easeInOut(duration: 0.24)) {
            panelPage = page
        }
        registerControlsActivity()
    }

    // MARK: 歌词页控制自动隐藏
    // 仅歌词页、有歌词、播放中、非 VoiceOver 才 3 秒藏；
    // 暂停不自动藏，触摸控制重置计时，点歌词空白显隐。

    private func registerControlsActivity() {
        controlsGeneration += 1
        if controlsCollapsed {
            controlsCollapsed = false
        }
        scheduleControlsHide()
    }

    private func scheduleControlsHide() {
        controlsGeneration += 1
        let generation = controlsGeneration
        Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard generation == controlsGeneration, !controlsCollapsed else { return }
            if controlsInteractionActive || scrubbing != nil {
                scheduleControlsHide()
                return
            }
            guard autoHidePageActive, hasLyricsLines, model.isPlaying,
                  !voiceOverEnabled else { return }
            controlsCollapsed = true
        }
    }

    private func syncControlsForPage() {
        if autoHidePageActive {
            registerControlsActivity()
        } else {
            controlsGeneration += 1
            controlsCollapsed = false
        }
    }

    private func toggleControlsFromTap() {
        guard autoHidePageActive, !voiceOverEnabled,
              !controlsInteractionActive else {
            registerControlsActivity()
            return
        }
        if controlsCollapsed {
            registerControlsActivity()
        } else {
            controlsGeneration += 1
            controlsCollapsed = true
        }
    }

    private func controlsTouchChanged(_ active: Bool) {
        controlsInteractionActive = active
        registerControlsActivity()
    }

    private func lyricsView(fullscreen: Bool, closable: Bool,
                            controlsVisible: Bool,
                            bottomOverlayHeight: CGFloat) -> some View {
        LyricsPage(model: model,
                   onClose: closable ? goCover : nil,
                   isFullscreen: fullscreen,
                   onToggleFullscreen: toggleLyricsFullscreen,
                   controlsVisible: controlsVisible,
                   bottomOverlayHeight: bottomOverlayHeight,
                   onTapBlank: (closable || autoHidePageActive)
                       ? { toggleControlsFromTap() } : nil,
                   onControlsInteract: scheduleControlsHide)
    }

    // MARK: Body

    public var body: some View {
        GeometryReader { geo in
            let topInset = max(geo.safeAreaInsets.top, Self.windowInsets.top)
            let bottomInset = max(geo.safeAreaInsets.bottom, Self.windowInsets.bottom)
            let leadingInset = max(geo.safeAreaInsets.leading, Self.windowInsets.left)
            let trailingInset = max(geo.safeAreaInsets.trailing, Self.windowInsets.right)
            let twoColumn = isTwoColumn(size: geo.size)
            let phoneLandscape = twoColumn && geo.size.height < 430
            let autoHideEligible = !lyricsFullscreen
                && ((!twoColumn && compactPage == .lyrics)
                    || (phoneLandscape && panelPage == .lyrics))
            ZStack(alignment: .top) {
                background
                content(size: geo.size, topInset: topInset, bottomInset: bottomInset,
                        leadingInset: leadingInset, trailingInset: trailingInset)
                    .offset(y: dismissDrag)
                    .scaleEffect(reduceMotion ? 1
                                 : 1 - min(dismissDrag / 2400, 0.06), anchor: .top)
                    .onAppear {
                        autoHidePageActive = autoHideEligible
                        syncControlsForPage()
                    }
                    .onChange(of: autoHideEligible) { eligible in
                        autoHidePageActive = eligible
                        syncControlsForPage()
                    }
                grabber.padding(.top, topInset)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .shadow(color: .black.opacity(dismissDrag > 0 ? 0.35 : 0),
                    radius: 24, y: 8)
            .simultaneousGesture(
                dismissGesture(enabled: !twoColumn && compactPage == .cover
                               && !lyricsFullscreen))
        }
        .ignoresSafeArea()
        .foregroundStyle(.white)
        .tint(.white)
        .environment(\.colorScheme, .dark)
        .task(id: colorKey) { await updateBackground() }
        .task(id: coverShouldBounce) { await animateCoverBounce() }
        .onChange(of: model.currentTrack?.id) { _ in
            scrubbing = nil
            seekHold = nil
            scheduleControlsHide()
        }
        .onChange(of: model.isPlaying) { _ in registerControlsActivity() }
        .onChange(of: voiceOverEnabled) { _ in registerControlsActivity() }
        .onChange(of: hasLyricsLines) { has in
            guard autoHidePageActive else { return }
            if has {
                scheduleControlsHide()
            } else if !model.isLoadingLyrics {
                controlsGeneration += 1
                controlsCollapsed = false
            }
        }
        .onChange(of: model.isLoadingLyrics) { loading in
            if !loading, !hasLyricsLines, autoHidePageActive {
                controlsGeneration += 1
                controlsCollapsed = false
            }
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
        .sheet(isPresented: $showAddToPlaylist) {
            if let track = model.currentTrack {
                AddToPlaylistSheet(model: model, tracks: [track])
            }
        }
        .sheet(isPresented: $showInfo) {
            if let track = model.currentTrack {
                TrackInfoSheet(model: model, track: track)
            }
        }
        .sheet(isPresented: $showEdit) {
            if let track = model.currentTrack {
                LocalTrackEditView(model: model, track: track)
            }
        }
    }

    /// 背景：封面放大预模糊 + 播放时缓慢漂移（暂停停），
    /// 四象限取色渐变垫底，压暗保白字可读。
    private var background: some View {
        ZStack {
            LinearGradient(
                stops: [
                    .init(color: backgroundColors[0], location: 0),
                    .init(color: backgroundColors[1], location: 0.38),
                    .init(color: backgroundColors[2], location: 0.72),
                    .init(color: backgroundColors[3], location: 1)
                ],
                startPoint: .topLeading, endPoint: .bottomTrailing)
            #if canImport(UIKit)
            if let backgroundImage {
                TimelineView(.animation(minimumInterval: 1.0 / 20.0,
                                        paused: !model.isPlaying || reduceMotion)) { timeline in
                    let t = timeline.date.timeIntervalSinceReferenceDate
                    Image(uiImage: backgroundImage)
                        .resizable()
                        .scaledToFill()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .scaleEffect(CGFloat(1.65 + 0.07 * sin(t * 0.045)))
                        .offset(x: CGFloat(sin(t * 0.05) * 28),
                                y: CGFloat(cos(t * 0.04) * 22))
                        .saturation(1.25)
                }
                .transition(.opacity)
            }
            #endif
            LinearGradient(
                colors: [.black.opacity(0.22), .black.opacity(0.42)],
                startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
        .clipped()
        .animation(.easeInOut(duration: 0.45), value: backgroundColors)
        .animation(.easeInOut(duration: 0.45), value: colorKey)
    }

    /// 抓手：白 0.52，命中 180x44，点按关闭、下拉过阈值关闭。
    private var grabber: some View {
        Capsule().fill(.white.opacity(0.52))
            .frame(width: 60, height: 5)
            .padding(.top, 8)
            .frame(width: 180, height: 44, alignment: .top)
            .contentShape(Rectangle())
            .onTapGesture { close() }
            .simultaneousGesture(dismissGesture(enabled: true, minimumDistance: 8))
            .accessibilityLabel("关闭播放页")
            .accessibilityAddTraits(.isButton)
    }

    /// 下拉关闭：跟手，位移过 110 或预测过 190 关闭，否则弹回。
    private func dismissGesture(enabled: Bool,
                                minimumDistance: CGFloat = 24) -> some Gesture {
        DragGesture(minimumDistance: minimumDistance)
            .onChanged { value in
                guard enabled else { return }
                let dy = value.translation.height
                guard dy > 0, dy > abs(value.translation.width) * 1.4 else { return }
                dismissDrag = dy
            }
            .onEnded { value in
                guard enabled, dismissDrag > 0 else { return }
                if value.translation.height > 110
                    || value.predictedEndTranslation.height > 190 {
                    close()
                    return
                }
                withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                    dismissDrag = 0
                }
            }
    }

    @ViewBuilder
    private func content(size: CGSize, topInset: CGFloat, bottomInset: CGFloat,
                         leadingInset: CGFloat, trailingInset: CGFloat) -> some View {
        if let track = model.currentTrack {
            if lyricsFullscreen {
                // 全屏歌词：隐藏封面/进度/播放控制/音量/底栏，
                // 只留歌词与工具栏关闭/退出全屏键。
                VStack(spacing: 0) {
                    Color.clear.frame(height: topInset + 28)
                    lyricsView(fullscreen: true, closable: true,
                               controlsVisible: true, bottomOverlayHeight: 0)
                        .frame(maxWidth: 760, maxHeight: .infinity)
                        .padding(.horizontal, 24)
                    Color.clear.frame(height: bottomInset + 16)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if isTwoColumn(size: size) {
                wideContent(track, size: size, topInset: topInset,
                            bottomInset: bottomInset,
                            leadingInset: leadingInset, trailingInset: trailingInset)
            } else {
                compactContent(track, size: size, topInset: topInset,
                               bottomInset: bottomInset)
            }
        } else {
            VStack {
                Spacer()
                Text("没有正在播放的歌曲")
                Spacer()
            }
        }
    }

    // MARK: 紧凑单栏（手机竖屏）

    private func compactContent(_ track: Track, size: CGSize,
                                topInset: CGFloat, bottomInset: CGFloat) -> some View {
        let contentWidth = max(0, size.width - 48)
        let controlsWidth = max(0, min(size.width - 64, 420))
        let metrics = ControlMetrics(width: controlsWidth)
        let topPad = topInset + 34
        let bottomPad = bottomInset + 8
        let availableHeight = max(0, size.height - topPad - bottomPad)
        let coverSide = max(0, min(contentWidth,
                                   availableHeight - metrics.totalHeight - 56 - 32))
        let page = compactPage
        return ZStack(alignment: .bottom) {
            // 歌词/队列面板列（封面页时歌词留在封面后，不重建）。
            VStack(spacing: 8) {
                topHeader(track, width: controlsWidth,
                          coverSide: page == .queue ? 56 : 72)
                    .offset(y: page == .cover && !reduceMotion ? 40 : 0)
                    .opacity(page == .cover ? 0 : 1)
                    .animation(headerAnimation(presented: page != .cover),
                               value: page == .cover)
                    .allowsHitTesting(page != .cover)
                    .accessibilityHidden(page == .cover)
                panel(track, page: page == .queue ? .queue : .lyrics,
                      controlsVisible: !controlsCollapsed,
                      bottomOverlayHeight: controlsCollapsed
                          ? 0 : metrics.totalHeight + bottomPad,
                      closable: true)
                    .padding(.bottom, page == .queue ? metrics.totalHeight : 0)
                    .scaleEffect(page == .cover && !reduceMotion ? 0.90 : 1)
                    .opacity(page == .cover ? 0 : 1)
                    .animation(lyricsSpatialAnimation, value: page == .cover)
                    .animation(reduceMotion ? nil
                               : .timingCurve(0.42, 0, 0.58, 1, duration: 0.18),
                               value: page == .cover)
                    .allowsHitTesting(page != .cover)
                    .accessibilityHidden(page == .cover)
            }
            .frame(width: contentWidth, height: availableHeight, alignment: .top)

            // 封面列：大封面 + 歌名行，控制区留空。
            VStack(spacing: 0) {
                coverPager(track, side: coverSide, compact: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if let message = model.errorMessage {
                    Text(message).font(.footnote).foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                        .padding(.top, EchoSpace.s)
                }
                header(track, width: controlsWidth)
                    .padding(.top, 20)
                    .padding(.bottom, 12)
                Color.clear.frame(height: metrics.totalHeight)
            }
            .frame(width: contentWidth, height: availableHeight)
            .offset(y: page == .cover || reduceMotion ? 0 : -300)
            .opacity(page == .cover ? 1 : 0)
            .animation(reduceMotion ? nil
                       : echoSmooth(duration: page == .cover ? 0.22 : 0.24)
                           .delay(page == .cover ? 0.07 : 0),
                       value: page == .cover)
            .allowsHitTesting(page == .cover)
            .accessibilityHidden(page != .cover)

            playbackControls(width: controlsWidth, metrics: metrics,
                             collapsible: page == .lyrics,
                             lyricsSelected: page == .lyrics,
                             queueSelected: page == .queue,
                             onLyrics: toggleLyricsCompact,
                             onQueue: toggleQueueCompact)
        }
        .frame(width: contentWidth, height: availableHeight)
        .padding(.top, topPad)
        .padding(.bottom, bottomPad)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .coordinateSpace(name: "echoPlayerRoot")
        .overlay { sharedCoverOverlay(track, page: page) }
        .onPreferenceChange(BigCoverFrameKey.self) { bigCoverFrame = $0 }
        .onPreferenceChange(HeaderCoverFrameKey.self) { headerCoverFrame = $0 }
    }

    private func headerAnimation(presented: Bool) -> Animation? {
        guard !reduceMotion else { return nil }
        return echoSmooth(duration: presented ? 0.40 : 0.24)
            .delay(presented ? 0.08 : 0)
    }

    private var lyricsSpatialAnimation: Animation? {
        guard !reduceMotion else { return nil }
        return .interpolatingSpring(mass: 1, stiffness: 350, damping: 40,
                                    initialVelocity: 0)
    }

    /// 单个封面在大小位置间飞行：占位框只测位置，封面本体在覆盖层。
    @ViewBuilder
    private func sharedCoverOverlay(_ track: Track, page: Page) -> some View {
        if bigCoverFrame.width > 0 {
            let expanded = page == .cover
            let frame = expanded ? bigCoverFrame : headerCoverFrame
            let pausedInset = expanded && !model.isPlaying
                ? frame.width * (1 - 0.74) / 2 : 0
            let displayed = frame.insetBy(dx: pausedInset, dy: pausedInset)
            CoverView(model: model, track: track,
                      cornerRadius: page == .queue ? 8 : 12)
                .frame(width: max(displayed.width, 0),
                       height: max(displayed.height, 0))
                .scaleEffect(expanded ? coverBounce : 1)
                .shadow(color: .black.opacity(
                            expanded ? (model.isPlaying ? 0.34 : 0.18) : 0),
                        radius: expanded ? (model.isPlaying ? 26 : 14) : 0,
                        y: expanded ? (model.isPlaying ? 15 : 8) : 0)
                .offset(x: expanded ? coverDrag : 0)
                .position(x: displayed.midX, y: displayed.midY)
                .animation(reduceMotion ? nil : echoSmooth(duration: 0.30),
                           value: expanded)
                .animation(reduceMotion ? nil : echoSmooth(duration: 0.48),
                           value: model.isPlaying)
                .modifier(EchoMatchedCover(namespace: namespace))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private var coverShouldBounce: Bool {
        compactPage == .cover && model.isPlaying && !reduceMotion
            && !lyricsFullscreen
    }

    /// 播放时封面弹一下（1.055 后回落），暂停/切页取消。
    private func animateCoverBounce() async {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) { coverBounce = 1 }
        guard coverShouldBounce else { return }
        await Task.yield()
        guard !Task.isCancelled else { return }
        withAnimation(.easeOut(duration: 0.17)) { coverBounce = 1.055 }
        do { try await Task.sleep(nanoseconds: 170_000_000) } catch { return }
        guard !Task.isCancelled else { return }
        if #available(iOS 17, macOS 14, *) {
            withAnimation(.spring(duration: 0.42, bounce: 0.24)) { coverBounce = 1 }
        } else {
            withAnimation(.spring(response: 0.42, dampingFraction: 0.76)) {
                coverBounce = 1
            }
        }
    }

    // MARK: 双栏（大屏 / 折叠展开 / 手机横屏）

    private func wideContent(_ track: Track, size: CGSize,
                             topInset: CGFloat, bottomInset: CGFloat,
                             leadingInset: CGFloat,
                             trailingInset: CGFloat) -> some View {
        let layout = EchoAdaptiveLayout(size: size)
        let phoneLandscape = size.height < 430
        let gutter: CGFloat = phoneLandscape ? 32 : layout.playerColumnGutter
        let leading = max(leadingInset, phoneLandscape ? 20 : layout.pagePadding)
        let trailing = max(trailingInset, phoneLandscape ? 20 : layout.pagePadding)
        let topPad = topInset + (phoneLandscape ? 12 : 34)
        let bottomPad = bottomInset + 8
        let availableHeight = max(0, size.height - topPad - bottomPad)
        let contentWidth = max(0, size.width - leading - trailing)
        let leftWidth = phoneLandscape
            ? max(0, (contentWidth - gutter) / 2)
            : min(layout.playerLeftColumnMaxWidth, contentWidth * 0.48)
        let rightWidth = max(0, contentWidth - gutter - leftWidth)
        let controlsWidth = min(phoneLandscape ? rightWidth : leftWidth, 420)
        let metrics = phoneLandscape
            ? ControlMetrics(scale: min(1, max(0.72, availableHeight * 0.62 / 280)))
            : ControlMetrics(width: controlsWidth)
        let coverSide = phoneLandscape
            ? max(0, min(leftWidth, availableHeight - 56 - 14))
            : max(0, min(leftWidth,
                         availableHeight - metrics.totalHeight - 56 - 32))
        return HStack(alignment: .top, spacing: gutter) {
            // 左栏：封面 + 歌名行（大屏再加整套控制）。
            VStack(spacing: 0) {
                coverPager(track, side: coverSide, compact: false)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if let message = model.errorMessage {
                    Text(message).font(.footnote).foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                        .padding(.top, EchoSpace.s)
                }
                header(track, width: phoneLandscape ? coverSide : controlsWidth)
                    .padding(.top, phoneLandscape ? 14 : 20)
                    .padding(.bottom, phoneLandscape ? 0 : 12)
                if !phoneLandscape {
                    playbackControls(width: controlsWidth, metrics: metrics,
                                     collapsible: false,
                                     lyricsSelected: panelPage == .lyrics,
                                     queueSelected: panelPage == .queue,
                                     onLyrics: { selectPanelWide(.lyrics) },
                                     onQueue: {
                                         selectPanelWide(panelPage == .queue
                                                         ? .lyrics : .queue)
                                     })
                }
            }
            .frame(width: leftWidth, height: availableHeight)

            // 右栏：歌词/队列常驻，无卡片底；手机横屏控制浮在右栏底部。
            ZStack(alignment: .bottom) {
                panel(track, page: panelPage,
                      controlsVisible: phoneLandscape ? !controlsCollapsed : true,
                      bottomOverlayHeight: phoneLandscape && !controlsCollapsed
                          ? metrics.totalHeight + bottomPad : 0,
                      closable: false)
                    .padding(.bottom, phoneLandscape && panelPage == .queue
                             ? metrics.totalHeight : 0)
                    .frame(width: rightWidth, height: availableHeight)
                if phoneLandscape {
                    playbackControls(width: controlsWidth, metrics: metrics,
                                     collapsible: panelPage == .lyrics,
                                     lyricsSelected: panelPage == .lyrics,
                                     queueSelected: panelPage == .queue,
                                     onLyrics: { selectPanelWide(.lyrics) },
                                     onQueue: {
                                         selectPanelWide(panelPage == .queue
                                                         ? .lyrics : .queue)
                                     })
                }
            }
            .frame(width: rightWidth, height: availableHeight)
        }
        .padding(.top, topPad)
        .padding(.bottom, bottomPad)
        .padding(.leading, leading)
        .padding(.trailing, trailing)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// 右栏/面板列内容：歌词或队列，交叉淡入。
    @ViewBuilder
    private func panel(_ track: Track, page: PanelPage,
                       controlsVisible: Bool, bottomOverlayHeight: CGFloat,
                       closable: Bool) -> some View {
        ZStack {
            if page == .queue {
                queuePage.transition(.opacity)
            } else {
                lyricsView(fullscreen: false, closable: closable,
                           controlsVisible: controlsVisible,
                           bottomOverlayHeight: bottomOverlayHeight)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: page)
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

    private func coverPager(_ track: Track, side: CGFloat,
                            compact: Bool) -> some View {
        GeometryReader { geo in
            let spacing: CGFloat = 24
            HStack(spacing: spacing) {
                coverPage(previousTrack, side: side, isCurrent: false,
                          compact: compact)
                coverPage(track, side: side, isCurrent: true, compact: compact)
                coverPage(nextTrack, side: side, isCurrent: false,
                          compact: compact)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .offset(x: compact ? 0 : coverDrag)
            .contentShape(Rectangle())
            .gesture(coverSwipeGesture(side: side, spacing: spacing))
        }
        .clipped()
    }

    @ViewBuilder
    private func coverPage(_ track: Track?, side: CGFloat,
                           isCurrent: Bool, compact: Bool) -> some View {
        Group {
            if let track {
                if compact && isCurrent {
                    // 本体在覆盖层飞行，这里只占位测框（首帧未测到先画本体）。
                    ZStack {
                        if bigCoverFrame.width == 0 {
                            CoverView(model: model, track: track, cornerRadius: 12)
                                .frame(width: side, height: side)
                        }
                        Color.clear
                            .background {
                                GeometryReader { geo in
                                    Color.clear.preference(
                                        key: BigCoverFrameKey.self,
                                        value: geo.frame(in: .named("echoPlayerRoot")))
                                }
                            }
                    }
                    .frame(width: side, height: side)
                } else {
                    let radius = compact
                        ? 12 : min(18, max(6, side * 18 / 340))
                    let base = CoverView(model: model, track: track,
                                         cornerRadius: radius)
                        .frame(width: side, height: side)
                        .shadow(color: .black.opacity(compact ? 0.18 : 0.45),
                                radius: compact ? 14 : 36,
                                y: compact ? 8 : 18)
                        .scaleEffect(!compact && isCurrent && !model.isPlaying
                                     ? 0.95 : 1)
                        .animation(reduceMotion ? nil
                                   : .spring(response: 0.42, dampingFraction: 0.76),
                                   value: model.isPlaying)
                    if isCurrent {
                        base.modifier(EchoMatchedCover(namespace: namespace))
                    } else {
                        base
                    }
                }
            } else {
                Color.clear.frame(width: side, height: side)
            }
        }
        .frame(width: side, height: side)
        // 紧凑时当前封面本体在覆盖层跟手，邻居页在这里跟手；
        // 双栏整排在 coverPager 里跟手。
        .offset(x: compact && !isCurrent ? coverDrag : 0)
        .contentShape(Rectangle())
        .onTapGesture {
            guard isCurrent else { return }
            if compact {
                openLyrics()
            } else {
                toggleLyricsFullscreen()
            }
        }
        .accessibilityAddTraits(isCurrent ? .isButton : [])
        .accessibilityLabel(isCurrent
                            ? (compact ? "封面，点按打开歌词" : "封面，点按全屏歌词")
                            : "")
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

    // MARK: 歌名 / 歌手行（title3 / 白0.62 / 总高56，点歌手跳歌手页）

    private func metadataColumn(_ track: Track) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(track.title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
            Button {
                Task {
                    let artist = await model.resolveArtist(for: track)
                    onNavigate?(.artist(artist))
                }
            } label: {
                Text(track.artist)
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.62))
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("打开歌手页：\(track.artist)")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 封面页/双栏歌名行：歌名歌手 + 一键收藏星 + 更多菜单。
    private func header(_ track: Track, width: CGFloat) -> some View {
        HStack(spacing: 8) {
            metadataColumn(track)
                .offset(x: coverDrag * 0.35)
            FavoriteStarButton(model: model, track: track)
            moreMenu(track)
        }
        .frame(width: width, height: 56)
    }

    /// 歌词/队列页头：小封面（点按回封面）+ 歌名行。
    private func topHeader(_ track: Track, width: CGFloat,
                           coverSide: CGFloat) -> some View {
        HStack(spacing: 12) {
            ZStack {
                if headerCoverFrame.width == 0 {
                    CoverView(model: model, track: track, cornerRadius: 12)
                        .frame(width: coverSide, height: coverSide)
                }
                Color.clear
                    .background {
                        GeometryReader { geo in
                            Color.clear.preference(
                                key: HeaderCoverFrameKey.self,
                                value: geo.frame(in: .named("echoPlayerRoot")))
                        }
                    }
            }
            .frame(width: coverSide, height: coverSide)
            .contentShape(Rectangle())
            .onTapGesture { goCover() }
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("回到封面")
            metadataColumn(track)
            FavoriteStarButton(model: model, track: track)
            moreMenu(track)
        }
        .frame(width: width, height: 72)
    }

    /// 裸 ellipsis 菜单（框40，tint 白 + 深色）：歌词时间调节 /
    /// 去歌手/去专辑/加入歌单/分享/信息/倍速。
    private func moreMenu(_ track: Track) -> some View {
        Menu {
            lyricsTimingControls
            Divider()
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
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .tint(.white)
        .preferredColorScheme(.dark)
        .accessibilityLabel("更多选项")
    }

    /// 歌词时间调节：-0.2 / 还原 / +0.2，连点不关菜单。
    @ViewBuilder
    private var lyricsTimingControls: some View {
        if #available(iOS 16.4, macOS 13.3, *) {
            lyricsTimingButtons.menuActionDismissBehavior(.disabled)
        } else {
            lyricsTimingButtons
        }
    }

    private var lyricsTimingButtons: some View {
        ControlGroup {
            Button {
                model.lyricsTimeOffset -= 0.2
            } label: {
                Label("-0.2s", systemImage: "arrow.left")
            }
            .accessibilityLabel("歌词快了，延后零点二秒")
            Button {
                model.lyricsTimeOffset = 0
            } label: {
                Label("还原", systemImage: "arrow.counterclockwise")
            }
            .accessibilityLabel("还原歌词时间")
            Button {
                model.lyricsTimeOffset += 0.2
            } label: {
                Label("+0.2s", systemImage: "arrow.right")
            }
            .accessibilityLabel("歌词慢了，提前零点二秒")
        }
        .disabled(!hasLyricsLines)
    }

    // MARK: 控制块（进度 / 传输 / 音量 / 底栏，四层错开显隐）

    private func playbackControls(width: CGFloat, metrics: ControlMetrics,
                                  collapsible: Bool,
                                  lyricsSelected: Bool, queueSelected: Bool,
                                  onLyrics: @escaping () -> Void,
                                  onQueue: @escaping () -> Void) -> some View {
        let collapsed = collapsible && controlsCollapsed
        return VStack(spacing: 0) {
            controlLayer(offset: 180, showDelay: 0.025, hideDelay: 0.075,
                         collapsed: collapsed) {
                progress(metrics: metrics)
            }
            Color.clear.frame(height: metrics.progressGap)
            controlLayer(offset: 165, showDelay: 0.05, hideDelay: 0.05,
                         collapsed: collapsed) {
                transport(width: width, height: metrics.transportHeight)
            }
            Color.clear.frame(height: metrics.transportGap)
            controlLayer(offset: 148, showDelay: 0.075, hideDelay: 0.025,
                         collapsed: collapsed) {
                volumeRow(metrics: metrics)
            }
            Color.clear.frame(height: metrics.utilityGap)
            controlLayer(offset: 128, showDelay: 0.10, hideDelay: 0,
                         collapsed: collapsed) {
                bottomBar(lyricsSelected: lyricsSelected,
                          queueSelected: queueSelected,
                          onLyrics: onLyrics, onQueue: onQueue)
                    .frame(height: metrics.utilityHeight)
            }
        }
        .frame(width: width)
        .background {
            #if os(iOS)
            EchoTouchObserver(isEnabled: !collapsed,
                              onInteractionChange: controlsTouchChanged)
            #endif
        }
        .allowsHitTesting(!collapsed)
        .accessibilityHidden(collapsed)
    }

    @ViewBuilder
    private func controlLayer<Content: View>(
        offset: CGFloat, showDelay: Double, hideDelay: Double,
        collapsed: Bool, @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .offset(y: collapsed && !reduceMotion ? offset : 0)
            .opacity(collapsed ? 0 : 1)
            .animation(reduceMotion ? nil
                       : echoSmooth(duration: 0.24)
                           .delay(collapsed ? hideDelay : showDelay),
                       value: collapsed)
    }

    private func progress(metrics: ControlMetrics) -> some View {
        let total = max(model.duration, 1)
        let value = scrubbing ?? seekHold ?? model.position
        return VStack(spacing: 5) {
            EchoSlider(
                fraction: value / total,
                trackHeight: metrics.trackHeight,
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
                    scheduleControlsHide()
                })
                .frame(height: 24)
            HStack {
                Text(clock(value))
                Spacer()
                Text("−" + clock(model.duration - value))
            }
            .font(.footnote.monospacedDigit())
            .foregroundStyle(.white.opacity(0.55))
        }
        .frame(height: metrics.progressHeight)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("播放进度")
        .accessibilityValue("\(clock(value)) / \(clock(model.duration))")
        .accessibilityAdjustableAction { direction in
            let delta = direction == .increment ? 10.0 : -10.0
            let target = min(max(model.position + delta, 0), model.duration)
            Task { await model.seek(to: target) }
        }
    }

    /// 传输五键等宽：随机17 / 上一首28 / 播放40 / 下一首28 / 循环17。
    private func transport(width: CGFloat, height: CGFloat) -> some View {
        let glyphScale = min(1, width / 280)
        let buttonWidth = width / 5
        return HStack(spacing: 0) {
            transportButton(icon: "shuffle", label: "随机播放",
                            size: 17 * glyphScale, width: buttonWidth,
                            height: height, active: model.shuffle,
                            disabled: false) {
                echoHaptic()
                model.shuffle.toggle()
            }
            transportButton(icon: "backward.fill", label: "上一首",
                            size: 28 * glyphScale, width: buttonWidth,
                            height: height, active: false,
                            disabled: !model.hasPrevious) {
                echoHaptic()
                Task { await model.previous() }
            }
            Button {
                echoHaptic()
                Task { await model.toggle() }
            } label: {
                ZStack {
                    if model.isPreparing || model.isBuffering {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 40 * glyphScale, weight: .semibold))
                            .modifier(EchoSymbolTransition(
                                symbol: model.isPlaying ? "pause.fill" : "play.fill"))
                    }
                }
                .frame(width: buttonWidth, height: height)
                .contentShape(Rectangle())
                .foregroundStyle(.white)
            }
            .buttonStyle(EchoTransportButtonStyle(
                diameter: min(buttonWidth, height, 40 * glyphScale + 16)))
            .accessibilityLabel(model.isPreparing || model.isBuffering
                                ? "正在加载"
                                : (model.isPlaying ? "暂停" : "播放"))
            transportButton(icon: "forward.fill", label: "下一首",
                            size: 28 * glyphScale, width: buttonWidth,
                            height: height, active: false,
                            disabled: !model.hasNext) {
                echoHaptic()
                Task { await model.next() }
            }
            transportButton(icon: model.repeatMode == .one ? "repeat.1" : "repeat",
                            label: model.repeatMode == .off ? "循环关"
                                : model.repeatMode == .all ? "列表循环" : "单曲循环",
                            size: 17 * glyphScale, width: buttonWidth,
                            height: height, active: model.repeatMode != .off,
                            disabled: false) {
                echoHaptic()
                model.cycleRepeatMode()
            }
        }
    }

    private func transportButton(icon: String, label: String, size: CGFloat,
                                 width: CGFloat, height: CGFloat,
                                 active: Bool, disabled: Bool,
                                 action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .modifier(EchoSymbolTransition(symbol: icon))
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: width, height: height)
                .background {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(.white.opacity(active ? 0.14 : 0))
                        .frame(width: min(width, size + 16),
                               height: min(height, size + 12))
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(EchoTransportButtonStyle(
            diameter: min(width, height, size + 16)))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: active)
        .disabled(disabled)
        .opacity(disabled ? 0.35 : 1)
        .accessibilityLabel(label)
        .accessibilityValue(active ? "已开启" : "")
    }

    @ViewBuilder
    private func volumeRow(metrics: ControlMetrics) -> some View {
        #if os(iOS) && canImport(MediaPlayer) && canImport(AVFoundation)
        EchoVolumeRow(trackHeight: metrics.trackHeight)
            .frame(height: metrics.volumeHeight)
        #else
        Color.clear.frame(height: metrics.volumeHeight)
        #endif
    }

    /// 底栏：左 AirPlay，右组 歌词 / 睡眠定时 / 均衡器 / 队列。
    private func bottomBar(lyricsSelected: Bool, queueSelected: Bool,
                           onLyrics: @escaping () -> Void,
                           onQueue: @escaping () -> Void) -> some View {
        HStack(spacing: 0) {
            #if os(iOS) && canImport(AVKit)
            EchoAirPlayButton()
                .frame(width: 44, height: 44)
                .accessibilityLabel("隔空播放")
            #else
            bottomButton("airplayaudio", "隔空播放", selected: false) {}
            #endif
            Spacer(minLength: 12)
            HStack(spacing: 8) {
                bottomButton("quote.bubble", "歌词", selected: lyricsSelected,
                             action: onLyrics)
                bottomButton("moon.zzz", "睡眠定时",
                             selected: model.sleepEndDate != nil
                                 || model.sleepAfterTrack) {
                    echoHaptic()
                    showSleepTimer = true
                }
                bottomButton("slider.vertical.3", "均衡器",
                             selected: model.eqSettings.enabled) {
                    echoHaptic()
                    showEQ = true
                }
                bottomButton("list.bullet", "待播清单", selected: queueSelected,
                             action: onQueue)
            }
        }
    }

    private func bottomButton(_ icon: String, _ label: String, selected: Bool,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.white.opacity(selected ? 1 : 0.65))
                .frame(width: 44, height: 44)
                .background {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(.white.opacity(selected ? 0.16 : 0))
                        .padding(3)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(EchoPressableStyle())
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: selected)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    // MARK: 队列（待播清单，只列接下来）

    private var queuePage: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("待播清单")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.white)
                Text("\(upNext.count) 首歌曲")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.55))
            }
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
                        .listRowInsets(EdgeInsets(top: 7, leading: 0,
                                                  bottom: 7, trailing: 0))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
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
                .mask {
                    LinearGradient(stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: 0.025),
                        .init(color: .black, location: 0.91),
                        .init(color: .clear, location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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

    private func clock(_ seconds: Double) -> String {
        let n = seconds.isFinite ? Int(max(seconds, 0)) : 0
        return String(format: "%d:%02d", n / 60, n % 60)
    }

    // MARK: 背景取色与预模糊（封面四象限平均 + 缩小高斯模糊）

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
            #if canImport(UIKit)
            backgroundImage = nil
            #endif
            return
        }
        #if canImport(UIKit)
        backgroundImage = Self.blurredBackground(from: input)
            ?? UIImage(data: data)
        #endif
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
        if colors.count == 4 {
            backgroundColors = colors
        }
    }

    #if canImport(UIKit)
    /// 背景图预处理：缩到 240 宽 + 高斯模糊，漂移时只做变换不逐帧模糊。
    private static func blurredBackground(from input: CIImage) -> UIImage? {
        let extent = input.extent
        guard extent.width > 0, extent.height > 0 else { return nil }
        let scale = 240 / max(extent.width, extent.height)
        let scaled = input.transformed(
            by: CGAffineTransform(scaleX: scale, y: scale))
        guard let blurred = CIFilter(name: "CIGaussianBlur", parameters: [
            kCIInputImageKey: scaled,
            kCIInputRadiusKey: 24])?.outputImage else { return nil }
        let crop = scaled.extent
        guard let cgImage = sharedCIContext.createCGImage(blurred, from: crop)
        else { return nil }
        return UIImage(cgImage: cgImage)
    }
    #endif
}

/// 一键收藏星：22 白星，收藏 star.fill 白 + bounce，框 44。
private struct FavoriteStarButton: View {
    @ObservedObject var model: AppModel
    let track: Track
    @State private var bounceTrigger = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let favorite = model.isFavorite(track)
        Button {
            echoHaptic()
            model.toggleFavorite(track)
        } label: {
            ZStack {
                Image(systemName: "star").opacity(favorite ? 0 : 1)
                Image(systemName: "star.fill").opacity(favorite ? 1 : 0)
            }
            .font(.system(size: 22, weight: .regular))
            .foregroundStyle(.white)
            .modifier(StarBounce(trigger: bounceTrigger))
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(EchoPressableStyle())
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: favorite)
        .onChange(of: favorite) { if $0 { bounceTrigger += 1 } }
        .accessibilityLabel(favorite ? "取消收藏" : "收藏")
        .accessibilityAddTraits(favorite ? [.isSelected] : [])
    }

    private struct StarBounce: ViewModifier {
        let trigger: Int
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        @ViewBuilder
        func body(content: Content) -> some View {
            if #available(iOS 17, macOS 14, *), !reduceMotion {
                content.symbolEffect(.bounce, value: trigger)
            } else {
                content
            }
        }
    }
}

/// 队列行：封面48圆角5、拖拽手柄常显（editMode active）、长按菜单。
struct QueueRow: View {
    @ObservedObject var model: AppModel
    let track: Track
    var onNavigate: ((EchoDestination) -> Void)?
    let onTap: () -> Void
    @State private var showAdd = false
    @State private var showInfo = false
    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                CoverView(model: model, track: track, cornerRadius: 5)
                    .frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 4) {
                    Text(track.title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.white.opacity(0.95))
                        .lineLimit(1)
                    Text(track.artist)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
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
// 字号36（全屏40）bold、行距25、锚点0.36；距离分级透明/模糊/缩放，
// 手动浏览全行0.72无模糊；点行 seek 立即滚动，失败态可重试；
// 渐隐 mask 底边随控制显隐动态移动。

struct LyricsPage: View {
    @ObservedObject var model: AppModel
    /// 关闭歌词回封面（nil 时不显示关闭键，如双栏常驻）。
    var onClose: (() -> Void)? = nil
    var isFullscreen = false
    var onToggleFullscreen: (() -> Void)? = nil
    /// 控制显隐（自动滚动键随之藏；关闭/全屏常显保留）。
    var controlsVisible = true
    /// 底部控制浮层高度，mask 渐隐底边据此上移。
    var bottomOverlayHeight: CGFloat = 0
    /// 点空白显隐控制（歌词行点按跳转优先，不触发此回调）。
    var onTapBlank: (() -> Void)? = nil
    /// 操作后重置自动隐藏计时。
    var onControlsInteract: (() -> Void)? = nil
    @State private var autoScroll = true
    @State private var browsing = false
    @State private var resumeTask: Task<Void, Never>?
    @State private var seekTarget: Int?
    @State private var seekTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var fontSize: CGFloat { isFullscreen ? 40 : 36 }
    private var anchorPoint: UnitPoint { UnitPoint(x: 0.5, y: 0.36) }
    private var followAnimation: Animation? {
        reduceMotion ? nil
            : .interpolatingSpring(mass: 1, stiffness: 100, damping: 18)
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            content
        }
    }

    /// 歌词工具栏：静态标记 / 自动滚动随控制自动隐藏，
    /// 全屏切换 / 关闭回封面常显保留（加载中/无歌词也能关）。
    private var toolbar: some View {
        HStack(spacing: 8) {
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
                              selected: autoScroll) {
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
                              selected: isFullscreen,
                              action: onToggleFullscreen)
            }
            if let onClose {
                toolbarButton("chevron.down.circle.fill", "关闭歌词，回到封面",
                              selected: false, action: onClose)
            }
        }
        .frame(minHeight: 44)
        .animation(.easeInOut(duration: 0.25), value: controlsVisible)
    }

    private func toolbarButton(_ icon: String, _ label: String, selected: Bool,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.white.opacity(selected ? 1 : 0.65))
                .frame(width: 44, height: 44)
                .background {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(.white.opacity(selected ? 0.16 : 0))
                        .padding(3)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(EchoPressableStyle())
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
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
                          message: "把同名 .lrc 文件和歌曲一起导入就能显示",
                          showsRetry: false)
            } else if model.errorMessage != nil {
                stateView(icon: "exclamationmark.octagon", title: "歌词加载失败",
                          message: model.errorMessage ?? "",
                          showsRetry: true)
            } else {
                stateView(icon: "music.note.list", title: "暂无歌词",
                          message: "服务器没有提供这首歌的歌词",
                          showsRetry: true)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { onTapBlank?() }
    }

    private func stateView(icon: String, title: String, message: String,
                           showsRetry: Bool) -> some View {
        VStack(spacing: EchoSpace.l) {
            Image(systemName: icon).font(.system(size: 40))
                .foregroundStyle(.white.opacity(0.5))
            Text(title)
                .font(.system(.title2, design: .rounded, weight: .semibold))
            Text(message).font(.callout)
                .foregroundStyle(.white.opacity(0.65))
                .multilineTextAlignment(.center)
            if showsRetry {
                Button("重新加载") {
                    echoHaptic()
                    model.reloadLyrics()
                }
                .buttonStyle(.bordered)
                .tint(.white)
            }
        }
        .padding(EchoSpace.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func loaded(_ lyrics: Lyrics) -> some View {
        let lines = Array(lyrics.lines.enumerated())
        let synced = lyrics.isSynced
        let active = synced
            ? lyrics.activeLineIndex(at: model.position + model.lyricsTimeOffset)
            : nil
        return GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading,
                               spacing: 25 * fontSize / 36) {
                        Color.clear.frame(
                            height: synced ? viewport.size.height * 0.36 : 24)
                        ForEach(lines, id: \.offset) { item in
                            LyricRowView(
                                text: item.element.text,
                                isActive: item.offset == active,
                                distance: item.offset - (active ?? 0),
                                isBrowsing: browsing || !synced,
                                isSeekTarget: seekTarget == item.offset,
                                fontSize: fontSize,
                                synced: synced
                            ) {
                                seekTarget = item.offset
                                scheduleSeekClear()
                                browsing = false
                                resumeTask?.cancel()
                                Task {
                                    await model.seek(
                                        to: max(0, item.element.time
                                                - model.lyricsTimeOffset))
                                }
                                withAnimation(followAnimation) {
                                    proxy.scrollTo(item.offset,
                                                   anchor: anchorPoint)
                                }
                                onControlsInteract?()
                            }
                            .equatable()
                            .id(item.offset)
                        }
                        Color.clear.frame(
                            height: synced ? viewport.size.height * 0.64 : 120)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture { onTapBlank?() }
                    }
                }
                .mask { maskGradient(height: viewport.size.height) }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 12)
                        .onChanged { _ in pauseFollow() }
                        .onEnded { _ in scheduleResume() })
                .onAppear {
                    if let active {
                        proxy.scrollTo(active, anchor: anchorPoint)
                    }
                }
                .onChange(of: active) { index in
                    guard autoScroll, !browsing, let index,
                          seekTarget != index else { return }
                    withAnimation(followAnimation) {
                        proxy.scrollTo(index, anchor: anchorPoint)
                    }
                }
                .onChange(of: browsing) { isBrowsing in
                    if !isBrowsing, autoScroll, let active {
                        withAnimation(followAnimation) {
                            proxy.scrollTo(active, anchor: anchorPoint)
                        }
                    }
                }
                .onChange(of: autoScroll) { enabled in
                    if enabled, let active {
                        browsing = false
                        resumeTask?.cancel()
                        withAnimation(followAnimation) {
                            proxy.scrollTo(active, anchor: anchorPoint)
                        }
                    }
                }
                .onChange(of: model.currentTrack?.id) { _ in
                    seekTarget = nil
                    browsing = false
                    resumeTask?.cancel()
                }
            }
        }
    }

    /// 上下渐隐，底边随控制浮层显隐动态移动。
    private func maskGradient(height: CGFloat) -> some View {
        let overlay = controlsVisible ? bottomOverlayHeight : 0
        let bottom = min(1, max(0.12, (height - overlay) / max(height, 1)))
        return LinearGradient(stops: [
            .init(color: .clear, location: 0),
            .init(color: .black, location: min(0.10, bottom * 0.2)),
            .init(color: .black, location: max(0.10, bottom - 0.10)),
            .init(color: .clear, location: bottom),
            .init(color: .clear, location: 1)
        ], startPoint: .top, endPoint: .bottom)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.34), value: bottom)
    }

    private func pauseFollow() {
        guard autoScroll else { return }
        browsing = true
        resumeTask?.cancel()
    }

    /// 手动浏览停 3 秒后恢复跟随（browsing 变 false 时滚回当前行）。
    private func scheduleResume() {
        guard autoScroll else { return }
        resumeTask?.cancel()
        resumeTask = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            browsing = false
        }
    }

    private func scheduleSeekClear() {
        seekTask?.cancel()
        seekTask = Task {
            try? await Task.sleep(
                nanoseconds: reduceMotion ? 150_000_000 : 380_000_000)
            guard !Task.isCancelled else { return }
            seekTarget = nil
        }
    }
}

/// 单行歌词：距离分级透明/模糊，非当前缩放 0.98，当前行白光晕；
/// 手动浏览全行 0.72 无模糊。Equatable 让播放 tick 只重绘变化的行。
private struct LyricRowView: View, Equatable {
    let text: String
    let isActive: Bool
    let distance: Int
    let isBrowsing: Bool
    let isSeekTarget: Bool
    let fontSize: CGFloat
    let synced: Bool
    let seek: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    static func == (lhs: LyricRowView, rhs: LyricRowView) -> Bool {
        lhs.text == rhs.text && lhs.isActive == rhs.isActive
            && lhs.visualDistance == rhs.visualDistance
            && lhs.isBrowsing == rhs.isBrowsing
            && lhs.isSeekTarget == rhs.isSeekTarget
            && lhs.fontSize == rhs.fontSize && lhs.synced == rhs.synced
    }

    /// 透明与模糊在 6 行外已到极限，远行变化不重绘。
    private var visualDistance: Int { min(max(distance, -6), 6) }

    private var opacity: Double {
        if isActive || isSeekTarget { return 1 }
        if isBrowsing || contrast == .increased { return 0.72 }
        return distance < 0
            ? 0.30
            : max(0.30, 0.58 - Double(abs(distance)) * 0.055)
    }

    private var blur: CGFloat {
        guard !isActive, !isSeekTarget, !isBrowsing,
              contrast != .increased else { return 0 }
        return min(3.5, CGFloat(abs(distance)) * 0.65)
    }

    var body: some View {
        Group {
            if synced {
                Button(action: seek) { label }
                    .buttonStyle(LyricPressStyle(isSeekTarget: isSeekTarget))
            } else {
                label
            }
        }
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
        .accessibilityHint(synced ? "跳转到这句歌词" : "")
    }

    private var label: some View {
        Text(text.isEmpty ? "♪" : text)
            .font(.system(size: fontSize, weight: .bold))
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(.white)
            .opacity(opacity)
            .scaleEffect(isActive || isBrowsing || isSeekTarget ? 1 : 0.98,
                         anchor: .leading)
            .shadow(color: .white.opacity(isActive ? 0.14 : 0),
                    radius: isActive ? 12 : 0)
            .animation(reduceMotion ? nil
                       : .interpolatingSpring(mass: 1, stiffness: 100,
                                              damping: 18),
                       value: opacity)
            .blur(radius: blur)
            .animation(reduceMotion ? nil
                       : .timingCurve(0.33, 0, 0.2, 0.1, duration: 0.12),
                       value: blur)
            .contentShape(Rectangle())
    }
}

/// 点行按压：缩放 0.96 + 白 0.12 圆角 16 底，seek 目标保持高亮片刻。
private struct LyricPressStyle: ButtonStyle {
    let isSeekTarget: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(.white.opacity(
                        configuration.isPressed || isSeekTarget ? 0.12 : 0))
                    .padding(.vertical, -8)
                    .allowsHitTesting(false)
            }
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .animation(reduceMotion ? nil
                       : .easeOut(duration: configuration.isPressed ? 0.10 : 0.38),
                       value: configuration.isPressed)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.28),
                       value: isSeekTarget)
    }
}

#endif
