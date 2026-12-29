import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// SMB2 / NFSv3 只读音乐源：用户自己的 NAS / 局域网共享。
///
/// 实现程度（诚实说明，勿当成完整协议栈）：
/// - SMB：自写最小 SMB2 客户端（TCP 445，NBSS 分帧）：NEGOTIATE 只谈
///   2.0.2 / 2.1，SESSION_SETUP 走 SPNEGO 包 NTLMSSP，支持匿名/访客
///   （空用户名）与账号密码 NTLMv2（自写 MD4/MD5/HMAC-MD5）；
///   TREE_CONNECT、CREATE、QUERY_DIRECTORY（FileBothDirectoryInformation）、
///   READ、关闭句柄。不支持：SMB1、SMB3.x（含加密）、消息签名
///   （服务器强制签名时明确报错，不假装能连）、Kerberos、DFS 转介、
///   复合请求、oplock/lease、写操作。播放是整首下载到缓存再播本地文件，
///   不是边下边播的流式 Range 播放。
/// - NFS：自写最小 NFSv3 客户端：portmap v2 查端口（也可手填端口）、
///   MOUNT v3、LOOKUP、READDIRPLUS、GETATTR、READ、FSINFO；
///   AUTH_SYS 鉴权；TCP / UDP 可选。不支持：NFSv4、Kerberos
///   （RPCSEC_GSS）、写操作、锁。播放同样整首下载到缓存。
/// - 两者都只读。任何一步失败都抛 NetworkShareError，带具体原因
///   （NTSTATUS / NFS 状态码 / RPC 错误原文），不吞错、不回退假数据。
/// - 连接在源内部复用（NSLock 串行化），阻塞式 socket IO 在后台线程跑，
///   不堵 actor；连接断开自动重连重试一次（操作均为只读幂等）。
///
/// 未在真机 / 真实 Windows / Samba / NFS 服务器上验证过；协议细节按
/// MS-SMB2、MS-NLMP、RFC 1813、RFC 1057、RFC 1833 实现，
/// 集成后须用真实 NAS 实测（访客开关、签名策略、导出权限差异很大）。

// MARK: - 错误

public enum NetworkShareError: Error, Equatable, Sendable {
    case invalidConfiguration(String)
    case hostResolutionFailed(host: String, detail: String)
    case connectionFailed(host: String, port: Int, detail: String)
    /// 已建立的连接被对端关闭/重置。可重连重试。
    case connectionLost
    case timedOut(operation: String)
    case authenticationFailed(String)
    case accessDenied(String)
    case notFound(String)
    /// SMB 共享名不存在（STATUS_BAD_NETWORK_NAME）。
    case shareNotFound(String)
    /// NFS 导出路径不存在或未导出。
    case exportNotFound(String)
    /// 服务器强制 SMB 签名，本实现不支持签名。
    case signingRequiredUnsupported
    case unsupportedDialect(UInt16)
    /// 响应不符合协议预期（截断、签名不对、字段越界等）。
    case protocolError(String)
    case smbStatus(code: UInt32, operation: String)
    case nfsStatus(code: UInt32, operation: String)
    case rpcError(String)
    case emptyFile(String)
    case fileTooLarge(String)
    /// 本地缓存文件读写失败（磁盘满、权限等）。
    case localIOError(String)
    /// 把目录当文件读。
    case isDirectory(String)

    var isConnectionLost: Bool {
        if case .connectionLost = self { return true }
        return false
    }
}

extension NetworkShareError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case let .invalidConfiguration(detail):
            return "配置不对：\(detail)"
        case let .hostResolutionFailed(host, detail):
            return "找不到主机 \(host)：\(detail)"
        case let .connectionFailed(host, port, detail):
            return "连不上 \(host):\(port)：\(detail)"
        case .connectionLost:
            return "连接被服务器断开"
        case let .timedOut(operation):
            return "\(operation)超时，检查服务器是否在线、网络是否通"
        case let .authenticationFailed(detail):
            return "登录失败：\(detail)"
        case let .accessDenied(detail):
            return "没有权限：\(detail)"
        case let .notFound(path):
            return "找不到：\(path)"
        case let .shareNotFound(share):
            return "共享不存在：\(share)（检查共享名大小写与服务器共享设置）"
        case let .exportNotFound(path):
            return "NFS 导出不存在或未对本机开放：\(path)"
        case .signingRequiredUnsupported:
            return "服务器强制 SMB 签名，本实现暂不支持签名；可在服务器上关闭强制签名，或改用 WebDAV"
        case let .unsupportedDialect(dialect):
            return String(format: "服务器只支持 SMB 方言 0x%04X，本实现只支持 SMB 2.0.2 / 2.1", dialect)
        case let .protocolError(detail):
            return "服务器响应不符合协议：\(detail)"
        case let .smbStatus(code, operation):
            return String(format: "%@失败，服务器返回 NTSTATUS 0x%08X%@", operation, code,
                          Self.smbStatusHint(code).map { "（\($0)）" } ?? "")
        case let .nfsStatus(code, operation):
            return "\(operation)失败，NFS 状态码 \(code)\(Self.nfsStatusHint(code).map { "（\($0)）" } ?? "")"
        case let .rpcError(detail):
            return "RPC 失败：\(detail)"
        case let .emptyFile(path):
            return "文件是空的：\(path)"
        case let .fileTooLarge(detail):
            return "文件太大：\(detail)"
        case let .localIOError(detail):
            return detail
        case let .isDirectory(path):
            return "这是目录，不是文件：\(path)"
        }
    }

    private static func smbStatusHint(_ code: UInt32) -> String? {
        switch code {
        case 0xC000006D: return "账号或密码不对，或访客登录被禁用"
        case 0xC0000022: return "拒绝访问"
        case 0xC0000034, 0xC000003A: return "路径不存在"
        case 0xC00000CC: return "共享名不存在"
        case 0xC00000BA: return "这是目录不是文件"
        case 0xC0000103: return "这不是目录"
        case 0xC0000071: return "密码已过期"
        case 0xC0000072: return "账号已禁用"
        case 0xC0000234: return "账号已锁定"
        case 0xC00000BB: return "服务器不支持此操作"
        case 0xC0000011: return "已到文件尾"
        default: return nil
        }
    }

    private static func nfsStatusHint(_ code: UInt32) -> String? {
        switch code {
        case 1: return "不允许的操作"
        case 2: return "不存在"
        case 5: return "服务器 IO 错误"
        case 13: return "没有权限（检查导出权限与 uid/gid）"
        case 20: return "这不是目录"
        case 21: return "这是目录不是文件"
        case 70: return "文件句柄已失效（服务器重启或文件被移动）"
        case 10001: return "坏文件句柄"
        case 10004: return "服务器不支持此操作"
        default: return nil
        }
    }
}

// MARK: - 配置与条目

/// SMB 共享配置。username 为空 = 匿名/访客登录（服务器须开启访客，
/// 否则明确报登录失败）。domain 可空；也可把 "DOMAIN\\user" 写进 username。
public struct SMBShareConfiguration: Equatable, Sendable {
    public var host: String
    public var port: Int
    public var share: String
    public var username: String
    public var password: String
    public var domain: String
    /// 共享内的子目录作为根（如 "Music"），空 = 共享根目录。
    public var rootPath: String

    public init(host: String, share: String, username: String = "",
                password: String = "", domain: String = "",
                port: Int = 445, rootPath: String = "") {
        self.host = host; self.port = port; self.share = share
        self.username = username; self.password = password
        self.domain = domain; self.rootPath = rootPath
    }
}

/// NFS 导出配置。mountPort / nfsPort 为空时经 portmap（111）查询；
/// 服务器关了 portmap 时手填固定端口。uid/gid 是 AUTH_SYS 声明的身份，
/// 服务器按导出权限（root_squash 等）映射，填 NAS 上有读权限的用户。
public struct NFSExportConfiguration: Equatable, Sendable {
    public var host: String
    public var exportPath: String
    public var rootPath: String
    public var useTCP: Bool
    public var uid: UInt32
    public var gid: UInt32
    public var portmapPort: Int
    public var mountPort: Int?
    public var nfsPort: Int?

    public init(host: String, exportPath: String, rootPath: String = "",
                useTCP: Bool = true, uid: UInt32 = 1000, gid: UInt32 = 1000,
                portmapPort: Int = 111, mountPort: Int? = nil, nfsPort: Int? = nil) {
        self.host = host; self.exportPath = exportPath; self.rootPath = rootPath
        self.useTCP = useTCP; self.uid = uid; self.gid = gid
        self.portmapPort = portmapPort; self.mountPort = mountPort; self.nfsPort = nfsPort
    }
}

/// 目录条目。path 相对源根目录、"/" 分隔，目录以 "/" 结尾
/// （与 WebDAVEntry 约定一致）；文件 path 即 Track.sourceTrackID。
public struct NetworkShareEntry: Equatable, Sendable, Identifiable {
    public let path: String
    public let name: String
    public let isDirectory: Bool
    public let size: Int64?
    public var id: String { path }
    public init(path: String, name: String, isDirectory: Bool, size: Int64? = nil) {
        self.path = path; self.name = name
        self.isDirectory = isDirectory; self.size = size
    }
}

// MARK: - 共用逻辑（SMB / NFS 两源共用）

/// 与 WebDAVMusicSource.audioExtensions 保持一致（此处独立一份，
/// 避免本文件耦合 WebDAV 实现；改一处记得同步另一处）。
private let networkShareAudioExtensions: Set<String> = AudioTranscoder.supportedExtensions

private func isNetworkShareAudio(_ name: String) -> Bool {
    networkShareAudioExtensions.contains((name as NSString).pathExtension.lowercased())
}

/// 阻塞式 socket IO 丢到后台线程。取消时调用方立即收到
/// CancellationError（socket 本身靠超时收尾，结果丢弃不落盘）。
private func runBlocking<T: Sendable>(
    _ body: @escaping @Sendable () throws -> T
) async throws -> T {
    try Task.checkCancellation()
    let box = ResumeOnce<T>()
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
            box.set(continuation)
            Task.detached(priority: .userInitiated) {
                do { box.resume(.success(try body())) }
                catch { box.resume(.failure(error)) }
            }
        }
    } onCancel: {
        box.resume(.failure(CancellationError()))
    }
}

private final class ResumeOnce<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var pending: Result<T, Error>?
    func set(_ continuation: CheckedContinuation<T, Error>) {
        lock.lock()
        if let pending {
            self.pending = nil
            lock.unlock()
            continuation.resume(with: pending)
        } else {
            self.continuation = continuation
            lock.unlock()
        }
    }
    func resume(_ result: Result<T, Error>) {
        lock.lock()
        if let continuation {
            self.continuation = nil
            lock.unlock()
            continuation.resume(with: result)
        } else if pending == nil {
            pending = result
            lock.unlock()
        } else {
            lock.unlock()
        }
    }
}

/// 两协议客户端的共用面。实现方内部串行化（NSLock），可跨线程调用。
private protocol NetworkShareClient: AnyObject, Sendable {
    func ping() throws
    /// 列 path 目录（"" = 根），返回条目 path 相对源根。
    func list(path: String) throws -> [NetworkShareEntry]
    func fileSize(path: String) throws -> Int64
    /// 整首下载落盘到 destination（覆盖写），失败不留完整文件保证，
    /// 调用方负责清理。返回写入字节数。
    @discardableResult
    func download(path: String, to destination: URL) throws -> Int64
    /// 整首读进内存，超过 maxBytes 抛 fileTooLarge。
    func readData(path: String, maxBytes: Int) throws -> Data
}

private func makeShareTrack(sourceID: String, entry: NetworkShareEntry) -> Track {
    let base = (entry.name as NSString).deletingPathExtension
    let parsed = FilenameTrackParser.parse(base, fallbackArtist: "共享")
    let artist = parsed.artist
    let title = parsed.title
    let folder = (entry.path as NSString).deletingLastPathComponent
    return Track(sourceID: sourceID, sourceTrackID: entry.path,
                 title: title, artist: artist,
                 album: folder.isEmpty ? nil : (folder as NSString).lastPathComponent)
}

private func filterShareIndex(_ tracks: [Track], query: String) -> [Track] {
    let needle = query.lowercased()
    guard !needle.isEmpty else { return [] }
    return tracks.filter {
        $0.title.lowercased().contains(needle)
            || $0.artist.lowercased().contains(needle)
            || ($0.album?.lowercased().contains(needle) ?? false)
    }
}

/// 递归扫描选定目录建索引（与 WebDAV scan 同规则：深度 ≤8、
/// 目录 ≤2000、歌曲 ≤10000；任一失败/截断/取消如实记进结果，
/// 调用方保留旧索引）。
private func scanShare(client: any NetworkShareClient, sourceID: String,
                       roots: [String]) async -> CloudScanResult {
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
            let entries = try await runBlocking { try client.list(path: path) }
            for entry in entries {
                if entry.isDirectory {
                    if depth < 8 { queue.append((entry.path, depth + 1)) }
                    else { depthTruncated = true }
                } else if isNetworkShareAudio(entry.name),
                          seenPaths.insert(entry.path).inserted {
                    found.append(makeShareTrack(sourceID: sourceID, entry: entry))
                }
            }
        } catch is CancellationError {
            cancelled = true
            break
        } catch {
            failedPaths.append(path)
            failureMessages.append(
                "\(path.isEmpty ? "根目录" : path)：\((error as? LocalizedError)?.errorDescription ?? "\(error)")")
        }
    }
    let truncated = (!queue.isEmpty || depthTruncated) && !cancelled
    found.sort {
        ($0.artist.lowercased(), $0.album ?? "", $0.title.lowercased())
            < ($1.artist.lowercased(), $1.album ?? "", $1.title.lowercased())
    }
    return CloudScanResult(
        tracks: found, failedPaths: failedPaths,
        failureMessages: failureMessages, visitedDirectories: visited,
        truncated: truncated, cancelled: cancelled)
}

