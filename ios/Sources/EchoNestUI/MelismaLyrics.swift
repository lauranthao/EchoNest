import Foundation
import PlaybackCore
#if canImport(Combine)
import Combine
#endif
#if canImport(CoreGraphics)
import CoreGraphics
#endif
#if canImport(ImageIO)
import ImageIO
#endif
#if canImport(SwiftUI)
import SwiftUI
#endif
import MelismaBackground
import MelismaControls
import MelismaFormats
import MelismaKit
import MelismaModel
import MelismaStage

/// 歌词舞台桥：AppModel 的播放状态（位置/播放/倍速/偏移）同步进
/// LyricsController，歌词原文走多格式解析后装入控制器。
/// 同步只进控制器、不发布 SwiftUI 状态，进度 tick 不拖全页重绘；
/// 只有封面图与文档就绪两个低频状态会发布。
@MainActor
final class MelismaLyricsBridge: ObservableObject {
    let controller = LyricsController()
    @Published private(set) var artwork: CGImage?
    @Published private(set) var hasDocument = false
    /// 当前文档是否逐字扫光（真实逐字或行级拆字后为 true）。
    @Published private(set) var isWordTimed = false
    /// 歌词翻译开关与译文（原文行 -> 译文），舞台配置与文档层都用。
    @Published private(set) var showsTranslation = true
    private var translationMap: [String: String] = [:]
    private var lastDocument: MelismaModel.LyricsDocument?
    private var lastDuration: Double = 0

    private var lyricsGeneration = 0
    private var artworkGeneration = 0
    private var parseTask: Task<Void, Never>?
    // 最近一次播放状态：解析完成装入时用最新位置锚定，不用旧捕获值。
    private var lastPosition: Double = 0
    private var lastPlaying = false
    private var lastRate: Double = 1
    private var lastOffset: Double = 0

    /// 歌词变更（切歌/加载完成/匹配套用/导入/删除）时调用。
    /// 原文优先（逐字格式不丢），无原文但有行时间轴时拼 LRC 再解析；
    /// 纯文本无时间轴解析不出文档，hasDocument=false，界面退回静态列表。
    func updateLyrics(_ lyrics: Lyrics?, position: Double, playing: Bool,
                      rate: Double, offset: Double, duration: Double) {
        lastPosition = position
        lastPlaying = playing
        lastRate = rate
        lastOffset = offset
        lastDuration = duration
        translationMap = [:]
        lyricsGeneration += 1
        let generation = lyricsGeneration
        parseTask?.cancel()
        guard let lyrics, let text = Self.parseText(for: lyrics) else {
            controller.clear(time: max(0, position + offset), playing: playing)
            lastDocument = nil
            hasDocument = false
            isWordTimed = false
            return
        }
        parseTask = Task { [weak self] in
            let result = try? await LyricsPipeline(.playback).processAsync(text)
            guard let self, generation == self.lyricsGeneration,
                  !Task.isCancelled else { return }
            guard let result,
                  !result.cleanReport.isInstrumentalPlaceholder,
                  !result.document.isEmpty else {
                self.controller.clear(
                    time: max(0, self.lastPosition + self.lastOffset),
                    playing: self.lastPlaying)
                self.lastDocument = nil
                self.hasDocument = false
                self.isWordTimed = false
                return
            }
            let time = max(0, self.lastPosition + self.lastOffset)
            // 行级源（普通 LRC / LRCLIB / Jellyfin 等）整排一起亮：
            // 装入前按行时长拆字扫光；带真实逐字时间的行原样保留。
            let document = Self.applyingTranslations(
                Self.wordSwept(result.document), map: self.translationMap)
            self.lastDocument = document
            // 用最新时长：解析是异步的，期间引擎可能已报出真实总长，
            // 拿进入时的旧值会把刚设上的时长又盖回 nil。
            self.controller.install(
                document: document,
                mediaDuration: self.lastDuration > 0 ? self.lastDuration : nil,
                time: time, playing: self.lastPlaying)
            self.controller.synchronize(
                time: time, playing: self.lastPlaying,
                rate: self.lastRate > 0 ? self.lastRate : 1, seek: true)
            self.isWordTimed = document.isWordTimed
            self.hasDocument = true
        }
    }

    /// 播放时钟同步：位置 tick / 暂停 / 缓冲 / 倍速 / 偏移调节都走这里。
    /// 暂停时 playing=false 且 rate 仍传正数，歌词时钟才停得住。
    func sync(position: Double, playing: Bool, rate: Double, offset: Double,
              seek: Bool = false, cascade: Bool = false) {
        lastPosition = position
        lastPlaying = playing
        lastRate = rate
        lastOffset = offset
        controller.synchronize(
            time: max(0, position + offset), playing: playing,
            rate: rate > 0 ? rate : 1,
            seek: seek || cascade,
            motion: cascade ? .cascade : .immediate)
    }

