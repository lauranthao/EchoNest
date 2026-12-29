import SwiftUI
import WidgetKit

// EchoNest 桌面小组件（iOS 16，WidgetKit）。
//
// 数据来源：App Group `group.com.haostudio.echonest` 的共享 UserDefaults，
// 由主 App 在切歌 / 播放 / 暂停时写入以下键，并调用
// `WidgetCenter.shared.reloadTimelines(ofKind: "EchoNestWidget")` 刷新：
//   - echonest.widget.title     String  当前歌曲名
//   - echonest.widget.artist    String  当前歌手名
//   - echonest.widget.isPlaying Bool    是否正在播放
//
// 注意（自签限制）：App Group 属于需要签名的 entitlement。自签 / 侧载时
// 若签名工具剥掉了主 App 与小组件扩展的 App Group 权限，
// `UserDefaults(suiteName:)` 会读不到主 App 写的数据（返回空），
// 小组件只会显示占位内容。这是签名层面的限制，代码层面无法绕过；
// 用带 App Group 权限的证书签名时即可正常显示当前歌曲。

private enum WidgetSharedData {
    static let appGroupID = "group.com.haostudio.echonest"
    static let titleKey = "echonest.widget.title"
    static let artistKey = "echonest.widget.artist"
    static let isPlayingKey = "echonest.widget.isPlaying"

    /// 从共享 UserDefaults 读取当前播放信息；无数据（从未播放，
    /// 或 App Group 被自签剥掉读不到）时返回 nil，由界面显示占位。
    static func currentEntry() -> EchoNestEntry? {
        guard let defaults = UserDefaults(suiteName: appGroupID) else {
            return nil
        }
        let title = defaults.string(forKey: titleKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !title.isEmpty else {
            return nil
        }
        let artist = defaults.string(forKey: artistKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isPlaying = defaults.bool(forKey: isPlayingKey)
        return EchoNestEntry(
            date: Date(),
            title: title,
            artist: artist,
            isPlaying: isPlaying,
            hasData: true
        )
    }

    static var placeholderEntry: EchoNestEntry {
        EchoNestEntry(
            date: Date(),
            title: "暂无播放",
            artist: "打开 EchoNest 选一首歌",
            isPlaying: false,
            hasData: false
        )
    }

    /// 小组件图库预览用的示例数据：预览里显示正常内容而不是「暂无播放」。
    static var sampleEntry: EchoNestEntry {
        EchoNestEntry(
            date: Date(),
            title: "歌曲名",
            artist: "歌手名",
            isPlaying: true,
            hasData: true
        )
    }
}

struct EchoNestEntry: TimelineEntry {
    let date: Date
    let title: String
    let artist: String
    let isPlaying: Bool
    /// false 表示占位（无数据），界面弱化显示。
    let hasData: Bool
}

struct EchoNestProvider: TimelineProvider {
    func placeholder(in context: Context) -> EchoNestEntry {
        WidgetSharedData.sampleEntry
    }

    func getSnapshot(in context: Context,
                     completion: @escaping (EchoNestEntry) -> Void) {
        if context.isPreview {
            completion(WidgetSharedData.sampleEntry)
            return
        }
        completion(WidgetSharedData.currentEntry()
                   ?? WidgetSharedData.placeholderEntry)
    }

    func getTimeline(in context: Context,
                     completion: @escaping (Timeline<EchoNestEntry>) -> Void) {
        let entry = WidgetSharedData.currentEntry()
            ?? WidgetSharedData.placeholderEntry
        // 正常刷新靠主 App 切歌时 reloadTimelines；这里给一个
        // 15 分钟后的兜底刷新，避免漏刷时长时间停在旧歌上。
        let nextRefresh = Calendar.current.date(
            byAdding: .minute, value: 15, to: Date()
        ) ?? Date().addingTimeInterval(15 * 60)
        completion(Timeline(entries: [entry], policy: .after(nextRefresh)))
    }
}

struct EchoNestWidgetEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: EchoNestEntry

    private var statusText: String {
        guard entry.hasData else { return "EchoNest" }
        return entry.isPlaying ? "正在播放" : "已暂停"
    }

    private var statusIcon: String {
        guard entry.hasData else { return "music.note" }
        return entry.isPlaying ? "play.fill" : "pause.fill"
    }

    /// 锁屏圆形小组件只有图标，VoiceOver 读这句。
    private var accessibilityText: String {
        guard entry.hasData else { return "EchoNest" }
        return "\(statusText)，\(entry.title)\(entry.artist.isEmpty ? "" : "，\(entry.artist)")"
    }

    var body: some View {
        widgetContent
            // iOS 17+ 桌面小组件必须通过 containerBackground 给背景，
            // 直接塞在 ZStack 里会被系统剥掉（桌面上一片空白/报错）。
            .containerBackground(for: .widget) { widgetBackground }
    }

    @ViewBuilder
    private var widgetContent: some View {
        if family == .accessoryCircular {
            Image(systemName: statusIcon).font(.title3)
                .accessibilityLabel(accessibilityText)
        } else if family == .accessoryInline {
            Label(entry.hasData ? entry.title : "EchoNest", systemImage: statusIcon)
        } else if family == .accessoryRectangular {
            VStack(alignment: .leading, spacing: 2) {
                Label(statusText, systemImage: statusIcon)
                    .font(.caption2).foregroundStyle(.secondary)
                Text(entry.title).font(.headline).lineLimit(1)
                Text(entry.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            content
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity,
                       alignment: .leading)
        }
    }

    @ViewBuilder
    private var widgetBackground: some View {
        if family == .accessoryCircular {
            AccessoryWidgetBackground()
        } else if family == .systemSmall || family == .systemMedium {
            LinearGradient(
                colors: [
                    Color(red: 0.05, green: 0.45, blue: 0.50),
                    Color(red: 0.10, green: 0.20, blue: 0.45)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        } else {
            Color.clear
        }
    }

    @ViewBuilder
    private var content: some View {
        if family == .systemMedium {
            HStack(spacing: 14) {
                statusBadge(size: 52)
                songText(titleSize: 17, artistSize: 14)
                Spacer(minLength: 0)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: statusIcon)
                        .font(.system(size: 11, weight: .bold))
                    Text(statusText)
                        .font(.system(size: 12, weight: .semibold))
                    Spacer(minLength: 0)
                }
                .foregroundColor(.white.opacity(0.85))

                Spacer(minLength: 0)
                songText(titleSize: 16, artistSize: 13)
            }
        }
    }

    private func statusBadge(size: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(Color.white.opacity(0.18))
            Image(systemName: statusIcon)
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundColor(.white)
        }
        .frame(width: size, height: size)
    }

    private func songText(titleSize: CGFloat, artistSize: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if family == .systemMedium {
                Text(statusText)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.white.opacity(0.85))
            }
            Text(entry.title)
                .font(.system(size: titleSize, weight: .bold))
                .foregroundColor(.white)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
            if !entry.artist.isEmpty {
                Text(entry.artist)
                    .font(.system(size: artistSize))
                    .foregroundColor(.white.opacity(0.75))
                    .lineLimit(1)
            }
        }
    }
}

@main
struct EchoNestWidget: Widget {
    let kind: String = "EchoNestWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: EchoNestProvider()) { entry in
            EchoNestWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("正在播放")
        .description("显示当前歌曲、歌手与播放状态。")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}