private func shareCacheFileURL(sourceID: String, track: Track) throws -> URL {
    let ext = (track.sourceTrackID as NSString).pathExtension.lowercased()
    var hash: UInt64 = 1469598103934665603
    for byte in track.id.utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
    let safeSource = String(sourceID.map {
        $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_"
    })
    let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("echonest-network-shares", isDirectory: true)
        .appendingPathComponent(safeSource, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let name = String(hash, radix: 16) + (ext.isEmpty ? "" : ".\(ext)")
    return dir.appendingPathComponent(name)
}

private func localFileSize(_ url: URL) -> Int64? {
    (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]
        as? NSNumber)?.int64Value
}

/// 整首下载到缓存再播。缓存命中须与服务器上当前文件大小一致，
/// 否则重新下载（文件被替换过不播旧的）。
private func shareStreamURL(client: any NetworkShareClient, sourceID: String,
                            track: Track) async throws -> URL {
    guard track.sourceID == sourceID else { throw MusicSourceError.unsupportedTrack }
    let cacheURL = try shareCacheFileURL(sourceID: sourceID, track: track)
    let remoteSize = try await runBlocking { try client.fileSize(path: track.sourceTrackID) }
    if remoteSize > 0, localFileSize(cacheURL) == remoteSize {
        return cacheURL
    }
    try await shareDownloadFile(client: client, sourceID: sourceID,
                                track: track, to: cacheURL)
    return cacheURL
}

@discardableResult
private func shareDownloadFile(client: any NetworkShareClient, sourceID: String,
                               track: Track, to destination: URL) async throws -> String? {
    guard track.sourceID == sourceID else { throw MusicSourceError.unsupportedTrack }
    let parent = destination.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    // 先下到同目录临时文件，成功再替换，失败不留半截文件冒充完整。
    let temp = parent.appendingPathComponent(
        ".echonest-part-\(UUID().uuidString)")
    do {
        let written = try await runBlocking {
            try client.download(path: track.sourceTrackID, to: temp)
        }
        try Task.checkCancellation()
        guard written > 0 else {
            throw NetworkShareError.emptyFile(track.sourceTrackID)
        }
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: temp, to: destination)
    } catch {
        try? FileManager.default.removeItem(at: temp)
        throw error
    }
    return nil
}

private func shareDownloadData(client: any NetworkShareClient, sourceID: String,
                               track: Track) async throws -> Data {
    guard track.sourceID == sourceID else { throw MusicSourceError.unsupportedTrack }
    // 整首进内存的上限；超了让调用方走 downloadFile 落盘。
    return try await runBlocking {
        try client.readData(path: track.sourceTrackID, maxBytes: 512 * 1024 * 1024)
    }
}

/// 同目录封面：同名图 > cover/folder/front 图（与 WebDAV 一致）。
private func shareCoverData(client: any NetworkShareClient, track: Track) async -> Data? {
    let dir = (track.sourceTrackID as NSString).deletingLastPathComponent
    let stem = ((track.sourceTrackID as NSString).lastPathComponent as NSString)
        .deletingPathExtension
    var names = ["jpg", "jpeg", "png", "webp"].map { "\(stem).\($0)" }
    names += ["cover.jpg", "cover.png", "folder.jpg", "folder.png", "front.jpg"]
    for name in names {
        let path = dir.isEmpty ? name : "\(dir)/\(name)"
        if let data = try? await runBlocking({
            try client.readData(path: path, maxBytes: 10 * 1024 * 1024)
        }), data.count > 100 {
            return data
        }
    }
    return nil
}

private func shareLyrics(client: any NetworkShareClient, track: Track) async -> Lyrics? {
    let lrcPath = (track.sourceTrackID as NSString).deletingPathExtension + ".lrc"
    guard let data = try? await runBlocking({
        try client.readData(path: lrcPath, maxBytes: 1024 * 1024)
    }), let text = String(data: data, encoding: .utf8)
        ?? String(data: data, encoding: .utf16) else { return nil }
    return Lyrics.parseSyncedOrPlain(text)
}

/// 归一化相对路径：去首尾 "/"、折叠空段，拒绝 ".."（不许跳出源根）。
private func normalizedSharePath(_ path: String) throws -> String {
    var parts: [String] = []
    for part in path.split(separator: "/", omittingEmptySubsequences: true) {
        if part == "." { continue }
        if part == ".." {
            throw NetworkShareError.invalidConfiguration("路径不能包含 ..：\(path)")
        }
        parts.append(String(part))
    }
    return parts.joined(separator: "/")
}

private func joinedSharePath(_ base: String, _ relative: String) -> String {
    if base.isEmpty { return relative }
    if relative.isEmpty { return base }
    return base + "/" + relative
}

// MARK: - 字节读写

private extension Data {
    mutating func appendLE16(_ value: UInt16) {
        append(UInt8(value & 0xFF)); append(UInt8((value >> 8) & 0xFF))
    }
    mutating func appendLE32(_ value: UInt32) {
        for shift in [0, 8, 16, 24] { append(UInt8((value >> shift) & 0xFF)) }
    }
    mutating func appendLE64(_ value: UInt64) {
        for shift in stride(from: 0, to: 64, by: 8) {
            append(UInt8((value >> shift) & 0xFF))
        }
    }
    mutating func appendBE32(_ value: UInt32) {
        for shift in [24, 16, 8, 0] { append(UInt8((value >> shift) & 0xFF)) }
    }
    mutating func appendBE64(_ value: UInt64) {
        for shift in stride(from: 56, through: 0, by: -8) {
            append(UInt8((value >> shift) & 0xFF))
        }
    }
    mutating func appendUTF16LE(_ string: String) {
        for unit in string.utf16 { appendLE16(unit) }
    }
    mutating func appendZeros(_ count: Int) {
        append(Data(count: count))
    }
}

/// 小端（SMB）/ 大端（XDR）共用读器，越界抛 protocolError，不崩。
private struct ByteReader {
    let bytes: [UInt8]
    var offset: Int = 0
    init(_ data: Data) { bytes = [UInt8](data) }
    init(bytes: [UInt8]) { self.bytes = bytes }
    var remaining: Int { bytes.count - offset }

    mutating func require(_ count: Int, _ what: String) throws {
        guard count >= 0, offset + count <= bytes.count else {
            throw NetworkShareError.protocolError("\(what)截断（需要 \(count) 字节，只剩 \(remaining)）")
        }
    }
    mutating func readBytes(_ count: Int, _ what: String = "数据") throws -> [UInt8] {
        try require(count, what)
        defer { offset += count }
        return Array(bytes[offset..<(offset + count)])
    }
    mutating func skip(_ count: Int, _ what: String = "数据") throws {
        try require(count, what)
        offset += count
    }
    mutating func readLE16() throws -> UInt16 {
        let b = try readBytes(2, "字段")
        return UInt16(b[0]) | (UInt16(b[1]) << 8)
    }
    mutating func readLE32() throws -> UInt32 {
        let b = try readBytes(4, "字段")
        return UInt32(b[0]) | (UInt32(b[1]) << 8) | (UInt32(b[2]) << 16) | (UInt32(b[3]) << 24)
    }
    mutating func readLE64() throws -> UInt64 {
        let b = try readBytes(8, "字段")
        var value: UInt64 = 0
        for i in 0..<8 { value |= UInt64(b[i]) << (8 * i) }
        return value
    }
    mutating func readBE32() throws -> UInt32 {
        let b = try readBytes(4, "字段")
        return (UInt32(b[0]) << 24) | (UInt32(b[1]) << 16) | (UInt32(b[2]) << 8) | UInt32(b[3])
    }
    mutating func readBE64() throws -> UInt64 {
        let b = try readBytes(8, "字段")
        var value: UInt64 = 0
        for i in 0..<8 { value = (value << 8) | UInt64(b[i]) }
        return value
    }
    /// 在绝对偏移处读小端字段（不移动 offset）。
    func le16(at position: Int) throws -> UInt16 {
        guard position >= 0, position + 2 <= bytes.count else {
            throw NetworkShareError.protocolError("字段越界（偏移 \(position)）")
        }
        return UInt16(bytes[position]) | (UInt16(bytes[position + 1]) << 8)
    }
    func le32(at position: Int) throws -> UInt32 {
        guard position >= 0, position + 4 <= bytes.count else {
            throw NetworkShareError.protocolError("字段越界（偏移 \(position)）")
        }
        return UInt32(bytes[position]) | (UInt32(bytes[position + 1]) << 8)
            | (UInt32(bytes[position + 2]) << 16) | (UInt32(bytes[position + 3]) << 24)
    }
    func le64(at position: Int) throws -> UInt64 {
        guard position >= 0, position + 8 <= bytes.count else {
            throw NetworkShareError.protocolError("字段越界（偏移 \(position)）")
        }
        var value: UInt64 = 0
        for i in 0..<8 { value |= UInt64(bytes[position + i]) << (8 * i) }
        return value
    }
    func slice(at position: Int, count: Int) throws -> [UInt8] {
        guard position >= 0, count >= 0, position + count <= bytes.count else {
            throw NetworkShareError.protocolError(
                "数据越界（偏移 \(position) 长度 \(count)，总长 \(bytes.count)）")
        }
        return Array(bytes[position..<(position + count)])
    }
    static func utf16LEString(_ bytes: [UInt8]) -> String {
        var units: [UInt16] = []
        units.reserveCapacity(bytes.count / 2)
        var i = 0
        while i + 1 < bytes.count {
            units.append(UInt16(bytes[i]) | (UInt16(bytes[i + 1]) << 8))
            i += 2
        }
        return String(decoding: units, as: UTF16.self)
    }
}

// MARK: - POSIX socket 层（Darwin / Linux 共用）

private var streamSocketType: Int32 {
    #if canImport(Glibc)
    return Int32(SOCK_STREAM.rawValue)
    #else
    return SOCK_STREAM
    #endif
}

private var datagramSocketType: Int32 {
    #if canImport(Glibc)
    return Int32(SOCK_DGRAM.rawValue)
    #else
    return SOCK_DGRAM
    #endif
}

private func errnoString(_ code: Int32) -> String {
    if let text = strerror(code) {
        return "\(String(cString: text))（errno \(code)）"
    }
    return "errno \(code)"
}

private struct ResolvedAddress {
    let family: Int32
    let sockaddrBytes: [UInt8]
}

private func resolveAddresses(host: String, port: Int,
                              socketType: Int32) throws -> [ResolvedAddress] {
    var hints = addrinfo()
    hints.ai_family = AF_UNSPEC
    hints.ai_socktype = socketType
    hints.ai_protocol = 0
    hints.ai_flags = 0
    var result: UnsafeMutablePointer<addrinfo>?
    let rc = getaddrinfo(host, String(port), &hints, &result)
    guard rc == 0, let first = result else {
        let detail = gai_strerror(rc).map { String(cString: $0) } ?? "getaddrinfo \(rc)"
        throw NetworkShareError.hostResolutionFailed(host: host, detail: detail)
    }
    defer { freeaddrinfo(result) }
    var addresses: [ResolvedAddress] = []
    var cursor: UnsafeMutablePointer<addrinfo>? = first
    while let current = cursor {
        let info = current.pointee
        if let addr = info.ai_addr, info.ai_addrlen > 0 {
            let length = Int(info.ai_addrlen)
            let bytes = addr.withMemoryRebound(to: UInt8.self, capacity: length) {
                Array(UnsafeBufferPointer(start: $0, count: length))
            }
            addresses.append(ResolvedAddress(family: info.ai_family, sockaddrBytes: bytes))
        }
        cursor = info.ai_next
    }
    guard !addresses.isEmpty else {
        throw NetworkShareError.hostResolutionFailed(host: host, detail: "没有可用地址")
    }
    return addresses
}

private func setSocketTimeouts(_ fd: Int32, seconds: Int) {
    var tv = timeval()
    tv.tv_sec = seconds
    tv.tv_usec = 0
    _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv,
                   socklen_t(MemoryLayout<timeval>.size))
    _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv,
                   socklen_t(MemoryLayout<timeval>.size))
    #if canImport(Darwin)
    var on: Int32 = 1
    _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on,
                   socklen_t(MemoryLayout<Int32>.size))
    #endif
}

private func connectSocket(_ fd: Int32, to address: ResolvedAddress) -> Int32 {
    address.sockaddrBytes.withUnsafeBufferPointer { buffer in
        guard let base = buffer.baseAddress else { return EINVAL }
        return base.withMemoryRebound(to: sockaddr.self, capacity: 1) { pointer in
            if connect(fd, pointer, socklen_t(address.sockaddrBytes.count)) == 0 {
                return 0
            }
            return errno
        }
    }
}

