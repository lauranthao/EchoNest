import Foundation

/// 云盘直连方式：真 WebDAV 直连 / 需桥接服务转 WebDAV / 暂不支持。
public enum CloudDriveSupport: String, Codable, Hashable, Sendable {
    case direct      // 官方或自建服务原生 WebDAV
    case bridge      // 本身无 WebDAV，要经 AList 等桥接后填桥的地址
    case unsupported // 需 OAuth 且无可用桥接入口，暂不支持
}

/// 云盘服务商预设：地址模板 + 填写提示。只做 WebDAV，不假装支持 OAuth 网盘。
public struct CloudDrivePreset: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let support: CloudDriveSupport
    /// 地址输入框占位/模板；nil 表示该预设不用填地址（如暂不支持）。
    public let urlPlaceholder: String?
    /// 固定地址（坚果云）；非 nil 时地址不用填。
    public let fixedURL: String?
    public let hint: String
    public let usernameHint: String
    public let passwordHint: String

    public init(id: String, name: String, support: CloudDriveSupport,
                urlPlaceholder: String? = nil, fixedURL: String? = nil,
                hint: String, usernameHint: String = "账号",
                passwordHint: String = "密码 / 应用密码") {
        self.id = id; self.name = name; self.support = support
        self.urlPlaceholder = urlPlaceholder; self.fixedURL = fixedURL
        self.hint = hint; self.usernameHint = usernameHint
        self.passwordHint = passwordHint
    }

    public static let all: [CloudDrivePreset] = [
        CloudDrivePreset(
            id: "jianguoyun", name: "坚果云", support: .direct,
            fixedURL: "https://dav.jianguoyun.com/dav/",
            hint: "直连。密码要用坚果云「账户信息 → 安全选项 → 第三方应用管理」里生成的应用密码，不是登录密码。",
            usernameHint: "坚果云账号（邮箱）", passwordHint: "应用密码"),
        CloudDrivePreset(
            id: "nextcloud", name: "Nextcloud / ownCloud", support: .direct,
            urlPlaceholder: "https://cloud.example.com",
            hint: "直连。只填服务器域名，App 自动拼 /remote.php/dav/files/用户名/。建议在 Nextcloud 安全设置里生成应用密码。",
            usernameHint: "Nextcloud 用户名", passwordHint: "密码 / 应用密码"),
        CloudDrivePreset(
            id: "synology", name: "群晖 Synology", support: .direct,
            urlPlaceholder: "https://192.168.1.10:5006",
            hint: "直连。先在 DSM 套件中心装 WebDAV Server 并启用；https 端口 5006、http 端口 5005。局域网可用 http://内网IP:5005。",
            usernameHint: "DSM 账号", passwordHint: "DSM 密码"),
        CloudDrivePreset(
            id: "alist", name: "AList", support: .direct,
            urlPlaceholder: "https://alist.example.com",
            hint: "直连 AList 的 WebDAV。只填 AList 地址，App 自动拼 /dav/。AList 里挂的阿里云盘、百度网盘、OneDrive 等都能这样听。",
            usernameHint: "AList 账号", passwordHint: "AList 密码"),
        CloudDrivePreset(
            id: "aliyundrive", name: "阿里云盘", support: .bridge,
            urlPlaceholder: "https://alist.example.com",
            hint: "阿里云盘官方没有 WebDAV，不能直连。先用 AList（或 aliyundrive-webdav）把阿里云盘挂出来，再把桥接服务的地址填这里，账号密码填桥接服务的。",
            usernameHint: "桥接服务账号", passwordHint: "桥接服务密码"),
        CloudDrivePreset(
            id: "baidu", name: "百度网盘", support: .bridge,
            urlPlaceholder: "https://alist.example.com",
            hint: "百度网盘官方没有 WebDAV，不能直连。用 AList 挂载百度网盘后，把 AList 地址填这里，账号密码填 AList 的。",
            usernameHint: "AList 账号", passwordHint: "AList 密码"),
        CloudDrivePreset(
            id: "onedrive", name: "OneDrive", support: .bridge,
            urlPlaceholder: "https://alist.example.com",
            hint: "OneDrive 官方走 OAuth 登录，没有可用的 WebDAV 直连。用 AList 挂载 OneDrive 后，把 AList 地址填这里，账号密码填 AList 的。",
            usernameHint: "AList 账号", passwordHint: "AList 密码"),
        CloudDrivePreset(
            id: "googledrive", name: "Google Drive", support: .bridge,
            urlPlaceholder: "https://alist.example.com",
            hint: "Google Drive 官方走 OAuth 登录，没有 WebDAV。用 AList 或 rclone serve webdav 桥接后，把桥接地址填这里。",
            usernameHint: "桥接服务账号", passwordHint: "桥接服务密码"),
        CloudDrivePreset(
            id: "generic", name: "通用 WebDAV", support: .direct,
            urlPlaceholder: "https://dav.example.com/dav/",
            hint: "任何标准 WebDAV 服务填完整地址。公网要用 https，局域网可用 http。"),
    ]

    public static func preset(id: String) -> CloudDrivePreset {
        all.first { $0.id == id } ?? all[all.count - 1]
    }

    /// 按预设拼出实际 WebDAV 根地址。serverText 是用户填的服务器地址，
    /// username 用于 Nextcloud 路径。拼不出返回 nil。
    public func resolvedURL(serverText: String, username: String) -> URL? {
        if let fixedURL { return URL(string: fixedURL) }
        var text = serverText.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "https://" + text }
        switch id {
        case "nextcloud":
            let user = username.trimmingCharacters(in: .whitespaces)
            guard !user.isEmpty,
                  let encoded = user.addingPercentEncoding(
                    withAllowedCharacters: .urlPathAllowed) else { return nil }
            if text.contains("/remote.php/dav") { return URL(string: text + "/") }
            return URL(string: "\(text)/remote.php/dav/files/\(encoded)/")
        case "alist", "aliyundrive", "baidu", "onedrive", "googledrive":
            if text.hasSuffix("/dav") { return URL(string: text + "/") }
            return URL(string: text + "/dav/")
        default:
            return URL(string: text + "/")
        }
    }
}

