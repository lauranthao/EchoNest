import Foundation

public enum PlaybackFailure: String, Equatable, Sendable {
    case resolveFailed
    case networkUnavailable
    case invalidAudioResponse
    case decoderFailed
    case cancelled
}

public enum PlaybackState: Equatable, Sendable {
    case idle
    case preparing(trackID: String)
    case playing(trackID: String)
    case paused(trackID: String)
    case failed(trackID: String, reason: PlaybackFailure)

    public var trackID: String? {
        switch self {
        case .idle: return nil
        case let .preparing(id), let .playing(id), let .paused(id), let .failed(id, _): return id
        }
    }
}

public enum PlaybackTransitionError: Error, Equatable {
    case invalidTransition(from: PlaybackState, to: PlaybackState)
}

public struct PlaybackStateMachine: Sendable {
    public private(set) var state: PlaybackState = .idle

    public init() {}

    public mutating func transition(to next: PlaybackState) throws {
        let allowed: Bool
        switch (state, next) {
        case (.idle, .preparing),
             (.preparing, .playing), (.preparing, .failed), (.preparing, .preparing), (.preparing, .idle),
             (.playing, .paused), (.playing, .preparing), (.playing, .failed), (.playing, .idle),
             (.paused, .playing), (.paused, .preparing), (.paused, .idle), (.paused, .failed),
             (.failed, .preparing), (.failed, .idle):
            allowed = true
        default:
            allowed = false
        }
        guard allowed else {
            throw PlaybackTransitionError.invalidTransition(from: state, to: next)
        }
        state = next
    }

    /// 协调器内部的权威迁移（切歌/stop/失败收尾）：状态以真实播放
    /// 结果为准，不被转移表卡住把状态留在假状态。
    public mutating func force(_ next: PlaybackState) {
        state = next
    }
}