/// 阻塞式 TCP 连接：非阻塞 connect + poll 做连接超时，
/// 之后切回阻塞并设收发超时。所有方法只在后台线程调用。
private final class TCPSocket {
    private var fd: Int32 = -1
    let host: String
    let port: Int

    init(host: String, port: Int, connectTimeout: Int = 10,
         ioTimeout: Int = 30) throws {
        self.host = host
        self.port = port
        let addresses = try resolveAddresses(host: host, port: port,
                                             socketType: streamSocketType)
        var lastError: Int32 = ECONNREFUSED
        var connectedFD: Int32 = -1
        for address in addresses {
            let candidate = socket(address.family, streamSocketType, 0)
            guard candidate >= 0 else { lastError = errno; continue }
            let flags = fcntl(candidate, F_GETFL, 0)
            _ = fcntl(candidate, F_SETFL, flags | O_NONBLOCK)
            var rc = connectSocket(candidate, to: address)
            if rc == EINPROGRESS {
                var pfd = pollfd(fd: candidate, events: Int16(POLLOUT), revents: 0)
                let pollRC = poll(&pfd, 1, Int32(connectTimeout * 1000))
                if pollRC > 0 {
                    var soError: Int32 = 0
                    var length = socklen_t(MemoryLayout<Int32>.size)
                    _ = getsockopt(candidate, SOL_SOCKET, SO_ERROR, &soError, &length)
                    rc = soError
                } else if pollRC == 0 {
                    rc = ETIMEDOUT
                } else {
                    rc = errno
                }
            }
            if rc == 0 {
                _ = fcntl(candidate, F_SETFL, flags & ~O_NONBLOCK)
                connectedFD = candidate
                break
            }
            lastError = rc
            close(candidate)
        }
        guard connectedFD >= 0 else {
            if lastError == ETIMEDOUT {
                throw NetworkShareError.timedOut(operation: "连接 \(host):\(port) ")
            }
            throw NetworkShareError.connectionFailed(
                host: host, port: port, detail: errnoString(lastError))
        }
        fd = connectedFD
        setSocketTimeouts(fd, seconds: ioTimeout)
    }

    deinit { closeSocket() }

    func closeSocket() {
        if fd >= 0 { close(fd); fd = -1 }
    }

    func sendAll(_ data: Data) throws {
        guard fd >= 0 else { throw NetworkShareError.connectionLost }
        var sent = 0
        while sent < data.count {
            let chunk = data.withUnsafeBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                #if canImport(Glibc)
                return send(fd, base.advanced(by: sent), data.count - sent, Int32(MSG_NOSIGNAL))
                #else
                return send(fd, base.advanced(by: sent), data.count - sent, 0)
                #endif
            }
            if chunk > 0 {
                sent += chunk
                continue
            }
            if chunk < 0 && errno == EINTR { continue }
            let code = errno
            if code == EAGAIN || code == EWOULDBLOCK {
                throw NetworkShareError.timedOut(operation: "发送数据")
            }
            throw NetworkShareError.connectionLost
        }
    }

    /// 精确读满 count 字节；对端关闭抛 connectionLost，超时抛 timedOut。
    func recvExact(_ count: Int) throws -> Data {
        guard fd >= 0 else { throw NetworkShareError.connectionLost }
        var result = Data()
        result.reserveCapacity(count)
        while result.count < count {
            let wanted = count - result.count
            var buffer = [UInt8](repeating: 0, count: wanted)
            let received = buffer.withUnsafeMutableBufferPointer { pointer in
                recv(fd, pointer.baseAddress, wanted, 0)
            }
            if received > 0 {
                result.append(contentsOf: buffer[0..<received])
                continue
            }
            if received == 0 { throw NetworkShareError.connectionLost }
            let code = errno
            if code == EINTR { continue }
            if code == EAGAIN || code == EWOULDBLOCK {
                throw NetworkShareError.timedOut(operation: "接收数据")
            }
            throw NetworkShareError.connectionLost
        }
        return result
    }
}

/// 已 connect 的 UDP socket（只收对端回包，ICMP 不可达能变成明确错误）。
private final class UDPSocket {
    private var fd: Int32 = -1
    let host: String
    let port: Int

    init(host: String, port: Int, ioTimeout: Int = 5) throws {
        self.host = host
        self.port = port
        let addresses = try resolveAddresses(host: host, port: port,
                                             socketType: datagramSocketType)
        var lastError: Int32 = ECONNREFUSED
        var connectedFD: Int32 = -1
        for address in addresses {
            let candidate = socket(address.family, datagramSocketType, 0)
            guard candidate >= 0 else { lastError = errno; continue }
            let rc = connectSocket(candidate, to: address)
            if rc == 0 {
                connectedFD = candidate
                break
            }
            lastError = rc
            close(candidate)
        }
        guard connectedFD >= 0 else {
            throw NetworkShareError.connectionFailed(
                host: host, port: port, detail: errnoString(lastError))
        }
        fd = connectedFD
        setSocketTimeouts(fd, seconds: ioTimeout)
    }

    deinit { closeSocket() }

    func closeSocket() {
        if fd >= 0 { close(fd); fd = -1 }
    }

    func sendDatagram(_ data: Data) throws {
        guard fd >= 0 else { throw NetworkShareError.connectionLost }
        let sent = data.withUnsafeBytes { raw -> Int in
            guard let base = raw.baseAddress else { return -1 }
            #if canImport(Glibc)
            return send(fd, base, data.count, Int32(MSG_NOSIGNAL))
            #else
            return send(fd, base, data.count, 0)
            #endif
        }
        if sent == data.count { return }
        let code = errno
        if code == ECONNREFUSED {
            throw NetworkShareError.connectionFailed(
                host: host, port: port,
                detail: "端口无响应，服务可能未开启（\(errnoString(code))）")
        }
        throw NetworkShareError.connectionFailed(
            host: host, port: port, detail: errnoString(code))
    }

    /// 收一个数据报；超时抛 timedOut，ICMP 不可达抛 connectionFailed。
    func recvDatagram(maxBytes: Int = 65536 + 2048) throws -> Data {
        guard fd >= 0 else { throw NetworkShareError.connectionLost }
        while true {
            var buffer = [UInt8](repeating: 0, count: maxBytes)
            let received = buffer.withUnsafeMutableBufferPointer { pointer in
                recv(fd, pointer.baseAddress, maxBytes, 0)
            }
            if received >= 0 {
                return Data(buffer[0..<received])
            }
            let code = errno
            if code == EINTR { continue }
            if code == EAGAIN || code == EWOULDBLOCK {
                throw NetworkShareError.timedOut(operation: "等待 \(host):\(port) 回包")
            }
            if code == ECONNREFUSED {
                throw NetworkShareError.connectionFailed(
                    host: host, port: port,
                    detail: "端口无响应，服务可能未开启（\(errnoString(code))）")
            }
            throw NetworkShareError.connectionFailed(
                host: host, port: port, detail: errnoString(code))
        }
    }
}

/// 随机字节（客户端挑战 / GUID 用；UUIDv4 本身是随机源）。
private func randomBytes(_ count: Int) -> [UInt8] {
    var bytes: [UInt8] = []
    while bytes.count < count {
        let uuid = UUID().uuid
        withUnsafeBytes(of: uuid) { bytes.append(contentsOf: $0) }
    }
    return Array(bytes.prefix(count))
}

// MARK: - MD4 / MD5 / HMAC-MD5（NTLMv2 用；CryptoKit 无 MD4，故自写）

private func rotateLeft32(_ value: UInt32, _ bits: UInt32) -> UInt32 {
    (value << bits) | (value >> (32 - bits))
}

private func mdPadding(_ data: Data) -> [UInt8] {
    var bytes = [UInt8](data)
    let bitLength = UInt64(bytes.count) &* 8
    bytes.append(0x80)
    while bytes.count % 64 != 56 { bytes.append(0) }
    for shift in stride(from: 0, to: 64, by: 8) {
        bytes.append(UInt8((bitLength >> shift) & 0xFF))
    }
    return bytes
}

private func mdWords(_ bytes: [UInt8], blockOffset: Int) -> [UInt32] {
    (0..<16).map { i in
        let j = blockOffset + i * 4
        return UInt32(bytes[j]) | (UInt32(bytes[j + 1]) << 8)
            | (UInt32(bytes[j + 2]) << 16) | (UInt32(bytes[j + 3]) << 24)
    }
}

private func mdDigestBytes(_ a: UInt32, _ b: UInt32,
                           _ c: UInt32, _ d: UInt32) -> Data {
    var data = Data()
    for value in [a, b, c, d] { data.appendLE32(value) }
    return data
}

/// MD4（RFC 1320）。仅用于 NTLM 口令哈希，不作其他安全用途。
func md4Hash(_ data: Data) -> Data {
    let bytes = mdPadding(data)
    var a0: UInt32 = 0x67452301, b0: UInt32 = 0xEFCDAB89
    var c0: UInt32 = 0x98BADCFE, d0: UInt32 = 0x10325476
    let round2Order = [0, 4, 8, 12, 1, 5, 9, 13, 2, 6, 10, 14, 3, 7, 11, 15]
    let round3Order = [0, 8, 4, 12, 2, 10, 6, 14, 1, 9, 5, 13, 3, 11, 7, 15]
    let shifts: [[UInt32]] = [
        [3, 7, 11, 19], [3, 5, 9, 13], [3, 9, 11, 15]
    ]
    var block = 0
    while block < bytes.count {
        let x = mdWords(bytes, blockOffset: block)
        var v = [a0, b0, c0, d0]
        for round in 0..<3 {
            for i in 0..<16 {
                let t = (4 - (i % 4)) % 4
                let b = v[(t + 1) % 4], c = v[(t + 2) % 4], d = v[(t + 3) % 4]
                let f: UInt32
                let k: Int
                var sum = v[t]
                switch round {
                case 0:
                    f = (b & c) | (~b & d); k = i
                case 1:
                    f = (b & c) | (b & d) | (c & d); k = round2Order[i]
                    sum = sum &+ 0x5A827999
                default:
                    f = b ^ c ^ d; k = round3Order[i]
                    sum = sum &+ 0x6ED9EBA1
                }
                v[t] = rotateLeft32(sum &+ f &+ x[k], shifts[round][i % 4])
            }
        }
        a0 = a0 &+ v[0]; b0 = b0 &+ v[1]; c0 = c0 &+ v[2]; d0 = d0 &+ v[3]
        block += 64
    }
    return mdDigestBytes(a0, b0, c0, d0)
}

/// MD5（RFC 1321）。仅用于 NTLMv2 的 HMAC，不作其他安全用途。
func md5Hash(_ data: Data) -> Data {
    let bytes = mdPadding(data)
    var a0: UInt32 = 0x67452301, b0: UInt32 = 0xEFCDAB89
    var c0: UInt32 = 0x98BADCFE, d0: UInt32 = 0x10325476
    let shifts: [UInt32] = [
        7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
        5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
        4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
        6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21
    ]
    let table: [UInt32] = [
        0xD76AA478, 0xE8C7B756, 0x242070DB, 0xC1BDCEEE,
        0xF57C0FAF, 0x4787C62A, 0xA8304613, 0xFD469501,
        0x698098D8, 0x8B44F7AF, 0xFFFF5BB1, 0x895CD7BE,
        0x6B901122, 0xFD987193, 0xA679438E, 0x49B40821,
        0xF61E2562, 0xC040B340, 0x265E5A51, 0xE9B6C7AA,
        0xD62F105D, 0x02441453, 0xD8A1E681, 0xE7D3FBC8,
        0x21E1CDE6, 0xC33707D6, 0xF4D50D87, 0x455A14ED,
        0xA9E3E905, 0xFCEFA3F8, 0x676F02D9, 0x8D2A4C8A,
        0xFFFA3942, 0x8771F681, 0x6D9D6122, 0xFDE5380C,
        0xA4BEEA44, 0x4BDECFA9, 0xF6BB4B60, 0xBEBFBC70,
        0x289B7EC6, 0xEAA127FA, 0xD4EF3085, 0x04881D05,
        0xD9D4D039, 0xE6DB99E5, 0x1FA27CF8, 0xC4AC5665,
        0xF4292244, 0x432AFF97, 0xAB9423A7, 0xFC93A039,
        0x655B59C3, 0x8F0CCC92, 0xFFEFF47D, 0x85845DD1,
        0x6FA87E4F, 0xFE2CE6E0, 0xA3014314, 0x4E0811A1,
        0xF7537E82, 0xBD3AF235, 0x2AD7D2BB, 0xEB86D391
    ]
    var block = 0
    while block < bytes.count {
        let x = mdWords(bytes, blockOffset: block)
        var v = [a0, b0, c0, d0]
        for i in 0..<64 {
            let t = (4 - (i % 4)) % 4
            let b = v[(t + 1) % 4], c = v[(t + 2) % 4], d = v[(t + 3) % 4]
            let f: UInt32
            let k: Int
            switch i / 16 {
            case 0:
                f = (b & c) | (~b & d); k = i
            case 1:
                f = (d & b) | (~d & c); k = (5 * i + 1) % 16
            case 2:
                f = b ^ c ^ d; k = (3 * i + 5) % 16
            default:
                f = c ^ (b | ~d); k = (7 * i) % 16
            }
            let sum = v[t] &+ f &+ table[i] &+ x[k]
            v[t] = b &+ rotateLeft32(sum, shifts[i])
        }
        a0 = a0 &+ v[0]; b0 = b0 &+ v[1]; c0 = c0 &+ v[2]; d0 = d0 &+ v[3]
        block += 64
    }
    return mdDigestBytes(a0, b0, c0, d0)
}

