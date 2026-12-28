import Foundation
import PlaybackCore
#if canImport(SwiftUI)
import SwiftUI
#endif
#if canImport(WebKit)
import WebKit
#endif

// 云盘 App 内网页登录：WKWebView 打开各家登录页，用户自己登录（扫码/
// 账号密码/短信都行），登录成功后自动读取 Cookie（阿里读 localStorage
// 里的 refresh_token），回填添加流程并自动连接验证，凭证只进钥匙串。
// WebDAV 类云盘的网页登录态不能代替 WebDAV 账号密码，只在 App 内打开
// 登录页方便用户生成/复制应用密码，不自动抓取、不冒充已获取。

struct CloudWebLoginConfig {
    let loginURL: URL
    /// 抓取 Cookie 的域名后缀（native 五家）。
    let cookieDomainSuffixes: [String]
    /// 必须出现的 Cookie 名分组：每组至少命中一个才算登录成功。
    let requiredCookieGroups: [[String]]
    /// 当前地址包含任一片段也算登录成功（天翼）。
    let successURLFragments: [String]
    /// 阿里：登录后从 localStorage 读 refresh_token 的脚本。
    let tokenScript: String?
    /// 是否自动抓取凭证（WebDAV 类为 false，只打开网页）。
    let capturesCredential: Bool
    /// 桌面版页面（天翼/115 无移动版）按此宽度缩放整页适配屏幕。
    var desktopViewportWidth: Int? = nil
    let note: String

    static func config(for preset: CloudDrivePreset,
                       serverText: String) -> CloudWebLoginConfig? {
        switch preset.id {
        case "aliyun-direct":
            return CloudWebLoginConfig(
                loginURL: URL(string: "https://www.aliyundrive.com/")!,
                cookieDomainSuffixes: ["aliyundrive.com", "alipan.com"],
                requiredCookieGroups: [],
                successURLFragments: [],
                // 移动 UA 登录后可能落在 alipan.com，token 键名/存储位置
                // 不止一种：localStorage 与 sessionStorage 逐个键扫，
                // 值是 JSON 就取 refresh_token，是裸串就直接用。
                tokenScript: "(function(){try{var stores=[localStorage,sessionStorage];"
                    + "var keys=['token','refresh_token','refreshToken'];"
                    + "for(var s=0;s<stores.length;s++){for(var k=0;k<keys.length;k++){"
                    + "var v=stores[s].getItem(keys[k]);if(!v)continue;"
                    + "try{var o=JSON.parse(v);"
                    + "var t=o.refresh_token||o.refreshToken||(o.token&&o.token.refresh_token)||'';"
                    + "if(t)return t;}catch(e){if(v.length>20)return v;}}}"
                    + "return '';}catch(e){return '';}})()",
                capturesCredential: true,
                note: "登录阿里云盘后会自动获取 refresh_token 并连接，不用手填。")
        case "baidu-direct":
            return CloudWebLoginConfig(
                loginURL: URL(string: "https://pan.baidu.com/wap/home")!,
                cookieDomainSuffixes: ["baidu.com"],
                // wap 登录种的可能是 BDUSS_BFESS，不只 BDUSS。
                requiredCookieGroups: [["BDUSS", "BDUSS_BFESS"]],
                successURLFragments: ["pan.baidu.com/disk/home"],
                tokenScript: nil,
                capturesCredential: true,
                note: "登录百度网盘后会自动获取 Cookie 并连接，不用手填。")
        case "quark-direct":
            return CloudWebLoginConfig(
                loginURL: URL(string: "https://pan.quark.cn/")!,
                cookieDomainSuffixes: ["quark.cn"],
                requiredCookieGroups: [["__pus", "__puus"]],
                successURLFragments: ["pan.quark.cn/drive",
                                      "pan.quark.cn/list"],
                tokenScript: nil,
                capturesCredential: true,
                note: "登录夸克网盘后会自动获取 Cookie 并连接，不用手填。")
        case "pan115-direct":
            return CloudWebLoginConfig(
                loginURL: URL(string: "https://115.com/")!,
                cookieDomainSuffixes: ["115.com"],
                requiredCookieGroups: [["UID"], ["CID"], ["SEID"]],
                successURLFragments: ["115.com/?cid=", "my.115.com"],
                tokenScript: nil,
                capturesCredential: true,
                desktopViewportWidth: 1280,
                note: "登录 115 后会自动获取 Cookie 并连接，不用手填。115 对多端登录敏感，可能挤掉其他网页登录。")
        case "cloud189-direct":
            return CloudWebLoginConfig(
                loginURL: URL(string: "https://cloud.189.cn/")!,
                cookieDomainSuffixes: ["189.cn"],
                // 移动 UA 登录后跳 H5 版（h5.cloud.189.cn/main.html），
                // 种的是 SSON，不是桌面版的 COOKIE_LOGIN_USER；
                // 原检测只认桌面版，所以登录好了也不自动获取。
                requiredCookieGroups: [["COOKIE_LOGIN_USER", "loginUser", "SSON"]],
                // H5 的 main.html 未登录也会打开，不能拿它当成功标志，
                // 靠 SSON 等登录 Cookie 判断；桌面版 /web/main 保留。
                successURLFragments: ["/web/main/file"],
                tokenScript: nil,
                capturesCredential: true,
                desktopViewportWidth: 1280,
                note: "登录天翼云盘后会自动获取 Cookie 并连接，不用手填。")
        case "jianguoyun":
            return CloudWebLoginConfig(
                loginURL: URL(string: "https://www.jianguoyun.com/")!,
                cookieDomainSuffixes: [],
                requiredCookieGroups: [],
                successURLFragments: [],
                tokenScript: nil,
                capturesCredential: false,
                note: "登录后到「账户信息 → 安全选项 → 第三方应用管理」生成应用密码，复制回来填。网页登录态不能代替 WebDAV 应用密码。")
        default:
            // Nextcloud / 群晖 / AList / 桥接 / 通用：打开用户填的服务器
            // 网页登录生成应用密码；没填地址就没有可打开的登录页。
            var text = serverText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            if !text.contains("://") { text = "https://" + text }
            guard let url = URL(string: text) else { return nil }
            return CloudWebLoginConfig(
                loginURL: url,
                cookieDomainSuffixes: [],
                requiredCookieGroups: [],
                successURLFragments: [],
                tokenScript: nil,
                capturesCredential: false,
                note: "登录后在安全设置里生成应用密码，复制回来填。网页登录态不能代替 WebDAV 账号密码。")
        }
    }
}

