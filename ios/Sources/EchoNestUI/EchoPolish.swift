import PlaybackCore
#if canImport(SwiftUI)
import SwiftUI

/// 封面质感：细描边 + 近、远两层阴影。
struct EchoCoverFrame: ViewModifier {
    let radius: CGFloat
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(scheme == .dark ? 0.14 : 0.08), lineWidth: 0.6)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(0.10), radius: 3, y: 2)
            .shadow(color: .black.opacity(scheme == .dark ? 0.35 : 0.16), radius: 14, y: 10)
    }
}

/// 卡片按压：缩小并略暗。
struct EchoCardPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.spring(response: 0.28, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

/// 横向货架滚到边缘时轻微缩小淡出；纵向网格不受影响。
struct EchoShelfMotion: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let still = reduceMotion
        return content.scrollTransition(.interactive, axis: .horizontal) { view, phase in
            view.scaleEffect(phase.isIdentity || still ? 1 : 0.92)
                .opacity(phase.isIdentity || still ? 1 : 0.65)
        }
    }
}

/// 骨架屏呼吸。
struct EchoPulse: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dimmed = false

    func body(content: Content) -> some View {
        content
            .opacity(dimmed ? 0.45 : 1)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { dimmed = true }
            }
    }
}

private struct EchoZoomKey: EnvironmentKey { static var defaultValue: Namespace.ID? { nil } }
extension EnvironmentValues {
    var echoZoom: Namespace.ID? {
        get { self[EchoZoomKey.self] }
        set { self[EchoZoomKey.self] = newValue }
    }
}

/// 每个导航栈一个命名空间。
struct EchoZoomScope: ViewModifier {
    @Namespace private var space
    func body(content: Content) -> some View { content.environment(\.echoZoom, space) }
}

/// 封面放大转场的起点与终点。
struct EchoZoom: ViewModifier {
    let id: String
    let isSource: Bool
    @Environment(\.echoZoom) private var space
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        #if os(iOS)
        if let space, !reduceMotion {
            if isSource {
                content.matchedTransitionSource(id: id, in: space)
            } else {
                content.navigationTransition(.zoom(sourceID: id, in: space))
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// 主页顶部的封面取色氛围。
struct EchoAmbient: View {
    @ObservedObject var model: AppModel
    let track: Track
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        // 缩到四分之一尺寸模糊再放大，离屏渲染面积小得多。
        GeometryReader { geo in
            CoverView(model: model, track: track, cornerRadius: 0)
                .frame(width: geo.size.width / 4, height: 90)
                .clipped()
                .blur(radius: 20, opaque: true)
                .scaleEffect(4, anchor: .topLeading)
        }
            .frame(height: 360)
            .opacity(scheme == .dark ? 0.38 : 0.22)
            .mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom))
            .clipped()
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// 曲目行按压高亮。
struct EchoRowPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.09 : 0))
                    .padding(.horizontal, -6)
            }
    }
}

/// 搜索中的占位行。
struct EchoSearchSkeleton: View {
    var body: some View {
        VStack(spacing: 14) {
            ForEach(0..<4, id: \.self) { _ in
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 8).frame(width: 48, height: 48)
                    VStack(alignment: .leading, spacing: 8) {
                        RoundedRectangle(cornerRadius: 4).frame(maxWidth: 200).frame(height: 13)
                        RoundedRectangle(cornerRadius: 4).frame(maxWidth: 120).frame(height: 11)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .foregroundStyle(Color.primary.opacity(0.10))
        .modifier(EchoPulse())
        .accessibilityElement()
        .accessibilityLabel("搜索中…")
    }
}

/// 全 App 动效曲线。
enum EchoMotion {
    static let quick = Animation.easeOut(duration: 0.18)
    static let standard = Animation.spring(response: 0.38, dampingFraction: 0.82)
}

/// 弹窗统一大圆角与拖动条；不在弹窗里时系统会忽略。
struct EchoSheetStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .presentationCornerRadius(32)
            .presentationDragIndicator(.visible)
    }
}

/// 详情页头图：下拉放大，上滑收缩淡出。
struct EchoHeroParallax: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let still = reduceMotion
        return content.visualEffect { view, proxy in
            let y = proxy.frame(in: .scrollView).minY
            let height = max(proxy.size.height, 1)
            let up = still ? 0 : min(max(-y / height, 0), 1)
            let pull = still ? 0 : min(max(y, 0) / 700, 0.18)
            return view
                .scaleEffect(1 + pull - up * 0.14, anchor: .bottom)
                .opacity(1 - up * 0.55)
        }
    }
}

/// 首页、发现的货架进入屏幕时上浮淡入。
struct EchoRise: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let still = reduceMotion
        return content.scrollTransition(.animated(EchoMotion.standard), axis: .vertical) { view, phase in
            view.opacity(phase == .bottomTrailing && !still ? 0.35 : 1)
                .offset(y: phase == .bottomTrailing && !still ? 24 : 0)
        }
    }
}

/// 切歌时文字淡换。
struct EchoSongChange: ViewModifier {
    let id: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .contentTransition(.opacity)
            .animation(reduceMotion ? nil : EchoMotion.standard, value: id)
    }
}
#endif
