import Foundation

public enum MusicSourceError: Error, Equatable, Sendable {
    case unsupportedTrack
    case invalidServerURL
    case unauthorized
    case serverUnavailable
    case malformedResponse
    case providerError(code: Int, message: String)
}

public protocol MusicSource: Sendable {
    var id: String { get }
    func search(_ query: String) async throws -> [Track]
    /// Returned URLs may contain short-lived authorization parameters. Never log or persist them.
    func streamURL(for track: Track) async throws -> URL
}
