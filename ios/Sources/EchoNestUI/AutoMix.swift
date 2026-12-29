import Foundation
import PlaybackCore
#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(Accelerate)
import Accelerate
#endif

// MARK: - 智能 AutoMix
//
// 本地/已下载/已缓存文件：完整分析（节拍、调性、能量、前奏、尾奏）。
// 服务器/云盘直链：尝试用直链读头尾 PCM 分析（带 headers、限时），
// 服务器不支持 Range、格式系统解不了（ogg/ape 等走转码的）分析失败，
// 退回保守过渡（固定短淡化、不跳前奏），不假装分析过。
// Apple Music：系统播放器无 PCM、无音量控制，拿不到分析数据；
// 与本地/服务器歌之间做单边淡化重叠，两首都是 Apple Music 时
// 只在尾奏点提前切换、无淡化。界面文案如实说明。

struct AutoMixProfile: Codable, Equatable {
    var bpm: Double?
    var beatPhase: Double = 0
    var keyPitchClass: Int?
    var isMinor: Bool = false
    var energyDB: Double = -18
    /// 前奏结束（能量真正进来）的时间，混入时从这里起播，上限截断。
    var introStart: Double = 0
    /// 尾奏能量掉下去的时间；nil 表示一直响到结尾。
    var outroStart: Double?
    var duration: Double = 0
}

struct AutoMixPlan: Equatable {
    var fadeSeconds: Double
    /// 还剩多少秒时触发切歌。
    var triggerRemaining: Double
    /// 下一首起播位置（跳过前奏）。
    var nextStartAt: Double
    var summary: String
}

enum AutoMixPlanner {
    static func plan(current: AutoMixProfile?, next: AutoMixProfile?,
                     currentDuration: Double,
                     currentIsAppleMusic: Bool,
                     nextIsAppleMusic: Bool) -> AutoMixPlan {
        let duration = currentDuration > 0
            ? currentDuration : (current?.duration ?? 0)
        // 兼容度：节拍（允许半速/倍速等价）、调性五度圈距离、能量差。
        var score: Double? = nil
        if let current, let next {
            var parts: [Double] = []
            if let a = current.bpm, let b = next.bpm, a > 0, b > 0 {
                var ratio = b / a
                while ratio < 0.75 { ratio *= 2 }
                while ratio > 1.5 { ratio /= 2 }
                parts.append(max(0, 1 - abs(log2(ratio)) / 0.5))
            }
            if let a = current.keyPitchClass, let b = next.keyPitchClass {
                // 五度圈：同调/属调/下属调/关系大小调都算顺。
                // 小调在主音基础上折算到关系大调（+3 个半音 = 五度圈 +9 格），
                // 两边调性不同时把小的那一侧折过去再比距离。
                // 旧代码固定把 B 侧 +3 格：只有「当前小调」时凑巧等价，
                // 「下一首小调」会朝反方向偏，关系大小调被判成相距 6 格（最不协和）。
                var fifthsA = (a * 7) % 12
                var fifthsB = (b * 7) % 12
                if current.isMinor != next.isMinor {
                    if current.isMinor {
                        fifthsA = (fifthsA + 9) % 12
                    } else {
                        fifthsB = (fifthsB + 9) % 12
                    }
                }
                let dist = min(abs(fifthsA - fifthsB),
                               12 - abs(fifthsA - fifthsB))
                parts.append(max(0, 1 - Double(dist) / 6))
            }
            parts.append(max(0, 1 - abs(current.energyDB - next.energyDB) / 14))
            if !parts.isEmpty {
                score = parts.reduce(0, +) / Double(parts.count)
            }
        }
        var fade: Double
        switch score {
        case let s? where s >= 0.75: fade = 10
        case let s? where s >= 0.55: fade = 8
        case let s? where s >= 0.35: fade = 6
        case .some: fade = 4
        case nil: fade = 5
        }
        // 淡化时长对齐整小节（4 拍），混音点落在拍子上。
        if let bpm = current?.bpm, bpm > 0 {
            let bar = 4 * 60 / bpm
            fade = min(12, max(3, (fade / bar).rounded() * bar))
        }
        if duration > 0, duration < 45 {
            fade = min(fade, max(2, duration / 6))
        }
        // 混出点：尾奏能量掉下去就从那里混；一直响到尾就提前 fade 秒。
        var mixStart = duration - fade
        if let outro = current?.outroStart, duration > 0,
           outro > duration - 30, outro < duration - 1 {
            mixStart = min(outro, duration - 2)
            // 尾奏太长（提前 20 秒就没声）不全等，封顶提前量。
            mixStart = max(mixStart, duration - max(fade, 14))
        }
        if let bpm = current?.bpm, bpm > 0, duration > 0 {
            let beat = 60 / bpm
            let phase = current?.beatPhase ?? 0
            let beats = ((mixStart - phase) / beat).rounded(.down)
            mixStart = phase + beats * beat
        }
        var trigger = duration > 0 ? duration - mixStart : fade
        trigger = min(max(trigger, 2), 20)
        if duration > 0 { trigger = min(trigger, max(2, duration / 4)) }
        let nextStart = min(max(next?.introStart ?? 0, 0), 10)
        let bothApple = currentIsAppleMusic && nextIsAppleMusic
        if bothApple { fade = 0 }
        let summary: String
        if bothApple {
            summary = "两首都是 Apple Music，只能在尾奏点提前切换"
        } else if currentIsAppleMusic || nextIsAppleMusic {
            summary = "Apple Music 一侧音量不受控，单边淡化重叠"
        } else if score != nil {
            summary = "已分析节拍/调性/能量，淡化 \(Int(fade.rounded())) 秒"
        } else {
            summary = "未能分析音频，保守淡化 \(Int(fade.rounded())) 秒"
        }
        return AutoMixPlan(fadeSeconds: fade, triggerRemaining: trigger,
                           nextStartAt: nextStart, summary: summary)
    }
}