func hmacMD5(key: Data, message: Data) -> Data {
    var keyBytes = [UInt8](key)
    if keyBytes.count > 64 { keyBytes = [UInt8](md5Hash(key)) }
    while keyBytes.count < 64 { keyBytes.append(0) }
    var inner = Data(keyBytes.map { $0 ^ 0x36 })
    inner.append(message)
    var outer = Data(keyBytes.map { $0 ^ 0x5C })
    outer.append(md5Hash(inner))
    return md5Hash(outer)
}

// MARK: - NTLMSSP（MS-NLMP，只做 NTLMv2 与匿名）

private enum NTLM {
    static let flagUnicode: UInt32 = 0x0000_0001
    static let flagRequestTarget: UInt32 = 0x0000_0004
    static let flagNTLM: UInt32 = 0x0000_0200
    static let flagExtendedSessionSecurity: UInt32 = 0x0008_0000
    static let flagTargetInfo: UInt32 = 0x0080_0000
    static let flagVersion: UInt32 = 0x0200_0000
    static let flag128: UInt32 = 0x2000_0000
    static let flag56: UInt32 = 0x8000_0000
    static var negotiateFlags: UInt32 {
        flagUnicode | flagRequestTarget | flagNTLM
            | flagExtendedSessionSecurity | flagTargetInfo
            | flagVersion | flag128 | flag56
    }
    static let signature: [UInt8] = Array("NTLMSSP".utf8) + [0]
    /// ProductMajor 10 / Minor 0 / Build 19041 / NTLM revision 15。
    static let version: [UInt8] = [10, 0, 0x61, 0x4A, 0, 0, 0, 0x0F]

    static func negotiateMessage() -> Data {
        var data = Data(signature)
        data.appendLE32(1)                 // MessageType
        data.appendLE32(negotiateFlags)
        data.appendZeros(8)                // DomainNameFields（空）
        data.appendZeros(8)                // WorkstationFields（空）
        data.append(contentsOf: version)
        return data
    }

    struct Challenge {
        let serverChallenge: [UInt8]
        let targetInfo: [UInt8]
        let flags: UInt32
    }

    /// 从 SPNEGO 安全缓冲里找 NTLMSSP CHALLENGE 并解析。
    /// 找不到返回 nil（可能是纯 Kerberos 机制，明确报错用）。
    static func parseChallenge(fromSecurityBuffer buffer: [UInt8]) throws -> Challenge? {
        guard let start = findSignature(in: buffer) else { return nil }
        let message = Array(buffer[start...])
        guard message.count >= 48 else {
            throw NetworkShareError.protocolError("NTLM CHALLENGE 截断（\(message.count) 字节）")
        }
        let reader = ByteReader(bytes: message)
        let type = try reader.le32(at: 8)
        guard type == 2 else {
            throw NetworkShareError.protocolError("NTLM 消息类型不是 CHALLENGE（\(type)）")
        }
        let flags = try reader.le32(at: 20)
        let serverChallenge = try reader.slice(at: 24, count: 8)
        let targetInfoLength = Int(try reader.le16(at: 40))
        let targetInfoOffset = Int(try reader.le32(at: 44))
        var targetInfo: [UInt8] = []
        if targetInfoLength > 0 {
            targetInfo = try reader.slice(at: targetInfoOffset, count: targetInfoLength)
        }
        return Challenge(serverChallenge: serverChallenge,
                         targetInfo: targetInfo, flags: flags)
    }

    static func findSignature(in buffer: [UInt8]) -> Int? {
        guard buffer.count >= signature.count else { return nil }
        for start in 0...(buffer.count - signature.count) {
            if Array(buffer[start..<(start + signature.count)]) == signature {
                return start
            }
        }
        return nil
    }

    /// AUTHENTICATE 消息。username 为空 = 匿名（空用户、空响应）；
    /// 否则 NTLMv2。domain 原样发送并参与 ResponseKey 计算（MS-NLMP）。
    static func authenticateMessage(challenge: Challenge, username: String,
                                    password: String, domain: String) -> Data {
        let workstation = "ECHONEST"
        var lmResponse = Data()
        var ntResponse = Data()
        if !username.isEmpty {
            let passwordUTF16 = utf16LEData(password)
            let ntHash = md4Hash(passwordUTF16)
            let identity = utf16LEData(username.uppercased() + domain)
            let responseKey = hmacMD5(key: ntHash, message: identity)
            let clientChallenge = randomBytes(8)
            // 目标信息里有服务器时间戳就用它（MS-NLMP 要求），否则用本机时间。
            let timestamp = avPairTimestamp(challenge.targetInfo)
                ?? UInt64((Date().timeIntervalSince1970 + 11_644_473_600) * 10_000_000)
            var blob = Data()
            blob.append(contentsOf: [1, 1])     // RespType / HiRespType
            blob.appendZeros(2 + 4)             // Reserved1 / Reserved2
            blob.appendLE64(timestamp)
            blob.append(contentsOf: clientChallenge)
            blob.appendZeros(4)                 // Reserved3
            blob.append(contentsOf: challenge.targetInfo)
            var proofInput = Data(challenge.serverChallenge)
            proofInput.append(blob)
            let proof = hmacMD5(key: responseKey, message: proofInput)
            ntResponse = proof
            ntResponse.append(blob)
            var lmInput = Data(challenge.serverChallenge)
            lmInput.append(contentsOf: clientChallenge)
            lmResponse = hmacMD5(key: responseKey, message: lmInput)
            lmResponse.append(contentsOf: clientChallenge)
        }
        let domainData = utf16LEData(domain)
        let userData = utf16LEData(username)
        let workstationData = utf16LEData(workstation)
        // 固定头 64 字节 + Version 8 字节，之后依次放各字段载荷。
        let headerSize = 72
        var offset = headerSize
        func field(_ payload: Data) -> (length: UInt16, offset: UInt32) {
            defer { offset += payload.count }
            return (UInt16(payload.count), UInt32(offset))
        }
        let lmField = field(lmResponse)
        let ntField = field(ntResponse)
        let domainField = field(domainData)
        let userField = field(userData)
        let workstationField = field(workstationData)
        var data = Data(signature)
        data.appendLE32(3)                     // MessageType
        for item in [lmField, ntField, domainField, userField, workstationField] {
            data.appendLE16(item.length)
            data.appendLE16(item.length)
            data.appendLE32(item.offset)
        }
        data.appendZeros(8)                    // EncryptedRandomSessionKey（空）
        data.appendLE32(negotiateFlags)
        data.append(contentsOf: version)
        data.append(lmResponse)
        data.append(ntResponse)
        data.append(domainData)
        data.append(userData)
        data.append(workstationData)
        return data
    }

    private static func utf16LEData(_ string: String) -> Data {
        var data = Data()
        data.appendUTF16LE(string)
        return data
    }

    /// 从 TargetInfo AvPairs 里取 MsvAvTimestamp（Id 7）。
    private static func avPairTimestamp(_ targetInfo: [UInt8]) -> UInt64? {
        var position = 0
        while position + 4 <= targetInfo.count {
            let id = UInt16(targetInfo[position])
                | (UInt16(targetInfo[position + 1]) << 8)
            let length = Int(UInt16(targetInfo[position + 2])
                | (UInt16(targetInfo[position + 3]) << 8))
            let valueStart = position + 4
            guard valueStart + length <= targetInfo.count else { return nil }
            if id == 0 { return nil }          // MsvAvEOL
            if id == 7, length == 8 {
                var value: UInt64 = 0
                for i in 0..<8 {
                    value |= UInt64(targetInfo[valueStart + i]) << (8 * i)
                }
                return value
            }
            position = valueStart + length
        }
        return nil
    }
}

// MARK: - SPNEGO 包装（RFC 4178，只包 NTLMSSP）

private enum SPNEGO {
    /// OID 1.3.6.1.4.1.311.2.2.10（NTLMSSP）的 DER 编码。
    private static let ntlmOID: [UInt8] = [
        0x06, 0x0A, 0x2B, 0x06, 0x01, 0x04, 0x01, 0x82, 0x37, 0x02, 0x02, 0x0A
    ]
    /// OID 1.3.6.1.5.5.2（SPNEGO）的 DER 编码。
    private static let spnegoOID: [UInt8] = [0x06, 0x06, 0x2B, 0x06, 0x01, 0x05, 0x05, 0x02]

    private static func derLength(_ length: Int) -> [UInt8] {
        if length < 0x80 { return [UInt8(length)] }
        var bytes: [UInt8] = []
        var value = length
        while value > 0 {
            bytes.insert(UInt8(value & 0xFF), at: 0)
            value >>= 8
        }
        return [0x80 | UInt8(bytes.count)] + bytes
    }

    private static func tlv(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] {
        [tag] + derLength(content.count) + content
    }

    /// 首轮：InitialContextToken / NegTokenInit，mechToken = NTLM NEGOTIATE。
    static func wrapInitial(_ ntlmMessage: Data) -> Data {
        let mechTypes = tlv(0xA0, tlv(0x30, ntlmOID))
        let mechToken = tlv(0xA2, tlv(0x04, [UInt8](ntlmMessage)))
        let negTokenInit = tlv(0xA0, tlv(0x30, mechTypes + mechToken))
        return Data(tlv(0x60, spnegoOID + negTokenInit))
    }

    /// 次轮：NegTokenTarg，responseToken = NTLM AUTHENTICATE。
    static func wrapResponse(_ ntlmMessage: Data) -> Data {
        let responseToken = tlv(0xA2, tlv(0x04, [UInt8](ntlmMessage)))
        return Data(tlv(0xA1, tlv(0x30, responseToken)))
    }
}

// MARK: - SMB2 客户端（MS-SMB2 最小只读子集）

private final class SMB2Client: NetworkShareClient, @unchecked Sendable {
    private let config: SMBShareConfiguration
    private let lock = NSLock()
    private var socket: TCPSocket?
    private var sessionID: UInt64 = 0
    private var treeID: UInt32 = 0
    private var messageID: UInt64 = 0
    private var readChunk: Int = 65536
    /// 服务器已授予、尚未用完的 credit 数（SMB2 序列窗口）。初始 1（协商前）。
    private var credits: Int = 1
    private(set) var dialect: UInt16 = 0
    private(set) var isGuestSession = false

    private enum Command: UInt16 {
        case negotiate = 0
        case sessionSetup = 1
        case treeConnect = 3
        case create = 5
        case close = 6
        case read = 8
        case queryDirectory = 14
    }

    private struct Response {
        let status: UInt32
        /// 64 字节头之后的响应体。
        let body: [UInt8]
        let sessionID: UInt64
        let treeID: UInt32
    }

    init(config: SMBShareConfiguration) {
        self.config = config
    }

    // MARK: NetworkShareClient

    func ping() throws {
        try execute {
            // 打开根目录验证共享与 rootPath 都可达，不只是连上端口。
            let handle = try openLocked(path: config.rootPath, directory: true)
            closeQuietly(handle.fileID)
        }
    }

    func list(path: String) throws -> [NetworkShareEntry] {
        try execute { try listLocked(path: path) }
    }

    func fileSize(path: String) throws -> Int64 {
        try execute {
            let full = try fullPath(path)
            let handle = try openLocked(path: full, directory: false)
            closeQuietly(handle.fileID)
            return handle.size
        }
    }

    @discardableResult
    func download(path: String, to destination: URL) throws -> Int64 {
        try execute {
            _ = FileManager.default.createFile(atPath: destination.path, contents: nil)
            let handle: FileHandle
            do {
                handle = try FileHandle(forWritingTo: destination)
            } catch {
                throw NetworkShareError.localIOError(
                    "打不开缓存文件 \(destination.lastPathComponent)：\(error.localizedDescription)")
            }
            defer { try? handle.close() }
            return try downloadLocked(path: path, maxBytes: nil) { data in
                do {
                    try handle.write(contentsOf: data)
                } catch {
                    throw NetworkShareError.localIOError(
                        "写缓存文件失败：\(error.localizedDescription)")
                }
            }
        }
    }

    func readData(path: String, maxBytes: Int) throws -> Data {
        try execute {
            var collected = Data()
            _ = try downloadLocked(path: path, maxBytes: Int64(maxBytes)) { data in
                collected.append(data)
            }
            return collected
        }
    }

    /// 串行化 + 懒连接 + 断线重连重试一次（只读操作幂等）。
    private func execute<T>(_ body: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        try ensureConnectedLocked()
        do {
            return try body()
        } catch let error as NetworkShareError where error.isConnectionLost {
            disconnectLocked()
            try ensureConnectedLocked()
            return try body()
        }
    }

    private func fullPath(_ relative: String) throws -> String {
        joinedSharePath(config.rootPath, try smbRelativePath(relative))
    }

    /// SMB 同时接受 "/" 与 "\" 作分隔符；normalizedSharePath 只按 "/" 拆，
    /// 含反斜杠的 "..\\x" 会绕过检查跳出 rootPath，这里再按 "\" 校验一遍。
    private func smbRelativePath(_ path: String) throws -> String {
        let normalized = try normalizedSharePath(path)
        if normalized.components(separatedBy: "\\").contains("..") {
            throw NetworkShareError.invalidConfiguration("路径不能包含 ..：\(path)")
        }
        return normalized
    }

