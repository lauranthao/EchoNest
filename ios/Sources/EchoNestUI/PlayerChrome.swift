#if canImport(SwiftUI)
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

private struct EchoCoverDimKey: EnvironmentKey { static let defaultValue = 0.14 }
extension EnvironmentValues {
    var echoCoverDim: Double {
        get { self[EchoCoverDimKey.self] }
        set { self[EchoCoverDimKey.self] = newValue }
    }
}

/// 封面取色越亮，玻璃下垫得越暗。
func echoCoverDim(for colors: [Color]) -> Double {
    #if canImport(UIKit)
    let values = colors.map { color -> Double in
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        return Double(0.2126 * r + 0.7152 * g + 0.0722 * b)
    }
    let light = values.reduce(0, +) / Double(max(values.count, 1))
    return min(0.5, 0.14 + max(0, light - 0.3) * 0.7)
    #else
    return 0.14
    #endif
}

/// 播放页控制栏统一玻璃：同一圆角、描边、阴影。
struct EchoPlayerGlass: ViewModifier {
    @Environment(\.echoCoverDim) private var dim
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 28, style: .continuous) }

    func body(content: Content) -> some View {
        surface(content.background(Color.black.opacity(dim), in: shape))
            .overlay { shape.strokeBorder(.white.opacity(0.16), lineWidth: 0.6).allowsHitTesting(false) }
            .shadow(color: .black.opacity(0.24), radius: 18, y: 8)
    }

    @ViewBuilder private func surface<V: View>(_ view: V) -> some View {
        #if compiler(>=6.2) && os(iOS)
        if #available(iOS 26.0, *) {
            view.glassEffect(.regular, in: shape)
        } else {
            view.background(.ultraThinMaterial, in: shape)
        }
        #else
        view.background(.ultraThinMaterial, in: shape)
        #endif
    }
}

struct EchoBarHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// 播控区底衬：只做一层向下加深的暗色，保证白字可读。
struct EchoPlayerControlsScrim: ViewModifier {
    @Environment(\.echoCoverDim) private var dim

    func body(content: Content) -> some View {
        content.background {
            LinearGradient(colors: [.clear, .black.opacity(dim + 0.12)], startPoint: .top, endPoint: .bottom)
                .padding(.horizontal, -40)
                .padding(.bottom, -60)
                .allowsHitTesting(false)
        }
    }
}
#endif