// MARK: - 分析（读 PCM 算包络/节拍/调性）

enum AutoMixAnalyzer {
    private static let sampleRate = 22050.0
    private static let hop = 512

    static func analyze(url: URL, headers: [String: String]) async -> AutoMixProfile? {
        #if canImport(AVFoundation)
        return await Task.detached(priority: .utility) {
            analyzeSync(url: url, headers: headers)
        }.value
        #else
        return nil
        #endif
    }

    #if canImport(AVFoundation)
    private static func analyzeSync(url: URL,
                                    headers: [String: String]) -> AutoMixProfile? {
        let deadline = Date().addingTimeInterval(url.isFileURL ? 30 : 20)
        let asset: AVURLAsset
        if headers.isEmpty || url.isFileURL {
            asset = AVURLAsset(url: url)
        } else {
            asset = AVURLAsset(url: url, options: [
                "AVURLAssetHTTPHeaderFieldsKey": headers])
        }
        let duration = asset.duration.seconds
        guard duration.isFinite, duration > 8 else { return nil }
        let headSeconds = min(60.0, duration)
        guard let head = readPCM(asset: asset, start: 0,
                                 seconds: headSeconds, deadline: deadline),
              head.count > Int(sampleRate * 4) else { return nil }
        var tail: [Float] = []
        var tailStart = 0.0
        if duration > 75 {
            tailStart = duration - 45
            tail = readPCM(asset: asset, start: tailStart, seconds: 45,
                           deadline: deadline) ?? []
        }
        let headEnv = envelope(head)
        let tailEnv = tail.isEmpty ? [] : envelope(tail)
        let (bpm, phase) = estimateBPM(env: headEnv)
        let (key, minor) = estimateKey(samples: head)
        let energy = energyDB(head + tail)
        return AutoMixProfile(
            bpm: bpm, beatPhase: phase, keyPitchClass: key, isMinor: minor,
            energyDB: energy,
            introStart: introStart(env: headEnv, bpm: bpm, phase: phase),
            outroStart: outroStart(env: tailEnv, tailStart: tailStart,
                                   duration: duration),
            duration: duration)
    }