#if canImport(SwiftUI) && canImport(WebKit)
struct CloudWebLoginView: View {
    let preset: CloudDrivePreset
    let config: CloudWebLoginConfig
    /// 抓到凭证时回调（WebDAV 类不会回调）。
    var onCredential: ((String) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @StateObject private var session = CloudWebLoginSession()
    @State private var status = "在下面登录，登录成功后自动获取…"
    @State private var captured = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Text(config.note)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                CloudWebView(session: session, initialURL: config.loginURL,
                             desktopViewportWidth: config.desktopViewportWidth)
                if config.capturesCredential {
                    HStack(spacing: 12) {
                        if captured {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                        Text(status).font(.footnote)
                        Spacer()
                        Button("登录好了，获取") {
                            Task { await checkNow(manual: true) }
                        }
                        .font(.footnote)
                        .disabled(captured)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
            }
            .navigationTitle("\(preset.name)登录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        session.webView?.goBack()
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    Button {
                        session.webView?.reload()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .task {
                guard config.capturesCredential else { return }
                // 登录跳转/扫码确认没有统一回调，定时检查登录态。
                while !Task.isCancelled && !captured {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    if Task.isCancelled || captured { break }
                    await checkNow(manual: false)
                }
            }
        }
    }

    private func checkNow(manual: Bool) async {
        guard !captured, let webView = session.webView else { return }
        if let script = config.tokenScript {
            let value: String = await withCheckedContinuation { continuation in
                webView.evaluateJavaScript(script) { result, _ in
                    continuation.resume(returning: result as? String ?? "")
                }
            }
            let token = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !token.isEmpty {
                finish(with: token)
                return
            }
        } else {
            let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
                webView.configuration.websiteDataStore.httpCookieStore
                    .getAllCookies { continuation.resume(returning: $0) }
            }
            let now = Date()
            let relevant = cookies.filter { cookie in
                if let expires = cookie.expiresDate, expires < now { return false }
                let domain = cookie.domain.hasPrefix(".")
                    ? String(cookie.domain.dropFirst()) : cookie.domain
                return config.cookieDomainSuffixes.contains {
                    domain == $0 || domain.hasSuffix("." + $0)
                }
            }
            let names = Set(relevant.map(\.name))
            let groupsOK = config.requiredCookieGroups.allSatisfy {
                !$0.filter(names.contains).isEmpty
            }
            let urlOK = config.successURLFragments.contains {
                webView.url?.absoluteString.contains($0) == true
            }
            // 手动点「登录好了，获取」是用户确认已登录：只要有该域名
            // Cookie 就直接抓整段去连接验证，不再被检测条件挡住
            // （各家 Cookie 名/跳转页会变，自动检测漏了还有这条路）。
            if !relevant.isEmpty && (groupsOK || urlOK || manual) {
                // 同名 Cookie 多个域名时优先更具体的域名
                // （cloud.189.cn > 189.cn），值含非法头字符的丢弃，
                // 否则整段 Cookie 头会让服务器回 HTTP 400。
                var byName: [String: (domain: String, value: String)] = [:]
                for cookie in relevant {
                    let value = cookie.value
                    if value.isEmpty || value.contains(";")
                        || value.unicodeScalars.contains(where: {
                            $0.value < 0x20 || $0.value == 0x7f
                        }) { continue }
                    let domain = cookie.domain.hasPrefix(".")
                        ? String(cookie.domain.dropFirst()) : cookie.domain
                    if let old = byName[cookie.name],
                       old.domain.count > domain.count { continue }
                    byName[cookie.name] = (domain, value)
                }
                let header = byName.keys.sorted()
                    .map { "\($0)=\(byName[$0]?.value ?? "")" }
                    .joined(separator: "; ")
                finish(with: header)
                return
            }
        }
        if manual {
            status = "还没检测到登录成功，登录完再点获取，或等自动检测。"
        }
    }

    private func finish(with credential: String) {
        captured = true
        status = "已获取，正在连接验证…"
        onCredential?(credential)
        dismiss()
    }
}

/// 持有 WKWebView 供检查登录态；非持久数据存储，每次登录都是干净会话，
/// 抓到的 Cookie 只回填添加流程进钥匙串，不留在网页存储里。
final class CloudWebLoginSession: ObservableObject {
    weak var webView: WKWebView?
}

#if os(iOS)
struct CloudWebView: UIViewRepresentable {
    let session: CloudWebLoginSession
    let initialURL: URL
    var desktopViewportWidth: Int? = nil

    func makeUIView(context: Context) -> WKWebView {
        let webView = makeCloudWebView(session: session, desktopViewportWidth: desktopViewportWidth)
        webView.load(URLRequest(url: initialURL))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
#elseif os(macOS)
struct CloudWebView: NSViewRepresentable {
    let session: CloudWebLoginSession
    let initialURL: URL
    var desktopViewportWidth: Int? = nil

    func makeNSView(context: Context) -> WKWebView {
        let webView = makeCloudWebView(session: session, desktopViewportWidth: desktopViewportWidth)
        webView.load(URLRequest(url: initialURL))
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
#endif

private func makeCloudWebView(session: CloudWebLoginSession,
                              desktopViewportWidth: Int?) -> WKWebView {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    if let width = desktopViewportWidth {
        // 天翼/115 只有桌面版登录页：注入 viewport 按桌面宽度整页
        // 缩放适配屏幕，不再截断右侧登录框；双指可放大。
        let script = WKUserScript(
            source: "(function(){var m=document.querySelector('meta[name=viewport]');"
                + "if(!m){m=document.createElement('meta');m.name='viewport';"
                + "document.head.appendChild(m);}"
                + "m.content='width=\(width)';})()",
            injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        configuration.userContentController.addUserScript(script)
    }
    let webView = WKWebView(frame: .zero, configuration: configuration)
    // 移动 UA 拿移动版登录页（阿里/百度/夸克自适应手机宽度）；
    // 桌面版页面靠上面的 viewport 缩放适配。
    webView.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_4 like Mac OS X) "
        + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 Mobile/15E148 Safari/604.1"
    webView.allowsBackForwardNavigationGestures = true
    #if os(iOS)
    webView.scrollView.minimumZoomScale = 0.3
    webView.scrollView.maximumZoomScale = 3
    webView.scrollView.bouncesZoom = true
    #endif
    session.webView = webView
    return webView
}
#endif
