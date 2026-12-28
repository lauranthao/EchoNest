import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(SwiftUI)
import SwiftUI
#endif

/// 公开更新源。仓库公开并发布 Release 后，检测更新会读到最新版；
/// 私有仓未登录时 GitHub 返回 404，界面如实提示查不到，不假装有更新。
enum UpdateSource {
    static let latestReleaseURL = URL(
        string: "https://api.github.com/repos/lauranthao/Soda-Commercial/releases/latest")!
    static let releasesPageURL = URL(
        string: "https://github.com/lauranthao/Soda-Commercial/releases")!
}

enum UpdateCheckResult: Equatable {
    case upToDate(latestTag: String)
    case updateAvailable(tag: String, pageURL: URL?)
    case unavailable(reason: String)
}

enum UpdateChecker {
    /// 从标签里抽版本号数字，如 "v0.1.0-build14" -> [0, 1, 0, 14]。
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
        let current = versionNumbers(in: currentVersion) + versionNumbers(in: currentBuild)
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
    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
    }
    static var currentBuild: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "14"
    }

    var body: some View {
        Form {
            Section {
                VStack(spacing: 6) {
                    Image(systemName: "music.note")
                        .font(.system(size: 44))
                        .foregroundStyle(.tint)
                    Text("EchoNest").font(.title2.bold())
                    Text("版本 \(Self.currentVersion) build \(Self.currentBuild)")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text("发行人 HAo Studio")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
            Section("隐私说明") {
                Text("EchoNest 只播放本地文件、你自己服务器和你自己云盘里的音乐。没有账号、没有订阅、不做跟踪；服务器与云盘凭证只存在这台设备的钥匙串（Keychain）里，不上传。播放和封面、歌词请求直接在设备与你的服务器/云盘之间进行。检测更新时只向公开更新源查询最新版本号，不发送任何个人信息。")
                    .font(.footnote)
            }
            Section("开源许可") {
                Text("本应用未使用第三方开源库：iOS 端只用 Apple 系统框架（SwiftUI、AVFoundation、AVKit、MediaPlayer、CryptoKit、Security、CoreImage、UniformTypeIdentifiers），服务端为无依赖 Node.js。Subsonic / OpenSubsonic、WebDAV 为公开协议，Navidrome、Jellyfin、Nextcloud 等为各自项目的商标，EchoNest 与其无隶属关系。")
                    .font(.footnote)
            }
        }
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
    }
}
#endif
