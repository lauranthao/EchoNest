import Foundation

/// 云盘直连方式：真 WebDAV 直连 / 需桥接服务转 WebDAV / 暂不支持。
public enum CloudDriveSupport: String, Codable, Hashable, Sendable {
    case direct      // 官方或自建服务原生 WebDAV
    case native      // 私有接口直连：用户自己的 refresh_token / Cookie 登录态
    case bridge      // 本身无 WebDAV，要经 AList 等桥接后填桥的地址
    case unsupported // 需 OAuth 且无可用桥接入口，暂不支持
}

/// 云盘服务商预设：地址模板 + 填写提示。WebDAV 预设填地址账号密码；
/// native 预设是私有接口直连，用户自己填 refresh_token / Cookie。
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
            id: "aliyun-direct", name: "阿里云盘（直连）", support: .native,
            hint: "私有接口直连。点「在 App 内登录，自动获取」登录阿里云盘即可自动拿到 refresh_token 并连接；也可手动填 refresh_token。风险：非官方接口，可能随时失效；token 会轮换，App 会自动保存新 token；频繁调用可能触发账号风控。只存本机钥匙串。",
            usernameHint: "备注（可空）", passwordHint: "refresh_token"),
        CloudDrivePreset(
            id: "baidu-direct", name: "百度网盘（直连）", support: .native,
            hint: "私有接口直连。点「在 App 内登录，自动获取」登录百度网盘即可自动拿到 Cookie 并连接；也可手动填整段 Cookie（至少含 BDUSS）。风险：非官方接口，可能随时失效或触发风控/限速；非超级会员下载限速，播放可能卡。只存本机钥匙串。",
            usernameHint: "备注（可空）", passwordHint: "Cookie（整段）"),
        CloudDrivePreset(
            id: "quark-direct", name: "夸克网盘（直连）", support: .native,
            hint: "私有接口直连。点「在 App 内登录，自动获取」登录夸克网盘即可自动拿到 Cookie 并连接；也可手动填整段 Cookie。风险：非官方接口，可能随时失效；Cookie 有效期不明，失效要重新复制；可能触发账号风控。只存本机钥匙串。",
            usernameHint: "备注（可空）", passwordHint: "Cookie（整段）"),
        CloudDrivePreset(
            id: "pan115-direct", name: "115 网盘（直连）", support: .native,
            hint: "私有接口直连。点「在 App 内登录，自动获取」登录 115 即可自动拿到 Cookie 并连接；也可手动填整段 Cookie（至少含 UID、CID、SEID）。风险：非官方接口，可能随时失效；115 对异地/多端登录敏感，可能挤掉网页登录或触发风控。只存本机钥匙串。",
            usernameHint: "备注（可空）", passwordHint: "Cookie（整段）"),
        CloudDrivePreset(
            id: "guangya-direct", name: "光鸭云盘（直连）", support: .native,
            hint: "私有接口直连。点「在 App 内登录，自动获取」登录光鸭云盘即可自动拿到 token 并连接；也可手动填 access_token（有 refresh_token 时两段换行分隔一起填，过期自动刷新）。风险：非官方接口，可能随时失效或触发风控；光鸭官方对分享/外链滥用会封号，只听自己账号的歌。只存本机钥匙串。",
            usernameHint: "备注（可空）", passwordHint: "access_token"),
        CloudDrivePreset(
            id: "pan123-direct", name: "123 网盘（直连）", support: .native,
            hint: "私有接口直连。用户名填手机号或邮箱、密码填登录密码即可连接（也可点「在 App 内登录，自动获取」抓 token，或手动填 token）。风险：非官方接口，可能随时失效或触发风控/异地登录提醒。只存本机钥匙串。",
            usernameHint: "手机号或邮箱", passwordHint: "登录密码（或 token）"),
        CloudDrivePreset(
            id: "generic", name: "通用 WebDAV", support: .direct,
            urlPlaceholder: "https://dav.example.com/dav/",
            hint: "任何标准 WebDAV 服务填完整地址。公网要用 https，局域网可用 http。"),
    ]

    /// 私有接口直连预设：不填服务器地址，凭证是 token / Cookie。
    public var isNative: Bool { support == .native }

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
                    withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) else { return nil }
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

    private enum CodingKeys: String, CodingKey {
        case id, presetID, name, baseURLString, username, selectedRoots
        case allowSelfSigned, lastScanCount, lastScanDate
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        presetID = try c.decodeIfPresent(String.self, forKey: .presetID) ?? "generic"
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "云盘"
        baseURLString = try c.decodeIfPresent(String.self, forKey: .baseURLString) ?? ""
        username = try c.decodeIfPresent(String.self, forKey: .username) ?? ""
        selectedRoots = try c.decodeIfPresent([String].self, forKey: .selectedRoots) ?? []
        allowSelfSigned = try c.decodeIfPresent(Bool.self, forKey: .allowSelfSigned) ?? false
        lastScanCount = try c.decodeIfPresent(Int.self, forKey: .lastScanCount) ?? 0
        lastScanDate = try c.decodeIfPresent(Date.self, forKey: .lastScanDate)
    }

    public var preset: CloudDrivePreset { CloudDrivePreset.preset(id: presetID) }
    public var baseURL: URL? { URL(string: baseURLString) }
    /// 播放路由用的 sourceID。旧版单云盘账号（primary）保持 "webdav"，
    /// 旧收藏/最近/队列里的云盘歌还能播。
    public var isNative: Bool { preset.isNative }
    public var sourceID: String {
        if id == "primary" { return "webdav" }
        return isNative ? "cloud:\(id)" : "webdav:\(id)"
    }
    /// Keychain 里的凭证键。旧版单云盘保持原键，迁移不用重填密码。
    public var credentialKey: String {
        if id == "primary" { return "primary-webdav" }
        return isNative ? "cloud-\(id)" : "webdav-\(id)"
    }

    /// 私有接口直连的目录是文件夹 id（不是路径）：只去重，选了整个云盘
    /// （""）就不用再选子目录，id 本身不能加斜杠。
    public static func normalizedNativeRoots(_ roots: [String]) -> [String] {
        let cleaned = Array(Set(roots)).sorted()
        return cleaned.contains("") ? [""] : cleaned
    }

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
