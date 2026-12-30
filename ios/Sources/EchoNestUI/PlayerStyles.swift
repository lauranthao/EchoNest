import PlaybackCore
import SwiftUI

// MARK: - 播放器样式（四种，联动）

/// 播放器视觉样式。一处切换（外观设置），播放页 / 迷你播放器 /
/// 外观设置预览共用同一份 @AppStorage 偏好，同步生效、重启保留；
/// 每种样式都与播放状态、播放进度、封面取色和主题色实时联动。
enum EchoPlayerStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    /// 经典：现在的大方形封面 + 完整控制（默认）。
    case classic
    /// 黑胶唱片：封面圆形旋转，播放转、暂停停在当前角度。
    case vinyl
    /// 极简：大封面、少按钮，次要功能收起（歌词/队列入口保留）。
    case minimal
    /// 沉浸歌词：流动背景 + 大歌词为主，封面缩小。
    case immersive

    static let storageKey = "echonest.player.style"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .classic: return "经典"
        case .vinyl: return "黑胶唱片"
        case .minimal: return "极简"
        case .immersive: return "沉浸歌词"
        }
    }

    var subtitle: String {
        switch self {
        case .classic: return "大封面 · 完整控制"
        case .vinyl: return "唱机台面 · 大圆唱片"
        case .minimal: return "全屏模糊 · 底部玻璃条"
        case .immersive: return "歌词满屏 · 悬浮胶囊"
        }
    }

    var symbol: String {
        switch self {
        case .classic: return "square.stack.3d.up.fill"
        case .vinyl: return "opticaldisc.fill"
        case .minimal: return "circle.dashed"
        case .immersive: return "quote.bubble.fill"
        }
    }

    /// 切到该样式时是否自动展开歌词页（用户仍可手动切回封面）。
    var prefersLyrics: Bool { self == .immersive }

    /// 是否以黑胶唱片替代方形封面。
    var usesVinylCover: Bool { self == .vinyl }

    /// 是否收起次要控制（音量行、车载/睡眠/均衡器/AirPlay、
    /// 接下来播放条、迷你条上一首/下一首）。
    var hidesSecondaryControls: Bool { self == .minimal }
}

// MARK: - 黑胶唱片封面

