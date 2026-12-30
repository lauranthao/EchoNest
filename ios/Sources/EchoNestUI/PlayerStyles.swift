import PlaybackCore
import SwiftUI

// MARK: - 播放器样式

/// 播放器视觉样式。一处切换，播放页 / 迷你条 / 外观设置同步生效；
/// 每种样式都与播放状态、播放进度、封面取色和主题色实时联动。
enum EchoPlayerStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case classic
    case vinyl
    case immersive
    case minimal
    case neon

    static let storageKey = "echonest.player.style"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .classic:   return "经典玻璃"
        case .vinyl:     return "黑胶唱片"
        case .immersive: return "沉浸歌词"
        case .minimal:   return "极简留白"
        case .neon:      return "流光律动"
        }
    }

    var subtitle: String {
        switch self {
        case .classic:   return "封面取色 · 柔光渐变"
        case .vinyl:     return "唱盘旋转 · 唱针随进度"
        case .immersive: return "歌词优先 · 呼吸光晕"
        case .minimal:   return "小封面 · 安静克制"
        case .neon:      return "主题色流光 · 频谱"
        }
    }

    var symbol: String {
        switch self {
        case .classic:   return "square.stack.3d.up.fill"
        case .vinyl:     return "opticaldisc.fill"
        case .immersive: return "quote.bubble.fill"
        case .minimal:   return "circle.dashed"
        case .neon:      return "waveform.path.ecg"
        }
    }

    /// 切换样式时是否自动展开歌词页（用户仍可手动切回封面）。
    var prefersLyrics: Bool { self == .immersive }

    /// 是否以黑胶唱片替代方形封面。
    var usesVinylCover: Bool { self == .vinyl }

    /// 是否给封面留出更多呼吸边距。
    var usesCompactCover: Bool { self == .minimal }

    /// 头部是否显示随播放律动的频谱条。
    var showsSpectrum: Bool { self == .neon || self == .immersive }
}

// MARK: - 黑胶唱片封面

