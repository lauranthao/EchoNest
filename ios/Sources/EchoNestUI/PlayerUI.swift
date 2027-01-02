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

// 播放页与迷你条（iOS 18）。歌词舞台与播控见 MelismaLyrics.swift。

// MARK: - 迷你条（照 Soda）
//
// 挂载照 Soda：iOS 26 走系统 tabViewBottomAccessory，系统拥有
// 玻璃表面、迷你条不自带背景，滚动/搜索时系统自动收成
// inline（只剩封面+歌名+播放键），展开态上一首+播放+下一首；
// 旧系统 safeAreaInset + 自有材质底。无进度条。
// 手势只挂歌名区：上滑 28pt 展开播放页，横滑 56pt 切歌，
// 跟手橡皮筋；播控键在手势外，点上一首/暂停/下一首绝不误开播放页。

struct MiniPlayerBar: View {
    @ObservedObject var model: AppModel
    let track: Track
    /// 系统 accessory 内嵌：玻璃由系统给，自己不画背景。
    var embedded = false
    var inline = false
    var namespace: Namespace.ID?
    let open: () -> Void
    /// 播放器样式（与播放页/外观设置同一份偏好，联动）。
    @AppStorage(EchoPlayerStyle.storageKey)
    private var playerStyleRaw = EchoPlayerStyle.classic.rawValue
    private var playerStyle: EchoPlayerStyle {
        EchoPlayerStyle(rawValue: playerStyleRaw) ?? .classic
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency)
    private var reduceTransparency
    @State private var dragOffset: CGSize = .zero
    @State private var lastControlTapAt = Date.distantPast

    private var isLoading: Bool { model.isPreparing || model.isBuffering }

    var body: some View {
        if embedded {
            bar
        } else {
            bar
                .padding(.vertical, 2)
                .background(Color(.systemBackground).opacity(reduceTransparency ? 1 : 0.55),
                            in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                .modifier(EchoPlayerGlass())
                .environment(\.echoCoverDim, 0)
                .overlay(alignment: .bottom) {
                    if !inline {
                        MiniProgressLine(clock: model.clock)
                            .padding(.horizontal, 18)
                            .padding(.bottom, 1)
                    }
                }
                .padding(.horizontal, 12)
        }
    }

    private var bar: some View {
        HStack(spacing: 4) {
            Button(action: open) {
                HStack(alignment: .center, spacing: 10) {
                    // 暂停时封面缩到 0.86（和播放页封面一致），
                    // 框尺寸不变，条不跳。
                    Group {
                        if playerStyle.usesVinylCover {
                            // 黑胶：迷你条封面圆形旋转，与播放页同步停转。
                            EchoMiniVinylCover(
                                model: model, track: track,
                                side: inline ? 32 : 38)
                        } else if playerStyle == .immersive {
                            CoverView(model: model, track: track,
                                      cornerRadius: 24)
                                .clipShape(Circle())
                        } else {
                            CoverView(model: model, track: track,
                                      cornerRadius: playerStyle == .minimal
                                          ? 14 : (inline ? 8 : EchoRadius.row))
                        }
                    }
                        .frame(width: inline ? 32 : (embedded ? 38 : 48),
                               height: inline ? 32 : (embedded ? 38 : 48))
                        .overlay {
                            RoundedRectangle(cornerRadius: playerStyle.usesVinylCover || playerStyle == .immersive
                                                ? 24 : (playerStyle == .minimal ? 14 : (inline ? 8 : EchoRadius.row)),
                                             style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.6)
                        }
                        .shadow(color: .black.opacity(inline ? 0.12 : 0.22),
                                radius: inline ? 2 : 5, x: 0, y: inline ? 1 : 2)
                        .scaleEffect(model.isPlaying || isLoading
                                     ? 1 : 0.86)
                        .animation(reduceMotion ? nil
                                   : .spring(response: 0.45,
                                             dampingFraction: 0.72),
                                   value: model.isPlaying)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title)
                            .modifier(EchoSongChange(id: track.id))
                            .font(inline ? .caption.weight(.semibold)
                                         : .system(size: 13,
                                                   weight: .semibold))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity,
                                   alignment: .leading)
                        HStack(spacing: 6) {
                            Text(isLoading ? "加载中…"
                                 : (playerStyle == .minimal
                                    ? "极简播放" : track.artist))
                                .font(inline ? .caption2 : .footnote)
                                .foregroundStyle(.secondary).lineLimit(1)
                            // 沉浸歌词：迷你条带律动频谱，与播放状态联动。
                            if playerStyle == .immersive, !inline {
                                EchoStyleSpectrum(
                                    isPlaying: model.isPlaying,
                                    count: 6)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(EchoMiniDimButtonStyle())
            .accessibilityLabel("\(track.title)，\(track.artist)")
            .accessibilityHint("打开正在播放")
            // 展开/切歌拖动只挂歌名区，播控键不吃手势。
            .simultaneousGesture(DragGesture(minimumDistance: 8)
                .onChanged { value in
                    guard !reduceMotion else { return }
                    dragOffset = CGSize(
                        width: Self.rubberBand(
                            value.translation.width, limit: 56),
                        height: value.translation.height < 0
                            ? Self.rubberBand(
                                value.translation.height, limit: 56)
                            : Self.rubberBand(
                                value.translation.height, limit: 12))
                }
                .onEnded { value in
                    withAnimation(reduceMotion ? nil
                                  : .spring(response: 0.38,
                                            dampingFraction: 0.86)) {
                        dragOffset = .zero
                    }
                    // 上滑 28pt 展开（只认实际位移，播控点按后
                    // 0.4 秒内的拖动是点按回弹，不算展开）；
                    // 横滑 56pt 切歌，不打开任何页面。
                    if !reduceMotion,
                       value.translation.height < -28,
                       abs(value.translation.height)
                           > abs(value.translation.width),
                       Date().timeIntervalSince(lastControlTapAt) > 0.4 {
                        open()
                    } else if value.translation.width < -56,
                              abs(value.translation.width)
                                  > abs(value.translation.height) {
                        Task { await model.next() }
                    } else if value.translation.width > 56,
                              abs(value.translation.width)
                                  > abs(value.translation.height) {
                        Task { await model.previous() }
                    }
                })
            if !inline {
                Button {
                    lastControlTapAt = Date()
                    echoHaptic()
                    Task { await model.previous() }
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(EchoMiniControlButtonStyle())
                .accessibilityLabel("上一首")
            }
            Button {
                lastControlTapAt = Date()
                echoHaptic()
                Task { await model.toggle() }
            } label: {
                Group {
                    if isLoading {
                        ProgressView().progressViewStyle(.circular)
                            .controlSize(.small)
                            .tint(inline ? EchoTheme.accent : Color.white)
                    } else {
                        Image(systemName: model.isPlaying
                              ? "pause.fill" : "play.fill")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(inline ? EchoTheme.accent : Color.white)
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                .frame(width: 36, height: 36)
                .background(inline ? AnyShapeStyle(Color.clear)
                                   : AnyShapeStyle(EchoTheme.accent),
                            in: Circle())
                // 播放中给迷你条播放键一层强调色柔光，和播放页光环呼应。
                .shadow(color: !inline && model.isPlaying
                        ? EchoTheme.accent.opacity(0.55) : .clear,
                        radius: 10, y: 1)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.3),
                           value: model.isPlaying)
                .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(EchoMiniControlButtonStyle())
            .accessibilityLabel(isLoading ? "正在加载"
                                : (model.isPlaying ? "暂停" : "播放"))
            if !inline {
                Button {
                    lastControlTapAt = Date()
                    echoHaptic()
                    Task { await model.next() }
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(EchoMiniControlButtonStyle())
                .accessibilityLabel("下一首")
            }
        }
        .padding(.leading, 12).padding(.trailing, 6)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity)
        .offset(dragOffset)
        .scaleEffect(dragOffset.height < -8 && !reduceMotion
                     ? 1.02 : 1)
        .accessibilityAction(named: Text("下一首")) {
            Task { await model.next() }
        }
        .accessibilityAction(named: Text("上一首")) {
            Task { await model.previous() }
        }
    }

    /// 超限阻力：拖不动时还能动一点，松手弹回。
    private static func rubberBand(_ value: CGFloat,
                                   limit: CGFloat) -> CGFloat {
        guard limit > 0 else { return value }
        let sign: CGFloat = value < 0 ? -1 : 1
        let x = abs(value)
        return sign * limit * x / (x + limit)
    }
}

/// 歌名区按压只变暗不缩放（整行缩放会读成列表在动）。
private struct EchoMiniDimButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16),
                       value: configuration.isPressed)
    }
}

private struct EchoMiniControlButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Circle().fill(Color.primary.opacity(configuration.isPressed ? 0.12 : 0)))
            .scaleEffect(configuration.isPressed && !reduceMotion
                         ? 0.86 : 1)
            .opacity(configuration.isPressed ? 0.62 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16),
                       value: configuration.isPressed)
    }
}

/// iOS 26 accessory 两形态：inline 收起（只播放键），
/// expanded 展开（上一首+播放+下一首）；placement 暂时为空时
/// 沿用上次形态，不闪。
/// 迷你条底边的播放进度发丝线。只让这一小块观察时钟，
/// 秒级刷新不会带动整条迷你栏重算。
@MainActor
private struct MiniProgressLine: View {
    @ObservedObject var clock: PlaybackClock

    var body: some View {
        GeometryReader { geo in
            let fraction = clock.duration > 0
                ? min(max(clock.position / clock.duration, 0), 1) : 0
            let width = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                Capsule()
                    .fill(LinearGradient(colors: [EchoTheme.accent,
                                                  EchoTheme.accent.opacity(0.65)],
                                         startPoint: .leading,
                                         endPoint: .trailing))
                    .frame(width: fraction > 0
                           ? max(width * CGFloat(fraction), 4) : 0)
            }
        }
        .frame(height: 3)
        .animation(.linear(duration: 0.35), value: clock.position)
        .accessibilityHidden(true)
    }
}

@available(iOS 26.0, *)
struct MiniAccessoryContent: View {
    @ObservedObject var model: AppModel
    let track: Track
    var namespace: Namespace.ID?
    let open: () -> Void
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @State private var lastKnownInline: Bool?
    var body: some View {
        MiniPlayerBar(model: model, track: track, embedded: true,
                      inline: placement.map { $0 == .inline }
                          ?? lastKnownInline ?? false,
                      namespace: namespace, open: open)
            .onChange(of: placement.map { $0 == .inline },
                      initial: true) { _, isInline in
                if let isInline { lastKnownInline = isInline }
            }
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
                    .fill(.white.opacity(configuration.isPressed ? 0.14 : 0))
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

/// 控制块尺寸节奏：scale 随控制宽缩放，整块高 280*scale。
private struct ControlMetrics {
    let scale: CGFloat
    init(width: CGFloat) { scale = min(1.0, max(0.92, width / 356)) }
    init(scale: CGFloat) { self.scale = scale }
    var progressHeight: CGFloat { 52 * scale }
    var progressGap: CGFloat { 10 * scale }
    var transportHeight: CGFloat { 64 * scale }
    var transportGap: CGFloat { 18 * scale }
    var volumeHeight: CGFloat { 32 * scale }
    var utilityGap: CGFloat { 8 * scale }
    var utilityHeight: CGFloat { 44 * scale }
    var trackScale: CGFloat = 1
    var trackHeight: CGFloat { 7 * scale * trackScale }
    var slimmed: ControlMetrics {
        var thin = self
        thin.trackScale = 0.7
        return thin
    }
    var totalHeight: CGFloat { 228 * scale }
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
                Capsule().fill(.white.opacity(0.24))
                    .frame(height: dragging ? trackHeight * 2.4 : trackHeight * 1.5)
                Capsule().fill(.white.opacity(dragging ? 1 : 0.72))
                    .frame(width: filled, height: dragging ? trackHeight * 2.4 : trackHeight * 1.5)
                    .opacity(clamped > 0 ? 1 : 0)
            }
            .animation(.spring(response: 0.28, dampingFraction: 0.8), value: dragging)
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
        self._playbackClock = ObservedObject(wrappedValue: model.clock)
        self._lyricsStage = ObservedObject(wrappedValue: model.lyricsStage)
        self.namespace = nil
        self.onClose = nil
        self.onNavigate = nil
    }
    init(model: AppModel, namespace: Namespace.ID?,
         onClose: @escaping () -> Void,
         onNavigate: @escaping (EchoDestination) -> Void) {
        self.model = model
        self._playbackClock = ObservedObject(wrappedValue: model.clock)
        self._lyricsStage = ObservedObject(wrappedValue: model.lyricsStage)
        self.namespace = namespace
        self.onClose = onClose
        self.onNavigate = onNavigate
    }

    private enum Page { case cover, lyrics, queue }
    private enum PanelPage { case lyrics, queue }

