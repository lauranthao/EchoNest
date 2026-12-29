import Foundation

// MARK: - EQSettings

/// 10 段均衡器设置。`gains` 恒为 10 个数（dB，-12...+12），
/// 构造与解码时自动补齐/截断/钳制，调用方不用自己对齐长度。
public struct EQSettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    /// 预设名：关闭/流行/摇滚/爵士/古典/低音增强/人声/电子，
    /// 手动改增益后用「自定义」（见 `settingGain(_:band:)`）。
    public var presetName: String
    /// 每段增益 dB，顺序对应 `bandFrequencies`。
    public var gains: [Double]

    public static let bandCount = 10
    public static let bandFrequencies: [Double] = [
        31, 62, 125, 250, 500, 1_000, 2_000, 4_000, 8_000, 16_000
    ]
    public static let gainRange: ClosedRange<Double> = -12 ... 12
    public static let customName = "自定义"

    public init(enabled: Bool = false,
                presetName: String = "关闭",
                gains: [Double] = Array(repeating: 0, count: EQSettings.bandCount)) {
        self.enabled = enabled
        self.presetName = presetName
        self.gains = EQSettings.normalized(gains)
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, presetName, gains
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        presetName = try container.decodeIfPresent(String.self, forKey: .presetName) ?? "关闭"
        gains = EQSettings.normalized(
            try container.decodeIfPresent([Double].self, forKey: .gains) ?? [])
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(presetName, forKey: .presetName)
        try container.encode(gains, forKey: .gains)
    }

    /// 改某一段增益，返回新设置（预设名变「自定义」，enabled 不变）。
    public func settingGain(_ gain: Double, band: Int) -> EQSettings {
        guard gains.indices.contains(band) else { return self }
        var next = self
        next.gains[band] = EQSettings.clamped(gain)
        next.presetName = EQSettings.customName
        return next
    }

    /// 开关均衡器，返回新设置。开启时若预设名仍是「关闭」，
    /// 改标「自定义」并保留当前增益，避免出现「已启用却显示关闭」。
    public func settingEnabled(_ enabled: Bool) -> EQSettings {
        var next = self
        next.enabled = enabled
        if enabled, next.presetName == EQSettings.off.presetName {
            next.presetName = EQSettings.customName
        }
        return next
    }

    /// 设置页 Picker 选择预设/自定义，返回新设置。
    /// - 内置预设（含「关闭」）：换成该预设的增益与开关状态
    ///   （「关闭」= 停用并归零，之前点「关闭」却保留 enabled 是死路）；
    /// - 「自定义」：保留当前增益，只改预设名，不再是选了就弹回去的死选项；
    /// - 未知名字：原样返回。
    public func selectingPreset(named name: String) -> EQSettings {
        if name == EQSettings.customName {
            var next = self
            next.presetName = EQSettings.customName
            return next
        }
        if let preset = EQSettings.preset(named: name) {
            return preset
        }
        return self
    }

    static func clamped(_ gain: Double) -> Double {
        guard gain.isFinite else { return 0 }
        return min(max(gain, gainRange.lowerBound), gainRange.upperBound)
    }

    static func normalized(_ gains: [Double]) -> [Double] {
        (0 ..< bandCount).map { index in
            index < gains.count ? clamped(gains[index]) : 0
        }
    }

    // MARK: 预设

    public static let off = EQSettings(enabled: false, presetName: "关闭")
    public static let pop = EQSettings(
        enabled: true, presetName: "流行",
        gains: [-1, 2, 3, 4, 2, 0, -1, -1, 2, 3])
    public static let rock = EQSettings(
        enabled: true, presetName: "摇滚",
        gains: [4, 3, 2, 0, -1, -1, 1, 2, 3, 4])
    public static let jazz = EQSettings(
        enabled: true, presetName: "爵士",
        gains: [3, 2, 1, 2, -1, -1, 0, 1, 2, 3])
    public static let classical = EQSettings(
        enabled: true, presetName: "古典",
        gains: [4, 3, 2, 1, -1, -1, 0, 2, 3, 4])
    public static let bassBoost = EQSettings(
        enabled: true, presetName: "低音增强",
        gains: [6, 5, 4, 2, 0, 0, 0, 0, 0, 0])
    public static let vocals = EQSettings(
        enabled: true, presetName: "人声",
        gains: [-2, -1, 0, 2, 4, 4, 3, 1, 0, -1])
    public static let electronic = EQSettings(
        enabled: true, presetName: "电子",
        gains: [5, 4, 2, 0, -1, 1, 2, 1, 3, 4])

    /// 全部预设，顺序即界面展示顺序。
    public static let presets: [EQSettings] = [
        off, pop, rock, jazz, classical, bassBoost, vocals, electronic
    ]

    public static func preset(named name: String) -> EQSettings? {
        presets.first { $0.presetName == name }
    }
}