/// 黑胶样式封面：播放时唱片匀速旋转、暂停停在当前角度（恢复后
/// 连续不跳），外圈进度环随播放进度增长，唱臂随进度从外圈向
/// 内圈移动、暂停时抬起。进度走 model.clock，与进度条同源。
struct EchoVinylCover: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var clock: PlaybackClock
    let track: PlaybackCore.Track
    let side: CGFloat
    let isCurrent: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pausedAt: Date?
    @State private var pausedTotal: Double = 0

    init(model: AppModel, track: PlaybackCore.Track,
         side: CGFloat, isCurrent: Bool) {
        self.model = model
        self.track = track
        self.side = side
        self.isCurrent = isCurrent
        self._clock = ObservedObject(wrappedValue: model.clock)
    }

    private var progress: Double {
        guard isCurrent, clock.duration.isFinite, clock.duration > 0,
              clock.position.isFinite else { return 0 }
        return min(max(clock.position / clock.duration, 0), 1)
    }

    var body: some View {
        let spinning = isCurrent && model.isPlaying && !reduceMotion
        TimelineView(.animation(minimumInterval: 1 / 30,
                                paused: !spinning)) { context in
            // 扣掉累计暂停时长，恢复播放时角度接续，不跳回起点。
            let elapsed = context.date.timeIntervalSinceReferenceDate
                - pausedTotal
            let angle = (elapsed * 22).truncatingRemainder(dividingBy: 360)
            ZStack {
                Circle()
                    .stroke(.white.opacity(0.14), lineWidth: 3)
                    .padding(3)
                Circle()
                    .trim(from: 0, to: max(0.001, progress))
                    .stroke(
                        AngularGradient(
                            colors: [Color.accentColor,
                                     .white.opacity(0.85),
                                     Color.accentColor],
                            center: .center),
                        style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(3)
                ZStack {
                    Circle()
                        .fill(RadialGradient(
                            colors: [Color(white: 0.18),
                                     Color(white: 0.06),
                                     Color(white: 0.12)],
                            center: .center,
                            startRadius: side * 0.08,
                            endRadius: side * 0.46))
                    ForEach([0.25, 0.33, 0.41, 0.46], id: \.self) { ratio in
                        Circle()
                            .strokeBorder(.white.opacity(0.055),
                                          lineWidth: 0.6)
                            .frame(width: side * ratio * 1.8,
                                   height: side * ratio * 1.8)
                    }
                    CoverView(model: model, track: track,
                              cornerRadius: side * 0.32)
                        .frame(width: side * 0.58, height: side * 0.58)
                        .clipShape(Circle())
                        .overlay {
                            Circle()
                                .strokeBorder(.white.opacity(0.22),
                                              lineWidth: 0.8)
                        }
                    Circle()
                        .fill(Color(white: 0.08))
                        .frame(width: side * 0.055, height: side * 0.055)
                        .overlay {
                            Circle()
                                .strokeBorder(.white.opacity(0.4),
                                              lineWidth: 0.6)
                        }
                }
                .frame(width: side * 0.88, height: side * 0.88)
                .rotationEffect(.degrees(angle))
                .shadow(color: .black.opacity(0.45), radius: 18, y: 8)
                tonearm(progress: progress, side: side,
                        lifted: !isCurrent || !model.isPlaying)
            }
            .frame(width: side, height: side)
        }
        .onChange(of: spinning) { _, active in
            if active {
                if let pausedAt {
                    pausedTotal += Date().timeIntervalSince(pausedAt)
                    self.pausedAt = nil
                }
            } else {
                pausedAt = Date()
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func tonearm(progress: Double, side: CGFloat,
                         lifted: Bool) -> some View {
        // 外圈 → 内圈平滑摆动，暂停时抬起一点。
        let angle = -16 + progress * 28 + (lifted ? -9 : 0)
        return ZStack(alignment: .topTrailing) {
            Circle()
                .fill(Color(white: 0.75))
                .frame(width: side * 0.08, height: side * 0.08)
                .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
            RoundedRectangle(cornerRadius: 2)
                .fill(LinearGradient(colors: [Color(white: 0.92),
                                              Color(white: 0.52)],
                                     startPoint: .leading,
                                     endPoint: .trailing))
                .frame(width: side * 0.025, height: side * 0.44)
                .offset(x: -side * 0.032, y: side * 0.045)
            RoundedRectangle(cornerRadius: 2)
                .fill(Color(white: 0.86))
                .frame(width: side * 0.05, height: side * 0.085)
                .offset(x: -side * 0.032, y: side * 0.47)
        }
        .padding(side * 0.04)
        .rotationEffect(.degrees(angle), anchor: .topTrailing)
        .animation(.easeInOut(duration: 0.35), value: angle)
        .allowsHitTesting(false)
    }
}

/// 迷你条 / 设置预览里的黑胶缩略封面：与播放页同样的
/// 暂停停转、恢复连续旋转逻辑，播放状态实时联动。
struct EchoMiniVinylCover: View {
    @ObservedObject var model: AppModel
    let track: PlaybackCore.Track
    let side: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pausedAt: Date?
    @State private var pausedTotal: Double = 0

    var body: some View {
        let spinning = model.isPlaying && !reduceMotion
        TimelineView(.animation(minimumInterval: 1 / 30,
                                paused: !spinning)) { context in
            let elapsed = context.date.timeIntervalSinceReferenceDate
                - pausedTotal
            let angle = (elapsed * 24).truncatingRemainder(dividingBy: 360)
            ZStack {
                Circle().fill(Color(white: 0.08))
                Circle()
                    .strokeBorder(.white.opacity(0.14), lineWidth: 0.6)
                    .padding(1)
                CoverView(model: model, track: track,
                          cornerRadius: side * 0.5)
                    .frame(width: side * 0.64, height: side * 0.64)
                    .clipShape(Circle())
                Circle()
                    .fill(Color(white: 0.08))
                    .frame(width: side * 0.14, height: side * 0.14)
            }
            .frame(width: side, height: side)
            .rotationEffect(.degrees(angle))
        }
        .onChange(of: spinning) { _, active in
            if active {
                if let pausedAt {
                    pausedTotal += Date().timeIntervalSince(pausedAt)
                    self.pausedAt = nil
                }
            } else {
                pausedAt = Date()
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - 样式背景层

/// 叠加在播放页封面取色渐变之上的样式层：随播放状态、进度、
/// 主题色变化。经典不加层，保持现在的样子；沉浸歌词的流动
/// 背景本体在歌词舞台里，这里只补呼吸光晕强化沉浸感。
struct EchoStyleBackdrop: View {
    let style: EchoPlayerStyle
    let colors: [Color]
    // 不观察时钟：背景层不随进度 tick 重绘（极简全屏模糊/黑胶细纹
    // 每 tick 重画会把主线程拖到看门狗杀进程）。进度光带单独观察。
    let clock: PlaybackClock
    let isPlaying: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            switch style {
            case .classic:
                EmptyView()

            case .vinyl:
                RadialGradient(
                    colors: [Color(white: 0.26).opacity(0.55), .clear],
                    center: .top, startRadius: 0, endRadius: 420)
                // 唱片细纹：极淡同心圆，呼应黑胶质感。
                ForEach(Array(stride(from: 140, to: 900, by: 62)),
                        id: \.self) { diameter in
                    Circle()
                        .strokeBorder(.white.opacity(0.025), lineWidth: 0.6)
                        .frame(width: CGFloat(diameter),
                               height: CGFloat(diameter))
                }
                // 底部进度光带随播放进度增长，与唱片进度环同步。
                EchoVinylProgressBand(clock: clock)

            case .minimal:
                // 压暗取色渐变，只留一条主题色细线，安静克制。
                LinearGradient(
                    colors: [Color(white: 0.14), Color(white: 0.08)],
                    startPoint: .top, endPoint: .bottom)
                    .opacity(0.62)
                Rectangle()
                    .fill(LinearGradient(
                        colors: [.clear,
                                 Color.accentColor.opacity(0.18),
                                 .clear],
                        startPoint: .leading, endPoint: .trailing))
                    .frame(height: 1)

            case .immersive:
                RadialGradient(
                    colors: [(colors.first ?? Color.accentColor)
                                .opacity(isPlaying ? 0.55 : 0.32),
                             .clear],
                    center: .top, startRadius: 20,
                    endRadius: isPlaying && !reduceMotion ? 540 : 460)
                RadialGradient(
                    colors: [Color.accentColor
                                .opacity(isPlaying ? 0.22 : 0.12),
                             .clear],
                    center: .bottomTrailing, startRadius: 0,
                    endRadius: 420)
                    .animation(.easeInOut(duration: 0.5), value: isPlaying)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        // 不用 repeatForever 状态动画：样式切换时视图被移除，
        // 无限动画事务残留会让 AttributeGraph 反复失效重算。
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.8),
                   value: isPlaying)
    }
}

/// 黑胶底部进度光带：只有这一小条观察时钟。
private struct EchoVinylProgressBand: View {
    @ObservedObject var clock: PlaybackClock

    private var progress: Double {
        guard clock.duration.isFinite, clock.duration > 0,
              clock.position.isFinite else { return 0 }
        return min(max(clock.position / clock.duration, 0), 1)
    }

    var body: some View {
        GeometryReader { geo in
            Rectangle()
                .fill(LinearGradient(
                    colors: [Color.accentColor,
                             .white.opacity(0.75)],
                    startPoint: .leading, endPoint: .trailing))
                .frame(width: max(0, geo.size.width) * CGFloat(progress),
                       height: 2)
                .frame(maxWidth: .infinity, maxHeight: .infinity,
                       alignment: .bottom)
        }
    }
}

// MARK: - 律动频谱（迷你条沉浸样式 / 设置预览）

/// 随播放跳动的主题色频谱条：暂停即落回静止高度。
struct EchoStyleSpectrum: View {
    let isPlaying: Bool
    var tint: Color = .accentColor
    var count: Int = 5
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let factors: [CGFloat] = [0.55, 0.95, 0.65, 1.0, 0.45, 0.8]

    var body: some View {
        // TimelineView 驱动，不用 repeatForever 状态动画（切换样式
        // 移除视图时无限动画残留是闪退/卡死来源）。
        TimelineView(.animation(minimumInterval: 1 / 20,
                                paused: !isPlaying || reduceMotion)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 2.5) {
                ForEach(0..<min(count, factors.count), id: \.self) { index in
                    let wave = isPlaying && !reduceMotion
                        ? 0.5 + 0.5 * sin(t * 7 + Double(index) * 1.3)
                        : 0
                    Capsule()
                        .fill(tint)
                        .frame(width: 2.5,
                               height: 3 + 8 * factors[index] * CGFloat(wave))
                }
            }
            .frame(height: 11)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - 外观设置：预览 + 选择器

/// 外观设置里的实时预览：用当前歌曲封面（没有正在播放时用
/// 占位音符）按所选样式画迷你播放器样子，播放中黑胶会转、
/// 沉浸频谱会跳，与播放页/迷你条同一状态源。
struct EchoPlayerStylePreview: View {
    @ObservedObject var model: AppModel
    let style: EchoPlayerStyle

    var body: some View {
        HStack(spacing: 12) {
            previewCover
            VStack(alignment: .leading, spacing: 3) {
                Text(model.currentTrack?.title ?? "EchoNest")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(model.currentTrack?.artist ?? style.displayName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if style == .immersive {
                        EchoStyleSpectrum(isPlaying: model.isPlaying)
                    }
                }
                if style == .immersive {
                    Text("歌词为主 · 封面缩小")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if style != .minimal {
                Image(systemName: "backward.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(Color.accentColor, in: Circle())
            if style != .minimal {
                Image(systemName: "forward.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("播放器样式预览：\(style.displayName)")
    }

    @ViewBuilder
    private var previewCover: some View {
        if style.usesVinylCover, let track = model.currentTrack {
            EchoMiniVinylCover(model: model, track: track, side: 52)
        } else if style.usesVinylCover {
            ZStack {
                Circle().fill(Color(white: 0.1))
                Image(systemName: "music.note")
                    .foregroundStyle(.white.opacity(0.85))
                Circle()
                    .fill(Color(white: 0.08))
                    .frame(width: 7, height: 7)
            }
            .frame(width: 46, height: 46)
        } else {
            CoverView(model: model, track: model.currentTrack,
                      cornerRadius: style == .immersive ? 18
                          : (style == .minimal ? 14 : 9))
                .frame(width: style == .immersive ? 36 : 46,
                       height: style == .immersive ? 36 : 46)
                .clipShape(style == .immersive
                           ? AnyShape(Circle())
                           : AnyShape(RoundedRectangle(cornerRadius: 14)))
        }
    }
}

/// 外观设置里的四样式选择网格：选中即写入同一份 @AppStorage，
/// 播放页与迷你条立即同步。
struct EchoPlayerStyleSelector: View {
    @Binding var selection: EchoPlayerStyle

    var body: some View {
        // 不用 LazyVGrid：它在 Form/List 里高度变化时（切换样式
        // 预览变高）会触发列表布局崩溃。用普通两行排版。
        VStack(spacing: 10) {
            ForEach(Array(stride(from: 0,
                                 to: EchoPlayerStyle.allCases.count,
                                 by: 2)), id: \.self) { rowStart in
              HStack(spacing: 10) {
                ForEach(Array(EchoPlayerStyle.allCases[rowStart..<min(rowStart + 2, EchoPlayerStyle.allCases.count)])) { style in
                Button {
                    selection = style
                    echoSelectionHaptic()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: style.symbol)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(
                                selection == style
                                    ? Color.white : Color.accentColor)
                            .frame(width: 34, height: 34)
                            .background(
                                selection == style
                                    ? AnyShapeStyle(Color.accentColor)
                                    : AnyShapeStyle(
                                        Color.accentColor.opacity(0.12)),
                                in: RoundedRectangle(
                                    cornerRadius: 10,
                                    style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(style.displayName)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text(style.subtitle)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if selection == style {
                            Image(systemName: "checkmark")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .padding(10)
                    .background(
                        Color.primary.opacity(0.04),
                        in: RoundedRectangle(cornerRadius: 14,
                                             style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14,
                                         style: .continuous)
                            .strokeBorder(
                                selection == style
                                    ? Color.accentColor.opacity(0.55)
                                    : EchoTheme.hairline,
                                lineWidth: selection == style ? 1.2 : 0.6)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(
                    selection == style
                        ? AccessibilityTraits.isSelected
                        : AccessibilityTraits())
                }
              }
            }
        }
        .padding(.vertical, 4)
    }
}
