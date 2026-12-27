import Foundation

/// A visible library row may represent the same recording from several authorized sources.
/// Keep every playable source variant; never fabricate a stream URL or silently swap providers.
public struct LibraryTrack: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let artist: String
    public let album: String?
    public let durationSeconds: Int?
    public let coverArtID: String?
    public let variants: [Track]

    public var preferredTrack: Track { variants[0] }

    public init(variants: [Track]) {
        precondition(!variants.isEmpty, "LibraryTrack requires at least one playable variant")
        let first = variants[0]
        self.id = Self.identity(for: first)
        self.title = first.title
        self.artist = first.artist
        self.album = first.album
        self.durationSeconds = first.durationSeconds
        self.coverArtID = first.coverArtID
        self.variants = variants
    }

    private static func identity(for track: Track) -> String {
        [track.title, track.artist, track.album ?? ""]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current) }
            .joined(separator: "|")
    }
}

public enum LibrarySearchError: Error, Equatable, Sendable {
    case noSources
    case allSourcesFailed
}

/// Searches all configured MusicSource adapters concurrently and merges duplicate recordings.
/// A failed source does not hide successful results from the other sources.
public actor UnifiedMusicLibrary {
    private let sources: [any MusicSource]
    private var activeSearchID = UUID()

    public init(sources: [any MusicSource]) {
        var seen = Set<String>()
        self.sources = sources.filter { seen.insert($0.id).inserted }
    }

    public func search(_ query: String) async throws -> [LibraryTrack] {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return [] }
        guard !sources.isEmpty else { throw LibrarySearchError.noSources }

        let searchID = UUID()
        activeSearchID = searchID
        let sources = self.sources
        let results = await withTaskGroup(of: [Track]?.self, returning: [[Track]].self) { group in
            for source in sources {
                group.addTask {
                    do { return try await source.search(normalized) }
                    catch { return nil }
                }
            }
            var collected: [[Track]] = []
            for await result in group {
                if let result { collected.append(result) }
            }
            return collected
        }

        guard activeSearchID == searchID else { throw CancellationError() }
        guard !results.isEmpty else { throw LibrarySearchError.allSourcesFailed }

        var groups: [String: [Track]] = [:]
        var order: [String] = []
        var exactIDs = Set<String>()
        for track in results.flatMap({ $0 }) {
            guard exactIDs.insert(track.id).inserted else { continue }
            let key = Self.recordingKey(track)
            if groups[key] == nil { order.append(key); groups[key] = [] }
            groups[key, default: []].append(track)
        }
        return order.compactMap { key in
            guard let variants = groups[key], !variants.isEmpty else { return nil }
            return LibraryTrack(variants: variants)
        }
    }

    private static func recordingKey(_ track: Track) -> String {
        [track.title, track.artist, track.album ?? ""]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current) }
            .joined(separator: "|")
    }
}
