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
    /// 当前文档是否带真实逐字时间（行级源为 false，不伪造）。
    @Published private(set) var isWordTimed = false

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
        lyricsGeneration += 1
        let generation = lyricsGeneration
        parseTask?.cancel()
        guard let lyrics, let text = Self.parseText(for: lyrics) else {
            controller.clear(time: max(0, position + offset), playing: playing)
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
                self.hasDocument = false
                self.isWordTimed = false
                return
            }
            let time = max(0, self.lastPosition + self.lastOffset)
            self.controller.install(
                document: result.document,
                mediaDuration: duration > 0 ? duration : nil,
                time: time, playing: self.lastPlaying)
            self.controller.synchronize(
                time: time, playing: self.lastPlaying,
                rate: self.lastRate > 0 ? self.lastRate : 1, seek: true)
            self.isWordTimed = result.document.isWordTimed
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
/// 全屏歌词舞台：流动封面背景铺满整个播放页（含安全区），
/// 歌词只占 lyricsFrame（面板占位区）内渲染、点按与滚动；
/// 非歌词页只藏文字（contentOpacity=0），背景继续流。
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

    var body: some View {
        MelismaStage(
            controller: bridge.controller,
            configuration: lyricsConfiguration,
            stageConfiguration: MelismaStageConfiguration(
                backdrop: backdropConfiguration,
                backdropFrameStride: 2,
                isPlaying: isPlaying && !reduceMotion,
                lyricsFrame: lyricsFrame),
            artwork: bridge.artwork)
            .onLineTap { event in onLineTap(event.seekTime) }
            .onUserScroll { _ in onUserScroll() }
            .ignoresSafeArea()
    }

    private var lyricsConfiguration: LyricsConfiguration {
        var config = LyricsConfiguration()
        config.typography.fontSize = isFullscreen ? 40 : 34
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