    @ObservedObject var model: AppModel
    /// 只播放页观察时钟，进度刷新不拖全 app 重渲染。
    @ObservedObject private var playbackClock: PlaybackClock
    @ObservedObject private var lyricsStage: MelismaLyricsBridge
    /// 歌词占位区（窗口坐标），全屏舞台据此限定歌词渲染/点按区。
    @State private var lyricsFrame: CGRect?
    @State private var lyricsAutoScroll = true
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
    @AppStorage("echonest.player.page") private var pageRaw =
        UserDefaults.standard.bool(forKey: "echonest.player.showsLyrics") ? "lyrics" : "cover"
    @State private var pageBeforeQueue = "cover"
    private var showsLyrics: Bool {
        get { pageRaw == "lyrics" }
        nonmutating set {
            if newValue { pageRaw = "lyrics" } else if pageRaw == "lyrics" { pageRaw = "cover" }
        }
    }
    private var panelPage: PanelPage {
        get { pageRaw == "queue" ? .queue : .lyrics }
        nonmutating set {
            if newValue == .queue {
                if pageRaw != "queue" { pageBeforeQueue = pageRaw }
                pageRaw = "queue"
            } else {
                pageRaw = "lyrics"
            }
        }
    }
    @AppStorage("echonest.player.hideHintShown") private var hideHintShown = false
    @State private var showHideHint = false
    @State private var barHeight: CGFloat = 180
    /// 播放器样式（外观设置一处切换，播放页/迷你条同步，重启保留）。
    @AppStorage(EchoPlayerStyle.storageKey)
    private var playerStyleRaw = EchoPlayerStyle.classic.rawValue
    private var playerStyle: EchoPlayerStyle {
        EchoPlayerStyle(rawValue: playerStyleRaw) ?? .classic
    }
    @State private var lyricsFullscreen = false
    /// 车载模式（大按钮界面）：只用 @State 不持久化，播放页关闭
    /// 即恢复普通界面，不会下次打开还停在车载页找不到出口。
    @State private var carMode = false
    @State private var controlsCollapsed = false
    @State private var controlsGeneration = 0
    @State private var controlsInteractionActive = false
    @State private var autoHidePageActive = false
    @State private var dismissDrag: CGFloat = 0
    @State private var backgroundColors: [Color] = Array(
        repeating: Color(white: 0.22), count: 4)
    @State private var scrubbing: Double?
    @State private var seekHold: Double?
    /// 进度条时间显示：默认已播放，点一下切「剩余时长」，再点切回。
    @State private var showsRemainingTime = false
    @State private var coverDrag: CGFloat = 0
    @State private var coverFlying = false
    @State private var coverBounce: CGFloat = 1
    /// 封面手势方向锁：一旦锁定本手势只做横滑或只做纵向（交给下滑关闭）。
    @State private var coverAxis: EchoGestureAxis = .undecided
    /// 横滑过阈值给过触感没有，回弹/切歌后复位。
    @State private var coverArmed = false
    /// 背景交叉淡入：旧色留在上层淡出，新色在底层。
    @State private var previousBackgroundColors: [Color]?
    @State private var backgroundCrossfade: CGFloat = 1
    @State private var backgroundFadeTask: Task<Void, Never>?
    /// 切歌时控制区淡入（0 → 1）。
    @State private var controlReveal: CGFloat = 1
    /// 「接下来播放」每次最多几行 / 行高（列表行含编辑手柄）。
    private static let upNextRowHeight: CGFloat = 44
    @State private var showAddToPlaylist = false
    @State private var showInfo = false
    @State private var showEdit = false
    @State private var showMatch = false
    @State private var showSleepTimer = false
    @State private var showEQ = false
    @State private var undoToast: (track: Track, index: Int)?
    @State private var toastTask: Task<Void, Never>?
    /// 长按快进/快退（第七轮）：按住上一首/下一首步进，松手一次落定。
    @State private var skipPressActive = false
    @State private var skipPressIsNext = true
    @State private var skipHoldEngaged = false
    @State private var skipPressTask: Task<Void, Never>?
    @State private var holdSeekTarget: Double?
    @State private var holdSeekIsNext = true
    /// 进度拖动：每跨 1 秒一次轻触感（-1 表示当前没在拖）。
    @State private var lastScrubTick = -1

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

