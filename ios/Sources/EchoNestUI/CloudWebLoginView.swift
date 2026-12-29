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
    /// 抓取 Cookie 的域名后缀（native 直连各家）。
    let cookieDomainSuffixes: [String]
    /// 必须出现的 Cookie 名分组：每组至少命中一个才算登录成功。
    let requiredCookieGroups: [[String]]
    /// 当前地址包含任一片段也算登录成功。
    let successURLFragments: [String]
    /// 阿里：登录后从 localStorage 读 refresh_token 的脚本。
    let tokenScript: String?
    /// 是否自动抓取凭证（WebDAV 类为 false，只打开网页）。
    let capturesCredential: Bool
    /// 桌面版页面（115 无移动版）按此宽度缩放整页适配屏幕。
    var desktopViewportWidth: Int? = nil
    let note: String
    /// 桌面 UA：阿里/115 的登录态只在桌面版成立（见各配置注释），
    /// 移动 UA 会落 H5 版，抓到的凭证和桌面接口对不上。
    var usesDesktopUserAgent = false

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
        case "guangya-direct":
            return CloudWebLoginConfig(
                loginURL: URL(string: "https://www.guangyapan.com/")!,
                cookieDomainSuffixes: ["guangyapan.com"],
                requiredCookieGroups: [],
                successURLFragments: [],
                // 登录后 localStorage 里扫 access_token/refresh_token，
                // 两段换行拼回（refresh 可空）。
                tokenScript: "(function(){try{var access='',refresh='';"
                    + "function find(o,d){if(!o||d>4||typeof o!=='object')return;"
                    + "if(!access&&(o.access_token||o.accessToken))access=o.access_token||o.accessToken;"
                    + "if(!refresh&&(o.refresh_token||o.refreshToken))refresh=o.refresh_token||o.refreshToken;"
                    + "for(var k in o)find(o[k],d+1);}"
                    + "var stores=[localStorage,sessionStorage];"
                    + "for(var s=0;s<stores.length;s++){"
                    + "for(var i=0;i<stores[s].length;i++){"
                    + "var v=stores[s].getItem(stores[s].key(i));if(!v)continue;"
                    + "try{find(JSON.parse(v),0);}catch(e){}}}"
                    + "if(!access)return '';"
                    + "return refresh?access+'\\n'+refresh:access;"
                    + "}catch(e){return '';}})()",
                capturesCredential: true,
                desktopViewportWidth: 1280,
                note: "登录光鸭云盘后会自动获取 token 并连接，不用手填。",
                usesDesktopUserAgent: true)
        case "pan123-direct":
            return CloudWebLoginConfig(
                loginURL: URL(string: "https://yun.123pan.com/")!,
                cookieDomainSuffixes: ["123pan.com"],
                requiredCookieGroups: [],
                successURLFragments: [],
                // 登录后 localStorage 里扫 token（JWT 形如三段点分）。
                tokenScript: "(function(){try{var found='';"
                    + "function scan(v){if(found||!v)return;"
                    + "var m=String(v).match(/eyJ[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+/);"
                    + "if(m)found=m[0];}"
                    + "var stores=[localStorage,sessionStorage];"
                    + "for(var s=0;s<stores.length;s++){"
                    + "for(var i=0;i<stores[s].length;i++){"
                    + "scan(stores[s].getItem(stores[s].key(i)));}}"
                    + "return found;}catch(e){return '';}})()",
                capturesCredential: true,
                desktopViewportWidth: 1280,
                note: "登录 123 网盘后会自动获取 token 并连接；也可以直接填手机号/邮箱和密码连接。",
                usesDesktopUserAgent: true)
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
            // 只开 http/https 网页：手填的 file:// / data: 之类不能被塞进 WKWebView 加载。
            guard let url = URL(string: text),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  url.host?.isEmpty == false else { return nil }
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
            let manualOK = manual
            if !relevant.isEmpty && (groupsOK || urlOK || manualOK) {
                // 同名 Cookie 多个域名时优先更具体的域名
                // 值含非法头字符的丢弃，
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
                if !header.isEmpty {
                    finish(with: header)
                    return
                }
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
        // 115 只有桌面版登录页：注入 viewport 按桌面宽度整页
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
    // 百度走移动版登录页；阿里/夸克/115 必须桌面 UA：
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
