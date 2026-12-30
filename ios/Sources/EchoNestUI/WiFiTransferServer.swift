import Foundation
import Network
import Combine
#if canImport(Darwin)
import Darwin
#endif

/// Wi-Fi 传歌：手机开一个局域网 HTTP 服务器，电脑浏览器打开页面选歌上传，
/// 文件直接存进 ImportedMusic 目录（与本地导入同一曲库），存好后回调。
///
/// 用法：
/// ```swift
/// @StateObject var wifi = WiFiTransferServer()
/// wifi.start { urls in /* 主线程回调，已保存的文件 URL，刷新曲库 */ }
/// // 界面显示 wifi.urlText（http://局域网IP:端口），离开页面 wifi.stop()
/// ```
/// 说明：
/// - 优先用 8080 端口，被占时自动换系统分配的空闲端口，实际端口以 urlText 为准。
/// - `isRunning == true` 但 `urlText` 为空 = 服务器已开但没检测到局域网地址
///   （没连 Wi-Fi），界面应提示先连 Wi-Fi；连上后 urlText 会自动更新。
/// - 只接受音频文件和 .lrc 歌词（与本地导入同一套格式），其余在上传页里报不支持。
/// - 同名文件自动编号（歌名 2.mp3），不覆盖已有歌曲。
/// - 服务器只在 App 前台运行期间可用；stop 后所有连接断开。
/// - 需在 Info.plist 配 NSLocalNetworkUsageDescription，否则系统不给局域网权限。
@MainActor
public final class WiFiTransferServer: ObservableObject {
    /// 服务器是否已在监听（start 后要等真正监听成功才变 true，失败保持 false）。
    @Published public private(set) var isRunning = false
    /// 电脑浏览器要打开的地址，如 http://192.168.1.5:8080；未运行或无局域网地址时为空串。
    @Published public private(set) var urlText = ""
    /// 本次开启的 6 位访问码（地址里带 ?code=，无码 401）。
    @Published public private(set) var accessCode = ""

    private let core = Core()
    private var onFiles: (([URL]) -> Void)?
    private var activePort: UInt16?
    /// 每次 start/stop 自增，丢弃旧一轮监听的迟到回调。
    private var generation = 0
    private var retriedWithEphemeralPort = false

    public init() {}

    /// 开服务器。已在运行时只换回调，不重启监听。
    /// - Parameter onFiles: 每批上传存好后在主线程回调，参数是已保存文件的 URL（至少一个）。
    public func start(onFiles: @escaping ([URL]) -> Void) {
        self.onFiles = onFiles
        guard !isRunning, activePort == nil else { return }
        generation += 1
        accessCode = String(format: "%06d", Int.random(in: 0...999999))
        retriedWithEphemeralPort = false
        let gen = generation
        core.start(preferredPort: 8080, accessCode: accessCode,
                   onReady: { [weak self] port in
                       Task { @MainActor [weak self] in
                           guard let self, self.generation == gen else { return }
                           self.activePort = port
                           self.isRunning = true
                           self.refreshURLText()
                       }
                   },
                   onFailure: { [weak self] in
                       Task { @MainActor [weak self] in
                           guard let self, self.generation == gen else { return }
                           self.handleListenerFailure(gen: gen)
                       }
                   },
                   onPathChange: { [weak self] in
                       Task { @MainActor [weak self] in
                           guard let self, self.generation == gen, self.isRunning else { return }
                           self.refreshURLText()
                       }
                   },
                   onFiles: { [weak self] urls in
                       Task { @MainActor [weak self] in
                           self?.onFiles?(urls)
                       }
                   })
    }

    /// 关服务器并断开所有连接。没在运行时调用无副作用。
    public func stop() {
        generation += 1
        activePort = nil
        isRunning = false
        urlText = ""
        accessCode = ""
        core.stop()
    }

