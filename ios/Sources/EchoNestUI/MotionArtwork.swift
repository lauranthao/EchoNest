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
    private var inFlight: [String: Task<(url: URL?, definitive: Bool), Never>] = [:]
    private var editorialCache: [String: (value: ArtistEditorial?, at: Date)] = [:]
    private var biographyCache: [String: (value: String?, at: Date)] = [:]

    /// 歌手写真 + 最新发行（amp-api artist editorial artwork）。
    struct ArtistEditorial: Sendable {
        struct LatestRelease: Sendable {
            let albumID: String
            let title: String
            let releaseDate: String?
            let artworkURL: URL?
            let songCount: Int?
            let isSingle: Bool
            /// editorialNotes 简介（已去 HTML），推荐专辑卡用。
            let notes: String?
        }
        let imageURL: URL
        /// 写真底色/文字色（amp-api artwork bgColor/textColor1），
        /// 歌手页背景渐变跟写真走，不固定黑。
        let backgroundColorHex: String?
        let accentColorHex: String?
        let latest: LatestRelease?
        /// 推荐专辑（view/featured-albums 首张，带简介）。
        let featured: LatestRelease?
    }

    /// 歌手写真：iTunes 按名严格对上拿目录 artistId（陈奕迅→陳奕迅
    /// 繁简归一相等），再 amp-api artists/{id} 取 editorial artwork
    /// （2400 写真，不是专辑封面）；美区优先 us→tw→hk。
    /// 失败只缓存 10 分钟，不缓存死。
    func artistEditorial(name: String, sourceArtistID: String) async
        -> ArtistEditorial? {
        let key = Self.simplified(name)
        if let hit = editorialCache[key] {
            let ttl: TimeInterval = hit.value == nil ? 600 : 7 * 24 * 3600
            if Date().timeIntervalSince(hit.at) < ttl { return hit.value }
        }
        var ids: [String] = []
        if let searched = await iTunesSearchArtistID(name: name) {
            ids.append(searched)
        }
        let parts = sourceArtistID.split(separator: ":").map(String.init)
        if parts.count == 2, parts[0] == "catalog",
           parts[1].allSatisfy(\.isNumber), !ids.contains(parts[1]) {
            ids.append(parts[1])
        }
        var result: ArtistEditorial?
        outer: for id in ids {
            for attempt in 0..<2 {
                guard let token = await webToken(forceRefresh: attempt > 0)
                else { break outer }
                var rejected = false
                for storefront in ["us", "tw", "hk"] {
                    guard let artist = await ampJSON(
                        path: "catalog/\(storefront)/artists/\(id)",
                        token: token) else { continue }
                    if artist.rejected { rejected = true; break }
                    guard let attrs = (artist.json["data"] as? [[String: Any]])?
                            .first?["attributes"] as? [String: Any],
                          let artwork = attrs["artwork"] as? [String: Any],
                          let template = artwork["url"] as? String
                    else { continue }
                    // 写真自带名字大字排版，按原图比例取图，
                    // 不强行裁方切掉排版。
                    let srcW = artwork["width"] as? Int ?? 1400
                    let srcH = artwork["height"] as? Int ?? 1400
                    let scale = min(1.0, 1600.0 / Double(max(srcW, srcH)))
                    guard let imageURL = Self.artworkURL(
                        template,
                        width: max(1, Int(Double(srcW) * scale)),
                        height: max(1, Int(Double(srcH) * scale)))
                    else { continue }
                    func albumCard(_ viewName: String) async
                        -> ArtistEditorial.LatestRelease? {
                        guard let view = await ampJSON(
                            path: "catalog/\(storefront)/artists/\(id)"
                                + "/view/\(viewName)", token: token),
                           !view.rejected,
                           let item = (view.json["data"]
                                       as? [[String: Any]])?.first,
                           let albumID = item["id"] as? String,
                           let a = item["attributes"] as? [String: Any],
                           let title = a["name"] as? String
                        else { return nil }
                        let art = (a["artwork"] as? [String: Any])?["url"]
                            as? String
                        let notes = a["editorialNotes"] as? [String: Any]
                        let rawNotes = (notes?["short"] as? String)
                            ?? (notes?["standard"] as? String)
                        return .init(
                            albumID: albumID, title: title,
                            releaseDate: a["releaseDate"] as? String,
                            artworkURL: art.flatMap {
                                Self.artworkURL($0, width: 600, height: 600) },
                            songCount: a["availableTrackCount"] as? Int,
                            isSingle: a["isSingle"] as? Bool ?? false,
                            notes: rawNotes.map(Self.plainText))
                    }
                    let latest = await albumCard("latest-release")
                    let featured = await albumCard("featured-albums")
                    result = ArtistEditorial(
                        imageURL: imageURL,
                        backgroundColorHex: artwork["bgColor"] as? String,
                        accentColorHex: artwork["textColor1"] as? String,
                        latest: latest, featured: featured)
                    break outer
                }
                if !rejected { break }
            }
        }
        editorialCache[key] = (result, Date())
        return result
    }


    /// 歌手简介（amp-api editorialNotes）：美区优先带简中
    /// （us?l=zh-Hans 实测陈奕迅有中文 standard），再 cn/tw/hk，
    /// 最后美区原文。standard 优先于 short；只有推广短句
    /// （Favorite ... artist page）不冒充简介，如实返回 nil。
    func artistBiography(name: String, sourceArtistID: String) async -> String? {
        let key = Self.simplified(name)
        if let hit = biographyCache[key] {
            let ttl: TimeInterval = hit.value == nil ? 600 : 7 * 24 * 3600
            if Date().timeIntervalSince(hit.at) < ttl { return hit.value }
        }
        var ids: [String] = []
        if let searched = await iTunesSearchArtistID(name: name) {
            ids.append(searched)
        }
        let parts = sourceArtistID.split(separator: ":").map(String.init)
        if parts.count == 2, parts[0] == "catalog",
           parts[1].allSatisfy(\.isNumber), !ids.contains(parts[1]) {
            ids.append(parts[1])
        }
        // (storefront, language)：美区简中第一。
        let routes: [(String, String?)] = [
            ("us", "zh-Hans"), ("cn", nil), ("tw", "zh-Hant"),
            ("hk", "zh-Hant"), ("us", nil),
        ]
        var shortFallback: String?
        outer: for id in ids {
            for attempt in 0..<2 {
                guard let token = await webToken(forceRefresh: attempt > 0)
                else { break outer }
                var rejected = false
                for (storefront, language) in routes {
                    var path = "catalog/\(storefront)/artists/\(id)"
                    if let language { path += "?l=\(language)" }
                    guard let artist = await ampJSON(path: path, token: token)
                    else { continue }
                    if artist.rejected { rejected = true; break }
                    guard let attrs = (artist.json["data"] as? [[String: Any]])?
                            .first?["attributes"] as? [String: Any],
                          let notes = attrs["editorialNotes"] as? [String: Any]
                    else { continue }
                    if let standard = notes["standard"] as? String {
                        let text = Self.plainText(standard)
                        if !text.isEmpty {
                            biographyCache[key] = (text, Date())
                            return text
                        }
                    }
                    if shortFallback == nil,
                       let short = notes["short"] as? String {
                        let text = Self.plainText(short)
                        let lower = text.lowercased()
                        if !text.isEmpty,
                           !lower.contains("artist page for updates") {
                            shortFallback = text
                        }
                    }
                }
                if !rejected { break }
            }
        }
        biographyCache[key] = (shortFallback, Date())
        return shortFallback
    }

    private func iTunesSearchArtistID(name: String) async -> String? {
        struct Item: Decodable { let artistId: Int?; let artistName: String? }
        struct Response: Decodable { let results: [Item] }
        for country in ["US", "TW", "HK"] {
            var c = URLComponents(string: "https://itunes.apple.com/search")
            c?.queryItems = [URLQueryItem(name: "term", value: name),
                URLQueryItem(name: "media", value: "music"),
                URLQueryItem(name: "entity", value: "musicArtist"),
                URLQueryItem(name: "limit", value: "10"),
                URLQueryItem(name: "country", value: country)]
            guard let url = c?.url,
                  let (data, resp) = try? await URLSession.shared.data(from: url),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let decoded = try? JSONDecoder().decode(Response.self, from: data)
            else { continue }
            for item in decoded.results {
                if let id = item.artistId,
                   Self.simplified(item.artistName ?? "") == Self.simplified(name) {
                    return String(id)
                }
            }
        }
        return nil
    }

    private func ampJSON(path: String, token: String) async
        -> (json: [String: Any], rejected: Bool)? {
        guard let url = URL(string:
            "https://amp-api.music.apple.com/v1/" + path) else { return nil }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
        req.setValue("https://music.apple.com/", forHTTPHeaderField: "Referer")
        req.timeoutInterval = 12
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse else { return nil }
        if http.statusCode == 401 || http.statusCode == 403 {
            self.token = nil; tokenExpiry = .distantPast
            return ([:], true)
        }
        guard (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any] else { return nil }
        return (json, false)
    }

    /// 简介去 HTML 标签与实体，只留纯文本。
    private static func plainText(_ raw: String) -> String {
        var text = raw
            .replacingOccurrences(of: "<br />", with: "\n")
            .replacingOccurrences(of: "<br/>", with: "\n")
            .replacingOccurrences(of: "<br>", with: "\n")
        if let regex = try? NSRegularExpression(pattern: "<[^>]+>") {
            text = regex.stringByReplacingMatches(
                in: text, range: NSRange(text.startIndex..., in: text),
                withTemplate: "")
        }
        for (entity, plain) in [("&amp;", "&"), ("&quot;", "\""),
                                ("&#39;", "'"), ("&apos;", "'"),
                                ("&lt;", "<"), ("&gt;", ">"),
                                ("&nbsp;", " ")] {
            text = text.replacingOccurrences(of: entity, with: plain)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func artworkURL(_ template: String, width: Int,
                                   height: Int) -> URL? {
        URL(string: template
            .replacingOccurrences(of: "{w}", with: String(width))
            .replacingOccurrences(of: "{h}", with: String(height)))
    }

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
        func add(_ id: String?) {
            if let id, id.allSatisfy(\.isNumber), !ids.contains(id) {
                ids.append(id)
            }
        }
        // 目录歌 id 查专辑 id 最准，先试。
        let parts = track.sourceTrackID.split(separator: ":").map(String.init)
        if parts.count == 2, parts[0] == "catalog" {
            add(await iTunesLookupCollectionID(trackID: parts[1]))
        }
        // 歌手+专辑严格对上。
        add(await iTunesSearchAlbumID(
            artist: track.artist, album: track.album ?? track.title))
        // 歌手+歌名查到歌再查专辑（资料库歌 album 名缺失/是单曲名
        // 时靠这条；旧版只在候选为空时才走，资料库本地 albumID
        // 占位把这条堵死了，Lover 就是这么漏的）。
        if let songID = await iTunesSearchSongID(artist: track.artist,
                                                  title: track.title) {
            add(await iTunesLookupCollectionID(trackID: songID))
        }
        // 原始 albumID 最后兜底（可能是目录 id，也可能是本地 id，
        // 本地 id amp-api 404 后换下一个候选，不缓存死）。
        if let albumID = track.albumID,
           let raw = albumID.split(separator: ":").last {
            add(String(raw))
        }
        return ids
    }

    /// 播放一开始就预热令牌+动态封面地址，开播放页时直接出，
    /// 不等 2.6MB 页面 + 3.4MB JS 包现下。
    func prefetch(for track: Track) async {
        _ = await motionURL(for: track)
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
        if let running = inFlight[albumID] { return await running.value.url }
        let task = Task<(url: URL?, definitive: Bool), Never> {
            await self.fetchMotionURL(albumID: albumID)
        }
        inFlight[albumID] = task
        let result = await task.value
        inFlight[albumID] = nil
        // 只有接口明确说没动态版才缓存 nil；令牌/网络失败不缓存，
        // 下次播放立刻重试，不缓存死。
        if result.url != nil || result.definitive {
            cache[albumID] = (result.url, Date())
        }
        return result.url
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

    private func fetchMotionURL(albumID: String) async
        -> (url: URL?, definitive: Bool) {
        for attempt in 0..<2 {
            guard let token = await webToken(forceRefresh: attempt > 0)
            else { return (nil, false) }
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
                if let motion = Self.parseMotionURL(data) { return (motion, true) }
                // 200 但无 editorialVideo：这张专辑没有动态版，
                // 不再换区重试（同一专辑各区一致）。
                return (nil, true)
            }
            if tokenRejected { continue }
            return (nil, false)
        }
        return (nil, false)
    }

    /// data[0].attributes.editorialVideo.motionDetailSquare.video
    private static func parseMotionURL(_ data: Data) -> URL? {
        guard let root = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any],
              let items = root["data"] as? [[String: Any]],
              let attributes = items.first?["attributes"] as? [String: Any],
              let editorial = attributes["editorialVideo"] as? [String: Any]
        else { return nil }
        // 全屏背景优先竖版，方形版兜底。
        for key in ["motionDetailTall", "motionDetailSquare"] {
            if let variant = editorial[key] as? [String: Any],
               let video = variant["video"] as? String,
               let url = URL(string: video), url.scheme == "https" {
                return url
            }
        }
        return nil
    }

    // MARK: - 网页播放器匿名令牌

    private static var tokenCacheURL: URL? {
        FileManager.default.urls(for: .cachesDirectory,
                                 in: .userDomainMask).first?
            .appendingPathComponent("echonest-web-token.txt")
    }

    private func webToken(forceRefresh: Bool) async -> String? {
        if !forceRefresh, let token, tokenExpiry > Date().addingTimeInterval(3600) {
            return token
        }
        if !forceRefresh, let url = Self.tokenCacheURL,
           let cached = try? String(contentsOf: url, encoding: .utf8),
           let claims = Self.jwtClaims(cached),
           claims.kid == "WebPlayKid",
           claims.expiry > Date().addingTimeInterval(3600) {
            token = cached
            tokenExpiry = claims.expiry
            return cached
        }
        // 1) 打开网页播放器页面，找 JS 包路径（多入口兜底）。
        var html: String?
        for page in ["https://music.apple.com/us/browse",
                     "https://music.apple.com/browse",
                     "https://music.apple.com/us/home"] {
            if let pageURL = URL(string: page),
               let text = await fetchText(pageURL),
               text.contains("/assets/") { html = text; break }
        }
        guard let html else { return nil }
        // 页面里直接嵌了令牌就不用再下 JS 包。
        for candidate in Self.matches(
            in: html,
            pattern: "eyJ[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+") {
            if let claims = Self.jwtClaims(candidate),
               claims.kid == "WebPlayKid", claims.expiry > Date() {
                token = candidate; tokenExpiry = claims.expiry
                if let url = Self.tokenCacheURL {
                    try? candidate.write(to: url, atomically: true,
                                         encoding: .utf8)
                }
                return candidate
            }
        }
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
                if let url = Self.tokenCacheURL {
                    try? candidate.write(to: url, atomically: true,
                                         encoding: .utf8)
                }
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
        request.setValue("en-US,en;q=0.9",
                         forHTTPHeaderField: "Accept-Language")
        request.timeoutInterval = 30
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
/// 播放页动态封面层：全屏铺满做背景，视频就绪才淡入并回调
/// onActiveChange(true) 让播放页藏起方形封面；无动态版/加载失败
/// 就什么都不画，静态封面照常。
struct MotionCoverOverlay: View {
    let track: Track
    let isPlaying: Bool
    let cornerRadius: CGFloat
    var onActiveChange: (Bool) -> Void = { _ in }
    @State private var url: URL?
    @State private var ready = false
    @State private var attempt = 0

    var body: some View {
        Group {
            if let url {
                LoopingVideoView(url: url, isPlaying: isPlaying,
                                 onReady: {
                                     ready = true
                                     onActiveChange(true)
                                 },
                                 onFailure: {
                                     // 视频层失败：清掉重取，不停在静态图装死。
                                     ready = false
                                     onActiveChange(false)
                                     self.url = nil
                                     attempt += 1
                                 })
                .id("\(attempt)-\(url.absoluteString)")
                .opacity(ready ? 1 : 0)
                .animation(.easeInOut(duration: 0.35), value: ready)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius,
                                    style: .continuous))
        .allowsHitTesting(false)
        .onChange(of: track.id) { _ in
            // 切歌先撤旧视频，别把上一首动态版盖到新歌上。
            ready = false
            url = nil
            attempt = 0
            onActiveChange(false)
        }
        .onDisappear { onActiveChange(false) }
        .task(id: "\(track.id):\(attempt)") {
            guard attempt <= 3 else { return }
            // 取不到动态版地址就退避重试（令牌/网络抖动），
            // 不一首歌只试一次。
            for delay in [0.0, 4, 12, 30] {
                if delay > 0 {
                    try? await Task.sleep(
                        nanoseconds: UInt64(delay * 1_000_000_000))
                }
                if Task.isCancelled { return }
                if let found = await MotionArtworkService.shared
                    .motionURL(for: track) {
                    url = found
                    return
                }
            }
        }
    }
}

/// 静音循环视频（HLS/MP4 都可），不抢音频会话。
/// AVQueuePlayer+looper 播 HLS 在真机有不出画的记录，
/// 改普通 AVPlayer + 播完 seek 回零循环。
private struct LoopingVideoView: UIViewRepresentable {
    let url: URL
    let isPlaying: Bool
    let onReady: () -> Void
    let onFailure: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onReady: onReady, onFailure: onFailure)
    }

    func makeUIView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        let item = AVPlayerItem(url: url)
        item.preferredForwardBufferDuration = 2
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.actionAtItemEnd = .none
        player.automaticallyWaitsToMinimizeStalling = false
        context.coordinator.player = player
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspectFill
        context.coordinator.observe(item: item, player: player)
        // 先播起来加载首帧（暂停态也要出画面），
        // updateUIView 再按 isPlaying 停住。
        player.play()
        return view
    }

    func updateUIView(_ view: PlayerLayerView, context: Context) {
        guard let player = context.coordinator.player else { return }
        if isPlaying {
            if player.rate == 0 { player.play() }
        } else if context.coordinator.reportedReady {
            player.pause()
        }
    }

    static func dismantleUIView(_ view: PlayerLayerView,
                                coordinator: Coordinator) {
        coordinator.player?.pause()
        coordinator.player = nil
        coordinator.observation?.invalidate()
        coordinator.keepUpObservation?.invalidate()
        if let timeObserver = coordinator.timeObserver {
            coordinator.player?.removeTimeObserver(timeObserver)
        }
        if let endObserver = coordinator.endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
    }

    final class Coordinator {
        var player: AVPlayer?
        var observation: NSKeyValueObservation?
        var keepUpObservation: NSKeyValueObservation?
        var timeObserver: Any?
        var endObserver: NSObjectProtocol?
        var reportedReady = false
        private let onReady: () -> Void
        private let onFailure: () -> Void
        private var reported = false

        init(onReady: @escaping () -> Void,
             onFailure: @escaping () -> Void) {
            self.onReady = onReady
            self.onFailure = onFailure
        }

        func observe(item: AVPlayerItem, player: AVPlayer) {
            func ready() {
                guard !self.reported else { return }
                self.reported = true
                self.reportedReady = true
                DispatchQueue.main.async { self.onReady() }
            }
            // HLS 真机 status 可能迟迟不转 readyToPlay，
            // likelyToKeepUp / 真正出帧任一成立就上屏。
            observation = item.observe(\.status, options: [.initial, .new]) {
                [weak self] item, _ in
                guard let self, !self.reported else { return }
                if item.status == .readyToPlay {
                    ready()
                } else if item.status == .failed {
                    self.reported = true
                    DispatchQueue.main.async { self.onFailure() }
                }
            }
            keepUpObservation = item.observe(
                \.isPlaybackLikelyToKeepUp, options: [.initial, .new]) {
                item, _ in
                if item.isPlaybackLikelyToKeepUp { ready() }
            }
            timeObserver = player.addPeriodicTimeObserver(
                forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
                queue: .main) { time in
                if time.seconds > 0.05 { ready() }
            }
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item, queue: .main) { [weak self] _ in
                self?.player?.seek(to: .zero)
                self?.player?.play()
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
    var onActiveChange: (Bool) -> Void = { _ in }
    var body: some View { EmptyView() }
}
#endif
