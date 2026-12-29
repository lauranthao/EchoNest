import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(SwiftUI)
import SwiftUI
#endif
#if canImport(UIKit)
import UIKit
#endif

/// 公开更新源。仓库公开并发布 Release 后，检测更新会读到最新版；
/// 私有仓未登录时 GitHub 返回 404，界面如实提示查不到，不假装有更新。
enum UpdateSource {
    static let latestReleaseURL = URL(
        string: "https://api.github.com/repos/lauranthao/EchoNest/releases/latest")!
    static let releasesPageURL = URL(
        string: "https://github.com/lauranthao/EchoNest/releases")!
}

enum UpdateCheckResult: Equatable {
    case upToDate(latestTag: String)
    case updateAvailable(tag: String, notes: String?, pageURL: URL?, downloadURL: URL?)
    case unavailable(reason: String)
}

enum UpdateChecker {
    /// 「自动检测更新」开关的持久化键（设置/关于页共用，默认开）。
    static let autoCheckDefaultsKey = "echonest.autoCheckUpdate"

    /// 启动时是否自动查更新。没设过默认开；关了只影响启动自动查，
    /// 关于页手动「检查更新」不受影响。
    static var autoCheckEnabled: Bool {
        UserDefaults.standard.object(forKey: autoCheckDefaultsKey) as? Bool ?? true
    }

    /// 从标签里抽版本号数字，如 "v0.1.0-build15" -> [0, 1, 0, 14]。
    static func versionNumbers(in text: String) -> [Int] {
        var numbers: [Int] = []
        var current = ""
        for ch in text {
            if ch.isNumber {
                current.append(ch)
            } else if !current.isEmpty {
                numbers.append(Int(current) ?? 0)
                current = ""
            }
        }
        if !current.isEmpty { numbers.append(Int(current) ?? 0) }
        return numbers
    }

    /// latest 是否比 current 新（逐段比，短的补 0）。
    static func isNewer(latest: [Int], than current: [Int]) -> Bool {
        let count = max(latest.count, current.count)
        for i in 0..<count {
            let l = i < latest.count ? latest[i] : 0
            let c = i < current.count ? current[i] : 0
            if l != c { return l > c }
        }
        return false
    }

    static func evaluate(tag: String, notes: String? = nil, pageURL: URL?,
                         downloadURL: URL? = nil,
                         currentVersion: String, currentBuild: String) -> UpdateCheckResult {
        let latest = versionNumbers(in: tag)
        let version = versionNumbers(in: currentVersion)
        // 版本号本身读不到（"未知"）就如实说无法判断；不能只拿 build 号
        // 拼进比较数组，否则 build 65 会被当成主版本 65，永远报「已是最新」。
        guard !version.isEmpty else {
            return .unavailable(reason: "当前版本未知，无法判断是否有新版本。")
        }
        let current = version + versionNumbers(in: currentBuild)
        guard !latest.isEmpty else {
            return .unavailable(reason: "公开源最新标签「\(tag)」里没有可识别的版本号。")
        }
        // 按版本号+build 号逐段比：分支构建 build 高于发行版时不提示，
        // 不会把发行版误报成降级更新。
        return isNewer(latest: latest, than: current)
            ? .updateAvailable(tag: tag, notes: notes, pageURL: pageURL,
                               downloadURL: downloadURL)
            : .upToDate(latestTag: tag)
    }