    // MARK: 连接建立

    private func ensureConnectedLocked() throws {
        if socket != nil { return }
        do {
            socket = try TCPSocket(host: config.host, port: config.port)
            messageID = 0
            sessionID = 0
            treeID = 0
            try negotiateLocked()
            try sessionSetupLocked()
            try treeConnectLocked()
        } catch {
            disconnectLocked()
            throw error
        }
    }

    private func disconnectLocked() {
        socket?.closeSocket()
        socket = nil
        sessionID = 0
        treeID = 0
        credits = 1
    }

    private func negotiateLocked() throws {
        var body = Data()
        body.appendLE16(36)                    // StructureSize
        body.appendLE16(2)                     // DialectCount
        body.appendLE16(1)                     // SecurityMode: SIGNING_ENABLED
        body.appendLE16(0)                     // Reserved
        body.appendLE32(0)                     // Capabilities
        body.append(contentsOf: randomBytes(16)) // ClientGuid
        body.appendZeros(8)                    // ClientStartTime / 上下文偏移
        body.appendLE16(0x0202)                // SMB 2.0.2
        body.appendLE16(0x0210)                // SMB 2.1
        let response = try requestLocked(.negotiate, body: body, operation: "SMB 协商")
        try checkStatus(response.status, operation: "SMB 协商")
        let reader = ByteReader(bytes: response.body)
        guard response.body.count >= 64 else {
            throw NetworkShareError.protocolError("NEGOTIATE 响应截断")
        }
        let securityMode = try reader.le16(at: 2)
        dialect = try reader.le16(at: 4)
        guard dialect == 0x0202 || dialect == 0x0210 else {
            throw NetworkShareError.unsupportedDialect(dialect)
        }
        if securityMode & 0x0002 != 0 {
            throw NetworkShareError.signingRequiredUnsupported
        }
        let maxRead = try reader.le32(at: 32)
        let serverMax = maxRead == 0 ? 65536 : Int(maxRead)
        readChunk = max(1024, min(serverMax, 1024 * 1024))
    }

    private func sessionSetupBody(securityBuffer: Data) -> Data {
        var body = Data()
        body.appendLE16(25)                    // StructureSize
        body.append(0)                         // Flags
        body.append(1)                         // SecurityMode: SIGNING_ENABLED
        body.appendLE32(0)                     // Capabilities
        body.appendLE32(0)                     // Channel
        body.appendLE16(88)                    // SecurityBufferOffset（64 头 + 24）
        body.appendLE16(UInt16(securityBuffer.count))
        body.appendLE64(0)                     // PreviousSessionId
        body.append(securityBuffer)
        return body
    }

    private func securityBuffer(from response: Response) throws -> [UInt8] {
        let reader = ByteReader(bytes: response.body)
        guard response.body.count >= 8 else {
            throw NetworkShareError.protocolError("SESSION_SETUP 响应截断")
        }
        let offset = Int(try reader.le16(at: 4))
        let length = Int(try reader.le16(at: 6))
        guard length > 0 else { return [] }
        return try reader.slice(at: offset - 64, count: length)
    }

    private func sessionSetupLocked() throws {
        var username = config.username
        var domain = config.domain
        if domain.isEmpty, let slash = username.firstIndex(of: "\\") {
            domain = String(username[..<slash])
            username = String(username[username.index(after: slash)...])
        }
        let first = try requestLocked(
            .sessionSetup,
            body: sessionSetupBody(securityBuffer: SPNEGO.wrapInitial(NTLM.negotiateMessage())),
            operation: "SMB 登录")
        if first.status == 0 {
            sessionID = first.sessionID
            try recordSessionFlags(first)
            return
        }
        guard first.status == 0xC000_0016 else {  // STATUS_MORE_PROCESSING_REQUIRED
            try checkStatus(first.status, operation: "SMB 登录")
            return
        }
        guard first.sessionID != 0 else {
            throw NetworkShareError.protocolError("SESSION_SETUP 未分配 SessionId")
        }
        sessionID = first.sessionID
        let buffer = try securityBuffer(from: first)
        guard let challenge = try NTLM.parseChallenge(fromSecurityBuffer: buffer) else {
            throw NetworkShareError.authenticationFailed(
                "服务器未提供 NTLM 挑战（可能只支持 Kerberos 域登录），本实现无法登录")
        }
        let authenticate = NTLM.authenticateMessage(
            challenge: challenge, username: username,
            password: config.password, domain: domain)
        let second = try requestLocked(
            .sessionSetup,
            body: sessionSetupBody(securityBuffer: SPNEGO.wrapResponse(authenticate)),
            operation: "SMB 登录")
        if second.status == 0xC000_006D {          // STATUS_LOGON_FAILURE
            if username.isEmpty {
                throw NetworkShareError.authenticationFailed(
                    "服务器拒绝匿名/访客登录，需要填账号密码（或在服务器开启访客共享）")
            }
            throw NetworkShareError.authenticationFailed(
                "账号或密码不对，或该账号无权登录此服务器")
        }
        try checkStatus(second.status, operation: "SMB 登录")
        if second.sessionID != 0 { sessionID = second.sessionID }
        try recordSessionFlags(second)
    }

    private func recordSessionFlags(_ response: Response) throws {
        guard response.body.count >= 4 else { return }
        let flags = try ByteReader(bytes: response.body).le16(at: 2)
        isGuestSession = flags & 0x0001 != 0 || flags & 0x0002 != 0
    }

    private func treeConnectLocked() throws {
        // IPv6 字面量在 UNC 路径里要用 ipv6-literal.net 形式。
        let uncHost = config.host.contains(":")
            ? config.host.replacingOccurrences(of: ":", with: "-") + ".ipv6-literal.net"
            : config.host
        let path = "\\\\\(uncHost)\\\(config.share)"
        var body = Data()
        body.appendLE16(9)                     // StructureSize
        body.appendLE16(0)                     // Flags / Reserved
        body.appendLE16(72)                    // PathOffset（64 头 + 8）
        body.appendLE16(UInt16(path.utf16.count * 2))
        body.appendUTF16LE(path)
        let response = try requestLocked(.treeConnect, body: body, operation: "连接共享")
        try checkStatus(response.status, operation: "连接共享")
        guard response.treeID != 0 else {
            throw NetworkShareError.protocolError("TREE_CONNECT 未分配 TreeId")
        }
        treeID = response.treeID
    }

    // MARK: 文件操作

    private struct OpenHandle {
        let fileID: [UInt8]
        let size: Int64
        let attributes: UInt32
    }

    /// path 为共享内完整相对路径（已含 rootPath），"" = 共享根。
    private func openLocked(path: String, directory: Bool) throws -> OpenHandle {
        let name = path.replacingOccurrences(of: "/", with: "\\")
        var body = Data()
        body.appendLE16(57)                    // StructureSize
        body.append(0)                         // SecurityFlags
        body.append(0)                         // RequestedOplockLevel: NONE
        body.appendLE32(2)                     // ImpersonationLevel: Impersonation
        body.appendLE64(0)                     // SmbCreateFlags
        body.appendLE64(0)                     // Reserved
        body.appendLE32(0x0010_0081)           // READ_DATA|READ_ATTRIBUTES|SYNCHRONIZE
        body.appendLE32(0)                     // FileAttributes
        body.appendLE32(0x0000_0007)           // ShareAccess: READ|WRITE|DELETE
        body.appendLE32(1)                     // CreateDisposition: FILE_OPEN
        body.appendLE32(directory ? 0x1 : 0x40) // DIRECTORY_FILE / NON_DIRECTORY_FILE
        body.appendLE16(120)                   // NameOffset（64 头 + 56）
        body.appendLE16(UInt16(name.utf16.count * 2))
        body.appendLE32(0)                     // CreateContextsOffset
        body.appendLE32(0)                     // CreateContextsLength
        body.appendUTF16LE(name)
        let response = try requestLocked(.create, body: body, operation: "打开 \(path)")
        try checkStatus(response.status, operation: "打开", path: path)
        let reader = ByteReader(bytes: response.body)
        guard response.body.count >= 88 else {
            throw NetworkShareError.protocolError("CREATE 响应截断")
        }
        let size = Int64(bitPattern: try reader.le64(at: 48))
        let attributes = try reader.le32(at: 56)
        let fileID = try reader.slice(at: 64, count: 16)
        return OpenHandle(fileID: fileID, size: size, attributes: attributes)
    }

    private func closeQuietly(_ fileID: [UInt8]) {
        var body = Data()
        body.appendLE16(24)                    // StructureSize
        body.appendLE16(0)                     // Flags
        body.appendLE32(0)                     // Reserved
        body.append(contentsOf: fileID)
        do {
            _ = try requestLocked(.close, body: body, operation: "关闭句柄")
        } catch {
            // 关闭失败说明连接已不可靠，断开让下次操作重连。
            disconnectLocked()
        }
    }

    private func listLocked(path: String) throws -> [NetworkShareEntry] {
        let relative = try smbRelativePath(path)
        let full = joinedSharePath(config.rootPath, relative)
        let handle = try openLocked(path: full, directory: true)
        var entries: [NetworkShareEntry] = []
        var firstRound = true
        var rounds = 0
        do {
            while true {
                rounds += 1
                guard rounds <= 10000 else {
                    throw NetworkShareError.protocolError("QUERY_DIRECTORY 轮次异常过多")
                }
                var body = Data()
                body.appendLE16(33)            // StructureSize
                body.append(3)                 // FileBothDirectoryInformation
                body.append(firstRound ? 0x01 : 0) // RESTART_SCANS 仅首轮
                body.appendLE32(0)             // FileIndex
                body.append(contentsOf: handle.fileID)
                body.appendLE16(96)            // FileNameOffset（64 头 + 32）
                body.appendLE16(2)             // FileNameLength（"*"）
                body.appendLE32(65536)         // OutputBufferLength
                body.appendUTF16LE("*")
                firstRound = false
                let response = try requestLocked(
                    .queryDirectory, body: body, operation: "列目录 \(path)")
                if response.status == 0x8000_0006 { break }  // STATUS_NO_MORE_FILES
                try checkStatus(response.status, operation: "列目录", path: path)
                let reader = ByteReader(bytes: response.body)
                guard response.body.count >= 8 else {
                    throw NetworkShareError.protocolError("QUERY_DIRECTORY 响应截断")
                }
                let bufferOffset = Int(try reader.le16(at: 2))
                let bufferLength = Int(try reader.le32(at: 4))
                if bufferLength == 0 { break }
                let buffer = try reader.slice(at: bufferOffset - 64, count: bufferLength)
                let entriesBefore = entries.count
                var position = 0
                var guardCount = 0
                while true {
                    guardCount += 1
                    guard guardCount <= 100000 else {
                        throw NetworkShareError.protocolError("目录条目链异常")
                    }
                    let entryReader = ByteReader(bytes: buffer)
                    let nextOffset = Int(try entryReader.le32(at: position))
                    let endOfFile = Int64(bitPattern: try entryReader.le64(at: position + 40))
                    let attributes = try entryReader.le32(at: position + 56)
                    let nameLength = Int(try entryReader.le32(at: position + 60))
                    let nameBytes = try entryReader.slice(
                        at: position + 94, count: nameLength)
                    let name = ByteReader.utf16LEString(nameBytes)
                    if name != "." && name != ".." && !name.isEmpty {
                        let isDirectory = attributes & 0x10 != 0
                        var entryPath = relative.isEmpty ? name : relative + "/" + name
                        if isDirectory { entryPath += "/" }
                        entries.append(NetworkShareEntry(
                            path: entryPath, name: name, isDirectory: isDirectory,
                            size: isDirectory ? nil : endOfFile))
                    }
                    if nextOffset == 0 { break }
                    guard nextOffset >= 94 else {
                        throw NetworkShareError.protocolError(
                            "目录条目 NextEntryOffset 异常（\(nextOffset)）")
                    }
                    position += nextOffset
                    guard position < buffer.count else {
                        throw NetworkShareError.protocolError("目录条目链越界")
                    }
                }
                if entries.count == entriesBefore && bufferLength > 0 {
                    // 本轮只有 . / .. 时继续下一轮；靠 NO_MORE_FILES 收尾。
                    continue
                }
            }
        } catch {
            closeQuietly(handle.fileID)
            throw error
        }
        closeQuietly(handle.fileID)
        return entries.sorted {
            ($0.isDirectory ? 0 : 1, $0.name.lowercased())
                < ($1.isDirectory ? 0 : 1, $1.name.lowercased())
        }
    }

