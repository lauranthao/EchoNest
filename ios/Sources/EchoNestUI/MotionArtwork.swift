import Foundation
import PlaybackCore
#if canImport(SwiftUI)
import SwiftUI
#endif
#if os(iOS) && canImport(AVFoundation)
import AVFoundation
#endif
#if os(iOS) && canImport(UIKit)
import UIKit
#endif

/// Apple Music 动态封面（motion artwork）。
/// MusicKit 公开接口不给动态封面，自签也没有开发者令牌；可用路线是
/// 网页播放器自己的匿名令牌（music.apple.com 公开 JS 包里内嵌、
/// 无需登录）调 amp-api 目录接口 extend=editorialVideo，取
/// motionDetailSquare 的 HLS 视频。令牌会轮换：按 JWT exp 缓存，
/// 401 时清掉重新取。专辑没有动态版就返回 nil，界面回落静态封面，
/// 不拿别的视频冒充。
actor MotionArtworkService {
    static let shared = MotionArtworkService()

    private var token: String?
    private var tokenExpiry: Date = .distantPast
    // 专辑 id -> (动态封面地址, 记录时间)；无动态版记 nil，24 小时后重试。
    private var cache: [String: (url: URL?, at: Date)] = [:]
    private var inFlight: [String: Task<URL?, Never>] = [:]

    func motionURL(for track: Track) async -> URL? {
        guard track.sourceID.hasPrefix("appleMusic:") else { return nil }
        // 资料库 albumID 是本地数字 id 不是目录 id，旧版直接拿去
        // amp-api 必 404 还缓存无动态版。逐个候选试，404 换下一个。
        for albumID in await catalogAlbumIDs(for: track) {
            if let url = await motionURL(albumID: albumID) { return url }
        }
        return nil
    }

    private func catalogAlbumIDs(for track: Track) async -> [String] {
        var ids: [String] = []
        if let searched = await iTunesSearchAlbumID(
            artist: track.artist, album: track.album ?? track.title) {
            ids.append(searched)
        }
        if let albumID = track.albumID,
           let raw = albumID.split(separator: ":").last,
           raw.allSatisfy(\.isNumber), !ids.contains(String(raw)) {
            ids.append(String(raw))
        }
        return ids
    }

    /// Apple Music 真实档位（amp-api audioTraits，实测 Blinding
    /// Lights 返回 atmos/lossless/lossy-stereo/spatial）。
    func audioTraitsText(for track: Track) async -> String? {
        guard track.sourceID.hasPrefix("appleMusic:") else { return nil }
        var songIDs: [String] = []
        let parts = track.sourceTrackID.split(separator: ":").map(String.init)
        if parts.count == 2, parts[0] == "catalog" { songIDs.append(parts[1]) }
        if let searched = await iTunesSearchSongID(
            artist: track.artist, title: track.title),
           !songIDs.contains(searched) { songIDs.append(searched) }
        for songID in songIDs {
            if let traits = await fetchAudioTraits(songID: songID) {
                var parts = ["Apple Music"]
                if traits.contains("atmos") || traits.contains("spatial") {
                    parts.append("杜比全景声可用")
                }
                if traits.contains("hi-res-lossless") {
                    parts.append("高解析无损可用")
                } else if traits.contains("lossless") {
                    parts.append("无损可用")
                }
                if parts.count == 1 { parts.append("AAC") }
                return parts.joined(separator: " · ")
            }
        }
        return nil
    }

    private func iTunesSearchSongID(artist: String, title: String) async -> String? {
        struct Item: Decodable { let trackId: Int?; let trackName: String?
            let artistName: String? }
        struct Response: Decodable { let results: [Item] }
        for country in ["US", "TW", "HK"] {
            var c = URLComponents(string: "https://itunes.apple.com/search")
            c?.queryItems = [URLQueryItem(name: "term", value: "\(artist) \(title)"),
                URLQueryItem(name: "media", value: "music"),
                URLQueryItem(name: "entity", value: "song"),
                URLQueryItem(name: "limit", value: "10"),
                URLQueryItem(name: "country", value: country)]
            guard let url = c?.url,
                  let (data, resp) = try? await URLSession.shared.data(from: url),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let decoded = try? JSONDecoder().decode(Response.self, from: data)
            else { continue }
            for item in decoded.results {
                if let id = item.trackId,
                   Self.simplified(item.trackName ?? "") == Self.simplified(title),
                   Self.simplified(item.artistName ?? "") == Self.simplified(artist) {
                    return String(id)
                }
            }
        }
        return nil
    }

    private func fetchAudioTraits(songID: String) async -> [String]? {
        for attempt in 0..<2 {
            guard let token = await webToken(forceRefresh: attempt > 0)
            else { return nil }
            for storefront in ["us", "tw", "hk"] {
                guard let url = URL(string:
                    "https://amp-api.music.apple.com/v1/catalog/"
                    + "\(storefront)/songs/\(songID)") else { continue }
                var req = URLRequest(url: url)
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                req.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
                req.timeoutInterval = 12
                guard let (data, resp) = try? await URLSession.shared.data(for: req),
                      let http = resp as? HTTPURLResponse else { continue }
                if http.statusCode == 401 || http.statusCode == 403 {
                    self.token = nil; tokenExpiry = .distantPast; break
                }
                guard (200..<300).contains(http.statusCode),
                      let root = try? JSONSerialization.jsonObject(with: data)
                        as? [String: Any],
                      let attrs = (root["data"] as? [[String: Any]])?.first?["attributes"]
                        as? [String: Any],
                      let traits = attrs["audioTraits"] as? [String]
                else { continue }
                return traits
            }
        }
        return nil
    }

    private func motionURL(albumID: String) async -> URL? {
        if let hit = cache[albumID] {
            let ttl: TimeInterval = hit.url == nil ? 3600 : 30 * 24 * 3600
            if Date().timeIntervalSince(hit.at) < ttl { return hit.url }
        }
        if let running = inFlight[albumID] { return await running.value }
        let task = Task<URL?, Never> { await self.fetchMotionURL(albumID: albumID) }
        inFlight[albumID] = task
        let url = await task.value
        inFlight[albumID] = nil
        cache[albumID] = (url, Date())
        return url
    }

    // MARK: - 专辑目录 id

    /// 曲库歌 albumID/sourceTrackID 带数字目录 id 直接用；
    /// 资料库歌 id 是本地标识，用 iTunes Search 按歌手+专辑严格对上。
    private func catalogAlbumID(for track: Track) async -> String? {
        if let albumID = track.albumID,
           let raw = albumID.split(separator: ":").last,
           raw.allSatisfy(\.isNumber) {
            return String(raw)
        }
        let parts = track.sourceTrackID.split(separator: ":").map(String.init)
        if parts.count == 2, parts[0] == "catalog",
           parts[1].allSatisfy(\.isNumber),
           let collection = await iTunesLookupCollectionID(trackID: parts[1]) {
            return collection
        }
        let album = track.album ?? track.title
        return await iTunesSearchAlbumID(artist: track.artist, album: album)
    }

    private struct ITunesItem: Decodable {
        let wrapperType: String?
        let collectionId: Int?
        let collectionName: String?
        let artistName: String?
    }

    private func iTunesFetch(_ components: URLComponents) async -> [ITunesItem] {
        struct Response: Decodable { let results: [ITunesItem] }
        guard let url = components.url,
              let (data, response) = try? await URLSession.shared.data(from: url),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(Response.self, from: data)
        else { return [] }
        return decoded.results
    }

    private func iTunesLookupCollectionID(trackID: String) async -> String? {
        for country in ["US", "TW", "HK"] {
            var components = URLComponents(string: "https://itunes.apple.com/lookup")
            components?.queryItems = [
                URLQueryItem(name: "id", value: trackID),
                URLQueryItem(name: "country", value: country),
            ]
            guard let components else { continue }
            if let id = await iTunesFetch(components).first?.collectionId {
                return String(id)
            }
        }
        return nil
    }

    private func iTunesSearchAlbumID(artist: String, album: String) async -> String? {
        let wantAlbum = Self.simplified(album)
        let wantArtist = Self.simplified(artist)
        for country in ["US", "TW", "HK"] {
            var components = URLComponents(string: "https://itunes.apple.com/search")
            components?.queryItems = [
                URLQueryItem(name: "term", value: "\(artist) \(album)"),
                URLQueryItem(name: "media", value: "music"),
                URLQueryItem(name: "entity", value: "album"),
                URLQueryItem(name: "limit", value: "10"),
                URLQueryItem(name: "country", value: country),
            ]
            guard let components else { continue }
            for item in await iTunesFetch(components) {
                guard let id = item.collectionId,
                      let name = item.collectionName,
                      let itemArtist = item.artistName else { continue }
                // 专辑名+歌手都对上才用，防串到别的专辑动态封面。
                if Self.simplified(name) == wantAlbum,
                   Self.simplified(itemArtist) == wantArtist {
                    return String(id)
                }
            }
        }
        return nil
    }

    private static func simplified(_ text: String) -> String {
        OnlineMetadataService.normalizedForMatching(text)
            .replacingOccurrences(of: " ", with: "")
    }

    // MARK: - amp-api 动态封面

    private func fetchMotionURL(albumID: String) async -> URL? {
        for attempt in 0..<2 {
            guard let token = await webToken(forceRefresh: attempt > 0)
            else { return nil }
            var tokenRejected = false
            // 美区账号优先，专辑不在美区再试 TW/HK。
            for storefront in ["us", "tw", "hk"] {
                var components = URLComponents(
                    string: "https://amp-api.music.apple.com/v1/catalog/"
                        + "\(storefront)/albums/\(albumID)")
                components?.queryItems = [
                    URLQueryItem(name: "extend", value: "editorialVideo"),
                ]
                guard let url = components?.url else { continue }
                var request = URLRequest(url: url)
                request.setValue("Bearer \(token)",
                                 forHTTPHeaderField: "Authorization")
                request.setValue("https://music.apple.com",
                                 forHTTPHeaderField: "Origin")
                request.setValue("https://music.apple.com/",
                                 forHTTPHeaderField: "Referer")
                request.timeoutInterval = 12
                guard let (data, response) =
                        try? await URLSession.shared.data(for: request),
                      let http = response as? HTTPURLResponse else { continue }
                if http.statusCode == 401 || http.statusCode == 403 {
                    // 令牌轮换/失效：清缓存，下一轮重新取。
                    self.token = nil
                    tokenExpiry = .distantPast
                    tokenRejected = true
                    break
                }
                guard (200..<300).contains(http.statusCode) else { continue }
                if let motion = Self.parseMotionURL(data) { return motion }
                // 200 但无 editorialVideo：这张专辑没有动态版，
                // 不再换区重试（同一专辑各区一致）。
                return nil
            }
            if tokenRejected { continue }
            return nil
        }
        return nil
    }

    /// data[0].attributes.editorialVideo.motionDetailSquare.video
    private static func parseMotionURL(_ data: Data) -> URL? {
        guard let root = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any],
              let items = root["data"] as? [[String: Any]],
              let attributes = items.first?["attributes"] as? [String: Any],
              let editorial = attributes["editorialVideo"] as? [String: Any]
        else { return nil }
        for key in ["motionDetailSquare", "motionDetailTall"] {
            if let variant = editorial[key] as? [String: Any],
               let video = variant["video"] as? String,
               let url = URL(string: video), url.scheme == "https" {
                return url
            }
        }
        return nil
    }

    // MARK: - 网页播放器匿名令牌

    private func webToken(forceRefresh: Bool) async -> String? {
        if !forceRefresh, let token, tokenExpiry > Date().addingTimeInterval(3600) {
            return token
        }
        // 1) 打开网页播放器页面，找 JS 包路径。
        guard let pageURL = URL(string: "https://music.apple.com/us/browse"),
              let html = await fetchText(pageURL) else { return nil }
        let bundlePaths = Self.matches(
            in: html, pattern: "/assets/(?:index|index-legacy)[^\"']+\\.js")
        // 2) 逐个 JS 包找 WebPlayKid 的 JWT，验 exp 没过期。
        for path in bundlePaths.prefix(4) {
            guard let bundleURL = URL(string: "https://music.apple.com" + path),
                  let js = await fetchText(bundleURL) else { continue }
            for candidate in Self.matches(
                in: js,
                pattern: "eyJ[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+") {
                guard let claims = Self.jwtClaims(candidate),
                      claims.kid == "WebPlayKid",
                      claims.expiry > Date() else { continue }
                token = candidate
                tokenExpiry = claims.expiry
                return candidate
            }
        }
        return nil
    }

    private func fetchText(_ url: URL) async -> String? {
        var request = URLRequest(url: url)
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) "
                + "AppleWebKit/605.1.15 (KHTML, like Gecko) "
                + "Version/18.0 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 20
        guard let (data, response) =
                try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func matches(in text: String, pattern: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return []
        }
        let range = NSRange(text.startIndex..., in: text)
        var seen = Set<String>()
        return regex.matches(in: text, range: range).compactMap { match in
            guard let swiftRange = Range(match.range, in: text) else { return nil }
            let value = String(text[swiftRange])
            return seen.insert(value).inserted ? value : nil
        }
    }

    private static func jwtClaims(_ token: String)
        -> (kid: String, expiry: Date)? {
        let parts = token.split(separator: ".").map(String.init)
        guard parts.count == 3,
              let header = base64URLJSON(parts[0]),
              let payload = base64URLJSON(parts[1]),
              let kid = header["kid"] as? String,
              let exp = payload["exp"] as? Double else { return nil }
        return (kid, Date(timeIntervalSince1970: exp))
    }

    private static func base64URLJSON(_ segment: String) -> [String: Any]? {
        var text = segment
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while text.count % 4 != 0 { text += "=" }
        guard let data = Data(base64Encoded: text) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}