    private func handleListenerFailure(gen: Int) {
        // 8080 被占等情况：换系统分配端口再试一次，还失败就如实停下。
        if !retriedWithEphemeralPort {
            retriedWithEphemeralPort = true
            core.start(preferredPort: nil, accessCode: accessCode,
                       onReady: { [weak self] port in
                           Task { @MainActor [weak self] in
                               guard let self, self.generation == gen else { return }
                               self.activePort = port
                               self.isRunning = true
                               self.refreshURLText()
                           }
                       },
                       onFailure: { [weak self] in
                           Task { @MainActor [weak self] in
                               guard let self, self.generation == gen else { return }
                               self.activePort = nil
                               self.isRunning = false
                               self.urlText = ""
                           }
                       },
                       onPathChange: { [weak self] in
                           Task { @MainActor [weak self] in
                               guard let self, self.generation == gen, self.isRunning else { return }
                               self.refreshURLText()
                           }
                       },
                       onFiles: { [weak self] urls in
                           Task { @MainActor [weak self] in
                               self?.onFiles?(urls)
                           }
                       })
        } else {
            activePort = nil
            isRunning = false
            urlText = ""
        }
    }

    private func refreshURLText() {
        guard let port = activePort else { urlText = ""; return }
        if let ip = Self.lanIPv4Address() {
            urlText = "http://\(ip):\(port)/?code=\(accessCode)"
        } else {
            urlText = ""
        }
    }

    /// 局域网 IPv4：优先 en0（Wi-Fi）的私有地址，其次其他网卡的私有地址。
    static func lanIPv4Address() -> String? {
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0, let first = interfaces else { return nil }
        defer { freeifaddrs(interfaces) }
        var candidates: [(name: String, ip: String, isPrivate: Bool)] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            let flags = current.pointee.ifa_flags
            guard flags & UInt32(IFF_UP) != 0,
                  flags & UInt32(IFF_LOOPBACK) == 0,
                  let address = current.pointee.ifa_addr,
                  address.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            var ipBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = getnameinfo(address, socklen_t(address.pointee.sa_len),
                                     &ipBuffer, socklen_t(ipBuffer.count),
                                     nil, 0, NI_NUMERICHOST)
            guard result == 0 else { continue }
            let ip = String(cString: ipBuffer)
            let name = String(cString: current.pointee.ifa_name)
            candidates.append((name, ip, isPrivateIPv4(ip)))
        }
        let ranked = candidates.sorted { a, b in
            func score(_ c: (name: String, ip: String, isPrivate: Bool)) -> Int {
                var value = 0
                if c.isPrivate { value += 4 }
                if c.name == "en0" { value += 2 }
                else if c.name.hasPrefix("en") { value += 1 }
                return value
            }
            return score(a) > score(b)
        }
        return ranked.first?.ip
    }

    private static func isPrivateIPv4(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        switch parts[0] {
        case 10, 192: return parts[0] == 10 || parts[1] == 168
        case 172: return (16...31).contains(parts[1])
        default: return false
        }
    }
}

// MARK: - 网络层（全部状态只在自己的串行队列上碰）

private final class Core: @unchecked Sendable {
    private let queue = DispatchQueue(label: "echonest.wifi-transfer")
    private var listener: NWListener?
    private var pathMonitor: NWPathMonitor?
    private var connections: [ObjectIdentifier: ConnectionHandler] = [:]

    deinit {
        listener?.cancel()
        pathMonitor?.cancel()
        connections.values.forEach { $0.cancel() }
    }

    func start(preferredPort: UInt16?, accessCode: String,
               onReady: @escaping (UInt16) -> Void,
               onFailure: @escaping () -> Void,
               onPathChange: @escaping () -> Void,
               onFiles: @escaping ([URL]) -> Void) {
        queue.async { [self] in
            stopLocked()
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            let newListener: NWListener
            do {
                if let preferredPort, let port = NWEndpoint.Port(rawValue: preferredPort) {
                    newListener = try NWListener(using: parameters, on: port)
                } else {
                    // 不指定端口 = 系统分配空闲端口，ready 后从 listener.port 读实际端口。
                    newListener = try NWListener(using: parameters)
                }
            } catch {
                onFailure()
                return
            }
            listener = newListener
            newListener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    if let port = newListener.port?.rawValue { onReady(port) }
                    else { onFailure() }
                case .failed, .cancelled:
                    // 只报当前这一代监听的失败，stop 主动取消的不算。
                    if self.listener === newListener { onFailure() }
                default:
                    break
                }
            }
            newListener.newConnectionHandler = { [weak self] connection in
                guard let self else { connection.cancel(); return }
                let handler = ConnectionHandler(connection: connection, queue: self.queue,
                                                accessCode: accessCode, onFiles: onFiles) { [weak self] finished in
                    self?.connections[ObjectIdentifier(finished)] = nil
                }
                self.connections[ObjectIdentifier(handler)] = handler
                handler.begin()
            }
            newListener.start(queue: queue)

