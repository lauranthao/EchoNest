import PlaybackCore
import SwiftUI

// MARK: - 播放键焦点光环

/// 播放键柔和光环：播放时缓慢呼吸，暂停时收起。
/// 纯装饰，不拦截触摸，尊重系统「减弱动态效果」。
struct EchoPlayFocusHalo: View {
    let isActive: Bool
    var diameter: CGFloat = 92
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var breathing = false

    var body: some View {
        Circle()
            .fill(
                RadialGradient(colors: [
                    .white.opacity(isActive ? 0.20 : 0),
                    .white.opacity(isActive ? 0.06 : 0),
                    .clear
                ], center: .center, startRadius: 0, endRadius: diameter / 2)
            )
            .frame(width: diameter, height: diameter)
            .scaleEffect(breathing && !reduceMotion ? 1.06 : 0.96)
            .opacity(isActive ? 1 : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear { updateBreathing() }
            .onChange(of: isActive) { _ in updateBreathing() }
    }

    private func updateBreathing() {
        guard isActive, !reduceMotion else {
            breathing = false
            return
        }
        withAnimation(.easeInOut(duration: 2.4).repeatForever(autoreverses: true)) {
            breathing = true
        }
    }
}

// MARK: - 激活态小圆点

/// 随机 / 循环等开关型播控的激活指示（Apple Music 同款小圆点）。
struct EchoActiveDot: View {
    let isActive: Bool
    var body: some View {
        Circle()
            .fill(.white)
            .frame(width: 4, height: 4)
            .opacity(isActive ? 0.9 : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

// MARK: - 正在播放指示条

/// 三条随播放跳动的小竖条，装饰「正在播放」状态。
struct EchoPlayingBars: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase = false
    private let heights: [CGFloat] = [7, 10, 5]

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<3, id: \.self) { index in
                Capsule()
                    .fill(.white.opacity(0.75))
                    .frame(width: 2.5,
                           height: phase ? heights[index] : heights[index] * 0.45)
            }
        }
        .frame(height: 10)
        .onAppear { start() }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func start() {
        guard !reduceMotion else { return }
        withAnimation(.easeInOut(duration: 0.6).repeatForever(autoreverses: true)) {
            phase = true
        }
    }
}

// MARK: - 队列页「正在播放」卡片

/// 待播清单顶部的当前曲目卡片：给队列一个上下文锚点，
/// 点按回到封面继续看播放页。
struct EchoNowPlayingCard: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var clock: PlaybackClock
    @AppStorage(EchoPlayerStyle.storageKey)
    private var playerStyle: EchoPlayerStyle = .classic
    let track: PlaybackCore.Track
    var onTap: () -> Void = {}

    init(model: AppModel, track: Track, onTap: @escaping () -> Void = {}) {
        self.model = model
        self._clock = ObservedObject(wrappedValue: model.clock)
        self.track = track
        self.onTap = onTap
    }

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Group {
                        if playerStyle.usesVinylCover {
                            CoverView(model: model, track: track,
                                      cornerRadius: 26)
                                .clipShape(Circle())
                                .overlay {
                                    Circle().strokeBorder(
                                        .white.opacity(0.18), lineWidth: 0.8)
                                }
                        } else {
                            CoverView(model: model, track: track,
                                      cornerRadius: 10)
                                .clipShape(RoundedRectangle(
                                    cornerRadius: 10, style: .continuous))
                        }
                    }
                    .frame(width: 52, height: 52)
                    .shadow(color: .black.opacity(0.25), radius: 6, y: 3)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("正在播放")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white.opacity(0.55))
                            if model.isPlaying {
                                EchoPlayingBars()
                            }
                        }
                        Text(track.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(track.artist)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.6))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.4))
                }
                // 队列页也能一眼看到当前播放进度，不必切回封面。
                if clock.duration > 0 {
                    GeometryReader { geo in
                        let fraction = min(max(clock.position / clock.duration, 0), 1)
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.14))
                            Capsule()
                                .fill(LinearGradient(
                                    colors: playerStyle == .neon
                                        || playerStyle == .immersive
                                        ? [Color.accentColor, .white.opacity(0.85)]
                                        : [.white, .white.opacity(0.65)],
                                    startPoint: .leading, endPoint: .trailing))
                                .frame(width: max(4, geo.size.width * CGFloat(fraction)))
                        }
                    }
                    .frame(height: 3)
                    .accessibilityHidden(true)
                }
            }
            .padding(12)
            .background(.white.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(.white.opacity(0.10), lineWidth: 0.6)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("正在播放：\(track.title)，\(track.artist)")
        .accessibilityHint("回到封面")
    }
}

// MARK: - 睡眠定时剩余徽标

/// 睡眠定时开启时在底栏按钮上显示剩余时长，不必再点开面板确认。
struct EchoSleepRemainingBadge: View {
    let endDate: Date?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            if let endDate {
                let remaining = max(0, endDate.timeIntervalSince(context.date))
                Text(Self.text(remaining))
                    .font(.caption2.monospacedDigit().weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.accentColor, in: Capsule())
                    .overlay {
                        Capsule().strokeBorder(.white.opacity(0.25), lineWidth: 0.5)
                    }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    static func text(_ seconds: Double) -> String {
        let minutes = Int(seconds / 60)
        if minutes >= 60 { return "\(minutes / 60)h\(minutes % 60)m" }
        return "\(max(1, minutes))m"
    }
}

// MARK: - 玻璃质感图标按钮

/// 播放页头部「更多」等入口的统一玻璃按钮：
/// 细描边 + 浅白底，按压时缩放反馈。
struct EchoGlassIconButton: View {
    let systemName: String
    var side: CGFloat = 40
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: systemName)
            .font(.title3.weight(.semibold))
            .foregroundStyle(.white)
            .frame(width: side, height: side)
            .background(.white.opacity(0.10),
                        in: RoundedRectangle(cornerRadius: side * 0.3,
                                             style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: side * 0.3, style: .continuous)
                    .strokeBorder(.white.opacity(0.14), lineWidth: 0.6)
            }
            .contentShape(Rectangle())
    }
}
