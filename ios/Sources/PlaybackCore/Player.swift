import Foundation

public enum AudioPlaybackEngineError: Error, Equatable {
    case itemFailed(String)
    case readinessTimedOut
}

@MainActor
public protocol AudioPlaybackEngine: AnyObject {
    /// Returns only after the underlying player item is ready to begin playback.
    func play(url: URL) async throws
    func play(url: URL, headers: [String: String]) async throws
    func pause()
    func resume()
    func stop()
    func seek(to seconds: Double) async
    var currentTime: Double { get }
    var duration: Double { get }
    var onTimeUpdate: (@MainActor (Double, Double) -> Void)? { get set }
    var onFinish: (@MainActor () -> Void)? { get set }
    var onBufferingChange: (@MainActor (Bool) -> Void)? { get set }
}

public extension AudioPlaybackEngine {
    func play(url: URL, headers: [String: String]) async throws { try await play(url: url) }
    func seek(to seconds: Double) async {}
    var currentTime: Double { 0 }
    var duration: Double { 0 }
    var onTimeUpdate: (@MainActor (Double, Double) -> Void)? {
        get { nil } set {}
    }
    var onFinish: (@MainActor () -> Void)? {
        get { nil } set {}
    }
    var onBufferingChange: (@MainActor (Bool) -> Void)? {
        get { nil } set {}
    }
}

public protocol Player: Sendable {
    func play(_ track: Track) async throws
    func pause() async
    func resume() async
    func stop() async
    func handleInterruptionBegan() async
    func handleInterruptionEnded(shouldResume: Bool) async
    func seek(to seconds: Double) async
    func markFinished() async
}

public actor PlaybackCoordinator: Player {
    public private(set) var stateMachine = PlaybackStateMachine()
    public private(set) var queue = PlaybackQueue()

    private let sources: [String: any MusicSource]
    private let engine: any AudioPlaybackEngine
    private var activeAttempt = UUID()
    private var resumeAfterInterruption = false

    public init(sources: [any MusicSource], engine: any AudioPlaybackEngine) {
        self.sources = Dictionary(sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.engine = engine
    }

    public func play(_ track: Track) async throws {
        guard let source = sources[track.sourceID] else {
            throw MusicSourceError.unsupportedTrack
        }
        let attempt = UUID()
        activeAttempt = attempt
        queue.play(track)
        try stateMachine.transition(to: .preparing(trackID: track.id))
        await engine.stop()
        guard activeAttempt == attempt else { throw CancellationError() }

        do {
            let url = try await source.streamURL(for: track)
            try Task.checkCancellation()
            guard activeAttempt == attempt else { throw CancellationError() }
            let headers = await source.streamHeaders(for: track)
            try await engine.play(url: url, headers: headers)
            guard activeAttempt == attempt else { throw CancellationError() }
            try stateMachine.transition(to: .playing(trackID: track.id))
        } catch {
            guard activeAttempt == attempt else { throw error }
            let failure: PlaybackFailure
            if error is CancellationError {
                failure = .cancelled
            } else if error is AudioPlaybackEngineError {
                failure = .invalidAudioResponse
            } else {
                failure = .resolveFailed
            }
            try? stateMachine.transition(to: .failed(trackID: track.id, reason: failure))
            throw error
        }
    }

    public func pause() async {
        guard case let .playing(trackID) = stateMachine.state else { return }
        await engine.pause()
        try? stateMachine.transition(to: .paused(trackID: trackID))
    }

    public func resume() async {
        guard case let .paused(trackID) = stateMachine.state else { return }
        await engine.resume()
        try? stateMachine.transition(to: .playing(trackID: trackID))
    }

    public func seek(to seconds: Double) async {
        await engine.seek(to: max(0, seconds))
    }

    /// Playback reached the end of the current item.
    public func markFinished() async {
        resumeAfterInterruption = false
        try? stateMachine.transition(to: .idle)
    }

    public func stop() async {
        activeAttempt = UUID()
        resumeAfterInterruption = false
        await engine.stop()
        try? stateMachine.transition(to: .idle)
    }

    public func handleInterruptionBegan() async {
        switch stateMachine.state {
        case let .playing(trackID):
            resumeAfterInterruption = true
            await engine.pause()
            try? stateMachine.transition(to: .paused(trackID: trackID))
        case let .preparing(trackID):
            resumeAfterInterruption = false
            activeAttempt = UUID()
            try? stateMachine.transition(to: .failed(trackID: trackID, reason: .cancelled))
            await engine.stop()
        default:
            resumeAfterInterruption = false
        }
    }

    public func handleInterruptionEnded(shouldResume: Bool) async {
        guard resumeAfterInterruption, shouldResume,
              case let .paused(trackID) = stateMachine.state else {
            resumeAfterInterruption = false
            return
        }
        resumeAfterInterruption = false
        await engine.resume()
        try? stateMachine.transition(to: .playing(trackID: trackID))
    }
}