            let monitor = NWPathMonitor()
            pathMonitor = monitor
            monitor.pathUpdateHandler = { _ in onPathChange() }
            monitor.start(queue: queue)
        }
    }

    func stop() {
        // NWListener/NWConnection 的 cancel 线程安全，先立即取消，
        // 队列里再清状态，避免 stop 后还有新连接进来。
        listener?.cancel()
        pathMonitor?.cancel()
        queue.async { [self] in stopLocked() }
    }

    private func stopLocked() {
        listener?.cancel()
        listener = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        let active = Array(connections.values)
        connections.removeAll()
        active.forEach { $0.cancel() }
    }
}

/// 一条 HTTP 连接：读请求头；GET 回上传页；POST /upload 把 body 流式落临时文件，
/// 收齐后解析 multipart 存进 ImportedMusic。大文件不整份进内存。
private final class ConnectionHandler: @unchecked Sendable {
    private static let maxHeaderBytes = 64 * 1024
    private static let maxBodyBytes: Int64 = 4 * 1024 * 1024 * 1024

    private let connection: NWConnection
    private let queue: DispatchQueue
    private let accessCode: String
    private let onFiles: ([URL]) -> Void
    private let onFinish: (ConnectionHandler) -> Void

    private var buffer = Data()
    private var headerParsed = false
    private var method = ""
    private var path = ""
    private var query = ""
    private var headers: [String: String] = [:]
    private var bodyRemaining: Int64 = 0
    private var bodyFileHandle: FileHandle?
    private var bodyFileURL: URL?
    private var finished = false
    /// 已排队发出过响应；NWConnection 的 send 是异步的，单靠
    /// finished（send 回调后才置位）挡不住同一连接上的第二次响应。
    private var responded = false
    /// 请求头超限等致命错误后停止继续接收，避免 buffer 无限累积。
    private var stopped = false

    init(connection: NWConnection, queue: DispatchQueue, accessCode: String,
         onFiles: @escaping ([URL]) -> Void,
         onFinish: @escaping (ConnectionHandler) -> Void) {
        self.connection = connection
        self.queue = queue
        self.accessCode = accessCode
        self.onFiles = onFiles
        self.onFinish = onFinish
    }

