import Foundation
import Network

/// 国内云盘私有接口直连：阿里云盘 / 百度网盘 / 夸克 / 115 / 天翼云盘。
/// 用用户自己填的 refresh_token（阿里）或 Cookie（其余四家），只存
/// Keychain、不进日志。接口为各家网页端私有接口，可能随时失效或触发
/// 账号风控，界面添加时已写明。协议知识参考公开资料，代码自写。
public enum NativeCloudProvider: String, Sendable, CaseIterable {
    case aliyun, baidu, quark, pan115, cloud189

    public init?(presetID: String) {
        switch presetID {
        case "aliyun-direct": self = .aliyun
        case "baidu-direct": self = .baidu
        case "quark-direct": self = .quark
        case "pan115-direct": self = .pan115
        case "cloud189-direct": self = .cloud189
        default: return nil
        }
    }

    /// 根目录 id（list(path: "") 时用）。
    var rootID: String {
        switch self {
        case .aliyun: return "root"
        case .baidu: return "/"
        case .quark: return "0"
        case .pan115: return "0"
        case .cloud189: return "-11"
        }
    }
}

/// 直连歌曲在 Track.sourceTrackID 里的编码：文件 id + 父目录 + 文件名
/// （+ 附加 id 如 115 pickcode），封面/歌词靠父目录找同名文件。
public struct NativeCloudRef: Codable, Equatable, Sendable {
    public var fileID: String
    public var parentID: String
    public var name: String
    public var extraID: String?

    var encoded: String {
        let data = (try? JSONEncoder().encode(self)) ?? Data()
        return data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func decode(_ text: String) -> NativeCloudRef? {
        var base64 = text.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        guard let data = Data(base64Encoded: base64) else { return nil }
        return try? JSONDecoder().decode(NativeCloudRef.self, from: data)
    }
}

public actor NativeCloudMusicSource: CloudMusicSource {
    public nonisolated let id: String
    private let provider: NativeCloudProvider
    /// 阿里是 refresh_token，其余是整段 Cookie。只在内存与 Keychain。
    private var credential: String
    /// 阿里 token 轮换后回调 App 层写回 Keychain。
    private let onCredentialRotated: (@Sendable (String) async -> Void)?
    private var accessToken: String?
    private var driveID: String?
    /// 阿里 access_token 过期时间（接口 expires_in，留 60 秒余量）。
    private var accessTokenExpiry: Date?
    /// 阿里 token 刷新单飞：并发请求共用同一次刷新，不互相轮换失效。
    private var tokenRefreshTask: Task<(token: String, driveID: String), Error>?
    private var listingCache: [String: [WebDAVEntry]] = [:]
    /// 分页到上限仍有下一页的目录（截断结果不进缓存、不覆盖完整索引）。
    private var truncatedListings: Set<String> = []
    private var indexTracks: [Track] = []
    /// 天翼会话绑登录 IP，登录走 IPv4 还是 IPv6 随网络变（5G 与
    /// Wi-Fi 不一样），记住上次接口通的 IP 版本，下次先走它。
    private var preferred189IsV6: Bool?

    private static let browserUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
        + "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0 Safari/537.36"
    /// 夸克下载按 UA 限大小，桌面客户端 UA 不限（公开资料）。
    private static let quarkUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) "
        + "AppleWebKit/537.36 (KHTML, like Gecko) quark-cloud-drive/2.5.20 "
        + "Chrome/100.0.4896.160 Electron/18.3.5.4 Safari/537.36 Channel/pckk_other_ch"

