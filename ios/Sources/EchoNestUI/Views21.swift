import SwiftUI
import PlaybackCore
import UniformTypeIdentifiers
import CoreTransferable
import ImageIO

struct EQSettingsView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Form {
            Section {
                Toggle("启用均衡器", isOn: Binding(
                    get: { model.eqSettings.enabled },
                    set: { model.eqSettings = model.eqSettings.settingEnabled($0) }))
                Picker("预设", selection: Binding(
                    get: { model.eqSettings.presetName },
                    set: { name in
                        let next = model.eqSettings.selectingPreset(named: name)
                        if next != model.eqSettings { model.eqSettings = next }
                    })) {
                    ForEach(EQSettings.presets, id: \.presetName) {
                        Text($0.presetName).tag($0.presetName)
                    }
                    Text(EQSettings.customName).tag(EQSettings.customName)
                }
            }
            Section("10 段增益 (dB)") {
                ForEach(0..<EQSettings.bandCount, id: \.self) { band in
                    HStack {
                        Text(bandLabel(band)).font(.caption).frame(width: 52, alignment: .leading)
                        Slider(value: Binding(
                            get: { model.eqSettings.gains[band] },
                            set: { model.eqSettings = model.eqSettings.settingGain($0, band: band) }),
                               in: EQSettings.gainRange, step: 0.5)
                        Text("\(model.eqSettings.gains[band], specifier: "%.1f")")
                            .font(.caption.monospacedDigit()).frame(width: 36)
                    }
                }
            }
        }
        .echoFormBackdrop()
        .navigationTitle("均衡器").navigationBarTitleDisplayMode(.inline)
    }
    private func bandLabel(_ band: Int) -> String {
        let f = EQSettings.bandFrequencies[band]
        return f >= 1000 ? "\(Int(f / 1000))kHz" : "\(Int(f))Hz"
    }
}

struct SleepTimerView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Form {
            Section {
                if let end = model.sleepEndDate {
                    Text("将在 \(end, style: .time) 停止播放")
                    LabeledContent("剩余") { Text(end, style: .relative) }
                } else if model.sleepAfterTrack {
                    Text("当前歌曲播完后停止")
                } else {
                    Text("未开启").foregroundStyle(.secondary)
                }
            }
            Section {
                ForEach([5, 10, 15, 30, 45, 60, 90], id: \.self) { minutes in
                    Button("\(minutes) 分钟后停止") { model.setSleepTimer(minutes: minutes) }
                }
                Button("播完当前歌曲停止") { model.setSleepAfterTrack() }
                Button("关闭定时", role: .destructive) { model.setSleepTimer(minutes: nil) }
            }
        }
        .echoFormBackdrop()
        .navigationTitle("睡眠定时").navigationBarTitleDisplayMode(.inline)
    }
}

struct StatsView: View {
    @ObservedObject var model: AppModel
    @State private var period: StatsPeriod = .week
    /// 自定义时间段开关（不新增 StatsPeriod 枚举值，预设周期的口径保持原样）。
    @State private var useCustom = false
    @State private var customStart: Date = Calendar.current.date(
        byAdding: .day, value: -13, to: Date()) ?? Date()
    @State private var customEnd: Date = Date()
    /// 柱状图指标与选中的柱子（nil 表示未选中）。
    @State private var metric: EchoStatsMetric = .plays
    @State private var selectedBar: Int?
    /// 清空统计前的二次确认（不可撤销的破坏性操作）。
    @State private var confirmReset = false
    /// 预渲染好的分享报告图及其对应的数据身份：身份与当前周期/数据
    /// 不一致时绝不拿旧图分享（换周期后先显示生成中，渲染完再给入口）。
    @State private var shareReport: EchoStatsReportImage?
    @State private var shareReportIdentity: String?
    /// 渲染失败对应的数据身份（只对这一份数据显示重试）。
    @State private var shareReportFailedIdentity: String?
    /// 重试代次：并入渲染任务 id，点重试能真正重新渲染。
    @State private var shareAttempt = 0