    func begin() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.finish()
            default: break
            }
        }
        connection.start(queue: queue)
        receive()
    }

    func cancel() {
        connection.cancel()
        finish()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) {
            [weak self] data, _, isComplete, error in
            guard let self, !self.finished, !self.stopped else { return }
            if let data, !data.isEmpty { self.consume(data) }
            if self.finished || self.stopped { return }
            if error != nil || isComplete {
                // 上传中途断开：body 没收齐就丢弃，不存半截文件。
                if self.headerParsed, self.bodyRemaining > 0 {
                    self.finish()
                } else if !self.headerParsed {
                    self.finish()
                }
                return
            }
            self.receive()
        }
    }

    private func consume(_ data: Data) {
        if !headerParsed {
            buffer.append(data)
            guard let headerEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                if buffer.count > Self.maxHeaderBytes {
                    buffer.removeAll()
                    stopped = true
                    respond(status: 431, contentType: "text/plain; charset=utf-8",
                            body: Data("请求头太大".utf8))
                }
                return
            }
            let headerData = buffer[..<headerEnd.lowerBound]
            let rest = Data(buffer[headerEnd.upperBound...])
            buffer.removeAll()
            guard parseRequestHead(headerData) else {
                respond(status: 400, contentType: "text/plain; charset=utf-8",
                        body: Data("请求格式不对".utf8))
                return
            }
            headerParsed = true
            route(bodyStart: rest)
        } else {
            writeBody(data)
        }
    }

    private func parseRequestHead(_ data: Data) -> Bool {
        let text = String(decoding: data, as: UTF8.self)
        let lines = text.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return false }
        let parts = requestLine.split(separator: " ", maxSplits: 2)
        guard parts.count >= 2 else { return false }
        method = String(parts[0]).uppercased()
        let target = String(parts[1])
        let targetParts = target.split(separator: "?", maxSplits: 1)
        path = targetParts.first.map(String.init) ?? target
        query = targetParts.count > 1 ? String(targetParts[1]) : ""
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...]
                .trimmingCharacters(in: .whitespaces)
            headers[key] = headers[key].map { $0 + "," + value } ?? value
        }
        return true
    }

    private func route(bodyStart: Data) {
        let provided = query.split(separator: "&").first {
            $0.hasPrefix("code=")
        }.map { String($0.dropFirst(5)) } ?? headers["x-access-code"] ?? ""
        guard provided == accessCode else {
            respond(status: 401, contentType: "text/plain; charset=utf-8",
                    body: Data("访问码不对，用手机上显示的完整地址打开".utf8))
            return
        }
        switch (method, path) {
        case ("GET", "/"), ("HEAD", "/"):
            respond(status: 200, contentType: "text/html; charset=utf-8",
                    body: Data(UploadPage.html(accessCode: accessCode).utf8),
                    headOnly: method == "HEAD")
        case ("GET", "/favicon.ico"):
            respond(status: 204, contentType: "image/x-icon", body: Data())
        case ("POST", "/upload"):
            beginUpload(bodyStart: bodyStart)
        case ("POST", _):
            respond(status: 404, contentType: "text/plain; charset=utf-8",
                    body: Data("没有这个地址".utf8))
        default:
            respond(status: 405, contentType: "text/plain; charset=utf-8",
                    body: Data("不支持这个请求".utf8))
        }
    }

    private func beginUpload(bodyStart: Data) {
        guard let contentType = headers["content-type"],
              contentType.lowercased().hasPrefix("multipart/form-data"),
              let boundary = Self.boundary(fromContentType: contentType) else {
            respond(status: 400, contentType: "text/plain; charset=utf-8",
                    body: Data("上传格式不对，请从上传页面选文件".utf8))
            return
        }
        // 浏览器 FormData 和 curl -F 都带 Content-Length；chunked 不支持，如实拒绝。
        guard let lengthText = headers["content-length"],
              let length = Int64(lengthText), length >= 0 else {
            respond(status: 411, contentType: "text/plain; charset=utf-8",
                    body: Data("缺少文件大小信息，换个浏览器试试".utf8))
            return
        }
        guard length <= Self.maxBodyBytes else {
            respond(status: 413, contentType: "text/plain; charset=utf-8",
                    body: Data("一次上传的文件太大了，分几次传".utf8))
            return
        }
        let capacity = (try? FileManager.default.temporaryDirectory
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? Int64.max
        guard length <= capacity else {
            respond(status: 507, contentType: "text/plain; charset=utf-8",
                    body: Data("手机空间不足，清理后再传".utf8))
            return
        }
        uploadBoundary = boundary
        bodyRemaining = length
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("echonest-upload-\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(atPath: tempURL.path, contents: nil) else {
            respond(status: 500, contentType: "text/plain; charset=utf-8",
                    body: Data("手机上存不下文件，检查一下剩余空间".utf8))
            return
        }
        bodyFileURL = tempURL
        bodyFileHandle = try? FileHandle(forWritingTo: tempURL)
        guard bodyFileHandle != nil else {
            // 打不开就不留空临时文件，finish 里也没机会再清它。
            try? FileManager.default.removeItem(at: tempURL)
            bodyFileURL = nil
            respond(status: 500, contentType: "text/plain; charset=utf-8",
                    body: Data("手机上存不下文件，检查一下剩余空间".utf8))
            return
        }
        if headers["expect"]?.lowercased().contains("100-continue") == true {
            connection.send(content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8),
                            completion: .contentProcessed { _ in })
        }
        if bodyRemaining == 0 {
            finishUpload()
        } else if !bodyStart.isEmpty {
            writeBody(bodyStart)
        }
    }

    private var uploadBoundary = ""

    private func writeBody(_ data: Data) {
        guard bodyRemaining > 0 else { return }
        let take = Int(min(Int64(data.count), bodyRemaining))
        guard let handle = bodyFileHandle else { return }
        do {
            try handle.write(contentsOf: data.prefix(take))
        } catch {
            try? bodyFileHandle?.close(); bodyFileHandle = nil
            if let temp = bodyFileURL {
                try? FileManager.default.removeItem(at: temp); bodyFileURL = nil
            }
            respond(status: 507, contentType: "text/plain; charset=utf-8",
                    body: Data("手机空间不足，清理后再传".utf8))
            return
        }
        bodyRemaining -= Int64(take)
        if bodyRemaining == 0 { finishUpload() }
    }

    private func finishUpload() {
        try? bodyFileHandle?.close()
        bodyFileHandle = nil
        guard let tempURL = bodyFileURL else {
            respond(status: 500, contentType: "text/plain; charset=utf-8",
                    body: Data("上传文件丢了，重新传一次".utf8))
            return
        }
        defer { try? FileManager.default.removeItem(at: tempURL) }
        let result = MultipartSaver.save(bodyFile: tempURL, boundary: uploadBoundary)
        if !result.savedURLs.isEmpty {
            onFiles(result.savedURLs)
        }
        let wantsJSON = headers["accept"]?.lowercased().contains("application/json") == true
        if wantsJSON {
            let payload: [String: Any] = ["saved": result.savedNames,
                                          "rejected": result.rejected]
            let json = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
            respond(status: result.savedNames.isEmpty ? 400 : 200,
                    contentType: "application/json; charset=utf-8", body: json)
        } else {
            respond(status: result.savedNames.isEmpty ? 400 : 200,
                    contentType: "text/html; charset=utf-8",
                    body: Data(UploadPage.resultHTML(saved: result.savedNames,
                                                     rejected: result.rejected,
                                                     accessCode: accessCode).utf8))
        }
    }

    private func respond(status: Int, contentType: String, body: Data, headOnly: Bool = false) {
        guard !finished, !responded else { return }
        responded = true
        let reason: String
        switch status {
        case 200: reason = "OK"
        case 204: reason = "No Content"
        case 400: reason = "Bad Request"
        case 404: reason = "Not Found"
        case 405: reason = "Method Not Allowed"
        case 411: reason = "Length Required"
        case 401: reason = "Unauthorized"
        case 413: reason = "Payload Too Large"
        case 507: reason = "Insufficient Storage"
        case 431: reason = "Request Header Fields Too Large"
        default: reason = "Internal Server Error"
        }
        var head = "HTTP/1.1 \(status) \(reason)\r\n"
        head += "Content-Type: \(contentType)\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Cache-Control: no-store\r\n"
        head += "Connection: close\r\n\r\n"
        var payload = Data(head.utf8)
        if !headOnly { payload.append(body) }
        connection.send(content: payload, completion: .contentProcessed { [weak self] _ in
            self?.connection.cancel()
            self?.finish()
        })
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        try? bodyFileHandle?.close()
        bodyFileHandle = nil
        if let tempURL = bodyFileURL {
            try? FileManager.default.removeItem(at: tempURL)
            bodyFileURL = nil
        }
        onFinish(self)
    }

    static func boundary(fromContentType contentType: String) -> String? {
        for part in contentType.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            guard trimmed.lowercased().hasPrefix("boundary=") else { continue }
            var value = String(trimmed.dropFirst("boundary=".count))
                .trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
                value = String(value.dropFirst().dropLast())
            }
            return value.isEmpty ? nil : value
        }
        return nil
    }
}

