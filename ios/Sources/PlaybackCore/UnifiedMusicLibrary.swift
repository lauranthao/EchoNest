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
        UnifiedMusicLibrary.recordingKey(track)
    }
}

public enum LibrarySearchError: Error, Equatable, Sendable {
    case noSources
    case allSourcesFailed
}

public struct LibrarySearchResponse: Equatable, Sendable {
    public let tracks: [LibraryTrack]
    public let searchedSourceIDs: [String]
    public let failedSourceIDs: [String]

    public var isPartial: Bool { !failedSourceIDs.isEmpty }

    public init(tracks: [LibraryTrack], searchedSourceIDs: [String], failedSourceIDs: [String]) {
        self.tracks = tracks
        self.searchedSourceIDs = searchedSourceIDs
        self.failedSourceIDs = failedSourceIDs
    }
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
        try await searchDetailed(query).tracks
    }

    public func searchDetailed(_ query: String) async throws -> LibrarySearchResponse {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else {
            return LibrarySearchResponse(tracks: [], searchedSourceIDs: [], failedSourceIDs: [])
        }
        guard !sources.isEmpty else { throw LibrarySearchError.noSources }

        let searchID = UUID()
        activeSearchID = searchID
        let sources = self.sources
        let indexedResults = await withTaskGroup(of: (Int, [Track]?).self, returning: [(Int, [Track]?)].self) { group in
            for (index, source) in sources.enumerated() {
                group.addTask {
                    do { return (index, try await source.search(normalized)) }
                    catch is CancellationError { return (index, nil) }
                    catch { return (index, nil) }
                }
            }
            var collected: [(Int, [Track]?)] = []
            for await result in group { collected.append(result) }
            return collected.sorted { $0.0 < $1.0 }
        }

        try Task.checkCancellation()
        guard activeSearchID == searchID else { throw CancellationError() }
        let successfulResults = indexedResults.compactMap(\.1)
        guard !successfulResults.isEmpty else { throw LibrarySearchError.allSourcesFailed }

        var groups: [String: [Track]] = [:]
        var order: [String] = []
        var exactIDs = Set<String>()
        for track in successfulResults.flatMap({ $0 }) {
            guard exactIDs.insert(track.id).inserted else { continue }
            let key = Self.recordingKey(track)
            if groups[key] == nil { order.append(key); groups[key] = [] }
            groups[key, default: []].append(track)
        }
        let merged = order.compactMap { key -> LibraryTrack? in
            guard let variants = groups[key], !variants.isEmpty else { return nil }
            return LibraryTrack(variants: variants)
        }
        let failed = indexedResults.compactMap { item in
            item.1 == nil ? sources[item.0].id : nil
        }
        return LibrarySearchResponse(
            tracks: merged,
            searchedSourceIDs: sources.map(\.id),
            failedSourceIDs: failed
        )
    }
    /// Merge key. Title is kept whole, so version words (Live / Remix /
    /// Remaster / 重录…) stay distinct. Duration must be present and equal,
    /// and the album must be present: without either, tracks are never
    /// merged across sources (key falls back to the track's own id), so a
    /// different recording can never be silently swapped in.
    static func recordingKey(_ track: Track) -> String {
        let album = (track.album ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let duration = track.durationSeconds, duration > 0, !album.isEmpty else {
            return "id:\(track.id)"
        }
        let fields = [track.title, track.artist, album]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines)
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current) }
        return (fields + [String(duration)]).joined(separator: "|")
    }
}
