import Foundation

/// 队列快照（App 退出时存下的待播队列与进度）恢复时的校验。
/// 坏档不做半吊子恢复，交给调用方备份后清掉，避免每次启动都读到同一份坏快照。
public enum EchoQueueSnapshotCheck {
    /// 队列下标是否可用：空队列、负下标、越界都算坏档。
    public static func isValid(count: Int, index: Int) -> Bool {
        count > 0 && index >= 0 && index < count
    }

    /// 恢复时的播放位置：非有限/负数归 0，有时长时夹到 [0, duration]。
    public static func restoredPosition(_ saved: Double, duration: Double) -> Double {
        let base = saved.isFinite ? max(0, saved) : 0
        guard duration.isFinite, duration > 0 else { return base }
        return min(base, duration)
    }
}