// MARK: - multipart 解析与落盘

private enum MultipartSaver {
    struct Result {
        var savedURLs: [URL] = []
        var savedNames: [String] = []
        var rejected: [String] = []
    }

    /// 解析 multipart body，把音频/.lrc 存进 ImportedMusic，其余记入 rejected。
    static func save(bodyFile: URL, boundary: String) -> Result {
        var result = Result()
        guard let data = try? Data(contentsOf: bodyFile, options: .mappedIfSafe) else {
            result.rejected.append("上传文件读不出来，重新传一次")
            return result
        }
        let directory = LocalMusicSource.libraryDirectory
        do {
            try FileManager.default.createDirectory(at: directory,
                                                    withIntermediateDirectories: true)
        } catch {
            result.rejected.append("手机上建不了曲库目录：\(error.localizedDescription)")
            return result
        }
        let delimiter = Data("--\(boundary)".utf8)
        let partEnd = Data("\r\n--\(boundary)".utf8)
        let headerSeparator = Data("\r\n\r\n".utf8)
        guard var cursor = data.range(of: delimiter)?.upperBound else {
            result.rejected.append("上传内容不完整，重新传一次")
            return result
        }
        while cursor < data.count {
            // --boundary-- 是结尾；--boundary\r\n 是下一段的开始。
            if data[cursor...].starts(with: Data("--".utf8)) { break }
            if data[cursor...].starts(with: Data("\r\n".utf8)) { cursor += 2 }
            guard let headerEnd = data.range(of: headerSeparator,
                                             in: cursor..<data.count) else { break }
            let headerText = String(decoding: data[cursor..<headerEnd.lowerBound],
                                    as: UTF8.self)
            let contentStart = headerEnd.upperBound
            guard let contentEnd = data.range(of: partEnd,
                                              in: contentStart..<data.count) else { break }
            let content = data[contentStart..<contentEnd.lowerBound]
            cursor = contentEnd.upperBound
            guard let rawName = filename(fromPartHeaders: headerText),
                  !rawName.isEmpty else { continue }
            saveOne(name: rawName, content: content, directory: directory, into: &result)
        }
        if result.savedNames.isEmpty, result.rejected.isEmpty {
            result.rejected.append("没有收到文件，选好歌曲再点上传")
        }
        return result
    }