    private static func readPCM(asset: AVURLAsset, start: Double,
                                seconds: Double, deadline: Date) -> [Float]? {
        guard let track = asset.tracks(withMediaType: .audio).first,
              let reader = try? AVAssetReader(asset: asset) else { return nil }
        reader.timeRange = CMTimeRange(
            start: CMTime(seconds: start, preferredTimescale: 600),
            duration: CMTime(seconds: seconds, preferredTimescale: 600))
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }
        var samples: [Float] = []
        samples.reserveCapacity(Int(seconds * sampleRate))
        let cap = Int(seconds * sampleRate) + Int(sampleRate)
        while reader.status == .reading, samples.count < cap {
            if Date() > deadline { reader.cancelReading(); break }
            guard let buffer = output.copyNextSampleBuffer() else { break }
            defer { CMSampleBufferInvalidate(buffer) }
            var blockBuffer: CMBlockBuffer?
            var audioBuffers = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: 0,
                                      mData: nil))
            let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
                buffer, bufferListSizeNeededOut: nil,
                bufferListOut: &audioBuffers,
                bufferListSize: MemoryLayout<AudioBufferList>.size,
                blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
                flags: 0, blockBufferOut: &blockBuffer)
            guard status == noErr, let data = audioBuffers.mBuffers.mData
            else { continue }
            let count = Int(audioBuffers.mBuffers.mDataByteSize) / 4
            let pointer = data.assumingMemoryBound(to: Float.self)
            samples.append(contentsOf: UnsafeBufferPointer(
                start: pointer, count: count))
        }
        if reader.status == .failed { return samples.isEmpty ? nil : samples }
        return samples
    }

    /// 每 hop 个采样一个 RMS 包络点。
    private static func envelope(_ samples: [Float]) -> [Float] {
        guard samples.count >= hop else { return [] }
        var env: [Float] = []
        env.reserveCapacity(samples.count / hop)
        var i = 0
        while i + hop <= samples.count {
            var sum: Float = 0
            for j in i..<(i + hop) { sum += samples[j] * samples[j] }
            env.append(sqrt(sum / Float(hop)))
            i += hop
        }
        return env
    }

    private static func smoothed(_ env: [Float], window: Int) -> [Float] {
        guard env.count > window, window > 1 else { return env }
        var out: [Float] = []
        out.reserveCapacity(env.count)
        var sum: Float = 0
        for i in env.indices {
            sum += env[i]
            if i >= window { sum -= env[i - window] }
            out.append(sum / Float(min(i + 1, window)))
        }
        return out
    }

    /// 起音包络自相关估 BPM（50–180），相位取折叠峰值。
    private static func estimateBPM(env: [Float]) -> (Double?, Double) {
        guard env.count > 200 else { return (nil, 0) }
        var onset: [Float] = [0]
        for i in 1..<env.count {
            onset.append(max(0, env[i] - env[i - 1]))
        }
        // 去掉前 2 秒（前奏稀疏会带偏），均值归一。
        let start = min(onset.count / 4, Int(2 * sampleRate) / hop)
        let body = Array(onset[start...])
        let mean = body.reduce(0, +) / Float(body.count)
        let centered = body.map { $0 - mean }
        let hopSeconds = Double(hop) / sampleRate
        let minLag = Int(60.0 / 180.0 / hopSeconds)
        let maxLag = min(Int(60.0 / 50.0 / hopSeconds), centered.count / 2)
        guard maxLag > minLag else { return (nil, 0) }
        var scores: [Int: Float] = [:]
        var bestLag = minLag
        var bestScore: Float = -1
        for lag in minLag...maxLag {
            var sum: Float = 0
            var norm: Float = 0
            for i in 0..<(centered.count - lag) {
                sum += centered[i] * centered[i + lag]
                norm += centered[i] * centered[i]
            }
            let score = norm > 0 ? sum / norm : 0
            scores[lag] = score
            if score > bestScore { bestScore = score; bestLag = lag }
        }
        guard bestScore > 0.08 else { return (nil, 0) }
        // 倍速歧义：慢一倍得分接近时取慢的（流行歌多在 70–130）。
        if let doubleScore = scores[bestLag * 2],
           doubleScore > bestScore * 0.92, bestLag * 2 <= maxLag {
            bestLag *= 2
        }
        let bpm = 60.0 / (Double(bestLag) * hopSeconds)
        // 相位：按周期折叠起音，峰值处即拍点。
        var folded = [Float](repeating: 0, count: bestLag)
        for i in body.indices { folded[i % bestLag] += body[i] }
        let phaseIndex = folded.indices.max { folded[$0] < folded[$1] } ?? 0
        let phase = (Double(start + phaseIndex) * hopSeconds)
            .truncatingRemainder(dividingBy: 60.0 / bpm)
        return (bpm, phase)
    }

    /// FFT 色度 + Krumhansl 模板估调性。
    private static func estimateKey(samples: [Float]) -> (Int?, Bool) {
        #if canImport(Accelerate)
        let frame = 4096
        let step = 8192
        guard samples.count > frame * 4,
              let setup = vDSP_create_fftsetup(12, FFTRadix(kFFTRadix2))
        else { return (nil, false) }
        defer { vDSP_destroy_fftsetup(setup) }
        var chroma = [Double](repeating: 0, count: 12)
        var window = [Float](repeating: 0, count: frame)
        vDSP_hann_window(&window, vDSP_Length(frame), Int32(vDSP_HANN_NORM))
        var real = [Float](repeating: 0, count: frame / 2)
        var imag = [Float](repeating: 0, count: frame / 2)
        var magnitudes = [Float](repeating: 0, count: frame / 2)
        var offset = min(samples.count / 4, Int(sampleRate * 5))
        while offset + frame <= samples.count {
            var chunk = Array(samples[offset..<(offset + frame)])
            vDSP_vmul(chunk, 1, window, 1, &chunk, 1, vDSP_Length(frame))
            chunk.withUnsafeMutableBufferPointer { pointer in
                pointer.baseAddress!.withMemoryRebound(
                    to: DSPComplex.self, capacity: frame / 2) { complex in
                    var split = DSPSplitComplex(realp: &real, imagp: &imag)
                    vDSP_ctoz(complex, 2, &split, 1, vDSP_Length(frame / 2))
                    vDSP_fft_zrip(setup, &split, 1, 12, FFTDirection(kFFTDirection_Forward))
                    vDSP_zvmags(&split, 1, &magnitudes, 1, vDSP_Length(frame / 2))
                }
            }
            for bin in 2..<(frame / 2) {
                let freq = Double(bin) * sampleRate / Double(frame)
                guard freq >= 55, freq <= 2000 else { continue }
                let midi = 69 + 12 * log2(freq / 440)
                let pitchClass = ((Int(midi.rounded()) % 12) + 12) % 12
                chroma[pitchClass] += Double(sqrt(magnitudes[bin]))
            }
            offset += step
        }
        let total = chroma.reduce(0, +)
        guard total > 0 else { return (nil, false) }
        let major: [Double] = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09,
                               2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
        let minor: [Double] = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53,
                               2.54, 4.75, 3.98, 2.69, 3.34, 3.17]
        var best: (key: Int, minor: Bool, score: Double) = (0, false, -1)
        for key in 0..<12 {
            for (profile, isMinor) in [(major, false), (minor, true)] {
                var dot = 0.0
                for i in 0..<12 {
                    dot += chroma[(key + i) % 12] / total * profile[i]
                }
                if dot > best.score { best = (key, isMinor, dot) }
            }
        }
        return (best.key, best.minor)
        #else
        return (nil, false)
        #endif
    }

    private static func energyDB(_ samples: [Float]) -> Double {
        guard !samples.isEmpty else { return -24 }
        var sum: Double = 0
        for sample in samples { sum += Double(sample) * Double(sample) }
        let rms = sqrt(sum / Double(samples.count))
        return max(-40, min(0, 20 * log10(max(rms, 0.0001))))
    }

    private static func introStart(env: [Float], bpm: Double?,
                                   phase: Double) -> Double {
        guard env.count > 40 else { return 0 }
        let hopSeconds = Double(hop) / sampleRate
        let smooth = smoothed(env, window: 12)
        let peak = smooth.max() ?? 0
        guard peak > 0.001 else { return 0 }
        let threshold = peak * 0.35
        var index = 0
        while index < smooth.count, smooth[index] < threshold { index += 1 }
        var start = Double(index) * hopSeconds
        if start < 0.8 { return 0 }
        start = min(start, 12)
        if let bpm, bpm > 0 {
            let beat = 60 / bpm
            start = phase + ((start - phase) / beat).rounded(.down) * beat
        }
        return max(0, start)
    }

    private static func outroStart(env: [Float], tailStart: Double,
                                   duration: Double) -> Double? {
        guard env.count > 80 else { return nil }
        let hopSeconds = Double(hop) / sampleRate
        let smooth = smoothed(env, window: 24)
        let peak = smooth.max() ?? 0
        guard peak > 0.001 else { return nil }
        let threshold = peak * 0.35
        var last = smooth.count - 1
        while last > 0, smooth[last] < threshold { last -= 1 }
        let time = tailStart + Double(last) * hopSeconds
        // 能量一直撑到最后 1.5 秒内：没有可混的尾奏。
        guard time < duration - 1.5 else { return nil }
        return time
    }
    #endif
}

