import Foundation

/// 封面手势的纯判定逻辑：方向锁定、边端阻力、切歌阈值、下滑关闭阈值。
/// SwiftUI 手势回调只负责把位移喂进来并执行结果，判定本身可在 Linux 单测。
public enum EchoCoverSwipeDirection: Equatable, Sendable {
    case next
    case previous
}

public enum EchoGestureAxis: Equatable, Sendable {
    case horizontal
    case vertical
    case undecided
}

public enum EchoCoverSwipeSolver {
    /// 主轴位移至少是另一轴的 1.15 倍才锁定方向，斜着滑不误触。
    public static let axisLockRatio: Double = 1.15
    /// 拖动超过 64pt 松手就切歌。
    public static let switchThreshold: Double = 64
    /// 快速轻扫：预测位移超过 260pt 也切歌。
    public static let flingThreshold: Double = 260
    /// 已经到队列头/尾时继续往外拉的阻力系数。
    public static let edgeResistance: Double = 0.3
    /// 下滑超过 110pt、或预测超过 190pt 关闭播放页。
    public static let dismissDistance: Double = 110
    public static let dismissPredictThreshold: Double = 190
    /// 下拉超过 260pt 后加阻力，避免拖出太大空白。
    public static let dismissResistanceStart: Double = 260
    public static let dismissResistanceFactor: Double = 0.3

    public static func axis(dx: Double, dy: Double) -> EchoGestureAxis {
        guard dx.isFinite, dy.isFinite else { return .undecided }
        let ax = abs(dx)
        let ay = abs(dy)
        guard ax > 0 || ay > 0 else { return .undecided }
        if ax >= ay * axisLockRatio { return .horizontal }
        if ay >= ax * axisLockRatio { return .vertical }
        return .undecided
    }

    /// 横向跟手位移：到头/到尾还继续拉时加阻力。
    public static func resistedHorizontal(dx: Double, canGoNext: Bool,
                                          canGoPrevious: Bool) -> Double {
        guard dx.isFinite else { return 0 }
        if dx < 0, !canGoNext { return dx * edgeResistance }
        if dx > 0, !canGoPrevious { return dx * edgeResistance }
        return dx
    }

    /// 拖动过阈值即可给一次轻触感（方向必须还有歌可切）。
    public static func isArmed(dx: Double, canGoNext: Bool,
                               canGoPrevious: Bool) -> Bool {
        guard dx.isFinite else { return false }
        if dx <= -switchThreshold, canGoNext { return true }
        if dx >= switchThreshold, canGoPrevious { return true }
        return false
    }

    /// 松手时判定要切到哪首：必须是横向手势；纵向/斜向一律不算，
    /// 避免「下滑关闭」时手指偏一点被误判成切歌。
    public static func horizontalIntent(dx: Double, dy: Double,
                                        predictedDx: Double,
                                        canGoNext: Bool,
                                        canGoPrevious: Bool) -> EchoCoverSwipeDirection? {
        guard axis(dx: dx, dy: dy) == .horizontal else { return nil }
        let predicted = predictedDx.isFinite ? predictedDx : dx
        let velocityX = predicted - dx
        // 过阈值之外还要求预测方向一致：拖到一半反方向甩回时不切歌。
        if dx < 0, canGoNext,
           (dx <= -switchThreshold && predicted < 0) || velocityX <= -flingThreshold {
            return .next
        }
        if dx > 0, canGoPrevious,
           (dx >= switchThreshold && predicted > 0) || velocityX >= flingThreshold {
            return .previous
        }
        return nil
    }

    /// 下滑跟手位移：260pt 以内 1:1，再往下加阻力。
    public static func dismissOffset(dy: Double) -> Double {
        guard dy.isFinite, dy > 0 else { return 0 }
        if dy <= dismissResistanceStart { return dy }
        return dismissResistanceStart
            + (dy - dismissResistanceStart) * dismissResistanceFactor
    }

    public static func shouldDismiss(dy: Double, predictedDy: Double) -> Bool {
        guard dy.isFinite, dy > 0 else { return false }
        let predicted = predictedDy.isFinite ? predictedDy : dy
        return dy >= dismissDistance || predicted >= dismissPredictThreshold
    }
}