#if canImport(AVFoundation) && canImport(MediaToolbox)
import AVFoundation
import AudioToolbox
import CoreMedia
import MediaToolbox

// MARK: - 共享状态

/// 控制器与音频线程之间共享的设置。tap 的 context 持有它，
/// 控制器改增益只写这里，正在播的 item 下一个音频缓冲就生效，
/// 不用重挂 audioMix。音频线程每缓冲在锁内抄一份快照（10 个数，极短）。
private final class EQSharedState: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: EQSettings

    init(_ settings: EQSettings) {
        stored = settings
    }

    var settings: EQSettings {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func update(_ settings: EQSettings) {
        lock.lock()
        stored = settings
        lock.unlock()
    }
}

// MARK: - Biquad

private struct BiquadCoefficients {
    var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
    static let identity = BiquadCoefficients()
}

private struct BiquadState {
    var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
}

/// RBJ peaking EQ。Q=1.41 约等于一倍频程带宽，和 10 段倍频程间隔匹配。
private func peakingCoefficients(frequency: Double, gainDB: Double,
                                 sampleRate: Double) -> BiquadCoefficients {
    guard sampleRate > 0, abs(gainDB) > 0.001,
          frequency > 0, frequency < sampleRate * 0.49 else {
        return .identity
    }
    let amplitude = pow(10.0, gainDB / 40.0)
    let omega = 2.0 * Double.pi * frequency / sampleRate
    let alpha = sin(omega) / (2.0 * 1.41)
    let cosine = cos(omega)
    let a0 = 1.0 + alpha / amplitude
    return BiquadCoefficients(
        b0: (1.0 + alpha * amplitude) / a0,
        b1: (-2.0 * cosine) / a0,
        b2: (1.0 - alpha * amplitude) / a0,
        a1: (-2.0 * cosine) / a0,
        a2: (1.0 - alpha / amplitude) / a0)
}

// MARK: - Tap context（只被 tap 回调碰，系统串行调用）

private final class EQTapContext {
    private let shared: EQSharedState
    private var sampleRate: Double = 0
    private var isFloat32 = false
    private var formatChanged = true
    /// 平滑后的当前增益，向目标增益逐缓冲靠拢，避免拖滑杆时咔哒声。
    private var currentGains: [Double]?
    private var coefficients = [BiquadCoefficients](
        repeating: .identity, count: EQSettings.bandCount)
    /// 按最大正增益做等量衰减留余量，防提升段削波；输出再钳到 ±1 兜底。
    private var preGain = 1.0
    /// states[声道][频段]，预分配 8 声道，更多声道首次出现时扩。
    private var states: [[BiquadState]] = (0 ..< 8).map { _ in
        [BiquadState](repeating: BiquadState(), count: EQSettings.bandCount)
    }

    init(shared: EQSharedState) {
        self.shared = shared
    }

    func prepare(format: AudioStreamBasicDescription) {
        isFloat32 = format.mFormatID == kAudioFormatLinearPCM
            && (format.mFormatFlags & kAudioFormatFlagIsFloat) != 0
            && format.mBitsPerChannel == 32
        if abs(format.mSampleRate - sampleRate) > 0.5 {
            sampleRate = format.mSampleRate
            formatChanged = true
            resetStates()
        }
    }

    func unprepare() {
        resetStates()
    }

    private func resetStates() {
        for channel in states.indices {
            for band in states[channel].indices {
                states[channel][band] = BiquadState()
            }
        }
    }

    private func refreshCoefficients(gains: [Double]) {
        coefficients = zip(EQSettings.bandFrequencies, gains).map { frequency, gain in
            peakingCoefficients(frequency: frequency, gainDB: gain, sampleRate: sampleRate)
        }
        let maxBoost = max(0, gains.max() ?? 0)
        preGain = pow(10.0, -maxBoost / 20.0)
    }