    private func downloadLocked(path: String, maxBytes: Int64?,
                                sink: (Data) throws -> Void) throws -> Int64 {
        let full = try fullPath(path)
        let handle = try openLocked(path: full, directory: false)
        var total: Int64 = 0
        do {
            if handle.size == 0 {
                throw NetworkShareError.emptyFile(path)
            }
            if let maxBytes, handle.size > maxBytes {
                throw NetworkShareError.fileTooLarge(
                    "\(path) 共 \(handle.size) 字节，超过上限 \(maxBytes)")
            }
            var offset: Int64 = 0
            while offset < handle.size {
                // 单次 READ 受读块大小与可用 credit 双重限制（2.1 下每个 credit
                // 最多覆盖 64 KiB 载荷），否则服务器会拒绝多 credit 请求。
                let creditCap = dialect == 0x0202 ? readChunk : max(1, credits) * 65536
                let wanted = Int(min(Int64(min(readChunk, creditCap)), handle.size - offset))
                var body = Data()
                body.appendLE16(49)            // StructureSize
                body.append(0)                 // Padding
                body.append(0)                 // Flags
                body.appendLE32(UInt32(wanted)) // Length
                body.appendLE64(UInt64(offset)) // Offset
                body.append(contentsOf: handle.fileID)
                body.appendLE32(0)             // MinimumCount
                body.appendLE32(0)             // Channel
                body.appendLE32(0)             // RemainingBytes
                body.appendLE16(0)             // ReadChannelInfoOffset
                body.appendLE16(0)             // ReadChannelInfoLength
                let response = try requestLocked(.read, body: body, operation: "读取 \(path)",
                                                 creditLength: wanted)
                if response.status == 0xC000_0011 { break }  // STATUS_END_OF_FILE
                try checkStatus(response.status, operation: "读取", path: path)
                let reader = ByteReader(bytes: response.body)
                guard response.body.count >= 16 else {
                    throw NetworkShareError.protocolError("READ 响应截断")
                }
                let dataOffset = Int(response.body[2])
                let dataLength = Int(try reader.le32(at: 4))
                guard dataLength > 0 else {
                    throw NetworkShareError.protocolError(
                        "READ 在偏移 \(offset) 返回 0 字节，文件应有 \(handle.size) 字节")
                }
                let data = try reader.slice(at: dataOffset - 64, count: dataLength)
                try sink(Data(data))
                offset += Int64(dataLength)
                total += Int64(dataLength)
                if let maxBytes, total > maxBytes {
                    throw NetworkShareError.fileTooLarge(
                        "\(path) 超过上限 \(maxBytes) 字节")
                }
            }
            guard total == handle.size else {
                throw NetworkShareError.protocolError(
                    "下载不完整：\(path) 期望 \(handle.size) 字节，实际 \(total)")
            }
        } catch {
            closeQuietly(handle.fileID)
            throw error
        }
        closeQuietly(handle.fileID)
        return total
    }

    // MARK: 报文收发

    /// creditLength：本次请求按协议参与计费的载荷长度（READ 的 Length）；
    /// nil 时按整包长度算。
    private func requestLocked(_ command: Command, body: Data,
                               operation: String,
                               creditLength: Int? = nil) throws -> Response {
        guard let socket else { throw NetworkShareError.connectionLost }
        // SMB 2.0.2 该字段保留必须为 0；2.1 多 credit 规则：每 64 KiB 计 1，
        // 即 1 + (Length - 1) / 65536。否则 >64 KiB 的 READ 会被服务器
        // 以 STATUS_INVALID_PARAMETER 拒绝。
        let payloadLength = creditLength ?? (64 + body.count)
        let charge: UInt16
        if dialect == 0x0202 {
            charge = 0
        } else {
            charge = UInt16(clamping: 1 + max(0, payloadLength - 1) / 65536)
        }
        var packet = Data()
        packet.append(contentsOf: [0xFE, 0x53, 0x4D, 0x42])  // "\xFESMB"
        packet.appendLE16(64)                  // StructureSize
        packet.appendLE16(charge)              // CreditCharge
        packet.appendLE32(0)                   // Status / ChannelSequence
        packet.appendLE16(command.rawValue)
        packet.appendLE16(64)                  // CreditRequest
        packet.appendLE32(0)                   // Flags
        packet.appendLE32(0)                   // NextCommand
        packet.appendLE64(messageID)
        messageID += 1
        packet.appendLE32(0)                   // Reserved
        packet.appendLE32(treeID)
        packet.appendLE64(sessionID)
        packet.appendZeros(16)                 // Signature（不签名）
        packet.append(body)
        var frame = Data()
        frame.appendBE32(UInt32(packet.count))
        frame.append(packet)
        try socket.sendAll(frame)
        // 读响应；STATUS_PENDING 的中间响应跳过继续等最终响应。
        while true {
            let header = try socket.recvExact(4)
            let length = Int(header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) } & 0x00FF_FFFF)
            guard length >= 64, length <= 64 * 1024 * 1024 else {
                throw NetworkShareError.protocolError(
                    "\(operation)响应长度异常（\(length)）")
            }
            let packetData = try socket.recvExact(length)
            let bytes = [UInt8](packetData)
            if bytes[0] == 0xFF, bytes[1] == 0x53, bytes[2] == 0x4D, bytes[3] == 0x42 {
                throw NetworkShareError.protocolError(
                    "服务器只回 SMB1，本实现只支持 SMB2（检查服务器是否禁用了 SMB2）")
            }
            guard bytes[0] == 0xFE, bytes[1] == 0x53, bytes[2] == 0x4D, bytes[3] == 0x42 else {
                throw NetworkShareError.protocolError("\(operation)响应不是 SMB2 报文")
            }
            let reader = ByteReader(bytes: bytes)
            let status = try reader.le32(at: 8)
            if status == 0x0000_0103 { continue }  // STATUS_PENDING
            // 最终响应里服务器授予的 credit；更新可用额度供后续多 credit READ 使用。
            let granted = Int(try reader.le16(at: 14))
            credits = max(1, credits - Int(charge) + granted)
            let responseCommand = try reader.le16(at: 12)
            guard responseCommand == command.rawValue else {
                throw NetworkShareError.protocolError(
                    "\(operation)响应命令不匹配（\(responseCommand)）")
            }
            let nextCommand = Int(try reader.le32(at: 20))
            let segmentEnd = (nextCommand > 64 && nextCommand <= bytes.count)
                ? nextCommand : bytes.count
            return Response(
                status: status,
                body: Array(bytes[64..<segmentEnd]),
                sessionID: try reader.le64(at: 40),
                treeID: try reader.le32(at: 36))
        }
    }

    private func checkStatus(_ status: UInt32, operation: String,
                             path: String? = nil) throws {
        switch status {
        case 0:
            return
        case 0xC000_006D:
            throw NetworkShareError.authenticationFailed("账号或密码不对，或访客登录被禁用")
        case 0xC000_0022:
            throw NetworkShareError.accessDenied(path ?? config.share)
        case 0xC000_0034, 0xC000_003A:
            throw NetworkShareError.notFound(path ?? operation)
        case 0xC000_00CC:
            throw NetworkShareError.shareNotFound(config.share)
        default:
            throw NetworkShareError.smbStatus(code: status, operation: operation)
        }
    }
}

// MARK: - SMB 音乐源

/// SMB 共享音乐源（只读）。search 查扫描索引；streamURL 整首下载到
/// 缓存后播本地文件。符合 CloudMusicSource，可与 WebDAV 源同面接入。
public actor SMBMusicSource: CloudMusicSource {
    public nonisolated let id: String
    public nonisolated let configuration: SMBShareConfiguration
    private let client: SMB2Client
    private var indexTracks: [Track] = []

    public init(configuration: SMBShareConfiguration,
                sourceID: String = "smb") throws {
        let config = try Self.validated(configuration)
        self.id = sourceID
        self.configuration = config
        self.client = SMB2Client(config: config)
    }

    public init(host: String, share: String, username: String = "",
                password: String = "", domain: String = "",
                port: Int = 445, rootPath: String = "",
                sourceID: String = "smb") throws {
        let config = try Self.validated(SMBShareConfiguration(
            host: host, share: share, username: username,
            password: password, domain: domain, port: port,
            rootPath: rootPath))
        self.id = sourceID
        self.configuration = config
        self.client = SMB2Client(config: config)
    }

    private static func validated(
        _ configuration: SMBShareConfiguration
    ) throws -> SMBShareConfiguration {
        var config = configuration
        config.host = config.host.trimmingCharacters(in: .whitespacesAndNewlines)
        config.share = config.share.trimmingCharacters(
            in: CharacterSet(charactersIn: " /\\"))
        guard !config.host.isEmpty else {
            throw NetworkShareError.invalidConfiguration("SMB 主机不能为空")
        }
        guard !config.host.contains("/"), !config.host.contains("\\"),
              !config.host.contains(" ") else {
            throw NetworkShareError.invalidConfiguration(
                "SMB 主机只填 IP 或主机名，不要带路径：\(config.host)")
        }
        guard !config.share.isEmpty else {
            throw NetworkShareError.invalidConfiguration("SMB 共享名不能为空")
        }
        guard !config.share.contains("/"), !config.share.contains("\\") else {
            throw NetworkShareError.invalidConfiguration(
                "共享名只填共享本身，子目录填到 rootPath：\(config.share)")
        }
        guard (1...65535).contains(config.port) else {
            throw NetworkShareError.invalidConfiguration("端口不对：\(config.port)")
        }
        config.rootPath = try normalizedSharePath(config.rootPath)
        return config
    }

    public func ping() async throws {
        let client = self.client
        try await runBlocking { try client.ping() }
    }

    public func search(_ query: String) async throws -> [Track] {
        filterShareIndex(indexTracks, query: query)
    }

    public func streamURL(for track: Track) async throws -> URL {
        try await shareStreamURL(client: client, sourceID: id, track: track)
    }

    public func downloadData(for track: Track) async throws -> Data {
        try await shareDownloadData(client: client, sourceID: id, track: track)
    }

    public func downloadFile(for track: Track, to destination: URL) async throws -> String? {
        try await shareDownloadFile(client: client, sourceID: id,
                                    track: track, to: destination)
    }

    public func coverData(for track: Track) async -> Data? {
        await shareCoverData(client: client, track: track)
    }

    public func lyrics(for track: Track) async -> Lyrics? {
        await shareLyrics(client: client, track: track)
    }

    public func list(path: String) async throws -> [WebDAVEntry] {
        let client = self.client
        let entries = try await runBlocking { try client.list(path: path) }
        return entries.map {
            WebDAVEntry(path: $0.path, name: $0.name,
                        isDirectory: $0.isDirectory, size: $0.size)
        }
    }

    public func track(for entry: WebDAVEntry) async -> Track {
        makeShareTrack(sourceID: id, entry: NetworkShareEntry(
            path: entry.path, name: entry.name,
            isDirectory: entry.isDirectory, size: entry.size))
    }

    @discardableResult
    public func scan(roots: [String]) async -> CloudScanResult {
        let result = await scanShare(client: client, sourceID: id, roots: roots)
        if result.isComplete { indexTracks = result.tracks }
        return result
    }

    public func setIndex(_ tracks: [Track]) { indexTracks = tracks }
    public var indexedTracks: [Track] { indexTracks }
}

// MARK: - XDR（RFC 4506）与 ONC RPC（RFC 5531）最小实现

private struct XDRWriter {
    var data = Data()
    mutating func u32(_ value: UInt32) { data.appendBE32(value) }
    mutating func u64(_ value: UInt64) { data.appendBE64(value) }
    mutating func bool(_ value: Bool) { u32(value ? 1 : 0) }
    mutating func opaque(_ bytes: [UInt8]) {
        u32(UInt32(bytes.count))
        data.append(contentsOf: bytes)
        let padding = (4 - bytes.count % 4) % 4
        if padding > 0 { data.appendZeros(padding) }
    }
    mutating func fixedOpaque(_ bytes: [UInt8]) {
        data.append(contentsOf: bytes)
        let padding = (4 - bytes.count % 4) % 4
        if padding > 0 { data.appendZeros(padding) }
    }
    mutating func string(_ value: String) {
        opaque(Array(value.utf8))
    }
}

private extension ByteReader {
    mutating func xdrU32() throws -> UInt32 { try readBE32() }
    mutating func xdrU64() throws -> UInt64 { try readBE64() }
    mutating func xdrBool() throws -> Bool { try readBE32() != 0 }
    mutating func xdrOpaque() throws -> [UInt8] {
        let length = Int(try readBE32())
        guard length <= 64 * 1024 * 1024 else {
            throw NetworkShareError.protocolError("XDR opaque 长度异常（\(length)）")
        }
        let bytes = try readBytes(length, "XDR opaque")
        let padding = (4 - length % 4) % 4
        if padding > 0 { try skip(padding, "XDR 填充") }
        return bytes
    }
    mutating func xdrFixedOpaque(_ count: Int) throws -> [UInt8] {
        let bytes = try readBytes(count, "XDR 定长数据")
        let padding = (4 - count % 4) % 4
        if padding > 0 { try skip(padding, "XDR 填充") }
        return bytes
    }
    mutating func xdrString() throws -> String {
        String(decoding: try xdrOpaque(), as: UTF8.self)
    }
}

private final class RPCClient {
    private enum Transport {
        case udp(UDPSocket)
        case tcp(TCPSocket)
    }
    private let transport: Transport
    private var xid: UInt32

    init(host: String, port: Int, useTCP: Bool) throws {
        if useTCP {
            transport = .tcp(try TCPSocket(host: host, port: port, ioTimeout: 30))
        } else {
            transport = .udp(try UDPSocket(host: host, port: port, ioTimeout: 5))
        }
        let seed = randomBytes(4)
        xid = UInt32(seed[0]) << 24 | UInt32(seed[1]) << 16
            | UInt32(seed[2]) << 8 | UInt32(seed[3])
    }

