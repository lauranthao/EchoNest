import SwiftUI

// EchoNest 统一视觉语言（第七轮 UI 改版）。
// 只放纯 SwiftUI 的令牌与小组件，不碰任何业务状态；
// 所有数值都按 iOS 18 / macOS 15 可用的 API 写，深浅色两套取值。

enum EchoTheme {
    /// 卡片 / 面板圆角（大卡、分组卡）。
    static let radiusCard: CGFloat = 20
    /// 小卡片、磁贴圆角。
    static let radiusTile: CGFloat = 16
    /// 胶囊按钮内部的图标底。
    static let radiusGlyph: CGFloat = 9

    /// 卡片表面色（深色略亮于页面底，浅色纯白）。
    static let surface: Color = {
        #if canImport(UIKit)
        return Color(uiColor: UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(red: 0.135, green: 0.135, blue: 0.165, alpha: 1)
                : UIColor(red: 1, green: 1, blue: 1, alpha: 1)
        })
        #else
        return Color(red: 0.135, green: 0.135, blue: 0.165)
        #endif
    }()

    /// 页面底色（浅色带一点冷灰，深色带一点蓝黑，和纯黑拉开层次）。
    static let pageBase: Color = {
        #if canImport(UIKit)
        return Color(uiColor: UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(red: 0.045, green: 0.047, blue: 0.065, alpha: 1)
                : UIColor(red: 0.955, green: 0.960, blue: 0.975, alpha: 1)
        })
        #else
        return Color(red: 0.045, green: 0.047, blue: 0.065)
        #endif
    }()

    /// 卡片描边。
    static let hairline: Color = {
        #if canImport(UIKit)
        return Color(uiColor: UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(white: 1, alpha: 0.10)
                : UIColor(white: 0, alpha: 0.06)
        })
        #else
        return Color.white.opacity(0.10)
        #endif
    }()

    /// 悬浮元素阴影。
    static func shadow(_ scheme: ColorScheme) -> Color {
        Color.black.opacity(scheme == .dark ? 0.32 : 0.10)
    }

    /// 封面阴影（比卡片阴影轻）。
    static func coverShadow(_ scheme: ColorScheme) -> Color {
        Color.black.opacity(scheme == .dark ? 0.34 : 0.16)
    }
}

extension Font {
    /// 圆体大标题：用于空状态、设置页头部。
    static let echoRoundedLarge = Font.system(.title, design: .rounded, weight: .bold)
    static let echoRoundedTitle = Font.system(.title2, design: .rounded, weight: .bold)
    static let echoRoundedHeadline = Font.system(.headline, design: .rounded, weight: .bold)
    static let echoRoundedSection = Font.system(.title3, design: .rounded, weight: .bold)
}

/// 页面背景：底色 + 两团主题色柔光，随强调色和深浅色自动变化。
struct EchoPageBackdrop: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            EchoTheme.pageBase
            RadialGradient(
                colors: [Color.accentColor.opacity(scheme == .dark ? 0.26 : 0.16),
                         Color.clear],
                center: .topLeading, startRadius: 0, endRadius: 460)
            RadialGradient(
                colors: [Color.accentColor.opacity(scheme == .dark ? 0.14 : 0.08),
                         Color.clear],
                center: .topTrailing, startRadius: 0, endRadius: 380)
            // 底部补一团更淡的柔光，让长页面滚到底也有层次、不死黑。
            RadialGradient(
                colors: [Color.accentColor.opacity(scheme == .dark ? 0.12 : 0.06),
                         Color.clear],
                center: .bottomTrailing, startRadius: 0, endRadius: 420)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// 卡片表面：圆角连续、细描边、轻投影。
private struct EchoCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    var radius: CGFloat = EchoTheme.radiusCard
    var padding: CGFloat = 14

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(EchoTheme.surface,
                        in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay {
                // 顶部微高光向下渐隐到细描边：深浅色下都给卡片一层玻璃质感。
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(colors: [
                            scheme == .dark
                                ? Color.white.opacity(0.16)
                                : Color.white.opacity(0.75),
                            EchoTheme.hairline
                        ], startPoint: .top, endPoint: .bottom),
                        lineWidth: 0.7)
            }
            .shadow(color: EchoTheme.shadow(scheme), radius: 14, x: 0, y: 6)
    }
}

extension View {
    func echoCard(radius: CGFloat = EchoTheme.radiusCard,
                  padding: CGFloat = 14) -> some View {
        modifier(EchoCardModifier(radius: radius, padding: padding))
    }

    /// 封面投影：网格卡、货架卡、置顶卡共用。
    func echoCoverShadow(_ scheme: ColorScheme) -> some View {
        shadow(color: EchoTheme.coverShadow(scheme), radius: 10, x: 0, y: 6)
    }

    /// 表单页（设置、均衡器、睡眠定时、统计…）统一底色：
    /// 隐藏系统分组背景，换成 EchoPageBackdrop 的柔光渐变。
    func echoFormBackdrop() -> some View {
        self
            .scrollContentBackground(.hidden)
            .background(EchoPageBackdrop())
    }
}

/// 货架标题右侧的「全部」胶囊（>10 项才出现）。
struct EchoSeeAllLabel: View {
    var body: some View {
        HStack(spacing: 2) {
            Text("全部")
                .font(.footnote.weight(.semibold))
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.bold))
        }
        .foregroundStyle(Color.accentColor)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.accentColor.opacity(0.12), in: Capsule())
        .accessibilityHidden(true)
    }
}

/// 设置 / 资料库入口的彩色图标块（圆角方 + 白色 SF Symbol）。
struct EchoGlyphTile: View {
    let systemName: String
    var tint: Color = .accentColor
    var side: CGFloat = 28

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: side * 0.30,
                                     style: .continuous)
        Image(systemName: systemName)
            .font(.system(size: side * 0.46, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: side, height: side)
            .background(tint.gradient, in: shape)
            .overlay {
                shape.strokeBorder(.white.opacity(0.18), lineWidth: 0.6)
            }
            .shadow(color: tint.opacity(0.24), radius: 4, x: 0, y: 2)
            .accessibilityHidden(true)
    }
}

/// 实心 / 浅底胶囊小标签（音质、状态、数量）。
struct EchoPill: View {
    let text: String
    var tint: Color = .accentColor
    var filled = false

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .foregroundStyle(filled ? Color.white : tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(filled ? AnyShapeStyle(tint) : AnyShapeStyle(tint.opacity(0.12)),
                        in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(tint.opacity(filled ? 0 : 0.18), lineWidth: 0.6)
            }
    }
}
