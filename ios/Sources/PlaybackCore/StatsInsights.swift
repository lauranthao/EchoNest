import Foundation

/// 听歌报告图表指标。
public enum EchoStatsMetric: String, CaseIterable, Sendable {
    case plays
    case duration

    public var displayName: String {
        switch self {
        case .plays: return "播放次数"
        case .duration: return "听歌时长"
        }
    }
}

/// 自定义时间段：[start, end)，按天取整，最长 366 天。
public struct EchoStatsRange: Equatable, Sendable {
    public static let maxDays = 366
    public let start: Date
    public let end: Date

    public init(start: Date, end: Date) {
        self.start = start
        self.end = end
    }

    public var dateInterval: DateInterval { DateInterval(start: start, end: end) }

    public func dayCount(calendar: Calendar = .current) -> Int {
        max(0, calendar.dateComponents([.day], from: start, to: end).day ?? 0)
    }

    /// 归一化用户选的起止日期（含结束当天）：结束早于开始返回 nil；
    /// 超过 366 天时把开始日期收到最近 366 天内。
    public static func normalized(start: Date, end: Date,
                                  calendar: Calendar = .current) -> EchoStatsRange? {
        var cal = calendar
        cal.timeZone = calendar.timeZone
        let startDay = cal.startOfDay(for: start)
        let endDay = cal.startOfDay(for: end)
        guard startDay <= endDay,
              let exclusiveEnd = cal.date(byAdding: .day, value: 1, to: endDay) else {
            return nil
        }
        var lower = startDay
        if let earliest = cal.date(byAdding: .day, value: -(maxDays - 1), to: endDay),
           lower < earliest {
            lower = earliest
        }
        return EchoStatsRange(start: lower, end: exclusiveEnd)
    }

    /// 跨度超过两个月时按整月分桶，否则按天。
    public var usesMonthlyBuckets: Bool {
        dayCount() > 62
    }
}

/// 图表数据源点（与 DayPlayStat 解耦，方便 Linux 单测）。
public struct EchoStatsBucketInput: Equatable, Sendable {
    public let date: Date
    public let playCount: Int
    public let listenedSeconds: Double

    public init(date: Date, playCount: Int, listenedSeconds: Double) {
        self.date = date
        self.playCount = playCount
        self.listenedSeconds = listenedSeconds
    }
}

public struct EchoStatsChartPoint: Equatable, Sendable, Identifiable {
    public let index: Int
    public let date: Date
    public let value: Double

    public var id: Int { index }

    public init(index: Int, date: Date, value: Double) {
        self.index = index
        self.date = date
        self.value = value
    }
}

/// 听歌报告柱状图的纯计算：取点、归一化高度、按触点求柱序号。
public enum EchoStatsChart {
    public static func points(buckets: [EchoStatsBucketInput],
                              metric: EchoStatsMetric) -> [EchoStatsChartPoint] {
        buckets.enumerated().map { index, bucket in
            let raw = metric == .plays ? Double(max(0, bucket.playCount))
                : max(0, bucket.listenedSeconds)
            return EchoStatsChartPoint(index: index, date: bucket.date,
                                       value: raw.isFinite ? raw : 0)
        }
    }

    public static func maxValue(_ points: [EchoStatsChartPoint]) -> Double {
        let value = points.map(\.value).max() ?? 0
        return value.isFinite && value > 0 ? value : 0
    }

    public static func totalValue(_ points: [EchoStatsChartPoint]) -> Double {
        points.reduce(0) { $0 + ($1.value.isFinite && $1.value > 0 ? $1.value : 0) }
    }

    /// 柱高占比 0...1；非零值至少给 6% 高度，避免小值柱子看不见。
    public static func fraction(value: Double, maxValue: Double) -> Double {
        guard value.isFinite, maxValue.isFinite, value > 0, maxValue > 0 else { return 0 }
        return min(1, max(0.06, value / maxValue))
    }

    /// 手指横坐标换算成第几根柱子（0 起，自动夹在范围内）；无效输入返回 nil。
    public static func index(atX x: Double, width: Double, count: Int) -> Int? {
        guard count > 0, width.isFinite, width > 0, x.isFinite else { return nil }
        let clamped = min(max(x, 0), width - 0.0001)
        let slot = width / Double(count)
        return min(count - 1, max(0, Int(clamped / slot)))
    }

    /// 选中柱子的序号：点在空白/图表外（x 为 nil）保持 nil。
    public static func selection(current: Int?, atX x: Double?, width: Double,
                                 count: Int) -> Int? {
        guard let x else { return current.flatMap { (0..<max(0, count)).contains($0) ? $0 : nil } }
        return index(atX: x, width: width, count: count) ?? current
    }

    public static func selectedPoint(_ points: [EchoStatsChartPoint],
                                     index: Int?) -> EchoStatsChartPoint? {
        guard let index, points.indices.contains(index) else { return nil }
        return points[index]
    }
}