    /// 原地处理。交错（1 个 buffer 多声道）与非交错（每声道 1 个 buffer）都按
    /// 实际 buffer 布局走，不假设 prepare 时的格式细节。
    func process(bufferList: UnsafeMutablePointer<AudioBufferList>, maxFrames: Int) {
        guard isFloat32, sampleRate > 0, maxFrames > 0 else { return }
        let target = shared.settings

        // 增益平滑：采样率刚变或首次直接到位，之后逐缓冲靠拢 35%。
        if formatChanged || currentGains == nil {
            currentGains = target.gains
            refreshCoefficients(gains: target.gains)
            formatChanged = false
        } else if var current = currentGains {
            var moved = false
            for index in current.indices {
                let delta = target.gains[index] - current[index]
                if abs(delta) > 0.001 {
                    current[index] += delta * 0.35
                    moved = true
                } else if current[index] != target.gains[index] {
                    current[index] = target.gains[index]
                    moved = true
                }
            }
            if moved {
                currentGains = current
                refreshCoefficients(gains: current)
            }
        }

        let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
        var channelBase = 0
        for buffer in buffers {
            let channelsInBuffer = Int(buffer.mNumberChannels)
            guard channelsInBuffer > 0, let data = buffer.mData else { continue }
            let frames = min(
                Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channelsInBuffer),
                maxFrames)
            guard frames > 0 else { continue }
            ensureChannelCapacity(channelBase + channelsInBuffer)
            let samples = data.assumingMemoryBound(to: Float.self)
            for channel in 0 ..< channelsInBuffer {
                processChannel(samples + channel, stride: channelsInBuffer,
                               frames: frames, channel: channelBase + channel,
                               enabled: target.enabled)
            }
            channelBase += channelsInBuffer
        }
    }

    private func ensureChannelCapacity(_ count: Int) {
        while states.count < count {
            states.append([BiquadState](
                repeating: BiquadState(), count: EQSettings.bandCount))
        }
    }

    private func processChannel(_ samples: UnsafeMutablePointer<Float>, stride: Int,
                                frames: Int, channel: Int, enabled: Bool) {
        var channelStates = states[channel]
        let coeffs = coefficients
        let gain = preGain
        for frame in 0 ..< frames {
            let index = frame * stride
            let original = samples[index]
            // 关闭时也照常过一遍滤波器（结果丢弃），状态保持热的，
            // 播放中途打开 EQ 不会因为状态是零而咔哒一下。
            var value = Double(original) * gain
            for band in 0 ..< EQSettings.bandCount {
                let c = coeffs[band]
                var s = channelStates[band]
                var y = c.b0 * value + c.b1 * s.x1 + c.b2 * s.x2
                    - c.a1 * s.y1 - c.a2 * s.y2
                if abs(y) < 1e-15 { y = 0 }
                s.x2 = s.x1
                s.x1 = value
                s.y2 = s.y1
                s.y1 = y
                channelStates[band] = s
                value = y
            }
            if enabled {
                samples[index] = Float(min(max(value, -1.0), 1.0))
            }
        }
        states[channel] = channelStates
    }
}

// MARK: - Tap 回调（C 函数指针，不能捕获上下文，靠 storage 传 context）

private func eqTapInit(_ tap: MTAudioProcessingTap,
                       clientInfo: UnsafeMutableRawPointer?,
                       tapStorageOut: UnsafeMutablePointer<UnsafeMutableRawPointer?>) {
    tapStorageOut.pointee = clientInfo
}

private func eqTapFinalize(_ tap: MTAudioProcessingTap) {
    // 与创建时的 passRetained 配对，tap 释放时放掉 context。
    _ = Unmanaged<EQTapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap))
        .takeRetainedValue()
}

private func eqTapPrepare(_ tap: MTAudioProcessingTap, maxFrames: CMItemCount,
                          processingFormat: UnsafePointer<AudioStreamBasicDescription>) {
    Unmanaged<EQTapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap))
        .takeUnretainedValue()
        .prepare(format: processingFormat.pointee)
}

private func eqTapUnprepare(_ tap: MTAudioProcessingTap) {
    Unmanaged<EQTapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap))
        .takeUnretainedValue()
        .unprepare()
}

private func eqTapProcess(_ tap: MTAudioProcessingTap, numberFrames: CMItemCount,
                          flags: MTAudioProcessingTapFlags,
                          bufferListInOut: UnsafeMutablePointer<AudioBufferList>,
                          numberFramesOut: UnsafeMutablePointer<CMItemCount>,
                          flagsOut: UnsafeMutablePointer<MTAudioProcessingTapFlags>) {
    let status = MTAudioProcessingTapGetSourceAudio(
        tap, numberFrames, bufferListInOut, flagsOut, nil, numberFramesOut)
    guard status == noErr else { return }
    Unmanaged<EQTapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap))
        .takeUnretainedValue()
        .process(bufferList: bufferListInOut, maxFrames: Int(numberFramesOut.pointee))
}

