import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import CryptoKit

public actor SubsonicMusicSource: MusicSource {
    public nonisolated let id: String
    private let baseURL: URL
    private let username: String
    private let password: String
    private let session: URLSession
    private let clientName: String
    private let apiVersion: String

    public init(
        id: String = "subsonic",
        baseURL: URL,
        username: String,
        password: String,
        session: URLSession = .shared,
        clientName: String = "EchoNest",
        apiVersion: String = "1.16.1"
    ) throws {
        guard let scheme = baseURL.scheme?.lowercased(),
              scheme == "https" || Self.isLoopback(baseURL.host),
              baseURL.host != nil,
              !username.isEmpty,
              !password.isEmpty else {
            throw MusicSourceError.invalidServerURL
        }
        self.id = id
        self.baseURL = baseURL
        self.username = username
        self.password = password
        self.session = session
        self.clientName = clientName
        self.apiVersion = apiVersion
    }

    /// Builds a source from credentials previously saved in the device Keychain.
    public static func usingStoredCredentials(
        id: String = "subsonic",
        baseURL: URL,
        serverID: String,
        credentialStore: SubsonicCredentialStore,
        session: URLSession = .shared,
        clientName: String = "EchoNest",
        apiVersion: String = "1.16.1"
    ) async throws -> SubsonicMusicSource {
        guard let credentials = try await credentialStore.load(for: serverID) else {
            throw MusicSourceError.unauthorized
        }
        return try SubsonicMusicSource(
            id: id,
            baseURL: baseURL,
            username: credentials.username,
            password: credentials.password,
            session: session,
            clientName: clientName,
            apiVersion: apiVersion
        )
    }

    public func search(_ query: String) async throws -> [Track] {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return [] }
        let data = try await request(
            path: "rest/search3.view",
            parameters: [
                URLQueryItem(name: "query", value: normalized),
                URLQueryItem(name: "songCount", value: "30"),
                URLQueryItem(name: "albumCount", value: "0"),
                URLQueryItem(name: "artistCount", value: "0")
            ]
        )
        return try Self.decodeSearchResponse(data, sourceID: id)
    }

    public func streamURL(for track: Track) async throws -> URL {
        guard track.sourceID == id else { throw MusicSourceError.unsupportedTrack }
        var components = URLComponents(url: baseURL.appendingPathComponent("rest/stream.view"), resolvingAgainstBaseURL: false)
        components?.queryItems = authItems() + [URLQueryItem(name: "id", value: track.sourceTrackID)]
        guard let url = components?.url else { throw MusicSourceError.invalidServerURL }
        return url
    }

    private func request(path: String, parameters: [URLQueryItem]) async throws -> Data {
        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        components?.queryItems = authItems() + parameters
        guard let url = components?.url else { throw MusicSourceError.invalidServerURL }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 12
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw MusicSourceError.malformedResponse }
            guard (200..<300).contains(http.statusCode) else {
                if http.statusCode == 401 || http.statusCode == 403 { throw MusicSourceError.unauthorized }
                throw MusicSourceError.serverUnavailable
            }
            return data
        } catch let error as MusicSourceError {
            throw error
        } catch {
            throw MusicSourceError.serverUnavailable
        }
    }

    private func authItems() -> [URLQueryItem] {
        // Subsonic token authentication uses a fresh salt for every request.
        let salt = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let digest = Insecure.MD5.hash(data: Data((password + salt).utf8))
        let token = digest.map { String(format: "%02x", $0) }.joined()
        return [
            URLQueryItem(name: "u", value: username),
            URLQueryItem(name: "t", value: token),
            URLQueryItem(name: "s", value: salt),
            URLQueryItem(name: "v", value: apiVersion),
            URLQueryItem(name: "c", value: clientName),
            URLQueryItem(name: "f", value: "json")
        ]
    }

    public nonisolated static func decodeSearchResponse(_ data: Data, sourceID: String) throws -> [Track] {
        let envelope: SubsonicEnvelope
        do { envelope = try JSONDecoder().decode(SubsonicEnvelope.self, from: data) }
        catch { throw MusicSourceError.malformedResponse }
        guard envelope.response.status == "ok" else {
            if let error = envelope.response.error {
                throw MusicSourceError.providerError(code: error.code, message: error.message)
            }
            throw MusicSourceError.malformedResponse
        }
        return (envelope.response.searchResult?.songs ?? []).map {
            Track(sourceID: sourceID, sourceTrackID: $0.id, title: $0.title,
                  artist: $0.artist ?? "未知艺术家", album: $0.album,
                  durationSeconds: $0.duration, coverArtID: $0.coverArt)
        }
    }

    private nonisolated static func isLoopback(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "::1"
    }
}

private struct SubsonicEnvelope: Decodable {
    let response: SubsonicResponse
    enum CodingKeys: String, CodingKey { case response = "subsonic-response" }
}
private struct SubsonicResponse: Decodable {
    let status: String
    let error: SubsonicAPIError?
    let searchResult: SubsonicSearchResult?
    enum CodingKeys: String, CodingKey { case status, error; case searchResult = "searchResult3" }
}
private struct SubsonicAPIError: Decodable { let code: Int; let message: String }
private struct SubsonicSearchResult: Decodable {
    let songs: [SubsonicSong]?
    enum CodingKeys: String, CodingKey { case songs = "song" }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let array = try? container.decode([SubsonicSong].self, forKey: .songs) { songs = array }
        else if let single = try? container.decode(SubsonicSong.self, forKey: .songs) { songs = [single] }
        else { songs = [] }
    }
}
private struct SubsonicSong: Decodable {
    let id: String
    let title: String
    let artist: String?
    let album: String?
    let duration: Int?
    let coverArt: String?
}