    func close() {
        switch transport {
        case let .udp(socket): socket.closeSocket()
        case let .tcp(socket): socket.closeSocket()
        }
    }

    /// 发起一次 RPC 调用，返回定位到结果字段的读器。
    /// authSys 为 nil 时用 AUTH_NONE，否则 AUTH_SYS（uid/gid）。
    func call(program: UInt32, version: UInt32, procedure: UInt32,
              authSys: (uid: UInt32, gid: UInt32)?, args: Data,
              operation: String) throws -> ByteReader {
        xid &+= 1
        let callXID = xid
        var writer = XDRWriter()
        writer.u32(callXID)
        writer.u32(0)                          // CALL
        writer.u32(2)                          // RPC 版本
        writer.u32(program)
        writer.u32(version)
        writer.u32(procedure)
        if let authSys {
            var credential = XDRWriter()
            credential.u32(UInt32(truncatingIfNeeded:
                Int(Date().timeIntervalSince1970)))  // stamp
            credential.string("echonest")      // machinename
            credential.u32(authSys.uid)
            credential.u32(authSys.gid)
            credential.u32(0)                  // 附加组数
            writer.u32(1)                      // AUTH_SYS
            writer.opaque([UInt8](credential.data))
        } else {
            writer.u32(0)                      // AUTH_NONE
            writer.opaque([])
        }
        writer.u32(0)                          // verifier: AUTH_NONE
        writer.opaque([])
        writer.data.append(args)
        let reply = try exchange(writer.data, xid: callXID, operation: operation)
        return try parseReply(reply, xid: callXID, operation: operation)
    }

    private func exchange(_ payload: Data, xid: UInt32,
                          operation: String) throws -> Data {
        switch transport {
        case let .tcp(socket):
            var frame = Data()
            frame.appendBE32(0x8000_0000 | UInt32(payload.count))
            frame.append(payload)
            try socket.sendAll(frame)
            var assembled = Data()
            while true {
                let header = try socket.recvExact(4)
                let value = header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
                let length = Int(value & 0x7FFF_FFFF)
                guard length <= 64 * 1024 * 1024,
                      assembled.count + length <= 64 * 1024 * 1024 else {
                    throw NetworkShareError.protocolError(
                        "\(operation)响应长度异常（\(length)）")
                }
                if length > 0 {
                    assembled.append(try socket.recvExact(length))
                }
                if value & 0x8000_0000 != 0 { break }
            }
            return assembled
        case let .udp(socket):
            // UDP 无连接保证：同 xid 重发最多 3 次，忽略 xid 不匹配的迟到包。
            for _ in 0..<3 {
                try socket.sendDatagram(payload)
                while true {
                    do {
                        let datagram = try socket.recvDatagram()
                        guard datagram.count >= 4 else { continue }
                        let replyXID = [UInt8](datagram.prefix(4))
                            .reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
                        if replyXID == xid { return datagram }
                    } catch let error as NetworkShareError {
                        if case .timedOut = error { break }
                        throw error
                    }
                }
            }
            throw NetworkShareError.timedOut(operation: operation)
        }
    }

    private func parseReply(_ data: Data, xid: UInt32,
                            operation: String) throws -> ByteReader {
        var reader = ByteReader(data)
        let replyXID = try reader.xdrU32()
        guard replyXID == xid else {
            throw NetworkShareError.protocolError("\(operation)响应 xid 不匹配")
        }
        let messageType = try reader.xdrU32()
        guard messageType == 1 else {
            throw NetworkShareError.protocolError("\(operation)响应不是 RPC REPLY")
        }
        let replyStat = try reader.xdrU32()
        if replyStat == 1 {                    // MSG_DENIED
            let rejectStat = try reader.xdrU32()
            if rejectStat == 0 {
                let low = try reader.xdrU32()
                let high = try reader.xdrU32()
                throw NetworkShareError.rpcError(
                    "\(operation)：服务器 RPC 版本不匹配（支持 \(low)–\(high)）")
            }
            let authStat = try reader.xdrU32()
            if authStat == 5 {                 // AUTH_TOOWEAK
                throw NetworkShareError.authenticationFailed(
                    "服务器要求 Kerberos 等强鉴权，AUTH_SYS 被拒（\(operation)）")
            }
            throw NetworkShareError.authenticationFailed(
                "\(operation)鉴权被拒（auth_stat \(authStat)）")
        }
        guard replyStat == 0 else {
            throw NetworkShareError.protocolError(
                "\(operation)响应 reply_stat 异常（\(replyStat)）")
        }
        _ = try reader.xdrU32()                // verifier flavor
        _ = try reader.xdrOpaque()             // verifier body
        let acceptStat = try reader.xdrU32()
        switch acceptStat {
        case 0:
            return reader
        case 1:
            throw NetworkShareError.rpcError(
                "\(operation)：服务器未提供此 RPC 程序（可能只开 NFSv4）")
        case 2:
            let low = try reader.xdrU32()
            let high = try reader.xdrU32()
            throw NetworkShareError.rpcError(
                "\(operation)：程序版本不匹配（服务器支持 \(low)–\(high)）")
        case 3:
            throw NetworkShareError.rpcError("\(operation)：服务器不支持此过程")
        case 4:
            throw NetworkShareError.rpcError("\(operation)：参数无法解码")
        default:
            throw NetworkShareError.rpcError(
                "\(operation)：服务器系统错误（accept_stat \(acceptStat)）")
        }
    }
}

// MARK: - NFSv3 客户端（RFC 1813 最小只读子集）

private extension NetworkShareError {
    var isStaleHandle: Bool {
        if case let .nfsStatus(code, _) = self {
            return code == 70 || code == 10001  // ESTALE / BADHANDLE
        }
        return false
    }
}

private final class NFSClient: NetworkShareClient, @unchecked Sendable {
    private let config: NFSExportConfiguration
    private let lock = NSLock()
    private var mountRPC: RPCClient?
    private var nfsRPC: RPCClient?
    private var baseHandle: [UInt8]?
    private var handleCache: [String: [UInt8]] = [:]
    private var readChunk: Int

    private struct FileAttr {
        let type: UInt32                       // 1 普通文件 / 2 目录
        let size: Int64
    }

    init(config: NFSExportConfiguration) {
        self.config = config
        self.readChunk = config.useTCP ? 262144 : 32768
    }

    // MARK: NetworkShareClient

    func ping() throws {
        try execute {
            guard let baseHandle else { throw NetworkShareError.connectionLost }
            _ = try getattrLocked(baseHandle)
        }
    }

    func list(path: String) throws -> [NetworkShareEntry] {
        try execute { try listLocked(path: path) }
    }

    func fileSize(path: String) throws -> Int64 {
        try execute {
            let handle = try resolveLocked(path: path)
            let attr = try getattrLocked(handle)
            if attr.type == 2 { throw NetworkShareError.isDirectory(path) }
            return attr.size
        }
    }

    @discardableResult
    func download(path: String, to destination: URL) throws -> Int64 {
        try execute {
            _ = FileManager.default.createFile(atPath: destination.path, contents: nil)
            let handle: FileHandle
            do {
                handle = try FileHandle(forWritingTo: destination)
            } catch {
                throw NetworkShareError.localIOError(
                    "打不开缓存文件 \(destination.lastPathComponent)：\(error.localizedDescription)")
            }
            defer { try? handle.close() }
            return try downloadLocked(path: path, maxBytes: nil) { data in
                do {
                    try handle.write(contentsOf: data)
                } catch {
                    throw NetworkShareError.localIOError(
                        "写缓存文件失败：\(error.localizedDescription)")
                }
            }
        }
    }

    func readData(path: String, maxBytes: Int) throws -> Data {
        try execute {
            var collected = Data()
            _ = try downloadLocked(path: path, maxBytes: Int64(maxBytes)) { data in
                collected.append(data)
            }
            return collected
        }
    }

    /// 串行化 + 懒挂载 + 断线/句柄失效时重挂重试一次。
    private func execute<T>(_ body: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        try ensureMountedLocked()
        do {
            return try body()
        } catch let error as NetworkShareError
            where error.isConnectionLost || error.isStaleHandle {
            disconnectLocked()
            try ensureMountedLocked()
            return try body()
        }
    }

    // MARK: 挂载

    private func disconnectLocked() {
        mountRPC?.close()
        nfsRPC?.close()
        mountRPC = nil
        nfsRPC = nil
        baseHandle = nil
        handleCache = [:]
    }

    /// 经 portmap 查端口：先用配置的传输（TCP/UDP），连不上或无响应
    /// 再换另一种传输试一次（有的 rpcbind 只开一种）。两种都失败才报错，
    /// 错误里带两次的真实原因。
    private func portmapGetPort(program: UInt32, version: UInt32,
                                name: String) throws -> Int {
        var failures: [String] = []
        for useTCP in [config.useTCP, !config.useTCP] {
            do {
                return try portmapQuery(program: program, version: version,
                                        name: name, useTCP: useTCP)
            } catch let error as NetworkShareError {
                // 程序未登记是确定性结论，换传输也不会变，直接抛。
                if case .rpcError = error { throw error }
                failures.append(
                    "\(useTCP ? "TCP" : "UDP")："
                    + "\((error as LocalizedError).errorDescription ?? "\(error)")")
            }
        }
        throw NetworkShareError.rpcError(
            "portmap 无响应（\(config.host):\(config.portmapPort)）："
            + failures.joined(separator: "；")
            + "。服务器可能关了 portmap（NFSv4-only）或防火墙拦了该端口；"
            + "可手填 mount/nfs 端口")
    }

    private func portmapQuery(program: UInt32, version: UInt32,
                              name: String, useTCP: Bool) throws -> Int {
        let portmap = try RPCClient(host: config.host, port: config.portmapPort,
                                    useTCP: useTCP)
        defer { portmap.close() }
        var args = XDRWriter()
        args.u32(program)
        args.u32(version)
        // 必须按本次尝试的传输（useTCP）查端口，不能用 config.useTCP：
        // 换传输重试时若还按原传输查，会拿到另一种协议的端口去连，必然失败。
        args.u32(useTCP ? 6 : 17)              // IPPROTO_TCP / UDP
        args.u32(0)
        var reader = try portmap.call(
            program: 100000, version: 2, procedure: 3,
            authSys: nil, args: args.data, operation: "查询 \(name) 端口")
        let port = try reader.xdrU32()
        guard port > 0, port <= 65535 else {
            throw NetworkShareError.rpcError(
                "portmap 未登记 \(name)（\(useTCP ? "TCP" : "UDP")）："
                + "服务可能未开启，或只支持 NFSv4")
        }
        return Int(port)
    }

    private func ensureMountedLocked() throws {
        if nfsRPC != nil, baseHandle != nil { return }
        disconnectLocked()
        do {
            let mountPort = try config.mountPort
                ?? portmapGetPort(program: 100005, version: 3, name: "mountd")
            let nfsPort = try config.nfsPort
                ?? portmapGetPort(program: 100003, version: 3, name: "nfsd")
            let mount = try RPCClient(host: config.host, port: mountPort,
                                      useTCP: config.useTCP)
            mountRPC = mount
            var args = XDRWriter()
            args.string(config.exportPath)
            var reader = try mount.call(
                program: 100005, version: 3, procedure: 1,
                authSys: (config.uid, config.gid), args: args.data,
                operation: "挂载导出 \(config.exportPath)")
            let status = try reader.xdrU32()
            if status != 0 {
                switch status {
                case 2:
                    throw NetworkShareError.exportNotFound(config.exportPath)
                case 1, 13:
                    throw NetworkShareError.accessDenied(
                        "导出 \(config.exportPath) 不对本机/此 uid 开放，"
                        + "检查服务器导出权限")
                default:
                    throw NetworkShareError.nfsStatus(
                        code: status, operation: "挂载导出")
                }
            }
            let rootHandle = try reader.xdrOpaque()
            guard !rootHandle.isEmpty, rootHandle.count <= 64 else {
                throw NetworkShareError.protocolError(
                    "MOUNT 返回的文件句柄异常（\(rootHandle.count) 字节）")
            }
            nfsRPC = try RPCClient(host: config.host, port: nfsPort,
                                   useTCP: config.useTCP)
            // rootPath 子目录作为源根；不存在会在此明确报错。
            var handle = rootHandle
            if !config.rootPath.isEmpty {
                for component in config.rootPath.split(separator: "/") {
                    handle = try lookupLocked(dir: handle, name: String(component)).handle
                }
            }
            baseHandle = handle
            // FSINFO 只用于调读块大小，失败用默认值，不掩盖主流程错误。
            if let preferred = try? fsinfoReadPreferredLocked(handle) {
                let cap = config.useTCP ? 1024 * 1024 : 32768
                readChunk = max(8192, min(Int(preferred), cap))
            }
        } catch let error as NetworkShareError {
            disconnectLocked()
            if config.useTCP,
               case let .connectionFailed(host, port, detail) = error {
                throw NetworkShareError.connectionFailed(
                    host: host, port: port,
                    detail: detail + "；该服务器的 mount/NFS 可能只支持 UDP，可改 useTCP=false 重试")
            }
            throw error
        } catch {
            disconnectLocked()
            throw error
        }
    }

    // MARK: NFS 过程