    /// 舞台文字是否可见：歌词页（或全屏歌词）且有可渲染文档。
    private func stageShowsLyrics(twoColumn: Bool) -> Bool {
        // 车载模式只留流动背景，歌词文字整层离屏、不吃触摸。
        guard !carMode, lyricsStage.hasDocument else { return false }
        if lyricsFullscreen { return true }
        return twoColumn ? panelPage == .lyrics : compactPage == .lyrics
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

    // MARK: 车载模式

    /// 进入车载：退出全屏歌词（回普通页时不落在全屏歌词里），
    /// 封面/歌词/队列的原选择不动，退出车载原样恢复；
    /// 作废待执行的控制自动隐藏，车载期间不藏任何东西。
    private func enterCarMode() {
        echoHaptic()
        controlsGeneration += 1
        controlsCollapsed = false
        withAnimation(reduceMotion ? nil : echoSmooth(duration: 0.30)) {
            lyricsFullscreen = false
            carMode = true
        }
        setCarScreenAwake(true)
    }

    private func exitCarMode() {
        echoHaptic()
        withAnimation(reduceMotion ? nil : echoSmooth(duration: 0.30)) {
            carMode = false
        }
        setCarScreenAwake(false)
        // 回到歌词页时控制区是展开的，并重新开始自动隐藏计时。
        registerControlsActivity()
    }

    /// 车载时屏幕常亮（开车不方便点屏唤醒）；退出/关播放页恢复。
    private func setCarScreenAwake(_ awake: Bool) {
        #if canImport(UIKit)
        UIApplication.shared.isIdleTimerDisabled = awake
        #endif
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
            if pageRaw == "queue" { pageRaw = pageBeforeQueue } else { panelPage = .queue }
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
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            guard generation == controlsGeneration, !controlsCollapsed else { return }
            if controlsInteractionActive || scrubbing != nil {
                scheduleControlsHide()
                return
            }
            guard autoHidePageActive, hasLyricsLines, model.isPlaying,
                  !voiceOverEnabled else { return }
            controlsCollapsed = true
            if !hideHintShown {
                hideHintShown = true
                showHideHint = true
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                showHideHint = false
            }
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
                            bottomOverlayHeight: CGFloat,
                            isVisible: Bool = true) -> some View {
        LyricsPage(model: model,
                   onClose: closable ? goCover : nil,
                   isFullscreen: fullscreen,
                   isVisible: isVisible,
                   onToggleFullscreen: toggleLyricsFullscreen,
                   controlsVisible: controlsVisible,
                   bottomOverlayHeight: bottomOverlayHeight,
                   onTapBlank: (closable || autoHidePageActive)
                       ? { toggleControlsFromTap() } : nil,
                   onControlsInteract: scheduleControlsHide,
                   autoScroll: $lyricsAutoScroll,
                   onLyricsFrame: { frame in
                       if lyricsFrame != frame { lyricsFrame = frame }
                   },
                   onMatchLyrics: { showMatch = true })
            .modifier(EchoLyricsFrame())
            .id(playerStyleRaw)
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
            // 歌词舞台 frame 校正：占位区上报的 global 坐标可能带
            // 缩放/位移动画残留（黑胶歌词偏左被切就是这么来的）。
            // 单栏强制水平居中；双栏只夹回屏幕内，保留右栏位置。
            let stageLyricsFrame: CGRect? = {
                guard let frame = lyricsFrame,
                      frame.width > 0, frame.height > 0,
                      frame.minY.isFinite, frame.height.isFinite else {
                    return nil
                }
                // 单栏不信任上报的 x/宽：styled 布局下面板是条件
                // 插入的，上报帧可能停留在插入动画/旧样式的坐标
                // （黑胶歌词偏左只露右半，上一版按上报宽居中没
                // 生效就是帧本身不可信）。x/宽按屏幕确定性给：
                // 左右各 16，与 styled 面板同宽，四模式一致；
                // y/高用上报值并夹回屏内。双栏保留右栏上报位置，
                // 只夹回屏内防越界。
                let y = min(max(frame.minY, 0),
                            max(0, geo.size.height - 1))
                let height = min(frame.height,
                                 max(0, geo.size.height - y))
                if twoColumn {
                    let x = min(max(frame.minX, 0),
                                max(0, geo.size.width - 1))
                    let width = min(frame.width,
                                    max(0, geo.size.width - x))
                    return CGRect(x: x, y: y,
                                  width: width, height: height)
                }
                return CGRect(x: 16, y: y,
                              width: max(0, geo.size.width - 32),
                              height: height)
            }()
            let autoHideEligible = !lyricsFullscreen
                && ((!twoColumn && compactPage == .lyrics)
                    || (phoneLandscape && panelPage == .lyrics))
            ZStack(alignment: .top) {
                // 背景锁死屏宽：样式层大尺寸装饰参与布局会撑宽
                // ZStack，舞台居中左移、歌词出屏。
                background
                    .frame(width: geo.size.width,
                           height: geo.size.height)
                    .clipped()
                // 流动封面背景全屏铺满播放页，歌词只在占位区内；
                // 封面/队列页藏文字、背景继续流。占位区触摸穿透到舞台。
                EchoFullscreenStageView(
                    bridge: lyricsStage,
                    lyricsFrame: stageLyricsFrame,
                    showsLyrics: stageShowsLyrics(twoColumn: twoColumn),
                    isFullscreen: lyricsFullscreen,
                    autoScroll: lyricsAutoScroll,
                    isPlaying: model.isPlaying,
                    controlsVisible: !controlsCollapsed,
                    onLineTap: { seekTime in
                        echoSelectionHaptic()
                        Task {
                            await model.seek(
                                to: max(0, seekTime - model.lyricsTimeOffset),
                                cascade: true)
                        }
                        registerControlsActivity()
                    },
                    onUserScroll: { scheduleControlsHide() })
                    .frame(width: geo.size.width,
                           height: geo.size.height)
                    .allowsHitTesting(stageShowsLyrics(twoColumn: twoColumn))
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
                if let target = holdSeekTarget {
                    holdSeekBanner(target, total: model.duration)
                        .frame(maxWidth: .infinity, maxHeight: .infinity,
                               alignment: .center)
                        .allowsHitTesting(false)
                        .transition(.opacity.combined(with: .scale(scale: 0.94)))
                }
                // 车载模式藏抓手：顶部只留「退出车载」大按钮，
                // 不与抓手重叠、也不误触关闭播放页。
                if !carMode {
                    grabber.padding(.top, topInset)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16),
                       value: holdSeekTarget)
            .onDisappear {
                // 关播放页即退出车载并恢复息屏，下次打开是普通界面。
                carMode = false
                setCarScreenAwake(false)
                skipPressTask?.cancel()
                skipPressTask = nil
                toastTask?.cancel()
                toastTask = nil
                backgroundFadeTask?.cancel()
                backgroundFadeTask = nil
            }
            .shadow(color: .black.opacity(dismissDrag > 0 ? 0.35 : 0),
                    radius: 24, y: 8)
            .simultaneousGesture(
                dismissGesture(enabled: !twoColumn && compactPage == .cover
                               && !lyricsFullscreen && !carMode))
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
            // 长按/拖动跨歌一律作废，不把上一首的落点带到下一首。
            skipPressTask?.cancel()
            skipPressTask = nil
            skipPressActive = false
            skipHoldEngaged = false
            holdSeekTarget = nil
            coverAxis = .undecided
            coverArmed = false
            // 切歌后控制区淡入（减少动态效果时直接显示）。
            controlReveal = reduceMotion ? 1 : 0
            withAnimation(.easeOut(duration: reduceMotion ? 0 : 0.36)) {
                controlReveal = 1
            }
            scheduleControlsHide()
        }
        .onChange(of: model.isPlaying) { _ in registerControlsActivity() }
        // 队列索引一变立刻归零，不等起播，避免停在“下下首”。
        .onChange(of: model.queueIndex) { _ in
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                coverDrag = 0
                coverFlying = false
            }
        }
        .environment(\.echoCoverDim, echoCoverDim(for: backgroundColors))
        .overlay(alignment: .bottom) {
            if showHideHint {
                Text("轻点显示控制")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.black.opacity(0.6), in: Capsule())
                    .padding(.bottom, 48)
                    .allowsHitTesting(false)
            }
        }
        // 切到沉浸歌词自动展开歌词页（流动背景+大歌词为主）；
        // 切回其他样式不强制改页，用户当前选择保留。
        .onChange(of: playerStyleRaw) { _, raw in
            // 旧样式的歌词占位帧作废，等新布局重新上报，
            // 免得舞台拿旧坐标渲染（歌词偏左被切）。
            lyricsFrame = nil
            // 直接置状态不带动画：切换瞬间叠动画事务是闪退嫌疑。
            if EchoPlayerStyle(rawValue: raw)?.prefersLyrics == true,
               !carMode {
                panelPage = .lyrics
                showsLyrics = true
            }
        }
        .onAppear {
            if playerStyle.prefersLyrics, !carMode {
                panelPage = .lyrics
                showsLyrics = true
            }
        }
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
            .tint(EchoTheme.accent)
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
            .tint(EchoTheme.accent)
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
        .sheet(isPresented: $showMatch) {
            if let track = model.currentTrack {
                NavigationStack {
                    MatchSongView(model: model, track: track)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("取消") { showMatch = false }
                            }
                        }
                }
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .tint(EchoTheme.accent)
            }
        }
    }

    /// 背景：封面四象限取色渐变垫底，压暗保白字可读。
    /// 流动封面背景在歌词舞台里（同画布渲染），封面页不重复跑一层。
    /// LinearGradient 的 stops 本身不会插值，切歌/取色完成时旧色垫上层淡出，
    /// 新色在底层显出来，两条渐变叠出交叉淡入。
    private var background: some View {
        ZStack {
            if playerStyle == .vinyl {
                // 黑胶：整页深色唱机台面，不用封面取色渐变。
                LinearGradient(colors: [Color(white: 0.16),
                                        Color(white: 0.05),
                                        Color.black],
                               startPoint: .top, endPoint: .bottom)
            } else if playerStyle == .minimal {
                // 极简：封面四象限取色静态渐变（与经典同源，
                // 切歌交叉淡入在下层 previousBackgroundColors）。
                // 不用全屏 blur 封面：每 tick 全屏模糊重画是
                // 闪退嫌疑；静态渐变不随进度重绘。
                backgroundGradient(backgroundColors)
            } else {
                backgroundGradient(backgroundColors)
            }
            if let previous = previousBackgroundColors {
                backgroundGradient(previous)
                    .opacity(Double(1 - backgroundCrossfade))
                    .allowsHitTesting(false)
            }
            // 封面同色系在顶部中央再打一团柔光，像舞台追光。
            RadialGradient(
                colors: [.white.opacity(0.10), .clear],
                center: .top, startRadius: 0, endRadius: 420)
            // 样式层：黑胶细纹/进度光带、极简压暗、沉浸呼吸光晕；
            // 经典为空层，保持现在的样子。
            ZStack {
                EchoStyleBackdrop(style: playerStyle,
                                  colors: backgroundColors,
                                  clock: playbackClock,
                                  isPlaying: model.isPlaying)
                    .id(playerStyleRaw)
                    .transition(.opacity)
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: playerStyleRaw)
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.12), location: 0),
                    .init(color: .black.opacity(0.34), location: 0.52),
                    .init(color: .black.opacity(0.52), location: 1)
                ],
                startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
        .clipped()
    }

    private func backgroundGradient(_ colors: [Color]) -> some View {
        let safe = colors.count == 4
            ? colors : Array(repeating: Color(white: 0.22), count: 4)
        return LinearGradient(
            stops: [
                .init(color: safe[0], location: 0),
                .init(color: safe[1], location: 0.38),
                .init(color: safe[2], location: 0.72),
                .init(color: safe[3], location: 1)
            ],
            startPoint: .topLeading, endPoint: .bottomTrailing)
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
    /// 纵向判定和阻力来自 EchoCoverSwipeSolver（Linux 可测），
    /// 跟手位移超过 260pt 后加阻力，不把页面拖出太大空白。
    private func dismissGesture(enabled: Bool,
                                minimumDistance: CGFloat = 24) -> some Gesture {
        DragGesture(minimumDistance: minimumDistance)
            .onChanged { value in
                guard enabled else { return }
                let dy = value.translation.height
                guard dy > 0, dy > abs(value.translation.width) * 1.4 else { return }
                dismissDrag = CGFloat(EchoCoverSwipeSolver.dismissOffset(dy: Double(dy)))
            }
            .onEnded { value in
                guard enabled, dismissDrag > 0 else { return }
                let dy = Double(value.translation.height)
                let dx = Double(value.translation.width)
                let predicted = Double(value.predictedEndTranslation.height)
                if EchoCoverSwipeSolver.axis(dx: dx, dy: dy) == .vertical,
                   EchoCoverSwipeSolver.shouldDismiss(dy: dy, predictedDy: predicted) {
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
            if carMode {
                carContent(track, size: size, topInset: topInset,
                           bottomInset: bottomInset,
                           leadingInset: leadingInset,
                           trailingInset: trailingInset)
            } else if lyricsFullscreen {
                // 全屏歌词：隐藏封面/进度/播放控制/音量/底栏，
                // 只留歌词与工具栏关闭/退出全屏键。
                VStack(spacing: 0) {
                    Color.clear.frame(height: topInset + 28)
                    lyricsView(fullscreen: true, closable: true,
                               controlsVisible: true, bottomOverlayHeight: 0)
                        .frame(maxWidth: EchoLyricsReadingWidth.max,
                               maxHeight: .infinity)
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
            VStack(spacing: 20) {
                Spacer()
                Text("没有正在播放的歌曲")
                // 队列播完曲目变空时若还在车载模式，必须留出口，
                // 不能只剩一行字无路可退。
                if carMode {
                    carExitButton
                }
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: 车载模式（大按钮：封面/歌名/超大播控/收藏/退出）

    /// 退出车载大按钮（胶囊，高 56，车载页与空曲目页共用）。
    private var carExitButton: some View {
        Button(action: exitCarMode) {
            HStack(spacing: 8) {
                Image(systemName: "xmark")
                    .font(.system(size: 18, weight: .bold))
                Text("退出车载")
                    .font(.title3.weight(.semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 22)
            .frame(minHeight: 56)
            .background(.white.opacity(0.16), in: Capsule())
            .overlay {
                Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 1)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(EchoPressableStyle())
        .accessibilityLabel("退出车载模式，回到普通播放页")
    }

    /// 车载界面：竖屏上下排、横屏封面左/控制右；所有触控目标
    /// ≥52pt，播控直径 72–120pt（按可用宽缩放不溢出），
    /// 盲操作也能点准。不挂封面横滑/
    /// 下滑关闭手势，避免开车误触切歌或关页。
    private func carContent(_ track: Track, size: CGSize,
                            topInset: CGFloat, bottomInset: CGFloat,
                            leadingInset: CGFloat,
                            trailingInset: CGFloat) -> some View {
        let landscape = size.width > size.height
        let sidePadding = max(24, leadingInset, trailingInset)
        // 封面边长：竖屏给标题/进度/播控/收藏留足高度后取剩余，
        // 矮屏也不把播控挤出屏幕；横屏按高度取。
        // 竖屏非封面预算：退出占位64+标题歌手~104+进度~40+播控120
        // +收藏60+间距60+外边距28 ≈ 476，封面取剩余（矮屏保底110，
        // 播控优先不被挤出）；横屏封面按高度取。
        let coverSide: CGFloat = landscape
            ? max(140, min(size.height - topInset - bottomInset - 48,
                           size.width * 0.38, 360))
            : max(110, min(size.width - sidePadding * 2,
                           size.height - topInset - bottomInset - 476,
                           340))
        // 播控直径按可用宽算：竖屏整宽、横屏右栏宽，
        // 375pt 窄屏上 92+120+92+间距会溢出，必须缩放。
        let transportAvail = landscape
            ? max(220, size.width - sidePadding * 2 - coverSide - 32)
            : size.width - sidePadding * 2
        let playDiameter = min(landscape ? 88 : 120,
                               transportAvail * 0.36)
        let skipDiameter = min(landscape ? 72 : 92,
                               max(56, (transportAvail - 32
                                        - playDiameter) / 2))
        return ZStack(alignment: .topTrailing) {
            Group {
                if landscape {
                    HStack(alignment: .center, spacing: 32) {
                        carCover(track, side: coverSide)
                        VStack(spacing: 8) {
                            carMetadata(track, alignment: .leading,
                                        compact: true)
                            carProgress
                            carTransport(playDiameter: playDiameter,
                                         skipDiameter: skipDiameter)
                            carFavoriteButton(track, minHeight: 52)
                        }
                        .frame(maxWidth: .infinity)
                        // 右上退出按钮占位，标题不钻到按钮底下。
                        .padding(.top, 56)
                    }
                } else {
                    VStack(spacing: 12) {
                        carCover(track, side: coverSide)
                            .padding(.top, 64)
                        carMetadata(track, alignment: .center,
                                    compact: false)
                        carProgress
                        Spacer(minLength: 4)
                        carTransport(playDiameter: playDiameter,
                                     skipDiameter: skipDiameter)
                        carFavoriteButton(track, minHeight: 60)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.top, topInset + 12)
            .padding(.bottom, bottomInset + 16)
            .padding(.horizontal, sidePadding)
            carExitButton
                .padding(.top, topInset + 12)
                .padding(.trailing, sidePadding)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .transition(.opacity)
    }

    private func carCover(_ track: Track, side: CGFloat) -> some View {
        CoverView(model: model, track: track, cornerRadius: 20)
            .frame(width: side, height: side)
            .shadow(color: .black.opacity(model.isPlaying ? 0.38 : 0.2),
                    radius: 28, y: 14)
            .accessibilityHidden(true)
    }

    private func carMetadata(_ track: Track,
                             alignment: HorizontalAlignment,
                             compact: Bool) -> some View {
        VStack(alignment: alignment, spacing: 6) {
            Text(track.title)
                .modifier(EchoSongChange(id: track.id))
                .font(.system(size: compact ? 26 : 32, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
                .multilineTextAlignment(alignment == .center
                                        ? .center : .leading)
            Text(track.artist)
                .font(.system(size: compact ? 18 : 20, weight: .medium))
                .foregroundStyle(.white.opacity(0.68))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .multilineTextAlignment(alignment == .center
                                        ? .center : .leading)
        }
        .frame(maxWidth: .infinity,
               alignment: alignment == .center ? .center : .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(track.title)，\(track.artist)")
    }

    /// 只读进度（车载不拖进度，避免分心）：粗条 + 已播/总时长，
    /// 时长未知时只显已播、条不画占比。
    private var carProgress: some View {
        let shown = EchoPlayerStatus.progressModel(
            position: model.position, duration: model.duration)
        return VStack(spacing: 8) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.22))
                    if shown.canScrub {
                        Capsule().fill(.white)
                            .frame(width: geo.size.width
                                   * CGFloat(min(max(shown.fraction, 0), 1)))
                    }
                }
            }
            .frame(height: 8)
            HStack {
                Text(clock(model.position))
                Spacer()
                Text(shown.canScrub ? clock(model.duration) : "--:--")
            }
            .font(.title3.weight(.semibold).monospacedDigit())
            .foregroundStyle(.white.opacity(0.75))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("播放进度")
        .accessibilityValue(EchoPlayerStatus.progressAccessibilityValue(
            position: model.position, duration: model.duration))
    }

    /// 超大播控：上一首/播放暂停/下一首整圆可点；无上一首/下一首
    /// 时对应键禁用变淡（与普通页 hasPrevious/hasNext 同口径）。
    private func carTransport(playDiameter: CGFloat,
                              skipDiameter: CGFloat) -> some View {
        HStack(spacing: 16) {
            carSkipButton(isNext: false, diameter: skipDiameter)
            Button {
                echoHaptic()
                Task { await model.toggle() }
            } label: {
                ZStack {
                    Circle().fill(.white)
                    if model.isPreparing || model.isBuffering {
                        ProgressView()
                            .controlSize(.large)
                            .tint(.black)
                    } else {
                        Image(systemName: model.isPlaying
                              ? "pause.fill" : "play.fill").contentTransition(.symbolEffect(.replace))
                            .font(.system(size: playDiameter * 0.42,
                                          weight: .bold))
                            .foregroundStyle(.black)
                            // play 三角视觉重心偏左，右移一点居中。
                            .offset(x: model.isPlaying ? 0 : 4)
                    }
                }
                .frame(width: playDiameter, height: playDiameter)
                .contentShape(Circle())
            }
            .buttonStyle(EchoPressableStyle())
            .disabled(model.isPreparing || model.isBuffering)
            .accessibilityLabel(model.isPreparing || model.isBuffering
                                ? "正在加载"
                                : (model.isPlaying ? "暂停" : "播放"))
            carSkipButton(isNext: true, diameter: skipDiameter)
        }
    }

    private func carSkipButton(isNext: Bool,
                               diameter: CGFloat) -> some View {
        let enabled = isNext ? model.hasNext : model.hasPrevious
        return Button {
            performSkip(isNext: isNext)
        } label: {
            Image(systemName: isNext
                  ? "forward.fill" : "backward.fill")
                .font(.system(size: diameter * 0.4, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: diameter, height: diameter)
                .background(.white.opacity(0.16), in: Circle())
                .overlay {
                    Circle().strokeBorder(.white.opacity(0.2),
                                          lineWidth: 1)
                }
                .contentShape(Circle())
        }
        .buttonStyle(EchoPressableStyle())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .accessibilityLabel(isNext ? "下一首" : "上一首")
    }

    /// 大收藏键：整条胶囊可点，状态与普通页星标同一数据源。
    private func carFavoriteButton(_ track: Track,
                                   minHeight: CGFloat) -> some View {
        let favorite = model.isFavorite(track)
        return Button {
            echoHaptic()
            model.toggleFavorite(track)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: favorite ? "star.fill" : "star")
                    .font(.system(size: 26, weight: .semibold))
                Text(favorite ? "已收藏" : "收藏")
                    .font(.title2.weight(.semibold))
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: minHeight)
            .background(.white.opacity(favorite ? 0.28 : 0.14),
                        in: Capsule())
            .overlay {
                Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 1)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(EchoPressableStyle())
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2),
                   value: favorite)
        .accessibilityLabel(favorite ? "取消收藏" : "收藏")
        .accessibilityAddTraits(favorite ? [.isSelected] : [])
    }

    // MARK: 紧凑单栏（手机竖屏）

    // 类型擦除截断：styled 布局 opaque 类型嵌套过深，运行时解码
    // 类型元数据递归爆栈（build94 EXC_BAD_ACCESS stack guard，
    // 堆栈 swift Demangle decodeMangledType/decodeGenericArgs）。
    // AnyView 在此截断泛型链，布局与功能不变。
    private func compactContent(_ track: Track, size: CGSize,
                                topInset: CGFloat, bottomInset: CGFloat) -> AnyView {
        if playerStyle == .classic {
            return AnyView(classicCompactContent(
                track, size: size, topInset: topInset,
                bottomInset: bottomInset))
        }
        return styledCompactContent(track, size: size, topInset: topInset,
                                    bottomInset: bottomInset)
    }

    private func classicCompactContent(_ track: Track, size: CGSize,
                                       topInset: CGFloat,
                                       bottomInset: CGFloat) -> some View {
        let contentWidth = max(0, size.width - 48)
        let controlsWidth = max(0, min(size.width - 64, 420))
        let metrics = ControlMetrics(width: controlsWidth)
        let topPad = topInset + 34
        let bottomPad = bottomInset + 8
        let availableHeight = max(0, size.height - topPad - bottomPad)
        let page = compactPage
        // 「接下来播放」条：矮屏最多 2 行、高屏最多 3 行，按剩余高度算行数，
        // 封面相应让出条高，不把控制区挤出屏幕。
        // 封面页只放封面与标题；待播内容在队列页。
        let stripRows = 0
        let stripHeight = stripRows > 0
            ? 26 + CGFloat(stripRows) * Self.upNextRowHeight : 0
        let coverSide = max(0, min(contentWidth,
                                   availableHeight - metrics.totalHeight
                                       - headerHeight - 32 - stripHeight))
        return ZStack(alignment: .bottom) {
            if page == .cover, let album = track.album, !album.isEmpty {
                VStack(spacing: 2) {
                    Text("专辑").font(.caption2.weight(.semibold)).foregroundStyle(.white.opacity(0.55))
                    Text(album).font(.footnote.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                }
                .padding(.horizontal, 48)
                .padding(.top, topInset + 4)
                .frame(maxHeight: .infinity, alignment: .top)
                .allowsHitTesting(false)
            }
            // 歌词/队列面板列（封面页时歌词留在封面后，不重建）。
            VStack(spacing: 8) {
                topHeader(track, width: controlsWidth,
                          coverSide: playerStyle == .immersive ? 44 : 56)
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
                      closable: true,
                      isVisible: page != .cover)
                    // 面板与头部/控制区同宽对齐（contentWidth 比
                    // controlsWidth 每边多 8）。
                    .padding(.horizontal,
                             max(0, (contentWidth - controlsWidth) / 2))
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
                if let message = model.playbackErrorMessage {
                    PlaybackErrorBanner(model: model, message: message)
                        .padding(.top, EchoSpace.s)
                        .padding(.horizontal, EchoSpace.m)
                }
                header(track, width: controlsWidth)
                    .padding(.top, 20)
                    .padding(.bottom, stripRows > 0 ? 6 : 12)
                if stripRows > 0 {
                    upNextStrip(rowCount: stripRows, width: controlsWidth)
                        .padding(.bottom, 6)
                }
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
                             overLyrics: page == .lyrics,
                             lyricsSelected: page == .lyrics,
                             queueSelected: page == .queue,
                             onLyrics: toggleLyricsCompact,
                             onQueue: toggleQueueCompact)
                .opacity(controlReveal)
        }
        .frame(width: contentWidth, height: availableHeight)
        .padding(.top, topPad)
        .padding(.bottom, bottomPad)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }


    // MARK: 三样式独立布局（一眼分清，不只是换背景）
    // 经典走 classicCompactContent/classicWideContent 原样不动。

    /// 唱机风圆钮播控：金属圆钮，播放键最大。
    private func knobTransport(width: CGFloat) -> AnyView {
        let unit = min(width / 3, 120)
        return AnyView(HStack(spacing: 0) {
            skipControl(isNext: false, width: unit, height: 72,
                        glyphScale: 1.3)
            ZStack {
                if model.isPreparing || model.isBuffering {
                    ProgressView().tint(.white).controlSize(.large)
                } else {
                    EchoPlayPauseButton(
                        isPlaying: model.isPlaying, hitSize: 76,
                        symbolSize: 52, tintWhite: true) {
                        echoHaptic()
                        Task { await model.toggle() }
                    }
                }
            }
            .frame(width: unit, height: 80)
            skipControl(isNext: true, width: unit, height: 72,
                        glyphScale: 1.3)
        }
        .frame(width: width))
    }

    /// 悬浮玻璃胶囊控制（沉浸）：进度 + 播控 + 歌词/队列。
    private func floatingCapsule(track: Track, width: CGFloat,
                                 metrics: ControlMetrics,
                                 lyricsSelected: Bool,
                                 queueSelected: Bool,
                                 onLyrics: @escaping () -> Void,
                                 onQueue: @escaping () -> Void) -> AnyView {
        AnyView(VStack(spacing: 2) {
            progress(metrics: metrics)
            transport(width: width - 32, height: 58)
            HStack(spacing: 28) {
                bottomButton("quote.bubble", "歌词",
                             selected: lyricsSelected, action: onLyrics)
                bottomButton("list.bullet", "待播清单",
                             selected: queueSelected, action: onQueue)
                moreMenu(track)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 10).padding(.bottom, 8)
        .frame(width: width)
        .modifier(EchoPlayerControlsScrim())
        .environment(\.colorScheme, .dark))
    }

    private func vinylCoverPage(_ track: Track, size: CGSize,
                              topInset: CGFloat, bottomInset: CGFloat) -> AnyView {
        let controlsWidth = max(0, min(size.width - 48, 440))
        let metrics = ControlMetrics(width: controlsWidth)
        // 黑胶：唱片直接落在取色背景上，标题靠左。
        let disc = max(110, min(size.width - 40, size.height - topInset - bottomInset - 340, 460))
        return AnyView(
                VStack(spacing: 14) {
                    Spacer(minLength: 0)
                    EchoVinylCover(model: model, track: track, side: disc, isCurrent: true)
                        .onTapGesture { openLyrics() }
                    Spacer(minLength: 0)
                    header(track, width: controlsWidth)
                    if let message = model.playbackErrorMessage {
                        PlaybackErrorBanner(model: model, message: message)
                    }
                    progress(metrics: metrics)
                        .frame(width: controlsWidth)
                    knobTransport(width: controlsWidth)
                    bottomBar(width: controlsWidth, lyricsSelected: false, queueSelected: false,
                              onLyrics: toggleLyricsCompact, onQueue: toggleQueueCompact)
                        .frame(height: 44)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.top, topInset + 30)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .padding(.bottom, bottomInset + 10)
        )
    }

    private func minimalCoverPage(_ track: Track, size: CGSize,
                                  topInset: CGFloat, bottomInset: CGFloat) -> AnyView {
        // 极简：居中小方封面、居中文字、细进度条，大面积留白。
        let controlsWidth = max(0, min(size.width - 80, 360))
        let art = max(120, min(controlsWidth, size.height - topInset - bottomInset - 390))
        return AnyView(
            VStack(spacing: 0) {
                Spacer(minLength: 8)
                CoverView(model: model, track: track, cornerRadius: 8)
                    .frame(width: art, height: art)
                    .shadow(color: .black.opacity(0.3), radius: 30, y: 18)
                    .scaleEffect(model.isPlaying || reduceMotion ? 1 : 0.9)
                    .animation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.8),
                               value: model.isPlaying)
                    .onTapGesture { openLyrics() }
                    .accessibilityLabel("打开歌词")
                    .accessibilityAddTraits(.isButton)
                Spacer(minLength: 20)
                centeredTitle(track)
                    .frame(width: controlsWidth)
                if let message = model.playbackErrorMessage {
                    PlaybackErrorBanner(model: model, message: message)
                }
                progress(metrics: ControlMetrics(width: controlsWidth).slimmed)
                    .frame(width: controlsWidth)
                    .padding(.top, 20)
                smallTransport(width: min(controlsWidth, 270), playSize: 38)
                    .padding(.top, 14)
                Spacer(minLength: 12)
                bottomBar(width: controlsWidth, lyricsSelected: false, queueSelected: false,
                          onLyrics: toggleLyricsCompact, onQueue: toggleQueueCompact)
                    .frame(height: 44)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.top, topInset + 34)
            .padding(.bottom, bottomInset + 10)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        )
    }

    private func immersiveCoverPage(_ track: Track, size: CGSize,
                                    topInset: CGFloat, bottomInset: CGFloat) -> AnyView {
        // 沉浸：封面铺满整屏，文字和控件直接叠在画面下部。
        let controlsWidth = max(0, min(size.width - 48, 440))
        return AnyView(
            ZStack(alignment: .bottom) {
                CoverView(model: model, track: track, cornerRadius: 0, maxPixel: 1200)
                    .frame(width: size.width, height: size.height)
                    .clipped()
                    .opacity(model.isPlaying ? 1 : 0.72)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: model.isPlaying)
                    .onTapGesture { openLyrics() }
                    .accessibilityLabel("打开歌词")
                    .accessibilityAddTraits(.isButton)
                LinearGradient(stops: [.init(color: .clear, location: 0.30),
                                       .init(color: .black.opacity(0.55), location: 0.62),
                                       .init(color: .black.opacity(0.9), location: 1)],
                               startPoint: .top, endPoint: .bottom)
                    .allowsHitTesting(false)
                VStack(alignment: .leading, spacing: 10) {
                    Text(track.title)
                        .font(.system(.largeTitle, weight: .heavy))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .minimumScaleFactor(0.6)
                    HStack(spacing: 14) {
                        artistButton(track)
                        Spacer(minLength: 0)
                        FavoriteStarButton(model: model, track: track)
                        moreMenu(track)
                    }
                    .foregroundStyle(.white)
                    if let message = model.playbackErrorMessage {
                        PlaybackErrorBanner(model: model, message: message)
                    }
                    progress(metrics: ControlMetrics(width: controlsWidth).slimmed)
                        .frame(width: controlsWidth)
                    smallTransport(width: controlsWidth, playSize: 46)
                    bottomBar(width: controlsWidth, lyricsSelected: false, queueSelected: false,
                              onLyrics: toggleLyricsCompact, onQueue: toggleQueueCompact)
                        .frame(height: 44)
                }
                .frame(width: controlsWidth)
                .padding(.bottom, bottomInset + 10)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            }
            .frame(width: size.width, height: size.height)
        )
    }

    private func artistButton(_ track: Track) -> some View {
        Button {
            Task {
                let artist = await model.resolveArtist(for: track)
                onNavigate?(.artist(artist))
            }
        } label: {
            Text(track.artist)
                .font(.title3.weight(.medium))
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
                .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("打开歌手页：\(track.artist)")
    }

    private func centeredTitle(_ track: Track) -> some View {
        VStack(spacing: 0) {
            Text(track.title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
            HStack(spacing: 4) {
                FavoriteStarButton(model: model, track: track)
                artistButton(track)
                moreMenu(track)
            }
            .foregroundStyle(.white)
        }
    }

    private func smallTransport(width: CGFloat, playSize: CGFloat) -> some View {
        let unit = width / 3
        return HStack(spacing: 0) {
            skipControl(isNext: false, width: unit, height: 60, glyphScale: 0.95)
            ZStack {
                if model.isPreparing || model.isBuffering {
                    ProgressView().tint(.white)
                } else {
                    EchoPlayPauseButton(isPlaying: model.isPlaying, hitSize: 60,
                                        symbolSize: playSize, tintWhite: true) {
                        echoHaptic()
                        Task { await model.toggle() }
                    }
                }
            }
            .frame(width: unit, height: 60)
            .accessibilityLabel(model.isPlaying ? "暂停" : "播放")
            skipControl(isNext: true, width: unit, height: 60, glyphScale: 0.95)
        }
        .frame(width: width)
    }

    /// 歌词页与队列页顶部：三种样式各自的标题排法。
    private func compactHeader(_ track: Track, width: CGFloat) -> AnyView {
        if playerStyle == .minimal {
            return AnyView(
                VStack(spacing: 2) {
                    Text(track.title).font(.headline).foregroundStyle(.white).lineLimit(1)
                    Text(track.artist).font(.subheadline).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                }
                .frame(width: width)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                .onTapGesture { goCover() }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("回到封面")
                .accessibilityAddTraits(.isButton))
        }
        let side: CGFloat = playerStyle == .immersive ? 56 : 42
        let radius: CGFloat = playerStyle == .immersive ? 10 : side / 2
        return AnyView(
            HStack(spacing: 12) {
                CoverView(model: model, track: track, cornerRadius: radius)
                    .frame(width: side, height: side)
                    .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                    .onTapGesture { goCover() }
                    .accessibilityLabel("回到封面")
                    .accessibilityAddTraits(.isButton)
                metadataColumn(track)
                FavoriteStarButton(model: model, track: track)
                moreMenu(track)
            }
            .frame(width: width))
    }

    /// 歌词页与队列页底部：黑胶沿用悬浮胶囊，极简和沉浸直接落在背景上。
    private func compactControls(_ track: Track, width: CGFloat, metrics: ControlMetrics,
                                 page: Page) -> AnyView {
        if playerStyle == .vinyl {
            return AnyView(floatingCapsule(track: track, width: width, metrics: metrics,
                                           lyricsSelected: page == .lyrics,
                                           queueSelected: page == .queue,
                                           onLyrics: toggleLyricsCompact,
                                           onQueue: toggleQueueCompact))
        }
        return AnyView(
            VStack(spacing: 6) {
                progress(metrics: metrics.slimmed)
                    .frame(width: width)
                smallTransport(width: min(width, 300), playSize: 34)
                bottomBar(width: width, lyricsSelected: page == .lyrics, queueSelected: page == .queue,
                          onLyrics: toggleLyricsCompact, onQueue: toggleQueueCompact)
                    .frame(height: 44)
            }
            .frame(width: width))
    }

    private func styledCompactContent(_ track: Track, size: CGSize,
                                      topInset: CGFloat,
                                      bottomInset: CGFloat) -> AnyView {
        let width = max(0, min(size.width - 32, 520))
        let controlsWidth = max(0, min(size.width - 48, 440))
        let metrics = ControlMetrics(width: controlsWidth)
        let page = compactPage
        let availH = max(0, size.height - topInset - bottomInset - 42)
        return AnyView(ZStack(alignment: .bottom) {
            if page != .cover {
                // 歌词/队列：顶部小圆封面（沉浸）/小封面 + 面板占满，
                // 控制悬浮底部，不再是经典的整列控制块。
                VStack(spacing: 8) {
                    compactHeader(track, width: controlsWidth)
                    panel(track, page: page == .queue ? .queue : .lyrics,
                          controlsVisible: !controlsCollapsed,
                          bottomOverlayHeight: barHeight + bottomInset + 24,
                          closable: true, isVisible: true)
                        .frame(width: width)
                        .padding(.bottom, controlsCollapsed ? bottomInset + 16 : barHeight + bottomInset + 14)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity,
                       alignment: .top)
                .padding(.top, topInset + 34)
                // 底部渐变遮罩：歌词滚到胶囊上方先淡出，不穿胶囊。
                LinearGradient(
                    colors: [.clear, .black.opacity(0.45)],
                    startPoint: .top, endPoint: .bottom)
                    .frame(maxWidth: .infinity)
                    .frame(height: 280)
                    .allowsHitTesting(false)
                    .opacity(controlsCollapsed ? 0 : 1)
                    .animation(.easeInOut(duration: 0.24),
                               value: controlsCollapsed)
                compactControls(track, width: controlsWidth, metrics: metrics, page: page)
                    .background(GeometryReader { bar in
                        Color.clear.preference(key: EchoBarHeightKey.self, value: bar.size.height)
                    })
                    .onPreferenceChange(EchoBarHeightKey.self) { height in
                        if height > 0 { barHeight = height }
                    }
                    .padding(.bottom, bottomInset + 10)
                    .opacity(controlsCollapsed ? 0 : 1)
                    .allowsHitTesting(!controlsCollapsed)
            } else if playerStyle == .vinyl {
                vinylCoverPage(track, size: size, topInset: topInset, bottomInset: bottomInset)
            } else if playerStyle == .minimal {
                minimalCoverPage(track, size: size, topInset: topInset, bottomInset: bottomInset)
            } else {
                immersiveCoverPage(track, size: size, topInset: topInset, bottomInset: bottomInset)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .opacity(controlReveal))
    }

    /// 横屏左栏：封面按剩余高度缩放，高度太小就让位给播控。
    private func wideColumn(_ track: Track, width: CGFloat, height: CGFloat,
                            controlsWidth: CGFloat, metrics: ControlMetrics) -> AnyView {
        if playerStyle == .minimal {
            return minimalWideColumn(track, width: width, height: height)
        }
        if playerStyle == .immersive {
            return immersiveWideColumn(track, width: width, height: height)
        }
        let art = max(0, min(width, height - 290, 460))
        let alignment: HorizontalAlignment = playerStyle == .immersive ? .leading : .center
        return AnyView(
            VStack(alignment: alignment, spacing: 10) {
                Spacer(minLength: 0)
                if art >= 64 {
                    wideArt(track, side: art)
                }
                Spacer(minLength: 0)
                header(track, width: controlsWidth)
                progress(metrics: metrics)
                    .frame(width: controlsWidth)
                knobTransport(width: controlsWidth)
                bottomBar(width: controlsWidth,
                          lyricsSelected: panelPage == .lyrics,
                          queueSelected: panelPage == .queue,
                          onLyrics: { selectPanelWide(.lyrics) },
                          onQueue: { selectPanelWide(panelPage == .queue ? .lyrics : .queue) })
                    .frame(height: 44)
            }
            .frame(width: width, height: height)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        )
    }

    /// 极简横屏：小方封面、居中文字、细进度条。
    private func minimalWideColumn(_ track: Track, width: CGFloat, height: CGFloat) -> AnyView {
        let barWidth = min(width, 340)
        let art = max(0, min(barWidth * 0.8, height - 300))
        return AnyView(
            VStack(spacing: 8) {
                Spacer(minLength: 0)
                if art >= 64 {
                    CoverView(model: model, track: track, cornerRadius: 8)
                        .frame(width: art, height: art)
                        .shadow(color: .black.opacity(0.3), radius: 24, y: 14)
                }
                Spacer(minLength: 0)
                centeredTitle(track)
                    .frame(width: barWidth)
                progress(metrics: ControlMetrics(width: barWidth).slimmed)
                    .frame(width: barWidth)
                smallTransport(width: min(barWidth, 270), playSize: 36)
                bottomBar(width: barWidth,
                          lyricsSelected: panelPage == .lyrics,
                          queueSelected: panelPage == .queue,
                          onLyrics: { selectPanelWide(.lyrics) },
                          onQueue: { selectPanelWide(panelPage == .queue ? .lyrics : .queue) })
                    .frame(height: 44)
            }
            .frame(width: width, height: height)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        )
    }

    /// 沉浸横屏：左栏整块铺封面，超大歌名和控件叠在下部。
    private func immersiveWideColumn(_ track: Track, width: CGFloat, height: CGFloat) -> AnyView {
        let barWidth = max(0, width - 32)
        return AnyView(
            ZStack(alignment: .bottom) {
                CoverView(model: model, track: track, cornerRadius: 24, maxPixel: 1200)
                    .frame(width: width, height: height)
                    .opacity(model.isPlaying ? 1 : 0.72)
                LinearGradient(colors: [.clear, .black.opacity(0.9)],
                               startPoint: .top, endPoint: .bottom)
                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .allowsHitTesting(false)
                VStack(alignment: .leading, spacing: 4) {
                    Text(track.title)
                        .font(.system(.title, weight: .heavy))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .minimumScaleFactor(0.6)
                    HStack(spacing: 10) {
                        artistButton(track)
                        Spacer(minLength: 0)
                        FavoriteStarButton(model: model, track: track)
                        moreMenu(track)
                    }
                    .foregroundStyle(.white)
                    progress(metrics: ControlMetrics(width: barWidth).slimmed)
                        .frame(width: barWidth)
                    smallTransport(width: barWidth, playSize: 38)
                    bottomBar(width: barWidth,
                              lyricsSelected: panelPage == .lyrics,
                              queueSelected: panelPage == .queue,
                              onLyrics: { selectPanelWide(.lyrics) },
                              onQueue: { selectPanelWide(panelPage == .queue ? .lyrics : .queue) })
                        .frame(height: 44)
                }
                .frame(width: barWidth)
                .padding(.bottom, 10)
            }
            .frame(width: width, height: height)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        )
    }

    private func wideArt(_ track: Track, side: CGFloat) -> AnyView {
        switch playerStyle {
        case .vinyl:
            return AnyView(EchoVinylCover(model: model, track: track, side: side, isCurrent: true))
        default:
            let radius: CGFloat = playerStyle == .minimal ? 4 : (playerStyle == .immersive ? 24 : 12)
            return AnyView(
                CoverView(model: model, track: track, cornerRadius: radius)
                    .frame(width: side, height: side)
                    .shadow(color: .black.opacity(playerStyle == .minimal ? 0 : 0.4), radius: 24, y: 14)
                    .scaleEffect(model.isPlaying || reduceMotion ? 1 : 0.88)
                    .animation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.75),
                               value: model.isPlaying))
        }
    }

    private func styledWideContent(_ track: Track, size: CGSize,
                                   topInset: CGFloat, bottomInset: CGFloat,
                                   leadingInset: CGFloat,
                                   trailingInset: CGFloat) -> AnyView {
        let layout = EchoAdaptiveLayout(size: size)
        let phoneLandscape = size.height < 430
        let gutter: CGFloat = phoneLandscape ? 24 : layout.playerColumnGutter
        let leading = max(leadingInset, phoneLandscape ? 20 : layout.pagePadding)
        let trailing = max(trailingInset, phoneLandscape ? 20 : layout.pagePadding)
        let topPad = topInset + (phoneLandscape ? 12 : 34)
        let bottomPad = bottomInset + 10
        let availH = max(0, size.height - topPad - bottomPad)
        let contentWidth = max(0, size.width - leading - trailing)
        // 沉浸左栏收窄让歌词占大头；黑胶/极简左右近半。
        let leftWidth = playerStyle == .immersive
            ? min(340, contentWidth * 0.34)
            : min(layout.playerLeftColumnMaxWidth, contentWidth * 0.48)
        let rightWidth = max(0, contentWidth - gutter - leftWidth)
        let controlsWidth = min(leftWidth, 440)
        let metrics = ControlMetrics(width: controlsWidth)
        return AnyView(HStack(alignment: .top, spacing: gutter) {
            wideColumn(track, width: leftWidth, height: availH,
                       controlsWidth: controlsWidth, metrics: metrics)
            panel(track, page: panelPage, controlsVisible: true,
                  bottomOverlayHeight: 0, closable: false)
                .frame(maxWidth: 640)
                .frame(width: rightWidth, height: availH)
        }
        .padding(.top, topPad).padding(.bottom, bottomPad)
        .padding(.leading, leading).padding(.trailing, trailing)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .opacity(controlReveal))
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
                             trailingInset: CGFloat) -> AnyView {
        if playerStyle == .classic {
            return AnyView(classicWideContent(
                track, size: size, topInset: topInset,
                bottomInset: bottomInset,
                leadingInset: leadingInset,
                trailingInset: trailingInset))
        }
        return styledWideContent(track, size: size, topInset: topInset,
                                 bottomInset: bottomInset,
                                 leadingInset: leadingInset,
                                 trailingInset: trailingInset)
    }

    private func classicWideContent(_ track: Track, size: CGSize,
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
            ? max(0, min(leftWidth, availableHeight - headerHeight - 14))
            : max(0, min(leftWidth, 520,
                         availableHeight - metrics.totalHeight
                             - headerHeight - 32))
        return HStack(alignment: .top, spacing: gutter) {
            // 左栏：封面 + 歌名行（大屏再加整套控制）。
            VStack(spacing: 0) {
                coverPager(track, side: coverSide, compact: false)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if let message = model.playbackErrorMessage {
                    PlaybackErrorBanner(model: model, message: message)
                        .padding(.top, EchoSpace.s)
                        .padding(.horizontal, EchoSpace.m)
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
                        .opacity(controlReveal)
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
                    .frame(maxWidth: 640)
                    .padding(.bottom, phoneLandscape && panelPage == .queue
                             ? metrics.totalHeight : 0)
                    .frame(width: rightWidth, height: availableHeight)
                if phoneLandscape {
                    playbackControls(width: controlsWidth, metrics: metrics,
                                     collapsible: panelPage == .lyrics,
                                     overLyrics: panelPage == .lyrics,
                                     lyricsSelected: panelPage == .lyrics,
                                     queueSelected: panelPage == .queue,
                                     onLyrics: { selectPanelWide(.lyrics) },
                                     onQueue: {
                                         selectPanelWide(panelPage == .queue
                                                         ? .lyrics : .queue)
                                     })
                        .opacity(controlReveal)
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
    private func panel(_ track: Track, page: PanelPage,
                       controlsVisible: Bool, bottomOverlayHeight: CGFloat,
                       closable: Bool, isVisible: Bool = true) -> AnyView {
        AnyView(ZStack {
            if page == .queue {
                queuePage.transition(.opacity)
            } else {
                lyricsView(fullscreen: false, closable: closable,
                           controlsVisible: controlsVisible,
                           bottomOverlayHeight: bottomOverlayHeight,
                           isVisible: isVisible)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: page))
    }

    // MARK: 封面三页预览横滑

    private var previousTrack: Track? { model.historyTrack }
    private var nextTrack: Track? { model.upcomingTrack }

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
                // 封面本体直接画在 pager 里居中，不走测框覆盖层定位
                // （preference 框与 overlay 坐标系对不齐，刚进播放页
                // 封面会偏左半截）。
                let radius: CGFloat = playerStyle == .classic ? 18 : playerStyle == .minimal
                    ? 24 : (compact
                        ? 12 : min(18, max(6, side * 18 / 340)))
                let pausedScale: CGFloat = isCurrent && !model.isPlaying
                    ? (compact ? 0.74 : 0.95) : 1
                Group {
                    if playerStyle.usesVinylCover {
                        // 黑胶：圆形唱片旋转，暂停停在当前角度；
                        // 前后预览页不转（isCurrent 才转）。
                        EchoVinylCover(model: model, track: track,
                                       side: side, isCurrent: isCurrent)
                    } else {
                        CoverView(model: model, track: track,
                                  cornerRadius: radius)
                            .overlay {
                                RoundedRectangle(cornerRadius: radius, style: .continuous)
                                    .strokeBorder(.white.opacity(0.16), lineWidth: 0.8)
                            }
                    }
                }
                .frame(width: side, height: side)
                    .shadow(color: .black.opacity(playerStyle == .classic && isCurrent && model.isPlaying ? 0.45 : 0),
                            radius: playerStyle == .classic ? 44 : 0,
                            y: playerStyle == .classic ? 28 : 0)
                    .scaleEffect(pausedScale
                                 * (compact && isCurrent ? coverBounce : 1))
                    .shadow(color: .black.opacity(
                                compact && isCurrent
                                    ? (model.isPlaying ? 0.34 : 0.18)
                                    : (compact ? 0.18 : 0.45)),
                            radius: compact && isCurrent
                                ? (model.isPlaying ? 26 : 14)
                                : (compact ? 14 : 36),
                            y: compact && isCurrent
                                ? (model.isPlaying ? 15 : 8)
                                : (compact ? 8 : 18))
                    .animation(reduceMotion ? nil : echoSmooth(duration: 0.48),
                               value: model.isPlaying)
            } else {
                Color.clear.frame(width: side, height: side)
            }
        }
        .frame(width: side, height: side)
        // 紧凑时三页都在这里跟手；双栏整排在 coverPager 里跟手。
        .offset(x: compact ? coverDrag : 0)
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
        // 前后两页封面只是预览，别让 VoiceOver 停在空标签上。
        .accessibilityHidden(!isCurrent)
        .accessibilityAction(named: Text("下一首")) {
            guard isCurrent, nextTrack != nil else { return }
            performSkip(isNext: true)
        }
        .accessibilityAction(named: Text("上一首")) {
            guard isCurrent, previousTrack != nil else { return }
            performSkip(isNext: false)
        }
        .accessibilityAction(named: Text("关闭播放页")) {
            guard isCurrent else { return }
            close()
        }
    }

    /// 封面左右滑切歌：首次移动锁方向轴（横滑才跟手，纵向让给下滑关闭），
    /// 到队列头/尾继续拉加阻力，过 64pt 轻触提示，松手按位移/快速轻扫判定。
    /// 判定纯逻辑在 EchoCoverSwipeSolver，Linux 单测覆盖。
    private func coverSwipeGesture(side: CGFloat, spacing: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 18)
            .onChanged { value in
                guard !coverFlying else { return }
                let dx = Double(value.translation.width)
                let dy = Double(value.translation.height)
                if coverAxis == .undecided {
                    let axis = EchoCoverSwipeSolver.axis(dx: dx, dy: dy)
                    guard axis == .horizontal else { return }
                    coverAxis = .horizontal
                }
                guard coverAxis == .horizontal else { return }
                let x = EchoCoverSwipeSolver.resistedHorizontal(
                    dx: dx, canGoNext: nextTrack != nil,
                    canGoPrevious: previousTrack != nil)
                coverDrag = CGFloat(x)
                let armed = EchoCoverSwipeSolver.isArmed(
                    dx: x, canGoNext: nextTrack != nil,
                    canGoPrevious: previousTrack != nil)
                if armed != coverArmed {
                    coverArmed = armed
                    if armed { echoSelectionHaptic() }
                }
            }
            .onEnded { value in
                let wasHorizontal = coverAxis == .horizontal
                let wasDragging = coverDrag != 0
                coverAxis = .undecided
                coverArmed = false
                guard !coverFlying, wasHorizontal else {
                    if wasDragging {
                        withAnimation(.spring(response: 0.36, dampingFraction: 0.82)) {
                            coverDrag = 0
                        }
                    }
                    return
                }
                let intent = EchoCoverSwipeSolver.horizontalIntent(
                    dx: Double(value.translation.width),
                    dy: Double(value.translation.height),
                    predictedDx: Double(value.predictedEndTranslation.width),
                    canGoNext: nextTrack != nil,
                    canGoPrevious: previousTrack != nil)
                guard let intent else {
                    withAnimation(.spring(response: 0.36, dampingFraction: 0.82)) {
                        coverDrag = 0
                    }
                    return
                }
                let goNext = intent == .next
                coverFlying = true
                echoHaptic()
                withAnimation(.easeInOut(duration: 0.24)) {
                    coverDrag = goNext ? -(side + spacing) : (side + spacing)
                }
                let originTrackID = model.currentTrack?.id
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) {
                    Task {
                        // 飞行途中歌已经换了（刚好播完自动下一首/外部切歌）：
                        // 这次滑动的目标已过期，别再切一次把新歌跳掉。
                        guard model.currentTrack?.id == originTrackID else {
                            coverDrag = 0
                            coverFlying = false
                            return
                        }
                        let before = model.queueIndex
                        if goNext { await model.next() } else { await model.skipToPrevious() }
                        // 索引变了的情况已由 onChange 归零，避免打断下一次拖动。
                        if model.queueIndex == before {
                            coverDrag = 0
                            coverFlying = false
                        }
                    }
                }
            }
    }

    // MARK: 歌名 / 歌手 / 状态行（title3 / 白0.62，点歌手跳歌手页）

    private func metadataColumn(_ track: Track) -> AnyView {
        AnyView(VStack(alignment: .leading, spacing: 2) {
            Text(track.title)
                .modifier(EchoSongChange(id: track.id))
                .font(playerStyle == .classic ? .title.bold() : .title2.bold())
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
            // 播放页状态行：音源 · 音质（压缩） · 混音。
            // 杜比档位改居中显示在进度条下（照参考图），不在这里重复。
            if model.currentTrack?.id == track.id,
               let status = playerStatusLine {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .accessibilityLabel("播放状态：\(status)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading))
    }

    /// 当前歌曲状态行文案（无内容返回 nil，不留空行）。
    private var playerStatusLine: String? {
        guard let track = model.currentTrack else { return nil }
        let quality = model.currentQualityText
        let shownQuality = quality?.contains("杜比") == true ? nil : quality
        let source = EchoPlayerStatus.sourceLabel(
            sourceID: track.sourceID,
            localSourceID: model.localSource.id,
            remoteName: model.sourceName(forSourceID: track.sourceID))
        let mix = EchoPlayerStatus.mixLabel(
            autoMixEnabled: model.autoMixEnabled,
            autoMixSummary: model.autoMixSummary,
            crossfadeSeconds: model.crossfadeSeconds,
            gaplessEnabled: model.gaplessEnabled)
        return EchoPlayerStatus.statusLine([
            source,
            EchoPlayerStatus.compactQuality(shownQuality),
            mix
        ])
    }

    /// 封面页/双栏歌名行：歌名歌手 + 一键收藏星 + 更多菜单。
    private func header(_ track: Track, width: CGFloat) -> some View {
        HStack(spacing: 8) {
            metadataColumn(track)
                .offset(x: coverDrag * 0.35)
            FavoriteStarButton(model: model, track: track)
                .background(Circle().fill(.white.opacity(0.14)).frame(width: 34, height: 34))
            moreMenu(track)
                .background(Circle().fill(.white.opacity(0.14)).frame(width: 34, height: 34))
        }
        .frame(width: width, height: headerHeight)
    }

    /// 歌词/队列页头：小封面（点按回封面）+ 歌名行。
    private func topHeader(_ track: Track, width: CGFloat,
                           coverSide: CGFloat) -> some View {
        HStack(spacing: 12) {
            CoverView(model: model, track: track, cornerRadius: 10)
                .frame(width: coverSide, height: coverSide)
            .contentShape(Rectangle())
            .onTapGesture { goCover() }
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("回到封面")
            metadataColumn(track)
            FavoriteStarButton(model: model, track: track)
            moreMenu(track)
        }
        // 高度只定下限：歌名行带状态行时三行文字比小封面高，
        // 写死 coverSide 会让文字溢出压到下面的歌词工具栏。
        .frame(width: width)
        .frame(minHeight: coverSide)
    }

    /// 歌名行高度：歌名 + 歌手两行按 56 排；当前歌带状态行时
    /// 多一行 caption（约 16pt + 间距 2），固定 56 会上下各溢出几 pt，
    /// 顶到封面、底进「接下来播放」。封面让位按同一高度算。
    private var headerHeight: CGFloat {
        playerStatusLine == nil ? (playerStyle == .classic ? 66 : 56) : (playerStyle == .classic ? 84 : 74)
    }

    /// 裸 ellipsis 菜单（框40，tint 白 + 深色）：歌词时间调节 /
    /// 去歌手/去专辑/加入歌单/分享/信息/倍速。
    private func moreMenu(_ track: Track) -> AnyView {
        AnyView(Menu {
            Button { echoHaptic(); model.shuffle.toggle() } label: {
                Label(model.shuffle ? "关闭随机播放" : "随机播放", systemImage: "shuffle")
            }
            Button { echoHaptic(); showSleepTimer = true } label: {
                Label("睡眠定时", systemImage: "moon.zzz")
            }
            Button { echoHaptic(); model.cycleRepeatMode() } label: {
                Label(model.repeatMode == .one ? "循环：单曲" : model.repeatMode == .off ? "循环：关闭" : "循环：列表",
                      systemImage: model.repeatMode == .one ? "repeat.1" : "repeat")
            }
            Divider()
            lyricsTimingControls
            Divider()
            Button { enterCarMode() } label: {
                Label("车载模式", systemImage: "car.fill")
            }
            // 极简样式底栏收起睡眠/均衡器，入口留在更多菜单不丢。
            Button { showSleepTimer = true } label: {
                Label("睡眠定时", systemImage: "moon.zzz")
            }
            Button { showEQ = true } label: {
                Label("均衡器", systemImage: "slider.vertical.3")
            }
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
            if track.sourceID == model.localSource.id
                || AppModel.isCloudSourceID(track.sourceID) {
                Button { showMatch = true } label: {
                    Label("匹配歌曲（封面/歌词/信息）", systemImage: "sparkles")
                }
            }
        } label: {
            EchoGlassIconButton(systemName: "ellipsis")
        }
        .buttonStyle(.plain)
        .tint(.white)
        .preferredColorScheme(.dark)
        .accessibilityLabel("更多选项"))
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
                                  overLyrics: Bool = false,
                                  lyricsSelected: Bool, queueSelected: Bool,
                                  onLyrics: @escaping () -> Void,
                                  onQueue: @escaping () -> Void) -> some View {
        let collapsed = collapsible && controlsCollapsed
        return VStack(spacing: 0) {
            controlLayer(offset: 180, showDelay: 0.025, hideDelay: 0.075,
                         collapsed: collapsed) {
                progress(metrics: metrics.slimmed)
            }
            Color.clear.frame(height: metrics.progressGap)
            controlLayer(offset: 165, showDelay: 0.05, hideDelay: 0.05,
                         collapsed: collapsed) {
                classicTransport(width: width, height: metrics.transportHeight)
            }
            Color.clear.frame(height: metrics.transportGap)
            controlLayer(offset: 148, showDelay: 0.075, hideDelay: 0.025,
                         collapsed: collapsed) {
                volumeRow(metrics: metrics)
            }
            Color.clear.frame(height: metrics.utilityGap)
            controlLayer(offset: 128, showDelay: 0.10, hideDelay: 0,
                         collapsed: collapsed) {
                bottomBar(width: width,
                          lyricsSelected: lyricsSelected,
                          queueSelected: queueSelected,
                          onLyrics: onLyrics, onQueue: onQueue)
                    .frame(height: metrics.utilityHeight)
            }
        }
        .frame(width: width)
        // 歌词页控制区毛玻璃底：歌词不再穿过进度条/按钮。
        // 上方渐变遮罩让歌词滚到控制区上方先淡出；控制自动
        // 隐藏时整块底一起淡掉，不留空玻璃。
        .background {
            // 控件直接落在背景上；歌词页只加一层柔和渐暗保证可读。
            if overLyrics {
                LinearGradient(colors: [.clear, .black.opacity(0.35), .black.opacity(0.5)],
                               startPoint: .top, endPoint: .bottom)
                    .padding(.horizontal, -60)
                    .padding(.top, -70)
                    .padding(.bottom, -80)
                    .opacity(collapsed ? 0 : 1)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: collapsed)
                    .allowsHitTesting(false)
            }
        }
        .environment(\.colorScheme, .dark)
        // 触摸控制重置自动隐藏计时：只挂控制区自己的局部手势。
        // 旧实现往整个 window 挂长按识别器，会跟系统通知横幅的
        // 上划关闭等窗口级手势抢触摸，已删。
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    if !collapsed, !controlsInteractionActive {
                        controlsTouchChanged(true)
                    }
                }
                .onEnded { _ in
                    if controlsInteractionActive {
                        controlsTouchChanged(false)
                    }
                })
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

    private func progress(metrics: ControlMetrics) -> AnyView {
        // 时长未知（直播流 / 还没探测出总长）：不画占比、不可拖，
        // 右端显「--:--」。旧实现用 max(duration, 1) 当总量，一点进度条
        // 或无障碍调节就把进度落到 0–1 秒，歌直接跳回开头。
        let shown = EchoPlayerStatus.progressModel(
            position: scrubbing ?? holdSeekTarget ?? seekHold ?? model.position,
            duration: model.duration)
        let known = shown.canScrub
        let total = shown.total ?? 1
        let value = shown.elapsed
        return AnyView(VStack(spacing: 5) {
            EchoSlider(
                fraction: shown.fraction,
                trackHeight: metrics.trackHeight,
                onScrub: { ratio in
                    guard known else { return }
                    let target = ratio * total
                    scrubbing = target
                    // 拖动跨过整秒给一次轻触感（不按像素刷屏）。
                    let tick = Int(target)
                    if tick != lastScrubTick {
                        lastScrubTick = tick
                        echoSelectionHaptic()
                    }
                },
                onCommit: { ratio in
                    guard known else { return }
                    let target = ratio * total
                    scrubbing = nil
                    lastScrubTick = -1
                    echoHaptic()
                    // seek 确认不回跳：先钉住目标值，等播放器位置追上再放。
                    seekHold = target
                    Task {
                        await model.seek(to: target)
                        try? await Task.sleep(nanoseconds: 900_000_000)
                        if seekHold == target { seekHold = nil }
                    }
                    scheduleControlsHide()
                },
                onDragChanged: { active in
                    if active { lastScrubTick = Int(value) } else { lastScrubTick = -1 }
                })
                .frame(height: 24)
                .opacity(known ? 1 : 0.4)
                .allowsHitTesting(known)
                .overlay(alignment: .topLeading) {
                    if let scrubbing, known {
                        scrubBubble(scrubbing, total: total)
                    }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14),
                           value: scrubbing != nil)
            HStack {
                // 时长未知时没有「剩余」可切，左端只当只读的已播时间。
                if known {
                    Button {
                        showsRemainingTime.toggle()
                        echoHaptic()
                    } label: {
                        Text(EchoPlayerStatus.progressLeftText(
                            position: value, duration: model.duration,
                            showsRemaining: showsRemainingTime))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(showsRemainingTime
                                        ? "切换为已播放时间" : "切换为剩余时间")
                } else {
                    Text(EchoPlayerStatus.progressLeftText(
                        position: value, duration: model.duration,
                        showsRemaining: showsRemainingTime))
                }
                Spacer()
                if model.currentQualityText?.contains("杜比") == true {
                    Text("Dolby Atmos")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.75))
                    Spacer()
                }
                // 左端已切到剩余时间时右端改显总时长，不再两边重复同一个数。
                Text(EchoPlayerStatus.progressRightText(
                    position: value, duration: model.duration,
                    showsRemaining: showsRemainingTime))
            }
            .font(.footnote.weight(.medium).monospacedDigit())
            .foregroundStyle(.white.opacity(0.72))
        }
        .frame(height: metrics.progressHeight)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("播放进度")
        .accessibilityValue(EchoPlayerStatus.progressAccessibilityValue(
            position: value, duration: model.duration))
        .accessibilityAdjustableAction { direction in
            guard let target = EchoPlayerStatus.adjustableTarget(
                position: model.position,
                delta: direction == .increment ? 10 : -10,
                duration: model.duration) else { return }
            Task { await model.seek(to: target) }
        })
    }

    /// 传输五键等宽：随机17 / 上一首28 / 播放40 / 下一首28 / 循环17。
    /// 经典样式：上一首、播放、下一首三个大键，间距拉开。
    private func classicTransport(width: CGFloat, height: CGFloat) -> AnyView {
        let unit = min(width / 3, 104)
        return AnyView(HStack(spacing: 0) {
            skipControl(isNext: false, width: unit, height: height, glyphScale: 1.15)
            ZStack {
                if model.isPreparing || model.isBuffering {
                    ProgressView().tint(.white).controlSize(.large)
                } else {
                    EchoPlayPauseButton(
                        isPlaying: model.isPlaying, hitSize: min(unit, height),
                        symbolSize: 44, tintWhite: true) {
                        echoHaptic()
                        Task { await model.toggle() }
                    }
                }
            }
            .frame(width: unit, height: height)
            .accessibilityLabel(model.isPlaying ? "暂停" : "播放")
            skipControl(isNext: true, width: unit, height: height, glyphScale: 1.15)
        }
        .frame(width: width))
    }

    private func transport(width: CGFloat, height: CGFloat) -> AnyView {
        let glyphScale = min(1, width / 280)
        let buttonWidth = width / 5
        return AnyView(HStack(spacing: 0) {
            transportButton(icon: "shuffle", label: "随机播放",
                            size: 17 * glyphScale, width: buttonWidth,
                            height: height, active: model.shuffle,
                            disabled: false) {
                echoHaptic()
                model.shuffle.toggle()
            }
            skipControl(isNext: false, width: buttonWidth, height: height,
                        glyphScale: glyphScale)
            ZStack {
                // 播放中的柔和焦点光环，让中央播放键成为视觉锚点。
                EchoPlayFocusHalo(isActive: model.isPlaying,
                                  diameter: min(buttonWidth, height) + 28)
                if model.isPreparing || model.isBuffering {
                    ProgressView().tint(.white)
                } else {
                    EchoPlayPauseButton(
                        isPlaying: model.isPlaying,
                        hitSize: min(buttonWidth, height),
                        symbolSize: 40 * glyphScale, tintWhite: true) {
                        echoHaptic()
                        Task { await model.toggle() }
                    }
                }
            }
            .frame(width: buttonWidth, height: height)
            .accessibilityLabel(model.isPreparing || model.isBuffering
                                ? "正在加载"
                                : (model.isPlaying ? "暂停" : "播放"))
            skipControl(isNext: true, width: buttonWidth, height: height,
                        glyphScale: glyphScale)
            transportButton(icon: model.repeatMode == .one ? "repeat.1" : "repeat",
                            label: model.repeatMode == .off ? "循环关"
                                : model.repeatMode == .all ? "列表循环" : "单曲循环",
                            size: 17 * glyphScale, width: buttonWidth,
                            height: height, active: model.repeatMode != .off,
                            disabled: false) {
                echoHaptic()
                model.cycleRepeatMode()
            }
        })
    }

    /// 进度气泡：拖动时在滑块正上方显示目标秒数（滑块到两端时贴边不裁切）。
    private func scrubBubble(_ target: Double, total: Double) -> some View {
        let text = showsRemainingTime
            ? "−" + clock(max(total - target, 0))
            : clock(target)
        return GeometryReader { geo in
            let raw = geo.size.width * CGFloat(min(max(target / total, 0), 1))
            let half: CGFloat = 30
            let x = min(max(raw, half), max(half, geo.size.width - half))
            Text(text)
                .font(.footnote.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay {
                    Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.6)
                }
                .fixedSize()
                .position(x: x, y: -14)
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// 上一首/下一首：点按切歌；长按 0.38 秒后进入快退/快进（每步 5 秒），
    /// 松手一次真正 seek 落定，不触发切歌。
    private func skipControl(isNext: Bool, width: CGFloat, height: CGFloat,
                             glyphScale: CGFloat) -> some View {
        let enabled = isNext ? model.hasNext : model.hasPrevious
        let canHold = model.currentTrack != nil && model.duration > 0
        return ZStack {
            EchoSkipButton(
                isNext: isNext, isEnabled: enabled,
                hitSize: min(width, height),
                symbolSize: 28 * glyphScale, tintWhite: true) {
                performSkip(isNext: isNext)
            }
            if enabled || canHold {
                // 透明手势层盖在按键上：点按/长按都走自己的判定，
                // VoiceOver 仍聚焦下层按键。
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { _ in
                                if !skipPressActive {
                                    beginSkipPress(isNext: isNext, canHold: canHold)
                                }
                            }
                            .onEnded { _ in
                                endSkipPress(isNext: isNext, canTap: enabled)
                            })
                    .accessibilityHidden(true)
            }
        }
        .frame(width: width, height: height)
        .scaleEffect(skipPressActive && skipPressIsNext == isNext && !reduceMotion
                     ? 0.9 : 1)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12),
                   value: skipPressActive)
        .accessibilityAction(named: Text(isNext ? "快进 15 秒" : "快退 15 秒")) {
            let target = EchoPlayerStatus.clampedSeekTarget(
                model.position + (isNext ? 15 : -15),
                duration: model.duration)
            Task { await model.seek(to: target) }
        }
    }

    private func performSkip(isNext: Bool) {
        echoHaptic()
        Task { if isNext { await model.next() } else { await model.previous() } }
    }

    private func beginSkipPress(isNext: Bool, canHold: Bool) {
        skipPressActive = true
        skipPressIsNext = isNext
        skipHoldEngaged = false
        skipPressTask?.cancel()
        skipPressTask = nil
        guard canHold else { return }
        let trackID = model.currentTrack?.id
        skipPressTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 380_000_000)
            guard !Task.isCancelled else { return }
            skipHoldEngaged = true
            holdSeekIsNext = isNext
            var current = EchoPlayerStatus.clampedSeekTarget(
                model.position, duration: model.duration)
            holdSeekTarget = current
            echoHaptic()
            while !Task.isCancelled {
                guard model.currentTrack?.id == trackID,
                      model.duration > 0 else { break }
                let step = EchoPlayerStatus.holdSeekStep(
                    from: current, isNext: isNext, duration: model.duration)
                current = step.target
                holdSeekTarget = current
                model.scrubSeek(to: current)
                if step.atEdge { break }
                try? await Task.sleep(nanoseconds: 120_000_000)
            }
        }
    }

    private func endSkipPress(isNext: Bool, canTap: Bool) {
        guard skipPressActive else { return }
        skipPressActive = false
        skipPressTask?.cancel()
        skipPressTask = nil
        guard skipHoldEngaged else {
            if canTap { performSkip(isNext: isNext) }
            return
        }
        skipHoldEngaged = false
        let target = holdSeekTarget
            ?? EchoPlayerStatus.clampedSeekTarget(model.position,
                                                  duration: model.duration)
        holdSeekTarget = nil
        echoHaptic()
        // 松手钉住目标值，等真实播放位置追上再放，避免进度条回跳。
        seekHold = target
        Task {
            await model.finishScrubSeek(target)
            try? await Task.sleep(nanoseconds: 900_000_000)
            if seekHold == target { seekHold = nil }
        }
        scheduleControlsHide()
    }

    /// 长按快进/快退浮层：方向 + 目标时间 / 总时长。
    private func holdSeekBanner(_ target: Double, total: Double) -> some View {
        VStack(spacing: 4) {
            Image(systemName: holdSeekIsNext ? "forward.fill" : "backward.fill")
                .font(.system(size: 20, weight: .semibold))
            Text(holdSeekIsNext ? "快进" : "快退")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.72))
            Text("\(clock(target)) / \(clock(max(total, 0)))")
                .font(.footnote.weight(.semibold).monospacedDigit())
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
        .modifier(EchoPlayerGlass())
        .environment(\.colorScheme, .dark)
        .accessibilityHidden(true)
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
                .overlay(alignment: .bottom) {
                    // 激活小圆点：随机/循环开启时一眼可辨，不改变按钮布局。
                    EchoActiveDot(isActive: active)
                        .offset(y: -(height / 2 - size / 2 - 8))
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
        if playerStyle.hidesSecondaryControls {
            // 极简：音量行收起（高度保留，封面/控制节奏不跳）。
            Color.clear.frame(height: metrics.volumeHeight)
        } else {
        #if os(iOS) && canImport(MediaPlayer) && canImport(AVFoundation)
        EchoVolumeRow(trackHeight: metrics.trackHeight)
            .frame(height: metrics.volumeHeight)
        #else
        Color.clear.frame(height: metrics.volumeHeight)
        #endif
        }
    }

    /// 底栏：左 AirPlay，右组 车载 / 歌词 / 睡眠定时 / 均衡器 / 队列。
    /// 六个 44pt 键在窄屏（控制宽 <340）收紧间距，不挤出屏幕。
    private func bottomBar(width: CGFloat,
                           lyricsSelected: Bool, queueSelected: Bool,
                           onLyrics: @escaping () -> Void,
                           onQueue: @escaping () -> Void) -> some View {
        // 极窄控制宽（<300，如折叠屏窄栏）键边长收到 40，
        // 六键+间距仍放得下，不裁掉任何入口。
        let side: CGFloat = width >= 300 ? 44 : 40
        if playerStyle == .classic {
            return AnyView(HStack(spacing: 0) {
                Spacer(minLength: 0)
                bottomButton("quote.bubble", "歌词", selected: lyricsSelected, side: 48, action: onLyrics)
                Spacer(minLength: 0)
                #if os(iOS) && canImport(AVKit)
                EchoAirPlayButton()
                    .frame(width: 48, height: 48)
                    .accessibilityLabel("隔空播放")
                Spacer(minLength: 0)
                #endif
                if model.sleepEndDate != nil || model.sleepAfterTrack {
                    bottomButton("moon.zzz.fill", "睡眠定时", selected: true, side: 48) {
                        showSleepTimer = true
                    }
                    Spacer(minLength: 0)
                }
                bottomButton("list.bullet", "待播清单", selected: queueSelected, side: 48, action: onQueue)
                Spacer(minLength: 0)
            })
        }
        if playerStyle.hidesSecondaryControls {
            // 极简：底栏只留歌词/队列两个入口，次要功能收起
            // （车载/睡眠/均衡器仍可在更多菜单与设置里进，不丢功能）。
            return AnyView(HStack(spacing: 24) {
                Spacer(minLength: 0)
                bottomButton("quote.bubble", "歌词",
                             selected: lyricsSelected,
                             side: side, action: onLyrics)
                bottomButton("list.bullet", "待播清单",
                             selected: queueSelected,
                             side: side, action: onQueue)
                Spacer(minLength: 0)
            })
        }
        return AnyView(HStack(spacing: 0) {
            #if os(iOS) && canImport(AVKit)
            EchoAirPlayButton()
                .frame(width: side, height: 44)
                .accessibilityLabel("隔空播放")
            #else
            bottomButton("airplayaudio", "隔空播放", selected: false,
                         side: side) {}
            #endif
            Spacer(minLength: 4)
            HStack(spacing: width >= 340 ? 8 : 2) {
                bottomButton("car.fill", "车载模式", selected: false,
                             side: side) {
                    enterCarMode()
                }
                bottomButton("quote.bubble", "歌词", selected: lyricsSelected,
                             side: side, action: onLyrics)
                bottomButton("moon.zzz", "睡眠定时",
                             selected: model.sleepEndDate != nil
                                 || model.sleepAfterTrack,
                             side: side) {
                    echoHaptic()
                    showSleepTimer = true
                }
                .overlay(alignment: .topTrailing) {
                    // 定时剩余时长直接挂在按钮上，不用点开面板确认。
                    if model.sleepEndDate != nil {
                        EchoSleepRemainingBadge(endDate: model.sleepEndDate)
                            .offset(x: 4, y: -4)
                    }
                }
                bottomButton("slider.vertical.3", "均衡器",
                             selected: model.eqSettings.enabled,
                             side: side) {
                    echoHaptic()
                    showEQ = true
                }
                bottomButton("list.bullet", "待播清单", selected: queueSelected,
                             side: side, action: onQueue)
            }
        })
    }

    private func bottomButton(_ icon: String, _ label: String, selected: Bool,
                              side: CGFloat = 44,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.white.opacity(selected ? 1 : 0.65))
                .frame(width: side, height: 44)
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
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("待播清单")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.white)
                    Text("\(upNext.count) 首歌曲")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white.opacity(0.55))
                    if model.autoMixEnabled, let summary = model.autoMixSummary {
                        Text(summary)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.45))
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 2) {
                    Toggle("", isOn: $model.autoMixEnabled)
                        .labelsHidden()
                        .tint(.green)
                    Text("智能 AutoMix")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.7))
                }
                .accessibilityLabel("智能 AutoMix")
            }
            // 队列上下文锚点：当前正在播什么，点卡片回封面。
            if let track = model.currentTrack {
                EchoNowPlayingCard(model: model, track: track) {
                    goCover()
                }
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
                    Button {
                        goCover()
                    } label: {
                        Label("回到封面", systemImage: "photo")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(.white.opacity(0.14), in: Capsule())
                            .overlay {
                                Capsule().strokeBorder(.white.opacity(0.16),
                                                       lineWidth: 0.6)
                            }
                    }
                    .buttonStyle(.plain)
                    .padding(.top, EchoSpace.s)
                    .accessibilityHint("返回播放页封面")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(upNextEntries) { entry in
                        let track = entry.track
                        let index = model.queueIndex + 1 + entry.offset
                        QueueRow(model: model, track: track, onNavigate: onNavigate) {
                            echoHaptic()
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
                            .tint(.blue)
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

    /// 封面页的「接下来播放」：最多 3 首，可拖动重排、编辑态删除，
    /// 右上角「全部 N 首」进完整待播清单（复用 queuePage 的数据与撤销提示）。
    private func upNextStrip(rowCount: Int, width: CGFloat) -> some View {
        let entries = Array(upNextEntries.prefix(rowCount))
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("接下来播放")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.62))
                Spacer(minLength: 0)
                Button {
                    echoHaptic()
                    openFullQueue()
                } label: {
                    HStack(spacing: 2) {
                        Text("全部 \(upNext.count) 首")
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.bold))
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.88))
                    .padding(.vertical, 4)
                    .padding(.horizontal, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("打开完整队列，共 \(upNext.count) 首待播")
            }
            .frame(height: 26)
            List {
                ForEach(entries) { entry in
                    let track = entry.track
                    let index = model.queueIndex + 1 + entry.offset
                    UpNextStripRow(model: model, track: track) {
                        echoHaptic()
                        Task { await model.playQueueIndex(index) }
                    }
                    .listRowInsets(EdgeInsets(top: 0, leading: 0,
                                              bottom: 0, trailing: 0))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }
                .onMove { source, destination in
                    let base = model.queueIndex + 1
                    model.moveQueue(from: IndexSet(source.map { $0 + base }),
                                    to: destination + base)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            .environment(\.editMode, .constant(.active))
            .frame(height: CGFloat(rowCount) * Self.upNextRowHeight)
        }
        .frame(width: width)
    }

    /// 从封面页「接下来播放」进完整队列（紧凑封面页专属，直接切到队列面板）。
    private func openFullQueue() {
        echoHaptic()
        withAnimation(reduceMotion ? nil : echoSmooth(duration: 0.30)) {
            panelPage = .queue
        }
        registerControlsActivity()
    }

    private var upNext: [Track] {
        guard model.queueIndex >= 0,
              model.queueIndex + 1 < model.queue.count else { return [] }
        return Array(model.queue[(model.queueIndex + 1)...])
    }

    private struct UpNextEntry: Identifiable {
        let id: String
        let offset: Int
        let track: Track
    }

    private var upNextEntries: [UpNextEntry] {
        var seen: [String: Int] = [:]
        return upNext.enumerated().map { offset, track in
            let n = seen[track.id, default: 0]
            seen[track.id] = n + 1
            return UpNextEntry(id: "\(track.id)#\(n)", offset: offset, track: track)
        }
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
        EchoPlayerStatus.clockText(seconds)
    }

    // MARK: 背景取色（封面四象限平均）

    private var colorKey: String {
        "\(model.currentTrack?.id ?? "")|\(model.coverData?.count ?? 0)"
    }

    private func updateBackground() async {
        var data = model.coverData
        if data == nil, let track = model.currentTrack {
            data = await model.coverData(for: track, size: 300)
        }
        guard !Task.isCancelled else { return }
        guard let data else {
            backgroundColors = Array(repeating: Color(white: 0.22), count: 4)
            return
        }
        let colors = await Task.detached(priority: .utility) {
            echoQuadrantColors(data)
        }.value
        guard !Task.isCancelled else { return }
        if colors.count == 4 {
            backgroundColors = colors
        }
    }
}