// MARK: - 分析缓存（内存 + 磁盘，按歌 id）

@MainActor
final class AutoMixProfileStore {
    static let shared = AutoMixProfileStore()
    private var memory: [String: AutoMixProfile?] = [:]
    private var inFlight: [String: Task<AutoMixProfile?, Never>] = [:]
    private let fileURL = FileManager.default.urls(
        for: .cachesDirectory, in: .userDomainMask).first?
        .appendingPathComponent("echonest-automix-profiles.json")
    private var diskLoaded = false

    func profile(for track: Track,
                 resolve: @escaping () async -> (URL, [String: String])?)
        async -> AutoMixProfile? {
        loadDiskIfNeeded()
        if let cached = memory[track.id] { return cached }
        if let task = inFlight[track.id] { return await task.value }
        let task = Task<AutoMixProfile?, Never> {
            guard let (url, headers) = await resolve() else { return nil }
            return await AutoMixAnalyzer.analyze(url: url, headers: headers)
        }
        inFlight[track.id] = task
        let result = await task.value
        inFlight[track.id] = nil
        // 失败也记内存（本会话不反复重试），不落盘（下次启动可再试）。
        memory[track.id] = .some(result)
        if result != nil { saveDisk() }
        return result
    }

    private func loadDiskIfNeeded() {
        guard !diskLoaded else { return }
        diskLoaded = true
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(
                [String: AutoMixProfile].self, from: data) else { return }
        for (id, profile) in decoded { memory[id] = profile }
    }

    private func saveDisk() {
        guard let fileURL else { return }
        let successes = memory.compactMapValues { $0 }
        guard let data = try? JSONEncoder().encode(successes) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