#if canImport(SwiftUI) && os(iOS) && canImport(AVFoundation) && canImport(UIKit)
/// 播放页动态封面层：盖在静态封面上，视频就绪才淡入，
/// 无动态版/加载失败就什么都不画，静态封面照常。
struct MotionCoverOverlay: View {
    let track: Track
    let isPlaying: Bool
    let cornerRadius: CGFloat
    @State private var url: URL?
    @State private var ready = false

    var body: some View {
        Group {
            if let url {
                LoopingVideoView(url: url, isPlaying: isPlaying) {
                    ready = true
                }
                .opacity(ready ? 1 : 0)
                .animation(.easeInOut(duration: 0.35), value: ready)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius,
                                    style: .continuous))
        .allowsHitTesting(false)
        .task(id: track.id) {
            url = nil
            ready = false
            url = await MotionArtworkService.shared.motionURL(for: track)
        }
    }
}

/// 静音循环视频（HLS/MP4 都可），不抢音频会话。
private struct LoopingVideoView: UIViewRepresentable {
    let url: URL
    let isPlaying: Bool
    let onReady: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onReady: onReady) }

    func makeUIView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        let item = AVPlayerItem(url: url)
        let player = AVQueuePlayer()
        player.isMuted = true
        player.actionAtItemEnd = .none
        context.coordinator.looper = AVPlayerLooper(player: player,
                                                    templateItem: item)
        context.coordinator.player = player
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspectFill
        context.coordinator.observe(item: item)
        if isPlaying { player.play() }
        return view
    }

    func updateUIView(_ view: PlayerLayerView, context: Context) {
        guard let player = context.coordinator.player else { return }
        if isPlaying {
            if player.rate == 0 { player.play() }
        } else {
            player.pause()
        }
    }

    static func dismantleUIView(_ view: PlayerLayerView,
                                coordinator: Coordinator) {
        coordinator.player?.pause()
        coordinator.looper = nil
        coordinator.player = nil
        coordinator.observation?.invalidate()
    }

    final class Coordinator {
        var player: AVQueuePlayer?
        var looper: AVPlayerLooper?
        var observation: NSKeyValueObservation?
        private let onReady: () -> Void
        private var reported = false

        init(onReady: @escaping () -> Void) { self.onReady = onReady }

        func observe(item: AVPlayerItem) {
            observation = item.observe(\.status, options: [.initial, .new]) {
                [weak self] item, _ in
                guard let self, !self.reported,
                      item.status == .readyToPlay else { return }
                self.reported = true
                DispatchQueue.main.async { self.onReady() }
            }
        }
    }

    final class PlayerLayerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}
#elseif canImport(SwiftUI)
/// 非 iOS 平台不播动态封面，静态封面照常。
struct MotionCoverOverlay: View {
    let track: Track
    let isPlaying: Bool
    let cornerRadius: CGFloat
    var body: some View { EmptyView() }
}
#endif
