import Foundation

/// 锁屏 / 控制中心 / 耳机（含 AirPods）远程控制按钮的可用状态。
public struct EchoRemoteAvailability: Equatable, Sendable {
    public let canPlay: Bool
    public let canPause: Bool
    public let canNext: Bool
    public let canPrevious: Bool
    public let canSeek: Bool

    public init(canPlay: Bool, canPause: Bool, canNext: Bool,
                canPrevious: Bool, canSeek: Bool) {
        self.canPlay = canPlay
        self.canPause = canPause
        self.canNext = canNext
        self.canPrevious = canPrevious
        self.canSeek = canSeek
    }
}

/// 远程控制相关的纯计算：按钮可用性、now-playing 进度/速率、队列位置。
public enum EchoRemoteCommands {
    /// 队列里有多首（或单曲循环）才能「下一首」；有上一首可退，或已播过 3 秒
    /// 时「上一首」先回开头；有时长才能拖进度。
    public static func availability(queueCount: Int, queueIndex: Int,
                                    repeatAll: Bool, isPlaying: Bool,
                                    position: Double, duration: Double) -> EchoRemoteAvailability {
        let count = max(0, queueCount)
        let validIndex = queueIndex >= 0 && queueIndex < count
        // 直播流这类没有队列但正在播的源也算有内容。
        let hasContent = count > 0 || isPlaying
        let canNext = count > 1 || (repeatAll && validIndex)
        let canPrevious = hasContent
            && ((validIndex && queueIndex > 0) || count > 1 || position > 3)
        let canSeek = duration.isFinite && duration > 0 && hasContent
        return EchoRemoteAvailability(canPlay: hasContent,
                                      canPause: isPlaying,
                                      canNext: canNext,
                                      canPrevious: canPrevious,
                                      canSeek: canSeek)
    }

    /// now-playing 播放速率：暂停时 0，播放时用当前倍速。
    public static func playbackRate(isPlaying: Bool, rate: Double) -> Double {
        guard isPlaying, rate.isFinite, rate > 0 else { return 0 }
        return rate
    }

    /// 默认倍速（锁屏进度条按它换算），非法值退回 1。
    public static func defaultRate(_ rate: Double) -> Double {
        guard rate.isFinite, rate >= 0.25, rate <= 4 else { return 1 }
        return rate
    }

    /// now-playing 已播秒数：不小于 0、不超过总时长。
    public static func elapsed(position: Double, duration: Double) -> Double {
        guard position.isFinite, position > 0 else { return 0 }
        guard duration.isFinite, duration > 0 else { return position }
        return min(position, duration)
    }

    /// 队列位置（播放列表第几首/共几首）；队列为空或无当前歌返回 nil。
    public static func queuePosition(index: Int, count: Int) -> (index: Int, count: Int)? {
        guard count > 0, index >= 0, index < count else { return nil }
        return (index, count)
    }

    /// 锁屏拖动进度条：把目标秒数夹在 0...duration。
    public static func seekTarget(_ seconds: Double, duration: Double) -> Double {
        guard seconds.isFinite else { return 0 }
        let upper = duration.isFinite && duration > 0 ? duration : max(0, seconds)
        return min(max(0, seconds), upper)
    }

    /// 锁屏显示的副标题文案：有队列位置时「第 n / m 首 · 歌手」，否则只给歌手。
    public static func nowPlayingSubtitle(artist: String, queueIndex: Int,
                                          queueCount: Int) -> String {
        let name = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = name.isEmpty ? "未知歌手" : name
        guard let position = queuePosition(index: queueIndex, count: queueCount) else {
            return base
        }
        return "第 \(position.index + 1) / \(position.count) 首 · \(base)"
    }
}
