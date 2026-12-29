import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 网络源（WebDAV / Plex / Subsonic / 飞牛 / 原生云盘）列表的加载阶段。
public enum EchoRemoteLoadPhase: Equatable, Sendable {
    case idle
    case loading
    case loaded
    case failed(String)

    public var isLoading: Bool { self == .loading }

    public var errorMessage: String? {
        if case .failed(let message) = self { return message }
        return nil
    }

    public var isFailed: Bool { errorMessage != nil }
}

/// 列表分页展示：一次拉回整页目录后先显示第一页，滑到底再放出下一页，
/// 大目录首屏不用等所有行布局，也不会一次发一堆音频探测请求。
public struct EchoRemotePager: Equatable, Sendable {
    public static let defaultPageSize = 60
    public let pageSize: Int
    public private(set) var total: Int
    public private(set) var visible: Int

    public init(pageSize: Int = EchoRemotePager.defaultPageSize) {
        self.pageSize = max(1, pageSize)
        self.total = 0
        self.visible = 0
    }

    public var hasMore: Bool { visible < total }
    public var remaining: Int { max(0, total - visible) }
    public var isEmpty: Bool { total == 0 }
    public var visibleCount: Int { min(max(visible, 0), total) }

    /// 新列表到货：重置到第一页。
    public mutating func reset(total: Int) {
        self.total = max(0, total)
        self.visible = min(self.total, pageSize)
    }

    /// 滑到底部附近：再放出一页。返回是否真的多显示了内容。
    @discardableResult
    public mutating func loadMore() -> Bool {
        guard hasMore else { return false }
        let before = visibleCount
        visible = min(total, max(visible, 0) + pageSize)
        return visibleCount > before
    }

    /// 数组当前的可见切片（total 比数组短时按数组来）。
    public func visibleSlice<Element>(_ items: [Element]) -> ArraySlice<Element> {
        items.prefix(max(0, visible))
    }

    /// 第 index 行是否已经该触发加载下一页。
    public func shouldLoadMore(at index: Int, lookahead: Int = 8) -> Bool {
        guard hasMore, index >= 0 else { return false }
        return index >= visibleCount - max(0, lookahead)
    }
}

/// 网络请求超时：与操作赛跑，超时抛 `EchoRemoteTimeoutError`。
public enum EchoRemoteTimeoutError: Error, Equatable, Sendable {
    case timedOut(seconds: Double)
}

public enum EchoRemoteTimeout {
    public static let defaultSeconds: Double = 25

    /// 给一次异步加载加超时；操作自己先抛错会原样抛出。
    public static func run<T: Sendable>(
        seconds: Double = EchoRemoteTimeout.defaultSeconds,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let clamped = max(0.05, seconds.isFinite ? seconds : defaultSeconds)
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(clamped * 1_000_000_000))
                throw EchoRemoteTimeoutError.timedOut(seconds: clamped)
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else {
                throw CancellationError()
            }
            return first
        }
    }
}

/// 网络源失败文案：把常见错误翻成人话，其他地方（未知错误）保留原描述。
public enum EchoRemoteFailure {
    public static let fallback = "加载失败，点重试再试一次"
    public static let timeout = "服务器迟迟没有响应，可能网络慢或地址不可达，点重试再试一次"
    public static let offline = "网络好像断了，连上网络后点重试"
    public static let unreachable = "连不上服务器，检查地址和端口后重试"
    public static let unauthorized = "登录已失效，重新填写账号密码后重试"

    /// - Parameter fallback: 调用方的兜底文案（如 `AppModel.humanError`）。
    ///   超时 / 取消 / URLError 这些本类认识的错误仍按上面的固定文案；
    ///   其余错误（如 `MusicSourceError` 这类纯枚举错误）本身没有可读描述，
    ///   传了 fallback 就优先用它，不再把 “The operation couldn’t be completed…” 甩给用户。
    public static func message(for error: Error, fallback: String? = nil) -> String {
        if let timeout = error as? EchoRemoteTimeoutError,
           case .timedOut(let seconds) = timeout {
            return "服务器 \(Int(seconds.rounded())) 秒没有响应，可能网络慢或地址不可达，点重试再试一次"
        }
        if error is CancellationError { return "已取消加载" }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut:
                return timeout
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff:
                return offline
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .secureConnectionFailed,
                 .badServerResponse, .zeroByteResource, .cannotLoadFromNetwork:
                return unreachable
            case .userAuthenticationRequired, .userCancelledAuthentication:
                return unauthorized
            default:
                break
            }
        }
        if let custom = fallback?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            return custom
        }
        let text = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? Self.fallback : text
    }
}
