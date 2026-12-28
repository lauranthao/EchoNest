import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// WebDAV 云盘音源：用户自己的云盘（坚果云/Nextcloud/群晖/AList 等）。
/// PROPFIND 列目录，Basic/Digest 鉴权，播放时把 Authorization 头交给
/// AVPlayer（streamHeaders），同目录 cover/folder 图与同名 .lrc。
public struct WebDAVEntry: Equatable, Sendable, Identifiable {
    public let path: String        // WebDAV 相对路径（目录以 / 结尾）；直连是文件夹/文件 id
    public let name: String
    public let isDirectory: Bool
    public let size: Int64?
    /// 直连条目的父目录 id（找同目录封面/歌词用）；WebDAV 为 nil。
    public let parentID: String?
    /// 直连下载要的附加 id（如 115 pickcode）；WebDAV 为 nil。
    public let extraID: String?
    public var id: String { path }
    public init(path: String, name: String, isDirectory: Bool, size: Int64? = nil,
                parentID: String? = nil, extraID: String? = nil) {
        self.path = path; self.name = name; self.isDirectory = isDirectory
        self.size = size; self.parentID = parentID; self.extraID = extraID
    }
}

public actor WebDAVMusicSource: CloudMusicSource {
    public nonisolated let id: String
    private let baseURL: URL
    private let username: String
    private let password: String
    private let allowSelfSigned: Bool
    private var digestChallenge: [String: String]?
    private var listingCache: [String: [WebDAVEntry]] = [:]
    /// 选定目录扫描出的本地索引；搜索只查索引，不实时全盘爬。
    private var indexTracks: [Track] = []
    private let session: URLSession

    public static let audioExtensions: Set<String> = [
        "mp3", "m4a", "aac", "flac", "wav", "aiff", "aif", "ogg", "opus", "m4b", "caf"
    ]

    public init(baseURL: URL, username: String, password: String,
                sourceID: String = "webdav", allowSelfSigned: Bool = false) {
        self.id = sourceID
        self.baseURL = baseURL
        self.username = username
        self.password = password
        self.allowSelfSigned = allowSelfSigned
        if allowSelfSigned, let host = baseURL.host {
            // 用户显式开启才接受该主机的自签证书，其他主机照常校验。
            session = URLSession(configuration: .default,
                                 delegate: SelfSignedDelegate(host: host),
                                 delegateQueue: nil)
        } else {
            session = .shared
        }
    }

    // MARK: - MusicSource

    public func ping() async throws { _ = try await list(path: "") }

    public func search(_ query: String) async throws -> [Track] {
        Self.filterIndex(indexTracks, query: query)
    }

    static func filterIndex(_ tracks: [Track], query: String) -> [Track] {
        let needle = query.lowercased()
        guard !needle.isEmpty else { return [] }
        return tracks.filter {
            $0.title.lowercased().contains(needle)
                || $0.artist.lowercased().contains(needle)
                || ($0.album?.lowercased().contains(needle) ?? false)
        }
    }

    public func setIndex(_ tracks: [Track]) { indexTracks = tracks }
    public var indexedTracks: [Track] { indexTracks }

    /// 递归扫描选定目录建索引。只扫选的目录；目录/歌曲数有上限防爆，
    /// 单个目录失败跳过不拖垮整批。
    @discardableResult
    public func scan(roots: [String]) async -> [Track] {
        let normalized = CloudAccount.normalizedRoots(roots)
        var found: [Track] = []
        var seenPaths = Set<String>()
        var queue: [(path: String, depth: Int)] = normalized.map { ($0, 0) }
        var visited = 0
        while !queue.isEmpty && visited < 2000 && found.count < 10000 {
            let (path, depth) = queue.removeFirst()
            visited += 1
            guard let entries = try? await refresh(path: path) else { continue }
            for entry in entries {
                if entry.isDirectory {
                    if depth < 8 { queue.append((entry.path, depth + 1)) }
                } else if Self.isAudio(entry.name), seenPaths.insert(entry.path).inserted {
                    found.append(track(for: entry))
                }
            }
        }
        found.sort {
            ($0.artist.lowercased(), $0.album ?? "", $0.title.lowercased())
                < ($1.artist.lowercased(), $1.album ?? "", $1.title.lowercased())
        }
        indexTracks = found
        return found
    }

    public func streamURL(for track: Track) async throws -> URL {
        guard track.sourceID == id else { throw MusicSourceError.unsupportedTrack }
        if allowSelfSigned {
            // AVPlayer 不接受自签证书：整首下到缓存再播本地文件。
            return try await cachedDownload(for: track)
        }
        return url(forPath: track.sourceTrackID)
    }

    public func downloadData(for track: Track) async throws -> Data {
        guard track.sourceID == id else { throw MusicSourceError.unsupportedTrack }
        return try await get(path: track.sourceTrackID)
    }

    private func cachedDownload(for track: Track) async throws -> URL {
        let ext = (track.sourceTrackID as NSString).pathExtension
        var hash: UInt64 = 1469598103934665603
        for byte in track.id.utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        let name = String(hash, radix: 16) + (ext.isEmpty ? "" : ".\(ext)")
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("echonest-cloud", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: file.path) { return file }
        let data = try await downloadData(for: track)
        try data.write(to: file, options: .atomic)
        return file
    }

    public func streamHeaders(for track: Track) async -> [String: String] {
        await authorizationHeader(method: "GET", uri: url(forPath: track.sourceTrackID).path)
            .map { ["Authorization": $0] } ?? [:]
    }

    public func lyrics(for track: Track) async -> Lyrics? {
        let lrcPath = (track.sourceTrackID as NSString).deletingPathExtension + ".lrc"
        guard let data = try? await get(path: lrcPath),
              let text = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .utf16) else { return nil }
        let lyrics = LyricsParser.parse(text)
        return lyrics.lines.isEmpty ? nil : lyrics
    }

    // MARK: - 目录浏览 / 封面

    public func list(path: String) async throws -> [WebDAVEntry] {
        if let cached = listingCache[path] { return cached }
        let entries = try await propfind(path: path)
        listingCache[path] = entries
        return entries
    }

    public func refresh(path: String) async throws -> [WebDAVEntry] {
        listingCache[path] = nil
        return try await list(path: path)
    }

    public func track(for entry: WebDAVEntry) -> Track {
        let base = (entry.name as NSString).deletingPathExtension
        // 常见命名「歌手 - 歌名」拆一下，拆不出就整名当歌名
        let parts = base.components(separatedBy: " - ")
        let artist = parts.count > 1 ? parts[0] : "云盘"
        let title = parts.count > 1 ? parts.dropFirst().joined(separator: " - ") : base
        let folder = (entry.path as NSString).deletingLastPathComponent
        return Track(sourceID: id, sourceTrackID: entry.path,
                     title: title, artist: artist,
                     album: folder.isEmpty ? nil : (folder as NSString).lastPathComponent)
    }

    /// 同目录封面：同名图 > cover/folder/front 图。
    public func coverData(for track: Track) async -> Data? {
        let dir = (track.sourceTrackID as NSString).deletingLastPathComponent
        let stem = ((track.sourceTrackID as NSString).lastPathComponent as NSString)
            .deletingPathExtension
        var names = ["jpg", "jpeg", "png", "webp"].map { "\(stem).\($0)" }
        names += ["cover.jpg", "cover.png", "folder.jpg", "folder.png", "front.jpg"]
        for name in names {
            let path = dir.isEmpty ? name : "\(dir)/\(name)"
            if let data = try? await get(path: path), data.count > 100 {
                return data
            }
        }
        return nil
    }

    public static func isAudio(_ name: String) -> Bool {
        audioExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    // MARK: - HTTP / 鉴权

    private func url(forPath path: String) -> URL {
        var url = baseURL
        for part in path.split(separator: "/") {
            url.appendPathComponent(String(part))
        }
        if path.hasSuffix("/") && !url.absoluteString.hasSuffix("/") {
            url = URL(string: url.absoluteString + "/") ?? url
        }
        return url
    }

    private func authorizationHeader(method: String, uri: String) async -> String? {
        if let challenge = digestChallenge {
            return Self.digestHeader(challenge: challenge, username: username,
                                     password: password, method: method, uri: uri)
        }
        let raw = "\(username):\(password)"
        return "Basic " + Data(raw.utf8).base64EncodedString()
    }

    private func request(method: String, path: String,
                         headers: [String: String] = [:],
                         body: Data? = nil) async throws -> (Data, HTTPURLResponse) {
        var url = url(forPath: path)
        var redirects = 0
        while true {
            var digestRetried = false
            while true {
                var req = URLRequest(url: url)
                req.httpMethod = method
                req.timeoutInterval = 20
                for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
                if let auth = await authorizationHeader(method: method, uri: url.path) {
                    req.setValue(auth, forHTTPHeaderField: "Authorization")
                }
                req.httpBody = body
                let (data, response) = try await session.data(for: req)
                guard let http = response as? HTTPURLResponse else {
                    throw MusicSourceError.serverUnavailable
                }
                if http.statusCode == 401 {
                    // 服务器要 Digest：记下挑战，重试一次
                    if !digestRetried,
                       let header = http.value(forHTTPHeaderField: "WWW-Authenticate"),
                       let challenge = Self.parseDigestChallenge(header) {
                        digestChallenge = challenge
                        digestRetried = true
                        continue
                    }
                    throw MusicSourceError.unauthorized
                }
                // PROPFIND 等方法的重定向 URLSession 不自动跟（会改方法/丢 body），
                // 手动跟：保留方法与 body，鉴权头按新地址重算。
                if [301, 302, 307, 308].contains(http.statusCode),
                   let location = http.value(forHTTPHeaderField: "Location"),
                   let next = URL(string: location, relativeTo: url)?.absoluteURL,
                   redirects < 3 {
                    url = next
                    redirects += 1
                    break
                }
                return (data, http)
            }
        }
    }

    private func get(path: String) async throws -> Data {
        let (data, http) = try await request(method: "GET", path: path)
        guard (200..<300).contains(http.statusCode) else {
            throw MusicSourceError.serverUnavailable
        }
        return data
    }

    private func propfind(path: String) async throws -> [WebDAVEntry] {
        let body = Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <d:propfind xmlns:d="DAV:"><d:prop><d:displayname/><d:resourcetype/><d:getcontentlength/></d:prop></d:propfind>
        """.utf8)
        let dirPath = path.isEmpty || path.hasSuffix("/") ? path : path + "/"
        let (data, http) = try await request(
            method: "PROPFIND", path: dirPath,
            headers: ["Depth": "1", "Content-Type": "application/xml; charset=utf-8"],
            body: body)
        guard http.statusCode == 207 || (200..<300).contains(http.statusCode) else {
            throw MusicSourceError.serverUnavailable
        }
        let basePath = baseURL.path.hasSuffix("/") ? baseURL.path : baseURL.path + "/"
        return Self.parseMultistatus(data, basePath: basePath, selfPath: dirPath)
    }

    static func parseMultistatus(_ data: Data, basePath: String,
                                 selfPath: String) -> [WebDAVEntry] {
        let parser = MultistatusParser()
        let xml = XMLParser(data: data)
        xml.delegate = parser
        _ = xml.parse()
        var entries: [WebDAVEntry] = []
        for item in parser.items {
            var href = item.href.removingPercentEncoding ?? item.href
            if let range = href.range(of: "://") {
                href = String(href[href.index(range.upperBound, offsetBy: 0)...])
                if let slash = href.firstIndex(of: "/") { href = String(href[slash...]) }
            }
            guard href.hasPrefix(basePath) else { continue }
            let relative = String(href.dropFirst(basePath.count))
            if relative == selfPath || relative.isEmpty { continue }
            let name = item.displayName.isEmpty
                ? ((relative as NSString).lastPathComponent) : item.displayName
            entries.append(WebDAVEntry(
                path: relative, name: name,
                isDirectory: item.isCollection,
                size: item.contentLength))
        }
        return entries.sorted {
            ($0.isDirectory ? 0 : 1, $0.name.lowercased())
                < ($1.isDirectory ? 0 : 1, $1.name.lowercased())
        }
    }

    // MARK: - Digest（RFC 7616，MD5 / SHA-256）

    static func parseDigestChallenge(_ header: String) -> [String: String]? {
        guard let range = header.range(of: "Digest", options: .caseInsensitive) else {
            return nil
        }
        let rest = String(header[range.upperBound...])
        var result: [String: String] = [:]
        let pattern = #"(\w+)\s*=\s*(?:"([^"]*)"|([^,\s]+))"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        for match in regex.matches(in: rest, range: NSRange(rest.startIndex..., in: rest)) {
            guard let keyRange = Range(match.range(at: 1), in: rest) else { continue }
            let valueRange = Range(match.range(at: 2), in: rest)
                ?? Range(match.range(at: 3), in: rest)
            guard let valueRange else { continue }
            result[String(rest[keyRange]).lowercased()] = String(rest[valueRange])
        }
        return result["realm"] != nil && result["nonce"] != nil ? result : nil
    }

    static func digestHeader(challenge: [String: String], username: String,
                             password: String, method: String, uri: String) -> String? {
        guard let realm = challenge["realm"], let nonce = challenge["nonce"] else { return nil }
        let algorithm = (challenge["algorithm"] ?? "MD5").uppercased()
        let useSHA256 = algorithm.contains("SHA-256") || algorithm.contains("SHA256")
        func hash(_ text: String) -> String {
            #if canImport(CryptoKit)
            if useSHA256 {
                return SHA256.hash(data: Data(text.utf8))
                    .map { String(format: "%02x", $0) }.joined()
            }
            return Insecure.MD5.hash(data: Data(text.utf8))
                .map { String(format: "%02x", $0) }.joined()
            #else
            return ""
            #endif
        }
        var ha1 = hash("\(username):\(realm):\(password)")
        if algorithm.hasSuffix("-SESS") {
            ha1 = hash("\(ha1):\(nonce):echonest")
        }
        let ha2 = hash("\(method):\(uri)")
        let qop = challenge["qop"]?.split(separator: ",").first
            .map { $0.trimmingCharacters(in: .whitespaces) }
        var parts = [
            "username=\"\(username)\"", "realm=\"\(realm)\"",
            "nonce=\"\(nonce)\"", "uri=\"\(uri)\""
        ]
        if let qop, qop == "auth" {
            let nc = "00000001", cnonce = "echonest"
            let response = hash("\(ha1):\(nonce):\(nc):\(cnonce):auth:\(ha2)")
            parts += ["qop=auth", "nc=\(nc)", "cnonce=\"\(cnonce)\"",
                      "response=\"\(response)\""]
        } else {
            parts.append("response=\"\(hash("\(ha1):\(nonce):\(ha2)"))\"")
        }
        if let opaque = challenge["opaque"] { parts.append("opaque=\"\(opaque)\"") }
        if challenge["algorithm"] != nil {
            parts.append("algorithm=\(challenge["algorithm"]!)")
        }
        return "Digest " + parts.joined(separator: ", ")
    }
}

private final class MultistatusParser: NSObject, XMLParserDelegate {
    struct Item {
        var href = ""
        var displayName = ""
        var isCollection = false
        var contentLength: Int64?
    }
    private(set) var items: [Item] = []
    private var current: Item?
    private var text = ""

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        let local = elementName.split(separator: ":").last.map(String.init) ?? elementName
        text = ""
        if local == "response" { current = Item() }
        if local == "collection" { current?.isCollection = true }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        let local = elementName.split(separator: ":").last.map(String.init) ?? elementName
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch local {
        case "href": current?.href = value
        case "displayname": current?.displayName = value
        case "getcontentlength": current?.contentLength = Int64(value)
        case "response":
            if let current, !current.href.isEmpty { items.append(current) }
            current = nil
        default: break
        }
        text = ""
    }
}

/// 只接受指定主机的自签证书（用户在添加云盘时显式开启）。
private final class SelfSignedDelegate: NSObject, URLSessionDelegate {
    private let host: String
    init(host: String) { self.host = host }
    func urlSession(_ session: URLSession,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition,
                                                  URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod
                == NSURLAuthenticationMethodServerTrust,
              challenge.protectionSpace.host == host,
              let trust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}
