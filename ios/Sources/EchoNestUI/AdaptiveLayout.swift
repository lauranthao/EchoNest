import Foundation
#if canImport(SwiftUI)
import SwiftUI

/// 大屏/折叠形态布局断点（build18）。
/// 只看窗口实际宽高与 size class，不写死机型：
/// - compact：宽度 < 600（普通手机竖屏、折叠合上）
/// - medium：600..<900（折叠展开竖屏、iPad 竖屏分屏、手机横屏）
/// - wide：>= 900（折叠展开横屏、iPad 横屏/大屏）
/// 折叠铰链在 iOS 上没有公开的铰链位置 API，避让靠双栏中间留
/// 足够宽的 gutter + 页面左右安全边距，内容不压在屏幕中缝上。
struct EchoAdaptiveLayout: Equatable {
    enum Tier: Equatable { case compact, medium, wide }

    let width: CGFloat
    let height: CGFloat
    let tier: Tier

    init(width: CGFloat, height: CGFloat,
         horizontalSizeClass: UserInterfaceSizeClass? = nil) {
        self.width = max(width, 0)
        self.height = max(height, 0)
        if width >= 900 {
            tier = .wide
        } else if width >= 600 || horizontalSizeClass == .regular && width >= 540 {
            tier = .medium
        } else {
            tier = .compact
        }
    }

    init(size: CGSize, horizontalSizeClass: UserInterfaceSizeClass? = nil) {
        self.init(width: size.width, height: size.height,
                  horizontalSizeClass: horizontalSizeClass)
    }

    var isLandscape: Bool { width > height }
    var isWide: Bool { tier == .wide }
    var isMediumOrWide: Bool { tier != .compact }

    /// 页面左右边距：大屏留白更多，避开折叠边缘/铰链弧面。
    var pagePadding: CGFloat {
        switch tier {
        case .compact: return EchoSpace.l
        case .medium: return EchoSpace.xxl
        case .wide: return EchoSpace.xxxl
        }
    }

    /// 货架卡片边长随宽度放大，宽屏一屏看到更多且不显得空。
    var playlistCardSide: CGFloat {
        switch tier {
        case .compact: return 250
        case .medium: return 280
        case .wide: return 300
        }
    }
    var albumCardSide: CGFloat {
        switch tier {
        case .compact: return 160
        case .medium: return 184
        case .wide: return 208
        }
    }
    var artistCardSide: CGFloat {
        switch tier {
        case .compact: return 104
        case .medium: return 120
        case .wide: return 132
        }
    }

    /// 收藏歌曲/随机推荐行列数。
    var trackRowColumns: Int {
        switch tier {
        case .compact: return 1
        case .medium: return 2
        case .wide: return 3
        }
    }

    /// 资料库入口列数与置顶网格列数。
    var libraryEntryColumns: Int { tier == .compact ? 1 : 2 }
    var pinnedColumns: Int {
        switch tier {
        case .compact: return 3
        case .medium: return 4
        case .wide: return 5
        }
    }
    /// 资料库双栏（左入口/来源，右置顶/最近/本地）只在 wide 开，
    /// medium 保持单栏但入口两列，避免栏太窄。
    var libraryTwoColumn: Bool { tier == .wide }

    /// 播放页双栏：宽 >= 760 且不是矮竖屏；手机横屏（宽高比大）也进。
    var playerTwoColumn: Bool {
        width >= 760 && (height >= 430 || width > height * 1.6)
    }
    /// 双栏中间 gutter，跨过折叠中缝时内容不贴缝。
    var playerColumnGutter: CGFloat { tier == .wide ? 48 : 32 }
    /// 双栏时左栏（封面+控制）最大宽，右栏歌词/队列吃剩余。
    var playerLeftColumnMaxWidth: CGFloat { tier == .wide ? 560 : 480 }

    /// 迷你条最大宽：大屏居中限宽，不拉满整屏。
    var miniPlayerMaxWidth: CGFloat {
        switch tier {
        case .compact: return .infinity
        case .medium: return 640
        case .wide: return 760
        }
    }

    /// 设置/表单类内容限宽居中，大屏不拉成一条线。
    var readableMaxWidth: CGFloat {
        switch tier {
        case .compact: return .infinity
        case .medium: return 680
        case .wide: return 760
        }
    }
}

/// 把当前窗口尺寸读成 EchoAdaptiveLayout 注入子视图。
struct EchoAdaptiveReader<Content: View>: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @ViewBuilder let content: (EchoAdaptiveLayout) -> Content
    var body: some View {
        GeometryReader { geo in
            content(EchoAdaptiveLayout(size: geo.size,
                                       horizontalSizeClass: horizontalSizeClass))
                .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}
#endif
