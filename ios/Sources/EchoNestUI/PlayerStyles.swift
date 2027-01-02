import Foundation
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
        case .minimal: return "大封面 · 底部玻璃条"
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
    private static let idleClock = PlaybackClock()
    @ObservedObject var model: AppModel
    @ObservedObject private var clock: PlaybackClock
    let track: PlaybackCore.Track
    let side: CGFloat
    let isCurrent: Bool
    init(model: AppModel, track: PlaybackCore.Track,
         side: CGFloat, isCurrent: Bool) {
        self.model = model
        self.track = track
        self.side = side
        self.isCurrent = isCurrent
        self._clock = ObservedObject(wrappedValue: isCurrent ? model.clock : Self.idleClock)
    }

    private var progress: Double {
        guard isCurrent, clock.duration.isFinite, clock.duration > 0,
              clock.position.isFinite else { return 0 }
        return min(max(clock.position / clock.duration, 0), 1)
    }

    var body: some View {
        return ZStack {
                Circle()
                    .stroke(.white.opacity(0.14), lineWidth: 3)
                    .padding(3)
                Circle()
                    .trim(from: 0, to: max(0.001, progress))
                    .stroke(
                        AngularGradient(
                            colors: [EchoTheme.accent,
                                     .white.opacity(0.85),
                                     EchoTheme.accent],
                            center: .center),
                        style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(3)
                // 只有唱片本体进 TimelineView 平滑旋转，
                // 进度环/唱臂仍走时钟 tick，不带全页重画。
                EchoVinylDisc(model: model, track: track, side: side,
                              isCurrent: isCurrent,
                              isPlaying: model.isPlaying,
                              position: clock.position)
                    .shadow(color: .black.opacity(0.45),
                            radius: 18, y: 8)
                tonearm(progress: progress, side: side,
                        lifted: !isCurrent || !model.isPlaying)
            }
            .frame(width: side, height: side)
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
        .allowsHitTesting(false)
    }
}

/// 黑胶唱片本体：TimelineView(.animation) 逐帧平滑旋转。
/// 角度用锚点推导（锚点时刻 + 锚点角度 + 流逝×转速），
/// 暂停时把当前角度定格为新锚点，恢复从原地继续不跳；
/// 切歌/拖动进度（位置与预期差 >2 秒）重新对齐播放位置。
/// 只包唱片小视图，暂停/非当前曲目时 TimelineView 停表，
/// 不拖全页重画。转速 22.5°/秒（16 秒一圈）。
private struct EchoVinylDisc: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var model: AppModel
    let track: PlaybackCore.Track
    let side: CGFloat
    let isCurrent: Bool
    let isPlaying: Bool
    let position: Double
    @State private var anchorDate = Date()
    @State private var anchorAngle: Double = 0

    private var spinning: Bool {
        isCurrent && isPlaying && !reduceMotion && scenePhase == .active
    }

    private func angle(at date: Date) -> Double {
        guard spinning else { return anchorAngle }
        let elapsed = max(0, date.timeIntervalSince(anchorDate))
        return (anchorAngle + elapsed * 22.5)
            .truncatingRemainder(dividingBy: 360)
    }

    private func reanchor(angle: Double) {
        anchorAngle = angle.truncatingRemainder(dividingBy: 360)
        anchorDate = Date()
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0,
                                paused: !spinning)) { context in
            disc.rotationEffect(.degrees(angle(at: context.date)))
        }
        .frame(width: side * 0.88, height: side * 0.88)
        .onAppear {
            reanchor(angle: isCurrent && position.isFinite
                     ? position * 22.5 : 0)
        }
        .onChange(of: track.id) { _, newID in
            _ = newID
            reanchor(angle: isCurrent && position.isFinite
                     ? position * 22.5 : 0)
        }
        .onChange(of: spinning) { wasSpinning, _ in
            // 停转前把已转过的角度记下来，暂停或回前台不跳角度。
            let turned = wasSpinning ? max(0, Date().timeIntervalSince(anchorDate)) * 22.5 : 0
            reanchor(angle: anchorAngle + turned)
        }
        .onChange(of: position) { _, newPosition in
            // 拖动进度/切歌后位置跳变：角度对齐新位置；
            // 正常播放 tick 与预期接近，不打断平滑旋转。
            guard isCurrent, newPosition.isFinite else { return }
            let expected = anchorAngle
                + (spinning
                   ? max(0, Date().timeIntervalSince(anchorDate)) * 22.5
                   : 0)
            let target = newPosition * 22.5
            var diff = (target - expected)
                .truncatingRemainder(dividingBy: 360)
            if diff > 180 { diff -= 360 }
            if diff < -180 { diff += 360 }
            if abs(diff) > 45 { reanchor(angle: target) }
        }
    }

    private var disc: some View {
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
    }
}