private let echoPlayerCIContext = CIContext()

/// 封面四象限平均色；在后台线程调用。
private func echoQuadrantColors(_ data: Data) -> [Color] {
    guard let input = CIImage(data: data) else {
        return Array(repeating: Color(white: 0.22), count: 4)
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
        let context = echoPlayerCIContext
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
    return colors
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
/// 封面页「接下来播放」紧凑行：30pt 小封面 + 歌名 + 时长，行高 44。
private struct UpNextStripRow: View {
    @ObservedObject var model: AppModel
    let track: Track
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 8) {
                CoverView(model: model, track: track, cornerRadius: 4)
                    .frame(width: 30, height: 30)
                Text(track.title)
                    .modifier(EchoSongChange(id: track.id))
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white.opacity(0.94))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let duration = echoClock(track.durationSeconds) {
                    Text(duration)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 44)
        .accessibilityLabel("\(track.title)，\(track.artist)")
    }
}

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
                CoverView(model: model, track: track, cornerRadius: 8)
                    .frame(width: 48, height: 48)
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(.white.opacity(0.14), lineWidth: 0.6)
                    }
                VStack(alignment: .leading, spacing: 4) {
                    Text(track.title)
                        .modifier(EchoSongChange(id: track.id))
                        .font(.body.weight(.medium))
                        .foregroundStyle(.white.opacity(0.95))
                        .lineLimit(1)
                    Text("\(track.artist) · \(model.rowQualityText(for: track))")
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

/// 播放失败提示 + 重试。封面页/双栏/歌词页共用：
/// 旧版只有文字、没有重试入口，而且停在歌词页时完全看不到播放失败；
/// 现在失败时歌词页工具栏下也会出现这条，点「重试」重播当前歌。
private struct PlaybackErrorBanner: View {
    @ObservedObject var model: AppModel
    let message: String

    var body: some View {
        Button {
            echoHaptic()
            model.retryCurrent()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                Text(message)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                Text("重试")
                    .fontWeight(.semibold)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.white.opacity(0.14), in: Capsule())
            }
            .font(.footnote)
            .foregroundStyle(.orange)
            .padding(.horizontal, EchoSpace.m)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(EchoPressableStyle())
        .accessibilityLabel("播放失败：\(message)")
        .accessibilityHint("点按重新播放")
    }
}

