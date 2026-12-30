import SwiftUI

// EchoNest 统一视觉语言（第七轮 UI 改版）。
// 只放纯 SwiftUI 的令牌与小组件，不碰任何业务状态；
// 所有数值都按 iOS 18 / macOS 15 可用的 API 写，深浅色两套取值。

enum EchoTheme {
    /// 卡片 / 面板圆角（大卡、分组卡）。
    static let radiusCard: CGFloat = 16
    /// 小卡片、磁贴圆角。
    static let radiusTile: CGFloat = 12
    /// 胶囊按钮内部的图标底。
    static let radiusGlyph: CGFloat = 8

    /// 品牌强调色：默认青（与 logo 一致）；用户选过主题色则跟随其选择。
    /// 直用 EchoTheme.accent 会绕过主题、显示系统蓝，全 App 统一走这里。
    static var accent: Color {
        switch UserDefaults.standard.string(forKey: "echonest.accent") {
        case "blue": return Color(red: 0.04, green: 0.52, blue: 1.00)
        case "purple": return Color(red: 0.69, green: 0.32, blue: 0.87)
        case "pink": return Color(red: 1.00, green: 0.22, blue: 0.37)
        case "orange": return Color(red: 1.00, green: 0.62, blue: 0.04)
        case "green": return Color(red: 0.19, green: 0.82, blue: 0.35)
        default: return Color(red: 0.04, green: 0.52, blue: 1.00)
        }
    }

    /// 卡片表面色（深色略亮于页面底，浅色纯白）。
    static let surface: Color = {
        #if canImport(UIKit)
        return Color(uiColor: .secondarySystemBackground)
        #else
        return Color(white: 0.11)
        #endif
    }()

    /// 页面底色（浅色带一点冷灰，深色带一点蓝黑，和纯黑拉开层次）。
    static let pageBase: Color = {
        #if canImport(UIKit)
        return Color(uiColor: .systemBackground)
        #else
        return Color.black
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
        Color.black.opacity(scheme == .dark ? 0.30 : 0.06)
    }

    /// 封面阴影（比卡片阴影轻）。
    static func coverShadow(_ scheme: ColorScheme) -> Color {
        Color.black.opacity(scheme == .dark ? 0.40 : 0.14)
    }
}

extension Font {
    /// 圆体大标题：用于空状态、设置页头部。
    static let echoRoundedLarge = Font.system(.title, weight: .bold)
    static let echoRoundedTitle = Font.system(.title2, weight: .bold)
    static let echoRoundedHeadline = Font.system(.headline, weight: .bold)
    static let echoRoundedSection = Font.system(.title3, weight: .bold)
}

/// 页面背景：底色 + 两团主题色柔光，随强调色和深浅色自动变化。
struct EchoPageBackdrop: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            EchoTheme.pageBase
            LinearGradient(colors: [EchoTheme.accent.opacity(scheme == .dark ? 0.10 : 0.05), .clear],
                           startPoint: .top, endPoint: .center)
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
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(EchoTheme.hairline, lineWidth: 0.6)
            }
            .shadow(color: EchoTheme.shadow(scheme), radius: 10, x: 0, y: 4)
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
    /// 整页背景 + 大屏限宽。
    func echoPage(maxWidth: CGFloat = 1080) -> some View {
        frame(maxWidth: maxWidth)
            .frame(maxWidth: .infinity)
            .background(EchoPageBackdrop())
    }
    func echoFormBackdrop() -> some View {
        self
            .scrollContentBackground(.hidden)
            .headerProminence(.increased)
            .environment(\.defaultMinListRowHeight, 52)
            .echoPage(maxWidth: 760)
            .modifier(EchoSheetStyle())
    }
}

/// 货架标题右侧的「全部」胶囊（>10 项才出现）。
struct EchoSeeAllLabel: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.headline.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }
}

struct EchoGlyphTile: View {
    let systemName: String
    var tint: Color = EchoTheme.accent
    var side: CGFloat = 28

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: side * 0.30,
                                     style: .continuous)
        Image(systemName: systemName)
            .font(.system(size: side * 0.46, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: side, height: side)
            .background(tint, in: shape)
            .overlay {
                shape.strokeBorder(.white.opacity(0.18), lineWidth: 0.6)
            }
            .accessibilityHidden(true)
    }
}

/// 实心 / 浅底胶囊小标签（音质、状态、数量）。
struct EchoPill: View {
    let text: String
    var tint: Color = EchoTheme.accent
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
