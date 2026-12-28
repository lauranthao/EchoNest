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
    /// 桌面 UA：天翼/阿里/115 的登录态只在桌面版成立（见各配置注释），
    /// 移动 UA 会落 H5 版，抓到的凭证和桌面接口对不上。
    var usesDesktopUserAgent = false
    /// 只抓这些名字的 Cookie（天翼只认 COOKIE_LOGIN_USER，整段拍平
    /// 发送会带上其他子域的跟踪 Cookie，接口直接回 HTTP 400）。
    var captureCookieNames: [String]? = nil
    /// 手动点「登录好了，获取」也必须命中 requiredCookieGroups
    /// （天翼没拿到桌面会话时抓了也连不上，不如等跳转完成）。
    var manualRequiresGroups = false
    /// 登录后先在登录网页内同通道调一次接口验证再抓取（天翼）：
    /// 会话绑登录 IP，网页内 fetch 与登录同出口，通了说明 Cookie
    /// 本身没问题；没通（还在跳转/会话没绑好）不抓、继续等，
    /// 避免抓到半成品 Cookie 出去怎么试都对不上。
    var webViewValidationURL: URL? = nil

    static func config(for preset: CloudDrivePreset,
                       serverText: String) -> CloudWebLoginConfig? {
        switch preset.id {
        case "aliyun-direct":
            return CloudWebLoginConfig(
                // 桌面版登录页：移动 UA 会落 H5/引导下载 App，登录态
                // 不写进桌面版的 localStorage token，抓不到 refresh_token。
                loginURL: URL(string: "https://www.alipan.com/sign/in")!,
                cookieDomainSuffixes: ["aliyundrive.com", "alipan.com"],
                requiredCookieGroups: [],
                successURLFragments: [],
                // localStorage 与 sessionStorage 全部键扫 refresh_token
                // （键名/嵌套层级不止一种），JSON 递归找，裸串直接用。
                tokenScript: "(function(){try{function find(o,d){"
                    + "if(!o||d>4)return '';if(typeof o==='string')return '';"
                    + "var t=o.refresh_token||o.refreshToken;if(t)return t;"
                    + "for(var k in o){var r=find(o[k],d+1);if(r)return r;}"
                    + "return '';}"
                    + "var stores=[localStorage,sessionStorage];"
                    + "for(var s=0;s<stores.length;s++){"
                    + "for(var i=0;i<stores[s].length;i++){"
                    + "var v=stores[s].getItem(stores[s].key(i));if(!v)continue;"
                    + "try{var t=find(JSON.parse(v),0);if(t)return t;}"
                    + "catch(e){}}}"
                    + "return '';}catch(e){return '';}})()",
                capturesCredential: true,
                desktopViewportWidth: 1280,
                note: "登录阿里云盘后会自动获取 refresh_token 并连接，不用手填。可以用阿里云盘 App 扫码，或短信验证码登录。",
                usesDesktopUserAgent: true)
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
                // 移动 UA 打开 pan.quark.cn 会被跳到推广 H5 页，
                // 根本到不了登录页；必须桌面 UA + 整页缩放。
                desktopViewportWidth: 1280,
                note: "登录夸克网盘后会自动获取 Cookie 并连接，不用手填。可以用夸克 App 扫码登录。",
                usesDesktopUserAgent: true)
        case "pan115-direct":
            return CloudWebLoginConfig(
                loginURL: URL(string: "https://115.com/")!,
                cookieDomainSuffixes: ["115.com"],
                requiredCookieGroups: [["UID"], ["CID"], ["SEID"]],
                successURLFragments: ["115.com/?cid=", "my.115.com"],
                tokenScript: nil,
                capturesCredential: true,
                desktopViewportWidth: 1280,
                note: "登录 115 后会自动获取 Cookie 并连接，不用手填。115 对多端登录敏感，可能挤掉其他网页登录。",
                usesDesktopUserAgent: true)
        case "cloud189-direct":
            return CloudWebLoginConfig(
                // 桌面版登录入口（公开实现同款）：走统一登录后跳回
                // cloud.189.cn 建立桌面会话 COOKIE_LOGIN_USER。
                // 移动 UA 登录落 H5 版只种 SSON，桌面接口不认，
                // listFiles 直接回 HTTP 400 InvalidSessionKey
                // （cookieUserSession is null，已实测）。
                loginURL: URL(string: "https://cloud.189.cn/api/portal/loginUrl.action?redirectURL=https%3A%2F%2Fcloud.189.cn%2Fmain.action")!,
                cookieDomainSuffixes: ["189.cn"],
                requiredCookieGroups: [["COOKIE_LOGIN_USER"]],
                successURLFragments: [],
                tokenScript: nil,
                capturesCredential: true,
                desktopViewportWidth: 1280,
                note: "登录天翼云盘后会自动获取 Cookie 并连接，不用手填。登录后等页面跳转完成再获取。",
                usesDesktopUserAgent: true,
                captureCookieNames: ["COOKIE_LOGIN_USER"],
                manualRequiresGroups: true,
                webViewValidationURL: URL(string: "https://cloud.189.cn/api/open/file/listFiles.action?folderId=-11&pageNum=1&pageSize=1&mediaType=0&iconOption=5&orderBy=lastOpTime&descending=true")!)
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
    /// 天翼 Cookie 跳转过程中会轮换，要求连续两次检测值不变才抓。
    @State private var stableHeader = ""
    @State private var stableCount = 0
    @State private var validationAttempts = 0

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
                             desktopViewportWidth: config.desktopViewportWidth,
                             usesDesktopUserAgent: config.usesDesktopUserAgent)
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
            // 天翼例外：没拿到 COOKIE_LOGIN_USER 抓了也连不上，
            // 手动也要等桌面会话建立。
            let manualOK = manual && (!config.manualRequiresGroups || groupsOK)
            if !relevant.isEmpty && (groupsOK || urlOK || manualOK) {
                // 同名 Cookie 多个域名时优先更具体的域名
                // （cloud.189.cn > 189.cn），值含非法头字符的丢弃，
                // 否则整段 Cookie 头会让服务器回 HTTP 400。
                var byName: [String: (domain: String, value: String)] = [:]
                for cookie in relevant {
                    if let only = config.captureCookieNames,
                       !only.contains(cookie.name) { continue }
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
                if !header.isEmpty {
                    if let validationURL = config.webViewValidationURL {
                        if await validateInWebView(
                            webView: webView, url: validationURL,
                            header: header, manual: manual) {
                            finish(with: header)
                        }
                        return
                    }
                    finish(with: header)
                    return
                }
            }
        }
        if manual {
            status = "还没检测到登录成功，登录完再点获取，或等自动检测。"
        }
    }

    /// 天翼同通道验证：Cookie 值先稳定（连续两次不变、页面已跳回
    /// cloud.189.cn），再在登录网页内 fetch 一次列表接口。网页内
    /// 通了才抓取；回 check ip 说明会话还没绑到当前出口，继续等
    /// 跳转/轮换，不把半成品抓出去。验证本身失败（网络等）重试
    /// 两次后放行，出去后接口双栈还会再试。
    private func validateInWebView(webView: WKWebView, url: URL,
                                   header: String,
                                   manual: Bool) async -> Bool {
        if header == stableHeader {
            stableCount += 1
        } else {
            stableHeader = header
            stableCount = 1
            validationAttempts = 0
        }
        guard webView.url?.host == url.host else {
            status = "已登录，等页面跳转完成…"
            return false
        }
        if !manual && stableCount < 2 {
            status = "已登录，正在确认登录状态…"
            return false
        }
        let script = "const r = await fetch(validationURL, "
            + "{credentials: 'include', "
            + "headers: {'Accept': 'application/json'}});"
            + "return (await r.text()).slice(0, 2000);"
        let text: String
        do {
            let result = try await webView.callAsyncJavaScript(
                script, arguments: ["validationURL": url.absoluteString],
                in: nil, contentWorld: .page)
            text = result as? String ?? ""
        } catch {
            validationAttempts += 1
            if validationAttempts >= 2 { return true }
            status = "已登录，正在确认登录状态…"
            return false
        }
        if text.lowercased().contains("check ip")
            || text.contains("InvalidSessionKey") {
            validationAttempts += 1
            if validationAttempts >= 4 {
                // 网页内都对不上：多半会话绑的是别的出口，放行
                // 让接口层双栈+刷新再试，不在这里死等。
                return true
            }
            status = "登录状态还没稳定，等几秒自动重试…"
            return false
        }
        return true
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
    var usesDesktopUserAgent = false

    func makeUIView(context: Context) -> WKWebView {
        let webView = makeCloudWebView(session: session, desktopViewportWidth: desktopViewportWidth,
                                       usesDesktopUserAgent: usesDesktopUserAgent)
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
    var usesDesktopUserAgent = false

    func makeNSView(context: Context) -> WKWebView {
        let webView = makeCloudWebView(session: session, desktopViewportWidth: desktopViewportWidth,
                                       usesDesktopUserAgent: usesDesktopUserAgent)
        webView.load(URLRequest(url: initialURL))
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
#endif

private func makeCloudWebView(session: CloudWebLoginSession,
                              desktopViewportWidth: Int?,
                              usesDesktopUserAgent: Bool = false) -> WKWebView {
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
    // 百度走移动版登录页；天翼/阿里/夸克/115 必须桌面 UA：
    // 移动 UA 分别落 H5 版、引导下载 App、推广页，登录态与
    // 接口对不上。桌面版页面靠上面的 viewport 缩放适配。
    webView.customUserAgent = usesDesktopUserAgent
        ? "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
            + "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0 Safari/537.36"
        : "Mozilla/5.0 (iPhone; CPU iPhone OS 17_4 like Mac OS X) "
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