    public init(provider: NativeCloudProvider, credential: String, sourceID: String,
                onCredentialRotated: (@Sendable (String) async -> Void)? = nil) {
        self.provider = provider
        // 手动粘贴可能带 "Cookie:" 前缀/换行，非法头字符会让服务器回 400。
        var cleaned = credential.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.lowercased().hasPrefix("cookie:") {
            cleaned = String(cleaned.dropFirst("cookie:".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        self.credential = cleaned
            .components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = sourceID
        self.onCredentialRotated = onCredentialRotated
    }

    /// 当前凭证（阿里轮换后的 refresh_token 在这里）。添加流程 ping 后
    /// 保存这个值，不能用用户原始输入覆盖已轮换的 token。
    public func currentCredential() -> String { credential }

    // MARK: - CloudMusicSource / MusicSource

    public func ping() async throws { _ = try await list(path: "") }

    public func search(_ query: String) async throws -> [Track] {
        WebDAVMusicSource.filterIndex(indexTracks, query: query)
    }

    public func setIndex(_ tracks: [Track]) { indexTracks = tracks }

    public func scan(roots: [String]) async -> CloudScanResult {
        let normalized = CloudAccount.normalizedNativeRoots(roots)
        var found: [Track] = []
        var seen = Set<String>()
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
                if truncatedListings.contains(path.isEmpty ? provider.rootID : path) {
                    depthTruncated = true
                }
                for entry in entries {
                    if entry.isDirectory {
                        if depth < 8 { queue.append((entry.path, depth + 1)) }
                        else { depthTruncated = true }
                    } else if WebDAVMusicSource.isAudio(entry.name),
                              seen.insert(entry.path).inserted {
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

    public func track(for entry: WebDAVEntry) -> Track {
        let base = (entry.name as NSString).deletingPathExtension
        let parsed = FilenameTrackParser.parse(base, fallbackArtist: "云盘")
        let artist = parsed.artist
        let title = parsed.title
        let ref = NativeCloudRef(fileID: entry.path,
                                 parentID: entry.parentID ?? provider.rootID,
                                 name: entry.name, extraID: entry.extraID)
        return Track(sourceID: id, sourceTrackID: ref.encoded,
                     title: title, artist: artist)
    }

    public func streamURL(for track: Track) async throws -> URL {
        guard track.sourceID == id,
              let ref = NativeCloudRef.decode(track.sourceTrackID) else {
            throw MusicSourceError.unsupportedTrack
        }
        return try await downloadURL(ref: ref)
    }

    public func streamHeaders(for track: Track) async -> [String: String] {
        playbackHeaders()
    }

    public func downloadData(for track: Track) async throws -> Data {
        let url = try await streamURL(for: track)
        var req = URLRequest(url: url)
        req.timeoutInterval = 60
        for (key, value) in playbackHeaders() {
            req.setValue(value, forHTTPHeaderField: key)
        }
        let (data, response) = try await SecureURLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw MusicSourceError.malformedResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw MusicSourceError.forHTTPStatus(http.statusCode)
        }
        return data
    }

    public func downloadFile(for track: Track, to destination: URL) async throws -> String? {
        let url = try await streamURL(for: track)
        var req = URLRequest(url: url)
        req.timeoutInterval = 120
        for (key, value) in playbackHeaders() {
            req.setValue(value, forHTTPHeaderField: key)
        }
        return try await downloadToFile(req, to: destination)
    }

    public func lyrics(for track: Track) async -> Lyrics? {
        guard let ref = NativeCloudRef.decode(track.sourceTrackID),
              let sibling = await siblingEntry(ref: ref, extensions: ["lrc"]),
              let data = try? await fileData(entry: sibling),
              let text = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .utf16) else { return nil }
        return Lyrics.parseSyncedOrPlain(text)
    }

    public func coverData(for track: Track) async -> Data? {
        guard let ref = NativeCloudRef.decode(track.sourceTrackID) else { return nil }
        if let sibling = await siblingEntry(
            ref: ref, extensions: ["jpg", "jpeg", "png", "webp"]),
           let data = try? await fileData(entry: sibling), data.count > 100 {
            return data
        }
        // 同目录 cover/folder 图
        guard let entries = try? await list(path: ref.parentID) else { return nil }
        let names: Set<String> = ["cover.jpg", "cover.png", "folder.jpg",
                                  "folder.png", "front.jpg"]
        guard let entry = entries.first(where: {
            !$0.isDirectory && names.contains($0.name.lowercased())
        }), let data = try? await fileData(entry: entry), data.count > 100 else {
            return nil
        }
        return data
    }

    private func siblingEntry(ref: NativeCloudRef,
                              extensions: [String]) async -> WebDAVEntry? {
        let stem = (ref.name as NSString).deletingPathExtension.lowercased()
        guard let entries = try? await list(path: ref.parentID) else { return nil }
        return entries.first {
            !$0.isDirectory
                && (($0.name as NSString).deletingPathExtension).lowercased() == stem
                && extensions.contains(($0.name as NSString).pathExtension.lowercased())
        }
    }

    private func fileData(entry: WebDAVEntry) async throws -> Data {
        let ref = NativeCloudRef(fileID: entry.path,
                                 parentID: entry.parentID ?? provider.rootID,
                                 name: entry.name, extraID: entry.extraID)
        let url = try await downloadURL(ref: ref)
        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        for (key, value) in playbackHeaders() {
            req.setValue(value, forHTTPHeaderField: key)
        }
        let (data, response) = try await SecureURLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw MusicSourceError.malformedResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw MusicSourceError.forHTTPStatus(http.statusCode)
        }
        return data
    }

    // MARK: - 目录列表

    public func list(path: String) async throws -> [WebDAVEntry] {
        let key = path.isEmpty ? provider.rootID : path
        if let cached = listingCache[key] { return cached }
        truncatedListings.remove(key)
        let entries: [WebDAVEntry]
        switch provider {
        case .aliyun: entries = try await aliyunList(parentID: key)
        case .baidu: entries = try await baiduList(dir: key)
        case .quark: entries = try await quarkList(parentID: key)
        case .pan115: entries = try await pan115List(parentID: key)
        case .cloud189: entries = try await cloud189List(folderID: key)
        }
        let sorted = entries.sorted {
            ($0.isDirectory ? 0 : 1, $0.name.lowercased())
                < ($1.isDirectory ? 0 : 1, $1.name.lowercased())
        }
        if !truncatedListings.contains(key) { listingCache[key] = sorted }
        return sorted
    }

    private func refresh(path: String) async throws -> [WebDAVEntry] {
        listingCache[path.isEmpty ? provider.rootID : path] = nil
        return try await list(path: path)
    }

    // MARK: - 阿里云盘（refresh_token）

    private func aliyunToken() async throws -> (token: String, driveID: String) {
        if let accessToken, let driveID,
           let expiry = accessTokenExpiry, expiry > Date() {
            return (accessToken, driveID)
        }
        if let tokenRefreshTask {
            return try await tokenRefreshTask.value
        }
        let task = Task { [self] in
            try await self.refreshAliyunToken()
        }
        tokenRefreshTask = task
        defer { tokenRefreshTask = nil }
        return try await task.value
    }

    private func refreshAliyunToken() async throws -> (token: String, driveID: String) {
        // 单飞任务排队期间可能已有刷新完成。
        if let accessToken, let driveID,
           let expiry = accessTokenExpiry, expiry > Date() {
            return (accessToken, driveID)
        }
        let json = try await postJSON(
            "https://auth.aliyundrive.com/v2/account/token",
            body: ["refresh_token": credential, "grant_type": "refresh_token"],
            headers: ["Referer": "https://www.aliyundrive.com/"])
        guard let token = json["access_token"] as? String,
              let drive = json["default_drive_id"] as? String else {
            throw MusicSourceError.unauthorized
        }
        accessToken = token
        driveID = drive
        let expiresIn = Self.int64(json["expires_in"]) ?? 7200
        accessTokenExpiry = Date().addingTimeInterval(
            max(60, TimeInterval(expiresIn) - 60))
        // refresh_token 每次轮换，必须把新的写回 Keychain，否则下次失效。
        if let rotated = json["refresh_token"] as? String, rotated != credential {
            credential = rotated
            await onCredentialRotated?(rotated)
        }
        return (token, drive)
    }

    /// 阿里接口 401：清掉缓存 token 刷新后重试一次。
    private func aliyunAuthorized<T>(
        _ operation: (String, String) async throws -> T
    ) async throws -> T {
        let (token, drive) = try await aliyunToken()
        do {
            return try await operation(token, drive)
        } catch MusicSourceError.unauthorized {
            accessToken = nil
            accessTokenExpiry = nil
            let (freshToken, freshDrive) = try await aliyunToken()
            return try await operation(freshToken, freshDrive)
        }
    }

    private func aliyunList(parentID: String) async throws -> [WebDAVEntry] {
        try await aliyunAuthorized { token, drive in
            try await self.aliyunListPage(parentID: parentID, token: token, drive: drive)
        }
    }

    private func aliyunListPage(parentID: String, token: String,
                                drive: String) async throws -> [WebDAVEntry] {
        var entries: [WebDAVEntry] = []
        var marker = ""
        for _ in 0..<20 {
            var body: [String: Any] = [
                "drive_id": drive, "parent_file_id": parentID, "limit": 100,
                "order_by": "name", "order_direction": "ASC"
            ]
            if !marker.isEmpty { body["marker"] = marker }
            let json = try await postJSON(
                "https://api.aliyundrive.com/adrive/v3/file/list", body: body,
                headers: ["Authorization": "Bearer \(token)",
                          "Referer": "https://www.aliyundrive.com/"])
            for item in json["items"] as? [[String: Any]] ?? [] {
                guard let fileID = item["file_id"] as? String,
                      let name = item["name"] as? String else { continue }
                entries.append(WebDAVEntry(
                    path: fileID, name: name,
                    isDirectory: (item["type"] as? String) == "folder",
                    size: Self.int64(item["size"]), parentID: parentID))
            }
            marker = json["next_marker"] as? String ?? ""
            if marker.isEmpty { break }
        }
        if !marker.isEmpty { truncatedListings.insert(parentID) }
        return entries
    }

    private func aliyunDownloadURL(fileID: String) async throws -> URL {
        try await aliyunAuthorized { token, drive in
            try await self.aliyunDownloadURL(fileID: fileID, token: token, drive: drive)
        }
    }

    private func aliyunDownloadURL(fileID: String, token: String,
                                   drive: String) async throws -> URL {
        let json = try await postJSON(
            "https://api.aliyundrive.com/v2/file/get_download_url",
            body: ["drive_id": drive, "file_id": fileID],
            headers: ["Authorization": "Bearer \(token)",
                      "Referer": "https://www.aliyundrive.com/"])
        guard let text = json["url"] as? String, let url = URL(string: text) else {
            throw MusicSourceError.serverUnavailable
        }
        return url
    }

    // MARK: - 百度网盘（Cookie）

    private func baiduList(dir: String) async throws -> [WebDAVEntry] {
        var entries: [WebDAVEntry] = []
        var start = 0
        for _ in 0..<10 {
            var components = URLComponents(
                string: "https://pan.baidu.com/rest/2.0/xpan/file")!
            components.queryItems = [
                URLQueryItem(name: "method", value: "list"),
                URLQueryItem(name: "dir", value: dir),
                URLQueryItem(name: "order", value: "name"),
                URLQueryItem(name: "desc", value: "0"),
                URLQueryItem(name: "start", value: "\(start)"),
                URLQueryItem(name: "limit", value: "1000"),
                URLQueryItem(name: "web", value: "1"),
                URLQueryItem(name: "channel", value: "chunlei"),
                URLQueryItem(name: "clienttype", value: "0"),
                URLQueryItem(name: "app_id", value: "250528")
            ]
            let json = try await getJSON(components.url!, headers: cookieHeaders(
                referer: "https://pan.baidu.com/disk/main"))
            try Self.checkBaidu(json)
            let list = json["list"] as? [[String: Any]] ?? []
            for item in list {
                guard let name = item["server_filename"] as? String else { continue }
                let isDir = Self.int64(item["isdir"]) == 1
                let path = item["path"] as? String ?? ""
                entries.append(WebDAVEntry(
                    path: isDir ? path : Self.string(item["fs_id"]) ?? path,
                    name: name, isDirectory: isDir,
                    size: Self.int64(item["size"]), parentID: dir))
            }
            if list.count < 1000 { break }
            start += list.count
            if start >= 10000 { truncatedListings.insert(dir) }
        }
        return entries
    }

    private func baiduDownloadURL(fsID: String) async throws -> URL {
        var components = URLComponents(
            string: "https://pan.baidu.com/rest/2.0/xpan/multimedia")!
        components.queryItems = [
            URLQueryItem(name: "method", value: "filemetas"),
            URLQueryItem(name: "fsids", value: "[\(fsID)]"),
            URLQueryItem(name: "dlink", value: "1"),
            URLQueryItem(name: "web", value: "1"),
            URLQueryItem(name: "app_id", value: "250528")
        ]
        let json = try await getJSON(components.url!, headers: cookieHeaders(
            referer: "https://pan.baidu.com/disk/main"))
        try Self.checkBaidu(json)
        guard let first = (json["list"] as? [[String: Any]])?.first,
              let text = first["dlink"] as? String,
              let url = URL(string: text) else {
            throw MusicSourceError.serverUnavailable
        }
        return url
    }

    private static func checkBaidu(_ json: [String: Any]) throws {
        let errno = int64(json["errno"]) ?? 0
        if errno == 0 { return }
        if errno == -6 || errno == 111 { throw MusicSourceError.unauthorized }
        throw MusicSourceError.providerError(
            code: Int(errno), message: "百度网盘接口报错（errno \(errno)），Cookie 可能失效")
    }

    // MARK: - 夸克网盘（Cookie）

    private func quarkList(parentID: String) async throws -> [WebDAVEntry] {
        var entries: [WebDAVEntry] = []
        var page = 1
        for _ in 0..<20 {
            var components = URLComponents(
                string: "https://drive-pc.quark.cn/1/clouddrive/file/sort")!
            components.queryItems = [
                URLQueryItem(name: "pr", value: "ucpro"),
                URLQueryItem(name: "fr", value: "pc"),
                URLQueryItem(name: "pdir_fid", value: parentID),
                URLQueryItem(name: "_page", value: "\(page)"),
                URLQueryItem(name: "_size", value: "100"),
                URLQueryItem(name: "uc_param_str", value: ""),
                URLQueryItem(name: "_fetch_total", value: "1"),
                URLQueryItem(name: "_fetch_sub_dirs", value: "0"),
                URLQueryItem(name: "_sort", value: "file_type:asc,updated_at:desc")
            ]
            let json = try await getJSON(components.url!, headers: cookieHeaders(
                referer: "https://pan.quark.cn/", userAgent: Self.quarkUA))
            try Self.checkQuark(json)
            let list = (json["data"] as? [String: Any])?["list"]
                as? [[String: Any]] ?? []
            for item in list {
                guard let fid = item["fid"] as? String,
                      let name = item["file_name"] as? String else { continue }
                entries.append(WebDAVEntry(
                    path: fid, name: name,
                    isDirectory: (item["dir"] as? Bool) == true,
                    size: Self.int64(item["size"]), parentID: parentID))
            }
            if list.count < 100 { break }
            page += 1
            if page > 20 { truncatedListings.insert(parentID) }
        }
        return entries
    }

    private func quarkDownloadURL(fid: String) async throws -> URL {
        var components = URLComponents(
            string: "https://drive-pc.quark.cn/1/clouddrive/file/download")!
        components.queryItems = [
            URLQueryItem(name: "pr", value: "ucpro"),
            URLQueryItem(name: "fr", value: "pc")
        ]
        let json = try await postJSON(
            components.url!.absoluteString, body: ["fids": [fid]],
            headers: cookieHeaders(referer: "https://pan.quark.cn/",
                                   userAgent: Self.quarkUA))
        try Self.checkQuark(json)
        guard let first = (json["data"] as? [[String: Any]])?.first,
              let text = first["download_url"] as? String,
              let url = URL(string: text) else {
            throw MusicSourceError.serverUnavailable
        }
        return url
    }

    private static func checkQuark(_ json: [String: Any]) throws {
        let code = int64(json["code"]) ?? 0
        if code == 0 { return }
        if code == 401 || code == 40001 { throw MusicSourceError.unauthorized }
        let message = json["message"] as? String ?? "夸克接口报错"
        throw MusicSourceError.providerError(code: Int(code), message: message)
    }

    // MARK: - 115 网盘（Cookie）

    private func pan115List(parentID: String) async throws -> [WebDAVEntry] {
        var entries: [WebDAVEntry] = []
        var offset = 0
        for _ in 0..<10 {
            var components = URLComponents(string: "https://webapi.115.com/files")!
            components.queryItems = [
                URLQueryItem(name: "aid", value: "1"),
                URLQueryItem(name: "cid", value: parentID),
                URLQueryItem(name: "o", value: "user_ptime"),
                URLQueryItem(name: "asc", value: "1"),
                URLQueryItem(name: "offset", value: "\(offset)"),
                URLQueryItem(name: "limit", value: "1150"),
                URLQueryItem(name: "show_dir", value: "1"),
                URLQueryItem(name: "snap", value: "0"),
                URLQueryItem(name: "natsort", value: "1"),
                URLQueryItem(name: "format", value: "json")
            ]
            let json = try await getJSON(components.url!, headers: cookieHeaders(
                referer: "https://115.com/"))
            if (json["state"] as? Bool) == false {
                throw MusicSourceError.unauthorized
            }
            let list = json["data"] as? [[String: Any]] ?? []
            for item in list {
                guard let name = item["n"] as? String else { continue }
                let fid = Self.string(item["fid"]) ?? ""
                let cid = Self.string(item["cid"]) ?? ""
                // 115 列表里文件夹没有 fid，用 cid 当目录 id；文件 fid + pc 下载。
                if fid.isEmpty {
                    entries.append(WebDAVEntry(
                        path: cid, name: name, isDirectory: true,
                        parentID: parentID))
                } else {
                    entries.append(WebDAVEntry(
                        path: fid, name: name, isDirectory: false,
                        size: Self.int64(item["s"]), parentID: parentID,
                        extraID: item["pc"] as? String))
                }
            }
            if list.count < 1150 { break }
            offset += list.count
            if offset >= 11500 { truncatedListings.insert(parentID) }
        }
        return entries
    }

    private func pan115DownloadURL(ref: NativeCloudRef) async throws -> URL {
        guard let pickCode = ref.extraID, !pickCode.isEmpty else {
            throw MusicSourceError.serverUnavailable
        }
        var components = URLComponents(
            string: "https://webapi.115.com/files/download")!
        components.queryItems = [URLQueryItem(name: "pickcode", value: pickCode)]
        let json = try await getJSON(components.url!, headers: cookieHeaders(
            referer: "https://115.com/"))
        if (json["state"] as? Bool) == false {
            throw MusicSourceError.unauthorized
        }
        let data = json["data"] as? [String: Any] ?? [:]
        guard let text = data["url"] as? String, let url = URL(string: text) else {
            throw MusicSourceError.serverUnavailable
        }
        return url
    }

    // MARK: - 天翼云盘（Cookie）

    private func cloud189List(folderID: String) async throws -> [WebDAVEntry] {
        var entries: [WebDAVEntry] = []
        var page = 1
        for _ in 0..<100 {
            var components = URLComponents(
                string: "https://cloud.189.cn/api/open/file/listFiles.action")!
            components.queryItems = [
                URLQueryItem(name: "folderId", value: folderID),
                URLQueryItem(name: "pageNum", value: "\(page)"),
                // 网页版原参数：pageSize 上限 60、orderBy 只认
                // lastOpTime 等枚举，写 1000/filename 服务器回 HTTP 400。
                URLQueryItem(name: "pageSize", value: "60"),
                URLQueryItem(name: "mediaType", value: "0"),
                URLQueryItem(name: "iconOption", value: "5"),
                URLQueryItem(name: "orderBy", value: "lastOpTime"),
                URLQueryItem(name: "descending", value: "true"),
                URLQueryItem(name: "noCache",
                             value: "\(Double.random(in: 0..<1))")
            ]
            let json = try await cloud189JSON(components.url!)
            let ao = json["fileListAO"] as? [String: Any] ?? [:]
            let folders = ao["folderList"] as? [[String: Any]] ?? []
            let files = ao["fileList"] as? [[String: Any]] ?? []
            for item in folders {
                guard let name = item["name"] as? String,
                      let fid = Self.string(item["id"]) else { continue }
                entries.append(WebDAVEntry(
                    path: fid, name: name, isDirectory: true, parentID: folderID))
            }
            for item in files {
                guard let name = item["name"] as? String,
                      let fid = Self.string(item["id"]) else { continue }
                entries.append(WebDAVEntry(
                    path: fid, name: name, isDirectory: false,
                    size: Self.int64(item["size"]), parentID: folderID))
            }
            if folders.count + files.count < 60 { break }
            page += 1
            if page > 100 { truncatedListings.insert(folderID) }
        }
        return entries
    }

    private func cloud189DownloadURL(fileID: String) async throws -> URL {
        var components = URLComponents(
            string: "https://cloud.189.cn/api/open/file/getFileDownloadUrl.action")!
        components.queryItems = [
            URLQueryItem(name: "fileId", value: fileID),
            URLQueryItem(name: "dt", value: "1"),
            URLQueryItem(name: "flag", value: "1"),
            URLQueryItem(name: "noCache",
                         value: "\(Double.random(in: 0..<1))")
        ]
        let json = try await cloud189JSON(components.url!)
        guard var text = json["fileDownloadUrl"] as? String else {
            throw MusicSourceError.serverUnavailable
        }
        if text.hasPrefix("http://") {
            text = "https://" + text.dropFirst("http://".count)
        }
        guard let url = URL(string: text) else {
            throw MusicSourceError.serverUnavailable
        }
        return url
    }

    /// 天翼桌面接口只认 COOKIE_LOGIN_USER（公开实现同款，只带这一项
    /// 就够）。整段 Cookie 拍平发送会带上 H5/跟踪 Cookie，接口回
    /// HTTP 400 InvalidSessionKey（cookieUserSession is null，已实测
    /// 无此 Cookie 时的返回）。手动粘贴整段时也只抽这一项。
    private func cloud189CookiePair() -> String {
        for pair in credential.split(separator: ";") {
            let text = pair.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("COOKIE_LOGIN_USER=") { return text }
        }
        return credential
    }

    private func cloud189Headers() -> [String: String] {
        ["Cookie": cloud189CookiePair(), "Referer": "https://cloud.189.cn/",
         "User-Agent": Self.browserUA,
         "Accept": "application/json;charset=UTF-8"]
    }

    /// IP 对不上时的哨兵错误码，界面层据此原样显示人话文案。
    public static let cloud189IPMismatchCode = 189_038
    static let cloud189IPMismatchMessage =
        "天翼云盘登录和当前网络对不上。已按 IPv4、IPv6 都试过并自动"
        + "刷新登录还是不行，换个网络（Wi-Fi/流量切换）再试，或删掉"
        + "这个云盘重新在 App 内登录一次"

    private static func is189IPMismatch(_ error: Error) -> Bool {
        if case let MusicSourceError.providerError(code, _) = error {
            return code == cloud189IPMismatchCode
        }
        return false
    }

    /// 天翼会话绑登录时的 IP。登录（WKWebView）走 IPv4 还是 IPv6
    /// 随网络变：5G 上实测绑 IPv4、接口走 IPv6 被回 check ip；
    /// Wi-Fi 上登录可能绑 IPv6，只钉 IPv4（build38）照样对不上。
    /// 所以接口两个 IP 版本都试：先上次通的，再另一个；都对不上
    /// 就在两个版本上各刷一次桌面门户会话（让服务器按当前出口
    /// 重绑）再试；最后退普通请求。还不行报人话，不抛 IP 原文。
    private func cloud189JSON(_ url: URL) async throws -> [String: Any] {
        var versions: [Bool] = [false, true]  // false=IPv4, true=IPv6
        if let preferred = preferred189IsV6 {
            versions = [preferred, !preferred]
        }
        var lastError: Error?
        for version in versions {
            do {
                let json = try await cloud189JSONOnce(url, version: version)
                preferred189IsV6 = version
                return json
            } catch let error where Self.is189IPMismatch(error) {
                lastError = error
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as MusicSourceError
                where error != .malformedResponse {
                // 非 IP 类接口错误换 IP 版本也没用，直接报。
                throw error
            } catch {
                // 该 IP 版本路由不可用（纯 IPv6/纯 IPv4 网络），
                // 记下继续试另一个版本。
                lastError = error
            }
        }
        // 两个版本都对不上：各刷一次门户会话再试（刷新本身也按
        // 对应版本出口，服务器才可能把会话重绑到这个出口）。
        for version in versions {
            try? await refresh189Session(version: version)
            do {
                let json = try await cloud189JSONOnce(url, version: version)
                preferred189IsV6 = version
                return json
            } catch let error where Self.is189IPMismatch(error) {
                lastError = error
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as MusicSourceError
                where error != .malformedResponse {
                throw error
            } catch {
                lastError = error
            }
        }
        // 钉版本都走不通时退普通请求（系统自己选路，可能正好与
        // 登录同路）；它若回 check ip，sendJSON 已转人话哨兵。
        do {
            let json = try await getJSON(url, headers: cloud189Headers())
            try Self.check189(json)
            return json
        } catch let error where Self.is189IPMismatch(error) {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if let lastError, Self.is189IPMismatch(lastError) {
                throw lastError
            }
            throw error
        }
    }

    private func cloud189JSONOnce(
        _ url: URL, version isV6: Bool
    ) async throws -> [String: Any] {
        let response = try await IPv4HTTPSClient.get(
            url: url, headers: cloud189Headers(),
            version: isV6 ? .v6 : .v4)
        guard let json = try? JSONSerialization.jsonObject(
                with: response.body) as? [String: Any] else {
            throw MusicSourceError.malformedResponse
        }
        try Self.check189(json)
        return json
    }

    /// 带现有 Cookie 访问桌面门户，让服务器把会话重新绑到当前
    /// 出口；响应若下发新 COOKIE_LOGIN_USER 就更新并持久化。
    private func refresh189Session(version isV6: Bool) async throws {
        var url = URL(string: "https://cloud.189.cn/main.action")!
        for _ in 0..<3 {
            let response = try await IPv4HTTPSClient.get(
                url: url, headers: cloud189Headers(),
                version: isV6 ? .v6 : .v4)
            if let setCookies = response.headers["set-cookie"] {
                for header in setCookies {
                    let pair = header.split(separator: ";").first
                        .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
                    if pair.hasPrefix("COOKIE_LOGIN_USER="),
                       pair.count > "COOKIE_LOGIN_USER=".count,
                       pair != cloud189CookiePair() {
                        credential = pair
                        await onCredentialRotated?(pair)
                    }
                }
            }
            guard (300..<400).contains(response.status),
                  let location = response.headers["location"]?.first,
                  let next = URL(string: location, relativeTo: url)?.absoluteURL,
                  next.scheme == "https",
                  next.host == "cloud.189.cn" else { return }
            url = next
        }
    }

    private static func check189(_ json: [String: Any]) throws {
        // 错误有两种形状：res_code/res_message 与 errorCode/errorMsg
        // （InvalidSessionKey 是后者，HTTP 400 带回）。
        if let code = json["errorCode"] as? String, !code.isEmpty {
            try throw189(code: code, message: json["errorMsg"] as? String)
        }
        // res_code 网页版是数字，旧代码只认字符串会把报错当成功。
        let code = string(json["res_code"]) ?? "0"
        if code != "0" {
            try throw189(code: code, message: json["res_message"] as? String)
        }
    }

    private static func throw189(code: String, message: String?) throws {
        let text = message ?? "天翼云盘接口报错"
        if text.lowercased().contains("check ip") {
            // 原文带当前 IP 与 Cookie IP，不外抛、不进界面。
            throw MusicSourceError.providerError(
                code: cloud189IPMismatchCode,
                message: cloud189IPMismatchMessage)
        }
        if code == "InvalidSessionKey" || code.contains("Session") {
            throw MusicSourceError.unauthorized
        }
        throw MusicSourceError.providerError(code: 0, message: text)
    }

    // MARK: - 下载地址 / 播放头

    private func downloadURL(ref: NativeCloudRef) async throws -> URL {
        switch provider {
        case .aliyun: return try await aliyunDownloadURL(fileID: ref.fileID)
        case .baidu: return try await baiduDownloadURL(fsID: ref.fileID)
        case .quark: return try await quarkDownloadURL(fid: ref.fileID)
        case .pan115: return try await pan115DownloadURL(ref: ref)
        case .cloud189: return try await cloud189DownloadURL(fileID: ref.fileID)
        }
    }

    /// 直链播放要带的头。百度 dlink 认 UA，夸克 CDN 要 Cookie+客户端 UA。
    private func playbackHeaders() -> [String: String] {
        switch provider {
        case .aliyun:
            return ["Referer": "https://www.aliyundrive.com/",
                    "User-Agent": Self.browserUA]
        case .baidu:
            return ["User-Agent": "pan.baidu.com",
                    "Referer": "https://pan.baidu.com/"]
        case .quark:
            return ["Cookie": credential, "Referer": "https://pan.quark.cn/",
                    "User-Agent": Self.quarkUA]
        case .pan115:
            return ["Cookie": credential, "Referer": "https://115.com/",
                    "User-Agent": Self.browserUA]
        case .cloud189:
            return ["Referer": "https://cloud.189.cn/",
                    "User-Agent": Self.browserUA]
        }
    }

    private func cookieHeaders(referer: String,
                               userAgent: String? = nil) -> [String: String] {
        ["Cookie": credential, "Referer": referer,
         "User-Agent": userAgent ?? Self.browserUA,
         "Accept": "application/json, text/plain, */*"]
    }

    // MARK: - HTTP / JSON（不记录请求头与凭证）

    private func getJSON(_ url: URL,
                         headers: [String: String]) async throws -> [String: Any] {
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        req.httpShouldHandleCookies = false
        for (key, value) in headers { req.setValue(value, forHTTPHeaderField: key) }
        return try await sendJSON(req)
    }

    private func postJSON(_ urlText: String, body: [String: Any],
                          headers: [String: String]) async throws -> [String: Any] {
        guard let url = URL(string: urlText) else {
            throw MusicSourceError.invalidServerURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.httpShouldHandleCookies = false
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (key, value) in headers { req.setValue(value, forHTTPHeaderField: key) }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try await sendJSON(req)
    }

    private func sendJSON(_ req: URLRequest) async throws -> [String: Any] {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await SecureURLSession.shared.data(for: req)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        }
        guard let http = response as? HTTPURLResponse else {
            throw MusicSourceError.malformedResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            // 带上服务器错误信息（res_message/message），不再只报
            // HTTP 状态码；不含请求头与凭证。
            if let json = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any],
               let message = (json["res_message"] as? String)
                ?? (json["errorMsg"] as? String)
                ?? (json["message"] as? String)
                ?? (json["error"] as? String), !message.isEmpty {
                if message.lowercased().contains("check ip") {
                    // 天翼 IP 校验原文带 IP 地址，不外抛。
                    throw MusicSourceError.providerError(
                        code: Self.cloud189IPMismatchCode,
                        message: Self.cloud189IPMismatchMessage)
                }
                throw MusicSourceError.providerError(
                    code: http.statusCode,
                    message: "请求失败（HTTP \(http.statusCode)）：\(message)")
            }
            throw MusicSourceError.forHTTPStatus(http.statusCode)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any] else {
            throw MusicSourceError.malformedResponse
        }
        return json
    }

    static func int64(_ value: Any?) -> Int64? {
        if let number = value as? NSNumber { return number.int64Value }
        if let text = value as? String { return Int64(text) }
        return nil
    }

    static func string(_ value: Any?) -> String? {
        if let text = value as? String { return text }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }
}

/// 钉 IP 版本的极简 HTTPS GET（只给天翼接口用，见 cloud189JSON）。
/// NWConnection 用域名建连（TLS SNI/证书校验按域名），协议栈 IP
/// 版本按参数钉死 IPv4 或 IPv6。只解析状态行/头/Content-Length/chunked，
/// Accept-Encoding: identity 避免 gzip。不记录请求头与凭证。
enum IPv4HTTPSClient {
    struct Response {
        var status: Int
        var headers: [String: [String]]
        var body: Data
    }

    enum ClientError: Error { case badURL, transport, badResponse }

    static func get(url: URL, headers: [String: String],
                    version: NWProtocolIP.Options.Version = .v4,
                    timeout: TimeInterval = 20) async throws -> Response {
        guard url.scheme == "https", let host = url.host else {
            throw ClientError.badURL
        }
        let parameters = NWParameters(
            tls: NWProtocolTLS.Options(), tcp: NWProtocolTCP.Options())
        if let ip = parameters.defaultProtocolStack.internetProtocol
            as? NWProtocolIP.Options {
            ip.version = version
        }
        let connection = NWConnection(
            host: NWEndpoint.Host(host), port: 443, using: parameters)
        let queue = DispatchQueue(label: "echonest.ipv4https")
        var path = url.path.isEmpty ? "/" : url.path
        if let query = url.query, !query.isEmpty { path += "?" + query }
        var request = "GET \(path) HTTP/1.1\r\nHost: \(host)\r\n"
        for (key, value) in headers { request += "\(key): \(value)\r\n" }
        request += "Accept-Encoding: identity\r\nConnection: close\r\n\r\n"

        let raw: Data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let box = ResumeBox(continuation)
                let timer = DispatchWorkItem {
                    connection.cancel()
                    box.resume(throwing: ClientError.transport)
                }
                queue.asyncAfter(deadline: .now() + timeout, execute: timer)
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        connection.send(
                            content: Data(request.utf8),
                            completion: .contentProcessed { error in
                                if error != nil {
                                    timer.cancel()
                                    connection.cancel()
                                    box.resume(throwing: ClientError.transport)
                                    return
                                }
                                receive(connection: connection, queue: queue,
                                        buffer: Data()) { result in
                                    timer.cancel()
                                    connection.cancel()
                                    box.resume(with: result)
                                }
                            })
                    case .failed, .cancelled:
                        timer.cancel()
                        box.resume(throwing: ClientError.transport)
                    default:
                        break
                    }
                }
                connection.start(queue: queue)
            }
        } onCancel: {
            connection.cancel()
        }
        return try parse(raw)
    }