// MARK: - 歌词页
// 同步歌词走歌词舞台逐字渲染（流动封面背景同画布），点行 cascade
// 跳转；纯文本/解析不出时间轴退回静态列表（字号36/全屏40、锚点0.36）。
// 失败态可重试；渐隐 mask 底边随控制显隐动态移动。

struct LyricsPage: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var lyricsStage: MelismaLyricsBridge
    /// 关闭歌词回封面（nil 时不显示关闭键，如双栏常驻）。
    var onClose: (() -> Void)?
    var isFullscreen: Bool
    /// 面板在层级里但被封面页盖住时为 false，舞台背景停流。
    var isVisible: Bool
    var onToggleFullscreen: (() -> Void)?
    /// 控制显隐（自动滚动键随之藏；关闭/全屏常显保留）。
    var controlsVisible: Bool
    /// 底部控制浮层高度，mask 渐隐底边据此上移。
    var bottomOverlayHeight: CGFloat
    /// 点空白显隐控制（歌词行点按跳转优先，不触发此回调）。
    var onTapBlank: (() -> Void)?
    /// 操作后重置自动隐藏计时。
    var onControlsInteract: (() -> Void)?
    @Binding var autoScroll: Bool
    /// 歌词占位区位置上报给全屏舞台（窗口坐标）。
    var onLyricsFrame: ((CGRect) -> Void)?
    /// 本地歌曲无歌词时「在线匹配」入口（nil 时不显示该按钮）。
    var onMatchLyrics: (() -> Void)?

    init(model: AppModel,
         onClose: (() -> Void)? = nil,
         isFullscreen: Bool = false,
         isVisible: Bool = true,
         onToggleFullscreen: (() -> Void)? = nil,
         controlsVisible: Bool = true,
         bottomOverlayHeight: CGFloat = 0,
         onTapBlank: (() -> Void)? = nil,
         onControlsInteract: (() -> Void)? = nil,
         autoScroll: Binding<Bool> = .constant(true),
         onLyricsFrame: ((CGRect) -> Void)? = nil,
         onMatchLyrics: (() -> Void)? = nil) {
        self.model = model
        self._lyricsStage = ObservedObject(wrappedValue: model.lyricsStage)
        self.onClose = onClose
        self.isFullscreen = isFullscreen
        self.isVisible = isVisible
        self.onToggleFullscreen = onToggleFullscreen
        self.controlsVisible = controlsVisible
        self.bottomOverlayHeight = bottomOverlayHeight
        self.onTapBlank = onTapBlank
        self.onControlsInteract = onControlsInteract
        self._autoScroll = autoScroll
        self.onLyricsFrame = onLyricsFrame
        self.onMatchLyrics = onMatchLyrics
    }
    @State private var browsing = false
    @State private var showDisplaySettings = false
    @State private var showTimingSettings = false
    /// 字号/行距倍率（持久化；字号静态+流动都生效，行距静态生效）。
    @AppStorage(EchoLyricsDisplay.fontScaleKey)
    private var lyricsFontScale = 1.0
    @AppStorage(EchoLyricsDisplay.lineSpacingScaleKey)
    private var lyricsLineSpacingScale = 1.0
    @State private var resumeTask: Task<Void, Never>?
    @State private var seekTarget: Int?
    @State private var seekTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 动态字体：静态歌词列表字号跟系统文字大小走（默认 36pt 为基准，
    /// 夹在 26–60pt，避免辅助功能超大字号把一行挤成一列）。
    @ScaledMetric(relativeTo: .largeTitle) private var lyricFontScale: CGFloat = 36

    private var fontSize: CGFloat {
        let base: CGFloat = isFullscreen ? 40 : 36
        // 先按动态字体夹 26–60，再乘用户倍率并放宽夹取到 18–72，
        // 否则倍率两端被旧夹取吃掉、滑杆看似没反应。
        let dynamic = min(60, max(26, base * lyricFontScale / 36))
        let userScale = CGFloat(
            EchoLyricsDisplay.clampedFontScale(lyricsFontScale))
        return min(72, max(18, dynamic * userScale))
    }

    private var lineSpacingScale: CGFloat {
        CGFloat(EchoLyricsDisplay.clampedLineSpacingScale(
            lyricsLineSpacingScale))
    }

    /// 行内换行行距增量（随行距倍率增减，负值收紧）。
    private var rowLineSpacing: CGFloat {
        min(20, max(-6, (lineSpacingScale - 1) * fontSize * 0.35))
    }
    private var anchorPoint: UnitPoint { UnitPoint(x: 0.5, y: 0.36) }
    private var followAnimation: Animation? {
        reduceMotion ? nil
            : .interpolatingSpring(mass: 1, stiffness: 100, damping: 18)
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            // 有歌词可看时停在歌词页照样能知道歌放不了并一键重试；
            // 没歌词的空态自己在 content 里显示「这首歌放不了」。
            if let message = model.playbackErrorMessage,
               lyricsStage.hasDocument
                   || model.lyrics?.lines.isEmpty == false {
                PlaybackErrorBanner(model: model, message: message)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 6)
            }
            content
        }
    }

    /// 歌词工具栏：静态标记 / 自动滚动随控制自动隐藏，
    /// 全屏切换 / 关闭回封面常显保留（加载中/无歌词也能关）。
    private var toolbar: some View {
        HStack(spacing: 8) {
            if !lyricsStage.hasDocument,
               let lyrics = model.lyrics, !lyrics.lines.isEmpty, !lyrics.isSynced {
                Label("静态歌词", systemImage: "doc.text")
                    .font(.caption).foregroundStyle(.white.opacity(0.65))
                    .opacity(controlsVisible ? 1 : 0)
            }
            Spacer()
            if lyricsStage.hasDocument || model.lyrics?.isSynced == true {
                toolbarButton(autoScroll
                              ? "arrow.up.arrow.down.circle.fill"
                              : "arrow.up.arrow.down.circle",
                              autoScroll ? "关闭自动滚动" : "开启自动滚动",
                              selected: autoScroll) {
                    autoScroll.toggle()
                    if autoScroll { lyricsStage.follow() }
                    echoHaptic()
                    onControlsInteract?()
                }
            }
            // 没有译文（源译文与机翻都没有）时不摆翻译键，
            // 免得点了没反应；译文到达后按钮自动出现。
            if model.hasLyricsTranslation {
                toolbarButton("translate",
                              model.lyricsTranslationEnabled
                                  ? "关闭歌词翻译" : "开启歌词翻译",
                              selected: model.lyricsTranslationEnabled) {
                    model.lyricsTranslationEnabled.toggle()
                    echoHaptic()
                    onControlsInteract?()
                }
            }
            if lyricsStage.hasDocument || model.lyrics?.isSynced == true {
                toolbarButton("clock.arrow.circlepath", "歌词时间校准",
                              selected: showTimingSettings
                                  || abs(model.lyricsTimeOffset) > 0.01) {
                    showTimingSettings.toggle()
                    echoHaptic()
                    onControlsInteract?()
                }
                .overlay(alignment: .topTrailing) {
                    if abs(model.lyricsTimeOffset) > 0.01 {
                        EchoLyricsOffsetBadge(offset: model.lyricsTimeOffset)
                            .offset(x: 12, y: -2)
                    }
                }
                .popover(isPresented: $showTimingSettings,
                         arrowEdge: .top) {
                    EchoLyricsTimingPanel(
                        offset: $model.lyricsTimeOffset,
                        position: model.position,
                        hasLyrics: lyricsStage.hasDocument
                            || model.lyrics?.lines.isEmpty == false)
                }
            }
            toolbarButton("textformat.size", "歌词显示设置",
                          selected: showDisplaySettings) {
                showDisplaySettings.toggle()
                echoHaptic()
                onControlsInteract?()
            }
            .popover(isPresented: $showDisplaySettings,
                     arrowEdge: .top) {
                lyricsDisplaySettings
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
        .animation(.easeInOut(duration: 0.2), value: model.hasLyricsTranslation)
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

    /// 歌词显示设置浮层：字号/行距倍率滑杆（即时生效、持久化），
    /// 可一键恢复默认。行距作用范围如实写明，不做假开关。
    private var lyricsDisplaySettings: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("歌词显示")
                .font(.headline)
            displaySlider(label: "字号", value: $lyricsFontScale,
                          range: EchoLyricsDisplay.fontScaleRange)
            displaySlider(label: "行距", value: $lyricsLineSpacingScale,
                          range: EchoLyricsDisplay.lineSpacingScaleRange)
            Text("字号对静态与流动歌词都生效；行距对静态歌词生效，流动歌词行距随字号自动排版。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("恢复默认") {
                lyricsFontScale = 1
                lyricsLineSpacingScale = 1
                echoHaptic()
                onControlsInteract?()
            }
            .disabled(lyricsFontScale == 1
                      && lyricsLineSpacingScale == 1)
        }
        .padding(20)
        .frame(width: 300)
        // 浮层是系统材质底：用语义色与强调色，不继承播放页白字白 tint，
        // 否则浅色浮层上滑杆/文字会白底白字看不见。
        .foregroundStyle(.primary)
        .tint(EchoTheme.accent)
        .presentationCompactAdaptation(.popover)
    }

    private func displaySlider(label: String,
                               value: Binding<Double>,
                               range: ClosedRange<Double>) -> some View {
        HStack(spacing: 12) {
            Text(label)
                .font(.subheadline.weight(.medium))
                .frame(width: 36, alignment: .leading)
            Slider(value: value, in: range, step: 0.05) {
                Text(label)
            }
            .accessibilityLabel("歌词\(label)倍率")
            .accessibilityValue(
                "\(Int((value.wrappedValue * 100).rounded()))%")
            Text("\(Int((value.wrappedValue * 100).rounded()))%")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 48, alignment: .trailing)
        }
    }

    @ViewBuilder
    private var content: some View {
        Group {
            if lyricsStage.hasDocument {
                stage
            } else if let lyrics = model.lyrics, !lyrics.lines.isEmpty {
                loaded(lyrics)
            } else {
                // 加载/空/失败态：面板延伸到控制浮层底下，居中前先
                // 扣掉浮层高度，否则文字与「重新加载」会压到进度条上。
                Group {
                    if model.isLoadingLyrics && model.lyrics == nil {
                        // 骨架占位：固定行高/行距，歌词到了不跳版。
                        VStack(alignment: .leading, spacing: 18) {
                            ForEach([0.72, 0.5, 0.64, 0.42, 0.58],
                                    id: \.self) { width in
                                RoundedRectangle(cornerRadius: 6,
                                                 style: .continuous)
                                    .fill(.white.opacity(0.14))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 26)
                                    .scaleEffect(x: width, anchor: .leading)
                            }
                            HStack(spacing: EchoSpace.s) {
                                ProgressView().tint(.white)
                                Text("歌词加载中…")
                                    .foregroundStyle(.white.opacity(0.7))
                            }
                            .padding(.top, EchoSpace.s)
                        }
                        .padding(.horizontal, EchoSpace.xl)
                        .frame(maxWidth: .infinity, maxHeight: .infinity,
                               alignment: .leading)
                    } else if model.currentTrack?.sourceID
                                == model.localSource.id {
                        stateView(icon: "doc.text", title: "本地歌曲没有歌词",
                                  message: "把同名 .lrc 文件和歌曲一起导入，或在线匹配",
                                  showsRetry: false,
                                  actionTitle: onMatchLyrics == nil ? nil : "在线匹配歌词",
                                  action: onMatchLyrics)
                    } else if model.playbackErrorMessage != nil {
                        // playbackErrorMessage 是播放错误，不是歌词错误，别误导。
                        stateView(icon: "exclamationmark.octagon",
                                  title: "这首歌放不了",
                                  message: model.playbackErrorMessage ?? "",
                                  showsRetry: true,
                                  retryTitle: "重新播放") {
                            model.retryCurrent()
                        }
                    } else {
                        stateView(icon: "music.note.list", title: "暂无歌词",
                                  message: "服务器没有提供这首歌的歌词",
                                  showsRetry: true)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { onTapBlank?() }
                .padding(.bottom,
                         controlsVisible ? bottomOverlayHeight : 0)
                .animation(reduceMotion ? nil
                           : .easeInOut(duration: 0.34),
                           value: controlsVisible)
            }
        }
        // 不挂整面 contentShape/onTapGesture：舞台在播放页底层，
        // 整面手势会吞掉点行跳转与滚动（build46 真机点不了）。
        // 点空白显隐只在无舞台的静态/空态里挂，见 loaded 与空态。
    }

    /// 歌词占位区：舞台在播放页底层全屏渲染（背景铺满、歌词限此区），
    /// 这里只报位置、触摸永远穿透到舞台。
    private var stage: some View {
        GeometryReader { viewport in
            // 占位区永远不吃触摸：点行/滚动直达底层舞台。
            // 控制藏起时点行跳转同时唤出控制，不再整面拦截首点。
            Color.clear
                .allowsHitTesting(false)
                .onAppear { onLyricsFrame?(viewport.frame(in: .global)) }
                .onChange(of: viewport.frame(in: .global)) { frame in
                    onLyricsFrame?(frame)
                }
        }
    }

    private func stateView(icon: String, title: String, message: String,
                           showsRetry: Bool, retryTitle: String = "重新加载",
                           retryAction: (() -> Void)? = nil,
                           actionTitle: String? = nil,
                           action: (() -> Void)? = nil) -> some View {
        VStack(spacing: EchoSpace.l) {
            Image(systemName: icon).font(.system(size: 40))
                .foregroundStyle(.white.opacity(0.5))
            Text(title)
                .font(.system(.title2, weight: .semibold))
            Text(message).font(.callout)
                .foregroundStyle(.white.opacity(0.65))
                .multilineTextAlignment(.center)
            if showsRetry {
                Button(retryTitle) {
                    echoHaptic()
                    if let retryAction { retryAction() }
                    else { model.reloadLyrics() }
                }
                .buttonStyle(.bordered)
                .tint(.white)
            }
            if let actionTitle, let action {
                Button(actionTitle) {
                    echoHaptic()
                    action()
                }
                .buttonStyle(.borderedProminent)
                .tint(.white)
                .foregroundStyle(.black)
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
                               spacing: 25 * fontSize / 36
                                   * lineSpacingScale) {
                        Color.clear.frame(
                            height: synced ? viewport.size.height * 0.36 : 24)
                        ForEach(lines, id: \.offset) { item in
                            LyricRowView(
                                text: item.element.text,
                                translation: model.lyricsTranslationEnabled
                                    ? model.translatedLyricLines[
                                        item.element.text.trimmingCharacters(
                                            in: .whitespacesAndNewlines)]
                                    : nil,
                                isActive: item.offset == active,
                                distance: item.offset - (active ?? 0),
                                isBrowsing: browsing || !synced,
                                isSeekTarget: seekTarget == item.offset,
                                fontSize: fontSize,
                                lineSpacing: rowLineSpacing,
                                synced: synced
                            ) {
                                echoSelectionHaptic()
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
                    // 宽屏限制舒适阅读宽度并居中；左右留白同时容纳当前行光条。
                    .frame(maxWidth: EchoLyricsReadingWidth.max,
                           alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, EchoSpace.l)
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
                .onChange(of: lyricsFontScale) { _ in
                    // 字号/行距改动后行高全变，把当前行重新锚回
                    // 0.36 位置，不让歌词跳到别处（浏览中不打扰）。
                    guard autoScroll, !browsing, let active else { return }
                    proxy.scrollTo(active, anchor: anchorPoint)
                }
                .onChange(of: lyricsLineSpacingScale) { _ in
                    guard autoScroll, !browsing, let active else { return }
                    proxy.scrollTo(active, anchor: anchorPoint)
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
    var translation: String? = nil
    let isActive: Bool
    let distance: Int
    let isBrowsing: Bool
    let isSeekTarget: Bool
    let fontSize: CGFloat
    var lineSpacing: CGFloat = 0
    let synced: Bool
    let seek: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    static func == (lhs: LyricRowView, rhs: LyricRowView) -> Bool {
        lhs.text == rhs.text && lhs.translation == rhs.translation
            && lhs.isActive == rhs.isActive
            && lhs.visualDistance == rhs.visualDistance
            && lhs.isBrowsing == rhs.isBrowsing
            && lhs.isSeekTarget == rhs.isSeekTarget
            && lhs.fontSize == rhs.fontSize
            && lhs.lineSpacing == rhs.lineSpacing
            && lhs.synced == rhs.synced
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
        VStack(alignment: .leading, spacing: 4) {
            Text(text.isEmpty ? "♪" : text)
            .font(.system(size: fontSize, weight: .bold))
            .lineSpacing(lineSpacing)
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
            if let translation, !translation.isEmpty {
                Text(translation)
                    .font(.system(size: fontSize * 0.55, weight: .medium))
                    .lineSpacing(lineSpacing * 0.55)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .foregroundStyle(.white.opacity(0.75))
                    .opacity(opacity)
            }
        }
        .overlay(alignment: .leading) {
            EchoLyricActiveAccent(isActive: isActive)
        }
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
