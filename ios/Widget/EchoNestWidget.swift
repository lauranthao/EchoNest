import SwiftUI
#if canImport(Darwin)
import Darwin
#endif
import WidgetKit

// EchoNest 桌面小组件（iOS 16，WidgetKit）。
//
// 数据来源：App Group（运行时解析，见 EchoWidgetAppGroup），双通道——
// 先读共享 UserDefaults，读不到再读共享容器文件 widget-state.json，
// 由主 App 在切歌 / 播放 / 暂停时写入以下键，并调用
// `WidgetCenter.shared.reloadTimelines(ofKind: "EchoNestWidget")` 刷新：
//   - echonest.widget.title     String  当前歌曲名
//   - echonest.widget.artist    String  当前歌手名
//   - echonest.widget.isPlaying Bool    是否正在播放
//   - echonest.widget.position  Double  updatedAt 时刻的播放位置（秒）
//   - echonest.widget.duration  Double  总时长（秒，0=未知）
//   - echonest.widget.updatedAt Double  写入时刻（timeIntervalSince1970）
// 进度条播放中靠 ProgressView(timerInterval:) 按 position/updatedAt
// 自己走，主 App 只在切歌/播放暂停/seek 时 reload，不吃刷新预算。
//
// 注意（自签限制）：App Group 属于需要签名的 entitlement。自签 / 侧载时
// 若签名工具剥掉了主 App 与小组件扩展的 App Group 权限，
// `UserDefaults(suiteName:)` 会读不到主 App 写的数据（返回空），
// 小组件只会显示占位内容。这是签名层面的限制，代码层面无法绕过；
// 用带 App Group 权限的证书签名时即可正常显示当前歌曲。

/// 小组件 App Group 运行时解析：不写死任何人的组名。
/// 自签/侧载时签名工具常把组名换成证书名下能签的那个
/// （AltStore/SideStore 写进 Info.plist 的 ALTAppGroups，
/// 其它签名工具只写进嵌入的 entitlement），代码里写死的
/// 原组名会被剥掉、容器拿不到。候选顺序：
/// ALTAppGroups → 自己 entitlement 里的 application-groups
/// → 写死的原组名；选第一个能拿到共享容器的。
/// 主 App 与小组件扩展各一份实现（扩展引用不了主模块），
/// 逻辑保持一致，两边才会解析到同一个组。
enum EchoWidgetAppGroup {
    static let fallbackID = "group.com.haostudio.echonest"