    private func nfsCall(procedure: UInt32, args: Data,
                         operation: String) throws -> ByteReader {
        guard let nfsRPC else { throw NetworkShareError.connectionLost }
        return try nfsRPC.call(
            program: 100003, version: 3, procedure: procedure,
            authSys: (config.uid, config.gid), args: args, operation: operation)
    }

    private func checkStatus(_ status: UInt32, operation: String,
                             path: String? = nil) throws {
        switch status {
        case 0:
            return
        case 2:
            throw NetworkShareError.notFound(path ?? operation)
        case 1, 13:
            throw NetworkShareError.accessDenied(path ?? operation)
        default:
            throw NetworkShareError.nfsStatus(code: status, operation: operation)
        }
    }

    private func parseFattr(_ reader: inout ByteReader) throws -> FileAttr {
        let type = try reader.xdrU32()
        _ = try reader.xdrU32()                // mode
        _ = try reader.xdrU32()                // nlink
        _ = try reader.xdrU32()                // uid
        _ = try reader.xdrU32()                // gid
        let size = Int64(bitPattern: try reader.xdrU64())
        _ = try reader.xdrU64()                // used
        _ = try reader.xdrU32()                // rdev major
        _ = try reader.xdrU32()                // rdev minor
        _ = try reader.xdrU64()                // fsid
        _ = try reader.xdrU64()                // fileid
        for _ in 0..<6 { _ = try reader.xdrU32() }  // atime/mtime/ctime
        return FileAttr(type: type, size: size)
    }

    private func parsePostOpAttr(_ reader: inout ByteReader) throws -> FileAttr? {
        guard try reader.xdrBool() else { return nil }
        return try parseFattr(&reader)
    }

    private func getattrLocked(_ handle: [UInt8]) throws -> FileAttr {
        var args = XDRWriter()
        args.opaque(handle)
        var reader = try nfsCall(procedure: 1, args: args.data, operation: "GETATTR")
        try checkStatus(try reader.xdrU32(), operation: "GETATTR")
        return try parseFattr(&reader)
    }

    private func lookupLocked(dir: [UInt8], name: String)
        throws -> (handle: [UInt8], attr: FileAttr?) {
        var args = XDRWriter()
        args.opaque(dir)
        args.string(name)
        var reader = try nfsCall(procedure: 3, args: args.data,
                                 operation: "查找 \(name)")
        try checkStatus(try reader.xdrU32(), operation: "查找", path: name)
        let handle = try reader.xdrOpaque()
        let attr = try parsePostOpAttr(&reader)
        _ = try parsePostOpAttr(&reader)       // 目录属性
        return (handle, attr)
    }

    /// 相对源根路径 -> 文件句柄（逐级 LOOKUP，目录句柄缓存）。
    private func resolveLocked(path: String) throws -> [UInt8] {
        let relative = try normalizedSharePath(path)
        if relative.isEmpty {
            guard let baseHandle else { throw NetworkShareError.connectionLost }
            return baseHandle
        }
        if let cached = handleCache[relative] { return cached }
        guard var handle = baseHandle else {
            throw NetworkShareError.connectionLost
        }
        var walked = ""
        for component in relative.split(separator: "/") {
            let name = String(component)
            walked = walked.isEmpty ? name : walked + "/" + name
            if let cached = handleCache[walked] {
                handle = cached
                continue
            }
            handle = try lookupLocked(dir: handle, name: name).handle
            handleCache[walked] = handle
        }
        return handle
    }

    private func fsinfoReadPreferredLocked(_ handle: [UInt8]) throws -> UInt32 {
        var args = XDRWriter()
        args.opaque(handle)
        var reader = try nfsCall(procedure: 19, args: args.data, operation: "FSINFO")
        try checkStatus(try reader.xdrU32(), operation: "FSINFO")
        _ = try parsePostOpAttr(&reader)
        _ = try reader.xdrU32()                // rtmax
        return try reader.xdrU32()             // rtpref
    }

    private func listLocked(path: String) throws -> [NetworkShareEntry] {
        let relative = try normalizedSharePath(path)
        let dirHandle = try resolveLocked(path: relative)
        var entries: [NetworkShareEntry] = []
        var cookie: UInt64 = 0
        var verifier: [UInt8] = [UInt8](repeating: 0, count: 8)
        var rounds = 0
        while true {
            rounds += 1
            guard rounds <= 10000 else {
                throw NetworkShareError.protocolError("READDIRPLUS 轮次异常过多")
            }
            var args = XDRWriter()
            args.opaque(dirHandle)
            args.u64(cookie)
            args.fixedOpaque(verifier)
            args.u32(32768)                    // dircount
            args.u32(config.useTCP ? 262144 : 32768)  // maxcount
            var reader = try nfsCall(procedure: 17, args: args.data,
                                     operation: "列目录 \(path)")
            try checkStatus(try reader.xdrU32(), operation: "列目录", path: path)
            _ = try parsePostOpAttr(&reader)   // 目录属性
            verifier = try reader.xdrFixedOpaque(8)
            var roundEntries = 0
            while try reader.xdrBool() {
                _ = try reader.xdrU64()        // fileid
                let name = try reader.xdrString()
                cookie = try reader.xdrU64()
                let attr = try parsePostOpAttr(&reader)
                let hasHandle = try reader.xdrBool()
                var entryHandle: [UInt8]?
                if hasHandle { entryHandle = try reader.xdrOpaque() }
                roundEntries += 1
                if name == "." || name == ".." || name.isEmpty { continue }
                var entryPath = relative.isEmpty ? name : relative + "/" + name
                let resolvedAttr: FileAttr
                if let attr {
                    resolvedAttr = attr
                } else if let entryHandle {
                    resolvedAttr = try getattrLocked(entryHandle)
                } else {
                    resolvedAttr = try lookupLocked(dir: dirHandle, name: name).attr
                        ?? getattrLocked(try lookupLocked(dir: dirHandle, name: name).handle)
                }
                let isDirectory = resolvedAttr.type == 2
                if isDirectory { entryPath += "/" }
                if let entryHandle {
                    handleCache[relative.isEmpty ? name : relative + "/" + name]
                        = entryHandle
                }
                entries.append(NetworkShareEntry(
                    path: entryPath, name: name, isDirectory: isDirectory,
                    size: isDirectory ? nil : resolvedAttr.size))
            }
            let eof = try reader.xdrBool()
            if eof { break }
            guard roundEntries > 0 else {
                throw NetworkShareError.protocolError(
                    "READDIRPLUS 未返回条目且未结束（\(path)）")
            }
        }
        return entries.sorted {
            ($0.isDirectory ? 0 : 1, $0.name.lowercased())
                < ($1.isDirectory ? 0 : 1, $1.name.lowercased())
        }
    }

    private func downloadLocked(path: String, maxBytes: Int64?,
                                sink: (Data) throws -> Void) throws -> Int64 {
        let handle = try resolveLocked(path: path)
        let attr = try getattrLocked(handle)
        if attr.type == 2 { throw NetworkShareError.isDirectory(path) }
        if attr.size == 0 { throw NetworkShareError.emptyFile(path) }
        if let maxBytes, attr.size > maxBytes {
            throw NetworkShareError.fileTooLarge(
                "\(path) 共 \(attr.size) 字节，超过上限 \(maxBytes)")
        }
        var offset: Int64 = 0
        var total: Int64 = 0
        while offset < attr.size {
            let wanted = Int(min(Int64(readChunk), attr.size - offset))
            var args = XDRWriter()
            args.opaque(handle)
            args.u64(UInt64(offset))
            args.u32(UInt32(wanted))
            var reader = try nfsCall(procedure: 6, args: args.data,
                                     operation: "读取 \(path)")
            try checkStatus(try reader.xdrU32(), operation: "读取", path: path)
            _ = try parsePostOpAttr(&reader)
            let count = Int(try reader.xdrU32())
            let eof = try reader.xdrBool()
            let data = try reader.xdrOpaque()
            guard data.count == count else {
                throw NetworkShareError.protocolError(
                    "READ 数据长度不一致（声明 \(count)，实际 \(data.count)）")
            }
            if data.isEmpty {
                if eof { break }
                throw NetworkShareError.protocolError(
                    "READ 在偏移 \(offset) 返回 0 字节，文件应有 \(attr.size) 字节")
            }
            try sink(Data(data))
            offset += Int64(data.count)
            total += Int64(data.count)
            if let maxBytes, total > maxBytes {
                throw NetworkShareError.fileTooLarge(
                    "\(path) 超过上限 \(maxBytes) 字节")
            }
            if eof { break }
        }
        guard total == attr.size else {
            throw NetworkShareError.protocolError(
                "下载不完整：\(path) 期望 \(attr.size) 字节，实际 \(total)")
        }
        return total
    }
}

// MARK: - NFS 音乐源

/// NFS 导出音乐源（只读，NFSv3）。search 查扫描索引；streamURL
/// 整首下载到缓存后播本地文件。符合 CloudMusicSource。
public actor NFSMusicSource: CloudMusicSource {
    public nonisolated let id: String
    public nonisolated let configuration: NFSExportConfiguration
    private let client: NFSClient
    private var indexTracks: [Track] = []

    public init(configuration: NFSExportConfiguration,
                sourceID: String = "nfs") throws {
        let config = try Self.validated(configuration)
        self.id = sourceID
        self.configuration = config
        self.client = NFSClient(config: config)
    }

    public init(host: String, exportPath: String, rootPath: String = "",
                useTCP: Bool = true, uid: UInt32 = 1000, gid: UInt32 = 1000,
                sourceID: String = "nfs") throws {
        let config = try Self.validated(NFSExportConfiguration(
            host: host, exportPath: exportPath, rootPath: rootPath,
            useTCP: useTCP, uid: uid, gid: gid))
        self.id = sourceID
        self.configuration = config
        self.client = NFSClient(config: config)
    }

    private static func validated(
        _ configuration: NFSExportConfiguration
    ) throws -> NFSExportConfiguration {
        var config = configuration
        config.host = config.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !config.host.isEmpty else {
            throw NetworkShareError.invalidConfiguration("NFS 主机不能为空")
        }
        guard !config.host.contains("/"), !config.host.contains(" ") else {
            throw NetworkShareError.invalidConfiguration(
                "NFS 主机只填 IP 或主机名，不要带路径：\(config.host)")
        }
        config.exportPath = config.exportPath
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !config.exportPath.isEmpty else {
            throw NetworkShareError.invalidConfiguration("NFS 导出路径不能为空")
        }
        if !config.exportPath.hasPrefix("/") {
            config.exportPath = "/" + config.exportPath
        }
        while config.exportPath.count > 1 && config.exportPath.hasSuffix("/") {
            config.exportPath.removeLast()
        }
        for port in [config.portmapPort, config.mountPort, config.nfsPort]
            .compactMap({ $0 }) {
            guard (1...65535).contains(port) else {
                throw NetworkShareError.invalidConfiguration("端口不对：\(port)")
            }
        }
        config.rootPath = try normalizedSharePath(config.rootPath)
        return config
    }

    public func ping() async throws {
        let client = self.client
        try await runBlocking { try client.ping() }
    }

    public func search(_ query: String) async throws -> [Track] {
        filterShareIndex(indexTracks, query: query)
    }

    public func streamURL(for track: Track) async throws -> URL {
        try await shareStreamURL(client: client, sourceID: id, track: track)
    }

    public func downloadData(for track: Track) async throws -> Data {
        try await shareDownloadData(client: client, sourceID: id, track: track)
    }

    public func downloadFile(for track: Track, to destination: URL) async throws -> String? {
        try await shareDownloadFile(client: client, sourceID: id,
                                    track: track, to: destination)
    }

    public func coverData(for track: Track) async -> Data? {
        await shareCoverData(client: client, track: track)
    }

    public func lyrics(for track: Track) async -> Lyrics? {
        await shareLyrics(client: client, track: track)
    }

    public func list(path: String) async throws -> [WebDAVEntry] {
        let client = self.client
        let entries = try await runBlocking { try client.list(path: path) }
        return entries.map {
            WebDAVEntry(path: $0.path, name: $0.name,
                        isDirectory: $0.isDirectory, size: $0.size)
        }
    }

    public func track(for entry: WebDAVEntry) async -> Track {
        makeShareTrack(sourceID: id, entry: NetworkShareEntry(
            path: entry.path, name: entry.name,
            isDirectory: entry.isDirectory, size: entry.size))
    }

    @discardableResult
    public func scan(roots: [String]) async -> CloudScanResult {
        let result = await scanShare(client: client, sourceID: id, roots: roots)
        if result.isComplete { indexTracks = result.tracks }
        return result
    }

    public func setIndex(_ tracks: [Track]) { indexTracks = tracks }
    public var indexedTracks: [Track] { indexTracks }
}

extension SMBMusicSource: ServerMusicSource {
    public func searchCatalog(_ query: String) async throws -> SearchCatalog {
        SearchCatalog(tracks: try await search(query))
    }
    public func randomSongs(limit: Int) async throws -> [Track] {
        let result = await scan(roots: [""])
        return Array(result.tracks.shuffled().prefix(limit))
    }
}
extension NFSMusicSource: ServerMusicSource {
    public func searchCatalog(_ query: String) async throws -> SearchCatalog {
        SearchCatalog(tracks: try await search(query))
    }
    public func randomSongs(limit: Int) async throws -> [Track] {
        let result = await scan(roots: [""])
        return Array(result.tracks.shuffled().prefix(limit))
    }
}