    func setDuration(_ duration: Double) {
        controller.setMediaDuration(duration > 0 ? duration : nil)
    }

    func follow() {
        controller.followCurrentLyrics()
    }

    /// 译文到达/开关变化：挂到每行 translation 层（原文下小字），
    /// 逐字扫光不动；源自带译文的行不覆盖。关开关只藏不删。
    func applyTranslations(_ map: [String: String], enabled: Bool) {
        showsTranslation = enabled
        translationMap = map
        guard var document = lastDocument else { return }
        document = Self.applyingTranslations(document, map: map)
        lastDocument = document
        let time = max(0, lastPosition + lastOffset)
        controller.install(
            document: document,
            mediaDuration: lastDuration > 0 ? lastDuration : nil,
            time: time, playing: lastPlaying)
        controller.synchronize(
            time: time, playing: lastPlaying,
            rate: lastRate > 0 ? lastRate : 1, seek: true)
    }

    nonisolated static func applyingTranslations(
        _ document: MelismaModel.LyricsDocument,
        map: [String: String]
    ) -> MelismaModel.LyricsDocument {
        guard !map.isEmpty else { return document }
        var document = document
        for index in document.groups.indices {
            let line = document.groups[index].main
            let key = line.text.trimmingCharacters(
                in: .whitespacesAndNewlines)
            guard line.translations.isEmpty,
                  let translated = map[key], !translated.isEmpty
            else { continue }
            document.groups[index].main.translations = [
                MelismaModel.LyricTextLayer(
                    language: "", text: translated)
            ]
        }
        return document
    }

    /// 封面数据变更时后台解码成舞台背景图（缩到 512，流体背景够用）。
    func updateArtwork(data: Data?) {
        artworkGeneration += 1
        let generation = artworkGeneration
        guard let data, !data.isEmpty else {
            artwork = nil
            return
        }
        Task { [weak self] in
            let image = await Self.decodeArtwork(data)
            guard let self, generation == self.artworkGeneration else { return }
            self.artwork = image
        }
    }


    /// 行级行拆字：真实逐字行不动；只有行时间的行按行时长逐字分配，
    /// 中文逐字、英文逐词扫光，不再整排一起亮。分配是视觉扫光节奏，
    /// 不冒充源的逐字时间（isEndEstimated 标记）。长间奏不拖慢扫光：
    /// 扫光时长按字数估算封顶，唱完即全亮。
    nonisolated static func wordSwept(
        _ document: MelismaModel.LyricsDocument
    ) -> MelismaModel.LyricsDocument {
        var document = document
        for index in document.groups.indices {
            document.groups[index].main = wordSwept(document.groups[index].main)
            if var background = document.groups[index].background {
                background = wordSwept(background)
                document.groups[index].background = background
            }
        }
        return document
    }

    // PlaybackCore 也有 LyricLine，必须全限定 MelismaModel 的，否则歧义。
    nonisolated private static func wordSwept(
        _ line: MelismaModel.LyricLine
    ) -> MelismaModel.LyricLine {
        guard !line.hasEffectiveWordTiming else { return line }
        let tokens = sweepTokens(line.text)
        guard tokens.count > 1 else { return line }
        let start = line.range.start
        guard start.isFinite, start >= 0 else { return line }
        let totalWeight = tokens.reduce(0) { $0 + $1.weight }
        guard totalWeight > 0 else { return line }
        // 估算演唱时长：每权重约 0.38 秒，封顶 10 秒。
        let estimated = min(10, max(0.8, totalWeight * 0.38))
        let rangeDuration = line.range.end.map { $0 - start }
        let sweepDuration: Double
        if let rangeDuration, rangeDuration > 0.1 {
            // 行区间比估算长很多（间奏）时按估算扫完，不慢慢爬；
            // 区间更短时贴合区间。
            sweepDuration = min(rangeDuration, max(estimated, min(rangeDuration * 0.85, estimated * 1.5)))
            // 上式在区间略长于估算时取区间 85%，避免尾字拖到下一行。
        } else {
            sweepDuration = estimated
        }
        var cursor = start
        var words: [MelismaModel.LyricWord] = []
        for (offset, token) in tokens.enumerated() {
            let duration = sweepDuration * token.weight / totalWeight
            let end = offset == tokens.count - 1
                ? start + sweepDuration : cursor + duration
            words.append(MelismaModel.LyricWord(
                text: token.text,
                range: MelismaModel.LyricRange(
                    start: cursor, end: max(end, cursor + 0.01))))
            cursor = end
        }
        var line = line
        line.words = words
        line.isWordTimed = true
        line.isEndEstimated = true
        if line.range.end == nil || (line.range.end ?? 0) < start + sweepDuration {
            line.range.end = start + sweepDuration
        }
        return line
    }