/// 一个云盘账号（不含密码，密码只进 Keychain）。
public struct CloudAccount: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var presetID: String
    public var name: String
    public var baseURLString: String
    public var username: String
    /// 选定加入曲库的目录（相对云盘根，"" 表示整个云盘）；只扫这些目录。
    public var selectedRoots: [String]
    /// 允许自签 https 证书（用户显式开启才生效）。
    public var allowSelfSigned: Bool
    public var lastScanCount: Int
    public var lastScanDate: Date?

    public init(id: String, presetID: String, name: String, baseURLString: String,
                username: String, selectedRoots: [String] = [],
                allowSelfSigned: Bool = false, lastScanCount: Int = 0,
                lastScanDate: Date? = nil) {
        self.id = id; self.presetID = presetID; self.name = name
        self.baseURLString = baseURLString; self.username = username
        self.selectedRoots = selectedRoots
        self.allowSelfSigned = allowSelfSigned
        self.lastScanCount = lastScanCount; self.lastScanDate = lastScanDate
    }

    public var preset: CloudDrivePreset { CloudDrivePreset.preset(id: presetID) }
    public var baseURL: URL? { URL(string: baseURLString) }
    /// 播放路由用的 sourceID。旧版单云盘账号（primary）保持 "webdav"，
    /// 旧收藏/最近/队列里的云盘歌还能播。
    public var sourceID: String { id == "primary" ? "webdav" : "webdav:\(id)" }
    /// Keychain 里的凭证键。旧版单云盘保持原键，迁移不用重填密码。
    public var credentialKey: String { id == "primary" ? "primary-webdav" : "webdav-\(id)" }

    /// 去掉被上级目录覆盖的重复选择（如选了 "" 就不用再选子目录）。
    public static func normalizedRoots(_ roots: [String]) -> [String] {
        let cleaned = Array(Set(roots.map { root -> String in
            var path = root
            while path.hasPrefix("/") { path.removeFirst() }
            if !path.isEmpty && !path.hasSuffix("/") { path += "/" }
            return path
        })).sorted()
        return cleaned.filter { root in
            !cleaned.contains { other in
                other != root && (other.isEmpty || root.hasPrefix(other))
            }
        }
    }
}