    private static func saveOne(name rawName: String, content: Data,
                                directory: URL, into result: inout Result) {
        let name = sanitizedFilename(rawName)
        let ext = (name as NSString).pathExtension.lowercased()
        let allowed = LocalMusicSource.audioExtensions.union(["lrc"])
        guard allowed.contains(ext) else {
            result.rejected.append("\(name)：不支持的格式 .\(ext)，只收音频和歌词文件")
            return
        }
        guard !content.isEmpty else {
            result.rejected.append("\(name)：文件是空的")
            return
        }
        let dest = uniqueDestination(for: name, in: directory)
        do {
            try Data(content).write(to: dest, options: .atomic)
            result.savedURLs.append(dest)
            result.savedNames.append(dest.lastPathComponent)
        } catch {
            result.rejected.append("\(name)：保存失败（\(error.localizedDescription)）")
        }
    }

    /// 去掉路径和危险字符，只留文件名本身，防 ../ 穿越到曲库外。
    static func sanitizedFilename(_ raw: String) -> String {
        var name = raw.replacingOccurrences(of: "\\", with: "/")
        name = name.split(separator: "/").last.map(String.init) ?? name
        let illegal = CharacterSet(charactersIn: "/\\:\0")
            .union(.controlCharacters)
        name = name.components(separatedBy: illegal).joined(separator: "-")
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasPrefix(".") { name.removeFirst() }
        guard !name.isEmpty else { return "未命名歌曲" }
        return cappedFilename(name)
    }

    /// APFS 的单个文件名上限是 255 个 UTF-8 字节：中文歌名带一串歌手名
    /// 很容易超，超了写入直接失败。保留扩展名，把主名截到 200 字节以内，
    /// 给「 2」「 10」这类去重后缀留出余量。
    static func cappedFilename(_ name: String) -> String {
        let limit = 200
        guard name.utf8.count > limit else { return name }
        let ns = name as NSString
        let ext = ns.pathExtension
        var stem = ns.deletingPathExtension
        let suffix = ext.isEmpty ? "" : "." + ext
        if stem.isEmpty { stem = "未命名歌曲" }
        while !stem.isEmpty, stem.utf8.count + suffix.utf8.count > limit {
            stem.removeLast()
        }
        if stem.isEmpty { stem = "未命名歌曲" }
        return stem + suffix
    }

    private static func uniqueDestination(for name: String, in directory: URL) -> URL {
        var dest = directory.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: dest.path) else { return dest }
        let stem = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var counter = 2
        while FileManager.default.fileExists(atPath: dest.path) {
            dest = directory.appendingPathComponent(
                ext.isEmpty ? "\(stem) \(counter)" : "\(stem) \(counter).\(ext)")
            counter += 1
        }
        return dest
    }

    /// 从 part 头里取文件名：优先 RFC 5987 的 filename*=，其次 filename="..."。
    static func filename(fromPartHeaders headers: String) -> String? {
        for line in headers.components(separatedBy: "\r\n")
        where line.lowercased().hasPrefix("content-disposition:") {
            if let range = line.range(of: "filename*=", options: .caseInsensitive) {
                var value = String(line[range.upperBound...])
                if let semicolon = value.firstIndex(of: ";") {
                    value = String(value[..<semicolon])
                }
                value = value.trimmingCharacters(in: CharacterSet(charactersIn: " \""))
                // 形如 UTF-8''%E6%AD%8C.mp3，取最后一个 '' 后面的部分解码。
                if let quoteRange = value.range(of: "''", options: .backwards) {
                    value = String(value[quoteRange.upperBound...])
                }
                if let decoded = value.removingPercentEncoding { return decoded }
                return value
            }
            if let range = line.range(of: "filename=\"", options: .caseInsensitive) {
                var name = ""
                var escaped = false
                for character in line[range.upperBound...] {
                    if escaped {
                        name.append(character)
                        escaped = false
                    } else if character == "\\" {
                        escaped = true
                    } else if character == "\"" {
                        return name
                    } else {
                        name.append(character)
                    }
                }
                return name
            }
        }
        return nil
    }
}