/// 黑胶样式封面：播放时唱片匀速旋转、暂停停在当前角度（恢复后连续不跳），
/// 外圈进度环随播放进度增长，唱臂随进度从外圈向内圈移动，暂停时抬起。
struct EchoVinylCover: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var clock: PlaybackClock
    let track: PlaybackCore.Track
    let side: CGFloat
    let isCurrent: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pausedAt: Date?
    @State private var pausedTotal: Double = 0

    init(model: AppModel, track: Track, side: CGFloat, isCurrent: Bool) {
        self.model = model
        self.track = track
        self.side = side
        self.isCurrent = isCurrent
        self._clock = ObservedObject(wrappedValue: model.clock)
    }

    private var progress: Double {
        guard clock.duration > 0 else { return 0 }
        return min(max(clock.position / clock.duration, 0), 1)
    }

    var body: some View {
        let spinning = isCurrent && model.isPlaying && !reduceMotion
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !spinning)) { context in
            // 扣掉累计暂停时长，恢复播放时角度接续，不会突然跳回起点。
            let elapsed = context.date.timeIntervalSinceReferenceDate - pausedTotal
            let angle = (elapsed * 22).truncatingRemainder(dividingBy: 360)
            ZStack {
                Circle()
                    .stroke(.white.opacity(0.14), lineWidth: 3)
                    .padding(3)
                Circle()
                    .trim(from: 0, to: max(0.001, progress))
                    .stroke(
                        AngularGradient(
                            colors: [Color.accentColor, .white.opacity(0.85), Color.accentColor],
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
                            .strokeBorder(.white.opacity(0.055), lineWidth: 0.6)
                            .frame(width: side * ratio * 1.8,
                                   height: side * ratio * 1.8)
                    }
                    CoverView(model: model, track: track,
                              cornerRadius: side * 0.32)
                        .frame(width: side * 0.58, height: side * 0.58)
                        .clipShape(Circle())
                        .overlay {
                            Circle()
                                .strokeBorder(.white.opacity(0.22), lineWidth: 0.8)
                        }
                    Circle()
                        .fill(Color(white: 0.08))
                        .frame(width: side * 0.055, height: side * 0.055)
                        .overlay {
                            Circle()
                                .strokeBorder(.white.opacity(0.4), lineWidth: 0.6)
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
        .onChange(of: spinning) { active in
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

/// 迷你条里的黑胶缩略封面：与播放页同样的暂停/恢复连续旋转逻辑。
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
            let elapsed = context.date.timeIntervalSinceReferenceDate - pausedTotal
            let angle = (elapsed * 24).truncatingRemainder(dividingBy: 360)
            ZStack {
                Circle()
                    .fill(Color(white: 0.08))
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
        .onChange(of: spinning) { active in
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

/// 叠加在播放页取色渐变之上的样式层：随播放状态、进度、主题色变化。
struct EchoStyleBackdrop: View {
    let style: EchoPlayerStyle
    let colors: [Color]
    @ObservedObject var clock: PlaybackClock
    let isPlaying: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var breathing = false

    private var progress: Double {
        guard clock.duration > 0 else { return 0 }
        return min(max(clock.position / clock.duration, 0), 1)
    }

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

            case .immersive:
                RadialGradient(
                    colors: [(colors.first ?? Color.accentColor)
                                .opacity(isPlaying ? 0.55 : 0.32),
                             .clear],
                    center: .top, startRadius: 20,
                    endRadius: breathing && !reduceMotion ? 540 : 460)
                RadialGradient(
                    colors: [Color.accentColor.opacity(isPlaying ? 0.22 : 0.12),
                             .clear],
                    center: .bottomTrailing, startRadius: 0, endRadius: 420)
                    .animation(.easeInOut(duration: 0.5), value: isPlaying)

            case .minimal:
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

            case .neon:
                // 双色流光随播放进度在画面里缓慢迁移，暂停即定格。
                RadialGradient(
                    colors: [Color.accentColor.opacity(isPlaying ? 0.44 : 0.24),
                             .clear],
                    center: UnitPoint(x: CGFloat(0.18 + progress * 0.64),
                                      y: 0.22),
                    startRadius: 0, endRadius: 380)
                RadialGradient(
                    colors: [(colors.first ?? .indigo).opacity(0.32), .clear],
                    center: UnitPoint(x: CGFloat(0.82 - progress * 0.64),
                                      y: 0.78),
                    startRadius: 0, endRadius: 360)
                GeometryReader { geo in
                    Rectangle()
                        .fill(LinearGradient(
                            colors: [Color.accentColor, .white.opacity(0.75)],
                            startPoint: .leading, endPoint: .trailing))
                        .frame(width: geo.size.width * CGFloat(progress),
                               height: 2)
                        .frame(maxWidth: .infinity, maxHeight: .infinity,
                               alignment: .bottom)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { updateBreathing() }
        .onChange(of: isPlaying) { _ in updateBreathing() }
    }

    private func updateBreathing() {
        guard isPlaying, style == .immersive, !reduceMotion else {
            breathing = false
            return
        }
        withAnimation(.easeInOut(duration: 3.2)
            .repeatForever(autoreverses: true)) {
            breathing = true
        }
    }
}

// MARK: - 律动频谱

/// 随播放跳动的主题色频谱条：供流光 / 沉浸样式与样式入口使用。
struct EchoStyleSpectrum: View {
    let isPlaying: Bool
    var tint: Color = .accentColor
    var count: Int = 5
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase = false
    private let factors: [CGFloat] = [0.55, 0.95, 0.65, 1.0, 0.45, 0.8]

    var body: some View {
        HStack(alignment: .bottom, spacing: 2.5) {
            ForEach(0..<min(count, factors.count), id: \.self) { index in
                Capsule()
                    .fill(tint)
                    .frame(width: 2.5,
                           height: phase && isPlaying
                               ? 11 * factors[index]
                               : 3)
            }
        }
        .frame(height: 11)
        .onAppear { start() }
        .onChange(of: isPlaying) { _ in start() }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func start() {
        guard isPlaying, !reduceMotion else {
            phase = false
            return
        }
        withAnimation(.easeInOut(duration: 0.42 + Double(count) * 0.03)
            .repeatForever(autoreverses: true)) {
            phase = true
        }
    }
}

// MARK: - 样式选择器

/// 播放页弹层里的样式网格：选中即生效，与外观设置页共用同一份偏好。
struct EchoPlayerStyleSelector: View {
    @Binding var selection: EchoPlayerStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("播放器样式")
                .font(.headline)
            Text("与播放、进度、歌词和主题色实时联动")
                .font(.caption)
                .foregroundStyle(.secondary)
            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 10),
                          GridItem(.flexible(), spacing: 10)],
                spacing: 10) {
                ForEach(EchoPlayerStyle.allCases) { style in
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
        .padding(16)
        .frame(width: 340)
    }
}