    /// 拆扫光单元：汉字/假名/谚文逐字，拉丁字母数字成词，
    /// 空格与标点并入前一单元（行首空格丢弃）。
    nonisolated private static func sweepTokens(
        _ text: String
    ) -> [(text: String, weight: Double)] {
        var tokens: [(text: String, weight: Double)] = []
        var latin = ""
        func flushLatin() {
            guard !latin.isEmpty else { return }
            let letters = latin.filter { $0.isLetter || $0.isNumber }.count
            tokens.append((latin, max(1, Double(letters) / 4)))
            latin = ""
        }
        for character in text {
            if character.isWhitespace || character.isPunctuation
                || character.isSymbol {
                flushLatin()
                if !tokens.isEmpty {
                    tokens[tokens.count - 1].text.append(character)
                }
            } else if character.unicodeScalars.allSatisfy({
                $0.properties.isAlphabetic && $0.value < 0x250
            }) || character.isNumber {
                latin.append(character)
            } else {
                flushLatin()
                tokens.append((String(character), 1))
            }
        }
        flushLatin()
        return tokens
    }

    private static func parseText(for lyrics: Lyrics) -> String? {
        if let raw = lyrics.rawText?
            .trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return raw
        }
        guard lyrics.isSynced, !lyrics.lines.isEmpty else { return nil }
        return lyrics.lines.map { line in
            let total = max(0, line.time)
            let minutes = Int(total) / 60
            let seconds = min(total - Double(minutes * 60), 59.999)
            let text = line.text.replacingOccurrences(of: "\n", with: " ")
            return String(format: "[%02d:%06.3f]%@", minutes, seconds, text)
        }.joined(separator: "\n")
    }

    nonisolated private static func decodeArtwork(_ data: Data) async -> CGImage? {
        await Task.detached(priority: .utility) {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil)
            else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 512
            ]
            return CGImageSourceCreateThumbnailAtIndex(
                source, 0, options as CFDictionary)
        }.value
    }
}

#if canImport(SwiftUI)
/// 歌词显示设置（字号/行距倍率）：静态列表与流动舞台共用同一组
/// @AppStorage 键，工具栏滑杆改一处、两处都生效。
/// 行距倍率只作用于静态列表——MelismaKit 的 LyricsConfiguration
/// 没有行距参数，流动歌词行高由字号按固定比例排版（字号变大
/// 行距随之变大），界面文案如实说明，不做假开关。
enum EchoLyricsDisplay {
    static let fontScaleKey = "echonest.lyrics.fontScale"
    static let lineSpacingScaleKey = "echonest.lyrics.lineSpacingScale"
    static let fontScaleRange: ClosedRange<Double> = 0.7...1.4
    static let lineSpacingScaleRange: ClosedRange<Double> = 0.7...1.6

    /// 持久化值可能来自旧版/异常写入，读时夹回合法范围；
    /// 非有限值（NaN/无穷）回退默认 1，避免字号算出 NaN 整页空白。
    static func clampedFontScale(_ value: Double) -> Double {
        value.isFinite
            ? min(max(value, fontScaleRange.lowerBound),
                  fontScaleRange.upperBound)
            : 1
    }

    static func clampedLineSpacingScale(_ value: Double) -> Double {
        value.isFinite
            ? min(max(value, lineSpacingScaleRange.lowerBound),
                  lineSpacingScaleRange.upperBound)
            : 1
    }
}

/// 全屏歌词舞台：流动封面背景铺满整个播放页（含安全区），
/// 歌词只占 lyricsFrame（面板占位区）内渲染、点按与滚动；
/// 非歌词页（封面/队列）歌词层整层离屏，背景继续流——
/// 只设 contentOpacity=0 藏不住间奏三点（overlay 不乘该
/// 不透明度），封面左下角会漏出三个点（真机 bug）。
/// 背景与歌词同画布，中间不插压暗层，压暗靠 backdrop 配置。
struct EchoFullscreenStageView: View {
    @ObservedObject var bridge: MelismaLyricsBridge
    /// 歌词占位区在舞台坐标（窗口左上原点）中的矩形。
    var lyricsFrame: CGRect?
    var showsLyrics = false
    var isFullscreen = false
    var autoScroll = true
    var isPlaying = false
    /// 控制浮层在时底部淡出加深，歌词不压进度条。
    var controlsVisible = true
    var onLineTap: (Double) -> Void
    var onUserScroll: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 动态字体：流动歌词字号跟系统文字大小走（默认 34/40pt 基准）。
    @ScaledMetric(relativeTo: .largeTitle) private var stageFontScale: CGFloat = 36
    /// 用户字号倍率（歌词工具栏设置，与静态列表共用持久化键）。
    @AppStorage(EchoLyricsDisplay.fontScaleKey)
    private var lyricsFontScale = 1.0