// MARK: - EQTapController

/// 把 10 段 EQ 挂到 AVPlayerItem 上。
///
/// 用法：控制器自己留住（别建完就放），每个新 item 调一次
/// `apply(to:settings:)`；播放中改增益/开关/预设调 `update(settings:)`
/// （或对同一个 item 再调 `apply`，只更新共享状态、不重挂），
/// 下一个音频缓冲即生效。
///
/// 注意：`apply` 会替换 item 现有的 `audioMix`；关闭 EQ 时 tap 仍挂着
/// 直通（这样播放中途能随时打开），要彻底摘掉用 `detach(from:)`。
public final class EQTapController: @unchecked Sendable {
    private let shared: EQSharedState
    private let lock = NSLock()
    private weak var appliedItem: AVPlayerItem?
    /// 防异步等轨道时旧 item 的回调盖掉新 item。
    private var generation = 0

    public init(settings: EQSettings = .off) {
        shared = EQSharedState(settings)
    }

    public var settings: EQSettings {
        shared.settings
    }

    /// 只更新设置，正在播的 item 立即（下一缓冲）按新增益出声。
    public func update(settings: EQSettings) {
        shared.update(settings)
    }

    /// 给 item 挂 EQ 并应用设置。对已挂过的同一个 item 只更新设置。
    /// 轨道还没加载完时等加载完再挂。返回设置是否已接受
    /// （挂载失败时 item 不动、设置仍存下，下个 item 再挂）。
    @discardableResult
    public func apply(to item: AVPlayerItem, settings: EQSettings) -> Bool {
        shared.update(settings)
        lock.lock()
        if appliedItem === item {
            lock.unlock()
            return true
        }
        appliedItem = item
        generation += 1
        let ticket = generation
        lock.unlock()

        if Thread.isMainThread {
            attach(to: item, ticket: ticket)
        } else {
            DispatchQueue.main.async { [weak self, weak item] in
                guard let self, let item else { return }
                self.attach(to: item, ticket: ticket)
            }
        }
        return true
    }

    /// 摘掉该 item 上的 EQ（清 audioMix）。不是本控制器挂的 item 不动。
    public func detach(from item: AVPlayerItem) {
        lock.lock()
        let isOurs = appliedItem === item
        if isOurs {
            appliedItem = nil
            generation += 1
        }
        lock.unlock()
        guard isOurs else { return }
        if Thread.isMainThread {
            item.audioMix = nil
        } else {
            DispatchQueue.main.async { [weak item] in item?.audioMix = nil }
        }
    }

    private func attach(to item: AVPlayerItem, ticket: Int) {
        let asset = item.asset
        var tracksError: NSError?
        if asset.statusOfValue(forKey: "tracks", error: &tracksError) == .loaded {
            installMix(on: item, tracks: asset.tracks(withMediaType: .audio))
            return
        }
        Task { [weak self, weak item] in
            let tracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
            await MainActor.run {
                guard let self, let item, self.isCurrent(ticket: ticket, item: item)
                else { return }
                self.installMix(on: item, tracks: tracks)
            }
        }
    }

    private func isCurrent(ticket: Int, item: AVPlayerItem) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return generation == ticket && appliedItem === item
    }

    private func installMix(on item: AVPlayerItem, tracks: [AVAssetTrack]) {
        guard !tracks.isEmpty else { return }
        let mix = AVMutableAudioMix()
        var parameters: [AVMutableAudioMixInputParameters] = []
        for track in tracks {
            guard let tap = makeTap() else { return }
            let input = AVMutableAudioMixInputParameters(track: track)
            input.audioTapProcessor = tap
            parameters.append(input)
        }
        mix.inputParameters = parameters
        item.audioMix = mix
    }

    private func makeTap() -> MTAudioProcessingTap? {
        let context = EQTapContext(shared: shared)
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passRetained(context).toOpaque(),
            init: eqTapInit,
            finalize: eqTapFinalize,
            prepare: eqTapPrepare,
            unprepare: eqTapUnprepare,
            process: eqTapProcess)
        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(
            kCFAllocatorDefault, &callbacks,
            kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
        guard status == noErr, let tap else {
            // 创建失败 finalize 不会来，手动放掉 context 防泄漏。
            Unmanaged.passUnretained(context).release()
            return nil
        }
        return tap
    }
}
#endif