    static func check(currentVersion: String, currentBuild: String) async -> UpdateCheckResult {
        var request = URLRequest(url: UpdateSource.latestReleaseURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .unavailable(reason: "更新源没有返回有效响应。")
            }
            if http.statusCode == 404 {
                return .unavailable(
                    reason: "查不到公开更新：仓库未公开，或还没有发布 Release。当前版本 \(currentVersion) build \(currentBuild)。")
            }
            guard http.statusCode == 200 else {
                return .unavailable(reason: "更新源返回 HTTP \(http.statusCode)，稍后再试。")
            }
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = json["tag_name"] as? String, !tag.isEmpty else {
                return .unavailable(reason: "更新源返回内容无法识别。")
            }
            let page = (json["html_url"] as? String).flatMap(URL.init(string:))
            let notes = (json["body"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let assets = json["assets"] as? [[String: Any]] ?? []
            let download = assets.first {
                ($0["name"] as? String)?.lowercased().hasSuffix(".ipa") == true
            }.flatMap { ($0["browser_download_url"] as? String).flatMap(URL.init(string:)) }
            return evaluate(tag: tag, notes: notes?.isEmpty == true ? nil : notes,
                            pageURL: page, downloadURL: download,
                            currentVersion: currentVersion, currentBuild: currentBuild)
        } catch {
            return .unavailable(reason: "检测失败：\(error.localizedDescription)")
        }
    }
}

#if canImport(SwiftUI)
/// 检查更新段：关于页与设置关于子页共用。手动点才查，结果人话显示，
/// 有新版给版本号+更新说明+下载/发行页链接。
struct UpdateCheckSection: View {
    @AppStorage(UpdateChecker.autoCheckDefaultsKey)
    private var autoCheckUpdate = true
    @State private var checking = false
    @State private var status: String?
    @State private var notes: String?
    @State private var pageURL: URL?
    @State private var downloadURL: URL?
    var body: some View {
        Section("更新") {
            Toggle(isOn: $autoCheckUpdate) {
                Label("自动检测更新", systemImage: "arrow.triangle.2.circlepath")
            }
            Text("打开后启动时自动查一次，有新版才提示；关了启动不查，手动点「检查更新」照样能查。")
                .font(.footnote).foregroundStyle(.secondary)
            Button {
                checking = true
                status = nil; notes = nil; pageURL = nil; downloadURL = nil
                Task {
                    let result = await UpdateChecker.check(
                        currentVersion: AboutView.currentVersion,
                        currentBuild: AboutView.currentBuild)
                    switch result {
                    case .upToDate(let tag):
                        status = "已是最新，公开源最新为 \(tag)，当前 \(AboutView.currentVersion) build \(AboutView.currentBuild)。"
                    case .updateAvailable(let tag, let body, let page, let download):
                        status = "有新版本 \(tag)，当前 \(AboutView.currentVersion) build \(AboutView.currentBuild)。"
                        notes = body
                        pageURL = page ?? UpdateSource.releasesPageURL
                        downloadURL = download
                    case .unavailable(let reason):
                        status = reason
                    }
                    checking = false
                }
            } label: {
                HStack {
                    Label("检查更新", systemImage: "arrow.triangle.2.circlepath")
                    if checking { Spacer(); ProgressView().controlSize(.small) }
                }
            }
            .disabled(checking)
            if let status {
                Text(status).font(.footnote).foregroundStyle(.secondary)
            }
            if let notes {
                Text(notes).font(.footnote).foregroundStyle(.secondary)
                    .lineLimit(12)
            }
            if let downloadURL {
                Link("下载新版本", destination: downloadURL)
            }
            if let pageURL {
                Link("打开发行页", destination: pageURL)
            }
        }
    }
}

struct AboutView: View {
    // 读不到就如实说未知，不写死回退版本冒充当前版（会误报/漏报更新）。
    static var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
            .flatMap { $0.isEmpty ? nil : $0 } ?? "未知"
    }
    static var currentBuild: String {
        (Bundle.main.infoDictionary?["CFBundleVersion"] as? String)
            .flatMap { $0.isEmpty ? nil : $0 } ?? "未知"
    }

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Form {
            Section {
                VStack(spacing: 8) {
                    AppLogoView(size: 92)
                        .shadow(color: EchoTheme.shadow(scheme), radius: 14, y: 6)
                    Text("EchoNest").font(.echoRoundedTitle)
                    Text("v\(Self.currentVersion) (\(Self.currentBuild))")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                    Text("发行人 HAo Studio")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            }
            Section("链接") {
                linkRow("官网", icon: "globe",
                        url: "https://lauranthao.github.io/EchoNest/")
                linkRow("开源地址 GitHub", icon: "chevron.left.forwardslash.chevron.right",
                        url: "https://github.com/lauranthao/EchoNest")
                linkRow("反馈问题 Issue", icon: "exclamationmark.bubble",
                        url: "https://github.com/lauranthao/EchoNest/issues")
                linkRow("更新日志 Releases", icon: "sparkles",
                        url: "https://github.com/lauranthao/EchoNest/releases")
            }
            UpdateCheckSection()
            Section("版本说明") {
                Text("本版本不包含桌面与锁屏小组件（相关源码保留在仓库 ios/Widget/，自签构建未启用 App Group 与小组件扩展），所以设置和桌面都看不到小组件入口。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("鸣谢") {
                Text("感谢开源社区与公开协议：Subsonic / OpenSubsonic、WebDAV，以及 Navidrome、Jellyfin、Nextcloud 等项目提供的服务器与协议文档。EchoNest 与上述项目无隶属关系。")
                    .font(.footnote)
            }
            Section {
                Text("© 2026 HAo Studio").font(.footnote).foregroundStyle(.secondary)
            }
            Section("隐私说明") {
                Text("EchoNest 只播放本地文件、你自己服务器和你自己云盘里的音乐。没有账号、没有订阅、不做跟踪；服务器与云盘凭证只存在这台设备的钥匙串（Keychain）里，不上传。播放和封面、歌词请求直接在设备与你的服务器/云盘之间进行。检测更新时只向公开更新源查询最新版本号，不发送任何个人信息。")
                    .font(.footnote)
            }
            Section("开源许可") {
                Text("EchoNest 以 Mozilla Public License 2.0（MPL-2.0）开源。歌词逐字渲染、流动封面背景与播放控件使用 MelismaKit（AGPL-3.0，源码：github.com/kmgcc/melismakit）。音频转码使用 FFmpeg 与 FFmpegKit（LGPL-3.0，源码：github.com/jaywcjlove/ffmpeg-kit 与 ffmpeg.org）。其余 iOS 端只用 Apple 系统框架（SwiftUI、AVFoundation、AVKit、MediaPlayer、CryptoKit、Security、CoreImage、UniformTypeIdentifiers），服务端为无依赖 Node.js。Subsonic / OpenSubsonic、WebDAV 为公开协议，Navidrome、Jellyfin、Nextcloud 等为各自项目的商标，EchoNest 与其无隶属关系。")
                    .font(.footnote)
            }
        }
        .echoFormBackdrop()
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// 链接行：彩色图标块 + 标题 + 系统外链箭头。
    private func linkRow(_ title: String, icon: String, url: String) -> some View {
        HStack(spacing: EchoSpace.m) {
            EchoGlyphTile(systemName: icon, tint: linkTint(icon))
            if let url = URL(string: url) {
                Link(title, destination: url)
                    .foregroundStyle(.primary)
            } else {
                Text(title)
            }
            Spacer(minLength: 0)
            Image(systemName: "arrow.up.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 44)
    }

    private func linkTint(_ icon: String) -> Color {
        switch icon {
        case "globe": return Color(red: 0.20, green: 0.56, blue: 0.92)
        case "exclamationmark.bubble": return Color(red: 0.97, green: 0.64, blue: 0.16)
        case "sparkles": return Color(red: 0.66, green: 0.36, blue: 0.90)
        default: return Color(red: 0.25, green: 0.28, blue: 0.34)
        }
    }
}
#endif

#if canImport(SwiftUI)
/// App 真图标（echo ring + note 原图）：从 Bundle 的 CFBundleIcons 读
/// actool 生成的图标文件，不用 SF Symbol 占位。关于页/引导页/空状态共用。
struct AppLogoView: View {
    var size: CGFloat = 88
    var body: some View {
        Group {
            if let image = Self.appIconImage() {
                image.resizable().scaledToFit()
            } else {
                Image(systemName: "waveform.circle.fill")
                    .resizable().scaledToFit()
                    .foregroundStyle(.tint)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.2237, style: .continuous))
        .accessibilityHidden(true)
    }

    private static func appIconImage() -> Image? {
        #if canImport(UIKit)
        if let icons = Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any],
           let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
           let files = primary["CFBundleIconFiles"] as? [String],
           let name = files.last,
           let ui = UIImage(named: name) {
            return Image(uiImage: ui)
        }
        if let ui = UIImage(named: "AppIcon") { return Image(uiImage: ui) }
        return nil
        #else
        return nil
        #endif
    }
}
#endif