    var body: some View {
        MelismaStage(
            controller: bridge.controller,
            configuration: lyricsConfiguration,
            stageConfiguration: MelismaStageConfiguration(
                backdrop: backdropConfiguration,
                backdropFrameStride: 2,
                isPlaying: isPlaying && !reduceMotion,
                lyricsFrame: effectiveLyricsFrame),
            artwork: bridge.artwork)
            .onLineTap { event in onLineTap(event.seekTime) }
            .onUserScroll { _ in onUserScroll() }
            .ignoresSafeArea()
    }

    /// 歌词只在歌词页：非歌词页把歌词框同尺寸移出画布，
    /// 文字/间奏点/页脚一起出画，流动背景不受影响；回歌词页
    /// 原框恢复，布局与滚动状态不变。
    private var effectiveLyricsFrame: CGRect? {
        guard showsLyrics else {
            let frame = lyricsFrame
                ?? CGRect(x: 0, y: 0, width: 320, height: 480)
            return CGRect(x: frame.minX, y: frame.minY - 10_000,
                          width: frame.width, height: frame.height)
        }
        // 宽屏下把舞台歌词栏夹到舒适阅读宽度并居中，与静态歌词保持一致。
        return EchoLyricsReadingWidth.clampedFrame(lyricsFrame)
    }

    private var lyricsConfiguration: LyricsConfiguration {
        var config = LyricsConfiguration()
        let base: CGFloat = isFullscreen ? 40 : 34
        // 动态字体 × 用户倍率；夹取范围比旧版放宽（20–84），
        // 否则倍率拉到两端会被旧 28–64 夹住、滑杆看似没反应。
        let userScale = CGFloat(
            EchoLyricsDisplay.clampedFontScale(lyricsFontScale))
        config.typography.fontSize = min(
            84, max(20, base * stageFontScale / 36 * userScale))
        config.typography.fontWeight = .bold
        config.layout.focusPosition = 0.36
        config.layout.horizontalPadding = 16
        config.appearance.contentOpacity = showsLyrics ? 1 : 0
        config.appearance.inactiveRowOpacity = 0.85
        // 逐字：真实逐字时间才逐字扫光，行级源整行呈现，不伪造。
        config.effects.forcesLineTiming = false
        config.effects.highlightMode = .smooth
        config.effects.topEdgeFadeFraction = 0.06
        config.effects.bottomEdgeFadeFraction = controlsVisible ? 0.20 : 0.08
        config.content.showsTranslation = bridge.showsTranslation
        config.behavior.interaction.browseResumeDelay = autoScroll ? 3 : nil
        config.behavior.outro.autoHide = false
        return config
    }

    private var backdropConfiguration: BackdropConfiguration {
        var backdrop = BackdropConfiguration.standard
        backdrop.dimAmount = 0.38
        backdrop.saturation = 1.6
        return backdrop
    }
}

/// 播放/暂停动画键（播放页白字 / 迷你条主题色）。
struct EchoPlayPauseButton: View {
    var isPlaying: Bool
    var isEnabled = true
    var hitSize: CGFloat = 44
    var symbolSize: CGFloat = 22
    var tintWhite = false
    var action: () -> Void

    var body: some View {
        PlayPauseButton(
            isPlaying: isPlaying, isEnabled: isEnabled,
            configuration: echoControlConfiguration(
                hitSize: hitSize, playSymbolSize: symbolSize,
                skipSymbolSize: symbolSize, tintWhite: tintWhite),
            action: action)
    }
}

/// 上一首 / 下一首动画键。
struct EchoSkipButton: View {
    var isNext: Bool
    var isEnabled = true
    var hitSize: CGFloat = 44
    var symbolSize: CGFloat = 22
    var tintWhite = false
    var action: () -> Void

    var body: some View {
        SkipButton(
            direction: isNext ? .next : .previous, isEnabled: isEnabled,
            configuration: echoControlConfiguration(
                hitSize: hitSize, playSymbolSize: symbolSize,
                skipSymbolSize: symbolSize, tintWhite: tintWhite),
            action: action)
    }
}

private func echoControlConfiguration(
    hitSize: CGFloat, playSymbolSize: CGFloat,
    skipSymbolSize: CGFloat, tintWhite: Bool
) -> ControlConfiguration {
    ControlConfiguration(
        metrics: ControlMetrics(
            hitSize: hitSize, playSymbolSize: playSymbolSize,
            skipSymbolSize: skipSymbolSize, spacing: 0, hitSlop: 0),
        style: ControlStyle(
            tintColor: tintWhite ? .white() : .primary,
            blendMode: tintWhite ? .plusLighter : .normal,
            showsPressHighlight: true),
        accessibilityLabels: ControlAccessibilityLabels(
            play: "播放", pause: "暂停",
            previous: "上一首", next: "下一首"))
}
#endif