    private static func receive(connection: NWConnection,
                                queue: DispatchQueue, buffer: Data,
                                done: @escaping (Result<Data, Error>) -> Void) {
        connection.receive(minimumIncompleteLength: 1,
                           maximumLength: 64 * 1024) { data, _, isComplete, error in
            var next = buffer
            if let data { next.append(data) }
            if let parsed = try? parse(next), isBodyComplete(parsed, raw: next) {
                done(.success(next))
                return
            }
            if error != nil {
                done(next.isEmpty ? .failure(ClientError.transport)
                                  : .success(next))
                return
            }
            if isComplete {
                done(.success(next))
                return
            }
            receive(connection: connection, queue: queue, buffer: next,
                    done: done)
        }
    }

    private static func isBodyComplete(_ response: Response,
                                       raw: Data) -> Bool {
        guard let split = headerSplit(raw) else { return false }
        let bodyBytes = raw.count - split
        if let length = response.headers["content-length"]?.first
            .flatMap({ Int($0) }) {
            return bodyBytes >= length
        }
        if response.headers["transfer-encoding"]?.first?
            .lowercased().contains("chunked") == true {
            return decodeChunked(Data(raw.dropFirst(split))) != nil
        }
        return false
    }

    private static func headerSplit(_ raw: Data) -> Int? {
        let marker = Data("\r\n\r\n".utf8)
        guard let range = raw.range(of: marker) else { return nil }
        return range.upperBound - raw.startIndex
    }