/// 迷你条 / 设置预览里的黑胶缩略封面：与播放页同样的
/// 暂停停转、恢复连续旋转逻辑，播放状态实时联动。
struct EchoMiniVinylCover: View {
    @ObservedObject var model: AppModel
    let track: PlaybackCore.Track
    let side: CGFloat

    var body: some View {
        // 静态黑胶缩略图：迷你条挂在系统 accessory 里，
        // 不放 TimelineView 动画调度（切换闪退嫌疑）。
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

    var body: some View {
        ZStack {
            EchoFlowBackdrop(colors: colors, isPlaying: isPlaying,
                             dim: style == .vinyl ? 0.55 : (style == .minimal ? 0.30 : (style == .classic ? 0.22 : 0.40)))
            switch style {
            case .classic:
                EmptyView()

            case .vinyl:
                RadialGradient(
                    colors: [Color(white: 0.26).opacity(0.55), .clear],
                    center: .top, startRadius: 0, endRadius: 420)
                // 唱片细纹：极淡同心圆，呼应黑胶质感。
                // 必须挂 overlay 不参与布局：直径到 838 的圆直接放
                // ZStack 会把背景撑宽，播放页 ZStack 居中后舞台整体
                // 左移，歌词左半截出屏（黑胶歌词错位根子）。
                Color.clear.overlay {
                    ForEach(Array(stride(from: 140, to: 900, by: 62)),
                            id: \.self) { diameter in
                        Circle()
                            .strokeBorder(.white.opacity(0.025),
                                          lineWidth: 0.6)
                            .frame(width: CGFloat(diameter),
                                   height: CGFloat(diameter))
                    }
                }
                .clipped()
                // 底部进度光带随播放进度增长，与唱片进度环同步。
                EchoVinylProgressBand(clock: clock)

            case .minimal:
                // 压暗取色渐变，只留一条主题色细线，安静克制。
                // 轻压暗保白字，封面取色渐变透出来。
                LinearGradient(
                    colors: [Color.black.opacity(0.18),
                             Color.black.opacity(0.42)],
                    startPoint: .top, endPoint: .bottom)
                Rectangle()
                    .fill(LinearGradient(
                        colors: [.clear,
                                 EchoTheme.accent.opacity(0.18),
                                 .clear],
                        startPoint: .leading, endPoint: .trailing))
                    .frame(height: 1)
                    // 只定高度时 ZStack 默认居中，细线会跑到屏幕正中；
                    // 显式贴顶，才是设计里的顶部高光。
                    .frame(maxWidth: .infinity, maxHeight: .infinity,
                           alignment: .top)

            case .immersive:
                RadialGradient(
                    colors: [(colors.first ?? EchoTheme.accent)
                                .opacity(isPlaying ? 0.55 : 0.32),
                             .clear],
                    center: .top, startRadius: 20,
                    endRadius: isPlaying ? 540 : 460)
                RadialGradient(
                    colors: [EchoTheme.accent
                                .opacity(isPlaying ? 0.22 : 0.12),
                             .clear],
                    center: .bottomTrailing, startRadius: 0,
                    endRadius: 420)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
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
                    colors: [EchoTheme.accent,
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
    var tint: Color = EchoTheme.accent
    var count: Int = 5
    private let factors: [CGFloat] = [0.55, 0.95, 0.65, 1.0, 0.45, 0.8]

    var body: some View {
        // 静态频谱条：不用 TimelineView 动画调度（切换闪退嫌疑），
        // 播放/暂停只改高度与透明度。
        HStack(alignment: .bottom, spacing: 2.5) {
            ForEach(0..<min(count, factors.count), id: \.self) { index in
                Capsule()
                    .fill(tint)
                    .frame(width: 2.5,
                           height: isPlaying
                               ? 3 + 8 * factors[index] : 3)
            }
        }
        .frame(height: 11)
        .opacity(isPlaying ? 1 : 0.45)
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
            Image(systemName: model.isPlaying ? "pause.fill" : "play.fill").contentTransition(.symbolEffect(.replace))
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(EchoTheme.accent, in: Circle())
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
            // 圆角与外层裁切用同一个值：之前 classic 传 9 却按 14 裁，
            // 预览里的封面圆角和实际样式对不上。
            let radius: CGFloat = style == .immersive ? 18
                : (style == .minimal ? 14 : 9)
            CoverView(model: model, track: model.currentTrack,
                      cornerRadius: radius)
                .frame(width: style == .immersive ? 36 : 46,
                       height: style == .immersive ? 36 : 46)
                .clipShape(RoundedRectangle(cornerRadius: radius,
                                            style: .continuous))
        }
    }
}

/// 外观设置里的四样式选择网格：选中即写入同一份 @AppStorage，
/// 播放页与迷你条立即同步。
struct EchoPlayerStyleSelector: View {
    @Binding var selection: EchoPlayerStyle

    var body: some View {
        // 原生 Picker：与同页主题选择器同一种 Form 控件。
        // 自定义按钮网格在 Form 里切换时整表重排，是闪退嫌疑，删掉。
        Picker("播放器样式", selection: $selection) {
            ForEach(EchoPlayerStyle.allCases) { style in
                Label(style.displayName, systemImage: style.symbol)
                    .tag(style)
            }
        }
        .pickerStyle(.inline)
        .labelsHidden()
    }
}

// MARK: - 崩溃/卡死记录（诊断）

/// App 内崩溃记录：未捕获异常写 Documents/crash.log；
/// 前台运行标记未清就再次启动 = 上次异常退出（被系统杀/卡死/
/// 手动划掉），启动时提示，设置→关于→崩溃日志可看可分享。
enum EchoCrashLog {
    private static var installed = false
    private static let runningKey = "echonest.crashlog.running"
    private(set) static var previousAbnormalExit = false

    static var fileURL: URL {
        FileManager.default.urls(for: .documentDirectory,
                                 in: .userDomainMask)[0]
            .appendingPathComponent("crash.log")
    }

    static func install() {
        guard !installed else { return }
        installed = true
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: runningKey) {
            previousAbnormalExit = true
            append("上次异常退出（无异常记录，疑似被系统杀/卡死/手动划掉）"
                   + " 当时样式="
                   + (defaults.string(forKey: EchoPlayerStyle.storageKey)
                      ?? "classic"))
        }
        defaults.set(true, forKey: runningKey)
        NSSetUncaughtExceptionHandler { exception in
            EchoCrashLog.append(
                "未捕获异常 \(exception.name.rawValue)"
                + " 原因=\(exception.reason ?? "无")\n"
                + exception.callStackSymbols.joined(separator: "\n"))
        }
        append("启动 样式="
               + (defaults.string(forKey: EchoPlayerStyle.storageKey)
                  ?? "classic"))
    }

    /// 退到后台视为正常收尾，清标记；回前台重新置标记。
    static func markCleanExit() {
        UserDefaults.standard.set(false, forKey: runningKey)
    }
    static func markRunning() {
        UserDefaults.standard.set(true, forKey: runningKey)
    }

    static func breadcrumb(_ message: String) { append(message) }

    static func append(_ message: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = "[\(stamp)] \(message)\n"
        let url = fileURL
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            // 日志封顶约 512KB，超了截断重写，避免无限长。
            if (try? handle.offset()) ?? 0 > 512_000 {
                try? handle.truncate(atOffset: 0)
                // 截断后必须把写指针拨回开头：否则仍按旧偏移写入，
                // 文件前段会留下一段 NUL 空洞，日志越读越乱。
                try? handle.seek(toOffset: 0)
            }
            try? handle.write(contentsOf: Data(line.utf8))
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }

    static func read() -> String {
        (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
    }

    static func clear() {
        try? FileManager.default.removeItem(at: fileURL)
        previousAbnormalExit = false
    }
}

/// 封面取色的流动模糊背景。暂停、后台或减弱动态效果时静止。
struct EchoFlowBackdrop: View {
    let colors: [Color]
    let isPlaying: Bool
    let dim: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    private var still: Bool { !isPlaying || reduceMotion || scenePhase != .active }

    var body: some View {
        GeometryReader { geo in
            TimelineView(.animation(minimumInterval: 1.0 / 15, paused: still)) { context in
                let time = context.date.timeIntervalSinceReferenceDate / 9
                // 按四分之一尺寸绘制和模糊，再放大铺满。
                let width = geo.size.width / 4
                let height = geo.size.height / 4
                let side = max(width, height)
                ZStack {
                    color(0)
                    ForEach(1..<4, id: \.self) { index in
                        let phase = time + Double(index) * 2.1
                        Circle()
                            .fill(color(index))
                            .frame(width: side * 0.72, height: side * 0.72)
                            .offset(x: CGFloat(cos(phase)) * width * 0.38,
                                    y: CGFloat(sin(phase * 0.8)) * height * 0.32)
                    }
                }
                .frame(width: width, height: height)
                .clipped()
                .blur(radius: 23, opaque: true)
                .scaleEffect(4)
                .frame(width: geo.size.width, height: geo.size.height)
                .overlay(Color.black.opacity(dim))
            }
        }
        .clipped()
    }

    private func color(_ index: Int) -> Color {
        colors.isEmpty ? Color(white: 0.22) : colors[index % colors.count]
    }
}
