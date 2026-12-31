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
    public let etag: String?
    public let modified: String?
    public var id: String { path }
    public init(path: String, name: String, isDirectory: Bool, size: Int64? = nil,
                parentID: String? = nil, extraID: String? = nil,
                etag: String? = nil, modified: String? = nil) {
        self.path = path; self.name = name; self.isDirectory = isDirectory
        self.size = size; self.parentID = parentID; self.extraID = extraID
        self.etag = etag; self.modified = modified
    }
}

public actor WebDAVMusicSource: CloudMusicSource {
    public nonisolated let id: String
    private let baseURL: URL
    private let username: String
    private let password: String
    private let allowSelfSigned: Bool
    private var digestChallenge: [String: String]?
    /// Digest nc 按 nonce 递增（同一 nonce 不能一直 00000001），
    /// cnonce 每个挑战随机生成，不写死。
    private var digestNonceCount = 0
    private var digestCnonce = ""
    private var listingCache: [String: [WebDAVEntry]] = [:]
    /// 选定目录扫描出的本地索引；搜索只查索引，不实时全盘爬。
    private var indexTracks: [Track] = []
    private let session: URLSession

    public static let audioExtensions: Set<String> = AudioTranscoder.supportedExtensions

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
            session = SecureURLSession.shared
        }
    }

    // MARK: - MusicSource

    public func ping() async throws {
        // 真校验：PROPFIND 必须 207 且能解析出 multistatus，
        // 不能把任意 200 错误页当连通。
        listingCache[""] = nil
        _ = try await propfind(path: "", requireMultistatus: true)
    }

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

    /// 递归扫描选定目录建索引。只扫选的目录；目录/歌曲数有上限防爆。
    /// 任一目录失败/截断/取消都如实记进结果，且不更新本地索引——
    /// 旧索引保留，调用方也不落盘这次结果。
    @discardableResult
    public func scan(roots: [String]) async -> CloudScanResult {
        let normalized = CloudAccount.normalizedRoots(roots)
        var found: [Track] = []
        var seenPaths = Set<String>()
        var queue: [(path: String, depth: Int)] = normalized.map { ($0, 0) }
        var visited = 0
        var failedPaths: [String] = []
        var failureMessages: [String] = []
        var cancelled = false
        var depthTruncated = false
        while !queue.isEmpty && visited < 2000 && found.count < 10000 {
            if Task.isCancelled { cancelled = true; break }
            let (path, depth) = queue.removeFirst()
            visited += 1
            do {
                let entries = try await refresh(path: path)
                for entry in entries {
                    if entry.isDirectory {
                        if depth < 8 { queue.append((entry.path, depth + 1)) }
                        else { depthTruncated = true }
                    } else if Self.isAudio(entry.name), seenPaths.insert(entry.path).inserted {
                        found.append(track(for: entry))
                    }
                }
            } catch is CancellationError {
                cancelled = true
                break
            } catch {
                failedPaths.append(path)
                failureMessages.append("\(path.isEmpty ? "根目录" : path)：\(error)")
            }
        }
        let truncated = (!queue.isEmpty || depthTruncated) && !cancelled
        found.sort {
            ($0.artist.lowercased(), $0.album ?? "", $0.title.lowercased())
                < ($1.artist.lowercased(), $1.album ?? "", $1.title.lowercased())
        }
        let result = CloudScanResult(
            tracks: found, failedPaths: failedPaths,
            failureMessages: failureMessages, visitedDirectories: visited,
            truncated: truncated, cancelled: cancelled)
        if result.isComplete {
            indexTracks = found
        }
        return result
    }

    /// 清 Digest 挑战，下一遍请求重新走 401 挑战拿新 nonce。
    public func refreshCredentials() async {
        digestChallenge = nil
        digestNonceCount = 0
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

    public func downloadFile(for track: Track, to destination: URL) async throws -> String? {
        guard track.sourceID == id else { throw MusicSourceError.unsupportedTrack }
        return try await download(path: track.sourceTrackID, to: destination)
    }

    /// 带鉴权（Basic/Digest）+ 重定向策略的流式下载落盘。
    private func download(path: String, to destination: URL) async throws -> String? {
        var url = url(forPath: path)
        var digestRetried = false
        while true {
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.timeoutInterval = 120
            if url.host?.lowercased() == baseURL.host?.lowercased(),
               let auth = await authorizationHeader(method: "GET", uri: Self.digestURI(url)) {
                req.setValue(auth, forHTTPHeaderField: "Authorization")
            }
            let temp = FileManager.default.temporaryDirectory
                .appendingPathComponent("echonest-dl-\(UUID().uuidString)")
            do {
                let mime = try await downloadToFile(req, to: temp, session: session)
                do {
                    if FileManager.default.fileExists(atPath: destination.path) {
                        try FileManager.default.removeItem(at: destination)
                    }
                    try FileManager.default.createDirectory(
                        at: destination.deletingLastPathComponent(),
                        withIntermediateDirectories: true)
                    try FileManager.default.moveItem(at: temp, to: destination)
                } catch {
                    try? FileManager.default.removeItem(at: temp)
                    try? FileManager.default.removeItem(at: destination)
                    throw error
                }
                return mime
            } catch let error as MusicSourceError {
                try? FileManager.default.removeItem(at: temp)
                // 401 且还没试过 Digest：先 PROPFIND 拿挑战再重试一次。
                if error == .unauthorized, !digestRetried, digestChallenge == nil {
                    digestRetried = true
                    _ = try? await propfind(path: "")
                    if digestChallenge != nil { continue }
                }
                throw error
            }
        }
    }

    public func cacheVersion(for track: Track) async -> String? {
        guard track.sourceID == id,
              let (_, http) = try? await request(method: "HEAD", path: track.sourceTrackID),
              (200..<300).contains(http.statusCode) else { return nil }
        let etag = http.value(forHTTPHeaderField: "ETag") ?? ""
        let modified = http.value(forHTTPHeaderField: "Last-Modified") ?? ""
        let length = http.value(forHTTPHeaderField: "Content-Length") ?? ""
        let version = "\(etag)|\(modified)|\(length)"
        return version == "||" ? nil : version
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
        let versionFile = dir.appendingPathComponent(name + ".version")
        let version = await cacheVersion(for: track)
        if FileManager.default.fileExists(atPath: file.path) {
            if let version,
               (try? String(contentsOf: versionFile, encoding: .utf8)) != version {
                try? FileManager.default.removeItem(at: file)
            } else {
                return file
            }
        }
        _ = try await downloadFile(for: track, to: file)
        if let version {
            try? version.write(to: versionFile, atomically: true, encoding: .utf8)
        }
        return file
    }

    public func streamHeaders(for track: Track) async -> [String: String] {
        await authorizationHeader(method: "GET", uri: Self.digestURI(url(forPath: track.sourceTrackID)))
            .map { ["Authorization": $0] } ?? [:]
    }

    public func lyrics(for track: Track) async -> Lyrics? {
        let lrcPath = (track.sourceTrackID as NSString).deletingPathExtension + ".lrc"
        guard let data = try? await get(path: lrcPath),
              let text = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .utf16) else { return nil }
        return Lyrics.parseSyncedOrPlain(text)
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
        let parsed = FilenameTrackParser.parse(base, fallbackArtist: "云盘")
        let artist = parsed.artist
        let title = parsed.title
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

    /// Digest uri 必须是 percent-encoded 的请求路径。
    static func digestURI(_ url: URL) -> String {
        let path = url.path.isEmpty ? "/" : url.path
        return path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
    }

    private func authorizationHeader(method: String, uri: String) async -> String? {
        if let challenge = digestChallenge {
            digestNonceCount += 1
            if digestCnonce.isEmpty {
                digestCnonce = UUID().uuidString.replacingOccurrences(of: "-", with: "")
            }
            return Self.digestHeader(
                challenge: challenge, username: username, password: password,
                method: method, uri: uri,
                nonceCount: digestNonceCount, cnonce: digestCnonce)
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
                // 已取消（如用户离开页面、切了账号）：别再发下一次请求/重试。
                try Task.checkCancellation()
                var req = URLRequest(url: url)
                req.httpMethod = method
                req.timeoutInterval = 20
                for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
                // 鉴权头只发给原主机，重定向到别的主机不带过去。
                if url.host?.lowercased() == baseURL.host?.lowercased(),
                   let auth = await authorizationHeader(method: method, uri: Self.digestURI(url)) {
                    req.setValue(auth, forHTTPHeaderField: "Authorization")
                }
                req.httpBody = body
                let data: Data
                let response: URLResponse
                do {
                    (data, response) = try await session.echoData(for: req)
                } catch let error as URLError where error.code == .cancelled {
                    // URLSession 把任务取消包成 URLError(.cancelled)，
                    // 统一成 CancellationError，上层才不会把它当网络失败弹错。
                    throw CancellationError()
                }
                guard let http = response as? HTTPURLResponse else {
                    throw MusicSourceError.serverUnavailable
                }
                if http.statusCode == 401 {
                    // 服务器要 Digest：记下挑战，重试一次
                    if !digestRetried,
                       let header = http.value(forHTTPHeaderField: "WWW-Authenticate"),
                       let challenge = Self.parseDigestChallenge(header) {
                        if digestChallenge?["nonce"] != challenge["nonce"] {
                            digestNonceCount = 0
                            digestCnonce = UUID().uuidString
                                .replacingOccurrences(of: "-", with: "")
                        }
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
                    // https 降级 http 拒绝跟随（鉴权头会明文出去）。
                    if url.scheme?.lowercased() == "https",
                       next.scheme?.lowercased() == "http" {
                        throw MusicSourceError.forbidden
                    }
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
            throw MusicSourceError.forHTTPStatus(http.statusCode)
        }
        return data
    }

    private func propfind(path: String, requireMultistatus: Bool = false) async throws -> [WebDAVEntry] {
        let body = Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <d:propfind xmlns:d="DAV:"><d:prop><d:displayname/><d:resourcetype/><d:getcontentlength/><d:getetag/><d:getlastmodified/></d:prop></d:propfind>
        """.utf8)
        let dirPath = path.isEmpty || path.hasSuffix("/") ? path : path + "/"
        let (data, http) = try await request(
            method: "PROPFIND", path: dirPath,
            headers: ["Depth": "1", "Content-Type": "application/xml; charset=utf-8"],
            body: body)
        if requireMultistatus {
            guard http.statusCode == 207 else {
                throw MusicSourceError.forHTTPStatus(http.statusCode)
            }
        } else {
            guard http.statusCode == 207 || (200..<300).contains(http.statusCode) else {
                throw MusicSourceError.forHTTPStatus(http.statusCode)
            }
        }
        let basePath = baseURL.path.hasSuffix("/") ? baseURL.path : baseURL.path + "/"
        let entries = Self.parseMultistatus(data, basePath: basePath, selfPath: dirPath)
        if requireMultistatus,
           !String(decoding: data, as: UTF8.self).contains("multistatus") {
            throw MusicSourceError.malformedResponse
        }
        return entries
    }

    static func parseMultistatus(_ data: Data, basePath: String,
                                 selfPath: String) -> [WebDAVEntry] {
        let parser = MultistatusParser()
        let xml = XMLParser(data: data)
        xml.delegate = parser
        _ = xml.parse()
        var entries: [WebDAVEntry] = []
        // 只收 selfPath 这一层的直接子项：有的服务器无视 Depth:1 把整棵子树
        // 都吐回来，不过滤会把孙目录/深层文件当成本层条目显示甚至重复入队。
        let dirPrefix = selfPath.isEmpty || selfPath.hasSuffix("/") ? selfPath : selfPath + "/"
        for item in parser.items {
            var href = item.href.removingPercentEncoding ?? item.href
            if let range = href.range(of: "://") {
                href = String(href[href.index(range.upperBound, offsetBy: 0)...])
                if let slash = href.firstIndex(of: "/") { href = String(href[slash...]) }
            }
            guard href.hasPrefix(basePath) else { continue }
            let relative = String(href.dropFirst(basePath.count))
            if relative == selfPath || relative == dirPrefix || relative.isEmpty { continue }
            guard dirPrefix.isEmpty || relative.hasPrefix(dirPrefix) else { continue }
            var tail = dirPrefix.isEmpty ? relative : String(relative.dropFirst(dirPrefix.count))
            if tail.hasSuffix("/") { tail.removeLast() }
            guard !tail.isEmpty, !tail.contains("/") else { continue }
            let name = item.displayName.isEmpty
                ? ((relative as NSString).lastPathComponent) : item.displayName
            entries.append(WebDAVEntry(
                path: relative, name: name,
                isDirectory: item.isCollection,
                size: item.contentLength, etag: item.etag, modified: item.modified))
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
                             password: String, method: String, uri: String,
                             nonceCount: Int = 1, cnonce: String? = nil) -> String? {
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
        let effectiveCnonce = cnonce
            ?? UUID().uuidString.replacingOccurrences(of: "-", with: "")
        var ha1 = hash("\(username):\(realm):\(password)")
        if algorithm.hasSuffix("-SESS") {
            ha1 = hash("\(ha1):\(nonce):\(effectiveCnonce)")
        }
        let ha2 = hash("\(method):\(uri)")
        let qop = challenge["qop"]?.split(separator: ",").first
            .map { $0.trimmingCharacters(in: .whitespaces) }
        var parts = [
            "username=\"\(username)\"", "realm=\"\(realm)\"",
            "nonce=\"\(nonce)\"", "uri=\"\(uri)\""
        ]
        if let qop, qop == "auth" {
            let nc = String(format: "%08x", max(1, nonceCount))
            let response = hash("\(ha1):\(nonce):\(nc):\(effectiveCnonce):auth:\(ha2)")
            parts += ["qop=auth", "nc=\(nc)", "cnonce=\"\(effectiveCnonce)\"",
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
        var etag: String?
        var modified: String?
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
        case "getetag": current?.etag = value.isEmpty ? nil : value
        case "getlastmodified": current?.modified = value.isEmpty ? nil : value
        case "response":
            if let current, !current.href.isEmpty { items.append(current) }
            current = nil
        default: break
        }
        text = ""
    }
}

/// 只接受指定主机的自签证书（用户在添加云盘时显式开启），
/// 重定向策略与 SecureRedirectDelegate 一致。
private final class SelfSignedDelegate: NSObject, URLSessionDelegate, URLSessionTaskDelegate {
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

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        SecureRedirectDelegate.shared.urlSession(
            session, task: task, willPerformHTTPRedirection: response,
            newRequest: request, completionHandler: completionHandler)
    }
}