    private static func parse(_ raw: Data) throws -> Response {
        guard let split = headerSplit(raw),
              let head = String(data: raw.prefix(split), encoding: .utf8)
        else { throw ClientError.badResponse }
        let lines = head.components(separatedBy: "\r\n")
        guard let statusLine = lines.first,
              let status = statusLine.split(separator: " ")
                .dropFirst().first.flatMap({ Int($0) })
        else { throw ClientError.badResponse }
        var headers: [String: [String]] = [:]
        for line in lines.dropFirst() where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].lowercased()
                .trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...]
                .trimmingCharacters(in: .whitespaces)
            headers[key, default: []].append(value)
        }
        var body = Data(raw.dropFirst(split))
        if headers["transfer-encoding"]?.first?
            .lowercased().contains("chunked") == true {
            guard let decoded = decodeChunked(body) else {
                throw ClientError.badResponse
            }
            body = decoded
        } else if let length = headers["content-length"]?.first
            .flatMap({ Int($0) }), body.count > length {
            body = body.prefix(length)
        }
        return Response(status: status, headers: headers, body: body)
    }

    /// 分块解码；数据不完整返回 nil（接收循环据此继续等）。
    private static func decodeChunked(_ data: Data) -> Data? {
        var result = Data()
        var offset = data.startIndex
        while true {
            guard let lineEnd = data.range(
                    of: Data("\r\n".utf8),
                    in: offset..<data.endIndex)?.lowerBound,
                  let sizeText = String(
                    data: data[offset..<lineEnd], encoding: .utf8),
                  let size = Int(
                    sizeText.split(separator: ";").first?
                        .trimmingCharacters(in: .whitespaces) ?? "",
                    radix: 16)
            else { return nil }
            let chunkStart = lineEnd + 2
            if size == 0 { return result }
            guard chunkStart + size + 2 <= data.endIndex else { return nil }
            result.append(data[chunkStart..<(chunkStart + size)])
            offset = chunkStart + size + 2
        }
    }

    private final class ResumeBox: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Data, Error>?

        init(_ continuation: CheckedContinuation<Data, Error>) {
            self.continuation = continuation
        }

        func resume(with result: Result<Data, Error>) {
            lock.lock()
            let pending = continuation
            continuation = nil
            lock.unlock()
            pending?.resume(with: result)
        }

        func resume(throwing error: Error) {
            resume(with: .failure(error))
        }
    }
}
