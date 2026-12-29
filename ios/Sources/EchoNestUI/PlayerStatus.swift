import Foundation

/// 播放页状态行（音源 / 音质 / 混音）与长按快退快进的纯逻辑。
/// 不依赖 SwiftUI / UIKit，可在 Linux 上直接过 swiftc 单测
/// （tools/linux-harness/logic）。
enum EchoPlayerStatus {
    // MARK: - 进度边界

    /// 把目标秒数夹到 [0, duration]。非有限输入按 0；duration 未知（<= 0
    /// 或非有限）时只保下界。
    static func clampedSeekTarget(_ seconds: Double, duration: Double) -> Double {
        var target = seconds.isFinite ? seconds : 0
        target = max(0, target)
        if duration.isFinite, duration > 0 { target = min(target, duration) }
        return target
    }

    struct HoldSeekStep: Equatable {
        /// 走这一步之后应落到的秒数。
        var target: Double
        /// 已顶到边界：继续长按不会再动（调用方可以停下定时步进）。
        var atEdge: Bool
    }

    /// 长按快进/快退走一步：从 current 前进/后退 step 秒并夹到 [0, duration]。
    /// duration 未知时只夹下界，前进不设上限（atEdge 恒为 false）。
    static func holdSeekStep(from current: Double, isNext: Bool, duration: Double,
                             step: Double = 5) -> HoldSeekStep {
        let base = current.isFinite ? current : 0
        let delta = step.isFinite ? abs(step) : 0
        let upper = (duration.isFinite && duration > 0) ? duration : Double.infinity
        let target = min(max(base + (isNext ? delta : -delta), 0), upper)
        let atEdge = isNext ? target >= upper : target <= 0
        return HoldSeekStep(target: target, atEdge: atEdge)
    }

    // MARK: - 状态行

    /// 音源标签：本地 / Apple Music / 远程来源名（服务器或云盘账户名）。
    /// 都认不出时返回 nil（宁可不写也不乱标）。
    static func sourceLabel(sourceID: String, localSourceID: String,
                            remoteName: String?) -> String? {
        if sourceID == localSourceID { return "本地" }
        if sourceID.hasPrefix("appleMusic") { return "Apple Music" }
        if let name = remoteName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !name.isEmpty { return name }
        return nil
    }

    /// 音质串压成短标签：
    /// 无损取「编码 + 采样率 + 位深」（去掉「无损」和码率这类冗余），
    /// 有损取「编码 + 码率」（或「编码 + 采样率」）；声道数非 2 也保留。
    /// 认不出「编码 + 参数」结构的串（如 Apple Music 的「无损可用」）
    /// 只收紧单位后原样返回；空串返回 nil。
    ///
    ///     "FLAC · 无损 · 44.1 kHz · 16 bit · 1411 kbps" -> "FLAC 44.1kHz 16bit"
    ///     "AAC · 256 kbps" -> "AAC 256kbps"
    ///     "Apple Music · 无损可用" -> "Apple Music 无损可用"
    static func compactQuality(_ text: String?) -> String? {
        guard let text else { return nil }
        let parts = text.split(separator: "·")
            .map { tightenUnits($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .filter { !$0.isEmpty && $0 != "无损" }
        guard !parts.isEmpty else { return nil }
        func isRate(_ p: String) -> Bool { p.hasSuffix("kHz") || p.hasSuffix("Hz") }
        func isBits(_ p: String) -> Bool { p.hasSuffix("bit") }
        func isBitrate(_ p: String) -> Bool { p.hasSuffix("kbps") }
        func isChannel(_ p: String) -> Bool { p.hasSuffix("声道") }
        func isParam(_ p: String) -> Bool {
            isRate(p) || isBits(p) || isBitrate(p) || isChannel(p)
        }
        guard let codec = parts.first(where: { !isParam($0) && $0 != "无损可用" }),
              parts.contains(where: isParam) else {
            return parts.joined(separator: " ")
        }
        let rate = parts.first(where: isRate)
        let bits = parts.first(where: isBits)
        let bitrate = parts.first(where: isBitrate)
        let channels = parts.first(where: isChannel)
        var chosen: [String] = [codec]
        if let bits {
            // 无损：位深和采样率都保留，码率省掉。
            if let rate { chosen.append(rate) }
            chosen.append(bits)
        } else if let bitrate {
            chosen.append(bitrate)
        } else if let rate {
            chosen.append(rate)
        }
        if let channels, channels != "1声道", channels != "2声道", bits != nil {
            chosen.append(channels)
        }
        return chosen.joined(separator: " ")
    }

    private static func tightenUnits(_ part: String) -> String {
        part.replacingOccurrences(of: " kHz", with: "kHz")
            .replacingOccurrences(of: " Hz", with: "Hz")
            .replacingOccurrences(of: " bit", with: "bit")
            .replacingOccurrences(of: " kbps", with: "kbps")
    }

    /// 混音状态：AutoMix 开着 →「智能混音」（摘要里带得出淡化秒数就写上）；
    /// 否则交叉淡化秒数 > 0 →「交叉淡化 N 秒」；再否则无缝播放 →「无缝播放」；
    /// 全关返回 nil。
    static func mixLabel(autoMixEnabled: Bool, autoMixSummary: String?,
                         crossfadeSeconds: Double, gaplessEnabled: Bool) -> String? {
        if autoMixEnabled {
            if let fade = autoMixSummary.flatMap(fadeSeconds(in:)) {
                return "智能混音 淡化 \(fade) 秒"
            }
            return "智能混音"
        }
        if crossfadeSeconds.isFinite, crossfadeSeconds > 0 {
            return "交叉淡化 \(secondsText(crossfadeSeconds)) 秒"
        }
        if gaplessEnabled { return "无缝播放" }
        return nil
    }

    /// 从 AutoMix 摘要里取「淡化 N 秒」的 N（整数秒）；没有返回 nil。
    static func fadeSeconds(in summary: String) -> Int? {
        guard let range = summary.range(of: "淡化 ") else { return nil }
        let digits = summary[range.upperBound...].prefix { $0.isNumber }
        return digits.isEmpty ? nil : Int(digits)
    }

    /// 秒数文案：整数不带小数点（3 而不是 3.0），否则一位小数；非有限按 0。
    static func secondsText(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        return value == value.rounded()
            ? String(Int(value.rounded()))
            : String(format: "%.1f", value)
    }

    /// 状态行拼接：丢掉 nil 与空串，用「 · 」连接；全空返回 nil。
    static func statusLine(_ parts: [String?]) -> String? {
        let kept = parts.compactMap {
            $0?.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }
        return kept.isEmpty ? nil : kept.joined(separator: " · ")
    }
}
