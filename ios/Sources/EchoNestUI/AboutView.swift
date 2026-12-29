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
    case updateAvailable(tag: String, pageURL: URL?)
    case unavailable(reason: String)
}

enum UpdateChecker {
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

    static func evaluate(tag: String, pageURL: URL?,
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
        return isNewer(latest: latest, than: current)
            ? .updateAvailable(tag: tag, pageURL: pageURL)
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
            return evaluate(tag: tag, pageURL: page,
                            currentVersion: currentVersion, currentBuild: currentBuild)
        } catch {
            return .unavailable(reason: "检测失败：\(error.localizedDescription)")
        }
    }
}

#if canImport(SwiftUI)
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
    @State private var widgetDiag: [String] = []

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
            Section("小组件诊断") {
                if widgetDiag.isEmpty {
                    Text("检测中…").font(.footnote).foregroundStyle(.secondary)
                } else {
                    ForEach(widgetDiag, id: \.self) { line in
                        Text(line).font(.footnote)
                    }
                }
                Button("重新检测") { widgetDiag = Self.widgetDiagnostics() }
                    .font(.footnote)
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
        .task { widgetDiag = Self.widgetDiagnostics() }
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// 小组件共享通道自检：容器是否拿到、defaults 写后读回、
    /// 共享文件在不在、最近一次发布时间。容器拿不到基本就是
    /// 自签剥掉了 App Group，小组件必然读不到数据。
    static func widgetDiagnostics() -> [String] {
        let groupID = "group.com.haostudio.echonest"
        var lines: [String] = []
        let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: groupID)
        lines.append(container != nil
            ? "共享容器：已拿到"
            : "共享容器：拿不到（签名未保留 App Group，小组件读不到数据）")
        let defaults = UserDefaults(suiteName: groupID)
        if let defaults {
            let probe = Date().timeIntervalSince1970
            defaults.set(probe, forKey: "echonest.widget.diagProbe")
            let back = defaults.double(forKey: "echonest.widget.diagProbe")
            lines.append(abs(back - probe) < 0.001
                ? "共享设置写后读回：一致"
                : "共享设置写后读回：不一致")
        } else {
            lines.append("共享设置：拿不到")
        }
        var updatedAt = defaults?.double(forKey: "echonest.widget.updatedAt") ?? 0
        var title = defaults?.string(forKey: "echonest.widget.title") ?? ""
        if let container {
            let file = container.appendingPathComponent("widget-state.json")
            if let data = try? Data(contentsOf: file),
               let json = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any] {
                lines.append("共享文件：已写入")
                if updatedAt <= 0 {
                    updatedAt = (json["updatedAt"] as? NSNumber)?.doubleValue ?? 0
                }
                if title.isEmpty { title = json["title"] as? String ?? "" }
            } else {
                lines.append("共享文件：还没有（播放一首歌后再看）")
            }
        }
        if updatedAt > 0 {
            let f = DateFormatter()
            f.dateFormat = "HH:mm:ss"
            lines.append("最近发布时间：\(f.string(from: Date(timeIntervalSince1970: updatedAt)))")
        } else {
            lines.append("最近发布时间：还没发布过（播放一首歌后再看）")
        }
        lines.append(title.isEmpty ? "最近歌曲：无" : "最近歌曲：\(title)")
        return lines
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
