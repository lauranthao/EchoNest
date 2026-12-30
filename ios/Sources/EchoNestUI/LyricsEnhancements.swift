import Foundation
import SwiftUI

// MARK: - 宽屏歌词阅读宽度

/// iPad 横屏 / 全屏歌词时把歌词栏限制在舒适阅读宽度并居中，
/// 避免一行歌词被拉到 1000+ pt 难以跟随；手机窄屏保持原尺寸。
enum EchoLyricsReadingWidth {
    static let max: CGFloat = 680

    static func clampedFrame(_ frame: CGRect?) -> CGRect? {
        guard let frame else { return nil }
        guard frame.width > max + 80 else { return frame }
        let x = frame.minX + (frame.width - max) / 2
        return CGRect(x: x, y: frame.minY, width: max, height: frame.height)
    }
}

// MARK: - 歌词偏移徽标

/// 歌词时间偏移的状态徽标：仅在偏移非 0 时显示，避免工具栏常驻噪音。
struct EchoLyricsOffsetBadge: View {
    let offset: Double

    var body: some View {
        Text(Self.format(offset))
            .font(.caption2.monospacedDigit().weight(.semibold))
            .foregroundStyle(.white.opacity(0.92))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.white.opacity(0.16), in: Capsule())
            .overlay {
                Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.5)
            }
    }

    static func format(_ offset: Double) -> String {
        let rounded = (offset * 10).rounded() / 10
        if abs(rounded) < 0.05 { return "0.0s" }
        return String(format: "%+.1fs", rounded)
    }
}

// MARK: - 歌词时间校准面板

/// 把原先藏在菜单里的 ±0.2s 校准做成可视化面板：
/// 显示当前播放时刻与偏移值，并解释「延后 / 提前」的实际含义。
struct EchoLyricsTimingPanel: View {
    @Binding var offset: Double
    let position: Double
    let hasLyrics: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("歌词时间校准", systemImage: "clock.arrow.circlepath")
                    .font(.headline)
                Spacer(minLength: EchoSpace.s)
                EchoLyricsOffsetBadge(offset: offset)
            }

            Text("当前 \(Self.clock(position)) · 偏移 \(EchoLyricsOffsetBadge.format(offset))")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                timingButton("延后 0.2s", icon: "arrow.left") {
                    offset -= 0.2
                    echoLyricsHaptic()
                }
                timingButton("还原", icon: "arrow.counterclockwise") {
                    offset = 0
                    echoLyricsHaptic()
                }
                timingButton("提前 0.2s", icon: "arrow.right") {
                    offset += 0.2
                    echoLyricsHaptic()
                }
            }
            .disabled(!hasLyrics)

            Text("歌词比唱得快就点「延后」，比唱得慢就点「提前」。设置自动保存，对本机生效。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(width: 320)
        .foregroundStyle(.primary)
        .tint(.accentColor)
        .presentationCompactAdaptation(.popover)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: offset)
    }

    private func timingButton(_ title: String, icon: String,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                Text(title)
                    .font(.caption2.weight(.medium))
            }
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(Color.accentColor.opacity(0.10),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.14), lineWidth: 0.6)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

private func echoLyricsHaptic() {
    #if canImport(UIKit)
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
    #endif
}

// MARK: - 当前歌词行强调装饰

/// 当前歌词行左侧的柔和光条：不占布局宽度，只以偏移叠在行左留白里，
/// 让播放中的焦点行在模糊的远行之间更容易一眼定位。
struct EchoLyricActiveAccent: View {
    let isActive: Bool
    var body: some View {
        Capsule()
            .fill(.white.opacity(isActive ? 0.72 : 0))
            .frame(width: 3, height: 28)
            .offset(x: -10)
            .shadow(color: .white.opacity(isActive ? 0.45 : 0), radius: 6)
            .accessibilityHidden(true)
    }
}
