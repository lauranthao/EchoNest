import Foundation

/// 一个音乐服务器账号（Navidrome / Subsonic，不含密码，密码只进 Keychain）。
/// 可同时添加多个、同时在线，曲库/搜索合并，歌曲带各自的 sourceID 不串。
/// Jellyfin 原生协议暂未支持（界面如实标注），不要把 Jellyfin 地址填这里冒充。
public struct ServerAccount: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var name: String
    public var baseURLString: String
    public var username: String

    public init(id: String, name: String, baseURLString: String, username: String) {
        self.id = id; self.name = name
        self.baseURLString = baseURLString; self.username = username
    }

    public var baseURL: URL? { URL(string: baseURLString) }
    public var host: String { baseURL?.host ?? baseURLString }

    /// 播放路由用的 sourceID。旧版单服务器账号（primary）保持 "subsonic"，
    /// 旧收藏/最近/队列里的服务器歌还能播、身份不变。
    public var sourceID: String {
        id == "primary" ? "subsonic" : "subsonic:\(id)"
    }

    /// Keychain 里的凭证键。旧版单服务器保持原键，迁移不用重填密码。
    public var credentialKey: String {
        id == "primary" ? "primary-subsonic" : "server-\(id)"
    }

    /// 这条 sourceID 是不是某个音乐服务器的（区别于本地/云盘）。
    public static func isServerSourceID(_ sourceID: String) -> Bool {
        sourceID == "subsonic" || sourceID.hasPrefix("subsonic:")
    }
}