// MARK: - 上传页（中文，单文件内嵌，无外部资源）

private enum UploadPage {
    /// 页面里的表单和回执链接都必须带上访问码：不带码的 POST/GET 会被 401 拒掉。
    static func html(accessCode: String) -> String {
        htmlTemplate.replacingOccurrences(of: "{{UPLOAD_ACTION}}",
            with: "/upload?code=\(escapedAttribute(accessCode))")
            .replacingOccurrences(of: "{{HOME_LINK}}",
            with: "/?code=\(escapedAttribute(accessCode))")
    }

    static func escapedAttribute(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static let htmlTemplate = ##"""
    <!DOCTYPE html>
    <html lang="zh-CN">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>EchoNest Wi-Fi 传歌</title>
    <style>
      body { font-family: -apple-system, "PingFang SC", "Microsoft YaHei", sans-serif;
             margin: 0; padding: 32px 16px; background: #f5f5f7; color: #1d1d1f; }
      .card { max-width: 560px; margin: 0 auto; background: #fff; border-radius: 16px;
              padding: 28px; box-shadow: 0 4px 24px rgba(0,0,0,.08); }
      h1 { font-size: 22px; margin: 0 0 6px; }
      .hint { color: #6e6e73; font-size: 14px; line-height: 1.6; margin: 0 0 20px; }
      #drop { border: 2px dashed #c7c7cc; border-radius: 12px; padding: 36px 16px;
              text-align: center; color: #6e6e73; cursor: pointer; font-size: 15px; }
      #drop.over { border-color: #0a84ff; color: #0a84ff; background: #eef6ff; }
      #files { margin: 16px 0 0; padding: 0; list-style: none; font-size: 14px; }
      #files li { padding: 6px 0; border-bottom: 1px solid #f0f0f2;
                  overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
      button { width: 100%; margin-top: 20px; padding: 13px; border: 0; border-radius: 10px;
               background: #0a84ff; color: #fff; font-size: 16px; cursor: pointer; }
      button:disabled { background: #c7c7cc; cursor: default; }
      #barWrap { display: none; margin-top: 16px; height: 8px; border-radius: 4px;
                 background: #e8e8ed; overflow: hidden; }
      #bar { height: 100%; width: 0; background: #0a84ff; transition: width .2s; }
      #result { margin-top: 16px; font-size: 14px; line-height: 1.7; white-space: pre-wrap; }
      .ok { color: #248a3d; } .bad { color: #d70015; }
    </style>
    </head>
    <body>
    <div class="card">
      <h1>Wi-Fi 传歌到 EchoNest</h1>
      <p class="hint">把歌曲文件拖到下面，或者点一下选择文件，可以一次选多首。
      支持 mp3、flac、ogg、opus、ape、wma、dsf 等全部常见音频格式和 .lrc 歌词文件。
      上传时请保持手机停留在这个页面，电脑和手机要在同一个 Wi-Fi 下。</p>
      <form id="form" action="{{UPLOAD_ACTION}}" method="post" enctype="multipart/form-data">
        <div id="drop">拖放歌曲到这里，或点这里选择文件</div>
        <input id="picker" type="file" name="files" multiple
               accept="audio/*,.ogg,.opus,.ape,.wma,.dsf,.dff,.wv,.tta,.mpc,.ac3,.dts,.amr,.mka,.lrc"
               style="display:none">
        <ul id="files"></ul>
        <div id="barWrap"><div id="bar"></div></div>
        <button id="send" type="submit" disabled>上传到手机</button>
      </form>
      <div id="result"></div>
    </div>
    <script>
      var picker = document.getElementById('picker');
      var drop = document.getElementById('drop');
      var list = document.getElementById('files');
      var send = document.getElementById('send');
      var result = document.getElementById('result');
      var chosen = [];
      function showFiles() {
        list.innerHTML = '';
        chosen.forEach(function (f) {
          var li = document.createElement('li');
          li.textContent = f.name + '（' + (f.size / 1048576).toFixed(1) + ' MB）';
          list.appendChild(li);
        });
        send.disabled = chosen.length === 0;
        send.textContent = chosen.length ? '上传 ' + chosen.length + ' 个文件到手机' : '上传到手机';
      }
      drop.addEventListener('click', function () { picker.click(); });
      picker.addEventListener('change', function () {
        chosen = Array.prototype.slice.call(picker.files);
        showFiles();
      });
      ['dragenter', 'dragover'].forEach(function (name) {
        drop.addEventListener(name, function (e) {
          e.preventDefault(); drop.classList.add('over');
        });
      });
      ['dragleave', 'drop'].forEach(function (name) {
        drop.addEventListener(name, function (e) {
          e.preventDefault(); drop.classList.remove('over');
        });
      });
      drop.addEventListener('drop', function (e) {
        chosen = Array.prototype.slice.call(e.dataTransfer.files);
        showFiles();
      });
      document.getElementById('form').addEventListener('submit', function (e) {
        e.preventDefault();
        if (!chosen.length) return;
        var data = new FormData();
        chosen.forEach(function (f) { data.append('files', f, f.name); });
        var xhr = new XMLHttpRequest();
        var barWrap = document.getElementById('barWrap');
        var bar = document.getElementById('bar');
        send.disabled = true;
        result.textContent = '正在上传，不要关页面…';
        result.className = '';
        barWrap.style.display = 'block';
        xhr.upload.onprogress = function (ev) {
          if (ev.lengthComputable) bar.style.width = (ev.loaded / ev.total * 100) + '%';
        };
        xhr.onload = function () {
          barWrap.style.display = 'none';
          send.disabled = false;
          var lines = [], ok = false;
          try {
            var payload = JSON.parse(xhr.responseText);
            if (payload.saved && payload.saved.length) {
              ok = true;
              lines.push('已传好 ' + payload.saved.length + ' 个文件：');
              payload.saved.forEach(function (n) { lines.push('· ' + n); });
            }
            if (payload.rejected && payload.rejected.length) {
              lines.push('没传上的：');
              payload.rejected.forEach(function (n) { lines.push('· ' + n); });
            }
          } catch (err) {
            lines.push('手机返回了看不懂的结果（' + xhr.status + '），到手机上看一下传没传上。');
          }
          result.textContent = lines.join('\n');
          result.className = ok ? 'ok' : 'bad';
          if (ok) { chosen = []; picker.value = ''; showFiles(); }
        };
        xhr.onerror = function () {
          barWrap.style.display = 'none';
          send.disabled = false;
          result.textContent = '上传失败：和手机的连接断了。确认手机还开着传歌页面、同一个 Wi-Fi，再试一次。';
          result.className = 'bad';
        };
        xhr.open('POST', location.search ? '/upload' + location.search : '{{UPLOAD_ACTION}}');
        xhr.setRequestHeader('Accept', 'application/json');
        xhr.send(data);
      });
    </script>
    </body>
    </html>
    """##

    /// 无 JavaScript 时表单直交的回执页。继续传歌的链接要带访问码，
    /// 否则回首页会被 401 挡住。
    static func resultHTML(saved: [String], rejected: [String],
                           accessCode: String) -> String {
        func escaped(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }
        var body = "<!DOCTYPE html><html lang=\"zh-CN\"><head><meta charset=\"utf-8\">"
        body += "<title>EchoNest Wi-Fi 传歌</title></head><body>"
        body += "<h1>Wi-Fi 传歌</h1>"
        if !saved.isEmpty {
            body += "<p>已传好 \(saved.count) 个文件：</p><ul>"
            body += saved.map { "<li>\(escaped($0))</li>" }.joined()
            body += "</ul>"
        }
        if !rejected.isEmpty {
            body += "<p>没传上的：</p><ul>"
            body += rejected.map { "<li>\(escaped($0))</li>" }.joined()
            body += "</ul>"
        }
        let home = "/?code=\(escapedAttribute(accessCode))"
        body += "<p><a href=\"\(home)\">继续传歌</a></p></body></html>"
        return body
    }
}