    /// 缓存 formatter：DateFormatter 初始化很贵，逐行新建会拖慢列表滚动。
    private static let monthlyFormatter = makeFormatter("yyyy 年 M 月")
    private static let dailyFormatter = makeFormatter("M 月 d 日 EEE")
    private static let rangeFormatter = makeFormatter("yyyy/M/d")
    private static func makeFormatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = format
        return formatter
    }

    /// 总览统计块：彩色图标 + 圆体数字 + 说明文字。
    private func statTile(_ icon: String, _ tint: Color,
                          _ value: String, _ label: String) -> some View {
        HStack(spacing: 10) {
            EchoGlyphTile(systemName: icon, tint: tint, side: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(value)
                    .font(.system(.title2, design: .rounded, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(EchoTheme.surface,
                    in: RoundedRectangle(cornerRadius: EchoTheme.radiusTile,
                                         style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: EchoTheme.radiusTile, style: .continuous)
                .strokeBorder(EchoTheme.hairline, lineWidth: 0.6)
        }
        .accessibilityElement(children: .combine)
    }

    var body: some View {
        let store = model.statsStore
        let customRange = EchoStatsRange.normalized(start: customStart, end: customEnd)
        let summary: StatsSummary? = useCustom
            ? customRange.map { store.summary(range: $0) }
            : store.summary(period: period)
        let periodName = useCustom
            ? (customRange.map(rangeLabel) ?? "自定义时间段")
            : period.displayName
        Form {
            Section("周期") {
                Picker("周期", selection: $period) {
                    ForEach(StatsPeriod.allCases, id: \.self) { item in
                        Text(item.displayName).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            Section {
                Toggle("自定义时间段", isOn: $useCustom.animation(.easeInOut(duration: 0.2)))
                if useCustom {
                    DatePicker("开始日期", selection: $customStart,
                               in: ...Date(), displayedComponents: .date)
                    DatePicker("结束日期", selection: $customEnd,
                               in: ...Date(), displayedComponents: .date)
                    Text("按本地日期统计，最多 366 天，结束当天算在内。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .onChange(of: period) { _ in
                // 直接点周期分段就回到预设周期。
                if useCustom { useCustom = false }
            }
            if let summary {
                if summary.playCount == 0 {
                    Section {
                        Text("\(periodName)还没有播放记录，听歌后这里按真实记录统计。")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    statsContent(summary, periodName: periodName)
                }
            } else {
                Section {
                    Text("结束日期不能早于开始日期，请重新选择。")
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                Text("口径：歌曲实际开始播放记 1 次；时长只算实际播放推进的秒数，暂停、缓冲和拖动跳过的部分不计。数据只存在本机。")
                    .font(.caption).foregroundStyle(.secondary)
                if store.legacyStatsDiscarded {
                    Text("旧版本统计口径有误，旧数据已备份并清零，从现在起按真实记录统计。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if store.corruptStatsBackedUp {
                    Text("统计文件损坏读不出来，原文件已备份为 echonest-stats.corrupt.json，从现在起重新记录。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button("清空统计", role: .destructive) {
                    confirmReset = true
                }
                .frame(minHeight: 44)
                .accessibilityHint("清空前会先确认")
            }
        }
        .echoFormBackdrop()
        .contentMargins(.top, 16, for: .scrollContent)
        .navigationTitle("听歌报告").navigationBarTitleDisplayMode(.inline)
        .id(model.statsRevision)
        .onChange(of: chartIdentity) { _ in
            // 换周期/时间段/指标后，原来选中的柱序号不再对应，清掉选中。
            selectedBar = nil
        }
        .confirmationDialog("清空全部听歌统计？", isPresented: $confirmReset,
                            titleVisibility: .visible) {
            Button("清空统计", role: .destructive) {
                store.reset()
                model.statsRevision += 1
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("所有周期的播放次数与时长记录都会清除，无法恢复。")
        }
    }

    /// 换周期、换自定义区间或换指标时用来作废柱状图选中项。
    private var chartIdentity: String {
        "\(period.rawValue)|\(useCustom)|\(customStart.timeIntervalSince1970)|\(customEnd.timeIntervalSince1970)|\(metric.rawValue)"
    }

    @ViewBuilder
    private func statsContent(_ summary: StatsSummary, periodName: String) -> some View {
        Section("\(periodName)总览") {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10),
                                GridItem(.flexible(), spacing: 10)],
                      spacing: 10) {
                statTile("clock.fill", Color(red: 0.20, green: 0.56, blue: 0.92),
                         durationText(summary.listenedSeconds), "听歌时长")
                statTile("play.circle.fill", Color(red: 0.95, green: 0.36, blue: 0.36),
                         "\(summary.playCount) 次", "播放次数")
                statTile("music.note", Color(red: 0.66, green: 0.36, blue: 0.90),
                         "\(summary.distinctTracks) 首", "听过的歌")
                statTile("person.2.fill", Color(red: 0.22, green: 0.72, blue: 0.46),
                         "\(summary.distinctArtists) 位", "听过的歌手")
                statTile("calendar", Color(red: 0.97, green: 0.64, blue: 0.16),
                         "\(summary.activeDays) 天", "听歌天数")
                    .gridCellColumns(2)
            }
            .padding(.vertical, 4)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 4, leading: 16,
                                      bottom: 4, trailing: 16))
            // 只有有播放记录才进 statsContent，空数据没有分享入口，
            // 空状态文案已说明听歌后才统计。
            shareReportRow(summary, periodName: periodName)
        }
        Section("趋势") {
            Picker("指标", selection: $metric) {
                ForEach(EchoStatsMetric.allCases, id: \.self) { item in
                    Text(item.displayName).tag(item)
                }
            }
            .pickerStyle(.segmented)
            EchoStatsBarChart(buckets: summary.buckets, metric: metric,
                              monthly: summary.bucketsAreMonthly,
                              selectedBar: $selectedBar)
                .padding(.vertical, 4)
        }
        let activeBuckets = summary.buckets.filter { $0.playCount > 0 }
        if !activeBuckets.isEmpty {
            Section(summary.bucketsAreMonthly ? "逐月明细" : "逐日明细") {
                ForEach(activeBuckets) { bucket in
                    Button {
                        if let index = summary.buckets.firstIndex(of: bucket) {
                            selectedBar = index
                        }
                    } label: {
                        HStack {
                            Text(bucketLabel(bucket.date, monthly: summary.bucketsAreMonthly))
                                .foregroundStyle(.primary)
                            Spacer()
                            Text(bucket.playCount == 0 ? "—"
                                 : "\(bucket.playCount) 次 · \(durationText(bucket.totalListenedSeconds))")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("在趋势图里选中这一段")
                }
            }
        }
        Section("最常听的歌") {
            ForEach(Array(summary.topTracks.enumerated()), id: \.element.id) { index, stat in
                HStack {
                    Text("\(index + 1)").foregroundStyle(.secondary)
                        .frame(width: 24, alignment: .leading)
                    VStack(alignment: .leading) {
                        Text(stat.title).lineLimit(1)
                        Text(stat.artist).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("\(stat.playCount) 次 · \(durationText(stat.totalListenedSeconds))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        Section("最常听的歌手") {
            ForEach(Array(summary.topArtists.enumerated()), id: \.element.id) { index, stat in
                HStack {
                    Text("\(index + 1)").foregroundStyle(.secondary)
                        .frame(width: 24, alignment: .leading)
                    VStack(alignment: .leading) {
                        Text(stat.artist).lineLimit(1)
                        Text("\(stat.trackCount) 首歌").font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("\(stat.playCount) 次 · \(durationText(stat.totalListenedSeconds))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        if !summary.topAlbums.isEmpty {
            Section("最常听的专辑") {
                ForEach(Array(summary.topAlbums.enumerated()), id: \.element.id) { index, stat in
                    HStack {
                        Text("\(index + 1)").foregroundStyle(.secondary)
                            .frame(width: 24, alignment: .leading)
                        VStack(alignment: .leading) {
                            Text(stat.album).lineLimit(1)
                            Text(stat.artist).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("\(stat.playCount) 次 · \(durationText(stat.totalListenedSeconds))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func rangeLabel(_ range: EchoStatsRange) -> String {
        // range.end 是开区间（结束当天 + 1 天），显示时减回当天。
        let last = Calendar.current.date(byAdding: .day, value: -1, to: range.end) ?? range.end
        let first = Self.rangeFormatter.string(from: range.start)
        let final = Self.rangeFormatter.string(from: last)
        return first == final ? first : "\(first) – \(final)"
    }

    private func bucketLabel(_ date: Date, monthly: Bool) -> String {
        let formatter = monthly ? Self.monthlyFormatter : Self.dailyFormatter
        return formatter.string(from: date)
    }

    private func durationText(_ seconds: Double) -> String {
        echoStatsDurationText(seconds)
    }

    // MARK: 分享报告图

    /// 分享图的数据身份：周期名 + 卡片上实际显示的全部文案。
    /// 时长用显示文案不用原始秒数：播放中秒数每秒变、卡面一分钟才变，
    /// 按秒数作身份会让分享行每秒闪回「生成中」反复重渲染。
    private func shareIdentity(_ summary: StatsSummary, periodName: String) -> String {
        "\(periodName)|\(echoStatsDurationText(summary.listenedSeconds))"
            + "|\(summary.playCount)|\(summary.distinctTracks)"
            + "|\(summary.distinctArtists)|\(summary.activeDays)"
    }

    /// 「分享报告图」行：图与当前数据对得上才给 ShareLink；
    /// 生成中给占位、失败给重试，不出现点了没反应的死入口。
    private func shareReportRow(_ summary: StatsSummary,
                                periodName: String) -> some View {
        let identity = shareIdentity(summary, periodName: periodName)
        return Group {
            if shareReportIdentity == identity, let shareReport {
                ShareLink(item: shareReport,
                          preview: SharePreview("\(periodName)听歌报告",
                                                image: shareReport.previewImage)) {
                    Label("分享报告图", systemImage: "square.and.arrow.up")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(Color.accentColor, in: Capsule())
                        .contentShape(Capsule())
                }
                .accessibilityHint("把当前周期的听歌报告图分享出去")
            } else if shareReportFailedIdentity == identity {
                Button {
                    shareReportFailedIdentity = nil
                    shareAttempt += 1
                } label: {
                    Label("报告图生成失败，点按重试",
                          systemImage: "exclamationmark.triangle")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .accessibilityHint("重新生成当前周期的听歌报告图")
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("正在生成报告图…").foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("正在生成报告图")
            }
        }
        .frame(minHeight: 50)
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
        .task(id: "\(identity)#\(shareAttempt)") {
            await renderShareReport(summary, periodName: periodName, identity: identity)
        }
    }

    /// 用 ImageRenderer 把真实数据卡片渲染成 PNG（最低 iOS 18 / macOS 15，
    /// ImageRenderer 自 iOS 16 / macOS 13 可用）。同步渲染、主线程执行，
    /// 换周期时旧任务已取消，不会把旧图写回盖掉新图。
    @MainActor
    private func renderShareReport(_ summary: StatsSummary,
                                   periodName: String, identity: String) {
        // 调用方保证 playCount > 0；这里再守一道，空数据不生成分享图。
        guard summary.playCount > 0 else {
            shareReportFailedIdentity = identity
            return
        }
        let renderer = ImageRenderer(
            content: EchoStatsReportCard(periodName: periodName, summary: summary))
        renderer.scale = 3
        renderer.isOpaque = true
        guard let cgImage = renderer.cgImage,
              let pngData = Self.pngData(from: cgImage) else {
            if !Task.isCancelled { shareReportFailedIdentity = identity }
            return
        }
        guard !Task.isCancelled else { return }
        shareReport = EchoStatsReportImage(
            pngData: pngData,
            previewImage: Image(decorative: cgImage, scale: 3))
        shareReportIdentity = identity
        shareReportFailedIdentity = nil
    }

    /// CGImage 编 PNG（ImageIO，iOS/macOS 通用，不绑 UIKit）。
    private static func pngData(from cgImage: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}

/// 分享出去的报告图：PNG 数据走 Transferable，预览图与实际分享的是同一张。
private struct EchoStatsReportImage: Transferable {
    let pngData: Data
    let previewImage: Image

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { report in
            report.pngData
        }
        .suggestedFileName("EchoNest-听歌报告.png")
    }
}

/// 听歌报告分享卡：只画当前 summary 的真实数字。
/// 固定深色卡面、固定字号档，渲染结果不随系统深浅色/动态字号变化；
/// 颜色全部写死，不用 accentColor/语义色，避免离屏渲染取到默认色。
private struct EchoStatsReportCard: View {
    let periodName: String
    let summary: StatsSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 12) {
                EchoGlyphTile(systemName: "music.note",
                              tint: Color(red: 0.20, green: 0.56, blue: 0.92),
                              side: 42)
                VStack(alignment: .leading, spacing: 2) {
                    Text("EchoNest")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.65))
                    Text("听歌报告")
                        .font(.system(.title2, design: .rounded, weight: .bold))
                        .foregroundStyle(.white)
                }
                Spacer(minLength: 0)
            }
            Text(periodName)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.white.opacity(0.14), in: Capsule())
            VStack(alignment: .leading, spacing: 4) {
                Text(echoStatsDurationText(summary.listenedSeconds))
                    .font(.system(size: 44, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Label("听歌时长", systemImage: "clock.fill")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.7))
            }
            // 不用 LazyVGrid：懒布局离屏渲染可能缺块，固定两行两列用普通堆栈。
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    tile("play.circle.fill",
                         Color(red: 0.95, green: 0.36, blue: 0.36),
                         "\(summary.playCount) 次", "播放次数")
                    tile("music.note",
                         Color(red: 0.66, green: 0.36, blue: 0.90),
                         "\(summary.distinctTracks) 首", "听过的歌")
                }
                HStack(spacing: 12) {
                    tile("person.2.fill",
                         Color(red: 0.22, green: 0.72, blue: 0.46),
                         "\(summary.distinctArtists) 位", "听过的歌手")
                    tile("calendar",
                         Color(red: 0.97, green: 0.64, blue: 0.16),
                         "\(summary.activeDays) 天", "听歌天数")
                }
            }
            Text("数据来自本机真实播放记录")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.5))
        }
        .padding(28)
        .frame(width: 360, alignment: .leading)
        .background(
            LinearGradient(
                colors: [Color(red: 0.07, green: 0.10, blue: 0.20),
                         Color(red: 0.04, green: 0.16, blue: 0.18)],
                startPoint: .topLeading, endPoint: .bottomTrailing))
        .environment(\.colorScheme, .dark)
        .environment(\.dynamicTypeSize, .large)
    }

    private func tile(_ icon: String, _ tint: Color,
                      _ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            EchoGlyphTile(systemName: icon, tint: tint, side: 26)
            Text(value)
                .font(.system(.title3, design: .rounded, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.white.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: EchoTheme.radiusTile,
                                         style: .continuous))
    }
}

/// 秒数转「x 秒 / x 分钟 / x 小时 y 分钟」。
private func echoStatsDurationText(_ seconds: Double) -> String {
    let total = Int(seconds.rounded())
    if total < 60 { return "\(total) 秒" }
    if total < 3600 { return "\(total / 60) 分钟" }
    let hours = total / 3600
    let minutes = (total % 3600) / 60
    return minutes == 0 ? "\(hours) 小时" : "\(hours) 小时 \(minutes) 分钟"
}

/// 听歌报告可交互柱状图：柱高按所选指标归一化，按住/拖动选中柱子，
/// 下方显示该柱的日期与数值。取点、归一化与触点命中都在 EchoStatsChart（Linux 有单测）。
struct EchoStatsBarChart: View {
    let buckets: [DayPlayStat]
    let metric: EchoStatsMetric
    let monthly: Bool
    @Binding var selectedBar: Int?

    private static let dayFormatter: DateFormatter = makeFormatter("M/d")
    private static let monthFormatter: DateFormatter = makeFormatter("yyyy/M")
    private static func makeFormatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = format
        return formatter
    }

    private var points: [EchoStatsChartPoint] {
        EchoStatsChart.points(
            buckets: buckets.map {
                EchoStatsBucketInput(date: $0.date, playCount: $0.playCount,
                                     listenedSeconds: $0.totalListenedSeconds)
            },
            metric: metric)
    }

    var body: some View {
        let points = self.points
        let maxValue = EchoStatsChart.maxValue(points)
        let selected = EchoStatsChart.selectedPoint(points, index: selectedBar)
        VStack(alignment: .leading, spacing: 10) {
            if points.isEmpty {
                Text("这个时间段没有可画的数据。")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                GeometryReader { geo in
                    let count = points.count
                    let width = max(1, geo.size.width)
                    let height = max(1, geo.size.height)
                    let spacing = barSpacing(count)
                    let barWidth = min(28, max(1, (width - spacing * CGFloat(max(0, count - 1)))
                        / CGFloat(count)))
                    HStack(alignment: .bottom, spacing: spacing) {
                        ForEach(points) { point in
                            VStack(spacing: 4) {
                                if count <= 14, point.value > 0 {
                                    Text(valueText(point.value))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .fixedSize()
                                }
                                RoundedRectangle(cornerRadius: min(6, barWidth / 2),
                                                 style: .continuous)
                                    .fill(barStyle(point, maxValue: maxValue))
                                    .frame(width: barWidth,
                                           height: barHeight(point, maxValue: maxValue,
                                                             height: height - 20))
                            }
                            .frame(maxHeight: height, alignment: .bottom)
                        }
                    }
                    .frame(width: width, height: height, alignment: .bottom)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                selectedBar = EchoStatsChart.selection(
                                    current: selectedBar,
                                    atX: Double(value.location.x),
                                    width: Double(width), count: count)
                            }
                    )
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(metric.displayName)柱状图")
                    .accessibilityValue(selected.map(accessibilityText) ?? "未选中柱子")
                }
                .frame(height: 150)
                HStack {
                    Text(dateLabel(points[0].date))
                    Spacer()
                    if points.count > 2 {
                        Text(dateLabel(points[points.count / 2].date))
                        Spacer()
                    }
                    if points.count > 1 {
                        Text(dateLabel(points[points.count - 1].date))
                    }
                }
                .font(.caption2).foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                if let selected {
                    Circle().fill(Color.accentColor).frame(width: 8, height: 8)
                    Text(dateLabel(selected.date))
                        .font(.subheadline.weight(.semibold))
                    Text("·").foregroundStyle(.secondary)
                    Text(valueText(selected.value))
                        .font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                    Button("取消选中") { selectedBar = nil }
                        .font(.caption).buttonStyle(.borderless)
                } else if !points.isEmpty {
                    Image(systemName: "hand.draw").foregroundStyle(.secondary)
                    Text("按住或拖动柱状图查看某一段；\(metric.displayName)最高 \(valueText(maxValue))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(minHeight: 22)
        }
    }

    private func barSpacing(_ count: Int) -> CGFloat {
        if count > 40 { return 1 }
        if count > 16 { return 2 }
        if count > 8 { return 4 }
        return 8
    }

    private func barHeight(_ point: EchoStatsChartPoint, maxValue: Double,
                           height: CGFloat) -> CGFloat {
        // 0 值也留一条细底线，能看出这一段存在、只是没播。
        guard point.value > 0 else { return 2 }
        let fraction = EchoStatsChart.fraction(value: point.value, maxValue: maxValue)
        return max(2, CGFloat(fraction) * max(1, height - 2))
    }

    private func barStyle(_ point: EchoStatsChartPoint, maxValue: Double) -> AnyShapeStyle {
        if point.index == selectedBar {
            return AnyShapeStyle(Color.accentColor)
        }
        if point.value <= 0 || maxValue <= 0 {
            return AnyShapeStyle(Color.secondary.opacity(0.25))
        }
        return AnyShapeStyle(LinearGradient(
            colors: [Color.accentColor.opacity(0.9), Color.accentColor.opacity(0.5)],
            startPoint: .top, endPoint: .bottom))
    }

    private func dateLabel(_ date: Date) -> String {
        (monthly ? Self.monthFormatter : Self.dayFormatter).string(from: date)
    }

    private func valueText(_ value: Double) -> String {
        switch metric {
        case .plays: return "\(Int(value.rounded())) 次"
        case .duration: return echoStatsDurationText(value)
        }
    }

    private func accessibilityText(_ point: EchoStatsChartPoint) -> String {
        "\(dateLabel(point.date)) \(valueText(point.value))"
    }
}

struct FolderBrowseView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        List { folderRows(model.localFolderTree, depth: 0) }
            .echoFormBackdrop()
            .navigationTitle("文件夹").navigationBarTitleDisplayMode(.inline)
            .overlay {
                if model.localTracks.isEmpty {
                    Text("还没有本地歌曲").foregroundStyle(.secondary)
                }
            }
    }
    private func folderRows(_ node: AppModel.FolderNode, depth: Int) -> AnyView {
        AnyView(folderRowsContent(node, depth: depth))
    }
    @ViewBuilder
    private func folderRowsContent(_ node: AppModel.FolderNode, depth: Int) -> some View {
        ForEach(node.folders) { folder in
            DisclosureGroup {
                folderRows(folder, depth: depth + 1)
            } label: {
                Label(folder.name, systemImage: "folder")
            }
        }
        ForEach(node.tracks) { track in
            Button {
                Task { await model.play(track, in: node.tracks) }
            } label: {
                HStack {
                    Image(systemName: "music.note").foregroundStyle(.secondary)
                    VStack(alignment: .leading) {
                        Text(track.title).lineLimit(1)
                        Text("\(track.artist) · \(model.rowQualityText(for: track))").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

struct BatchEditView: View {
    @ObservedObject var model: AppModel
    @State private var selected: Set<String> = []
    @State private var artist = ""
    @State private var album = ""
    var body: some View {
        Form {
            Section("改成（留空不改）") {
                TextField("歌手", text: $artist)
                TextField("专辑", text: $album)
                Button("应用到选中的 \(selected.count) 首") {
                    let tracks = model.localTracks.filter { selected.contains($0.id) }
                    Task {
                        await model.batchEditLocal(
                            tracks: tracks,
                            artist: artist.isEmpty ? nil : artist,
                            album: album.isEmpty ? nil : album)
                        // 应用完成后的曲目 id 可能因标签变化而变化，旧选择作废。
                        selected.removeAll()
                    }
                }
                .disabled(selected.isEmpty || (artist.isEmpty && album.isEmpty))
            }
            Section("本地歌曲") {
                ForEach(model.localTracks) { track in
                    Button {
                        if selected.contains(track.id) { selected.remove(track.id) }
                        else { selected.insert(track.id) }
                    } label: {
                        HStack {
                            Image(systemName: selected.contains(track.id)
                                  ? "checkmark.circle.fill" : "circle")
                            VStack(alignment: .leading) {
                                Text(track.title).lineLimit(1)
                                Text("\(track.artist) · \(model.rowQualityText(for: track))").font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .echoFormBackdrop()
        .navigationTitle("批量编辑标签").navigationBarTitleDisplayMode(.inline)
    }
}

struct DownloadsManageView: View {
    @ObservedObject var model: AppModel
    @State private var downloadedBytes: Int64 = 0
    var body: some View {
        Form {
            Section("已下载") {
                LabeledContent("歌曲", value: "\(model.downloadedTracks.count) 首")
                LabeledContent("占用", value: ByteCountFormatter.string(
                    fromByteCount: downloadedBytes, countStyle: .file))
                ForEach(model.downloadedTracks) { track in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(track.title).lineLimit(1)
                            Text("\(track.artist) · \(model.rowQualityText(for: track))").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(role: .destructive) {
                            Task { await model.deleteLocal(track) }
                        } label: {
                            Image(systemName: "trash")
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("删除下载 \(track.title)")
                    }
                }
            }
            Section("下载队列") {
                Toggle("暂停下载", isOn: $model.downloadsPaused)
                if let active = model.activeDownloadTrack {
                    HStack {
                        Text("正在下载：\(active.title)").lineLimit(1); Spacer()
                        Button("取消") { model.cancelQueuedDownload(active) }
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                }
                if model.downloadQueueTracks.isEmpty && model.activeDownloadTrack == nil {
                    Text("队列为空").foregroundStyle(.secondary)
                }
                ForEach(model.downloadQueueTracks) { track in
                    HStack {
                        Text(track.title).lineLimit(1); Spacer()
                        Button("取消") { model.cancelQueuedDownload(track) }
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                }
            }
        }
        .echoFormBackdrop()
        .navigationTitle("离线下载").navigationBarTitleDisplayMode(.inline)
        .task(id: model.downloadedTracks.map(\.id).joined(separator: "|")) {
            downloadedBytes = model.downloadedBytes
        }
    }
}

struct BackupM3UView: View {
    @ObservedObject var model: AppModel
    @State private var exportingM3U = false
    @State private var exportingBackup = false
    @State private var importing = false
    /// 已读出、待用户确认的备份：恢复会覆盖现有数据，先确认再动手。
    @State private var pendingBackup: BackupData?
    var body: some View {
        Form {
            Section("歌单 m3u") {
                Button("导出我喜欢为 m3u") { exportingM3U = true }
                Button("导入 m3u 并播放匹配到的歌") { importing = true }
                Text("导入按路径或歌名+歌手匹配曲库里已有的歌，匹配不到的跳过。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("备份恢复") {
                Button("导出备份（收藏/最近/设置）") { exportingBackup = true }
                Button("导入备份恢复") { importing = true }
            }
        }
        .echoFormBackdrop()
        .navigationTitle("导入导出与备份").navigationBarTitleDisplayMode(.inline)
        .fileExporter(isPresented: $exportingM3U,
                      document: TextDocument(text: model.exportM3U(tracks: model.favorites)),
                      contentType: .plainText, defaultFilename: "echonest-favorites.m3u") { result in
            if case .failure = result {
                model.importNotice = "m3u 导出失败，检查可用存储空间后重试"
            }
        }
        .fileExporter(isPresented: $exportingBackup,
                      document: TextDocument(text: (try? model.makeBackup().encode())
                          .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"),
                      contentType: .json, defaultFilename: "echonest-backup.json") { result in
            if case .failure = result {
                model.importNotice = "备份导出失败，检查可用存储空间后重试"
            }
        }
        .fileImporter(isPresented: $importing,
                      allowedContentTypes: [.plainText, .json, .data]) { result in
            switch result {
            case .failure:
                model.importNotice = "读取文件失败，请重试"
            case .success(let url):
                importFile(at: url)
            }
        }
        .confirmationDialog("恢复备份会覆盖当前的收藏、最近播放和部分设置",
                            isPresented: Binding(get: { pendingBackup != nil },
                                                 set: { if !$0 { pendingBackup = nil } }),
                            titleVisibility: .visible) {
            Button("恢复", role: .destructive) {
                if let backup = pendingBackup { model.restoreBackup(backup) }
                pendingBackup = nil
            }
            Button("取消", role: .cancel) { pendingBackup = nil }
        } message: {
            if let backup = pendingBackup {
                Text("备份包含收藏 \(backup.favorites.count) 首、最近播放 \(backup.recent.count) 首和部分设置。")
            }
        }
    }

    /// 导入文件：是备份就先弹确认；否则按 m3u 文本导入并播放匹配到的第一首。
    private func importFile(at url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            model.importNotice = "读取文件失败，请重试"
            return
        }
        do {
            pendingBackup = try BackupData.decode(from: data)
            return
        } catch let error as BackupDataError {
            // 版本过新的备份明确拒绝；不是备份的 JSON/文本继续按 m3u 尝试。
            if case .unsupportedVersion = error {
                model.importNotice = error.errorDescription ?? "备份版本过新，当前版本无法恢复"
                return
            }
        } catch {
            // 理论上 decode 只抛 BackupDataError；兜底按 m3u 处理。
        }
        guard let text = String(data: data, encoding: .utf8) else {
            model.importNotice = "文件读不出来：既不是备份也不是 m3u 文本"
            return
        }
        let matched = model.importM3U(text: text)
        if let first = matched.first {
            Task { await model.play(first, in: matched) }
        } else {
            model.importNotice = "m3u 里没有匹配到曲库中的歌"
        }
    }
}

struct TextDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText, .json] }
    var text: String
    init(text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws {
        text = configuration.file.regularFileContents
            .flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

struct WiFiTransferView: View {
    @ObservedObject var model: AppModel
    @StateObject private var server = WiFiTransferServer()
    /// 点了开启后等监听就绪的过渡态：避免用户面对一个没反应的按钮连点。
    @State private var starting = false
    /// 开启尝试的代次：延时兜底只认最后一次尝试。
    @State private var startAttempt = 0
    var body: some View {
        Form {
            Section {
                if server.isRunning {
                    if server.urlText.isEmpty {
                        Label("没找到局域网地址，确认手机已连上 Wi-Fi 再试",
                              systemImage: "wifi.exclamationmark")
                            .foregroundStyle(.orange)
                        Text("访问码 \(server.accessCode)").foregroundStyle(.secondary)
                    } else {
                        Text("在同一 Wi-Fi 的电脑/手机浏览器打开：")
                        Text(server.urlText).font(.headline.monospaced())
                            .textSelection(.enabled)
                        Text("访问码 \(server.accessCode)").foregroundStyle(.secondary)
                    }
                    Button("停止", role: .destructive) {
                        startAttempt += 1
                        starting = false
                        server.stop()
                    }
                } else {
                    Button {
                        starting = true
                        startAttempt += 1
                        let attempt = startAttempt
                        server.start { urls in
                            Task { @MainActor in await model.importLocal(urls) }
                        }
                        // 监听起不来（端口被占等）时服务端不会回调，这里兜底复位。
                        // 只复位本次尝试，避免上一次的延时把新一轮「正在开启」提前关掉。
                        Task { @MainActor in
                            try? await Task.sleep(for: .seconds(3))
                            if attempt == startAttempt { starting = false }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            if starting {
                                ProgressView()
                            }
                            Text(starting ? "正在开启…" : "开启 Wi-Fi 传歌")
                        }
                    }
                    .disabled(starting)
                    Text("地址带 6 位访问码，没码传不进来。用完记得关。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .onChange(of: server.isRunning) { _, running in
            if running {
                startAttempt += 1
                starting = false
            }
        }
        .echoFormBackdrop()
        .navigationTitle("Wi-Fi 传歌").navigationBarTitleDisplayMode(.inline)
        .onDisappear {
            startAttempt += 1
            starting = false
            server.stop()
        }
    }
}

/// 候选封面小图：行里只拉缩略图（网易云 param=200、iTunes
/// 200x200），自下载+缩略图解码+失败重试一次。以前 AsyncImage
/// 直接拉 3000px 原图，整列候选全灰半天出不来（真机 bug）。
private struct CandidateArtworkView: View {
    let url: URL
    @State private var image: Image?
    @State private var loadedFor: URL?

    private var thumbnailURL: URL {
        var text = url.absoluteString
        if text.hasPrefix("http://") {
            text = "https://" + text.dropFirst(7)
        }
        if let host = url.host, host.hasSuffix("music.126.net") {
            if let range = text.range(
                of: "param=[0-9]+y[0-9]+", options: .regularExpression) {
                text.replaceSubrange(range, with: "param=200y200")
            } else {
                text += (text.contains("?") ? "&" : "?") + "param=200y200"
            }
        } else if let range = text.range(
            of: "[0-9]+x[0-9]+bb", options: .regularExpression) {
            text.replaceSubrange(range, with: "200x200bb")
        }
        return URL(string: text) ?? url
    }

    var body: some View {
        Color.clear
            .overlay {
                ZStack {
                    Color.secondary.opacity(0.2)
                    if let image, loadedFor == url {
                        image.resizable().scaledToFill()
                    } else {
                        Image(systemName: "music.note")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .task(id: url) {
                image = nil
                loadedFor = nil
                let wanted = url
                for attempt in 0..<2 {
                    if attempt > 0 {
                        try? await Task.sleep(
                            nanoseconds: 1_000_000_000)
                    }
                    guard !Task.isCancelled else { return }
                    if let (data, response) = try? await URLSession.shared
                        .data(from: thumbnailURL),
                       (response as? HTTPURLResponse)
                           .map({ (200..<300).contains($0.statusCode) })
                           ?? true,
                       !data.isEmpty {
                        #if canImport(UIKit)
                        let decoded = await Task.detached(priority: .utility) {
                            echoThumbnail(data, maxPixel: 200)
                        }.value
                        guard !Task.isCancelled else { return }
                        if let decoded {
                            image = Image(uiImage: decoded)
                            loadedFor = wanted
                            return
                        }
                        #else
                        _ = data
                        #endif
                    }
                }
            }
    }
}

/// 匹配歌曲页：播放页更多菜单 / 设置共用。歌名歌手可改（云盘歌
/// 文件名解析不准时手动纠），打开自动搜，点候选即套用封面/歌词/信息。
struct MatchSongView: View {
    @ObservedObject var model: AppModel
    let track: Track
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var artist: String
    @State private var candidates: [MetadataCandidate] = []
    @State private var searching = false
    @State private var applyingID: String?
    @State private var message: String?

    init(model: AppModel, track: Track) {
        self.model = model
        self.track = track
        let query = AppModel.matchQuery(for: track)
        _title = State(initialValue: query?.title ?? track.title)
        _artist = State(initialValue: query?.artist ?? track.artist)
    }

    var body: some View {
        Form {
            Section("这首歌") {
                TextField("歌名", text: $title)
                    .submitLabel(.search)
                    .onSubmit { if canSearch { search() } }
                TextField("歌手", text: $artist)
                    .submitLabel(.search)
                    .onSubmit { if canSearch { search() } }
                if let matched = model.matchedMetadata(for: track) {
                    Text("已匹配：\(matched.candidate.artist) - \(matched.candidate.title)"
                         + (matched.auto ? "（自动）" : "（手动）"))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Button(searching ? "搜索中…" : "搜索匹配") { search() }
                    .disabled(!canSearch)
                Text("自动匹配多源查找（iTunes、Deezer、MusicBrainz、LRCLIB），判定同歌才套；手动点候选按你选的套，封面、歌词、专辑一起补。")
                    .font(.footnote).foregroundStyle(.secondary)
                if let message { Text(message).foregroundStyle(.secondary) }
            }
            Section("候选") {
                if candidates.isEmpty, !searching {
                    Text("暂无候选，改歌名/歌手再搜。").foregroundStyle(.secondary)
                }
                ForEach(candidates) { candidate in
                    Button {
                        applyingID = candidate.id
                        Task {
                            let ok = await model.applyOnlineCandidate(
                                candidate, to: track)
                            applyingID = nil
                            if ok { dismiss() }
                            else { message = "匹配失败，再试一次" }
                        }
                    } label: {
                        HStack(spacing: 12) {
                            if let url = candidate.artworkURL {
                                CandidateArtworkView(url: url)
                                    .frame(width: 48, height: 48)
                            } else {
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(Color.secondary.opacity(0.2))
                                    .frame(width: 48, height: 48)
                                    .overlay {
                                        Image(systemName: "music.note")
                                            .foregroundStyle(.secondary)
                                    }
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(candidate.title).lineLimit(1)
                                Text(candidate.artist
                                     + (candidate.album.map { " · \($0)" }
                                        ?? ""))
                                    .font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Text(candidate.source.displayName
                                     + durationText(candidate)
                                     + (isStrict(candidate)
                                        ? " · 可自动匹配" : " · 手动确认"))
                                    .font(.caption2)
                                    .foregroundStyle(isStrict(candidate)
                                                     ? .green : .orange)
                            }
                            Spacer()
                            if applyingID == candidate.id {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(applyingID != nil)
                }
            }
        }
        .echoFormBackdrop()
        .navigationTitle("匹配歌曲").navigationBarTitleDisplayMode(.inline)
        .task { if candidates.isEmpty { search() } }
    }

    private var canSearch: Bool {
        !searching
            && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func search() {
        guard canSearch || searching else { return }
        searching = true; message = nil
        let queryTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let queryArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            do {
                candidates = try await OnlineMetadataService().searchCandidates(
                    title: queryTitle, artist: queryArtist,
                    duration: track.durationSeconds.map(Double.init),
                    album: track.album)
                if candidates.isEmpty { message = "没找到候选" }
            } catch {
                message = "搜索失败，检查网络再试"
            }
            searching = false
        }
    }

    private func durationText(_ candidate: MetadataCandidate) -> String {
        guard let seconds = candidate.durationSeconds else { return "" }
        let total = Int(seconds.rounded())
        return String(format: " · %d:%02d", total / 60, total % 60)
    }

    private func isStrict(_ candidate: MetadataCandidate) -> Bool {
        OnlineMetadataService.isAutoMatch(
            candidate, title: title, artist: artist,
            duration: track.durationSeconds.map(Double.init))
    }
}

struct OnlineMetadataView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        if let track = model.currentTrack {
            MatchSongView(model: model, track: track)
        } else {
            Form {
                Text("先播放一首歌，再来匹配。").foregroundStyle(.secondary)
            }
            .echoFormBackdrop()
            .navigationTitle("匹配歌曲").navigationBarTitleDisplayMode(.inline)
        }
    }
}