    /// 解析出的组名与共享容器；都拿不到时组名回退原组名、
    /// 容器为 nil（诊断如实显示签名未保留 App Group）。
    static func resolve() -> (id: String, container: URL?) {
        for candidate in candidates() {
            if let container = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: candidate) {
                return (candidate, container)
            }
        }
        return (fallbackID, nil)
    }

    private static func candidates() -> [String] {
        var result: [String] = []
        func add(_ groups: [String]) {
            for group in groups {
                let trimmed = group.trimmingCharacters(
                    in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, !result.contains(trimmed) {
                    result.append(trimmed)
                }
            }
        }
        // 1. AltStore/SideStore 重签时把实际授予的组名写进
        //    Info.plist 的 ALTAppGroups（数组，个别工具写单个字符串）。
        //    小组件的 Bundle.main 是 appex，再顺带看主 App 的
        //    Info.plist，以防签名工具只写了主 App 那份。
        var bundles = [Bundle.main]
        let bundleURL = Bundle.main.bundleURL
        if bundleURL.pathExtension == "appex" {
            let appURL = bundleURL
                .deletingLastPathComponent()
                .deletingLastPathComponent()
            if let appBundle = Bundle(url: appURL) {
                bundles.append(appBundle)
            }
        }
        for bundle in bundles {
            if let groups = bundle.object(
                forInfoDictionaryKey: "ALTAppGroups") as? [String] {
                add(groups)
            } else if let group = bundle.object(
                forInfoDictionaryKey: "ALTAppGroups") as? String {
                add([group])
            }
        }
        // 2. 自己签名里实际嵌入的 entitlement。
        add(entitlementGroups())
        // 3. 原组名：正常签名（组名未被换）走这里。
        add([fallbackID])
        return result
    }

    /// SecTaskCopyValueForEntitlement 读自己的
    /// com.apple.security.application-groups。iOS SDK 头文件里
    /// 没有 SecTask 声明，但 Security 框架运行时有这个符号，
    /// 用 dlsym 动态取，取不到就当没有，不影响链接与启动。
    private static func entitlementGroups() -> [String] {
        typealias CreateFromSelf = @convention(c) (
            CFAllocator?) -> UnsafeMutableRawPointer?
        typealias CopyValue = @convention(c) (
            UnsafeMutableRawPointer, CFString,
            UnsafeMutablePointer<Unmanaged<CFError>?>?)
            -> Unmanaged<CFTypeRef>?
        typealias Release = @convention(c) (UnsafeMutableRawPointer) -> Void
        // RTLD_DEFAULT
        guard let handle = UnsafeMutableRawPointer(bitPattern: -2),
              let createSymbol = dlsym(handle, "SecTaskCreateFromSelf"),
              let copySymbol = dlsym(
                handle, "SecTaskCopyValueForEntitlement"),
              let releaseSymbol = dlsym(handle, "CFRelease") else {
            return []
        }
        let create = unsafeBitCast(createSymbol, to: CreateFromSelf.self)
        let copy = unsafeBitCast(copySymbol, to: CopyValue.self)
        let release = unsafeBitCast(releaseSymbol, to: Release.self)
        guard let task = create(nil) else { return [] }
        defer { release(task) }
        guard let value = copy(
            task, "com.apple.security.application-groups" as CFString, nil)?
            .takeRetainedValue() else {
            return []
        }
        if let groups = value as? [String] { return groups }
        if let group = value as? String { return [group] }
        return []
    }
}

private enum WidgetSharedData {
    static var appGroupID: String { EchoWidgetAppGroup.resolve().id }
    static let titleKey = "echonest.widget.title"
    static let artistKey = "echonest.widget.artist"
    static let isPlayingKey = "echonest.widget.isPlaying"
    static let positionKey = "echonest.widget.position"
    static let durationKey = "echonest.widget.duration"
    static let updatedAtKey = "echonest.widget.updatedAt"

    static var containerURL: URL? {
        EchoWidgetAppGroup.resolve().container
    }

