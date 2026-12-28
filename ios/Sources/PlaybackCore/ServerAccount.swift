import Foundation

/// 服务器协议类型。旧账号没有这个字段，解码默认 subsonic。
public enum ServerKind: String, Codable, Equatable, Sendable, CaseIterable {
    case subsonic
    case jellyfin
    case emby
    case feiniu
    case songloft
    case audiobookshelf
    case appleMusic
    case plex
    case smb
    case nfs

    public var displayName: String {
        switch self {
        case .subsonic: return "Subsonic / Navidrome"
        case .jellyfin: return "Jellyfin"
        case .emby: return "Emby"
        case .feiniu: return "飞牛音乐"
        case .songloft: return "Songloft"
        case .audiobookshelf: return "Audiobookshelf"
        case .appleMusic: return "Apple Music"
        case .plex: return "Plex"
        case .smb: return "SMB"
        case .nfs: return "NFS"
        }
    }
}

/// 一个音乐服务器账号（Subsonic/Navidrome 或 Jellyfin，不含密码，
/// 密码只进 Keychain）。可同时添加多个、同时在线，曲库/搜索合并，
/// 歌曲带各自的 sourceID 不串。
public struct ServerAccount: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var kind: ServerKind
    public var name: String
    public var baseURLString: String
    public var username: String

    public init(id: String, name: String, baseURLString: String, username: String,
                kind: ServerKind = .subsonic) {
        self.id = id; self.kind = kind; self.name = name
        self.baseURLString = baseURLString; self.username = username
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, name, baseURLString, username
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        kind = try c.decodeIfPresent(ServerKind.self, forKey: .kind) ?? .subsonic
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "音乐服务器"
        baseURLString = try c.decodeIfPresent(String.self, forKey: .baseURLString) ?? ""
        username = try c.decodeIfPresent(String.self, forKey: .username) ?? ""
    }

    public var baseURL: URL? { URL(string: baseURLString) }
    public var host: String { baseURL?.host ?? baseURLString }

    /// 播放路由用的 sourceID。旧版单服务器账号（primary）保持 "subsonic"，
    /// 旧收藏/最近/队列里的服务器歌还能播、身份不变。primary 只由旧版
    /// 迁移产生并冻结，新添加的账号永远 UUID，删掉 primary 后也不会有
    /// 新账号顶替这个身份串台。
    public var sourceID: String {
        if id == "primary" { return "subsonic" }
        return "\(kind.rawValue):\(id)"
    }

    /// Keychain 里的凭证键。旧版单服务器保持原键，迁移不用重填密码。
    public var credentialKey: String {
        id == "primary" ? "primary-subsonic" : "server-\(id)"
    }

    /// 这条 sourceID 是不是某个音乐服务器的（区别于本地/云盘）。
    public static func isServerSourceID(_ sourceID: String) -> Bool {
        sourceID == "subsonic" || sourceID.hasPrefix("subsonic:")
            || sourceID.hasPrefix("jellyfin:") || sourceID.hasPrefix("emby:")
            || sourceID.hasPrefix("feiniu:") || sourceID.hasPrefix("songloft:")
            || sourceID.hasPrefix("audiobookshelf:")
            || sourceID.hasPrefix("appleMusic:") || sourceID.hasPrefix("plex:")
            || sourceID.hasPrefix("smb:") || sourceID.hasPrefix("nfs:")
    }
}
