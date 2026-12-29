import Foundation

/// 国内云盘私有接口直连：阿里云盘 / 百度网盘 / 夸克 / 115 / 光鸭 / 123。
/// 用用户自己填的 refresh_token（阿里）或 Cookie（其余三家），只存
/// Keychain、不进日志。接口为各家网页端私有接口，可能随时失效或触发
/// 账号风控，界面添加时已写明。协议知识参考公开资料，代码自写。
public enum NativeCloudProvider: String, Sendable, CaseIterable {
    case aliyun, baidu, quark, pan115, guangya, pan123

    public init?(presetID: String) {
        switch presetID {
        case "aliyun-direct": self = .aliyun
        case "baidu-direct": self = .baidu
        case "quark-direct": self = .quark
        case "pan115-direct": self = .pan115
        case "guangya-direct": self = .guangya
        case "pan123-direct": self = .pan123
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
        case .guangya: return ""
        case .pan123: return "0"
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
        // 光鸭/123 凭证用换行编码多段（access+refresh / 账号+密码），
        // 不能拼成空格；Cookie 类才拼。
        if provider == .guangya || provider == .pan123 {
            self.credential = cleaned
        } else {
            self.credential = cleaned
                .components(separatedBy: .newlines).joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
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
        do {
            return try await downloadURL(ref: ref)
        } catch let error as MusicSourceError
            where error == .unauthorized || error == .serverUnavailable {
            // token 过期/直链失效：刷新凭证后重新取一次新鲜直链。
            await refreshCredentials()
            return try await downloadURL(ref: try await refreshedRef(ref))
        }
    }

    /// 凭证刷新：阿里清 access_token 强制用 refresh_token 轮换；
    /// 光鸭用 refresh_token 换新 access；123 清 token 重新登录；
    /// Cookie 类（百度/夸克/115）无刷新通道，只清目录缓存，
    /// 下次取直链走最新列表（115 的 pickcode 会随之更新）。
    public func refreshCredentials() async {
        listingCache.removeAll()
        switch provider {
        case .aliyun:
            accessToken = nil
            accessTokenExpiry = nil
            _ = try? await aliyunToken()
        case .guangya:
            let tokens = guangyaTokens()
            if let refresh = tokens.refresh, !refresh.isEmpty {
                _ = try? await guangyaRefresh(refreshToken: refresh)
            }
        case .pan123:
            pan123Token = nil
            _ = try? await pan123Authenticate()
        case .baidu, .quark, .pan115:
            break
        }
    }

    /// 115 的 pickcode 会过期：重新列父目录拿最新 pickcode。
    /// 其余云盘 fileID 稳定，原样返回。
    private func refreshedRef(_ ref: NativeCloudRef) async throws -> NativeCloudRef {
        guard provider == .pan115 else { return ref }
        let entries = try await refresh(path: ref.parentID)
        guard let entry = entries.first(where: { $0.path == ref.fileID }),
              let pickCode = entry.extraID, !pickCode.isEmpty else {
            return ref
        }
        return NativeCloudRef(fileID: ref.fileID, parentID: ref.parentID,
                              name: ref.name, extraID: pickCode)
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
        case .guangya: entries = try await guangyaList(parentID: key)
        case .pan123: entries = try await pan123List(parentID: key)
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

    // MARK: - 光鸭云盘（access_token / refresh_token）

    /// 凭证格式：access_token，或 access_token + 换行 + refresh_token。
    private func guangyaTokens() -> (access: String, refresh: String?) {
        let parts = credential.split(separator: "\n", maxSplits: 1)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        return (parts.first ?? credential, parts.count > 1 ? parts[1] : nil)
    }

    private func guangyaCall(_ path: String, body: [String: Any],
                             retried: Bool = false) async throws -> [String: Any] {
        let tokens = guangyaTokens()
        let json = try await postJSON(
            "https://api.guangyapan.com" + path, body: body,
            headers: ["Authorization": "Bearer \(tokens.access)",
                      "Referer": "https://www.guangyapan.com/",
                      "User-Agent": Self.browserUA,
                      "Accept": "application/json, text/plain, */*"])
        let code = Self.int64(json["code"]) ?? 0
        if code == 0 || code == 200 { return json }
        if !retried, let refresh = tokens.refresh, !refresh.isEmpty {
            // access 过期：用 refresh_token 换新并写回钥匙串重试一次。
            if try await guangyaRefresh(refreshToken: refresh) {
                return try await guangyaCall(path, body: body, retried: true)
            }
        }
        if code == 401 || code == 403 { throw MusicSourceError.unauthorized }
        throw MusicSourceError.providerError(
            code: Int(code),
            message: json["msg"] as? String ?? json["message"] as? String
                ?? "光鸭云盘接口报错（\(code)），登录可能失效")
    }

    private func guangyaRefresh(refreshToken: String) async throws -> Bool {
        let json = try? await postJSON(
            "https://account.guangyapan.com/v1/auth/token",
            body: ["grant_type": "refresh_token",
                   "refresh_token": refreshToken,
                   "client_id": "aMe-8VSlkrbQXpUR"],
            headers: ["Referer": "https://www.guangyapan.com/",
                      "User-Agent": Self.browserUA])
        guard let json,
              let access = json["access_token"] as? String, !access.isEmpty
        else { return false }
        let newRefresh = json["refresh_token"] as? String ?? refreshToken
        credential = access + "\n" + newRefresh
        await onCredentialRotated?(credential)
        return true
    }

    private func guangyaList(parentID: String) async throws -> [WebDAVEntry] {
        var entries: [WebDAVEntry] = []
        var page = 0
        for _ in 0..<20 {
            let json = try await guangyaCall(
                "/userres/v1/file/get_file_list",
                body: ["parentId": parentID, "page": page, "pageSize": 100,
                       "orderBy": 3, "sortType": 1])
            let data = json["data"] as? [String: Any] ?? [:]
            let list = data["list"] as? [[String: Any]] ?? []
            for item in list {
                guard let fileID = Self.string(item["fileId"])
                        ?? Self.string(item["id"]),
                      let name = item["fileName"] as? String
                        ?? item["name"] as? String else { continue }
                // 目录判定多字段兜底：resType/type/isDir 任一像目录。
                let resType = Self.int64(item["resType"]) ?? Self.int64(item["type"])
                let isDir = (item["isDir"] as? Bool) == true
                    || resType == 1
                    || (item["dirType"] != nil && Self.int64(item["fileSize"]) == nil)
                entries.append(WebDAVEntry(
                    path: fileID, name: name, isDirectory: isDir,
                    size: Self.int64(item["fileSize"]) ?? Self.int64(item["size"]),
                    parentID: parentID))
            }
            let total = Self.int64(data["total"]) ?? Int64(entries.count)
            page += 1
            if list.count < 100 || entries.count >= total { break }
            if page >= 20 { truncatedListings.insert(parentID) }
        }
        return entries
    }

    private func guangyaDownloadURL(fileID: String) async throws -> URL {
        let json = try await guangyaCall(
            "/userres/v1/get_res_download_url", body: ["fileId": fileID])
        let data = json["data"] as? [String: Any] ?? [:]
        guard let text = data["signedURL"] as? String
                ?? data["downloadUrl"] as? String
                ?? data["url"] as? String,
              let url = URL(string: text) else {
            throw MusicSourceError.serverUnavailable
        }
        return url
    }

    // MARK: - 123 网盘（账号密码登录 / token）

    /// 凭证格式：手机号或邮箱 + 换行 + 密码；或直接一段 token。
    private var pan123Token: String? {
        get { accessToken }
        set { accessToken = newValue }
    }

    private func pan123Authenticate() async throws -> String {
        if let pan123Token, !pan123Token.isEmpty { return pan123Token }
        let parts = credential.split(separator: "\n", maxSplits: 1)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else {
            // 单段凭证直接当 token 用。
            pan123Token = credential
            return credential
        }
        let body: [String: Any] = parts[0].contains("@")
            ? ["mail": parts[0], "password": parts[1], "type": 2]
            : ["passport": parts[0], "password": parts[1], "remember": true]
        let json = try await pan123Call(
            "https://login.123pan.com/api/user/sign_in",
            method: "POST", body: body, token: nil)
        guard let data = json["data"] as? [String: Any],
              let token = data["token"] as? String, !token.isEmpty else {
            throw MusicSourceError.unauthorized
        }
        pan123Token = token
        return token
    }

    /// 123 网页接口每个 URL 要带 crc32 签名 query（公开协议知识）。
    private static func pan123SignedURL(_ text: String) -> URL? {
        guard var components = URLComponents(string: text) else { return nil }
        let table: [Character] = ["a", "d", "e", "f", "g", "h", "l", "m",
                                  "y", "i", "j", "n", "o", "p", "k", "q",
                                  "r", "s", "t", "u", "b", "c", "v", "w",
                                  "s", "z"]
        let now = Date().addingTimeInterval(8 * 3600)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let parts = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute], from: now)
        let nowText = String(format: "%04d%02d%02d%02d%02d",
                             parts.year ?? 0, parts.month ?? 0,
                             parts.day ?? 0, parts.hour ?? 0,
                             parts.minute ?? 0)
        let mapped = String(nowText.map { ch -> Character in
            guard let digit = ch.wholeNumberValue, digit < table.count
            else { return ch }
            return table[digit]
        })
        let timeSign = String(crc32(mapped))
        let timestamp = String(Int(Date().timeIntervalSince1970))
        let random = String(Int.random(in: 0...10_000_000))
        let data = [timestamp, random, components.path, "web", "3", timeSign]
            .joined(separator: "|")
        let dataSign = String(crc32(data))
        var query = components.queryItems ?? []
        query.append(URLQueryItem(
            name: timeSign, value: "\(timestamp)-\(random)-\(dataSign)"))
        components.queryItems = query
        return components.url
    }

    private static func crc32(_ text: String) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in text.utf8 {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc >> 1) ^ (0xEDB8_8320 & (0 &- (crc & 1)))
            }
        }
        return crc ^ 0xFFFF_FFFF
    }

    private func pan123Call(_ urlText: String, method: String,
                            body: [String: Any]?,
                            token: String?) async throws -> [String: Any] {
        guard let url = Self.pan123SignedURL(urlText) else {
            throw MusicSourceError.invalidServerURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 20
        req.httpShouldHandleCookies = false
        req.setValue(Self.browserUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://yun.123pan.com", forHTTPHeaderField: "Origin")
        req.setValue("https://yun.123pan.com/", forHTTPHeaderField: "Referer")
        req.setValue("web", forHTTPHeaderField: "platform")
        req.setValue("3", forHTTPHeaderField: "app-version")
        if let token {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
        }
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let json = try await sendJSON(req)
        let code = Self.int64(json["code"]) ?? 0
        if code == 0 { return json }
        if code == 401 { throw MusicSourceError.unauthorized }
        throw MusicSourceError.providerError(
            code: Int(code),
            message: json["message"] as? String
                ?? "123 网盘接口报错（\(code)），登录可能失效")
    }

    private func pan123List(parentID: String) async throws -> [WebDAVEntry] {
        var entries: [WebDAVEntry] = []
        var next = "0"
        for _ in 0..<20 {
            let token = try await pan123Authenticate()
            var components = URLComponents(
                string: "https://yun.123pan.com/b/api/file/list/new")!
            components.queryItems = [
                URLQueryItem(name: "driveId", value: "0"),
                URLQueryItem(name: "limit", value: "100"),
                URLQueryItem(name: "next", value: next),
                URLQueryItem(name: "orderBy", value: "file_id"),
                URLQueryItem(name: "orderDirection", value: "desc"),
                URLQueryItem(name: "parentFileId", value: parentID),
                URLQueryItem(name: "trashed", value: "false"),
                URLQueryItem(name: "SearchData", value: ""),
                URLQueryItem(name: "Page", value: "1"),
                URLQueryItem(name: "OnlyLookAbnormalFile", value: "0")
            ]
            let json: [String: Any]
            do {
                json = try await pan123Call(
                    components.url!.absoluteString, method: "GET",
                    body: nil, token: token)
            } catch MusicSourceError.unauthorized {
                pan123Token = nil
                let fresh = try await pan123Authenticate()
                json = try await pan123Call(
                    components.url!.absoluteString, method: "GET",
                    body: nil, token: fresh)
            }
            let data = json["data"] as? [String: Any] ?? [:]
            let list = data["InfoList"] as? [[String: Any]] ?? []
            for item in list {
                guard let fileID = Self.string(item["FileId"]),
                      let name = item["FileName"] as? String else { continue }
                let isDir = Self.int64(item["Type"]) == 1
                // 下载要 etag/s3keyFlag/type，编码进 extraID。
                let extra = [item["Etag"] as? String ?? "",
                             item["S3KeyFlag"] as? String ?? "",
                             Self.string(item["Type"]) ?? "2"]
                    .joined(separator: "|")
                entries.append(WebDAVEntry(
                    path: fileID, name: name, isDirectory: isDir,
                    size: Self.int64(item["Size"]), parentID: parentID,
                    extraID: extra))
            }
            next = Self.string(data["Next"]) ?? "-1"
            if next == "-1" || list.isEmpty { break }
            if entries.count >= 2000 { truncatedListings.insert(parentID); break }
        }
        return entries
    }

    private func pan123DownloadURL(ref: NativeCloudRef) async throws -> URL {
        let extra = (ref.extraID ?? "").split(separator: "|",
                                             omittingEmptySubsequences: false)
            .map(String.init)
        let body: [String: Any] = [
            "driveId": 0,
            "fileId": Int64(ref.fileID) ?? 0,
            "etag": extra.count > 0 ? extra[0] : "",
            "s3keyFlag": extra.count > 1 ? extra[1] : "",
            "type": extra.count > 2 ? (Int(extra[2]) ?? 2) : 2
        ]
        let token = try await pan123Authenticate()
        let json: [String: Any]
        do {
            json = try await pan123Call(
                "https://yun.123pan.com/b/api/file/download_info",
                method: "POST", body: body, token: token)
        } catch MusicSourceError.unauthorized {
            pan123Token = nil
            let fresh = try await pan123Authenticate()
            json = try await pan123Call(
                "https://yun.123pan.com/b/api/file/download_info",
                method: "POST", body: body, token: fresh)
        }
        let data = json["data"] as? [String: Any] ?? [:]
        guard let text = data["DownloadUrl"] as? String
                ?? data["downloadUrl"] as? String,
              let url = URL(string: text) else {
            throw MusicSourceError.serverUnavailable
        }
        // 返回的可能是带 params 的跳转地址，解出真实直链。
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let params = components.queryItems?.first(where: { $0.name == "params" })?.value,
           let decoded = Data(base64Encoded: params),
           let payload = try? JSONSerialization.jsonObject(with: decoded)
               as? [String: Any],
           let redirect = payload["redirect_url"] as? String
               ?? payload["RedirectURL"] as? String,
           let real = URL(string: redirect) {
            return real
        }
        return url
    }

    // MARK: - 下载地址 / 播放头

    private func downloadURL(ref: NativeCloudRef) async throws -> URL {
        switch provider {
        case .aliyun: return try await aliyunDownloadURL(fileID: ref.fileID)
        case .baidu: return try await baiduDownloadURL(fsID: ref.fileID)
        case .quark: return try await quarkDownloadURL(fid: ref.fileID)
        case .pan115: return try await pan115DownloadURL(ref: ref)
        case .guangya: return try await guangyaDownloadURL(fileID: ref.fileID)
        case .pan123: return try await pan123DownloadURL(ref: ref)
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
        case .guangya:
            return ["Referer": "https://www.guangyapan.com/",
                    "User-Agent": Self.browserUA]
        case .pan123:
            return ["Referer": "https://yun.123pan.com/",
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
        } catch {
            // 超时 / DNS / 连接被拒等传输层错误统一归为「连不上」，
            // 与其他网络源的 send 一致，界面按 serverUnavailable 给中文提示。
            throw MusicSourceError.serverUnavailable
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