    /// 先读共享 UserDefaults，读不到再读共享容器文件 widget-state.json；
    /// 两条都无数据时返回 nil，由界面按容器是否拿到显示不同占位。
    static func currentEntry() -> EchoNestEntry? {
        if let defaults = UserDefaults(suiteName: appGroupID) {
            let title = defaults.string(forKey: titleKey)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !title.isEmpty {
                let updatedAtRaw = defaults.double(forKey: updatedAtKey)
                return EchoNestEntry(
                    date: Date(),
                    title: title,
                    artist: defaults.string(forKey: artistKey)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                    isPlaying: defaults.bool(forKey: isPlayingKey),
                    hasData: true,
                    position: max(0, defaults.double(forKey: positionKey)),
                    duration: max(0, defaults.double(forKey: durationKey)),
                    updatedAt: updatedAtRaw > 0
                        ? Date(timeIntervalSince1970: updatedAtRaw) : nil
                )
            }
        }
        guard let container = containerURL,
              let data = try? Data(contentsOf: container
                .appendingPathComponent("widget-state.json")),
              let json = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any] else {
            return nil
        }
        let title = (json["title"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let updatedAtRaw = (json["updatedAt"] as? NSNumber)?.doubleValue ?? 0
        return EchoNestEntry(
            date: Date(),
            title: title,
            artist: (json["artist"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines),
            isPlaying: (json["isPlaying"] as? NSNumber)?.boolValue ?? false,
            hasData: true,
            position: max(0, (json["position"] as? NSNumber)?.doubleValue ?? 0),
            duration: max(0, (json["duration"] as? NSNumber)?.doubleValue ?? 0),
            updatedAt: updatedAtRaw > 0
                ? Date(timeIntervalSince1970: updatedAtRaw) : nil
        )
    }

    /// 占位分两种：共享容器都拿不到 = 签名未保留 App Group，
    /// 主 App 写什么小组件都读不到，如实说清；容器能拿到只是
    /// 还没播放数据，才显示暂无播放。
    static var placeholderEntry: EchoNestEntry {
        guard containerURL != nil else {
            return EchoNestEntry(
                date: Date(),
                title: "读不到共享数据",
                artist: "签名未保留 App Group",
                isPlaying: false,
                hasData: false,
                position: 0, duration: 0, updatedAt: nil
            )
        }
        return EchoNestEntry(
            date: Date(),
            title: "暂无播放",
            artist: "打开 EchoNest 选一首歌",
            isPlaying: false,
            hasData: false,
            position: 0, duration: 0, updatedAt: nil
        )
    }

    /// 小组件图库预览用的示例数据：预览里显示正常内容而不是「暂无播放」。
    static var sampleEntry: EchoNestEntry {
        EchoNestEntry(
            date: Date(),
            title: "歌曲名",
            artist: "歌手名",
            isPlaying: true,
            hasData: true,
            position: 65, duration: 215, updatedAt: Date()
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
    /// updatedAt 时刻的播放位置（秒）。
    let position: Double
    /// 总时长（秒），0 表示未知，不显示进度。
    let duration: Double
    let updatedAt: Date?

    /// 按写入时刻推算的当前进度区间（播放中自走用）。
    var progressRange: ClosedRange<Date>? {
        guard hasData, duration > 0, let updatedAt else { return nil }
        let start = updatedAt.addingTimeInterval(-position)
        return start...start.addingTimeInterval(duration)
    }
    /// 暂停/静态显示用的当前位置（播放中也只作兜底）。
    var staticPosition: Double {
        guard duration > 0 else { return position }
        return min(position, duration)
    }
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
        // 正常刷新靠主 App 切歌/播放暂停/seek 时 reloadTimelines，
        // 进度条自己走；这里只给兜底：播放中到歌尾（最长 15 分钟），
        // 其余 15 分钟后，避免漏刷时长时间停在旧状态。
        var nextRefresh = Date().addingTimeInterval(15 * 60)
        if entry.isPlaying, let end = entry.progressRange?.upperBound,
           end > Date() {
            nextRefresh = min(nextRefresh, end)
        }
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
                progressBlock(compact: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            content
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity,
                       alignment: .leading)
        }
    }

    /// 桌面小组件底色：播放（青绿→靛蓝→深海蓝）/ 暂停（冷灰蓝）/ 无数据（深炭灰）
    /// 三套渐变，左上角再打一层柔光、底部压暗，文字对比始终足够。
    private var backgroundColors: [Color] {
        guard entry.hasData else {
            return [Color(red: 0.17, green: 0.18, blue: 0.23),
                    Color(red: 0.09, green: 0.10, blue: 0.14)]
        }
        return entry.isPlaying
            ? [Color(red: 0.06, green: 0.52, blue: 0.56),
               Color(red: 0.21, green: 0.17, blue: 0.54),
               Color(red: 0.09, green: 0.10, blue: 0.30)]
            : [Color(red: 0.26, green: 0.30, blue: 0.38),
               Color(red: 0.15, green: 0.16, blue: 0.25)]
    }

    @ViewBuilder
    private var widgetBackground: some View {
        if family == .accessoryCircular {
            AccessoryWidgetBackground()
        } else if family == .systemSmall || family == .systemMedium {
            ZStack {
                LinearGradient(colors: backgroundColors,
                               startPoint: .topLeading,
                               endPoint: .bottomTrailing)
                RadialGradient(colors: [Color.white.opacity(0.20), Color.clear],
                               center: .topLeading,
                               startRadius: 0, endRadius: 260)
                LinearGradient(colors: [Color.clear, Color.black.opacity(0.22)],
                               startPoint: .center, endPoint: .bottom)
            }
        } else {
            Color.clear
        }
    }

    /// 三根静态均衡柱（小组件不能跑动画，只作「正在播放」的装饰标记）。
    private var equalizerBars: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<3, id: \.self) { index in
                Capsule()
                    .fill(Color.white.opacity(entry.isPlaying ? 0.92 : 0.38))
                    .frame(width: 2.5, height: [4.0, 8.0, 6.0][index])
            }
        }
        .frame(height: 9, alignment: .bottom)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var content: some View {
        if family == .systemMedium {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 14) {
                    statusBadge(size: 52)
                    songText(titleSize: 17, artistSize: 14)
                    Spacer(minLength: 0)
                }
                progressBlock(compact: false)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: statusIcon)
                        .font(.system(size: 10, weight: .bold))
                    Text(statusText)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    if entry.hasData && entry.isPlaying {
                        equalizerBars.padding(.leading, 1)
                    }
                }
                .foregroundColor(.white.opacity(0.92))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.16), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
                }
                .fixedSize()

                Spacer(minLength: 0)
                songText(titleSize: 16, artistSize: 13)
                progressBlock(compact: false)
            }
        }
    }

    /// 进度条+时间：播放中 ProgressView(timerInterval:) 自走、
    /// 时间用 .timer 样式跟着走；暂停静态显示写入时的位置。
    @ViewBuilder
    private func progressBlock(compact: Bool) -> some View {
        if entry.hasData, entry.duration > 0 {
            VStack(spacing: 3) {
                if entry.isPlaying, let range = entry.progressRange,
                   range.upperBound > Date() {
                    ProgressView(timerInterval: range, countsDown: false) {
                        EmptyView()
                    } currentValueLabel: {
                        EmptyView()
                    }
                    .progressViewStyle(.linear)
                        .tint(compact ? Color.primary : Color.white)
                    HStack {
                        Text(range.lowerBound, style: .timer)
                        Spacer()
                        Text(Self.timeText(entry.duration))
                    }
                    .font(.system(size: compact ? 10 : 11).monospacedDigit())
                    .foregroundColor(compact ? .secondary
                                     : .white.opacity(0.8))
                } else {
                    ProgressView(value: entry.staticPosition,
                                 total: entry.duration)
                        .progressViewStyle(.linear)
                        .tint(compact ? Color.primary : Color.white)
                    HStack {
                        Text(Self.timeText(entry.staticPosition))
                        Spacer()
                        Text(Self.timeText(entry.duration))
                    }
                    .font(.system(size: compact ? 10 : 11).monospacedDigit())
                    .foregroundColor(compact ? .secondary
                                     : .white.opacity(0.8))
                }
            }
            .accessibilityHidden(true)
        }
    }

    private static func timeText(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private func statusBadge(size: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.30, style: .continuous)
                .fill(LinearGradient(colors: [Color.white.opacity(0.30),
                                              Color.white.opacity(0.12)],
                                     startPoint: .topLeading,
                                     endPoint: .bottomTrailing))
            RoundedRectangle(cornerRadius: size * 0.30, style: .continuous)
                .strokeBorder(Color.white.opacity(0.24), lineWidth: 1)
            Image(systemName: statusIcon)
                .font(.system(size: size * 0.40, weight: .semibold))
                .foregroundColor(.white)
                .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.22), radius: 8, y: 4)
    }

    private func songText(titleSize: CGFloat, artistSize: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if family == .systemMedium {
                HStack(spacing: 6) {
                    Text(statusText)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white.opacity(0.88))
                    if entry.hasData && entry.isPlaying {
                        equalizerBars
                    }
                }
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
