import Foundation
import PlaybackCore
#if canImport(SwiftUI)
import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
import ImageIO
#endif
#if canImport(AVKit)
import AVKit
#endif
#if canImport(CoreImage)
import CoreImage
#endif
#if canImport(Vision)
import Vision
#endif

// EchoNest UI（build15 第二批）：对照 Minidisc 逐页逐功能自写，iOS 16。
// 设计令牌数值照 Minidisc DesignSystem：边距16/区块24/货架内距12、
// 货架标题 title2 rounded bold、卡标题 callout semibold、副标题 caption、
// 封面圆角专辑8/歌单12/行8、深色描边1。

enum EchoSpace {
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 12
    static let l: CGFloat = 16
    static let xl: CGFloat = 20
    static let xxl: CGFloat = 24
    static let xxxl: CGFloat = 32
    static let miniPlayerBottomMargin: CGFloat = 80
}

enum EchoRadius {
    static let album: CGFloat = 8
    static let playlist: CGFloat = 12
    static let row: CGFloat = 8
    static let hero: CGFloat = 14
}

extension Font {
    // 第七轮：标题统一走圆体（rounded），副标题与卡片标题同级递进，
    // 和系统大标题的默认字形区分开，页面层级更清楚。
    static let echoShelfTitle = Font.system(.title, weight: .bold)
    static let echoSectionTitle = Font.system(.headline, weight: .semibold)
    static let echoCardTitle = Font.system(.subheadline, weight: .medium)
    static let echoDetailTitle = Font.system(.title2, weight: .semibold)
}

/// 深色模式封面描边（MinidiscCoverModifier 同款数值，自写）。
struct EchoCoverStyle: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    let cornerRadius: CGFloat
    func body(content: Content) -> some View {
        content
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(colorScheme == .dark
                                  ? Color.white.opacity(0.14)
                                  : Color.black.opacity(0.06),
                                  lineWidth: colorScheme == .dark ? 1 : 0.5)
            }
    }
}

extension View {
    func echoCoverStyle(_ cornerRadius: CGFloat = EchoRadius.album) -> some View {
        modifier(EchoCoverStyle(cornerRadius: cornerRadius))
    }
}

// MARK: - 导航（值驱动，每 tab 一条 path，可编程跳转）

extension Track: Hashable {
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
extension Album: Hashable {
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
extension Artist: Hashable {
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
extension Playlist: Hashable {
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

enum EchoDestination: Hashable {
    case album(Album)
    case artist(Artist)
    case playlist(Playlist)
    case playlists
    case albums
    case artists
    case songs
    case favorites
    case downloads
    case recentTracks
    case localTracks
    case discoverTracks
    case favoriteAlbums
    case recentPlayedAlbums
    case frequentAlbums
    case recentAddedAlbums
    case artistTopSongs(Artist)
    case serverLibrary(String)
    case cloudBrowser(accountID: String, path: String, title: String)
    case cloudTracks
}

enum EchoTab: String, Hashable {
    case home, discover, library, search
}

/// 编程跳转回调（歌曲菜单去歌手/专辑、播放页点歌手/专辑都走它）。
struct EchoNavigateKey: EnvironmentKey {
    static let defaultValue: (EchoDestination) -> Void = { _ in }
}
extension EnvironmentValues {
    var echoNavigate: (EchoDestination) -> Void {
        get { self[EchoNavigateKey.self] }
        set { self[EchoNavigateKey.self] = newValue }
    }
}

func echoHaptic() {
    #if canImport(UIKit)
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
    #endif
}

/// 轻量「哒」触感：进度拖动跨秒、长按快进/快退步进用。
func echoSelectionHaptic() {
    #if canImport(UIKit)
    UISelectionFeedbackGenerator().selectionChanged()
    #endif
}

func echoClock(_ seconds: Int?) -> String? {
    guard let seconds, seconds > 0 else { return nil }
    return String(format: "%d:%02d", seconds / 60, seconds % 60)
}

/// 中文拼音首字母（字母索引）：转拉丁去声调取首字母，非字母归 #。
/// CFStringTransform 很贵，900 首分组每次渲染全跑一遍必卡，结果缓存。
private var echoInitialCache: [String: String] = [:]
func echoInitial(_ text: String) -> String {
    if let cached = echoInitialCache[text] { return cached }
    let mutable = NSMutableString(string: text)
    CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
    CFStringTransform(mutable, nil, kCFStringTransformStripDiacritics, false)
    let result: String
    if let first = (mutable as String).first, first.isLetter {
        result = String(first).uppercased()
    } else {
        result = "#"
    }
    if echoInitialCache.count > 5000 { echoInitialCache.removeAll() }
    echoInitialCache[text] = result
    return result
}

/// 列表排序/分组缓存盒：body 每次重渲染不重排 900 首。
/// 输入指纹（id+标题+歌手）没变就返回同一份。
final class EchoListMemo<Value>: ObservableObject {
    private var key: Int?
    private var value: Value?
    func get(key newKey: Int, build: () -> Value) -> Value {
        if key == newKey, let value { return value }
        let built = build()
        key = newKey
        value = built
        return built
    }
}
func echoListKey(_ parts: [String], sort: String) -> Int {
    var hasher = Hasher()
    hasher.combine(sort)
    hasher.combine(parts.count)
    for part in parts { hasher.combine(part) }
    return hasher.finalize()
}

// MARK: - Root

public struct RootView: View {
    @StateObject private var model = AppModel()
    @SceneStorage("echonest.selectedTab") private var selectedTab: EchoTab = .home
    @State private var homePath: [EchoDestination] = []
    @State private var discoverPath: [EchoDestination] = []
    @State private var libraryPath: [EchoDestination] = []
    @State private var searchPath: [EchoDestination] = []
    @State private var showPlayer = false
    @State private var showSettings = false
    @State private var showOnboarding = false
    @State private var updateAlert: (tag: String, notes: String?, url: URL)?
    @State private var showCrashAlert = false
    @State private var showCrashLog = false
    @AppStorage("echonest.theme") private var theme = "system"
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @Namespace private var playerNamespace
    public init() { EchoCrashLog.install() }

    /// CI 截图：-echonest-screenshot <home|discover|library|search|player|settings|about|eq|stats>
    static var screenshotPage: String? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-echonest-screenshot"),
              index + 1 < args.count else { return nil }
        return args[index + 1]
    }

    public var body: some View {
        ZStack {
            if horizontalSizeClass == .regular {
                HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("EchoNest").font(.echoRoundedTitle).padding(.bottom, 12)
                        ForEach([(EchoTab.home, "主页", "house.fill"),
                                 (.discover, "发现", "square.grid.2x2.fill"),
                                 (.library, "资料库", "music.note.square.stack.fill"),
                                 (.search, "搜索", "magnifyingglass")], id: \.0) { item in
                            Button {
                                selectedTab = item.0
                            } label: {
                                Label(item.1, systemImage: item.2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.vertical, 8).padding(.horizontal, 10)
                                    .font(.body.weight(selectedTab == item.0 ? .semibold : .regular))
                                    .background(selectedTab == item.0
                                                ? EchoTheme.accent.opacity(0.15) : .clear,
                                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                        Spacer()
                    }
                    .padding()
                    .frame(width: 220)
                    Divider()
                    tabsWithMiniPlayer
                }
            } else {
                tabsWithMiniPlayer
            }
            if showPlayer {
                PlayerView(model: model, namespace: playerNamespace,
                           onClose: { withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) { showPlayer = false } },
                           onNavigate: { destination in
                               withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) { showPlayer = false }
                               navigate(destination)
                           })
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(10)
            }
            // 手动操作结果：顶部小条自动消失，不弹模态弹窗、不挡操作。
            // 后台完成（自动匹配/下载下完）根本不写 importNotice。
            if let notice = model.importNotice {
                VStack {
                    HStack(spacing: 8) {
                        Image(systemName: notice.contains("失败")
                              || notice.contains("没进去")
                              || notice.contains("没有匹配")
                              ? "exclamationmark.circle.fill"
                              : "checkmark.circle.fill")
                            .foregroundStyle(notice.contains("失败")
                                             || notice.contains("没进去")
                                             ? Color.orange : Color.green)
                        Text(notice)
                            .font(.footnote)
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .frame(maxWidth: 480)
                    .background(.regularMaterial,
                                in: RoundedRectangle(cornerRadius: 16,
                                                     style: .continuous))
                    .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
                    .onTapGesture { model.clearImportNotice() }
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(11)
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85),
                   value: model.importNotice)
        .preferredColorScheme(theme == "light" ? .light : theme == "dark" ? .dark : nil)
        .tint(Color(red: model.themeAccent.rgb.red, green: model.themeAccent.rgb.green, blue: model.themeAccent.rgb.blue))
        .sheet(isPresented: $showSettings) { SettingsView(model: model, initialPage: Self.screenshotPage)
            .presentationSizing(.page) }
        .sheet(isPresented: $showOnboarding) {
            OnboardingView(model: model, showSettings: $showSettings)
        }
        .alert("有新版本", isPresented: Binding(
            get: { updateAlert != nil },
            set: { if !$0 { updateAlert = nil } })) {
            if let updateAlert {
                Button("打开下载页") {
                    openURL(updateAlert.url)
                    self.updateAlert = nil
                }
            }
            Button("稍后", role: .cancel) { updateAlert = nil }
        } message: {
            if let updateAlert {
                Text(updateAlert.notes.map { "\(updateAlert.tag)\n\(String($0.prefix(300)))" }
                     ?? updateAlert.tag)
            }
        }
        .alert("上次异常退出", isPresented: $showCrashAlert) {
            Button("查看崩溃日志") { showCrashLog = true }
            Button("知道了", role: .cancel) {}
        } message: {
            Text("上次运行没有正常结束（可能是闪退、被系统杀或手动划掉）。日志在设置→关于→崩溃日志，可分享出来定位。")
        }
        .sheet(isPresented: $showCrashLog) {
            NavigationStack { CrashLogView() }
        }
        .task(id: model.importNotice) {
            guard let notice = model.importNotice else { return }
            let seconds: UInt64 = (notice.contains("失败")
                                   || notice.contains("没进去")) ? 6 : 3
            try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
            if model.importNotice == notice { model.clearImportNotice() }
        }
        .task {
            if let page = Self.screenshotPage {
                model.seedScreenshotDemo()
                switch page {
                case "discover": selectedTab = .discover
                case "library": selectedTab = .library
                case "search": selectedTab = .search
                case "player": showPlayer = true
                case "settings", "about", "eq", "stats": showSettings = true
                default: selectedTab = .home
                }
                return
            }
            if EchoCrashLog.previousAbnormalExit { showCrashAlert = true }
            await model.restore()
            // 启动恢复后补拉：启动那一遍失败/云盘索引过期不用等下拉。
            await model.autoRefreshIfNeeded()
            if !model.onboardingDone && !model.hasServer && model.localTracks.isEmpty {
                showOnboarding = true
            }
            // 启动自动查一次更新：有新版才提示，无新版/查不到不打扰。
            // 设置里关了「自动检测更新」就不查（手动检查不受影响）。
            if UpdateChecker.autoCheckEnabled, !showOnboarding,
               case .updateAvailable(let tag, let notes, let page, let download)
                = await UpdateChecker.check(currentVersion: AboutView.currentVersion,
                                            currentBuild: AboutView.currentBuild) {
                updateAlert = (tag, notes, download ?? page ?? UpdateSource.releasesPageURL)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            // 回前台自动补拉（空/过期才拉，内部合并并发）。
            if phase == .active {
                EchoCrashLog.markRunning()
                Task { await model.autoRefreshIfNeeded() }
            }
            if phase == .background {
                EchoCrashLog.markCleanExit()
            }
            // 退后台立刻落盘断点，被系统杀掉重开也能接着听。
            if phase == .background || phase == .inactive {
                model.persistPlaybackState()
            }
        }
        .onChange(of: selectedTab) { _, tab in
            if tab != .search {
                Task { await model.autoRefreshIfNeeded() }
            }
        }
    }

    private func navigate(_ destination: EchoDestination) {
        switch selectedTab {
        case .home: homePath.append(destination)
        case .discover: discoverPath.append(destination)
        case .library: libraryPath.append(destination)
        case .search: searchPath.append(destination)
        }
    }

    private var tabs: some View {
        TabView(selection: $selectedTab) {
            tabStack(path: $homePath, title: "主页") {
                HomeView(model: model, showSettings: $showSettings)
            }
            .tabItem { Label("主页", systemImage: "house.fill") }
            .tag(EchoTab.home)

            tabStack(path: $discoverPath, title: "发现") {
                DiscoverView(model: model)
            }
            .tabItem { Label("发现", systemImage: "square.grid.2x2.fill") }
            .tag(EchoTab.discover)

            tabStack(path: $libraryPath, title: "资料库") {
                LibraryView(model: model)
            }
            .tabItem { Label("资料库", systemImage: "music.note.square.stack.fill") }
            .tag(EchoTab.library)

            tabStack(path: $searchPath, title: "搜索") {
                SearchView(model: model)
            }
            .tabItem { Label("搜索", systemImage: "magnifyingglass") }
            .tag(EchoTab.search)
        }
    }

    private func tabStack<Content: View>(
        path: Binding<[EchoDestination]>, title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        NavigationStack(path: path) {
            content()
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.large)
                .navigationDestination(for: EchoDestination.self) { destination in
                    destinationView(destination)
                }
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showSettings = true } label: {
                            Image(systemName: "gearshape.fill")
                        }
                        .accessibilityLabel("设置")
                    }
                }
        }
        .environment(\.echoNavigate) { destination in
            path.wrappedValue.append(destination)
        }
        .modifier(EchoZoomScope())
    }

    @ViewBuilder
    private func destinationView(_ destination: EchoDestination) -> some View {
        switch destination {
        case .album(let album): AlbumDetailView(model: model, album: album)
                .background { EchoDetailBackdrop { AlbumCoverView(model: model, album: album) } }
                .modifier(EchoZoom(id: album.id, isSource: false))
        case .artist(let artist): ArtistDetailView(model: model, artist: artist)
        case .playlist(let playlist): PlaylistDetailView(model: model, playlist: playlist)
                .background { EchoDetailBackdrop { PlaylistCoverView(model: model, playlist: playlist) } }
                .modifier(EchoZoom(id: playlist.id, isSource: false))
        case .playlists: PlaylistsListView(model: model)
        case .albums: AlbumsListView(model: model, albums: model.allAlbums, title: "专辑")
        case .artists: ArtistsListView(model: model)
        case .songs: SongsListView(model: model, tracks: model.allSongs, title: "歌曲")
        case .favorites: FavoritesView(model: model)
        case .downloads: DownloadsView(model: model)
        case .recentTracks: SongsListView(model: model, tracks: model.recent, title: "最近播放")
        case .localTracks: LocalTracksListView(model: model)
        case .discoverTracks: SongsListView(model: model, tracks: model.discoverSongs, title: "随便听听")
        case .favoriteAlbums: AlbumsListView(model: model, albums: model.favoriteAlbums, title: "收藏专辑")
        case .recentPlayedAlbums: AlbumsListView(model: model, albums: model.recentPlayedAlbumShelf, title: "最近播放")
        case .frequentAlbums: AlbumsListView(model: model, albums: model.frequentAlbumShelf, title: "高频播放")
        case .recentAddedAlbums: AlbumsListView(model: model, albums: model.albums, title: "最近添加")
        case .artistTopSongs(let artist): ArtistTopSongsView(model: model, artist: artist)
        case .serverLibrary(let accountID):
            if let account = model.serverAccounts.first(where: { $0.id == accountID }) {
                ServerLibraryView(model: model, account: account)
            }
        case .cloudBrowser(let accountID, let path, let title):
            WebDAVBrowserView(model: model, accountID: accountID, path: path, title: title)
        case .cloudTracks: CloudTracksView(model: model)
        }
    }

    /// 迷你条照 Soda 挂载：有歌才挂（空挂 accessory 会在底栏
    /// 上方留一块空玻璃）。iOS 26 系统 tabViewBottomAccessory，
    /// 滚动/搜索时系统自动收成 inline、停下展开；旧系统
    /// safeAreaInset 留出底栏高度。播放页打开时不挂。
    @ViewBuilder
    private var tabsWithMiniPlayer: some View {
        if let track = model.currentTrack, !showPlayer {
            if #available(iOS 26.0, *) {
                tabs.tabViewBottomAccessory {
                    MiniAccessoryContent(model: model, track: track,
                                         namespace: playerNamespace) {
                        withAnimation(.spring(response: 0.42,
                                              dampingFraction: 0.86)) {
                            showPlayer = true
                        }
                    }
                }
            } else {
                tabs.safeAreaInset(edge: .bottom) {
                    MiniPlayerBar(model: model, track: track,
                                  namespace: playerNamespace) {
                        withAnimation(.spring(response: 0.42,
                                              dampingFraction: 0.86)) {
                            showPlayer = true
                        }
                    }
                    .frame(maxWidth: 760)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 52)
                    .transition(.move(edge: .bottom)
                        .combined(with: .opacity))
                }
            }
        } else {
            tabs
        }
    }
}

/// 首次打开的多页欢迎：滑动介绍真实功能，最后一页选本地导入或连接服务器。
/// 看过（onboardingDone）不再自动弹；设置→关于可重新查看。
struct OnboardingView: View {
    @ObservedObject var model: AppModel
    @Binding var showSettings: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var importing = false
    @State private var page = 0
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Page {
        let icon: String
        let title: String
        let text: String
        let points: [(icon: String, text: String)]
        let colors: [Color]
    }
    private let pages: [Page] = [
        Page(icon: "music.note.house.fill", title: "欢迎使用 EchoNest",
             text: "你的本地歌曲和自建音乐服务器，放在同一个曲库里。没有账号，没有订阅，不追踪。",
             points: [("square.stack.3d.up.fill", "本地、服务器、云盘一个曲库"),
                      ("person.crop.circle.badge.xmark", "没有账号，没有订阅"),
                      ("lock.shield.fill", "不追踪，数据只在本机")],
             colors: [Color(red: 0.20, green: 0.65, blue: 0.95),
                      Color(red: 0.45, green: 0.35, blue: 0.95)]),
        Page(icon: "folder.fill", title: "本地导入",
             text: "导入手机里的歌曲或整个文件夹，支持常见无损与有损格式；封面和歌词会自动补齐，补不到的也可以自己改。",
             points: [("folder.badge.plus", "歌曲和整个文件夹都能导入"),
                      ("waveform", "无损与有损格式都支持"),
                      ("photo.on.rectangle.angled", "封面歌词自动补齐，可手动改")],
             colors: [Color(red: 0.95, green: 0.55, blue: 0.20),
                      Color(red: 0.95, green: 0.30, blue: 0.45)]),
        Page(icon: "server.rack", title: "服务器与云盘",
             text: "连接你自己的 Navidrome、Jellyfin 等音乐服务器，或 WebDAV 等云盘，在线听你自己曲库里的歌，凭证只存在这台设备上。",
             points: [("server.rack", "Navidrome、Jellyfin 等服务器"),
                      ("cloud.fill", "WebDAV 等云盘在线听"),
                      ("key.fill", "凭证只存在这台设备上")],
             colors: [Color(red: 0.15, green: 0.75, blue: 0.55),
                      Color(red: 0.10, green: 0.55, blue: 0.80)]),
        Page(icon: "apple.logo", title: "Apple Music 与歌词音质",
             text: "授权后可播放你 Apple Music 资料库里的歌；逐字歌词、流动封面背景、均衡器和真实音质显示都在播放页里。",
             points: [("apple.logo", "播放你的 Apple Music 资料库"),
                      ("text.quote", "逐字歌词与流动封面背景"),
                      ("slider.horizontal.3", "均衡器与真实音质显示")],
             colors: [Color(red: 0.95, green: 0.25, blue: 0.35),
                      Color(red: 0.65, green: 0.30, blue: 0.90)]),
    ]

    private var currentColors: [Color] {
        pages[min(page, pages.count - 1)].colors
    }

    /// 介绍页 + 最后的「开始使用」页。
    private var pageTotal: Int { pages.count + 1 }
    private var onStartPage: Bool { page >= pages.count }

    var body: some View {
        GeometryReader { geo in
            // iPad 横屏 / 大屏：左视觉右文案的双栏；手机竖屏单栏居中。
            let wide = geo.size.width >= 700
                && geo.size.width > geo.size.height
            ZStack {
                backdrop
                VStack(spacing: 0) {
                    header
                    TabView(selection: $page) {
                        ForEach(Array(pages.enumerated()), id: \.offset) { index, item in
                            pageView(item, index: index, wide: wide).tag(index)
                        }
                        startPage(wide: wide).tag(pages.count)
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                    footer
                }
                .frame(maxWidth: wide ? 1120 : 520)
                .frame(maxWidth: .infinity)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.4), value: page)
        .localImportPicker(isPresented: $importing) { urls in
            Task {
                model.onboardingDone = true
                dismiss()
                try? await Task.sleep(nanoseconds: 400_000_000)
                await model.importLocal(urls)
            }
        }
    }

    /// 静态柔光背景：不做定时动画，翻页只对颜色做过渡。
    private var backdrop: some View {
        ZStack {
            EchoPageBackdrop()
            RadialGradient(colors: [currentColors[0].opacity(scheme == .dark ? 0.40 : 0.26),
                                    .clear],
                           center: .topLeading, startRadius: 0, endRadius: 520)
                .ignoresSafeArea()
            RadialGradient(colors: [currentColors[1].opacity(scheme == .dark ? 0.34 : 0.22),
                                    .clear],
                           center: .bottomTrailing, startRadius: 0, endRadius: 560)
                .ignoresSafeArea()
        }
    }

    /// 顶栏：左侧品牌字标，右侧跳过（最后一页让位，不出双份出口）。
    private var header: some View {
        HStack(spacing: 12) {
            HStack(spacing: 10) {
                AppLogoView(size: 26)
                Text("ECHONEST")
                    .font(.caption.weight(.bold))
                    .tracking(2.4)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("EchoNest")
            Spacer()
            if !onStartPage {
                Button("跳过") { finish() }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 36)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay {
                        Capsule().strokeBorder(
                            .white.opacity(scheme == .dark ? 0.22 : 0.40),
                            lineWidth: 0.6)
                    }
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .frame(minHeight: 56)
    }

    /// 底部：页码指示 + 主按钮（最后一页按钮在内容里，这里只留页码）。
    private var footer: some View {
        VStack(spacing: 18) {
            pageIndicator
            if !onStartPage {
                Button {
                    withAnimation(reduceMotion ? nil
                                  : .spring(response: 0.45, dampingFraction: 0.85)) {
                        page += 1
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(page == pages.count - 1 ? "开始设置" : "下一页")
                        Image(systemName: "arrow.right")
                            .font(.subheadline.weight(.bold))
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .background(
                        LinearGradient(colors: currentColors,
                                       startPoint: .leading, endPoint: .trailing),
                        in: Capsule())
                    .shadow(color: currentColors[0].opacity(0.38), radius: 16, y: 8)
                }
                .buttonStyle(EchoCardPressStyle())
                .padding(.horizontal, 28)
                .frame(maxWidth: 460)
                .padding(.bottom, 22)
            } else {
                Color.clear.frame(height: 22)
            }
        }
    }

    /// 页码：当前页拉长成胶囊，其余小圆点，右侧跟等宽数字页码。
    private var pageIndicator: some View {
        HStack(spacing: 14) {
            HStack(spacing: 7) {
                ForEach(0..<pageTotal, id: \.self) { index in
                    Capsule()
                        .fill(index == page
                              ? AnyShapeStyle(LinearGradient(colors: currentColors,
                                                             startPoint: .leading,
                                                             endPoint: .trailing))
                              : AnyShapeStyle(Color.primary.opacity(0.16)))
                        .frame(width: index == page ? 24 : 7, height: 7)
                }
            }
            Text("\(page + 1) / \(pageTotal)")
                .font(.caption2.monospacedDigit().weight(.medium))
                .foregroundStyle(.secondary)
        }
        .animation(reduceMotion ? nil
                   : .spring(response: 0.4, dampingFraction: 0.8), value: page)
        .accessibilityHidden(true)
    }

    /// 页内容容器：宽屏左右双栏、窄屏垂直单栏，统一居中限宽。
    private func pageBody<Content: View>(wide: Bool,
                                         @ViewBuilder content: () -> Content) -> some View {
        ScrollView(showsIndicators: false) {
            Group {
                if wide {
                    HStack(alignment: .center, spacing: 56) { content() }
                        .padding(.horizontal, 48)
                        .padding(.vertical, 16)
                } else {
                    VStack(spacing: 26) { content() }
                        .padding(.horizontal, 28)
                        .padding(.vertical, 16)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    /// 视觉徽章：柔光 + 超薄玻璃 + 顶部高光描边，静态绘制。
    private func hero(item: Page?, index: Int, large: Bool) -> some View {
        let side: CGFloat = large ? 216 : 132
        let colors = item?.colors ?? currentColors
        return ZStack {
            Circle()
                .fill(LinearGradient(colors: colors,
                                     startPoint: .topLeading,
                                     endPoint: .bottomTrailing))
                .frame(width: side * 1.16, height: side * 1.16)
                .blur(radius: large ? 40 : 28)
                .opacity(scheme == .dark ? 0.55 : 0.38)
            RoundedRectangle(cornerRadius: side * 0.30, style: .continuous)
                .fill(.ultraThinMaterial)
                .frame(width: side, height: side)
                .overlay {
                    RoundedRectangle(cornerRadius: side * 0.30, style: .continuous)
                        .strokeBorder(
                            LinearGradient(colors: [.white.opacity(0.60),
                                                    .white.opacity(0.08)],
                                           startPoint: .top, endPoint: .bottom),
                            lineWidth: 1)
                }
                .shadow(color: colors[0].opacity(0.30), radius: 26, y: 14)
            if let item, index > 0 {
                Image(systemName: item.icon)
                    .font(.system(size: side * 0.40, weight: .semibold))
                    .foregroundStyle(
                        LinearGradient(colors: colors,
                                       startPoint: .topLeading,
                                       endPoint: .bottomTrailing))
            } else {
                AppLogoView(size: side * 0.66)
                    .shadow(color: EchoTheme.shadow(scheme), radius: 16, y: 8)
            }
        }
        // 固定外框：光晕只负责氛围，不参与布局、不推挤文案。
        .frame(width: side * 1.2, height: side * 1.2)
        .accessibilityHidden(true)
    }

    /// 标题与正文：宽屏左对齐、窄屏居中，字号随栏宽放大。
    private func pageCopy(title: String, text: String, wide: Bool) -> some View {
        VStack(alignment: wide ? .leading : .center, spacing: 14) {
            Text(LocalizedStringKey(title))
                .font(.system(size: wide ? 38 : 30,
                              weight: .bold, design: .rounded))
                .multilineTextAlignment(wide ? .leading : .center)
                .fixedSize(horizontal: false, vertical: true)
            Text(LocalizedStringKey(text))
                .font(wide ? .body : .subheadline)
                .lineSpacing(4)
                .multilineTextAlignment(wide ? .leading : .center)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity,
               alignment: wide ? .leading : .center)
    }

    /// 特性卡：渐变图标 + 文案，发丝分隔线，圆角与描边统一。
    private func featureList(_ item: Page) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(item.points.enumerated()), id: \.offset) { pointIndex, point in
                HStack(spacing: 14) {
                    Image(systemName: point.icon)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(
                            LinearGradient(colors: item.colors,
                                           startPoint: .topLeading,
                                           endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 11,
                                                 style: .continuous))
                    Text(LocalizedStringKey(point.text))
                        .font(.subheadline.weight(.medium))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                if pointIndex < item.points.count - 1 {
                    Divider().padding(.leading, 68)
                }
            }
        }
        .frame(maxWidth: 520)
        .background(.ultraThinMaterial,
                    in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(.white.opacity(scheme == .dark ? 0.14 : 0.45),
                              lineWidth: 0.7)
        }
    }

    private func pageView(_ item: Page, index: Int, wide: Bool) -> some View {
        pageBody(wide: wide) {
            hero(item: item, index: index, large: wide)
            VStack(alignment: wide ? .leading : .center, spacing: 24) {
                pageCopy(title: item.title, text: item.text, wide: wide)
                featureList(item)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func startPage(wide: Bool) -> some View {
        pageBody(wide: wide) {
            hero(item: nil, index: 0, large: wide)
            VStack(alignment: wide ? .leading : .center, spacing: 24) {
                VStack(alignment: wide ? .leading : .center, spacing: 14) {
                    Text("开始使用")
                        .font(.system(size: wide ? 38 : 30,
                                      weight: .bold, design: .rounded))
                        .multilineTextAlignment(wide ? .leading : .center)
                    Text("先连接你的音乐服务器，或者导入本地歌曲；也可以先逛逛，之后在设置里添加。")
                        .font(wide ? .body : .subheadline)
                        .lineSpacing(4)
                        .multilineTextAlignment(wide ? .leading : .center)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity,
                       alignment: wide ? .leading : .center)
                VStack(spacing: 12) {
                    Button {
                        model.onboardingDone = true
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                            showSettings = true
                        }
                    } label: {
                        Label("连接音乐服务器", systemImage: "server.rack")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 54)
                            .background(
                                LinearGradient(colors: currentColors,
                                               startPoint: .leading, endPoint: .trailing),
                                in: Capsule())
                            .shadow(color: currentColors[0].opacity(0.38), radius: 16, y: 8)
                    }
                    .buttonStyle(EchoCardPressStyle())
                    Button {
                        importing = true
                    } label: {
                        Label("导入本地歌曲或文件夹", systemImage: "folder")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 54)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay {
                                Capsule().strokeBorder(
                                    .white.opacity(scheme == .dark ? 0.26 : 0.45),
                                    lineWidth: 0.7)
                            }
                    }
                    .buttonStyle(EchoCardPressStyle())
                    Button("先逛逛") { finish() }
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: 420)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func finish() {
        model.onboardingDone = true
        dismiss()
    }
}

// MARK: - 本地导入选择器
// 照 Soda 能用的做法：UIKit picker 以 asCopy:true 从顶层控制器弹出，
// 系统把文件（iCloud 先下载）复制进沙盒再回调，不走 security-scope，
// 不嵌 SwiftUI sheet（sheet/alert 叠加会吞回调、授权在关闭时失效）。
#if canImport(UIKit)
final class LocalAudioPicker: NSObject, UIDocumentPickerDelegate {
    private static var retained: LocalAudioPicker?
    private let onPick: ([URL]) -> Void
    private init(onPick: @escaping ([URL]) -> Void) { self.onPick = onPick }

    static var audioTypes: [UTType] {
        var types: [UTType] = [.audio, .folder, .mp3, .mpeg4Audio, .wav, .aiff, .plainText]
        for ext in Array(AudioTranscoder.supportedExtensions)
            + ["lrc", "yrc", "qrc", "ttml", "lys", "lyl", "lqe"] {
            if let type = UTType(filenameExtension: ext) { types.append(type) }
        }
        return types
    }

    static func present(onPick: @escaping ([URL]) -> Void) {
        let picker = LocalAudioPicker(onPick: onPick)
        retained = picker
        let controller = UIDocumentPickerViewController(
            forOpeningContentTypes: audioTypes, asCopy: true)
        controller.allowsMultipleSelection = true
        controller.delegate = picker
        guard let top = topViewController() else { retained = nil; return }
        top.present(controller, animated: true)
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        var top = scenes.flatMap(\.windows).first(where: \.isKeyWindow)?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }

    func documentPicker(_ controller: UIDocumentPickerViewController,
                        didPickDocumentsAt urls: [URL]) {
        let callback = onPick
        Self.retained = nil
        // 等 picker 关完再回调，导入结果提示条才不会被吞。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { callback(urls) }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        Self.retained = nil
    }
}
#endif

extension View {
    func localImportPicker(isPresented: Binding<Bool>,
                           onPick: @escaping ([URL]) -> Void) -> some View {
        #if canImport(UIKit)
        onChange(of: isPresented.wrappedValue) { _, presented in
            guard presented else { return }
            isPresented.wrappedValue = false
            LocalAudioPicker.present(onPick: onPick)
        }
        #else
        self
        #endif
    }
}

// MARK: - 封面
// 下载走 AppModel.coverData（缓存+重试+id 兜底），不用 AsyncImage 静默占位。

#if canImport(UIKit)
/// 列表封面缩略图的内存缓存：按像素占用限额（约 32MB）、LRU 淘汰。
/// 键优先用远程封面 URL（同一张图换行、换列表都能命中），
/// 没有 URL 才退回歌曲身份串（见 EchoCoverCacheKey）。
let echoRowImageCache = EchoMemoryCache<String, UIImage>(
    limitCost: 32 * 1024 * 1024)

/// 列表封面的内存缓存键（纯逻辑在 EchoCoverCacheKey，Linux 有单测）。
func echoRowImageCacheKey(track: Track, identity: String) -> String {
    EchoCoverCacheKey.key(
        identity: identity,
        remoteURL: EchoCoverCacheKey.remoteURL(fromCoverArtID: track.coverArtID))
}
#endif

struct CoverView: View {
    @ObservedObject var model: AppModel
    let track: Track?
    var cornerRadius: CGFloat = EchoRadius.row
    @State private var data: Data?
    @State private var loadedFor: String?
    #if canImport(UIKit)
    @State private var decoded: UIImage?
    @State private var decodedFor: String?
    #endif
    /// 行是否还在屏上：离屏（快速滚动/切页）后旧请求回来不回写、不再重试。
    @State private var isOnScreen = true

    private var identity: String {
        guard let track else { return "none" }
        return "\(track.sourceID)|\(track.id)|\(track.coverArtID ?? "")|\(track.title)|\(track.artist)|\(track.album ?? "")|\(track.durationSeconds ?? -1)|\(model.localCoverRevision)"
    }

    var body: some View {
        // Color.clear 定尺寸、图片只做 overlay 裁切：原图比例
        // （宽图/长图）不再把格子撑成不同大小，全 app 封面
        // 同宽同高、网格对齐（资料库最近添加真机 bug）。
        Color.clear
            .overlay {
                ZStack {
                    LinearGradient(
                        colors: [.indigo.opacity(0.75), .teal.opacity(0.75)],
                        startPoint: .topLeading, endPoint: .bottomTrailing)
                    #if canImport(UIKit)
                    if let decoded, decodedFor == identity {
                        Image(uiImage: decoded).resizable().scaledToFill()
                    } else {
                        Image(systemName: "music.note").font(.title2)
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    #else
                    Image(systemName: "music.note").font(.title2)
                        .foregroundStyle(.white.opacity(0.85))
                    #endif
                }
            }
            .clipped()
            .echoCoverStyle(cornerRadius)
        .task(id: identity) {
            // 行复用/切歌：先清旧图，旧请求回来也不许上屏
            // （以前不查取消，慢请求会把上一首封面盖到这一行）。
            data = nil
            loadedFor = nil
            #if canImport(UIKit)
            decoded = nil
            decodedFor = nil
            #endif
            guard let track else { return }
            let wanted = identity
            #if canImport(UIKit)
            let cacheKey = echoRowImageCacheKey(track: track, identity: wanted)
            if let hit = echoRowImageCache.value(forKey: cacheKey) {
                decoded = hit
                decodedFor = wanted
                loadedFor = wanted
                return
            }
            #endif
            var fetched = await model.coverData(for: track)
            guard !Task.isCancelled, isOnScreen, identity == wanted else { return }
            // 当前播放歌封面必出：失败退避重试并绕负缓存，
            // 列表行不重试免请求风暴；离屏就停，回来再由 task 重取。
            if fetched == nil, isCurrent {
                for delay in [2.0, 6.0] {
                    try? await Task.sleep(
                        nanoseconds: UInt64(delay * 1_000_000_000))
                    guard !Task.isCancelled, isOnScreen,
                          identity == wanted else { return }
                    fetched = await model.coverData(
                        for: track, forceRetry: true)
                    guard !Task.isCancelled, isOnScreen,
                          identity == wanted else { return }
                    if fetched != nil { break }
                }
            }
            guard !Task.isCancelled, isOnScreen, identity == wanted else { return }
            data = fetched
            loadedFor = wanted
        }
        .onAppear { isOnScreen = true }
        .onDisappear {
            // 离屏：作废当前行的在途加载与重试，快速滚动不积压请求。
            isOnScreen = false
        }
        .task(id: coverDecodeKey) {
            #if canImport(UIKit)
            guard let effectiveData else {
                if decodedFor != identity { decoded = nil; decodedFor = nil }
                return
            }
            let wanted = identity
            let key = track.map { echoRowImageCacheKey(track: $0, identity: wanted) }
            // 后台缩略图解码：原图可能几 MB，行里只要小图。
            let image = await Task.detached(priority: .utility) {
                echoThumbnail(effectiveData, maxPixel: 360)
            }.value
            guard !Task.isCancelled, identity == wanted else { return }
            if let image, let key {
                let cost = Int(image.size.width * image.size.height * 4)
                echoRowImageCache.insert(image, cost: cost, forKey: key)
            }
            // 离屏时只入缓存不上屏；回来读缓存即可。
            guard isOnScreen else { return }
            decoded = image
            decodedFor = wanted
            #endif
        }
    }
    private var isCurrent: Bool { track != nil && track?.id == model.currentTrack?.id }
    private var effectiveData: Data? {
        // 自己取到就用自己的；取失败（data=nil）也不能挡住
        // 播放页已拿到的 model.coverData——以前 loadedFor 一旦
        // 置位就永远返回 nil，灵动岛有图、播放页一直占位。
        if loadedFor == identity, let data { return data }
        return isCurrent ? model.coverData : data
    }
    private var coverDecodeKey: String {
        guard let effectiveData else { return "none|\(identity)" }
        return "\(identity)|\(effectiveData.count)-\(effectiveData.prefix(32).hashValue)"
    }
}

#if canImport(UIKit)
/// ImageIO 缩略图解码，不把全尺寸位图塞进列表行。
func echoThumbnail(_ data: Data, maxPixel: Int) -> UIImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
        return UIImage(data: data)
    }
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        kCGImageSourceCreateThumbnailWithTransform: true,
    ]
    guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    else { return UIImage(data: data) }
    return UIImage(cgImage: cg)
}
#endif

struct AlbumCoverView: View {
    @ObservedObject var model: AppModel
    let album: Album
    var cornerRadius: CGFloat = EchoRadius.album
    @State private var data: Data?
    var body: some View {
        coverImage(data: data, icon: "opticaldisc", cornerRadius: cornerRadius)
            .task(id: "\(album.id)|\(album.coverArtID ?? "")|\(album.title)|\(album.artist)|\(model.localCoverRevision)") {
                data = nil
                let fetched = await model.coverData(for: album)
                if !Task.isCancelled { data = fetched }
            }
    }
}

struct PlaylistCoverView: View {
    @ObservedObject var model: AppModel
    let playlist: Playlist
    var cornerRadius: CGFloat = EchoRadius.playlist
    @State private var data: Data?
    var body: some View {
        coverImage(data: data, icon: "music.note.list", cornerRadius: cornerRadius)
            .task(id: "\(playlist.id)|\(playlist.coverArtID ?? "")|\(playlist.name)|\(model.localCoverRevision)") {
                data = nil
                let fetched = await model.coverData(for: playlist)
                if !Task.isCancelled { data = fetched }
            }
    }
}

struct ArtistCoverView: View {
    @ObservedObject var model: AppModel
    let artist: Artist
    var cornerRadius: CGFloat = EchoRadius.album
    @State private var data: Data?
    var body: some View {
        coverImage(data: data, icon: "music.mic", cornerRadius: cornerRadius)
            .task(id: "\(artist.id)|\(artist.coverArtID ?? "")|\(artist.name)|\(model.localCoverRevision)") {
                data = nil
                let fetched = await model.coverData(for: artist)
                if !Task.isCancelled { data = fetched }
            }
    }
}

struct DecodedCoverView: View {
    let data: Data?
    let icon: String
    let cornerRadius: CGFloat
    #if canImport(UIKit)
    @State private var decoded: UIImage?
    #endif
    var body: some View {
        Color.clear
            .overlay {
                ZStack {
                    LinearGradient(
                        colors: [.purple.opacity(0.7), .blue.opacity(0.7)],
                        startPoint: .topLeading, endPoint: .bottomTrailing)
                    #if canImport(UIKit)
                    if let decoded {
                        Image(uiImage: decoded).resizable().scaledToFill()
                    } else {
                        Image(systemName: icon)
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    #else
                    Image(systemName: icon)
                        .foregroundStyle(.white.opacity(0.85))
                    #endif
                }
            }
            .clipped()
            .echoCoverStyle(cornerRadius)
        .task(id: data.map { "\($0.count)-\($0.prefix(32).hashValue)" } ?? "none") {
            #if canImport(UIKit)
            // 解码结果进内存缓存：列表滚回来直接命中，不重复解码、
            // 不闪占位。缓存键带数据指纹，换图不会串。
            guard let data else { decoded = nil; return }
            let key = "decoded|\(data.count)-\(data.prefix(64).hashValue)"
            if let hit = echoRowImageCache.value(forKey: key) {
                decoded = hit
                return
            }
            // 数据换了先清旧图再解码，行复用不闪上一张。
            decoded = nil
            let image = await Task.detached(priority: .utility) {
                echoThumbnail(data, maxPixel: 480)
            }.value
            if let image {
                let cost = Int(image.size.width * image.size.height * 4)
                echoRowImageCache.insert(image, cost: cost, forKey: key)
            }
            if !Task.isCancelled { decoded = image }
            #endif
        }
    }
}

@ViewBuilder
func coverImage(data: Data?, icon: String, cornerRadius: CGFloat) -> some View {
    DecodedCoverView(data: data, icon: icon, cornerRadius: cornerRadius)
}

#if canImport(AVKit) && os(iOS)
struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .secondaryLabel
        view.activeTintColor = .systemBlue
        return view
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
#endif

func sourceBadge(isLocal: Bool) -> some View {
    Image(systemName: isLocal ? "folder" : "server.rack")
        .font(.caption).foregroundStyle(.tertiary)
}

// MARK: - Shelf 组件（预览10、>10 才 chevron、全集网格页）

struct EchoShelf<Content: View>: View {
    let title: String
    var itemCount: Int
    var destination: EchoDestination?
    var pagePadding: CGFloat = EchoSpace.l
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: EchoSpace.s) {
            header
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: EchoSpace.l) {
                    content()
                }
                .padding(.horizontal, pagePadding)
            }
        }
        .modifier(EchoRise())
    }
    @ViewBuilder
    private var header: some View {
        if let destination, itemCount > 10 {
            NavigationLink(value: destination) {
                headerLabel(showsChevron: true)
            }
            .buttonStyle(.plain)
        } else {
            headerLabel(showsChevron: false)
        }
    }
    private func headerLabel(showsChevron: Bool) -> some View {
        HStack(spacing: EchoSpace.s) {
            Text(title).font(.echoShelfTitle).foregroundStyle(.primary).lineLimit(2)
            if showsChevron {
                EchoSeeAllLabel()
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        .padding(.horizontal, pagePadding)
        .padding(.vertical, EchoSpace.xs)
    }
}

struct ShelfSkeleton: View {
    let title: String
    var side: CGFloat = 160
    var body: some View {
        VStack(alignment: .leading, spacing: EchoSpace.s) {
            Text(title).font(.echoShelfTitle).padding(.horizontal, EchoSpace.l)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: EchoSpace.m) {
                    ForEach(0..<3, id: \.self) { _ in
                        VStack(alignment: .leading, spacing: EchoSpace.s) {
                            RoundedRectangle(cornerRadius: EchoRadius.album, style: .continuous)
                                .fill(.quaternary).frame(width: side, height: side)
                            RoundedRectangle(cornerRadius: 5).fill(.quaternary)
                                .frame(width: side * 0.7, height: 14)
                            RoundedRectangle(cornerRadius: 5).fill(.quaternary)
                                .frame(width: side * 0.45, height: 12)
                        }
                        .frame(width: side, alignment: .leading)
                    }
                }
                .padding(.horizontal, EchoSpace.l)
            }
        }
        .redacted(reason: .placeholder)
        .modifier(EchoPulse())
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - 卡片

struct AlbumCard: View {
    @ObservedObject var model: AppModel
    let album: Album
    var side: CGFloat = 160
    var subtitle: String?
    var cornerRadius: CGFloat = EchoRadius.album
    var detailStyle = false
    var body: some View {
        NavigationLink(value: EchoDestination.album(album)) {
            VStack(alignment: .leading, spacing: EchoSpace.xs) {
                AlbumCoverView(model: model, album: album, cornerRadius: cornerRadius)
                    .frame(width: side, height: side)
                    .modifier(EchoCoverFrame(radius: cornerRadius))
                    .modifier(EchoZoom(id: album.id, isSource: true))
                    .overlay(alignment: .topLeading) {
                        if model.isFavorite(album: album) {
                            Image(systemName: "star.fill")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.yellow)
                                .padding(5)
                                .background(.black.opacity(0.45), in: Circle())
                                .padding(6)
                        }
                    }
                Text(album.title)
                    .font(detailStyle ? .headline : .echoCardTitle).lineLimit(1)
                    .foregroundStyle(.primary)
                Text(subtitle ?? album.artist)
                    .font(detailStyle ? .subheadline : .caption)
                    .foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(width: side, alignment: .leading)
            .padding(.bottom, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(EchoCardPressStyle())
        .modifier(EchoShelfMotion())
        .contextMenu { AlbumMenuItems(model: model, album: album) }
    }
}

struct PlaylistCard: View {
    @ObservedObject var model: AppModel
    let playlist: Playlist
    var side: CGFloat = 250
    var body: some View {
        NavigationLink(value: EchoDestination.playlist(playlist)) {
            VStack(alignment: .leading, spacing: EchoSpace.s) {
                PlaylistCoverView(model: model, playlist: playlist)
                    .frame(width: side, height: side)
                    .modifier(EchoCoverFrame(radius: EchoRadius.playlist))
                    .modifier(EchoZoom(id: playlist.id, isSource: true))
                Text(playlist.name).font(.echoCardTitle).lineLimit(1)
                    .foregroundStyle(.primary)
                Text(playlist.songCount.map { "\($0) 首" } ?? "歌单")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(width: side, alignment: .leading)
        }
        .buttonStyle(EchoCardPressStyle())
        .modifier(EchoShelfMotion())
        .contextMenu { PlaylistMenuItems(model: model, playlist: playlist) }
    }
}

struct ArtistCard: View {
    @ObservedObject var model: AppModel
    let artist: Artist
    var side: CGFloat = 104
    /// 网格里填满列宽（封面正方形同宽同高），货架里用固定 side。
    var fillsColumn = false
    var body: some View {
        NavigationLink(value: EchoDestination.artist(artist)) {
            VStack(spacing: EchoSpace.s) {
                if fillsColumn {
                    ArtistCoverView(model: model, artist: artist,
                                    cornerRadius: 52)
                        .aspectRatio(1, contentMode: .fit)
                        .frame(maxWidth: .infinity)
                        .shadow(color: .black.opacity(0.22), radius: 12, y: 8)
                } else {
                    ArtistCoverView(model: model, artist: artist,
                                    cornerRadius: side / 2)
                        .frame(width: side, height: side)
                        .shadow(color: .black.opacity(0.22), radius: 12, y: 8)
                }
                Text(artist.name).font(.echoCardTitle).lineLimit(1)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
            }
            .frame(width: fillsColumn ? nil : side)
            .frame(maxWidth: fillsColumn ? .infinity : nil)
        }
        .buttonStyle(EchoCardPressStyle())
        .modifier(EchoShelfMotion())
        .contextMenu { ArtistMenuItems(model: model, artist: artist) }
    }
}

struct TrackCard: View {
    @ObservedObject var model: AppModel
    let track: Track
    let list: [Track]
    var side: CGFloat = 160
    @State private var showAdd = false
    @State private var showInfo = false
    var body: some View {
        let isCurrent = track.id == model.currentTrack?.id
        Button { Task { await model.play(track, in: list) } } label: {
            VStack(alignment: .leading, spacing: EchoSpace.xs) {
                CoverView(model: model, track: track)
                    .frame(width: side, height: side)
                    .shadow(color: isCurrent
                            ? EchoTheme.accent.opacity(0.35)
                            : Color.black.opacity(0.18),
                            radius: 12, x: 0, y: 6)
                    .overlay {
                        if isCurrent {
                            RoundedRectangle(cornerRadius: EchoRadius.row, style: .continuous)
                                .strokeBorder(EchoTheme.accent, lineWidth: 2)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if isCurrent {
                            NowPlayingBars(isPlaying: model.isPlaying)
                                .padding(6)
                                .background(.black.opacity(0.55), in: Circle())
                                .padding(8)
                        }
                    }
                Text(track.title)
                    .font(.echoCardTitle).lineLimit(1)
                    .foregroundStyle(isCurrent ? EchoTheme.accent : .primary)
                Text("\(track.artist) · \(model.rowQualityText(for: track))")
                    .font(.caption)
                    .foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(width: side, alignment: .leading)
        }
        .buttonStyle(.plain)
        .contextMenu {
            TrackMenuItems(model: model, track: track,
                           onAddToPlaylist: { showAdd = true },
                           onInfo: { showInfo = true })
        }
        .sheet(isPresented: $showAdd) {
            AddToPlaylistSheet(model: model, tracks: [track])
        }
        .sheet(isPresented: $showInfo) {
            TrackInfoSheet(model: model, track: track)
        }
    }
}

/// 当前曲播放柱（3 根，播放时动、暂停静止）。
struct NowPlayingBars: View {
    let isPlaying: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: !isPlaying || reduceMotion)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<4, id: \.self) { index in
                    let wave = abs(sin(time * (3.1 + Double(index) * 0.9) + Double(index) * 1.7))
                    Capsule()
                        .fill(EchoTheme.accent)
                        .frame(width: 3, height: isPlaying && !reduceMotion ? 4 + 12 * wave : [7, 12, 9, 6][index])
                }
            }
            .frame(width: 18, height: 16, alignment: .bottom)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - 歌曲行与菜单
// 封面44圆角8、歌手 subheadline、右端菜单44或时长二选一、星标叠封面、
// 当前曲主题色+播放柱、长按菜单、List 里左滑下一首/队列右滑加入歌单。

enum TrackRowTrailing { case menu, duration }

struct TrackRow: View {
    @ObservedObject var model: AppModel
    let track: Track
    var isCurrent: Bool
    var trailing: TrackRowTrailing = .menu
    var showCover = true
    var indexText: String?
    var secondaryOverride: String?
    /// 详情页行：64高、封面48圆角6、标题 body medium、点按高亮。
    var detailStyle = false
    let onTap: () -> Void
    @State private var showAddToPlaylist = false
    @State private var showInfo = false

    var body: some View {
        HStack(spacing: EchoSpace.s) {
            Button(action: onTap) {
                HStack(spacing: EchoSpace.m) {
                    if showCover {
                        CoverView(model: model, track: track,
                                  cornerRadius: detailStyle ? 8 : EchoRadius.row)
                            .frame(width: 48, height: 48)
                            .overlay {
                                RoundedRectangle(cornerRadius: detailStyle ? 8 : EchoRadius.row, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.6)
                            }
                            .overlay {
                                if isCurrent {
                                    ZStack {
                                        Color.black.opacity(0.45)
                                        NowPlayingBars(isPlaying: model.isPlaying)
                                    }
                                    .clipShape(RoundedRectangle(
                                        cornerRadius: detailStyle ? 8 : EchoRadius.row,
                                        style: .continuous))
                                }
                            }
                            .overlay {
                                if isCurrent {
                                    RoundedRectangle(
                                        cornerRadius: detailStyle ? 8 : EchoRadius.row,
                                        style: .continuous)
                                        .strokeBorder(EchoTheme.accent.opacity(0.9),
                                                      lineWidth: 1.5)
                                }
                            }
                            .overlay(alignment: .topLeading) {
                                if model.isFavorite(track) {
                                    Image(systemName: "star.fill")
                                        .font(.system(size: 8, weight: .bold))
                                        .foregroundStyle(.yellow)
                                        .padding(3)
                                        .shadow(color: .black.opacity(0.5), radius: 2)
                                }
                            }
                    } else {
                        ZStack {
                            if isCurrent {
                                NowPlayingBars(isPlaying: model.isPlaying)
                            } else if model.isFavorite(track) {
                                Image(systemName: "star.fill")
                                    .font(.caption2).foregroundStyle(.yellow)
                            } else {
                                Text(indexText ?? "")
                                    .font(.body.weight(.medium)).foregroundStyle(.tertiary)
                                    .monospacedDigit()
                            }
                        }
                        .frame(width: 28, height: 44)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title).lineLimit(1)
                            .font(isCurrent ? .body.weight(.semibold) : .body.weight(.medium))
                            .foregroundStyle(isCurrent ? EchoTheme.accent : .primary)
                        if !secondaryText.isEmpty {
                            Text(secondaryText).lineLimit(1)
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(EchoRowPressStyle())

            if track.sourceID != model.localSource.id && model.isDownloaded(track) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.caption).foregroundStyle(.secondary.opacity(0.7))
            }
            switch trailing {
            case .duration:
                if let duration = echoClock(track.durationSeconds) {
                    Text(duration).font(.footnote.monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .frame(minWidth: 40, alignment: .trailing)
                        .padding(.trailing, 2)
                }
            case .menu:
                Menu {
                    TrackMenuItems(model: model, track: track,
                                   onAddToPlaylist: { showAddToPlaylist = true },
                                   onInfo: { showInfo = true })
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("更多选项")
            }
        }
        .frame(minHeight: detailStyle ? 64 : 60)
        .background {
            if isCurrent {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(EchoTheme.accent.opacity(0.11))
                    .padding(.horizontal, -8)
            }
        }
        .alignmentGuide(.listRowSeparatorLeading) { _ in showCover ? 60 : 40 }
        .contextMenu {
            TrackMenuItems(model: model, track: track,
                           onAddToPlaylist: { showAddToPlaylist = true },
                           onInfo: { showInfo = true })
        }
        .sheet(isPresented: $showAddToPlaylist) {
            AddToPlaylistSheet(model: model, tracks: [track])
        }
        .sheet(isPresented: $showInfo) {
            TrackInfoSheet(model: model, track: track)
        }
    }

    private var secondaryText: String {
        var parts = [secondaryOverride ?? track.artist]
        if secondaryOverride == nil, model.showsSourceNames,
           let source = model.sourceName(forSourceID: track.sourceID) {
            parts.append(source)
        }
        parts.append(model.rowQualityText(for: track))
        return parts.joined(separator: " · ")
    }
}

extension View {
    /// 歌曲行滑动快捷：左滑下一首/加入队列，右滑加入歌单（List 内）。
    func trackSwipeActions(model: AppModel, track: Track,
                           onAddToPlaylist: @escaping () -> Void) -> some View {
        self
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                Button { model.playNext(track); echoHaptic() } label: {
                    Label("下一首", systemImage: "text.insert")
                }
                .tint(.indigo)
                Button { model.addToQueue(track); echoHaptic() } label: {
                    Label("队列", systemImage: "text.append")
                }
                .tint(.teal)
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button { onAddToPlaylist() } label: {
                    Label("加入歌单", systemImage: "music.note.list")
                }
                .tint(.orange)
            }
    }
}

/// 歌曲菜单（行右端/长按/卡片共用）：分享/加入歌单/去专辑/去歌手/信息齐全。
struct TrackMenuItems: View {
    @ObservedObject var model: AppModel
    let track: Track
    var onAddToPlaylist: (() -> Void)?
    var onInfo: (() -> Void)?
    var navigateOverride: ((EchoDestination) -> Void)?
    @Environment(\.echoNavigate) private var environmentNavigate
    private var navigate: (EchoDestination) -> Void {
        navigateOverride ?? environmentNavigate
    }
    @State private var showAdd = false
    @State private var showInfoSheet = false
    @State private var showEditSheet = false

    var body: some View {
        Group {
            Button { model.playNext(track) } label: {
                Label("下一首播放", systemImage: "text.insert")
            }
            Button { model.addToQueue(track) } label: {
                Label("加入队列", systemImage: "text.append")
            }
            Button { model.toggleFavorite(track) } label: {
                Label(model.isFavorite(track) ? "取消喜欢" : "喜欢",
                      systemImage: model.isFavorite(track) ? "star.slash" : "star")
            }
            Button {
                if let onAddToPlaylist { onAddToPlaylist() } else { showAdd = true }
            } label: {
                Label("加入歌单", systemImage: "music.note.list")
            }
            if track.album != nil {
                Button {
                    Task {
                        if let album = await model.resolveAlbum(for: track) {
                            navigate(.album(album))
                        }
                    }
                } label: {
                    Label("去专辑", systemImage: "opticaldisc")
                }
            }
            Button {
                Task {
                    let artist = await model.resolveArtist(for: track)
                    navigate(.artist(artist))
                }
            } label: {
                Label("去歌手", systemImage: "music.mic")
            }
            if track.sourceID != model.localSource.id && !model.isDownloaded(track) {
                Button { Task { await model.download(track) } } label: {
                    Label("下载到本地", systemImage: "arrow.down.circle")
                }
            }
            ShareLink(item: shareText) {
                Label("分享", systemImage: "square.and.arrow.up")
            }
            Button {
                if let onInfo { onInfo() } else { showInfoSheet = true }
            } label: {
                Label("歌曲信息", systemImage: "info.circle")
            }
            if track.sourceID == model.localSource.id {
                Button { showEditSheet = true } label: {
                    Label("编辑歌曲（歌手/封面/歌词）", systemImage: "pencil")
                }
            }
        }
        .sheet(isPresented: $showAdd) {
            AddToPlaylistSheet(model: model, tracks: [track])
        }
        .sheet(isPresented: $showInfoSheet) {
            TrackInfoSheet(model: model, track: track)
        }
        .sheet(isPresented: $showEditSheet) {
            LocalTrackEditView(model: model, track: track)
        }
    }

    private var shareText: String {
        var parts = ["\(track.title) - \(track.artist)"]
        if let album = track.album { parts.append("专辑《\(album)》") }
        parts.append("来自 EchoNest")
        return parts.joined(separator: "\n")
    }
}

struct AlbumMenuItems: View {
    @ObservedObject var model: AppModel
    let album: Album
    @Environment(\.echoNavigate) private var navigate
    var body: some View {
        Group {
            Button {
                Task {
                    let tracks = await model.albumTracks(album)
                    if let first = tracks.first { await model.play(first, in: tracks) }
                }
            } label: { Label("播放", systemImage: "play.fill") }
            Button {
                Task { await model.playShuffled(await model.albumTracks(album)) }
            } label: { Label("随机播放", systemImage: "shuffle") }
            Button { model.toggleFavorite(album: album) } label: {
                Label(model.isFavorite(album: album) ? "取消收藏" : "收藏专辑",
                      systemImage: model.isFavorite(album: album) ? "star.slash" : "star")
            }
            Button {
                Task {
                    let artist = await model.resolveArtist(for: album)
                    navigate(.artist(artist))
                }
            } label: { Label("去歌手", systemImage: "music.mic") }
            if album.sourceID != model.localSource.id {
                Button {
                    Task { model.downloadAll(await model.albumTracks(album)) }
                } label: { Label("下载专辑", systemImage: "arrow.down.circle") }
            }
            ShareLink(item: "《\(album.title)》- \(album.artist)\n来自 EchoNest") {
                Label("分享", systemImage: "square.and.arrow.up")
            }
        }
    }
}

struct PlaylistMenuItems: View {
    @ObservedObject var model: AppModel
    let playlist: Playlist
    var body: some View {
        Group {
            Button {
                Task {
                    let tracks = await model.playlistTracks(playlist)
                    if let first = tracks.first { await model.play(first, in: tracks) }
                }
            } label: { Label("播放", systemImage: "play.fill") }
            Button {
                Task { await model.playShuffled(await model.playlistTracks(playlist)) }
            } label: { Label("随机播放", systemImage: "shuffle") }
            Button {
                Task { model.downloadAll(await model.playlistTracks(playlist)) }
            } label: { Label("下载歌单", systemImage: "arrow.down.circle") }
            ShareLink(item: "歌单《\(playlist.name)》\n来自 EchoNest") {
                Label("分享", systemImage: "square.and.arrow.up")
            }
        }
    }
}

struct ArtistMenuItems: View {
    @ObservedObject var model: AppModel
    let artist: Artist
    var body: some View {
        Group {
            Button {
                Task {
                    let albums = await model.artistAlbums(artist)
                    let tracks = await model.artistTopTracks(artist, albums: albums)
                    if let first = tracks.first { await model.play(first, in: tracks) }
                }
            } label: { Label("播放热门单曲", systemImage: "play.fill") }
            Button { model.toggleFavorite(artist: artist) } label: {
                Label(model.isFavorite(artist: artist) ? "取消收藏" : "收藏歌手",
                      systemImage: model.isFavorite(artist: artist) ? "star.slash" : "star")
            }
            ShareLink(item: "\(artist.name)\n来自 EchoNest") {
                Label("分享", systemImage: "square.and.arrow.up")
            }
        }
    }
}

/// 加入歌单：同来源服务器歌单列表 + 新建歌单。
struct AddToPlaylistSheet: View {
    @ObservedObject var model: AppModel
    let tracks: [Track]
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""
    @State private var working = false

    private var account: ServerAccount? {
        tracks.first.flatMap { model.account(forSourceID: $0.sourceID) }
    }
    private var candidates: [Playlist] {
        guard let first = tracks.first else { return [] }
        return model.playlists(for: first)
    }

    var body: some View {
        NavigationStack {
            List {
                if let account {
                    Section("新建歌单") {
                        HStack {
                            TextField("歌单名称", text: $newName)
                            Button("新建并加入") {
                                working = true
                                Task {
                                    let created = await model.createPlaylist(
                                        name: newName.trimmingCharacters(in: .whitespaces),
                                        account: account, tracks: tracks)
                                    working = false
                                    if created != nil { dismiss() }
                                }
                            }
                            .disabled(working
                                      || newName.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }
                    Section("加入已有歌单") {
                        ForEach(candidates) { playlist in
                            Button {
                                working = true
                                Task {
                                    let ok = await model.addToPlaylist(playlist, tracks: tracks)
                                    working = false
                                    if ok { dismiss() }
                                }
                            } label: {
                                HStack(spacing: EchoSpace.m) {
                                    PlaylistCoverView(model: model, playlist: playlist)
                                        .frame(width: 44, height: 44)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(playlist.name).foregroundStyle(.primary).lineLimit(1)
                                        if let count = playlist.songCount {
                                            Text("\(count) 首").font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                            .disabled(working)
                        }
                        if candidates.isEmpty {
                            Text("这台服务器还没有歌单，先在上面新建")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                } else {
                    EmptyState(icon: "music.note.list", title: "本地歌曲不能加入服务器歌单",
                               message: "歌单在音乐服务器上，本地和云盘歌曲暂时不能加入")
                }
            }
            .navigationTitle("加入歌单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

struct TrackInfoSheet: View {
    @ObservedObject var model: AppModel
    let track: Track
    @Environment(\.dismiss) private var dismiss
    @State private var formatText: String?
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: EchoSpace.l) {
                        CoverView(model: model, track: track)
                            .frame(width: 64, height: 64)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.title).font(.headline).lineLimit(2)
                            Text(track.artist).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                Section("信息") {
                    infoRow("专辑", track.album)
                    infoRow("时长", echoClock(track.durationSeconds))
                    infoRow("曲号", track.trackNumber.map(String.init))
                    infoRow("年份", track.year.map(String.init))
                    infoRow("流派", track.genre)
                    infoRow("来源", track.sourceID == model.localSource.id
                            ? "本地文件"
                            : model.sourceName(forSourceID: track.sourceID) ?? "服务器/云盘")
                    infoRow("已下载", model.isDownloaded(track) ? "是" : "否")
                    infoRow("格式", formatText)
                }
            }
            .echoFormBackdrop()
            .navigationTitle("歌曲信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.accessibilityLabel("关闭设置")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .task { formatText = await model.audioFormatText(for: track) }
    }
    @ViewBuilder
    private func infoRow(_ label: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            HStack {
                Text(label).foregroundStyle(.secondary)
                Spacer()
                Text(value).multilineTextAlignment(.trailing)
            }
        }
    }
}

struct EmptyState: View {
    let icon: String
    let title: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 14) {
            // 主题色柔光圆徽 + 叠层圆环，比单个灰色大图标更精致。
            ZStack {
                Circle()
                    .fill(EchoTheme.accent.opacity(scheme == .dark ? 0.22 : 0.12))
                    .frame(width: 112, height: 112)
                Circle()
                    .strokeBorder(EchoTheme.accent.opacity(0.22), lineWidth: 1)
                    .frame(width: 112, height: 112)
                Circle()
                    .fill(EchoTheme.surface)
                    .frame(width: 76, height: 76)
                    .shadow(color: EchoTheme.shadow(scheme), radius: 8, y: 3)
                Image(systemName: icon)
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(EchoTheme.accent)
                    .symbolRenderingMode(.hierarchical)
            }
            .accessibilityHidden(true)

            Text(title)
                .font(.title2.bold())
                .multilineTextAlignment(.center)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 300)
            if let actionTitle, let action {
                Button(action: action) {
                    Text(actionTitle)
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, EchoSpace.l)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .padding(.top, EchoSpace.xs)
            }
        }
        .padding(.horizontal, EchoSpace.xxl)
        .padding(.vertical, EchoSpace.xxxl)
        .frame(maxWidth: 420)
    }
}

/// 详情页骨架行（加载中对位，不跳版）。
struct SkeletonRows: View {
    var count = 6
    var body: some View {
        VStack(spacing: EchoSpace.m) {
            ForEach(0..<count, id: \.self) { _ in
                HStack(spacing: EchoSpace.m) {
                    RoundedRectangle(cornerRadius: EchoRadius.row, style: .continuous)
                        .fill(.quaternary).frame(width: 44, height: 44)
                    VStack(alignment: .leading, spacing: 6) {
                        RoundedRectangle(cornerRadius: 5).fill(.quaternary)
                            .frame(width: 180, height: 13)
                        RoundedRectangle(cornerRadius: 5).fill(.quaternary)
                            .frame(width: 120, height: 11)
                    }
                    Spacer()
                }
            }
        }
        .padding(.horizontal, EchoSpace.l)
        .redacted(reason: .placeholder)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - 主页（歌单大卡250 / 收藏3行 / 收藏专辑·最近播放·高频·最近添加货架）

struct HomeView: View {
    @ObservedObject var model: AppModel
    @Binding var showSettings: Bool
    @State private var importing = false
    @Environment(\.colorScheme) private var scheme

    private var hasContent: Bool {
        !model.playlists.isEmpty || !model.favorites.isEmpty || !model.recent.isEmpty
            || !model.localTracks.isEmpty || !model.cloudTracks.isEmpty || !model.albums.isEmpty
            || !model.favoriteAlbums.isEmpty || !model.recentPlayedAlbumShelf.isEmpty
    }

    var body: some View {
        EchoAdaptiveReader { layout in
            homeScroll(layout)
        }
    }

    private func homeScroll(_ layout: EchoAdaptiveLayout) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: EchoSpace.xxxl) {
                if model.offlineMode {
                    offlineBanner
                }
                if let error = model.libraryError, !model.offlineMode {
                    failureBanner(error)
                }
                if let featured = model.recent.first ?? model.localTracks.first,
                   !model.offlineMode || model.localTracks.contains(where: { $0.id == featured.id }) {
                    EchoFeatureCard(model: model, track: featured,
                                    list: model.recent.isEmpty ? model.localTracks : model.recent)
                        .padding(.horizontal, layout.pagePadding)
                }
                if model.isLoadingLibrary && !hasContent {
                    ShelfSkeleton(title: "歌单", side: layout.playlistCardSide)
                    ShelfSkeleton(title: "收藏专辑", side: layout.albumCardSide)
                    ShelfSkeleton(title: "最近播放", side: layout.albumCardSide)
                }
                if model.groupHomeByServer && model.serverAccounts.count > 1
                    && !model.offlineMode {
                    ForEach(model.serverAccounts) { account in
                        if !model.serverPlaylists(account).isEmpty {
                            EchoShelf(title: "歌单 · \(account.name)",
                                      itemCount: model.serverPlaylists(account).count,
                                      destination: .playlists, pagePadding: layout.pagePadding) {
                                ForEach(Array(model.serverPlaylists(account).prefix(10))) {
                                    PlaylistCard(model: model, playlist: $0, side: layout.playlistCardSide)
                                }
                            }
                        }
                        if !model.serverAlbums(account).isEmpty {
                            EchoShelf(title: "最近添加 · \(account.name)",
                                      itemCount: model.serverAlbums(account).count,
                                      destination: .recentAddedAlbums, pagePadding: layout.pagePadding) {
                                ForEach(Array(model.serverAlbums(account).prefix(10))) {
                                    AlbumCard(model: model, album: $0, side: layout.albumCardSide)
                                }
                            }
                        }
                    }
                } else if !model.playlists.isEmpty && !model.offlineMode {
                    EchoShelf(title: "歌单", itemCount: model.playlists.count,
                              destination: .playlists, pagePadding: layout.pagePadding) {
                        ForEach(Array(model.playlists.prefix(10))) {
                            PlaylistCard(model: model, playlist: $0, side: layout.playlistCardSide)
                        }
                    }
                }
                if !model.favorites.isEmpty {
                    favoriteSongsSection(layout)
                }
                if !model.favoriteAlbums.isEmpty && !model.offlineMode {
                    albumShelf("收藏专辑", model.favoriteAlbums, .favoriteAlbums, layout)
                }
                if !model.recentPlayedAlbumShelf.isEmpty && !model.offlineMode {
                    albumShelf("最近播放", model.recentPlayedAlbumShelf, .recentPlayedAlbums, layout)
                }
                if !model.frequentAlbumShelf.isEmpty && !model.offlineMode {
                    albumShelf("高频播放", model.frequentAlbumShelf, .frequentAlbums, layout)
                }
                if !model.albums.isEmpty && !model.offlineMode {
                    albumShelf("最近添加", model.albums, .recentAddedAlbums, layout)
                }
                if !model.localTracks.isEmpty {
                    EchoShelf(title: "本地最近添加", itemCount: model.localTracks.count,
                              destination: .localTracks, pagePadding: layout.pagePadding) {
                        ForEach(Array(model.localTracks.prefix(10))) { track in
                            TrackCard(model: model, track: track, list: model.localTracks, side: layout.albumCardSide)
                        }
                    }
                }
                if !model.cloudTracks.isEmpty && !model.offlineMode {
                    EchoShelf(title: "云盘歌曲", itemCount: model.cloudTracks.count,
                              destination: .cloudTracks, pagePadding: layout.pagePadding) {
                        ForEach(Array(model.cloudTracks.prefix(10))) { track in
                            TrackCard(model: model, track: track, list: model.cloudTracks,
                                      side: layout.albumCardSide)
                        }
                    }
                }
                if !model.recent.isEmpty {
                    EchoShelf(title: "最近播放歌曲", itemCount: model.recent.count,
                              destination: .recentTracks, pagePadding: layout.pagePadding) {
                        ForEach(Array(model.recent.prefix(10))) { track in
                            TrackCard(model: model, track: track, list: model.recent, side: layout.albumCardSide)
                        }
                    }
                }
                if !hasContent && !model.isLoadingLibrary {
                    emptyState
                }
            }
            .padding(.top, EchoSpace.m)
            .padding(.bottom, model.currentTrack == nil ? EchoSpace.xl
                     : EchoSpace.miniPlayerBottomMargin)
        }
        .background(alignment: .top) {
            if let featured = model.recent.first ?? model.localTracks.first {
                EchoAmbient(model: model, track: featured)
            }
        }
        .echoPage()
        .refreshable { await model.refreshLibrary() }
        .task { await model.autoRefreshIfNeeded() }
        .localImportPicker(isPresented: $importing) { urls in
            Task { await model.importLocal(urls) }
        }
    }

    private func albumShelf(_ title: String, _ albums: [Album],
                            _ destination: EchoDestination,
                            _ layout: EchoAdaptiveLayout) -> some View {
        EchoShelf(title: title, itemCount: albums.count, destination: destination,
                  pagePadding: layout.pagePadding) {
            ForEach(Array(albums.prefix(10))) {
                AlbumCard(model: model, album: $0, side: layout.albumCardSide)
            }
        }
    }

    /// 收藏歌曲 3 行列表（Minidisc HomeFavoriteSongsSection 同款）。
    private func favoriteSongsSection(_ layout: EchoAdaptiveLayout) -> some View {
        VStack(alignment: .leading, spacing: EchoSpace.s) {
            NavigationLink(value: EchoDestination.favorites) {
                HStack {
                    Text("收藏歌曲").font(.echoShelfTitle).foregroundStyle(.primary)
                    Spacer()
                    if model.favorites.count > 3 {
                        Image(systemName: "chevron.forward")
                            .font(.body.weight(.semibold)).foregroundStyle(.primary)
                            .frame(width: 24, height: 24)
                    }
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: EchoSpace.m),
                                     count: layout.trackRowColumns),
                      alignment: .leading, spacing: 0) {
                ForEach(Array(model.favorites.prefix(3 * layout.trackRowColumns))) { track in
                    TrackRow(model: model, track: track,
                             isCurrent: track.id == model.currentTrack?.id) {
                        Task { await model.play(track, in: model.favorites) }
                    }
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .echoCard(radius: EchoTheme.radiusCard, padding: 0)
        }
        .padding(.horizontal, layout.pagePadding)
    }

    private var offlineBanner: some View {
        HStack(spacing: EchoSpace.m) {
            Image(systemName: "wifi.slash")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.orange)
                .frame(width: 34, height: 34)
                .background(Color.orange.opacity(0.14), in: Circle())
            Text("离线模式，只显示本地和已下载内容")
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: EchoSpace.s)
            Button("关闭") { model.offlineMode = false }
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(Color.primary.opacity(0.06), in: Capsule())
        }
        .echoCard(radius: 18, padding: EchoSpace.m)
        .padding(.horizontal, EchoSpace.l)
    }

    private func failureBanner(_ error: String) -> some View {
        HStack(spacing: EchoSpace.m) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.orange)
                .frame(width: 34, height: 34)
                .background(Color.orange.opacity(0.14), in: Circle())
            Text(error).font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: EchoSpace.s)
            Button("重试") { Task { await model.refreshLibrary() } }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(EchoTheme.accent)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(EchoTheme.accent.opacity(0.12), in: Capsule())
        }
        .echoCard(radius: 18, padding: EchoSpace.m)
        .padding(.horizontal, EchoSpace.l)
    }

    private var emptyState: some View {
        VStack(spacing: EchoSpace.l) {
            ZStack {
                Circle()
                    .fill(EchoTheme.accent.opacity(0.14))
                    .frame(width: 116, height: 116)
                Circle()
                    .strokeBorder(EchoTheme.accent.opacity(0.20), lineWidth: 1)
                    .frame(width: 116, height: 116)
                AppLogoView(size: 76)
                    .shadow(color: EchoTheme.shadow(scheme), radius: 12, y: 6)
            }
            .accessibilityHidden(true)
            Text("EchoNest").font(.echoRoundedLarge)
            Text(model.hasServer
                 ? "服务器里还没有专辑，导入本地歌曲或搜索试试"
                 : "连接你的音乐服务器，或导入本地歌曲，开始听")
                .font(.subheadline).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 300)
            VStack(spacing: EchoSpace.s) {
                if !model.hasServer {
                    Button { showSettings = true } label: {
                        Label("连接音乐服务器", systemImage: "server.rack")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                }
                Button { importing = true } label: {
                    Label("导入本地歌曲或文件夹", systemImage: "folder")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
            }
            .padding(.top, EchoSpace.xs)
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity)
        .padding(.top, 32)
    }
}

// MARK: - 发现（Smart Shuffle 大卡 + Stations；无数据源不做假卡）
// Fresh Releases / Moods / Wrapped 需要 ListenBrainz 等外部数据源，
// EchoNest 没有，不做假卡（见回报清单）。

struct DiscoverView: View {
    @ObservedObject var model: AppModel
    @State private var startingShuffle = false
    @State private var startingStationID: String?

    private var shufflePool: [Track] { model.discoverShufflePool }

    /// Stations：收藏歌手 + 最近播放歌手派生（模型层缓存，
    /// 渲染时不再全表繁转简查找，build57 起卡发现页的主因）。
    private var stationArtists: [Artist] { model.discoverStationArtists }

    var body: some View {
        EchoAdaptiveReader { layout in
            discoverScroll(layout)
        }
    }

    private func discoverScroll(_ layout: EchoAdaptiveLayout) -> some View {
        let pool = shufflePool
        let stations = model.offlineMode ? [] : stationArtists
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: EchoSpace.xxxl) {
                if !model.offlineMode { EchoDiscoverCarousel(model: model) }
                if !pool.isEmpty {
                    smartShuffleCard(layout, pool: pool)
                }
                if !stations.isEmpty {
                    EchoShelf(title: "电台", itemCount: stations.count,
                              destination: nil, pagePadding: layout.pagePadding) {
                        ForEach(stations) { artist in
                            stationCard(artist, side: layout.albumCardSide)
                        }
                    }
                }
                if !model.discoverSongs.isEmpty && !model.offlineMode {
                    VStack(alignment: .leading, spacing: EchoSpace.s) {
                        HStack {
                            Text("随机推荐").font(.echoShelfTitle)
                            Spacer()
                            NavigationLink(value: EchoDestination.discoverTracks) {
                                EchoSeeAllLabel()
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("查看全部随机推荐")
                        }
                        .padding(.horizontal, layout.pagePadding)
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: EchoSpace.m),
                                                 count: layout.trackRowColumns),
                                  alignment: .leading, spacing: 0) {
                            ForEach(Array(model.discoverSongs.prefix(10))) { track in
                                TrackRow(model: model, track: track,
                                         isCurrent: track.id == model.currentTrack?.id) {
                                    Task { await model.play(track, in: model.discoverSongs) }
                                }
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .echoCard(radius: EchoTheme.radiusCard, padding: 0)
                        .padding(.horizontal, layout.pagePadding)
                    }
                }
                if pool.isEmpty && stations.isEmpty {
                    EmptyState(icon: "square.grid.2x2", title: "还没有可发现的",
                               message: model.hasServer
                                   ? "正在自动刷新连接，稍等一下；也可以往服务器里加些歌"
                                   : "连接服务器或导入本地歌曲后这里会有随机播放和电台")
                        .frame(maxWidth: .infinity).padding(.top, 40)
                }
            }
            .padding(.top, EchoSpace.m)
            .padding(.bottom, model.currentTrack == nil ? EchoSpace.xl
                     : EchoSpace.miniPlayerBottomMargin)
        }
        .echoPage()
        .refreshable { await model.refreshLibrary() }
        .task { await model.autoRefreshIfNeeded() }
    }

    private func smartShuffleCard(_ layout: EchoAdaptiveLayout, pool: [Track]) -> some View {
        Button {
            startingShuffle = true
            echoHaptic()
            Task {
                await model.playShuffled(pool)
                startingShuffle = false
            }
        } label: {
            HStack(spacing: EchoSpace.m) {
                VStack(alignment: .leading, spacing: EchoSpace.s) {
                    Label("智能随机", systemImage: "shuffle")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.85))
                    Text("重新发现你的曲库").font(.largeTitle.bold())
                        .fixedSize(horizontal: false, vertical: true)
                    Text("每次都是一份新混音").font(.subheadline)
                        .foregroundStyle(.white.opacity(0.85))
                    HStack(spacing: EchoSpace.s) {
                        if startingShuffle { ProgressView().tint(Color(red: 0.36, green: 0.08, blue: 0.36)) }
                        Label(startingShuffle ? "准备中…" : "随机播放",
                              systemImage: "play.fill")
                    }
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Color(red: 0.36, green: 0.08, blue: 0.36))
                    .padding(.horizontal, EchoSpace.l)
                    .frame(minHeight: 44)
                    .background(.white, in: Capsule())
                    .shadow(color: .black.opacity(0.16), radius: 6, y: 3)
                    .padding(.top, EchoSpace.xs)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                shuffleArtwork(pool)
                    .frame(width: 104, height: 132)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(.white)
            .padding(EchoSpace.l)
            .frame(maxWidth: .infinity, minHeight: 230, alignment: .leading)
            .background {
                ZStack {
                    LinearGradient(
                        stops: [
                            .init(color: Color(red: 0.30, green: 0.10, blue: 0.56), location: 0),
                            .init(color: Color(red: 0.66, green: 0.14, blue: 0.44), location: 0.55),
                            .init(color: Color(red: 0.93, green: 0.40, blue: 0.20), location: 1)
                        ],
                        startPoint: .topLeading, endPoint: .bottomTrailing)
                    Circle()
                        .fill(.white.opacity(0.14))
                        .frame(width: 190, height: 190)
                        .offset(x: 120, y: -70)
                        .blur(radius: 2)
                    Circle()
                        .fill(.white.opacity(0.08))
                        .frame(width: 120, height: 120)
                        .offset(x: -140, y: 90)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .shadow(color: Color(red: 0.50, green: 0.12, blue: 0.42).opacity(0.32),
                    radius: 18, x: 0, y: 10)
        }
        .buttonStyle(.plain)
        .disabled(startingShuffle)
        .padding(.horizontal, layout.pagePadding)
        .accessibilityLabel("智能随机播放")
    }

    @ViewBuilder
    private func shuffleArtwork(_ pool: [Track]) -> some View {
        let covers = Array(pool.prefix(3))
        if covers.isEmpty {
            Image(systemName: "shuffle")
                .font(.system(size: 60, weight: .bold))
                .rotationEffect(.degrees(-12))
        } else {
            ZStack {
                ForEach(Array(covers.enumerated()), id: \.element.id) { index, track in
                    CoverView(model: model, track: track, cornerRadius: 12)
                        .frame(width: 78, height: 78)
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(.white.opacity(0.85), lineWidth: 2)
                        }
                        .shadow(color: .black.opacity(0.30), radius: 8, y: 4)
                        .rotationEffect(.degrees(Double(index) * 9 - 9))
                        .offset(x: CGFloat(index - 1) * 24, y: CGFloat(abs(index - 1)) * 10)
                }
            }
        }
    }

    private func stationCard(_ artist: Artist, side: CGFloat = 160) -> some View {
        let palette: [Color] = {
            switch artist.id.utf8.reduce(0, { ($0 + Int($1)) % 3 }) {
            case 0: return [Color(red: 0.26, green: 0.12, blue: 0.34),
                            Color(red: 0.72, green: 0.30, blue: 0.38)]
            case 1: return [Color(red: 0.10, green: 0.24, blue: 0.34),
                            Color(red: 0.18, green: 0.55, blue: 0.62)]
            default: return [Color(red: 0.35, green: 0.12, blue: 0.10),
                             Color(red: 0.82, green: 0.25, blue: 0.13)]
            }
        }()
        return Button {
            startingStationID = artist.id
            echoHaptic()
            Task {
                let albums = await model.artistAlbums(artist)
                var tracks = await model.artistTopTracks(artist, albums: albums)
                // 电台 = 歌手热门 + 随机推荐混排（无相似歌手数据源，不假装）。
                tracks += model.discoverSongs.filter { $0.artist != artist.name }
                await model.playShuffled(tracks)
                startingStationID = nil
            }
        } label: {
            VStack(alignment: .leading, spacing: EchoSpace.s) {
                ZStack {
                    LinearGradient(colors: palette, startPoint: .topLeading,
                                   endPoint: .bottomTrailing)
                    ArtistCoverView(model: model, artist: artist,
                                    cornerRadius: side * 0.36)
                        .frame(width: side * 0.72, height: side * 0.72)
                        .shadow(color: .black.opacity(0.2), radius: 8, y: 4)
                }
                .frame(width: side, height: side)
                .clipShape(RoundedRectangle(cornerRadius: EchoRadius.playlist, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: EchoRadius.playlist, style: .continuous)
                        .strokeBorder(.white.opacity(0.12), lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.14), radius: 10, x: 0, y: 6)
                Text("\(artist.name) 电台").font(.echoCardTitle).lineLimit(1)
                    .foregroundStyle(.primary)
                Text(startingStationID == artist.id ? "准备中…" : "歌手电台")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(width: side, alignment: .leading)
        }
        .buttonStyle(.plain)
        .disabled(startingStationID != nil)
        .contextMenu { ArtistMenuItems(model: model, artist: artist) }
    }
}

// MARK: - 资料库（置顶三列网格拖拽 + 入口行 + 最近添加网格 + 服务器/云盘）

struct LibraryView: View {
    @ObservedObject var model: AppModel
    @State private var importing = false
    @State private var creatingPlaylist = false
    @AppStorage("echonest.pinnedIDs") private var pinnedRaw = ""
    @State private var dropTargetID: String?

    private var pinnedIDs: [String] {
        pinnedRaw.split(separator: ",").map(String.init).filter { !$0.isEmpty }
    }
    private func setPinned(_ ids: [String]) { pinnedRaw = ids.joined(separator: ",") }

    private enum PinnedItem: Identifiable {
        case album(Album), playlist(Playlist)
        var id: String {
            switch self { case .album(let a): return a.id; case .playlist(let p): return p.id }
        }
    }
    private var pinnedItems: [PinnedItem] {
        pinnedIDs.compactMap { id in
            if let album = model.allAlbums.first(where: { $0.id == id }) {
                return .album(album)
            }
            if let playlist = model.playlists.first(where: { $0.id == id }) {
                return .playlist(playlist)
            }
            return nil
        }
    }

    var body: some View {
        EchoAdaptiveReader { layout in
            libraryScroll(layout)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { importing = true } label: {
                        Label("导入本地歌曲", systemImage: "folder")
                    }
                    Button { creatingPlaylist = true } label: {
                        Label("新建歌单", systemImage: "text.badge.plus")
                    }
                    .disabled(model.serverAccounts.isEmpty)
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("添加")
            }
        }
        .localImportPicker(isPresented: $importing) { urls in
            Task { await model.importLocal(urls) }
        }
        .sheet(isPresented: $creatingPlaylist) {
            CreatePlaylistSheet(model: model)
        }
        .refreshable { await model.refreshLibrary() }
        .task { await model.autoRefreshIfNeeded() }
    }

    private func libraryScroll(_ layout: EchoAdaptiveLayout) -> some View {
        ScrollView {
            Group {
                if layout.libraryTwoColumn {
                    HStack(alignment: .top, spacing: 40) {
                        VStack(alignment: .leading, spacing: EchoSpace.xxl) {
                            EchoLibraryShortcuts(model: model)
                            if !model.serverAccounts.isEmpty || !model.cloudAccounts.isEmpty {
                                sourcesSection
                            }
                        }
                        .frame(width: 320, alignment: .leading)
                        VStack(alignment: .leading, spacing: EchoSpace.xxl) {
                            EchoLibraryBanner(model: model)
                            if !pinnedItems.isEmpty { pinnedSection(layout) }
                            EchoLibraryBrowser(model: model)
                            if !model.albums.isEmpty && !model.offlineMode { recentlyAddedSection(layout) }
                            if !model.localTracks.isEmpty { localSection }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    VStack(alignment: .leading, spacing: EchoSpace.xxl) {
                        EchoLibraryBanner(model: model)
                        EchoLibraryShortcuts(model: model)
                        if !pinnedItems.isEmpty { pinnedSection(layout) }
                        EchoLibraryBrowser(model: model)
                        if !model.albums.isEmpty && !model.offlineMode { recentlyAddedSection(layout) }
                        if !model.serverAccounts.isEmpty || !model.cloudAccounts.isEmpty {
                            sourcesSection
                        }
                        if !model.localTracks.isEmpty { localSection }
                    }
                }
            }
            .padding(.horizontal, layout.pagePadding)
            .padding(.top, EchoSpace.m)
            .padding(.bottom, model.currentTrack == nil ? EchoSpace.xl
                     : EchoSpace.miniPlayerBottomMargin)
        }
        .echoPage()
    }

    private func pinnedSection(_ layout: EchoAdaptiveLayout) -> some View {
        VStack(alignment: .leading, spacing: EchoSpace.s) {
            Text("置顶").font(.echoShelfTitle)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: EchoSpace.m),
                                     count: layout.pinnedColumns),
                      spacing: EchoSpace.m) {
                ForEach(pinnedItems) { item in
                    pinnedCard(item)
                        .scaleEffect(dropTargetID == item.id ? 1.05 : 1)
                        .animation(.spring(response: 0.2, dampingFraction: 0.7),
                                   value: dropTargetID)
                        .draggable(item.id)
                        .dropDestination(for: String.self) { dropped, _ in
                            guard let sourceID = dropped.first, sourceID != item.id
                            else { return false }
                            var ids = pinnedIDs
                            guard let from = ids.firstIndex(of: sourceID),
                                  let to = ids.firstIndex(of: item.id) else { return false }
                            ids.move(fromOffsets: IndexSet(integer: from),
                                     toOffset: to > from ? to + 1 : to)
                            setPinned(ids)
                            dropTargetID = nil
                            return true
                        } isTargeted: { targeted in
                            dropTargetID = targeted ? item.id : nil
                        }
                        .contextMenu {
                            Button(role: .destructive) {
                                setPinned(pinnedIDs.filter { $0 != item.id })
                            } label: { Label("取消置顶", systemImage: "pin.slash") }
                        }
                }
            }
        }
    }

    @ViewBuilder
    private func pinnedCard(_ item: PinnedItem) -> some View {
        switch item {
        case .album(let album):
            NavigationLink(value: EchoDestination.album(album)) {
                VStack(alignment: .leading, spacing: EchoSpace.xs) {
                    AlbumCoverView(model: model, album: album).aspectRatio(1, contentMode: .fit)
                                    .frame(maxWidth: .infinity)
                                    .shadow(color: .black.opacity(0.14), radius: 10, x: 0, y: 6)
                    Text(album.title).font(.echoCardTitle).lineLimit(1)
                        .foregroundStyle(.primary)
                    Text(album.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .buttonStyle(.plain)
        case .playlist(let playlist):
            NavigationLink(value: EchoDestination.playlist(playlist)) {
                VStack(alignment: .leading, spacing: EchoSpace.xs) {
                    PlaylistCoverView(model: model, playlist: playlist)
                        .aspectRatio(1, contentMode: .fit)
                                    .frame(maxWidth: .infinity)
                        .shadow(color: .black.opacity(0.14), radius: 10, x: 0, y: 6)
                    Text(playlist.name).font(.echoCardTitle).lineLimit(1)
                        .foregroundStyle(.primary)
                    Text(playlist.songCount.map { "\($0) 首" } ?? "歌单")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .buttonStyle(.plain)
        }
    }

    /// 入口行顺序照 Minidisc：Playlists/Albums/Artists/Songs/Favorites/Downloads。
    /// 入口图标的固定配色（iOS 设置风），深浅色一致。
    private func entryTint(_ destination: EchoDestination) -> Color {
        switch destination {
        case .playlists: return Color(red: 0.93, green: 0.32, blue: 0.42)
        case .albums: return Color(red: 0.40, green: 0.36, blue: 0.92)
        case .artists: return Color(red: 0.90, green: 0.36, blue: 0.68)
        case .songs: return Color(red: 0.16, green: 0.62, blue: 0.70)
        case .favorites: return Color(red: 0.97, green: 0.64, blue: 0.16)
        case .downloads: return Color(red: 0.22, green: 0.72, blue: 0.46)
        case .localTracks: return Color(red: 0.42, green: 0.50, blue: 0.62)
        default: return EchoTheme.accent
        }
    }

    private func entrySection(_ layout: EchoAdaptiveLayout) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 260), spacing: EchoSpace.m)],
                  alignment: .leading, spacing: EchoSpace.m) {
            entryRow(.playlists, "music.note.list", "歌单", model.playlists.count)
            entryRow(.albums, "square.stack.fill", "专辑", model.allAlbums.count)
            entryRow(.artists, "music.mic", "歌手", model.allArtists.count)
            entryRow(.songs, "music.note", "歌曲", model.allSongs.count)
            entryRow(.favorites, "star.fill", "收藏", model.favorites.count)
            entryRow(.downloads, "arrow.down.circle.fill", "已下载",
                     model.downloadedTracks.count)
            entryRow(.localTracks, "folder.fill", "本地歌曲", model.localTracks.count)
        }
        .padding(.horizontal, layout.pagePadding)
    }

    private func entryRow(_ destination: EchoDestination, _ icon: String,
                          _ title: String, _ count: Int) -> some View {
        NavigationLink(value: destination) {
            EchoLibraryTile(icon: icon, title: title, count: count)
        }
        .buttonStyle(EchoCardPressStyle())
    }

    private func recentlyAddedSection(_ layout: EchoAdaptiveLayout) -> some View {
        VStack(alignment: .leading, spacing: EchoSpace.s) {
            Text("最近添加").font(.echoShelfTitle)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: layout.isWide ? 160 : 140,
                                                    maximum: layout.isWide ? 220 : 180),
                                         spacing: EchoSpace.m)],
                      spacing: EchoSpace.m) {
                ForEach(Array(model.albums.prefix(24))) { album in
                    NavigationLink(value: EchoDestination.album(album)) {
                        VStack(alignment: .leading, spacing: EchoSpace.xs) {
                            AlbumCoverView(model: model, album: album)
                                .aspectRatio(1, contentMode: .fit)
                                    .frame(maxWidth: .infinity)
                                    .shadow(color: .black.opacity(0.14), radius: 10, x: 0, y: 6)
                            Text(album.title).font(.echoCardTitle).lineLimit(1)
                                .foregroundStyle(.primary)
                            Text(album.artist).font(.caption)
                                .foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        AlbumMenuItems(model: model, album: album)
                        pinButton(id: album.id)
                    }
                }
            }
        }
    }

    private func pinButton(id: String) -> some View {
        Button {
            if pinnedIDs.contains(id) {
                setPinned(pinnedIDs.filter { $0 != id })
            } else {
                setPinned(pinnedIDs + [id])
            }
        } label: {
            Label(pinnedIDs.contains(id) ? "取消置顶" : "置顶到资料库",
                  systemImage: pinnedIDs.contains(id) ? "pin.slash" : "pin")
        }
    }

    private var sourcesSection: some View {
        VStack(alignment: .leading, spacing: EchoSpace.s) {
            Text("来源").font(.echoShelfTitle)
            VStack(spacing: 0) {
                ForEach(model.serverAccounts) { account in
                    NavigationLink(value: EchoDestination.serverLibrary(account.id)) {
                        HStack(spacing: EchoSpace.m) {
                            EchoGlyphTile(systemName: "server.rack",
                                          tint: Color(red: 0.20, green: 0.56, blue: 0.92))
                            Text(account.name).font(.body.weight(.medium))
                                .foregroundStyle(.primary).lineLimit(1)
                            Spacer(minLength: EchoSpace.s)
                            Text(account.host).font(.footnote)
                                .foregroundStyle(.secondary).lineLimit(1)
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .frame(minHeight: 54)
                        .contentShape(Rectangle())
                        .overlay(alignment: .bottom) {
                            Rectangle().fill(Color.primary.opacity(0.10))
                                .frame(height: 0.5).padding(.leading, 40)
                        }
                    }
                    .buttonStyle(.plain)
                }
                ForEach(model.cloudAccounts) { account in
                    NavigationLink(value: EchoDestination.cloudBrowser(
                        accountID: account.id, path: "", title: account.name)) {
                        HStack(spacing: EchoSpace.m) {
                            EchoGlyphTile(systemName: "cloud.fill",
                                          tint: Color(red: 0.30, green: 0.66, blue: 0.88))
                            Text(account.name).font(.body.weight(.medium))
                                .foregroundStyle(.primary).lineLimit(1)
                            Spacer(minLength: EchoSpace.s)
                            Text(account.preset.name).font(.footnote)
                                .foregroundStyle(.secondary).lineLimit(1)
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .frame(minHeight: 54)
                        .contentShape(Rectangle())
                        .overlay(alignment: .bottom) {
                            Rectangle().fill(Color.primary.opacity(0.10))
                                .frame(height: 0.5).padding(.leading, 40)
                        }
                    }
                    .buttonStyle(.plain)
                }
                if !model.cloudTracks.isEmpty {
                    entryRow(.cloudTracks, "cloud.fill", "云盘歌曲",
                             model.cloudTracks.count)
                }
            }
            .padding(.horizontal, 10)
            .echoCard(radius: EchoTheme.radiusCard, padding: 0)
        }
    }

    private var localSection: some View {
        VStack(alignment: .leading, spacing: EchoSpace.s) {
            HStack {
                Text("本地歌曲").font(.echoShelfTitle)
                Spacer()
                Button { importing = true } label: {
                    Label("导入", systemImage: "plus")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(EchoTheme.accent)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(EchoTheme.accent.opacity(0.12), in: Capsule())
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("导入本地歌曲")
            }
            VStack(spacing: 0) {
                ForEach(Array(model.localTracks.prefix(10))) { track in
                    TrackRow(model: model, track: track,
                             isCurrent: track.id == model.currentTrack?.id) {
                        Task { await model.play(track, in: model.localTracks) }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .echoCard(radius: EchoTheme.radiusCard, padding: 0)
        }
    }
}

struct CreatePlaylistSheet: View {
    @ObservedObject var model: AppModel
    var tracks: [Track] = []
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var accountID: String?
    @State private var working = false

    var body: some View {
        NavigationStack {
            Form {
                Section("歌单名称") {
                    TextField("名称", text: $name)
                }
                if model.serverAccounts.count > 1 {
                    Section("服务器") {
                        Picker("服务器", selection: $accountID) {
                            ForEach(model.serverAccounts) { account in
                                Text(account.name).tag(Optional(account.id))
                            }
                        }
                    }
                }
                Section {
                    Button {
                        guard let account = model.serverAccounts.first(
                            where: { $0.id == (accountID ?? model.serverAccounts.first?.id) })
                        else { return }
                        working = true
                        Task {
                            let created = await model.createPlaylist(
                                name: name.trimmingCharacters(in: .whitespaces),
                                account: account, tracks: tracks)
                            working = false
                            if created != nil { dismiss() }
                        }
                    } label: {
                        if working { HStack { ProgressView(); Text("创建中…") } }
                        else { Text("创建歌单") }
                    }
                    .disabled(working
                              || name.trimmingCharacters(in: .whitespaces).isEmpty
                              || model.serverAccounts.isEmpty)
                    if model.serverAccounts.isEmpty {
                        Text("歌单建在音乐服务器上，先在设置里连接服务器")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .echoFormBackdrop()
            .navigationTitle("新建歌单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

// MARK: - 列表页（排序菜单 + 网格/列表切换 + 字母索引）

enum EchoSort: String, CaseIterable {
    case title = "名称"
    case artist = "歌手"
    case year = "年份"
    case recent = "最近添加"
    case count = "歌曲数"
}

struct SortGridToolbar: View {
    @Binding var sort: EchoSort
    @Binding var isGrid: Bool
    var options: [EchoSort]
    var body: some View {
        HStack(spacing: EchoSpace.l) {
            Menu {
                ForEach(options, id: \.self) { option in
                    Button {
                        sort = option
                    } label: {
                        if sort == option {
                            Label(option.rawValue, systemImage: "checkmark")
                        } else {
                            Text(option.rawValue)
                        }
                    }
                }
            } label: {
                Label(sort.rawValue, systemImage: "arrow.up.arrow.down")
                    .font(.subheadline.weight(.semibold))
            }
            Button { isGrid.toggle() } label: {
                Image(systemName: isGrid ? "list.bullet" : "square.grid.2x2")
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel(isGrid ? "切换到列表" : "切换到网格")
        }
    }
}

/// 字母索引栏（中文拼音首字母），点按跳到对应分组。
struct AlphabetIndexBar: View {
    let letters: [String]
    let onSelect: (String) -> Void
    var body: some View {
        VStack(spacing: 1) {
            ForEach(letters, id: \.self) { letter in
                Button { onSelect(letter) } label: {
                    Text(letter).font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 16)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, EchoSpace.s)
    }
}

struct AlbumsListView: View {
    @ObservedObject var model: AppModel
    let albums: [Album]
    let title: String
    @AppStorage("echonest.albumsSort") private var sortRaw = EchoSort.title.rawValue
    @AppStorage("echonest.albumsGrid") private var isGrid = true
    @StateObject private var memo = EchoListMemo<(
        sorted: [Album], groups: [(letter: String, albums: [Album])])>()
    private var sort: EchoSort { EchoSort(rawValue: sortRaw) ?? .title }
    private var prepared: (sorted: [Album], groups: [(letter: String, albums: [Album])]) {
        memo.get(key: echoListKey(
            albums.map { "\($0.id)|\($0.title)|\($0.artist)" },
            sort: sortRaw)) {
            let sorted: [Album]
            switch sort {
            case .title:
                sorted = albums.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            case .artist:
                sorted = albums.sorted { $0.artist.localizedCaseInsensitiveCompare($1.artist) == .orderedAscending }
            case .year:
                sorted = albums.sorted { ($0.year ?? 0) > ($1.year ?? 0) }
            case .recent, .count:
                sorted = albums
            }
            let groups: [(letter: String, albums: [Album])]
            switch sort {
            case .title, .artist:
                groups = Dictionary(grouping: sorted) {
                    echoInitial(sort == .artist ? $0.artist : $0.title)
                }
                .map { (letter: $0.key, albums: $0.value) }
                .sorted { $0.letter < $1.letter }
            default:
                groups = [(letter: "", albums: sorted)]
            }
            return (sorted, groups)
        }
    }
    private var sorted: [Album] { prepared.sorted }
    private var groups: [(letter: String, albums: [Album])] { prepared.groups }

    var body: some View {
        Group {
            if isGrid {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: EchoSpace.l)],
                              spacing: EchoSpace.xl) {
                        ForEach(sorted) { album in
                            NavigationLink(value: EchoDestination.album(album)) {
                                VStack(alignment: .leading, spacing: EchoSpace.xs) {
                                    AlbumCoverView(model: model, album: album)
                                        .aspectRatio(1, contentMode: .fit)
                                    .frame(maxWidth: .infinity)
                                    Text(album.title).font(.echoCardTitle).lineLimit(1)
                                        .foregroundStyle(.primary)
                                    Text(album.artist).font(.caption)
                                        .foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            .buttonStyle(.plain)
                            .contextMenu { AlbumMenuItems(model: model, album: album) }
                        }
                    }
                    .padding(EchoSpace.l)
                    .padding(.bottom, EchoSpace.miniPlayerBottomMargin)
                }
            } else {
                ScrollViewReader { proxy in
                    ZStack(alignment: .trailing) {
                        List {
                            ForEach(groups, id: \.letter) { group in
                                Section {
                                    ForEach(group.albums) { album in
                                        NavigationLink(value: EchoDestination.album(album)) {
                                            HStack(spacing: EchoSpace.m) {
                                                AlbumCoverView(model: model, album: album)
                                                    .frame(width: 56, height: 56)
                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text(album.title).lineLimit(1)
                                                    Text(album.artist).font(.caption)
                                                        .foregroundStyle(.secondary).lineLimit(1)
                                                }
                                                Spacer()
                                                sourceBadge(isLocal: album.sourceID == model.localSource.id)
                                            }
                                        }
                                        .contextMenu { AlbumMenuItems(model: model, album: album) }
                                    }
                                } header: {
                                    if !group.letter.isEmpty { Text(group.letter) }
                                }
                                .id(group.letter)
                            }
                        }
                        .listStyle(.plain)
                        AlphabetIndexBar(letters: groups.map(\.letter).filter { !$0.isEmpty }) { letter in
                            withAnimation { proxy.scrollTo(letter, anchor: .top) }
                        }
                    }
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                SortGridToolbar(
                    sort: Binding(get: { sort }, set: { sortRaw = $0.rawValue }),
                    isGrid: $isGrid,
                    options: [.title, .artist, .year, .recent])
            }
        }
        .overlay {
            if albums.isEmpty {
                EmptyState(icon: "opticaldisc", title: "还没有专辑",
                           message: "连接服务器或导入本地歌曲后这里会出现")
            }
        }
        .refreshable { await model.refreshLibrary() }
    }
}

struct ArtistsListView: View {
    @ObservedObject var model: AppModel
    @AppStorage("echonest.artistsSort") private var sortRaw = EchoSort.title.rawValue
    @AppStorage("echonest.artistsGrid") private var isGrid = false
    @StateObject private var memo = EchoListMemo<(
        sorted: [Artist], groups: [(letter: String, artists: [Artist])])>()
    private var sort: EchoSort { EchoSort(rawValue: sortRaw) ?? .title }
    private var prepared: (sorted: [Artist], groups: [(letter: String, artists: [Artist])]) {
        let all = model.allArtists
        return memo.get(key: echoListKey(
            all.map { "\($0.id)|\($0.name)|\($0.albumCount ?? 0)" },
            sort: sortRaw)) {
            let sorted: [Artist]
            switch sort {
            case .count:
                sorted = all.sorted { ($0.albumCount ?? 0) > ($1.albumCount ?? 0) }
            default:
                sorted = all.sorted {
                    $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                }
            }
            let groups: [(letter: String, artists: [Artist])] = sort == .count
                ? [(letter: "", artists: sorted)]
                : Dictionary(grouping: sorted) { echoInitial($0.name) }
                    .map { (letter: $0.key, artists: $0.value) }
                    .sorted { $0.letter < $1.letter }
            return (sorted, groups)
        }
    }
    private var sorted: [Artist] { prepared.sorted }
    private var groups: [(letter: String, artists: [Artist])] { prepared.groups }

    var body: some View {
        Group {
            if isGrid {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: EchoSpace.l)],
                              spacing: EchoSpace.xl) {
                        ForEach(sorted) { ArtistCard(model: model, artist: $0, fillsColumn: true) }
                    }
                    .padding(EchoSpace.l)
                    .padding(.bottom, EchoSpace.miniPlayerBottomMargin)
                }
            } else {
                ScrollViewReader { proxy in
                    ZStack(alignment: .trailing) {
                        List {
                            ForEach(groups, id: \.letter) { group in
                                Section {
                                    ForEach(group.artists) { artist in
                                        NavigationLink(value: EchoDestination.artist(artist)) {
                                            HStack(spacing: EchoSpace.m) {
                                                ArtistCoverView(model: model, artist: artist,
                                                                cornerRadius: 28)
                                                    .frame(width: 56, height: 56)
                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text(artist.name).lineLimit(1)
                                                    if let count = artist.albumCount {
                                                        Text("\(count) 张专辑").font(.caption)
                                                            .foregroundStyle(.secondary)
                                                    }
                                                }
                                                Spacer()
                                                if model.isFavorite(artist: artist) {
                                                    Image(systemName: "star.fill")
                                                        .font(.caption).foregroundStyle(.yellow)
                                                }
                                                sourceBadge(isLocal: artist.sourceID == model.localSource.id)
                                            }
                                        }
                                        .contextMenu { ArtistMenuItems(model: model, artist: artist) }
                                    }
                                } header: {
                                    if !group.letter.isEmpty { Text(group.letter) }
                                }
                                .id(group.letter)
                            }
                        }
                        .listStyle(.plain)
                        AlphabetIndexBar(letters: groups.map(\.letter).filter { !$0.isEmpty }) { letter in
                            withAnimation { proxy.scrollTo(letter, anchor: .top) }
                        }
                    }
                }
            }
        }
        .navigationTitle("歌手")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                SortGridToolbar(
                    sort: Binding(get: { sort }, set: { sortRaw = $0.rawValue }),
                    isGrid: $isGrid, options: [.title, .count])
            }
        }
        .overlay {
            if model.allArtists.isEmpty {
                EmptyState(icon: "music.mic", title: "还没有歌手",
                           message: "连接服务器或导入本地歌曲后这里会出现")
            }
        }
        .refreshable { await model.refreshLibrary() }
    }
}

struct PlaylistsListView: View {
    @ObservedObject var model: AppModel
    @AppStorage("echonest.playlistsSort") private var sortRaw = EchoSort.title.rawValue
    @AppStorage("echonest.playlistsGrid") private var isGrid = true
    @State private var creating = false
    private var sort: EchoSort { EchoSort(rawValue: sortRaw) ?? .title }
    private var sorted: [Playlist] {
        switch sort {
        case .count:
            return model.playlists.sorted { ($0.songCount ?? 0) > ($1.songCount ?? 0) }
        case .recent:
            return model.playlists
        default:
            return model.playlists.sorted {
                $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
        }
    }

    var body: some View {
        Group {
            if isGrid {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: EchoSpace.l)],
                              spacing: EchoSpace.xl) {
                        ForEach(sorted) { playlist in
                            NavigationLink(value: EchoDestination.playlist(playlist)) {
                                VStack(alignment: .leading, spacing: EchoSpace.xs) {
                                    PlaylistCoverView(model: model, playlist: playlist)
                                        .aspectRatio(1, contentMode: .fit)
                                    .frame(maxWidth: .infinity)
                                    Text(playlist.name).font(.echoCardTitle).lineLimit(1)
                                        .foregroundStyle(.primary)
                                    Text(playlist.songCount.map { "\($0) 首" } ?? "歌单")
                                        .font(.caption).foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .buttonStyle(.plain)
                            .contextMenu { PlaylistMenuItems(model: model, playlist: playlist) }
                        }
                    }
                    .padding(EchoSpace.l)
                    .padding(.bottom, EchoSpace.miniPlayerBottomMargin)
                }
            } else {
                List(sorted) { playlist in
                    NavigationLink(value: EchoDestination.playlist(playlist)) {
                        HStack(spacing: EchoSpace.m) {
                            PlaylistCoverView(model: model, playlist: playlist)
                                .frame(width: 56, height: 56)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(playlist.name).lineLimit(1)
                                if let count = playlist.songCount {
                                    Text("\(count) 首").font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .contextMenu { PlaylistMenuItems(model: model, playlist: playlist) }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("歌单")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: EchoSpace.s) {
                    SortGridToolbar(
                        sort: Binding(get: { sort }, set: { sortRaw = $0.rawValue }),
                        isGrid: $isGrid, options: [.title, .count, .recent])
                    Button { creating = true } label: {
                        Image(systemName: "text.badge.plus")
                            .frame(width: 44, height: 44)
                    }
                    .disabled(model.serverAccounts.isEmpty)
                    .accessibilityLabel("新建歌单")
                }
            }
        }
        .sheet(isPresented: $creating) { CreatePlaylistSheet(model: model) }
        .overlay {
            if model.playlists.isEmpty {
                EmptyState(icon: "music.note.list", title: "还没有歌单",
                           message: model.hasServer
                               ? "点右上角新建一个歌单"
                               : "连接服务器后这里会出现歌单")
            }
        }
        .refreshable { await model.refreshLibrary() }
    }
}

struct SongsListView: View {
    @ObservedObject var model: AppModel
    let tracks: [Track]
    let title: String
    @AppStorage("echonest.songsSort") private var sortRaw = EchoSort.title.rawValue
    @State private var addTarget: Track?
    @StateObject private var memo = EchoListMemo<(
        sorted: [Track], groups: [(letter: String, tracks: [Track])])>()
    private var sort: EchoSort { EchoSort(rawValue: sortRaw) ?? .title }
    private var prepared: (sorted: [Track], groups: [(letter: String, tracks: [Track])]) {
        memo.get(key: echoListKey(
            tracks.map { "\($0.id)|\($0.title)|\($0.artist)" },
            sort: sortRaw)) {
            let sorted: [Track]
            switch sort {
            case .artist:
                sorted = tracks.sorted { $0.artist.localizedCaseInsensitiveCompare($1.artist) == .orderedAscending }
            case .recent:
                sorted = tracks
            default:
                sorted = tracks.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            }
            let groups: [(letter: String, tracks: [Track])]
            if sort == .artist || sort == .recent {
                groups = [(letter: "", tracks: sorted)]
            } else {
                groups = Dictionary(grouping: sorted) { echoInitial($0.title) }
                    .map { (letter: $0.key, tracks: $0.value) }
                    .sorted { $0.letter < $1.letter }
            }
            return (sorted, groups)
        }
    }
    private var sorted: [Track] { prepared.sorted }
    private var groups: [(letter: String, tracks: [Track])] { prepared.groups }

    var body: some View {
        ScrollViewReader { proxy in
            ZStack(alignment: .trailing) {
                List {
                    if !sorted.isEmpty {
                        Section {
                            HStack(spacing: EchoSpace.m) {
                                Button {
                                    Task { await model.play(sorted[0], in: sorted) }
                                } label: {
                                    Label("播放全部", systemImage: "play.fill")
                                        .frame(maxWidth: .infinity, minHeight: 48)
                                        .detailGlass(in: Capsule())
                                }
                                Button {
                                    Task { await model.playShuffled(sorted) }
                                } label: {
                                    Label("随机播放", systemImage: "shuffle")
                                        .frame(maxWidth: .infinity, minHeight: 48)
                                        .detailGlass(in: Capsule())
                                }
                            }
                            .buttonStyle(.borderless)
                            .font(.body.weight(.semibold))
                            .listRowSeparator(.hidden)
                        }
                    }
                    ForEach(groups, id: \.letter) { group in
                        Section {
                            ForEach(group.tracks) { track in
                                TrackRow(model: model, track: track,
                                         isCurrent: track.id == model.currentTrack?.id) {
                                    Task { await model.play(track, in: sorted) }
                                }
                                .trackSwipeActions(model: model, track: track) {
                                    addTarget = track
                                }
                            }
                        } header: {
                            if !group.letter.isEmpty { Text(group.letter) }
                        }
                        .id(group.letter)
                    }
                }
                .listStyle(.plain)
                AlphabetIndexBar(letters: groups.map(\.letter).filter { !$0.isEmpty }) { letter in
                    withAnimation { proxy.scrollTo(letter, anchor: .top) }
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    ForEach([EchoSort.title, .artist, .recent], id: \.self) { option in
                        Button { sortRaw = option.rawValue } label: {
                            if sort == option {
                                Label(option.rawValue, systemImage: "checkmark")
                            } else { Text(option.rawValue) }
                        }
                    }
                } label: {
                    Label(sort.rawValue, systemImage: "arrow.up.arrow.down")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44,
                               alignment: .leading)
                        .contentShape(Rectangle())
                }
            }
        }
        .sheet(item: $addTarget) { track in
            AddToPlaylistSheet(model: model, tracks: [track])
        }
        .overlay {
            if tracks.isEmpty {
                EmptyState(icon: "music.note", title: "还没有歌曲",
                           message: "连接服务器或导入本地歌曲后这里会出现")
            }
        }
    }
}

struct LocalTracksListView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        SongsListView(model: model, tracks: model.localTracks, title: "本地歌曲")
    }
}

struct CloudTracksView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        SongsListView(model: model, tracks: model.cloudTracks, title: "云盘歌曲")
            .task { await model.autoRefreshIfNeeded() }
    }
}

/// 收藏三段：歌曲 / 专辑 / 歌手（星标专辑歌手走 getStarred2 同步）。
struct FavoritesView: View {
    @ObservedObject var model: AppModel
    @State private var segment = 0
    @State private var addTarget: Track?
    var body: some View {
        VStack(spacing: 0) {
            Picker("收藏", selection: $segment) {
                Text("歌曲").tag(0)
                Text("专辑").tag(1)
                Text("歌手").tag(2)
            }
            .pickerStyle(.segmented)
            .frame(minHeight: 44)
            .padding(.horizontal, EchoSpace.l)
            .padding(.vertical, EchoSpace.m)
            switch segment {
            case 1:
                if model.favoriteAlbums.isEmpty {
                    EmptyState(icon: "opticaldisc", title: "还没有收藏专辑",
                               message: "长按专辑点收藏，服务器星标会同步过来")
                        .frame(maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 220),
                                                     spacing: EchoSpace.l)],
                                  spacing: EchoSpace.xl) {
                            ForEach(model.favoriteAlbums) { album in
                                NavigationLink(value: EchoDestination.album(album)) {
                                    VStack(alignment: .leading, spacing: EchoSpace.xs) {
                                        AlbumCoverView(model: model, album: album)
                                            .aspectRatio(1, contentMode: .fit)
                                    .frame(maxWidth: .infinity)
                                        Text(album.title).font(.echoCardTitle).lineLimit(1)
                                            .foregroundStyle(.primary)
                                        Text(album.artist).font(.caption)
                                            .foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                .buttonStyle(.plain)
                                .contextMenu { AlbumMenuItems(model: model, album: album) }
                            }
                        }
                        .padding(EchoSpace.l)
                    }
                }
            case 2:
                if model.favoriteArtists.isEmpty {
                    EmptyState(icon: "music.mic", title: "还没有收藏歌手",
                               message: "在歌手页点星标收藏，服务器星标会同步过来")
                        .frame(maxHeight: .infinity)
                } else {
                    List(model.favoriteArtists) { artist in
                        NavigationLink(value: EchoDestination.artist(artist)) {
                            HStack(spacing: EchoSpace.m) {
                                ArtistCoverView(model: model, artist: artist,
                                                cornerRadius: 28)
                                    .frame(width: 56, height: 56)
                                Text(artist.name).lineLimit(1)
                                Spacer()
                                Image(systemName: "star.fill")
                                    .font(.caption).foregroundStyle(.yellow)
                            }
                            .frame(minHeight: 56)
                        }
                        .contextMenu { ArtistMenuItems(model: model, artist: artist) }
                    }
                    .listStyle(.plain)
                }
            default:
                if model.favorites.isEmpty {
                    EmptyState(icon: "star", title: "还没有喜欢的歌",
                               message: "长按一首歌点喜欢，服务器歌曲会同步星标")
                        .frame(maxHeight: .infinity)
                } else {
                    List {
                        Section {
                            HStack(spacing: EchoSpace.m) {
                                Button {
                                    Task {
                                        if let first = model.favorites.first {
                                            await model.play(first, in: model.favorites)
                                        }
                                    }
                                } label: {
                                    Label("播放全部", systemImage: "play.fill")
                                        .frame(maxWidth: .infinity, minHeight: 48)
                                        .detailGlass(in: Capsule())
                                }
                                Button {
                                    Task { await model.playShuffled(model.favorites) }
                                } label: {
                                    Label("随机播放", systemImage: "shuffle")
                                        .frame(maxWidth: .infinity, minHeight: 48)
                                        .detailGlass(in: Capsule())
                                }
                            }
                            .buttonStyle(.borderless)
                            .font(.body.weight(.semibold))
                            .listRowSeparator(.hidden)
                        }
                        ForEach(model.favorites) { track in
                            TrackRow(model: model, track: track,
                                     isCurrent: track.id == model.currentTrack?.id) {
                                Task { await model.play(track, in: model.favorites) }
                            }
                            .trackSwipeActions(model: model, track: track) {
                                addTarget = track
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    model.toggleFavorite(track)
                                } label: { Label("取消喜欢", systemImage: "star.slash") }
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
        }
        .navigationTitle("收藏")
        .navigationBarTitleDisplayMode(.large)
        .sheet(item: $addTarget) { track in
            AddToPlaylistSheet(model: model, tracks: [track])
        }
        .refreshable { await model.refreshLibrary() }
    }
}

struct DownloadsView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        let tracks = model.downloadedTracks
        return Group {
            if tracks.isEmpty {
                EmptyState(icon: "arrow.down.circle", title: "还没有下载",
                           message: "长按歌曲或专辑点下载，离线也能听")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    Section {
                        HStack(spacing: EchoSpace.m) {
                            Button {
                                Task {
                                    if let first = tracks.first {
                                        await model.play(first, in: tracks)
                                    }
                                }
                            } label: {
                                Label("播放全部", systemImage: "play.fill")
                                    .frame(maxWidth: .infinity, minHeight: 48)
                                    .detailGlass(in: Capsule())
                            }
                            Button {
                                Task { await model.playShuffled(tracks) }
                            } label: {
                                Label("随机播放", systemImage: "shuffle")
                                    .frame(maxWidth: .infinity, minHeight: 48)
                                    .detailGlass(in: Capsule())
                            }
                        }
                        .buttonStyle(.borderless)
                        .font(.body.weight(.semibold))
                        .listRowSeparator(.hidden)
                    } header: {
                        Text("\(tracks.count) 首 · 离线可听")
                    }
                    ForEach(tracks) { track in
                        TrackRow(model: model, track: track,
                                 isCurrent: track.id == model.currentTrack?.id) {
                            Task { await model.play(track, in: tracks) }
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                Task { await model.deleteLocal(track) }
                            } label: { Label("删除下载", systemImage: "trash") }
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("已下载")
        .navigationBarTitleDisplayMode(.large)
    }
}

// MARK: - 详情页共享组件（歌手/专辑/歌单照 Coda 详情页数值自写）
// 边距20/区块20、hero居中封面 min(宽*0.68,300) 圆角12、标题 title2 bold、
// 操作行 56 玻璃圆 + 黑白胶囊 + 56 玻璃圆、封面取色背景、宽屏>=760 分栏。

/// 点按高亮闪烁 + 按压缩放（详情页行/卡/按钮；enabled=false 时等同 plain）。
struct DetailPressButtonStyle: ButtonStyle {
    var enabled = true
    var scale: CGFloat = 0.97
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(enabled && configuration.isPressed ? scale : 1)
            .background(enabled && configuration.isPressed
                        ? Color.primary.opacity(0.08) : Color.clear)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

extension View {
    /// 玻璃面：新系统原生 glass，旧系统 ultraThinMaterial + 细描边。
    @ViewBuilder
    func detailGlass<S: Shape>(in shape: S) -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            glassEffect(.regular.interactive(), in: shape)
        } else {
            background(.ultraThinMaterial, in: shape)
                .overlay { shape.stroke(Color.primary.opacity(0.10), lineWidth: 1) }
        }
    }

    /// 工具栏里的胶囊：iOS 26 工具栏项自带一层液态玻璃，
    /// 再叠 detailGlass 就成双层（歌手页右上分享+更多真机）。
    /// 新系统只留系统那一层；旧系统工具栏无玻璃，自己补一层。
    @ViewBuilder
    func toolbarGlassCapsule() -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            self
        } else {
            padding(.horizontal, 16)
                .frame(height: 48)
                .detailGlass(in: Capsule())
        }
    }
}

/// hero 标题是否还可见（滚过后导航标题才出现）。
struct DetailTitleVisibilityKey: PreferenceKey {
    static var defaultValue = true
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value && nextValue()
    }
}

struct DetailSkeletonBlock: View {
    var cornerRadius: CGFloat = 4
    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Color.primary.opacity(0.10))
            .modifier(EchoPulse())
            .accessibilityHidden(true)
    }
}

/// 三钮操作行：左 56 玻璃圆（收藏星/下载）、中播放胶囊、右更多菜单。
struct DetailActionRow<More: View>: View {
    let leadingIcon: String
    var leadingIsStar = false
    let leadingLabel: String
    var leadingDisabled = false
    let onLeading: () -> Void
    var playDisabled = false
    let onPlay: () -> Void
    var onShuffle: (() -> Void)? = nil
    var horizontalPadding: CGFloat = 20
    @ViewBuilder var more: () -> More
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onLeading) {
                Image(systemName: leadingIcon)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(leadingIsStar ? Color.yellow : Color.primary)
                    .frame(width: 48, height: 48)
                    .detailGlass(in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(DetailPressButtonStyle())
            .disabled(leadingDisabled)
            .opacity(leadingDisabled ? 0.4 : 1)
            .accessibilityLabel(leadingLabel)

            Button(action: onPlay) {
                Label("播放", systemImage: "play.fill")
                    .font(.subheadline.weight(.semibold)).lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity).frame(minHeight: 50)
                    .foregroundStyle(Color.white)
                    .background(EchoTheme.accent.gradient, in: Capsule())
                    .shadow(color: EchoTheme.accent.opacity(0.35), radius: 12, y: 6)
                    .contentShape(Capsule())
            }
            .buttonStyle(DetailPressButtonStyle(scale: 0.98))
            .disabled(playDisabled)
            .opacity(playDisabled ? 0.4 : 1)
            .accessibilityLabel("播放")

            if let onShuffle {
                Button(action: onShuffle) {
                    Label("随机播放", systemImage: "shuffle")
                        .font(.subheadline.weight(.semibold)).lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity).frame(minHeight: 50)
                        .foregroundStyle(EchoTheme.accent)
                        .detailGlass(in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(DetailPressButtonStyle(scale: 0.98))
                .disabled(playDisabled)
                .opacity(playDisabled ? 0.4 : 1)
                .accessibilityLabel("随机播放")
            }

            more()
        }
        .padding(.horizontal, horizontalPadding)
        .frame(maxWidth: .infinity)
    }
}

/// 更多菜单的 56 玻璃圆标签。
struct DetailMoreLabel: View {
    var body: some View {
        Image(systemName: "ellipsis")
            .font(.title2.weight(.semibold))
            .foregroundStyle(.primary)
            .frame(width: 48, height: 48)
            .detailGlass(in: Circle())
            .contentShape(Circle())
    }
}

/// 歌手名艺术字（照参考图海报大字）：高窄粗黑、微斜、全大写、
/// 银色渐变带闪粉点。英文走 condensed，简繁同走粗黑拉高拉窄，
/// 短中文名再放大一档撑满版面。写真自带名字排版时不叠，
/// 由调用处 OCR 判定（nameInImage），这里只管叠的那份样式。
struct ArtistNameArtText: View {
    let name: String
    var size: CGFloat = 56

    private var displayName: String { name.uppercased() }
    private var hasCJK: Bool {
        name.unicodeScalars.contains { scalar in
            let value = Int(scalar.value)
            return (0x3400...0x9FFF).contains(value)
                || (0xF900...0xFAFF).contains(value)
        }
    }
    /// 短中文名（陈奕迅/周杰伦）放大撑版面，长名靠缩放适配。
    private var effectiveSize: CGFloat {
        hasCJK && displayName.count <= 4 ? size * 1.22 : size
    }
    private var artFont: Font {
        .system(size: effectiveSize, weight: .black)
            .italic()
    }

    private func styledText(_ style: some ShapeStyle) -> some View {
        Text(displayName)
            .font(artFont)
            .fontWidth(.condensed)
            .tracking(hasCJK ? 1 : -0.5)
            .foregroundStyle(style)
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .minimumScaleFactor(0.42)
            .allowsTightening(true)
    }

    /// 确定性伪随机（闪粉点位置固定，滚动重渲染不闪烁）。
    private static func glitterHash(_ index: Int, _ salt: Double) -> Double {
        let value = sin(Double(index + 1) * salt) * 43758.5453
        return value - floor(value)
    }

    var body: some View {
        styledText(LinearGradient(
            colors: [.white, Color(white: 0.86), Color(white: 0.96), Color(white: 0.76)],
            startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay {
                // 闪粉层：细银点只落在字形内（同款文字做遮罩）。
                Canvas { context, canvasSize in
                    for index in 0..<280 {
                        let x = Self.glitterHash(index, 12.9898)
                            * canvasSize.width
                        let y = Self.glitterHash(index, 78.233)
                            * canvasSize.height
                        let radius = 0.5
                            + Self.glitterHash(index, 37.719) * 1.3
                        let rect = CGRect(x: x - radius, y: y - radius,
                                          width: radius * 2,
                                          height: radius * 2)
                        context.fill(
                            Path(ellipseIn: rect),
                            with: .color(.white.opacity(
                                0.18 + Self.glitterHash(index, 17.171)
                                    * 0.55)))
                    }
                }
                .mask { styledText(Color.black) }
                .allowsHitTesting(false)
            }
            // 拉高 + 微斜，海报字形；中文再收窄一点。
            .scaleEffect(x: hasCJK ? 0.94 : 1, y: 1.1, anchor: .center)
            .transformEffect(CGAffineTransform(
                a: 1, b: 0, c: -0.05, d: 1, tx: 0, ty: 0))
            .shadow(color: .black.opacity(0.45), radius: 12, y: 4)
            .accessibilityLabel(name)
    }
}

/// 居中 hero：封面/标题/副标题/元数据/操作行，加载时同几何骨架。
struct DetailHero<Cover: View, Subtitle: View, Actions: View>: View {
    let title: String
    let metadata: String
    var coverSize: CGFloat
    var isLoading = false
    /// 歌手页宽屏侧栏标题走艺术字，专辑/歌单标题保持原样。
    var titleIsArtistName = false
    var topPadding: CGFloat = 20
    var titleTopPadding: CGFloat = 24
    var actionsTopPadding: CGFloat = 16
    @Environment(\.colorScheme) private var scheme
    @ViewBuilder var cover: () -> Cover
    @ViewBuilder var subtitle: () -> Subtitle
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        VStack(spacing: 0) {
                Group {
                    if isLoading {
                        DetailSkeletonBlock(cornerRadius: 12)
                    } else {
                        cover()
                    }
                }
                .frame(width: coverSize, height: coverSize)
                .shadow(color: EchoTheme.coverShadow(scheme), radius: 28, y: 16)
                .modifier(EchoHeroParallax())
                .accessibilityHidden(true)

            Group {
                if isLoading {
                    DetailSkeletonBlock().frame(width: min(coverSize, 220), height: 26)
                } else if titleIsArtistName {
                    ArtistNameArtText(name: title, size: 36)
                        .background {
                            GeometryReader { geometry in
                                Color.clear.preference(
                                    key: DetailTitleVisibilityKey.self,
                                    value: geometry.frame(
                                        in: .named("echoDetailScroll")).maxY > 8)
                            }
                        }
                } else {
                    Text(title)
                        .font(.system(.largeTitle, weight: .bold))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .background {
                            GeometryReader { geometry in
                                Color.clear.preference(
                                    key: DetailTitleVisibilityKey.self,
                                    value: geometry.frame(
                                        in: .named("echoDetailScroll")).maxY > 8)
                            }
                        }
                }
            }
            .padding(.top, titleTopPadding)
            .padding(.horizontal, 20)

            Group {
                if isLoading {
                    DetailSkeletonBlock().frame(width: 112, height: 20)
                } else {
                    subtitle()
                }
            }
            .padding(.top, 8)
            .padding(.horizontal, 20)

            Group {
                if isLoading {
                    DetailSkeletonBlock().frame(width: 180, height: 18)
                } else if !metadata.isEmpty {
                    Text(metadata)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                }
            }
            .padding(.top, 8)
            .padding(.horizontal, 20)

            Group {
                if isLoading {
                    HStack(spacing: 12) {
                        DetailSkeletonBlock(cornerRadius: 28)
                            .frame(width: 56, height: 56)
                        DetailSkeletonBlock(cornerRadius: 28)
                            .frame(minWidth: 116, maxWidth: .infinity)
                            .frame(height: 56)
                        DetailSkeletonBlock(cornerRadius: 28)
                            .frame(width: 56, height: 56)
                    }
                    .frame(maxWidth: 328)
                    .padding(.horizontal, 20)
                    .frame(maxWidth: .infinity)
                } else {
                    actions()
                }
            }
            .padding(.top, actionsTopPadding)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, topPadding)
        .animation(.easeInOut(duration: 0.35), value: isLoading)
    }
}

/// 页内搜索胶囊：高44、放大镜、清空钮。
struct DetailSearchBar: View {
    @Binding var text: String
    var placeholder: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.title3)
                .foregroundStyle(.secondary)
            TextField(placeholder, text: $text)
                .focused($focused)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空搜索")
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 44)
        .detailGlass(in: Capsule())
    }
}

/// 已有内容刷新失败的顶部横幅（重试）。
struct DetailRefreshBanner: View {
    let message: String
    let retry: () -> Void
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message).font(.footnote).lineLimit(2)
            Spacer(minLength: 8)
            Button("重试", action: retry)
                .font(.footnote.weight(.semibold))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .background(.ultraThinMaterial,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }
}

/// 区块标题：chevron 贴标题，整行可点进全集。
struct DetailSectionHeader<Destination: View>: View {
    let title: String
    var showsChevron = true
    @ViewBuilder var destination: () -> Destination

    var body: some View {
        Group {
            if showsChevron {
                NavigationLink {
                    destination()
                } label: {
                    label
                }
                .buttonStyle(DetailPressButtonStyle())
            } else {
                label
            }
        }
        .padding(.horizontal, 20)
    }

    private var label: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(.title2, weight: .bold))
                .foregroundStyle(.primary).lineLimit(1)
            if showsChevron {
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(EchoTheme.accent)
                    .frame(width: 22, height: 22)
                    .background(EchoTheme.accent.opacity(0.12), in: Circle())
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

/// 专辑横滑货架：卡178 圆角22 间距16，标题可点全集网格。
struct DetailAlbumShelf: View {
    @ObservedObject var model: AppModel
    let title: String
    let albums: [Album]
    var showsChevron = true

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            DetailSectionHeader(title: title, showsChevron: showsChevron) {
                AlbumsListView(model: model, albums: albums, title: title)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(albums) { album in
                        AlbumCard(model: model, album: album, side: 160,
                                  subtitle: album.year.map(String.init) ?? album.artist,
                                  cornerRadius: 10, detailStyle: true)
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }
}

/// 详情页骨架行（64高/封面48圆角6，与真行同几何）。
struct DetailSkeletonRows: View {
    var count = 5
    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<count, id: \.self) { _ in
                HStack(spacing: 12) {
                    DetailSkeletonBlock(cornerRadius: 6)
                        .frame(width: 48, height: 48)
                    VStack(alignment: .leading, spacing: 6) {
                        DetailSkeletonBlock().frame(width: 180, height: 14)
                        DetailSkeletonBlock().frame(width: 120, height: 12)
                    }
                    Spacer()
                }
                .frame(height: 64)
            }
        }
        .padding(.horizontal, 20)
        .accessibilityHidden(true)
    }
}

func detailMatches(_ track: Track, filter: String) -> Bool {
    // 与全局搜索同一套规则：简繁/大小写/重音/全半角折叠、多词可跨字段、不要求词序。
    let query = EchoSearchQuery(filter)
    guard !query.isEmpty else { return true }
    return query.matchesAllFields([track.title, track.artist, track.album ?? ""])
}

func detailDurationText(_ seconds: Int) -> String? {
    guard seconds > 0 else { return nil }
    if seconds >= 3600 {
        return "\(seconds / 3600) 小时 \((seconds % 3600) / 60) 分钟"
    }
    return "\(max(1, (seconds + 30) / 60)) 分钟"
}

/// 宽屏左栏宽：32% 夹 312-384，且不挤死右列表。
func detailSidebarWidth(totalWidth: CGFloat) -> CGFloat {
    let preferred = min(384, max(312, (totalWidth * 0.32).rounded()))
    return min(preferred, max(280, (totalWidth * 0.45).rounded()))
}

// MARK: - 封面取色背景（缩160平均色 + 模糊叠加 + 渐变 + 明暗翻转，带缓存）

struct DetailPalette {
    let color: Color
    let isDark: Bool
    let blurred: CGImage?
}

private final class DetailPaletteBox: NSObject {
    let palette: DetailPalette
    init(_ palette: DetailPalette) { self.palette = palette }
}

enum DetailArtworkPalette {
    private static let cache: NSCache<NSString, DetailPaletteBox> = {
        let cache = NSCache<NSString, DetailPaletteBox>()
        cache.countLimit = 80
        return cache
    }()
    #if canImport(CoreImage)
    private static let context = CIContext(options: [.cacheIntermediates: false])
    #endif

    static func palette(for data: Data) -> DetailPalette? {
        let key = "\(data.count):\(data.hashValue)" as NSString
        if let cached = cache.object(forKey: key) { return cached.palette }
        guard let palette = compute(data) else { return nil }
        cache.setObject(DetailPaletteBox(palette), forKey: key)
        return palette
    }

    private static func compute(_ data: Data) -> DetailPalette? {
        #if canImport(UIKit) && canImport(CoreImage)
        guard let cgImage = UIImage(data: data)?.cgImage else { return nil }
        var image = CIImage(cgImage: cgImage)
        let dimension = max(image.extent.width, image.extent.height)
        if dimension > 160, let scale = CIFilter(name: "CILanczosScaleTransform") {
            scale.setValue(image, forKey: kCIInputImageKey)
            scale.setValue(160 / dimension, forKey: kCIInputScaleKey)
            scale.setValue(1.0, forKey: kCIInputAspectRatioKey)
            image = scale.outputImage ?? image
        }
        guard let average = CIFilter(name: "CIAreaAverage") else { return nil }
        average.setValue(image, forKey: kCIInputImageKey)
        average.setValue(CIVector(cgRect: image.extent), forKey: kCIInputExtentKey)
        guard let averageImage = average.outputImage,
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(averageImage, toBitmap: &pixel, rowBytes: 4,
                       bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .RGBA8, colorSpace: colorSpace)
        let red = Double(pixel[0]) / 255
        let green = Double(pixel[1]) / 255
        let blue = Double(pixel[2]) / 255
        let isDark = red * 0.2126 + green * 0.7152 + blue * 0.0722 < 0.52
        let weight = isDark ? 0.38 : 0.30
        let neutral = isDark ? 0.055 * 0.62 : 0.94 * 0.70
        var blurred: CGImage?
        if let blur = CIFilter(name: "CIGaussianBlur") {
            blur.setValue(image.clampedToExtent(), forKey: kCIInputImageKey)
            blur.setValue(18.0, forKey: kCIInputRadiusKey)
            if let output = blur.outputImage {
                blurred = context.createCGImage(
                    output.cropped(to: image.extent.integral),
                    from: image.extent.integral, format: .RGBA8,
                    colorSpace: colorSpace)
            }
        }
        return DetailPalette(
            color: Color(.sRGB, red: red * weight + neutral,
                         green: green * weight + neutral,
                         blue: blue * weight + neutral, opacity: 1),
            isDark: isDark, blurred: blurred)
        #else
        return nil
        #endif
    }
}

struct DetailArtworkBackground: ViewModifier {
    let coverData: Data?
    let enabled: Bool
    @Environment(\.colorScheme) private var systemScheme
    @State private var palette: DetailPalette?
    @State private var appliedScheme: ColorScheme?

    private var fallback: Color {
        let value = systemScheme == .dark ? 0.16 : 0.88
        return Color(.sRGB, red: value, green: value, blue: value, opacity: 1)
    }
    private var effectiveScheme: ColorScheme {
        enabled ? (appliedScheme ?? systemScheme) : systemScheme
    }

    func body(content: Content) -> some View {
        content
            .background {
                if enabled {
                    GeometryReader { geometry in
                        ZStack {
                            fallback
                            if let palette {
                                palette.color
                                if let blurred = palette.blurred {
                                    Image(decorative: blurred, scale: 1)
                                        .resizable().scaledToFill()
                                        .frame(width: geometry.size.width,
                                               height: geometry.size.height)
                                        .opacity(0.22)
                                }
                                LinearGradient(
                                    colors: palette.isDark
                                        ? [.black.opacity(0.08), .black.opacity(0.24),
                                           .black.opacity(0.40)]
                                        : [.white.opacity(0.06), .white.opacity(0.16),
                                           .white.opacity(0.30)],
                                    startPoint: .top, endPoint: .bottom)
                            }
                        }
                        .frame(width: geometry.size.width,
                               height: geometry.size.height)
                        .clipped()
                    }
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
                } else {
                    #if canImport(UIKit)
                    Color(uiColor: .systemBackground).ignoresSafeArea()
                    #else
                    (systemScheme == .dark ? Color.black : Color.white)
                        .ignoresSafeArea()
                    #endif
                }
            }
            .environment(\.colorScheme, effectiveScheme)
            .toolbarColorScheme(effectiveScheme, for: .navigationBar, .tabBar)
            .task(id: "\(coverData?.count ?? 0):\(coverData?.hashValue ?? 0):\(enabled)") {
                guard enabled, let coverData else { return }
                let loaded = await Task.detached(priority: .utility) {
                    DetailArtworkPalette.palette(for: coverData)
                }.value
                guard !Task.isCancelled, let loaded else { return }
                withAnimation(.easeInOut(duration: 0.45)) { palette = loaded }
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    appliedScheme = loaded.isDark ? .dark : .light
                }
            }
    }
}

extension View {
    func detailArtworkBackground(coverData: Data?, enabled: Bool) -> some View {
        modifier(DetailArtworkBackground(coverData: coverData, enabled: enabled))
    }
}

extension Color {
    /// amp-api artwork 颜色 hex（rrggbb）转 Color。
    init?(echoHex hex: String) {
        let cleaned = hex.trimmingCharacters(
            in: CharacterSet(charactersIn: "# "))
        guard cleaned.count == 6,
              let value = UInt64(cleaned, radix: 16) else { return nil }
        self.init(red: Double((value >> 16) & 0xff) / 255,
                  green: Double((value >> 8) & 0xff) / 255,
                  blue: Double(value & 0xff) / 255)
    }
}

// MARK: - 歌手页（居中 hero / 热门单曲横滑货架 / 专辑 / EP与单曲）

struct ArtistDetailView: View {
    @ObservedObject var model: AppModel
    let artist: Artist
    @State private var albums: [Album] = []
    @State private var topTracks: [Track] = []
    @State private var biography: String?
    @State private var biographyLoaded = false
    @State private var loading = true
    @State private var loadFailed = false
    @State private var showInfo = false
    @State private var coverData: Data?
    @State private var heroTitleVisible = true
    @State private var lastLoadedAt: Date?
    @State private var editorial: AppleCatalogService.ArtistEditorial?
    @State private var editorialImage: Data?
    @State private var editorialTint: Color?
    @State private var nameInImage = false

    /// EP 与单曲：曲目数 <=6 的专辑归 EP 与单曲架，其余专辑架。
    /// 服务器没给曲目数时全部进专辑架，不猜。
    private var fullAlbums: [Album] {
        albums.filter { ($0.songCount ?? 7) > 6 }
    }
    private var epsAndSingles: [Album] {
        albums.filter { ($0.songCount ?? 7) <= 6 }
    }
    private var hasContent: Bool { !albums.isEmpty || !topTracks.isEmpty }
    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 760
            Group {
                if wide {
                    HStack(alignment: .top, spacing: 0) {
                        sidebar(width: detailSidebarWidth(totalWidth: geometry.size.width),
                                height: geometry.size.height)
                        ScrollView {
                            sections(pageWidth: geometry.size.width
                                     - detailSidebarWidth(totalWidth: geometry.size.width))
                                .padding(.top, 20)
                        }
                        .frame(maxWidth: .infinity)
                    }
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            artistHeader(pageWidth: geometry.size.width)
                            sections(pageWidth: geometry.size.width)
                        }
                    }
                    .ignoresSafeArea(edges: .top)
                }
            }
            .coordinateSpace(name: "echoDetailScroll")
            .navigationTitle(wide || !heroTitleVisible ? artist.name : "")
            // 背景跟歌手写真取色走（底色+采样色渐变），不固定黑。
            .background(artistPageBackground.ignoresSafeArea())
            .environment(\.colorScheme, .dark)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar, .tabBar)
            .toolbar {
                if !wide {
                    ToolbarItem(placement: .topBarTrailing) {
                        HStack(spacing: 18) {
                            ShareLink(item: "\(artist.name)\n来自 EchoNest") {
                                Image(systemName: "square.and.arrow.up")
                                    .font(.system(size: 19, weight: .medium))
                            }
                            .accessibilityLabel("分享")
                            Menu {
                                Button { showInfo = true } label: {
                                    Label("歌手信息",
                                          systemImage: "info.circle")
                                }
                                if artist.sourceID != model.localSource.id {
                                    Button {
                                        model.downloadAll(topTracks)
                                        echoHaptic()
                                    } label: {
                                        Label("下载热门",
                                              systemImage: "arrow.down.circle")
                                    }
                                    .disabled(topTracks.isEmpty)
                                }
                                Button {
                                    echoHaptic()
                                    Task { await model.playShuffled(topTracks) }
                                } label: {
                                    Label("随机播放", systemImage: "shuffle")
                                }
                                .disabled(topTracks.isEmpty)
                            } label: {
                                Image(systemName: "ellipsis")
                                    .font(.system(size: 19, weight: .semibold))
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityLabel("更多操作")
                        }
                        .foregroundStyle(.white)
                        .toolbarGlassCapsule()
                    }
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .onPreferenceChange(DetailTitleVisibilityKey.self) { heroTitleVisible = $0 }
        .safeAreaInset(edge: .top) {
            if loadFailed && hasContent {
                DetailRefreshBanner(
                    message: model.errorMessage ?? "刷新失败，显示的是上次内容") {
                    Task { await load(force: true) }
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.35), value: loading)
        .refreshable { await load(force: true) }
        .task { await load(force: false) }
        .task(id: artist.id) { coverData = await model.coverData(for: artist) }
        .task(id: "editorial:\(artist.id)") {
            // 歌手写真（amp-api editorial artwork），不是专辑封面。
            editorial = await AppleCatalogService.shared.artistEditorial(
                name: artist.name, sourceArtistID: artist.sourceArtistID)
            if let url = editorial?.imageURL,
               let (data, _) = try? await URLSession.shared.data(from: url) {
                editorialImage = data
                editorialTint = Self.dominantColor(data)
                // 写真自带名字排版才不叠名字；OCR 没认出/拿不准
                // 就叠（陈奕迅写真没名字，build56 名字没了就是这因）。
                nameInImage = await Self.imageContainsArtistName(
                    data, name: artist.name)
            }
        }
        .sheet(isPresented: $showInfo) { infoSheet }
    }

    /// 写真取色：采样主色优先，amp-api bgColor 兜底，
    /// 压暗保白字可读，色相跟写真走。
    private var artistPageBaseColor: Color {
        if let editorialTint { return editorialTint }
        if let hex = editorial?.backgroundColorHex,
           let color = Color(echoHex: hex) { return color }
        return .black
    }
    private var artistPageBackground: LinearGradient {
        LinearGradient(
            colors: [artistPageBaseColor.opacity(0.85),
                     artistPageBaseColor.opacity(0.55),
                     Color.black.opacity(0.92)],
            startPoint: .top, endPoint: .bottom)
    }

    /// 采样写真主色（缩到 24x24 取平均，压暗到深色区间）。
    private static func dominantColor(_ data: Data) -> Color? {
        #if canImport(UIKit)
        guard let image = UIImage(data: data),
              let cg = image.cgImage else { return nil }
        let width = 24, height = 24
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(
            data: &pixels, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        var r = 0.0, g = 0.0, b = 0.0, count = 0.0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            r += Double(pixels[index]); g += Double(pixels[index + 1])
            b += Double(pixels[index + 2]); count += 1
        }
        guard count > 0 else { return nil }
        // 压暗：最亮通道不超过 0.45，保白字对比。
        let scale = 0.45 / max(r / count / 255, g / count / 255,
                               b / count / 255, 0.45)
        return Color(red: r / count / 255 * scale,
                     green: g / count / 255 * scale,
                     blue: b / count / 255 * scale)
        #else
        return nil
        #endif
    }

    /// OCR 认写真里的歌手名（简繁/大小写归一后包含才算自带排版）。
    private static func imageContainsArtistName(
        _ data: Data, name: String
    ) async -> Bool {
        #if canImport(Vision) && canImport(UIKit)
        guard let image = UIImage(data: data),
              let cg = image.cgImage else { return false }
        let recognized: [String] = await Task.detached(
            priority: .userInitiated
        ) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
            request.usesLanguageCorrection = false
            let handler = VNImageRequestHandler(cgImage: cg, options: [:])
            try? handler.perform([request])
            return (request.results ?? [])
                .compactMap { $0.topCandidates(1).first?.string }
        }.value
        let needle = OnlineMetadataService.normalizedForMatching(name)
            .replacingOccurrences(of: " ", with: "")
        guard !needle.isEmpty else { return false }
        return recognized.contains {
            OnlineMetadataService.normalizedForMatching($0)
                .replacingOccurrences(of: " ", with: "")
                .contains(needle)
        }
        #else
        return false
        #endif
    }

    private func sidebar(width: CGFloat, height: CGFloat) -> some View {
        let inner = width - 36
        let cover = max(112, min(280, (inner * 0.86).rounded(), height - 240))
        return VStack(spacing: 0) {
            Spacer(minLength: 12)
            hero(coverSize: cover, sidebar: true)
            Spacer(minLength: 12)
        }
        .padding(.leading, 20)
        .padding(.trailing, 16)
        .frame(width: width)
        .frame(maxHeight: .infinity)
    }


    /// Apple Music 歌手页头（照参考图）：全屏大图、名字居中、
    /// 大圆形播放键、左右 i 与星标。
    private func artistHeader(pageWidth: CGFloat) -> some View {
        // 参考图大图顶到状态栏、约占屏高六成。
        let height = min(max(pageWidth * 1.42, 520), 640)
        return ZStack(alignment: .bottom) {
            #if canImport(UIKit)
            if let editorialImage, let uiImage = UIImage(data: editorialImage) {
                // 写真原图自带名字大字排版，顶对齐铺满不裁排版。
                Image(uiImage: uiImage).resizable().scaledToFill()
                    .frame(width: pageWidth, height: height, alignment: .top)
                    .clipped()
            } else if loading && !hasContent {
                DetailSkeletonBlock(cornerRadius: 0)
            } else {
                ArtistCoverView(model: model, artist: artist, cornerRadius: 0)
            }
            #else
            if loading && !hasContent {
                DetailSkeletonBlock(cornerRadius: 0)
            } else {
                ArtistCoverView(model: model, artist: artist, cornerRadius: 0)
            }
            #endif
            LinearGradient(
                colors: [.clear,
                         (editorialTint ?? .black).opacity(0.35),
                         artistPageBaseColor.opacity(0.92)],
                startPoint: .center, endPoint: .bottom)
            VStack(spacing: 10) {
                // 只有 OCR 确认写真自带名字排版才不叠；
                // 没自带/拿不准必须叠名字。
                if !nameInImage {
                    ArtistNameArtText(name: artist.name, size: 56)
                        .shadow(color: .black.opacity(0.45), radius: 10, y: 3)
                }
                Color.clear.frame(height: 1)
                    .background {
                        GeometryReader { geometry in
                            Color.clear.preference(
                                key: DetailTitleVisibilityKey.self,
                                value: geometry.frame(
                                    in: .named("echoDetailScroll")).maxY > 8)
                        }
                    }
                HStack(spacing: 28) {
                    Button { showInfo = true } label: {
                        Image(systemName: "info.circle")
                            .font(.system(size: 26))
                            .frame(width: 48, height: 48)
                            .background(.white.opacity(0.18), in: Circle())
                    }
                    .accessibilityLabel("歌手信息")
                    Button {
                        echoHaptic()
                        Task {
                            if let first = topTracks.first {
                                await model.play(first, in: topTracks)
                            }
                        }
                    } label: {
                        Image(systemName: "play.fill")
                            .font(.system(size: 34, weight: .bold))
                            .foregroundStyle(.black)
                            .frame(width: 84, height: 84)
                            .background(.white, in: Circle())
                            .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
                    }
                    .disabled(topTracks.isEmpty)
                    .accessibilityLabel("播放热门单曲")
                    Button {
                        echoHaptic(); model.toggleFavorite(artist: artist)
                    } label: {
                        Image(systemName: model.isFavorite(artist: artist)
                              ? "star.fill" : "star")
                            .font(.system(size: 24))
                            .frame(width: 48, height: 48)
                            .background(.white.opacity(0.18), in: Circle())
                    }
                    .accessibilityLabel(model.isFavorite(artist: artist)
                                        ? "取消收藏歌手" : "收藏歌手")
                }
                .foregroundStyle(.white)
                .buttonStyle(.plain)
                .padding(.top, 6)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 30)
            .frame(maxWidth: .infinity)
        }
        .frame(width: pageWidth, height: height)
        .clipped()
        .accessibilityElement(children: .contain)
    }

    private func artistActions(horizontalPadding: CGFloat) -> some View {
        DetailActionRow(
            leadingIcon: model.isFavorite(artist: artist) ? "star.fill" : "star",
            leadingIsStar: model.isFavorite(artist: artist),
            leadingLabel: model.isFavorite(artist: artist)
                ? "取消收藏歌手" : "收藏歌手",
            onLeading: { echoHaptic(); model.toggleFavorite(artist: artist) },
            playDisabled: topTracks.isEmpty,
            onPlay: {
                echoHaptic()
                Task {
                    if let first = topTracks.first {
                        await model.play(first, in: topTracks)
                    }
                }
            },
            onShuffle: {
                echoHaptic()
                Task { await model.playShuffled(topTracks) }
            },
            horizontalPadding: horizontalPadding) {
            Menu {
                Button { showInfo = true } label: {
                    Label("歌手信息", systemImage: "info.circle")
                }
                if artist.sourceID != model.localSource.id {
                    Button { model.downloadAll(topTracks); echoHaptic() } label: {
                        Label("下载热门", systemImage: "arrow.down.circle")
                    }
                    .disabled(topTracks.isEmpty)
                }
                ShareLink(item: "\(artist.name)\n来自 EchoNest") {
                    Label("分享", systemImage: "square.and.arrow.up")
                }
            } label: { DetailMoreLabel() }
            .buttonStyle(.plain)
            .accessibilityLabel("更多操作")
        }
    }

    private func hero(coverSize: CGFloat, sidebar: Bool) -> some View {
        DetailHero(title: artist.name, metadata: "", coverSize: coverSize,
                   isLoading: loading && !hasContent,
                   titleIsArtistName: true,
                   topPadding: sidebar ? 0 : 20,
                   titleTopPadding: sidebar ? 16 : 24,
                   actionsTopPadding: sidebar ? 24 : 16) {
            ArtistCoverView(model: model, artist: artist, cornerRadius: 12)
        } subtitle: {
            Text("歌手").font(.subheadline).lineLimit(1)
        } actions: {
            artistActions(horizontalPadding: sidebar ? 0 : 20)
        }
    }

    @ViewBuilder
    private func sections(pageWidth: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            if loading && !hasContent {
                DetailSkeletonBlock().frame(width: 100, height: 26)
                    .padding(.horizontal, 20)
                DetailSkeletonRows(count: 5)
            } else if loadFailed && !hasContent {
                EmptyState(icon: "exclamationmark.triangle", title: "加载失败",
                           message: model.errorMessage ?? "服务器没有返回这个歌手的内容",
                           actionTitle: "重试") { Task { await load(force: true) } }
                    .frame(maxWidth: .infinity)
            } else {
                if let latest = editorial?.latest {
                    latestReleaseCard(latest)
                } else if let latest = albums.sorted(by: {
                    ($0.year ?? 0) > ($1.year ?? 0)
                }).first, latest.year != nil {
                    latestRelease(latest)
                }
                // 推荐专辑深色卡（与最新发行同一张就不重复）。
                if let featured = editorial?.featured,
                   featured.albumID != editorial?.latest?.albumID {
                    featuredAlbumCard(featured)
                }
                if !topTracks.isEmpty {
                    topSongsList
                }
                if !fullAlbums.isEmpty {
                    DetailAlbumShelf(model: model, title: "专辑", albums: fullAlbums)
                }
                if !epsAndSingles.isEmpty {
                    DetailAlbumShelf(model: model, title: "EP 与单曲",
                                     albums: epsAndSingles)
                }
                if let biography, !biography.isEmpty {
                    aboutSection(biography)
                }
                if !hasContent && !loading {
                    EmptyState(icon: "opticaldisc", title: "没有专辑",
                               message: "这个歌手暂时没有专辑信息")
                        .frame(maxWidth: .infinity)
                }
            }
            Color.clear.frame(height: model.currentTrack == nil
                              ? 20 : EchoSpace.miniPlayerBottomMargin)
        }
        .transition(.opacity)
    }

    /// 最新发行：参考图深色大卡（小封面+日期+标题+首数+加号），
    /// 数据优先 amp-api latest-release，本地专辑兜底。
    private func latestReleaseCard(
        _ latest: AppleCatalogService.ArtistEditorial.LatestRelease
    ) -> some View {
        let album = albums.first {
            $0.sourceAlbumID.contains(latest.albumID)
        } ?? Album(sourceID: artist.sourceID,
                   sourceAlbumID: "catalog:\(latest.albumID)",
                   title: latest.title, artist: artist.name,
                   year: latest.releaseDate.flatMap { Int($0.prefix(4)) },
                   coverArtID: latest.artworkURL?.absoluteString,
                   songCount: latest.songCount)
        return VStack(alignment: .leading, spacing: 12) {
            DetailSectionHeader(title: "最新发行", showsChevron: false) {
                EmptyView()
            }
            HStack(spacing: 16) {
                NavigationLink(value: EchoDestination.album(album)) {
                    HStack(spacing: 16) {
                        AlbumCoverView(model: model, album: album,
                                       cornerRadius: 10)
                            .frame(width: 112, height: 112)
                        VStack(alignment: .leading, spacing: 4) {
                            if let date = latest.releaseDate {
                                Text(Self.releaseDateText(date))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            Text(latest.title).font(.headline)
                                .foregroundStyle(.primary).lineLimit(2)
                                .multilineTextAlignment(.leading)
                            if let count = latest.songCount {
                                Text("\(count) 首歌曲")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(DetailPressButtonStyle())
                Button {
                    echoHaptic(); model.toggleFavorite(album: album)
                } label: {
                    Image(systemName: model.isFavorite(album: album)
                          ? "checkmark" : "plus")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(.white.opacity(0.16), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.isFavorite(album: album)
                                    ? "取消收藏专辑" : "收藏专辑")
            }
            .padding(16)
            .background(Color.white.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 20,
                                             style: .continuous))
            .padding(.horizontal, 20)
        }
    }

    /// 推荐专辑：深色卡，小字「推荐专辑」+ 标题 + 简介 + 加号，
    /// 数据 amp-api featured-albums（简介 editorialNotes）。
    private func featuredAlbumCard(
        _ featured: AppleCatalogService.ArtistEditorial.LatestRelease
    ) -> some View {
        let album = albums.first {
            $0.sourceAlbumID.contains(featured.albumID)
        } ?? Album(sourceID: artist.sourceID,
                   sourceAlbumID: "catalog:\(featured.albumID)",
                   title: featured.title, artist: artist.name,
                   year: featured.releaseDate.flatMap { Int($0.prefix(4)) },
                   coverArtID: featured.artworkURL?.absoluteString,
                   songCount: featured.songCount)
        return HStack(spacing: 16) {
            NavigationLink(value: EchoDestination.album(album)) {
                HStack(spacing: 16) {
                    AlbumCoverView(model: model, album: album,
                                   cornerRadius: 10)
                        .frame(width: 112, height: 112)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("推荐专辑")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(featured.title).font(.headline)
                            .foregroundStyle(.primary).lineLimit(2)
                            .multilineTextAlignment(.leading)
                        if let notes = featured.notes, !notes.isEmpty {
                            Text(notes).font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                                .multilineTextAlignment(.leading)
                        } else if let date = featured.releaseDate {
                            Text(Self.releaseDateText(date))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(DetailPressButtonStyle())
            Button {
                echoHaptic(); model.toggleFavorite(album: album)
            } label: {
                Image(systemName: model.isFavorite(album: album)
                      ? "checkmark" : "plus")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(.white.opacity(0.16), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(model.isFavorite(album: album)
                                ? "取消收藏专辑" : "收藏专辑")
        }
        .padding(16)
        .background(Color.white.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 20,
                                         style: .continuous))
        .padding(.horizontal, 20)
    }

    private static func releaseDateText(_ raw: String) -> String {
        let parts = raw.prefix(10).split(separator: "-")
        guard parts.count == 3, let year = Int(parts[0]),
              let month = Int(parts[1]), let day = Int(parts[2])
        else { return String(raw.prefix(4)) }
        return "\(year)年\(month)月\(day)日"
    }

    private func latestRelease(_ album: Album) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            DetailSectionHeader(title: "最新发行", showsChevron: false) {
                EmptyView()
            }
            HStack(spacing: 16) {
                NavigationLink(value: EchoDestination.album(album)) {
                    HStack(spacing: 16) {
                        AlbumCoverView(model: model, album: album,
                                       cornerRadius: 10)
                            .frame(width: 112, height: 112)
                        VStack(alignment: .leading, spacing: 4) {
                            if let year = album.year {
                                Text(String(year)).font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            Text(album.title).font(.headline)
                                .foregroundStyle(.primary).lineLimit(2)
                                .multilineTextAlignment(.leading)
                            if let count = album.songCount {
                                Text("\(count) 首歌曲")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text((album.songCount ?? 7) <= 6
                                     ? "EP / 单曲" : "专辑")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(DetailPressButtonStyle())
                Button {
                    echoHaptic(); model.toggleFavorite(album: album)
                } label: {
                    Image(systemName: model.isFavorite(album: album)
                          ? "checkmark" : "plus")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(.white.opacity(0.16), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.isFavorite(album: album)
                                    ? "取消收藏专辑" : "收藏专辑")
            }
            .padding(16)
            .background(Color.white.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 20,
                                             style: .continuous))
            .padding(.horizontal, 20)
        }
    }

    /// 热门单曲：Apple Music 式列表前 5 首，标题进全部。
    private var topSongsList: some View {
        VStack(alignment: .leading, spacing: 8) {
            DetailSectionHeader(title: "歌曲排行") {
                ArtistTopSongsView(model: model, artist: artist)
            }
            VStack(spacing: 0) {
                ForEach(Array(topTracks.prefix(5).enumerated()),
                        id: \.element.id) { index, track in
                    TrackRow(model: model, track: track,
                             isCurrent: track.id == model.currentTrack?.id,
                             secondaryOverride: [track.album,
                                                 track.year.map {
                                                     "\($0)年" }]
                                .compactMap { $0 }
                                .joined(separator: " · "),
                             detailStyle: true) {
                        Task { await model.play(track, in: topTracks) }
                    }
                    if index < min(5, topTracks.count) - 1 {
                        Divider().padding(.leading, 60)
                    }
                }
            }
            .padding(.horizontal, 20)
        }
    }

    private func aboutSection(_ biography: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            DetailSectionHeader(title: "关于", showsChevron: false) {
                EmptyView()
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(biography).font(.body).lineLimit(4)
                Button("查看全部") { showInfo = true }
                    .font(.subheadline.weight(.semibold))
                    .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .padding(.horizontal, 20)
        }
    }

    private var infoSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: EchoSpace.l) {
                    ArtistCoverView(model: model, artist: artist)
                        .frame(width: 120, height: 120)
                    Text(artist.name).font(.echoDetailTitle)
                    if let biography, !biography.isEmpty {
                        Text(biography).font(.body).foregroundStyle(.primary)
                        .textSelection(.enabled)
                    } else if !biographyLoaded {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("正在加载简介…").foregroundStyle(.secondary)
                        }
                    } else {
                        Text("暂无这个歌手的简介。")
                            .foregroundStyle(.secondary)
                    }
                    if let count = artist.albumCount {
                        Text("\(count) 张专辑").font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(EchoSpace.l)
            }
            .navigationTitle("歌手信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showInfo = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    /// 刷新缓存门 5 分钟：refreshable 强制，其余命中缓存不重拉。
    private func load(force: Bool) async {
        if !force, hasContent, let lastLoadedAt,
           Date().timeIntervalSince(lastLoadedAt) < 300 {
            loading = false
            return
        }
        loading = true
        async let biographyTask = model.artistBiography(artist)
        let newAlbums = await model.artistAlbums(artist)
        let newTop = await model.artistTopTracks(artist, albums: newAlbums)
        let newBiography = await biographyTask
        let failed = newAlbums.isEmpty && newTop.isEmpty
            && model.errorMessage != nil
        if !(failed && hasContent) {
            albums = newAlbums
            topTracks = newTop
        }
        biography = newBiography ?? biography
        biographyLoaded = true
        loadFailed = failed
        if !failed { lastLoadedAt = Date() }
        loading = false
    }
}

struct ArtistTopSongsView: View {
    @ObservedObject var model: AppModel
    let artist: Artist
    @State private var tracks: [Track] = []
    @State private var loading = true
    var body: some View {
        List {
            ForEach(tracks) { track in
                TrackRow(model: model, track: track,
                         isCurrent: track.id == model.currentTrack?.id,
                         secondaryOverride: track.album ?? artist.name,
                         detailStyle: true) {
                    Task { await model.play(track, in: tracks) }
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                .alignmentGuide(.listRowSeparatorLeading) { _ in 80 }
            }
        }
        .listStyle(.plain)
        .navigationTitle("热门单曲")
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if loading { ProgressView() }
            else if tracks.isEmpty {
                EmptyState(icon: "music.note", title: "没有热门单曲",
                           message: "服务器没有返回这个歌手的歌曲")
            }
        }
        .task {
            let albums = await model.artistAlbums(artist)
            tracks = await model.artistTopTracks(artist, albums: albums)
            loading = false
        }
    }
}

// MARK: - 专辑页（搜索胶囊 / 居中 hero / 三钮 / 曲号行 / 其他专辑）

struct AlbumDetailView: View {
    @ObservedObject var model: AppModel
    let album: Album
    @Environment(\.echoNavigate) private var navigate
    @State private var tracks: [Track] = []
    @State private var loading = true
    @State private var loadFailed = false
    @State private var moreAlbums: [Album] = []
    @State private var addTarget: Track?
    @State private var filter = ""
    @State private var resolvedArtist: Artist?
    @State private var coverData: Data?
    @State private var heroTitleVisible = true
    @State private var lastLoadedAt: Date?

    private var filtered: [Track] {
        tracks.filter { detailMatches($0, filter: filter) }
    }
    private var totalDuration: Int {
        tracks.compactMap(\.durationSeconds).reduce(0, +)
    }
    private var genre: String? { tracks.compactMap(\.genre).first }
    private var metadata: String {
        var parts: [String] = []
        if let genre { parts.append(genre) }
        if let year = album.year { parts.append(String(year)) }
        if parts.isEmpty {
            let count = tracks.isEmpty ? album.songCount : tracks.count
            if let count, count > 0 { parts.append("\(count) 首") }
            if let duration = detailDurationText(totalDuration) {
                parts.append(duration)
            }
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 760
            Group {
                if wide {
                    HStack(alignment: .top, spacing: 0) {
                        sidebar(width: detailSidebarWidth(totalWidth: geometry.size.width),
                                height: geometry.size.height)
                        trackList(includeHeader: false, pageWidth: geometry.size.width)
                    }
                } else {
                    trackList(includeHeader: true, pageWidth: geometry.size.width)
                }
            }
            .coordinateSpace(name: "echoDetailScroll")
            .navigationTitle(wide || !heroTitleVisible ? album.title : "")
            .detailArtworkBackground(coverData: coverData, enabled: !wide)
        }
        .navigationBarTitleDisplayMode(.inline)
        .onPreferenceChange(DetailTitleVisibilityKey.self) { heroTitleVisible = $0 }
        .toolbar {
            if loadFailed {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { Task { await load(force: true) } } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("重试")
                }
            }
        }
        .safeAreaInset(edge: .top) {
            if loadFailed && !tracks.isEmpty {
                DetailRefreshBanner(
                    message: model.errorMessage ?? "刷新失败，显示的是上次内容") {
                    Task { await load(force: true) }
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.35), value: loading)
        .task { await load(force: false) }
        .task(id: album.id) { coverData = await model.coverData(for: album) }
        .sheet(item: $addTarget) { track in
            AddToPlaylistSheet(model: model, tracks: [track])
        }
    }

    private func sidebar(width: CGFloat, height: CGFloat) -> some View {
        let inner = width - 36
        let cover = max(112, min(280, (inner * 0.86).rounded(), height - 292))
        return VStack(spacing: 0) {
            DetailSearchBar(text: $filter, placeholder: "在专辑中搜索")
                .disabled(loading && tracks.isEmpty)
                .padding(.top, 8)
            Spacer(minLength: 12)
            hero(coverSize: cover, sidebar: true)
            Spacer(minLength: 12)
        }
        .padding(.leading, 20)
        .padding(.trailing, 16)
        .frame(width: width)
        .frame(maxHeight: .infinity)
    }

    private func hero(coverSize: CGFloat, sidebar: Bool) -> some View {
        DetailHero(title: album.title, metadata: metadata, coverSize: coverSize,
                   isLoading: loading && tracks.isEmpty,
                   topPadding: sidebar ? 0 : 20,
                   titleTopPadding: sidebar ? 16 : 24,
                   actionsTopPadding: sidebar ? 24 : 16) {
            AlbumCoverView(model: model, album: album, cornerRadius: 12)
        } subtitle: {
            Button {
                Task {
                    let artist = await model.resolveArtist(for: album)
                    navigate(.artist(artist))
                }
            } label: {
                Text(album.artist)
                    .font(.title3.weight(.medium))
                    .foregroundStyle(EchoTheme.accent).lineLimit(1)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(DetailPressButtonStyle())
            .accessibilityLabel("查看歌手 \(album.artist)")
        } actions: {
            DetailActionRow(
                leadingIcon: model.isFavorite(album: album) ? "star.fill" : "star",
                leadingIsStar: model.isFavorite(album: album),
                leadingLabel: model.isFavorite(album: album)
                    ? "取消收藏专辑" : "收藏专辑",
                onLeading: { echoHaptic(); model.toggleFavorite(album: album) },
                playDisabled: filtered.isEmpty,
                onPlay: {
                    echoHaptic()
                    Task {
                        if let first = filtered.first {
                            await model.play(first, in: filtered)
                        }
                    }
                },
                onShuffle: {
                    echoHaptic()
                    Task { await model.playShuffled(filtered) }
                },
                horizontalPadding: sidebar ? 0 : 20) {
                Menu {
                    Button {
                        Task {
                            let artist = await model.resolveArtist(for: album)
                            navigate(.artist(artist))
                        }
                    } label: { Label("查看歌手", systemImage: "person.fill") }
                    Button {
                        echoHaptic()
                        Task { await model.playShuffled(filtered) }
                    } label: { Label("随机播放", systemImage: "shuffle") }
                        .disabled(filtered.isEmpty)
                    if album.sourceID != model.localSource.id {
                        Button { model.downloadAll(tracks); echoHaptic() } label: {
                            Label("下载全部", systemImage: "arrow.down.circle")
                        }
                        .disabled(tracks.isEmpty)
                    }
                    ShareLink(item: "《\(album.title)》- \(album.artist)\n来自 EchoNest") {
                        Label("分享", systemImage: "square.and.arrow.up")
                    }
                } label: { DetailMoreLabel() }
                .buttonStyle(.plain)
                .accessibilityLabel("更多操作")
            }
        }
    }

    private func trackList(includeHeader: Bool, pageWidth: CGFloat) -> some View {
        List {
            if includeHeader {
                Section {
                    VStack(spacing: 0) {
                        hero(coverSize: min(pageWidth * 0.62, 280), sidebar: false)
                        DetailSearchBar(text: $filter, placeholder: "在专辑中搜索")
                            .disabled(loading && tracks.isEmpty)
                            .padding(.horizontal, 20)
                            .padding(.top, 20)
                    }
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
            }
            if loading && tracks.isEmpty {
                Section {
                    DetailSkeletonRows(count: 6)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            } else if tracks.isEmpty {
                Section {
                    EmptyState(icon: loadFailed ? "exclamationmark.triangle" : "opticaldisc",
                               title: loadFailed ? "加载失败" : "专辑是空的",
                               message: loadFailed
                                   ? (model.errorMessage ?? "服务器没有返回歌曲")
                                   : "服务器没有返回歌曲",
                               actionTitle: "重试") {
                        Task { await load(force: true) }
                    }
                    .frame(maxWidth: .infinity)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
            } else if filtered.isEmpty {
                Section {
                    EmptyState(icon: "magnifyingglass", title: "没有匹配的歌曲",
                               message: "换个关键词试试",
                               actionTitle: "清空搜索") { filter = "" }
                        .frame(maxWidth: .infinity)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            } else {
                Section {
                    ForEach(Array(filtered.enumerated()), id: \.element.id) { index, track in
                        TrackRow(model: model, track: track,
                                 isCurrent: track.id == model.currentTrack?.id,
                                 trailing: .duration,
                                 showCover: false,
                                 indexText: "\(track.trackNumber ?? index + 1)",
                                 secondaryOverride: track.artist == album.artist
                                     ? "" : track.artist,
                                 detailStyle: true) {
                            Task { await model.play(track, in: filtered) }
                        }
                        .trackSwipeActions(model: model, track: track) {
                            addTarget = track
                        }
                        .listRowInsets(EdgeInsets(top: 0, leading: 20,
                                                  bottom: 0, trailing: 20))
                        .listRowBackground(Color.clear)
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 60 }
                    }
                }
                Section {
                    releaseInfo
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 20, leading: 20,
                                                  bottom: 0, trailing: 20))
                        .listRowBackground(Color.clear)
                }
            }
            if !moreAlbums.isEmpty {
                Section {
                    DetailAlbumShelf(model: model, title: "更多来自 \(album.artist)",
                                     albums: moreAlbums, showsChevron: false)
                        .padding(.top, 20)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }
            Section {
                Color.clear
                    .frame(height: model.currentTrack == nil
                           ? 20 : EchoSpace.miniPlayerBottomMargin)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await load(force: true) }
    }

    private var releaseInfo: some View {
        VStack(alignment: .leading, spacing: EchoSpace.xs) {
            if let year = album.year {
                Text("\(String(year)) 年发行").font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let genre {
                Text("流派：\(genre)").font(.footnote).foregroundStyle(.secondary)
            }
            Text("\(tracks.count) 首歌曲"
                 + (totalDuration > 0 ? "，\(totalDuration / 60) 分钟" : ""))
                .font(.footnote).foregroundStyle(.secondary)
            if let source = model.sourceName(forSourceID: album.sourceID) {
                Text("来源：\(source)").font(.footnote).foregroundStyle(.secondary)
            } else if album.sourceID == model.localSource.id {
                Text("来源：本地文件").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func load(force: Bool) async {
        if !force, !tracks.isEmpty, let lastLoadedAt,
           Date().timeIntervalSince(lastLoadedAt) < 300 {
            loading = false
            return
        }
        loading = true
        let newTracks = await model.albumTracks(album)
        let failed = newTracks.isEmpty && model.errorMessage != nil
        if !(failed && !tracks.isEmpty) { tracks = newTracks }
        loadFailed = failed
        if !failed { lastLoadedAt = Date() }
        loading = false
        let artist = await model.resolveArtist(for: album)
        resolvedArtist = artist
        let albums = await model.artistAlbums(artist)
        if !albums.isEmpty {
            moreAlbums = albums.filter { $0.id != album.id }
        }
    }
}

// MARK: - 歌单页（搜索胶囊 / 居中 hero / 下载+播放+更多 / 排序编辑删除）

enum PlaylistSort: String, CaseIterable {
    case original = "歌单顺序"
    case reversed = "倒序"
    case title = "名称"
    case artist = "歌手"
    case album = "专辑"
    case duration = "时长"
}

struct PlaylistDetailView: View {
    @ObservedObject var model: AppModel
    let playlist: Playlist
    @Environment(\.dismiss) private var dismiss
    @State private var tracks: [Track] = []
    @State private var loading = true
    @State private var loadFailed = false
    @State private var sort: PlaylistSort = .original
    @State private var removing = false
    @State private var editing = false
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmingDelete = false
    @State private var addTarget: Track?
    @State private var addingSongs = false
    @State private var filter = ""
    @State private var coverData: Data?
    @State private var heroTitleVisible = true
    @State private var lastLoadedAt: Date?
    @StateObject private var displayedMemo = EchoListMemo<[Track]>()

    private var sorted: [Track] {
        switch sort {
        case .original: return tracks
        case .reversed: return Array(tracks.reversed())
        case .title:
            return tracks.sorted {
                $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
        case .artist:
            return tracks.sorted {
                $0.artist.localizedCaseInsensitiveCompare($1.artist) == .orderedAscending
            }
        case .album:
            return tracks.sorted {
                ($0.album ?? "").localizedCaseInsensitiveCompare($1.album ?? "")
                    == .orderedAscending
            }
        case .duration:
            return tracks.sorted { ($0.durationSeconds ?? 0) > ($1.durationSeconds ?? 0) }
        }
    }
    private var displayed: [Track] {
        displayedMemo.get(key: echoListKey(
            tracks.map { "\($0.id)|\($0.title)|\($0.artist)" },
            sort: sort.rawValue + "|" + filter)) {
            sorted.filter { detailMatches($0, filter: filter) }
        }
    }
    /// 重命名/刷新后以模型里的最新歌单为准（playlist 是进页面时的快照）。
    private var current: Playlist {
        model.playlists.first { $0.id == playlist.id } ?? playlist
    }
    private var canEdit: Bool {
        model.account(forSourceID: playlist.sourceID) != nil
    }
    private var sourceName: String {
        model.sourceName(forSourceID: playlist.sourceID)
            ?? (playlist.sourceID == model.localSource.id ? "本地文件" : "歌单")
    }
    private var metadata: String {
        let count = tracks.isEmpty ? (playlist.songCount ?? 0) : tracks.count
        var parts = ["\(count) 首"]
        let duration = tracks.compactMap(\.durationSeconds).reduce(0, +)
        if let text = detailDurationText(duration) { parts.append(text) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 760
            Group {
                if wide {
                    HStack(alignment: .top, spacing: 0) {
                        sidebar(width: detailSidebarWidth(totalWidth: geometry.size.width),
                                height: geometry.size.height)
                        trackList(includeHeader: false, pageWidth: geometry.size.width)
                    }
                } else {
                    trackList(includeHeader: true, pageWidth: geometry.size.width)
                }
            }
            .coordinateSpace(name: "echoDetailScroll")
            .navigationTitle(wide || !heroTitleVisible ? current.name : "")
            .detailArtworkBackground(coverData: coverData, enabled: !wide)
        }
        .navigationBarTitleDisplayMode(.inline)
        .onPreferenceChange(DetailTitleVisibilityKey.self) { heroTitleVisible = $0 }
        .safeAreaInset(edge: .top) {
            if loadFailed && !tracks.isEmpty {
                DetailRefreshBanner(
                    message: model.errorMessage ?? "刷新失败，显示的是上次内容") {
                    Task { await load(force: true) }
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.35), value: loading)
        .task { await load(force: false) }
        .task(id: playlist.id) { coverData = await model.coverData(for: playlist) }
        .sheet(item: $addTarget) { track in
            AddToPlaylistSheet(model: model, tracks: [track])
        }
        .sheet(isPresented: $addingSongs) {
            AddSongsToPlaylistSheet(model: model, playlist: current) {
                Task { await load(force: true) }
            }
        }
        .alert("重命名歌单", isPresented: $renaming) {
            TextField("歌单名称", text: $newName)
            Button("取消", role: .cancel) {}
            Button("保存") {
                Task {
                    _ = await model.renamePlaylist(
                        current, name: newName.trimmingCharacters(in: .whitespaces))
                }
            }
            .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .confirmationDialog("删除这个歌单？", isPresented: $confirmingDelete,
                            titleVisibility: .visible) {
            Button("删除歌单", role: .destructive) {
                Task {
                    if await model.deletePlaylist(current) { dismiss() }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("歌单会从服务器删除，歌曲本身不受影响。")
        }
    }

    private func sidebar(width: CGFloat, height: CGFloat) -> some View {
        let inner = width - 36
        let cover = max(112, min(280, (inner * 0.86).rounded(), height - 292))
        return VStack(spacing: 0) {
            DetailSearchBar(text: $filter, placeholder: "在歌单中搜索")
                .disabled(loading && tracks.isEmpty)
                .padding(.top, 8)
            Spacer(minLength: 12)
            hero(coverSize: cover, sidebar: true)
            Spacer(minLength: 12)
        }
        .padding(.leading, 20)
        .padding(.trailing, 16)
        .frame(width: width)
        .frame(maxHeight: .infinity)
    }

    private func hero(coverSize: CGFloat, sidebar: Bool) -> some View {
        DetailHero(title: current.name, metadata: metadata, coverSize: coverSize,
                   isLoading: loading && tracks.isEmpty,
                   topPadding: sidebar ? 0 : 20,
                   titleTopPadding: sidebar ? 16 : 24,
                   actionsTopPadding: sidebar ? 24 : 16) {
            PlaylistCoverView(model: model, playlist: current, cornerRadius: 12)
        } subtitle: {
            Text(sourceName).font(.title3.weight(.medium)).foregroundStyle(EchoTheme.accent).lineLimit(1)
        } actions: {
            DetailActionRow(
                leadingIcon: "arrow.down.circle",
                leadingLabel: "下载全部",
                leadingDisabled: tracks.isEmpty,
                onLeading: { model.downloadAll(tracks); echoHaptic() },
                playDisabled: displayed.isEmpty,
                onPlay: {
                    echoHaptic()
                    Task {
                        if let first = displayed.first {
                            await model.play(first, in: displayed)
                        }
                    }
                },
                onShuffle: {
                    echoHaptic()
                    Task { await model.playShuffled(displayed) }
                },
                horizontalPadding: sidebar ? 0 : 20) {
                Menu {
                    Menu {
                        ForEach(PlaylistSort.allCases, id: \.self) { option in
                            Button { sort = option } label: {
                                if sort == option {
                                    Label(option.rawValue, systemImage: "checkmark")
                                } else { Text(option.rawValue) }
                            }
                        }
                    } label: {
                        Label("排序方式", systemImage: "arrow.up.arrow.down")
                    }
                    Button {
                        echoHaptic()
                        Task { await model.playShuffled(displayed) }
                    } label: { Label("随机播放", systemImage: "shuffle") }
                        .disabled(displayed.isEmpty)
                    if canEdit {
                        Button { addingSongs = true } label: {
                            Label("添加歌曲", systemImage: "plus")
                        }
                        Button {
                            newName = current.name
                            renaming = true
                        } label: { Label("重命名", systemImage: "pencil") }
                        Button { editing.toggle() } label: {
                            Label(editing ? "完成编辑" : "编辑顺序",
                                  systemImage: "arrow.up.arrow.down")
                        }
                        Button(role: .destructive) { confirmingDelete = true } label: {
                            Label("删除歌单", systemImage: "trash")
                        }
                    }
                    ShareLink(item: "歌单《\(current.name)》\n来自 EchoNest") {
                        Label("分享", systemImage: "square.and.arrow.up")
                    }
                } label: { DetailMoreLabel() }
                .buttonStyle(.plain)
                .accessibilityLabel("更多操作")
            }
        }
    }

    private func trackList(includeHeader: Bool, pageWidth: CGFloat) -> some View {
        List {
            if includeHeader {
                Section {
                    VStack(spacing: 0) {
                        hero(coverSize: min(pageWidth * 0.62, 280), sidebar: false)
                        DetailSearchBar(text: $filter, placeholder: "在歌单中搜索")
                            .disabled(loading && tracks.isEmpty)
                            .padding(.horizontal, 20)
                            .padding(.top, 20)
                    }
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
            }
            if !filter.trimmingCharacters(in: .whitespaces).isEmpty
                && !tracks.isEmpty {
                Section {
                    HStack(spacing: 8) {
                        Text("找到 \(displayed.count) 首")
                            .font(.subheadline).foregroundStyle(.secondary)
                        Spacer()
                        Button("清空") { filter = "" }
                            .font(.subheadline.weight(.semibold))
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .padding(.top, 20)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 0, leading: 20,
                                              bottom: 0, trailing: 20))
                    .listRowBackground(Color.clear)
                }
            }
            if loading && tracks.isEmpty {
                Section {
                    DetailSkeletonRows(count: 6)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            } else if tracks.isEmpty {
                Section {
                    EmptyState(icon: loadFailed ? "exclamationmark.triangle"
                                   : "music.note.list",
                               title: loadFailed ? "加载失败" : "歌单是空的",
                               message: loadFailed
                                   ? (model.errorMessage ?? "服务器没有返回歌曲")
                                   : (canEdit ? "点更多菜单添加歌曲" : "服务器没有返回歌曲"),
                               actionTitle: loadFailed ? "重试" : nil) {
                        Task { await load(force: true) }
                    }
                    .frame(maxWidth: .infinity)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
            } else if displayed.isEmpty {
                Section {
                    EmptyState(icon: "magnifyingglass", title: "没有匹配的歌曲",
                               message: "换个关键词试试",
                               actionTitle: "清空搜索") { filter = "" }
                        .frame(maxWidth: .infinity)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            } else {
                Section {
                    ForEach(Array(displayed.enumerated()), id: \.element.id) { index, track in
                        TrackRow(model: model, track: track,
                                 isCurrent: track.id == model.currentTrack?.id,
                                 detailStyle: true) {
                            Task { await model.play(track, in: displayed) }
                        }
                        .trackSwipeActions(model: model, track: track) {
                            addTarget = track
                        }
                        .swipeActions(edge: .trailing) {
                            if canEdit {
                                Button(role: .destructive) {
                                    Task { await remove(track: track) }
                                } label: {
                                    Label("移出歌单", systemImage: "minus.circle")
                                }
                            }
                        }
                        .listRowInsets(EdgeInsets(top: 0, leading: 20,
                                                  bottom: 0, trailing: 20))
                        .listRowBackground(Color.clear)
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 80 }
                    }
                    .onMove { source, destination in
                        moveTracks(from: source, to: destination)
                    }
                    .onDelete { offsets in
                        // 服务器删除按整表下标逐个生效：必须顺序执行，
                        // 否则并发删除时后一个下标已经错位，会删错歌。
                        let targets = offsets.sorted().compactMap { index in
                            displayed.indices.contains(index) ? displayed[index] : nil
                        }
                        Task {
                            for target in targets { await remove(track: target) }
                        }
                    }
                }
            }
            Section {
                Color.clear
                    .frame(height: model.currentTrack == nil
                           ? 20 : EchoSpace.miniPlayerBottomMargin)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .environment(\.editMode, .constant(editing && sort == .original
            && filter.trimmingCharacters(in: .whitespaces).isEmpty
            ? .active : .inactive))
        .refreshable { await load(force: true) }
    }

    private func moveTracks(from source: IndexSet, to destination: Int) {
        // 只在原序且未过滤时本地顺序调整即时生效；服务器顺序同步需要整表重写，
        // Subsonic/Jellyfin 无单步移动接口，排序不回写服务器。
        guard sort == .original,
              filter.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        tracks.move(fromOffsets: source, toOffset: destination)
    }

    private func remove(track: Track) async {
        // 页面里的顺序可能是本地拖动过的，序号必须以服务器当前顺序为准。
        guard !removing else { return }
        removing = true
        defer { removing = false }
        guard let remote = await model.loadPlaylistTracks(current),
              let serverIndex = remote.firstIndex(where: { $0.id == track.id })
        else { return }
        if await model.removeFromPlaylist(current, at: serverIndex) {
            // 同一首歌在歌单里可能有多份，只去掉一份。
            if let local = tracks.firstIndex(where: { $0.id == track.id }) {
                tracks.remove(at: local)
            }
            if coverData == nil { coverData = await model.coverData(for: current) }
        }
    }

    private func load(force: Bool) async {
        if !force, !tracks.isEmpty, let lastLoadedAt,
           Date().timeIntervalSince(lastLoadedAt) < 300 {
            loading = false
            return
        }
        loading = true
        let newTracks = await model.loadPlaylistTracks(playlist)
        // 只看本次请求的结果，别处留下的错误提示不影响这里。
        let failed = newTracks == nil
        if let newTracks { tracks = newTracks }
        loadFailed = failed
        if !failed { lastLoadedAt = Date() }
        loading = false
        // Apple Music 歌单：后台补封面/歌词匹配，大图没出来再取一次
        // （首曲封面兜底要等曲目加载完）。
        model.scheduleAutoMatch(tracks)
        if coverData == nil {
            coverData = await model.coverData(for: playlist)
        }
    }
}

/// 添加歌曲到歌单：同来源已拉歌曲多选（随机推荐/收藏/最近/搜索结果池）。
struct AddSongsToPlaylistSheet: View {
    @ObservedObject var model: AppModel
    let playlist: Playlist
    var onDone: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<String> = []
    @State private var query = ""
    @State private var working = false

    /// 同来源的全部候选歌（不受当前筛选词影响，提交时按它取选中项）。
    private var allPool: [Track] {
        var seen = Set<String>()
        let server = model.serverAccounts
            .filter { $0.sourceID == playlist.sourceID }
            .flatMap { model.serverSongs($0) }
        return (model.discoverSongs + server + model.favorites
                + model.recent + model.searchResults)
            .filter { $0.sourceID == playlist.sourceID }
            .filter { seen.insert($0.id).inserted }
    }
    private var pool: [Track] {
        let query = EchoSearchQuery(self.query)
        guard !query.isEmpty else { return allPool }
        return allPool.filter {
            query.matchesAllFields([$0.title, $0.artist, $0.album ?? ""])
        }
    }
    private var allFilteredSelected: Bool {
        !pool.isEmpty && pool.allSatisfy { selected.contains($0.id) }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(pool) { track in
                    Button {
                        if selected.contains(track.id) { selected.remove(track.id) }
                        else { selected.insert(track.id) }
                    } label: {
                        HStack(spacing: EchoSpace.m) {
                            Image(systemName: selected.contains(track.id)
                                  ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selected.contains(track.id)
                                                 ? EchoTheme.accent : Color.secondary)
                            CoverView(model: model, track: track)
                                .frame(width: 44, height: 44)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.title).foregroundStyle(.primary).lineLimit(1)
                                Text("\(track.artist) · \(model.rowQualityText(for: track))")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected.contains(track.id) ? .isSelected : [])
                }
                if pool.isEmpty {
                    EmptyState(icon: "music.note.list",
                               title: allPool.isEmpty ? "没有可添加的歌曲" : "没有匹配的歌曲",
                               message: allPool.isEmpty
                                   ? "先在资料库或搜索里浏览这台服务器的歌"
                                   : "换个关键词试试")
                        .frame(maxWidth: .infinity)
                        .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .searchable(text: $query, prompt: "筛选歌曲")
            .navigationTitle("添加歌曲")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button(allFilteredSelected ? "取消全选" : "全选") {
                        if allFilteredSelected {
                            for track in pool { selected.remove(track.id) }
                        } else {
                            for track in pool { selected.insert(track.id) }
                        }
                        echoHaptic()
                    }
                    .disabled(pool.isEmpty)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(selected.isEmpty ? "添加" : "添加 \(selected.count) 首") {
                        working = true
                        Task {
                            // 用完整候选池而不是筛选后的 pool：筛选状态下
                            // 之前勾选的其他歌也要一起加入。
                            let chosen = allPool.filter { selected.contains($0.id) }
                            let ok = await model.addToPlaylist(playlist, tracks: chosen)
                            working = false
                            if ok { dismiss(); onDone() }
                        }
                    }
                    .disabled(selected.isEmpty || working)
                }
            }
        }
        .interactiveDismissDisabled(working)
    }
}

// MARK: - 单台服务器 / 云盘浏览

struct ServerLibraryView: View {
    @ObservedObject var model: AppModel
    let account: ServerAccount
    /// 各分区手动分页：大歌单/大曲库先显示第一页，点「显示更多」再放一页。
    @State private var pagers: [String: EchoRemotePager] = [:]
    private static let albumKey = "albums"
    private static let playlistKey = "playlists"
    private static let artistKey = "artists"
    private static let songKey = "songs"

    private var albums: [Album] { model.serverAlbums(account) }
    private var playlists: [Playlist] { model.serverPlaylists(account) }
    private var artists: [Artist] { model.serverArtists(account) }
    private var songs: [Track] { model.serverSongs(account) }

    private var isEmpty: Bool {
        albums.isEmpty && playlists.isEmpty && artists.isEmpty && songs.isEmpty
    }

    var body: some View {
        List {
            if !playlists.isEmpty {
                Section {
                    ForEach(Array(visible(playlists, key: Self.playlistKey,
                                          total: playlists.count))) { playlist in
                        NavigationLink(value: EchoDestination.playlist(playlist)) {
                            HStack(spacing: EchoSpace.m) {
                                PlaylistCoverView(model: model, playlist: playlist)
                                    .frame(width: 52, height: 52)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(playlist.name).lineLimit(1)
                                    if let count = playlist.songCount {
                                        Text("\(count) 首").font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                    moreButton(key: Self.playlistKey, total: playlists.count, unit: "个歌单")
                } header: {
                    Text("歌单")
                }
            }
            if !albums.isEmpty {
                Section {
                    ForEach(Array(visible(albums, key: Self.albumKey,
                                          total: albums.count))) { album in
                        NavigationLink(value: EchoDestination.album(album)) {
                            HStack(spacing: EchoSpace.m) {
                                AlbumCoverView(model: model, album: album)
                                    .frame(width: 52, height: 52)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(album.title).lineLimit(1)
                                    Text(album.artist).font(.caption)
                                        .foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                        }
                    }
                    moreButton(key: Self.albumKey, total: albums.count, unit: "张专辑")
                } header: {
                    Text("最近专辑")
                }
            }
            if !artists.isEmpty {
                Section {
                    ForEach(Array(visible(artists, key: Self.artistKey,
                                          total: artists.count))) { artist in
                        NavigationLink(value: EchoDestination.artist(artist)) {
                            HStack(spacing: EchoSpace.m) {
                                ArtistCoverView(model: model, artist: artist,
                                                cornerRadius: 24)
                                    .frame(width: 48, height: 48)
                                Text(artist.name).lineLimit(1)
                            }
                        }
                    }
                    moreButton(key: Self.artistKey, total: artists.count, unit: "位歌手")
                } header: {
                    Text("歌手")
                }
            }
            if !songs.isEmpty {
                Section {
                    ForEach(Array(visible(songs, key: Self.songKey,
                                          total: songs.count))) { track in
                        TrackRow(model: model, track: track,
                                 isCurrent: track.id == model.currentTrack?.id) {
                            Task { await model.play(track, in: songs) }
                        }
                    }
                    moreButton(key: Self.songKey, total: songs.count, unit: "首歌")
                } header: {
                    Text("随便听听")
                }
            }
        }
        .navigationTitle(account.name)
        .overlay {
            if isEmpty { emptyOverlay }
        }
        .refreshable { await model.refreshLibrary() }
        .task { await model.autoRefreshIfNeeded() }
    }

    /// 空列表提示：刷新中转圈、刷新失败给原因和重试、没内容给手动刷新入口。
    @ViewBuilder private var emptyOverlay: some View {
        if model.isLoadingLibrary {
            ProgressView("正在刷新这台服务器的内容…")
        } else if let error = model.libraryError {
            EmptyState(icon: "exclamationmark.icloud", title: "这台服务器刷新失败",
                       message: error, actionTitle: "重试") {
                Task { await model.refreshLibrary() }
            }
        } else {
            EmptyState(icon: "server.rack", title: "这台服务器还没拉到内容",
                       message: "正在自动刷新，稍等一下；一直没有就检查这台服务器连通性",
                       actionTitle: "立即刷新") {
                Task { await model.refreshLibrary() }
            }
        }
    }

    /// 该分区当前可见的条目（总数变了自动从第一页重新开始）。
    private func visible<T>(_ items: [T], key: String, total: Int) -> [T] {
        let pager = pagers[key]
        let count = pager?.total == total
            ? min(pager?.visibleCount ?? 0, total)
            : min(total, EchoRemotePager.defaultPageSize)
        return Array(items.prefix(max(0, count)))
    }

    private func remaining(key: String, total: Int) -> Int {
        let pager = pagers[key]
        let visibleCount = pager?.total == total
            ? (pager?.visibleCount ?? 0)
            : min(total, EchoRemotePager.defaultPageSize)
        return max(0, total - visibleCount)
    }

    @ViewBuilder
    private func moreButton(key: String, total: Int, unit: String) -> some View {
        let rest = remaining(key: key, total: total)
        if rest > 0 {
            Button {
                var pager = pagers[key] ?? EchoRemotePager()
                if pager.total != total { pager.reset(total: total) }
                _ = pager.loadMore()
                pagers[key] = pager
            } label: {
                Label("显示更多（还有 \(rest) \(unit)）", systemImage: "arrow.down.circle")
                    .font(.subheadline)
            }
        }
    }
}

struct WebDAVBrowserView: View {
    @ObservedObject var model: AppModel
    let accountID: String
    let path: String
    let title: String
    @State private var entries: [WebDAVEntry] = []
    @State private var tracks: [String: Track] = [:]
    @State private var phase: EchoRemoteLoadPhase = .idle
    @State private var pager = EchoRemotePager()
    @State private var resolveTask: Task<Void, Never>?

    private var visibleEntries: [WebDAVEntry] {
        Array(pager.visibleSlice(entries))
    }
    private var audioTracks: [Track] {
        entries.filter { !$0.isDirectory && WebDAVMusicSource.isAudio($0.name) }
            .compactMap { tracks[$0.path] }
    }

    var body: some View {
        List {
            ForEach(Array(visibleEntries.enumerated()), id: \.element.id) { index, entry in
                row(for: entry)
                    .onAppear { loadMoreIfNeeded(at: index) }
            }
            if pager.hasMore {
                Button {
                    loadMorePage()
                } label: {
                    Label("加载更多（还有 \(pager.remaining) 项）", systemImage: "arrow.down.circle")
                        .font(.subheadline)
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle(title)
        .overlay { overlayContent }
        .refreshable { await load() }
        .task {
            if phase == .idle { await load() }
        }
        .onDisappear {
            resolveTask?.cancel()
            resolveTask = nil
        }
    }

    @ViewBuilder private var overlayContent: some View {
        switch phase {
        case .idle, .loading:
            ProgressView("正在打开云盘…")
        case .failed(let message):
            EmptyState(icon: "cloud.slash", title: "打不开这个目录",
                       message: message, actionTitle: "重试") {
                Task { await load() }
            }
        case .loaded:
            if entries.isEmpty {
                EmptyState(icon: "folder", title: "空目录", message: "这里没有文件")
            }
        }
    }

    @ViewBuilder
    private func row(for entry: WebDAVEntry) -> some View {
        if entry.isDirectory {
            NavigationLink(value: EchoDestination.cloudBrowser(
                accountID: accountID, path: entry.path, title: entry.name)) {
                Label(entry.name, systemImage: "folder")
            }
        } else if WebDAVMusicSource.isAudio(entry.name) {
            if let track = tracks[entry.path] {
                TrackRow(model: model, track: track,
                         isCurrent: track.id == model.currentTrack?.id) {
                    Task { await model.play(track, in: audioTracks) }
                }
            } else {
                // 这首的 Track 还没建好（正在探测）：给个轻量占位，不挡住其它行。
                HStack(spacing: EchoSpace.m) {
                    ProgressView().controlSize(.small)
                    Text(entry.name).lineLimit(1).foregroundStyle(.secondary)
                }
            }
        } else {
            Label(entry.name, systemImage: "doc")
                .foregroundStyle(.secondary)
        }
    }

    private func load() async {
        resolveTask?.cancel()
        resolveTask = nil
        phase = .loading
        do {
            // 目录列表带超时：服务器卡住时不让页面一直转圈，超时给原因和重试。
            let listed = try await EchoRemoteTimeout.run { [model, accountID, path] in
                try await model.cloudList(accountID: accountID, path: path)
            }
            guard !Task.isCancelled else { return }
            entries = listed
            pager.reset(total: listed.count)
            phase = .loaded
            resolveVisibleTracks()
        } catch {
            guard !Task.isCancelled, !AppModel.isCancellation(error) else { return }
            phase = .failed(EchoRemoteFailure.message(for: error, fallback: AppModel.humanError(error)))
        }
    }

    /// 只为当前可见页的音频文件建 Track（一次不探测整个大目录）。
    private func resolveVisibleTracks() {
        resolveTask?.cancel()
        let pending = visibleEntries.filter {
            !$0.isDirectory && WebDAVMusicSource.isAudio($0.name)
                && tracks[$0.path] == nil
        }
        guard !pending.isEmpty else { return }
        resolveTask = Task {
            for entry in pending {
                if Task.isCancelled { return }
                guard let track = await model.cloudTrack(
                    accountID: accountID, entry: entry) else { continue }
                if Task.isCancelled { return }
                tracks[entry.path] = track
            }
        }
    }

    private func loadMorePage() {
        guard pager.loadMore() else { return }
        resolveVisibleTracks()
    }

    private func loadMoreIfNeeded(at index: Int) {
        guard pager.shouldLoadMore(at: index) else { return }
        loadMorePage()
    }
}

// MARK: - 搜索（分类胶囊 / Top Result 打分 / 每组5条+See All / 历史50）

enum SearchScope: String, CaseIterable {
    case all = "全部"
    case songs = "歌曲"
    case albums = "专辑"
    case artists = "歌手"
    case playlists = "歌单"
}

struct SearchView: View {
    @ObservedObject var model: AppModel
    @SceneStorage("echonest.searchText") private var query = ""
    @State private var scope: SearchScope = .all
    @AppStorage("echonest.searchHistory") private var historyRaw = ""
    @State private var confirmingClearHistory = false
    @State private var addTarget: Track?
    /// 最近一次已发起（或正等待防抖）的搜索词：回车提交与防抖到点、点历史都走
    /// `startSearch`，同一个词只发一次请求，不再重复搜。
    @State private var lastStartedQuery = ""

    private var history: [String] {
        historyRaw.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }
    private var trimmed: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private var hasResults: Bool {
        !model.searchResults.isEmpty || !model.searchAlbums.isEmpty
            || !model.searchArtists.isEmpty || !model.searchPlaylists.isEmpty
    }

    /// Top Result 打分：精确名 100 / 前缀 80 / 包含 50，歌曲歌手命中加分。
    private enum TopResult {
        case track(Track), album(Album), artist(Artist), playlist(Playlist)
    }
    private var topResult: TopResult? {
        // 简繁归一打分：搜陈奕迅，陳奕迅也是精确命中。
        let needle = model.artistIdentityKey(trimmed)
        guard !needle.isEmpty else { return nil }
        func score(_ text: String) -> Int {
            let value = model.artistIdentityKey(text)
            if value == needle { return 100 }
            if value.hasPrefix(needle) { return 80 }
            if value.contains(needle) { return 50 }
            return 0
        }
        var best: (Int, TopResult)?
        for track in model.searchResults {
            let value = score(track.title) + (score(track.artist) > 0 ? 10 : 0)
            if value > (best?.0 ?? 0) { best = (value, .track(track)) }
        }
        for album in model.searchAlbums {
            let value = score(album.title)
            if value > (best?.0 ?? 0) { best = (value, .album(album)) }
        }
        for artist in model.searchArtists {
            let value = score(artist.name)
            if value > (best?.0 ?? 0) { best = (value, .artist(artist)) }
        }
        for playlist in model.searchPlaylists {
            let value = score(playlist.name)
            if value > (best?.0 ?? 0) { best = (value, .playlist(playlist)) }
        }
        return (best?.0 ?? 0) >= 50 ? best?.1 : nil
    }

    @Environment(\.echoNavigate) private var navigate

    private var browseSection: some View {
        Section {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 158), spacing: EchoSpace.m)], spacing: EchoSpace.m) {
                browseTile(.songs, "歌曲", "\(model.allSongs.count) 首", "music.note", [.pink, .red])
                browseTile(.albums, "专辑", "\(model.allAlbums.count) 张", "square.stack.fill", [.blue, .indigo])
                browseTile(.artists, "歌手", "\(model.allArtists.count) 位", "music.mic", [.purple, .indigo])
                browseTile(.playlists, "歌单", "\(model.playlists.count) 个", "music.note.list", [.orange, .pink])
                browseTile(.favorites, "收藏", "\(model.favorites.count) 首", "star.fill", [.teal, .blue])
            }
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        } header: {
            Text("浏览").font(.title2.bold()).foregroundStyle(.primary).textCase(nil)
        }
    }

    private func browseTile(_ destination: EchoDestination, _ title: String, _ detail: String,
                            _ icon: String, _ colors: [Color]) -> some View {
        Button { navigate(destination) } label: {
            EchoColorCard(title: title, detail: detail, icon: icon, colors: colors)
        }
        .buttonStyle(.borderless)
    }

    var body: some View {
        List {
            if trimmed.isEmpty {
                browseSection
                EchoSearchPicks(model: model)
                historySection
            } else {
                scopeBar
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 4, leading: EchoSpace.l,
                                              bottom: 4, trailing: EchoSpace.l))
                if model.isSearching {
                    EchoSearchSkeleton()
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
                if scope == .all, let topResult {
                    Section {
                        topResultRow(topResult)
                            .padding(12)
                            .background(EchoTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    } header: {
                        Text("最佳结果").listRowBackground(Color.clear)
                    }
                }
                if scope == .all || scope == .artists {
                    artistSection
                }
                if scope == .all || scope == .albums {
                    albumSection
                }
                if scope == .all || scope == .playlists {
                    playlistSection
                }
                if scope == .all || scope == .songs {
                    songSection
                }
                if !hasResults && !model.isSearching {
                    Section {
                        VStack(spacing: EchoSpace.m) {
                            ZStack {
                                Circle().fill(EchoTheme.accent.opacity(0.12))
                                    .frame(width: 72, height: 72)
                                Circle().strokeBorder(EchoTheme.accent.opacity(0.22),
                                                      lineWidth: 1)
                                    .frame(width: 72, height: 72)
                                Image(systemName: "magnifyingglass")
                                    .font(.title2.weight(.semibold))
                                    .foregroundStyle(EchoTheme.accent)
                            }
                            .accessibilityHidden(true)
                            Text(model.searchErrorMessage ?? "没搜到「\(trimmed)」")
                                .font(.echoRoundedHeadline)
                                .multilineTextAlignment(.center)
                            Button("重试") { startSearch(trimmed, force: true) }
                                .frame(minWidth: 88, minHeight: 44)
                                .buttonStyle(.borderedProminent)
                                .buttonBorderShape(.capsule)
                            Text("试试只输入歌名的一部分，或换一个关键词")
                                .font(.footnote).foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, EchoSpace.xl)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .headerProminence(.increased)
        .environment(\.defaultMinListRowHeight, 52)
        .echoPage(maxWidth: 760)
        .scrollDismissesKeyboard(.immediately)
        .safeAreaInset(edge: .top, spacing: 0) {
            EchoSearchField(text: $query) {
            // 回车：立即搜并记历史；随后到点的防抖任务看到同一个词会直接跳过。
            guard !trimmed.isEmpty else { return }
            recordHistory(trimmed)
            startSearch(trimmed, force: true)
            }
            .frame(maxWidth: .infinity)
        }
        .task(id: query) {
            if trimmed.isEmpty {
                lastStartedQuery = ""
                await model.search("")
                return
            }
            // 同词已在等防抖/已搜过（如刚点完回车）：不重复发请求。
            if lastStartedQuery == trimmed { return }
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else { return }
            startSearch(trimmed)
        }
        .sheet(item: $addTarget) { track in
            AddToPlaylistSheet(model: model, tracks: [track])
        }
        .confirmationDialog("清空搜索历史？", isPresented: $confirmingClearHistory,
                            titleVisibility: .visible) {
            Button("清空", role: .destructive) { historyRaw = "" }
            Button("取消", role: .cancel) {}
        }
    }

    private var scopeBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: EchoSpace.s) {
                ForEach(SearchScope.allCases, id: \.self) { item in
                    Button { scope = item } label: {
                        Text(item.rawValue)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(scope == item ? .white : .primary)
                            .padding(.horizontal, EchoSpace.l)
                            .frame(height: 44)
                            .background {
                                Capsule()
                                    .fill(scope == item ? EchoTheme.accent
                                          : Color.primary.opacity(0.06))
                                    .frame(height: 34)
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(scope == item ? [.isSelected] : [])
                }
            }
        }
    }

    @ViewBuilder
    private var historySection: some View {
        if history.isEmpty {
            Section {
                EmptyState(icon: "magnifyingglass", title: "搜你的服务器和本地歌曲",
                           message: "输入歌名就搜，本地、服务器和云盘一起搜")
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        } else {
            Section {
                ForEach(history, id: \.self) { item in
                    Button {
                        recordHistory(item)
                        query = item
                        startSearch(item, force: true)
                    } label: {
                        HStack(spacing: EchoSpace.m) {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.tint)
                                .frame(width: 36, height: 36)
                                .background(EchoTheme.accent.opacity(0.12),
                                            in: Circle())
                            Text(item).foregroundStyle(.primary).lineLimit(1)
                            Spacer()
                            Image(systemName: "arrow.up.left")
                                .font(.caption).foregroundStyle(.tertiary)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(Color.clear)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            historyRaw = history.filter { $0 != item }
                                .joined(separator: "\n")
                        } label: { Label("删除", systemImage: "trash") }
                    }
                }
            } header: {
                HStack {
                    Text("最近搜索")
                    Spacer()
                    Button("清空") { confirmingClearHistory = true }
                        .font(.caption.weight(.semibold))
                        .textCase(nil)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .listRowBackground(Color.clear)
            }
        }
    }

    @ViewBuilder
    private func topResultRow(_ result: TopResult) -> some View {
        switch result {
        case .track(let track):
            TrackRow(model: model, track: track,
                     isCurrent: track.id == model.currentTrack?.id) {
                Task { await model.play(track, in: model.searchResults) }
            }
        case .album(let album):
            NavigationLink(value: EchoDestination.album(album)) {
                HStack(spacing: EchoSpace.m) {
                    AlbumCoverView(model: model, album: album)
                        .frame(width: 64, height: 64)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(album.title).font(.headline).lineLimit(1)
                        Text("专辑 · \(album.artist)").font(.subheadline)
                            .foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
        case .artist(let artist):
            NavigationLink(value: EchoDestination.artist(artist)) {
                HStack(spacing: EchoSpace.m) {
                    ArtistCoverView(model: model, artist: artist, cornerRadius: 32)
                        .frame(width: 64, height: 64)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(artist.name).font(.headline).lineLimit(1)
                        Text("歌手").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
        case .playlist(let playlist):
            NavigationLink(value: EchoDestination.playlist(playlist)) {
                HStack(spacing: EchoSpace.m) {
                    PlaylistCoverView(model: model, playlist: playlist)
                        .frame(width: 64, height: 64)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(playlist.name).font(.headline).lineLimit(1)
                        Text("歌单").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var artistSection: some View {
        if !model.searchArtists.isEmpty {
            Section {
                ForEach(Array(model.searchArtists.prefix(scope == .all ? 5 : 50))) { artist in
                    NavigationLink(value: EchoDestination.artist(artist)) {
                        HStack(spacing: EchoSpace.m) {
                            ArtistCoverView(model: model, artist: artist, cornerRadius: 28)
                                .frame(width: 56, height: 56)
                            Text(artist.name).font(.body.weight(.semibold)).lineLimit(1)
                            Spacer()
                            sourceBadge(isLocal: artist.sourceID == model.localSource.id)
                        }
                    }
                    .listRowBackground(Color.clear)
                    .contextMenu { ArtistMenuItems(model: model, artist: artist) }
                }
                if scope == .all && model.searchArtists.count > 5 {
                    Button("查看全部歌手") { scope = .artists }
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44,
                               alignment: .leading)
                        .contentShape(Rectangle())
                        .listRowBackground(Color.clear)
                }
            } header: { Text("歌手").font(.title2.bold()).foregroundStyle(.primary).textCase(nil) }
        }
    }

    @ViewBuilder
    private var albumSection: some View {
        if !model.searchAlbums.isEmpty {
            Section {
                ForEach(Array(model.searchAlbums.prefix(scope == .all ? 5 : 50))) { album in
                    NavigationLink(value: EchoDestination.album(album)) {
                        HStack(spacing: EchoSpace.m) {
                            AlbumCoverView(model: model, album: album)
                                .frame(width: 48, height: 48)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(album.title).lineLimit(1)
                                Text(album.artist).font(.caption)
                                    .foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            sourceBadge(isLocal: album.sourceID == model.localSource.id)
                        }
                    }
                    .listRowBackground(Color.clear)
                    .contextMenu { AlbumMenuItems(model: model, album: album) }
                }
                if scope == .all && model.searchAlbums.count > 5 {
                    Button("查看全部专辑") { scope = .albums }
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44,
                               alignment: .leading)
                        .contentShape(Rectangle())
                        .listRowBackground(Color.clear)
                }
            } header: { Text("专辑").font(.title2.bold()).foregroundStyle(.primary).textCase(nil) }
        }
    }

    @ViewBuilder
    private var playlistSection: some View {
        if !model.searchPlaylists.isEmpty {
            Section {
                ForEach(Array(model.searchPlaylists.prefix(scope == .all ? 5 : 50))) { playlist in
                    NavigationLink(value: EchoDestination.playlist(playlist)) {
                        HStack(spacing: EchoSpace.m) {
                            PlaylistCoverView(model: model, playlist: playlist)
                                .frame(width: 48, height: 48)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(playlist.name).lineLimit(1)
                                if let count = playlist.songCount {
                                    Text("\(count) 首").font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .listRowBackground(Color.clear)
                    .contextMenu { PlaylistMenuItems(model: model, playlist: playlist) }
                }
                if scope == .all && model.searchPlaylists.count > 5 {
                    Button("查看全部歌单") { scope = .playlists }
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44,
                               alignment: .leading)
                        .contentShape(Rectangle())
                        .listRowBackground(Color.clear)
                }
            } header: { Text("歌单").font(.title2.bold()).foregroundStyle(.primary).textCase(nil) }
        }
    }

    @ViewBuilder
    private var songSection: some View {
        if !model.searchResults.isEmpty {
            Section {
                ForEach(Array(model.searchResults.prefix(scope == .all ? 5 : 100))) { track in
                    TrackRow(model: model, track: track,
                             isCurrent: track.id == model.currentTrack?.id) {
                        Task { await model.play(track, in: model.searchResults) }
                    }
                    .listRowBackground(Color.clear)
                    .trackSwipeActions(model: model, track: track) {
                        addTarget = track
                    }
                    .contextMenu {
                        if let variants = model.searchVariants[track.id], variants.count > 1 {
                            ForEach(variants) { variant in
                                Button {
                                    model.selectSearchVariant(variant, replacing: track)
                                } label: {
                                    Label("来源：\(model.sourceName(forSourceID: variant.sourceID) ?? (variant.sourceID == model.localSource.id ? "本地" : variant.sourceID))",
                                          systemImage: variant.id == track.id ? "checkmark" : "music.note")
                                }
                            }
                        }
                    }
                }
                if scope == .all && model.searchResults.count > 5 {
                    Button("查看全部歌曲") { scope = .songs }
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44,
                               alignment: .leading)
                        .contentShape(Rectangle())
                        .listRowBackground(Color.clear)
                }
            } header: { Text("歌曲").listRowBackground(Color.clear) }
        }
    }

    private func recordHistory(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        var items = history.filter { $0 != text }
        items.insert(text, at: 0)
        historyRaw = Array(items.prefix(50)).joined(separator: "\n")
    }

    /// 发起一次搜索；同一个词已在搜/已搜过时跳过（`force` 用于重试、回车、点历史）。
    private func startSearch(_ text: String, force: Bool = false) {
        guard !text.isEmpty else { return }
        if !force, lastStartedQuery == text { return }
        lastStartedQuery = text
        Task { await model.search(text) }
    }
}

// MARK: - 设置（两级分组：音乐来源 / 应用 / 播放 / 存储 / 关于）

struct SettingsView: View {
    @ObservedObject var model: AppModel
    var initialPage: String? = nil
    @Environment(\.dismiss) private var dismiss
    @AppStorage("echonest.theme") private var theme = "system"
    @State private var path: [String] = []

    @State private var selection = "sources"

    var body: some View {
        GeometryReader { geo in
            if geo.size.width >= 700 {
                HStack(spacing: 0) {
                    ScrollView { hub(wide: true) }
                        .frame(width: 340)
                    Divider()
                    NavigationStack {
                        page(selection)
                            .toolbar { closeButton }
                    }
                    .id(selection)
                }
                .background(EchoPageBackdrop())
            } else {
                NavigationStack(path: $path) {
                    ScrollView { hub(wide: false) }
                        .echoPage(maxWidth: 760)
                        .navigationTitle("设置")
                        .toolbar { closeButton }
                        .navigationDestination(for: String.self) { page($0) }
                }
            }
        }
        .preferredColorScheme(theme == "light" ? .light : theme == "dark" ? .dark : nil)
        .task {
            if let initialPage, ["about", "eq", "stats"].contains(initialPage), path.isEmpty {
                selection = initialPage
                path = [initialPage]
            }
            await model.refreshCoverCacheSize()
            await model.refreshAudioCacheSize()
        }
    }

    @ToolbarContentBuilder private var closeButton: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("完成") { dismiss() }
        }
    }

    private var groups: [(title: String, items: [EchoSettingsItem])] {
        func item(_ id: String, _ title: String, _ icon: String, _ detail: String, _ tint: Color) -> EchoSettingsItem {
            EchoSettingsItem(id: id, title: title, icon: icon, detail: detail, tint: tint)
        }
        return [
            ("资料与外观", [item("sources", "服务器与云盘", "server.rack", sourcesDetail, .blue),
                       item("appearance", "外观", "paintbrush.fill",
                            theme == "light" ? "浅色" : theme == "dark" ? "深色" : "跟随系统", .purple)]),
            ("播放", [item("playback", "播放设置", "play.fill", playbackSummary, .pink),
                    item("eq", "均衡器", "slider.horizontal.3", model.eqSettings.presetName, .orange),
                    item("sleep", "睡眠定时", "moon.zzz.fill", sleepSummary, .indigo)]),
            ("功能", [item("stats", "听歌报告", "chart.bar.fill", "\(model.statsStore.totalPlayCount) 次", .green),
                    item("folders", "文件夹浏览", "folder.fill", "\(model.localTracks.count) 首", .teal),
                    item("downloads", "离线下载", "arrow.down", "\(model.downloadedTracks.count) 首", .blue),
                    item("batch", "批量编辑标签", "tag.fill", "", .brown),
                    item("backup", "导入导出与备份", "square.and.arrow.up", "m3u", .gray),
                    item("metadata", "在线封面/歌词匹配", "sparkles", "", .mint),
                    item("wifi", "Wi-Fi 传歌", "wifi", "局域网", .cyan)]),
            ("其他", [item("storage", "存储管理", "internaldrive.fill",
                         ByteCountFormatter.string(fromByteCount: model.coverCacheBytes + model.audioCacheBytes,
                                                   countStyle: .file), .gray),
                    item("about", "关于 EchoNest", "info",
                         "v\(AboutView.currentVersion) (\(AboutView.currentBuild))", .blue)])
        ]
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0) { content() }
            .background(EchoTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func hub(wide: Bool) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 14) {
                AppLogoView(size: 64)
                VStack(alignment: .leading, spacing: 3) {
                    Text("EchoNest").font(.title2.bold())
                    Text("\(model.allSongs.count) 首歌曲 · \(model.serverAccounts.count) 台服务器")
                        .font(.subheadline).opacity(0.85)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white)
            .padding(18)
            .background(LinearGradient(colors: [EchoTheme.accent, .indigo],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            EchoStatTiles(values: [("歌曲", model.allSongs.count), ("专辑", model.allAlbums.count),
                                   ("歌手", model.allArtists.count)])
            card {
                Toggle(isOn: $model.offlineMode) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("离线模式")
                        Text("离线模式只显示和播放本地与已下载内容。").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                Divider().padding(.leading, 14)
                Toggle(isOn: $model.lyricsTranslationEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("歌词翻译")
                        Text("外文歌词译成简体中文，中文歌词译成英文，显示在原文下面。").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
            }
            ForEach(groups, id: \.title) { group in
                VStack(alignment: .leading, spacing: 8) {
                    Text(LocalizedStringKey(group.title)).font(.title3.bold())
                    card {
                        ForEach(group.items) { item in
                            if wide {
                                Button { selection = item.id } label: {
                                    EchoSettingsRowLabel(item: item, selected: selection == item.id)
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(selection == item.id ? [.isSelected] : [])
                            } else {
                                NavigationLink(value: item.id) { EchoSettingsRowLabel(item: item) }
                                    .buttonStyle(.plain)
                            }
                            if item.id != group.items.last?.id { Divider().padding(.leading, 62) }
                        }
                    }
                }
            }
            if let error = model.errorMessage {
                Text(error).font(.footnote).foregroundStyle(.red)
            }
        }
        .padding(16)
    }

    @ViewBuilder private func page(_ id: String) -> some View {
        switch id {
        case "sources": SourcesSettingsView(model: model)
        case "appearance": AppearanceSettingsView(model: model)
        case "playback": PlaybackSettingsView(model: model)
        case "eq": EQSettingsView(model: model)
        case "sleep": SleepTimerView(model: model)
        case "stats": StatsView(model: model)
        case "folders": FolderBrowseView(model: model)
        case "downloads": DownloadsManageView(model: model)
        case "batch": BatchEditView(model: model)
        case "backup": BackupM3UView(model: model)
        case "metadata": OnlineMetadataView(model: model)
        case "wifi": WiFiTransferView(model: model)
        case "storage": StorageSettingsView(model: model)
        default: AboutSettingsView(model: model)
        }
    }

    private var sourcesDetail: String {
        var parts: [String] = []
        if !model.serverAccounts.isEmpty { parts.append("\(model.serverAccounts.count) 台服务器") }
        if !model.cloudAccounts.isEmpty { parts.append("\(model.cloudAccounts.count) 个云盘") }
        return parts.isEmpty ? "未连接" : parts.joined(separator: " · ")
    }

    private var playbackSummary: String {
        let rate = model.playbackRate.formatted()
        return model.shuffle ? "随机 · \(rate)×" : "\(rate)×"
    }

    /// 睡眠定时摘要：显示具体停止时机，而不是只有「开 / 关」。
    private var sleepSummary: String {
        if let end = model.sleepEndDate {
            let minutes = Int(max(0, end.timeIntervalSinceNow) / 60)
            if minutes >= 60 { return "\(minutes / 60) 小时 \(minutes % 60) 分后停止" }
            return "\(max(1, minutes)) 分钟后停止"
        }
        return model.sleepAfterTrack ? "播完当前歌曲后停止" : "关"
    }

    /// 设置项图标配色（iOS 设置风），深浅色一致。
    private func settingsTint(_ icon: String) -> Color {
        switch icon {
        case "server.rack": return Color(red: 0.20, green: 0.56, blue: 0.92)
        case "paintbrush": return Color(red: 0.90, green: 0.36, blue: 0.68)
        case "play.circle": return Color(red: 0.95, green: 0.36, blue: 0.36)
        case "slider.horizontal.3": return Color(red: 0.40, green: 0.36, blue: 0.92)
        case "moon.zzz": return Color(red: 0.32, green: 0.30, blue: 0.72)
        case "chart.bar": return Color(red: 0.22, green: 0.72, blue: 0.46)
        case "folder": return Color(red: 0.20, green: 0.60, blue: 0.90)
        case "arrow.down.circle": return Color(red: 0.16, green: 0.62, blue: 0.70)
        case "tag": return Color(red: 0.97, green: 0.64, blue: 0.16)
        case "square.and.arrow.up.on.square": return Color(red: 0.42, green: 0.50, blue: 0.62)
        case "sparkles": return Color(red: 0.66, green: 0.36, blue: 0.90)
        case "wifi": return Color(red: 0.20, green: 0.56, blue: 0.92)
        case "internaldrive": return Color(red: 0.50, green: 0.55, blue: 0.62)
        default: return EchoTheme.accent
        }
    }

    private func settingsRow(_ icon: String, _ title: String,
                             detail: String) -> some View {
        HStack(spacing: EchoSpace.m) {
            EchoGlyphTile(systemName: icon, tint: settingsTint(icon), side: 32)
            Text(LocalizedStringKey(title))
                .font(.body.weight(.medium))
            Spacer(minLength: EchoSpace.s)
            Text(detail).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

struct AppearanceSettingsView: View {
    @ObservedObject var model: AppModel
    /// 播放器样式（与播放页/迷你条同一份偏好，一处切换全同步）。
    @AppStorage(EchoPlayerStyle.storageKey)
    private var playerStyleRaw = EchoPlayerStyle.classic.rawValue
    private var playerStyle: EchoPlayerStyle {
        EchoPlayerStyle(rawValue: playerStyleRaw) ?? .classic
    }
    private var playerStyleBinding: Binding<EchoPlayerStyle> {
        Binding(get: { playerStyle },
                set: {
                    EchoCrashLog.breadcrumb("切换播放器样式 -> \($0.rawValue)")
                    playerStyleRaw = $0.rawValue
                })
    }
    @AppStorage("echonest.theme") private var theme = "system"
    @AppStorage("echonest.language") private var language = "system"
    var body: some View {
        Form {
            EchoSettingsHeader(title: "外观", detail: "主题、强调色与播放样式",
                               icon: "paintbrush.fill", colors: [.purple, .indigo])
            Section("主题") {
                Picker("外观", selection: $theme) {
                    Text("跟随系统").tag("system")
                    Text("浅色").tag("light")
                    Text("深色").tag("dark")
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            Section("强调色") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 64))], spacing: 12) {
                    ForEach(ThemeAccent.allCases, id: \.self) { accent in
                        let color = Color(red: accent.rgb.red, green: accent.rgb.green, blue: accent.rgb.blue)
                        let selected = model.themeAccent == accent
                        Button { model.themeAccent = accent } label: {
                            VStack(spacing: 6) {
                                Circle().fill(color)
                                    .frame(width: 44, height: 44)
                                    .overlay {
                                        if selected {
                                            Image(systemName: "checkmark").font(.headline.bold()).foregroundStyle(.white)
                                        }
                                    }
                                Text(accent.displayName).font(.caption)
                                    .foregroundStyle(selected ? .primary : .secondary)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityAddTraits(selected ? [.isSelected] : [])
                    }
                }
                .padding(.vertical, 8)
            }
            Section("播放器样式") {
                // 实时预览：当前歌曲封面 + 播放状态，黑胶会转、
                // 沉浸频谱会跳，与播放页/迷你条同步。
                EchoPlayerStylePreview(model: model, style: playerStyle)
                EchoPlayerStyleSelector(selection: playerStyleBinding)
                Text("切换后播放页和迷你播放器立即同步，重启保留。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("语言 / Language") {
                Picker("界面语言", selection: $language) {
                    Text("跟随系统").tag("system")
                    Text("简体中文").tag("zh-Hans")
                    Text("English").tag("en")
                }
                Text("切换后重启 App 生效。/ Restart the app to apply.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .scrollContentBackground(.hidden)
        .echoPage()
        .navigationTitle("外观")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct PlaybackSettingsView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Form {
            EchoSettingsHeader(title: "播放", detail: "音质、衔接与倍速",
                               icon: "play.circle.fill", colors: [.pink, .red])
            Section("播放") {
                Toggle("随机播放", isOn: $model.shuffle)
                Picker("循环", selection: $model.repeatMode) {
                    Text("关闭").tag(RepeatMode.off)
                    Text("列表循环").tag(RepeatMode.all)
                    Text("单曲循环").tag(RepeatMode.one)
                }
                Picker("倍速", selection: $model.playbackRate) {
                    ForEach([0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { rate in
                        Text("\(rate.formatted())×").tag(rate)
                    }
                }
            }
            Section("过渡") {
                Toggle("智能 AutoMix", isOn: $model.autoMixEnabled)
                Text("分析节拍、调性和能量，自动选混音点和淡化时长，下一首跳过前奏混入。本地和已下载歌曲完整分析；服务器和云盘歌曲尝试读直链分析，读不了时保守淡化。Apple Music 歌曲音量不受控，与其他来源之间单边淡化，两首都是 Apple Music 时只在尾奏点提前切换。")
                    .font(.footnote).foregroundStyle(.secondary)
                Picker("交叉淡入淡出", selection: $model.crossfadeSeconds) {
                    Text("关闭").tag(0.0)
                    ForEach([2.0, 4.0, 6.0, 8.0, 12.0], id: \.self) { sec in
                        Text("\(Int(sec)) 秒").tag(sec)
                    }
                }
                Toggle("无缝播放（预加载下一首）", isOn: $model.gaplessEnabled)
            }
            Section("音质") {
                HStack {
                    Label("串流音质", systemImage: "waveform")
                    Spacer()
                    Text("原始音质").foregroundStyle(.secondary)
                }
                Text("直接播放服务器原始文件，不转码、不降档；下载到本地的也是原始文件。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .echoFormBackdrop()
        .navigationTitle("播放设置")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct StorageSettingsView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Form {
            EchoSettingsHeader(title: "存储", detail: "缓存与下载管理",
                               icon: "internaldrive.fill", colors: [.orange, .pink])
            Section("封面缓存") {
                HStack {
                    Label("占用", systemImage: "photo.on.rectangle")
                    Spacer()
                    Text(ByteCountFormatter.string(
                        fromByteCount: model.coverCacheBytes, countStyle: .file))
                        .foregroundStyle(.secondary)
                }
                Button("清除封面缓存", role: .destructive) {
                    Task { await model.clearCoverCache() }
                }
                .disabled(model.coverCacheBytes == 0)
                Text("封面缓存在本机，重新打开不用再加载；超过 500 MB 自动清理最久没看的。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("音频缓存") {
                Toggle("缓存播放过的歌曲", isOn: $model.audioCacheEnabled)
                HStack {
                    Label("占用", systemImage: "music.note")
                    Spacer()
                    Text(ByteCountFormatter.string(
                        fromByteCount: model.audioCacheBytes, countStyle: .file))
                        .foregroundStyle(.secondary)
                }
                Picker("音频缓存上限", selection: $model.audioCacheMaxBytes) {
                    Text("500 MB").tag(Int64(500 * 1024 * 1024))
                    Text("1 GB").tag(Int64(1024 * 1024 * 1024))
                    Text("2 GB").tag(Int64(2 * 1024 * 1024 * 1024))
                    Text("5 GB").tag(Int64(5 * 1024 * 1024 * 1024))
                    Text("10 GB").tag(Int64(10 * 1024 * 1024 * 1024))
                }
                Button("清除音频缓存", role: .destructive) {
                    Task { await model.clearAudioCache() }
                }
                .disabled(model.audioCacheBytes == 0)
                Text("播过的歌缓存到本机，下次直接播本地文件；超过上限自动清理最久没播的。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("已下载") {
                HStack {
                    Label("下载歌曲", systemImage: "arrow.down.circle")
                    Spacer()
                    Text("\(model.downloadedTracks.count) 首")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .echoFormBackdrop()
        .navigationTitle("存储管理")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await model.refreshCoverCacheSize()
            await model.refreshAudioCacheSize()
        }
    }
}

/// 崩溃日志页：看 crash.log 全文，可分享、可清空。
struct CrashLogView: View {
    @State private var text = ""
    var body: some View {
        Form {
            Section {
                if text.isEmpty {
                    Text("暂无记录。").foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        Text(text)
                            .font(.footnote.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(minHeight: 320)
                }
            } footer: {
                Text("记录未捕获异常、异常退出和样式切换。闪退后把这份日志分享出来即可定位。")
            }
            Section {
                ShareLink(item: EchoCrashLog.fileURL) {
                    Label("分享崩溃日志", systemImage: "square.and.arrow.up")
                }
                .disabled(text.isEmpty)
                Button(role: .destructive) {
                    EchoCrashLog.clear()
                    text = ""
                } label: {
                    Label("清空日志", systemImage: "trash")
                }
                .disabled(text.isEmpty)
            }
        }
        .echoFormBackdrop()
        .navigationTitle("崩溃日志")
        .navigationBarTitleDisplayMode(.inline)
        .task { text = EchoCrashLog.read() }
    }
}

struct AboutSettingsView: View {
    @ObservedObject var model: AppModel
    @State private var showWelcome = false
    var body: some View {
        Form {
            Section {
                NavigationLink {
                    AboutView()
                } label: {
                    HStack(spacing: EchoSpace.m) {
                        AppLogoView(size: 30)
                        Text("关于 EchoNest")
                        Spacer()
                        Text("\(AboutView.currentVersion) build \(AboutView.currentBuild)")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            UpdateCheckSection()
            Section("诊断") {
                NavigationLink {
                    CrashLogView()
                } label: {
                    Label("崩溃日志", systemImage: "doc.text.magnifyingglass")
                }
            }
            Section("欢迎页") {
                Button {
                    showWelcome = true
                } label: {
                    Label("重新查看欢迎页", systemImage: "hand.wave")
                }
            }
        }
        .echoFormBackdrop()
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showWelcome) {
            OnboardingView(model: model, showSettings: .constant(false))
        }
    }
}

/// 音乐来源子页：服务器与云盘的添加/删除/扫描（原设置页内容下沉）。
struct SourcesSettingsView: View {
    @ObservedObject var model: AppModel
    // 单个 sheet + 单个确认框：多个呈现修饰符叠同一视图会互相吞掉，
    // 表现为点删除没反应。
    private enum SourceSheet: Identifiable {
        case addServer, addCloud, pickRoots(CloudAccount)
        var id: String {
            switch self {
            case .addServer: return "addServer"
            case .addCloud: return "addCloud"
            case .pickRoots(let account): return "pickRoots-\(account.id)"
            }
        }
    }
    private enum PendingDelete: Identifiable {
        case server(ServerAccount), cloud(CloudAccount)
        var id: String {
            switch self {
            case .server(let account): return "server-\(account.id)"
            case .cloud(let account): return "cloud-\(account.id)"
            }
        }
        var title: String {
            switch self {
            case .server: return "删除这台服务器？"
            case .cloud: return "删除这个云盘？"
            }
        }
        var message: String {
            switch self {
            case .server:
                return "会同步清掉这台服务器的曲库内容、我喜欢和最近播放里它的歌、队列里它的歌、封面与音频缓存、钥匙串凭证。本地歌曲和已下载到本地的歌不受影响。"
            case .cloud:
                return "会同步清掉这个云盘的曲库索引、我喜欢和最近播放里它的歌、队列里它的歌、封面与音频缓存、钥匙串凭证。本地歌曲和已下载到本地的歌不受影响。"
            }
        }
    }
    @State private var activeSheet: SourceSheet?
    @State private var pendingDelete: PendingDelete?

    var body: some View {
        Form {
            EchoSettingsHeader(title: "音乐来源", detail: "服务器、云盘与本地曲库",
                               icon: "server.rack", colors: [.blue, .teal])
            Section("曲库来源") {
                HStack {
                    Label("本地歌曲", systemImage: "folder")
                    Spacer()
                    Text("\(model.localTracks.count) 首").foregroundStyle(.secondary)
                }
                HStack {
                    Label("音乐服务器", systemImage: "server.rack")
                    Spacer()
                    Text(model.serverAccounts.isEmpty ? "未连接"
                         : "\(model.serverAccounts.count) 台")
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Label("云盘", systemImage: "cloud")
                    Spacer()
                    Text(model.cloudAccounts.isEmpty ? "未连接"
                         : "\(model.cloudAccounts.count) 个 · \(model.cloudTracks.count) 首")
                        .foregroundStyle(.secondary)
                }
                Text("本地和服务器共用同一套界面、搜索和播放队列。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("音乐服务器") {
                ForEach(model.serverAccounts) { account in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Label(account.name, systemImage: "server.rack")
                            Spacer()
                            Text(account.host).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Text("\(account.kind.displayName) · \(account.username) · \(account.baseURLString)")
                            .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                        HStack(spacing: 16) {
                            Button {
                                Task { await model.refreshLibrary() }
                            } label: {
                                Text("刷新曲库")
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            Button(role: .destructive) {
                                pendingDelete = .server(account)
                            } label: {
                                Text("删除")
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                        }
                        .buttonStyle(.borderless)
                        .font(.subheadline.weight(.medium))
                    }
                }
                .onDelete { offsets in
                    if let index = offsets.first, model.serverAccounts.indices.contains(index) {
                        pendingDelete = .server(model.serverAccounts[index])
                    }
                }
                Button { activeSheet = .addServer } label: {
                    Label("添加服务器", systemImage: "plus.circle")
                }
                if model.serverAccounts.count > 1 {
                    Toggle("主页按服务器分区", isOn: $model.groupHomeByServer)
                }
                Text(model.serverStatus).font(.footnote).foregroundStyle(.secondary)
                Text("可添加多台服务器同时在线（Subsonic / Navidrome / Jellyfin / Emby / 飞牛音乐 / Songloft / Audiobookshelf），曲库和搜索合并，歌曲会标记来自哪台；资料库里每台也有单独入口。飞牛音乐走 fnOS 私有接口，非官方，可能随系统更新失效。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("Apple Music") {
                HStack {
                    Label("Apple Music", systemImage: "music.note")
                    Spacer()
                    Text(model.appleMusicStatus)
                        .font(.footnote).foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                }
                Button {
                    Task { await model.authorizeAppleMusic() }
                } label: {
                    Label("授权 Apple Music", systemImage: "checkmark.shield")
                }
                Text("授权后可搜订阅曲库、播资料库和订阅歌曲，进同一套曲库/搜索/队列。播放走系统播放器，均衡器、淡入淡出、倍速对 Apple Music 歌曲不生效。需要 Apple Music 订阅（无订阅只能播资料库已有歌曲）。注意：自签安装可能缺 MusicKit entitlement，授权或播放会失败，那是签名限制不是账号问题。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("云盘") {
                ForEach(model.cloudAccounts) { account in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Label(account.name, systemImage: "cloud")
                            Spacer()
                            if model.scanningAccountIDs.contains(account.id) {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("\(account.lastScanCount) 首")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Text(account.isNative
                             ? "\(account.preset.name) · 目录 \(account.selectedRoots.count) 个"
                             : "\(account.preset.name) · \(account.baseURL?.host ?? "") · 目录 \(account.selectedRoots.count) 个")
                            .font(.footnote).foregroundStyle(.secondary)
                        HStack(spacing: 16) {
                            Button { activeSheet = .pickRoots(account) } label: {
                                Text("选择目录")
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            Button {
                                Task { await model.scanCloudAccount(account.id) }
                            } label: {
                                Text("重新扫描")
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            Button(role: .destructive) {
                                pendingDelete = .cloud(account)
                            } label: {
                                Text("删除")
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                        }
                        .buttonStyle(.borderless)
                        .font(.subheadline.weight(.medium))
                    }
                }
                .onDelete { offsets in
                    if let index = offsets.first, model.cloudAccounts.indices.contains(index) {
                        pendingDelete = .cloud(model.cloudAccounts[index])
                    }
                }
                Button { activeSheet = .addCloud } label: {
                    Label("添加云盘", systemImage: "plus.circle")
                }
                Text("坚果云、Nextcloud、群晖、AList 走 WebDAV 直连；阿里云盘、百度网盘、夸克、115、光鸭云盘、123 网盘可在 App 内登录自动获取凭证私有接口直连（非官方接口，可能失效或触发风控）；OneDrive、Google Drive 经 AList 桥接。连上后选目录，只扫选的目录进曲库和搜索。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                Text("密码只存在这台设备的钥匙串里，不上传。公网服务器要用 https，局域网可用 http。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .echoFormBackdrop()
        .navigationTitle("服务器与云盘")
        .navigationBarTitleDisplayMode(.inline)
        .alert(item: $pendingDelete) { pending in
            Alert(
                title: Text(pending.title),
                message: Text(pending.message),
                primaryButton: .destructive(Text("删除并清数据")) {
                    switch pending {
                    case .server(let account):
                        Task { await model.deleteServer(account) }
                    case .cloud(let account):
                        Task { await model.deleteCloudAccount(account) }
                    }
                },
                secondaryButton: .cancel(Text("取消")))
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .addServer:
                AddServerView(model: model)
            case .addCloud:
                AddCloudView(model: model)
            case .pickRoots(let account):
                CloudDirectoryPickerView(model: model, account: account)
            }
        }
    }
}
// MARK: - 添加服务器

struct AddServerView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var urlText = ""
    @State private var username = ""
    @State private var password = ""
    @State private var kind: ServerKind = .subsonic
    @State private var connecting = false
    @State private var attempted = false
    private var serverHint: String {
        switch kind {
        case .feiniu:
            return "飞牛音乐：地址填 fnOS 地址，如 http://192.168.1.10:5666（https 5667），账号密码填 fnOS 账号。走私有接口非官方，可能随 fnOS 更新失效。FN ID 中继地址（https://xxx.fnos.net）也能填。"
        case .emby:
            return "Emby：地址 http://IP:8096，账号密码填 Emby 账号（无密码可留空）。"
        case .songloft:
            return "Songloft：地址 http://IP:58091，账号密码填 Songloft 账号（默认 admin/admin）。"
        case .audiobookshelf:
            return "Audiobookshelf：地址 http://IP:13378，账号密码填 Audiobookshelf 账号。有声书按专辑、音频文件按曲目进曲库。"
        case .jellyfin:
            return "Jellyfin：地址 http://IP:8096，账号密码填 Jellyfin 账号（无密码可留空）。"
        default:
            return "可添加多台同时在线。Plex：地址 http://IP:32400，密码栏填 X-Plex-Token。SMB：地址 http://IP/共享名。NFS：地址 http://IP/导出路径，用户名随便填。密码只存在钥匙串。"
        }
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("服务器") {
                    Picker("类型", selection: $kind) {
                        ForEach(ServerKind.allCases.filter { $0 != .appleMusic }, id: \.self) { item in
                            Text(item.displayName).tag(item)
                        }
                    }
                    TextField("名称（可空，如 家里 / 公司）", text: $name)
                    TextField("https://music.example.com 或 http://192.168.1.10:4533",
                              text: $urlText)
                        .textContentType(.URL)
                        #if os(iOS)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                    TextField("用户名", text: $username)
                        .textContentType(.username)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                    SecureField(kind == .jellyfin || kind == .emby ? "密码（无密码账号可留空）" : "密码",
                                text: $password)
                        .textContentType(.password)
                }
                Section {
                    Button {
                        connecting = true
                        attempted = true
                        Task {
                            let ok = await model.addServer(
                                name: name, urlText: urlText,
                                username: username, password: password,
                                kind: kind)
                            connecting = false
                            if ok { dismiss() }
                        }
                    } label: {
                        if connecting {
                            HStack { ProgressView(); Text("正在测试连接…") }
                        } else {
                            Text("保存并测试连接").font(.headline)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                    }
                    .disabled(connecting || urlText.isEmpty || username.isEmpty)
                    Text(serverHint)
                        .font(.footnote).foregroundStyle(.secondary)
                    if attempted, !connecting, let error = model.errorMessage {
                        Text(error).foregroundStyle(.red)
                    }
                }
            }
            .echoFormBackdrop()
            .navigationTitle("添加服务器")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}

// MARK: - 添加云盘 / 选目录

struct AddCloudView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var preset = CloudDrivePreset.all[0]
    @State private var name = ""
    @State private var serverText = ""
    @State private var username = ""
    @State private var password = ""
    @State private var allowSelfSigned = false
    @State private var connecting = false
    @State private var createdAccount: CloudAccount?
    @State private var showingWebLogin = false
    @State private var attempted = false

    var body: some View {
        NavigationStack {
            Form {
                Section("云盘类型") {
                    Picker("类型", selection: $preset) {
                        ForEach(CloudDrivePreset.all) { item in
                            Text("\(item.name)（\(supportText(item.support))）").tag(item)
                        }
                    }
                    Text(preset.hint).font(.footnote).foregroundStyle(.secondary)
                }
                Section("连接") {
                    TextField("名称（可空）", text: $name)
                    if preset.isNative {
                        EmptyView() // 私有接口直连不用填地址，下面填 token / Cookie
                    } else if preset.fixedURL == nil {
                        TextField(preset.urlPlaceholder ?? "https://dav.example.com/dav/",
                                  text: $serverText)
                            .textContentType(.URL)
                            #if os(iOS)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            #endif
                            .autocorrectionDisabled()
                    } else {
                        HStack {
                            Text("地址")
                            Spacer()
                            Text(preset.fixedURL ?? "").foregroundStyle(.secondary)
                                .font(.footnote)
                        }
                    }
                    #if canImport(WebKit)
                    if let loginConfig = CloudWebLoginConfig.config(
                        for: preset, serverText: serverText) {
                        Button {
                            showingWebLogin = true
                        } label: {
                            Label(loginConfig.capturesCredential
                                  ? "在 App 内登录，自动获取"
                                  : "在 App 内打开网页登录",
                                  systemImage: "person.crop.circle.badge.checkmark")
                        }
                        .disabled(connecting)
                    } else if !preset.isNative {
                        Text("先填服务器地址，就能在 App 内打开它的网页登录生成应用密码。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    #endif
                    TextField(preset.usernameHint, text: $username)
                        .textContentType(.username)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                    SecureField(preset.passwordHint, text: $password)
                        .textContentType(.password)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                    if preset.isNative {
                        Text("只存在这台设备的钥匙串里，不上传、不进日志。非官方接口，可能随时失效或触发账号风控，失效后删掉重新添加。")
                            .font(.footnote).foregroundStyle(.orange)
                    } else {
                        Toggle("允许自签证书", isOn: $allowSelfSigned)
                    }
                    if allowSelfSigned && !preset.isNative {
                        Text("只对这个云盘的主机放行自签 https 证书。确认是自己的服务器再打开；自签云盘播放时整首下载到缓存再播。")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                }
                if attempted, !connecting, let error = model.errorMessage {
                    Section { Text(error).foregroundStyle(.red) }
                }
                Section {
                    Button {
                        connect()
                    } label: {
                        if connecting {
                            HStack { ProgressView(); Text("正在连接…") }
                        } else {
                            Text("连接并选择目录").font(.headline)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                    }
                    .disabled(connecting || password.isEmpty
                              || (!preset.isNative && username.isEmpty)
                              || (!preset.isNative && preset.fixedURL == nil
                                  && serverText.isEmpty))
                }
            }
            .echoFormBackdrop()
            .navigationTitle("添加云盘")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .sheet(item: $createdAccount) { account in
                CloudDirectoryPickerView(model: model, account: account) {
                    dismiss()
                }
                .onDisappear {
                    Task { await model.scanWholeDriveIfUnchosen(account.id) }
                }
            }
            #if canImport(WebKit)
            .sheet(isPresented: $showingWebLogin) {
                if let loginConfig = CloudWebLoginConfig.config(
                    for: preset, serverText: serverText) {
                    CloudWebLoginView(preset: preset, config: loginConfig) { credential in
                        // 自动获取到的凭证直接走连接验证，成功才进钥匙串；
                        // 失败留在表单里并显示错误，可改可重试。
                        password = credential
                        connect()
                    }
                }
            }
            #endif
        }
    }

    private func connect() {
        connecting = true
        attempted = true
        Task {
            let account = await model.addCloudAccount(
                preset: preset, name: name, serverText: serverText,
                username: username, password: password,
                allowSelfSigned: allowSelfSigned)
            connecting = false
            if let account { createdAccount = account }
        }
    }

    private func supportText(_ support: CloudDriveSupport) -> String {
        switch support {
        case .direct: return "直连"
        case .native: return "直连·私有接口"
        case .bridge: return "桥接"
        case .unsupported: return "暂不支持"
        }
    }
}

/// 选目录：可多选，只扫选的目录。浏览子目录时选择状态不丢。
struct CloudDirectoryPickerView: View {
    @ObservedObject var model: AppModel
    let account: CloudAccount
    var onDone: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<String> = []
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            CloudDirectoryListView(model: model, accountID: account.id,
                                   path: "", title: account.name,
                                   selected: $selected)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(selected.isEmpty ? "先选目录" : "完成并扫描（\(selected.count)）") {
                            Task {
                                await model.setCloudRoots(Array(selected), for: account.id)
                                dismiss()
                                onDone?()
                            }
                        }
                        .disabled(selected.isEmpty)
                    }
                }
        }
        .onAppear {
            if !loaded {
                loaded = true
                selected = Set(account.selectedRoots)
            }
        }
    }
}

struct CloudDirectoryListView: View {
    @ObservedObject var model: AppModel
    let accountID: String
    let path: String
    let title: String
    @Binding var selected: Set<String>
    @State private var entries: [WebDAVEntry] = []
    @State private var phase: EchoRemoteLoadPhase = .idle
    @State private var pager = EchoRemotePager()

    private var dirs: [WebDAVEntry] { entries.filter(\.isDirectory) }
    private var visibleDirs: [WebDAVEntry] { Array(pager.visibleSlice(dirs)) }

    var body: some View {
        List {
            Section {
                Button {
                    toggle(path)
                } label: {
                    HStack {
                        Image(systemName: selected.contains(path)
                              ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selected.contains(path)
                                                 ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        Text(path.isEmpty ? "整个云盘" : "选此目录（\(title)）")
                    }
                }
            } footer: {
                Text("勾选要加入曲库的目录，可多选；只扫描选的目录。选了上级目录就不用再选它的子目录。")
            }
            Section("子目录") {
                ForEach(Array(visibleDirs.enumerated()), id: \.element.id) { index, entry in
                    HStack {
                        Button {
                            toggle(entry.path)
                        } label: {
                            Image(systemName: selected.contains(entry.path)
                                  ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selected.contains(entry.path)
                                                 ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                                .font(.title3)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("选择 \(entry.name)")
                        .accessibilityAddTraits(selected.contains(entry.path) ? [.isSelected] : [])
                        NavigationLink {
                            CloudDirectoryListView(model: model, accountID: accountID,
                                                   path: entry.path, title: entry.name,
                                                   selected: $selected)
                        } label: {
                            Label(entry.name, systemImage: "folder")
                        }
                    }
                    .onAppear {
                        if pager.shouldLoadMore(at: index), pager.loadMore() {}
                    }
                }
                if pager.hasMore {
                    Button {
                        _ = pager.loadMore()
                    } label: {
                        Label("显示更多（还有 \(pager.remaining) 个目录）", systemImage: "arrow.down.circle")
                            .font(.subheadline)
                    }
                }
                if phase == .loaded && dirs.isEmpty {
                    Text("没有子目录").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .echoFormBackdrop()
        .navigationTitle(title)
        .overlay {
            switch phase {
            case .idle, .loading:
                ProgressView("正在打开云盘…")
            case .failed(let message):
                VStack(spacing: EchoSpace.m) {
                    EmptyState(icon: "cloud.slash", title: "打不开这个目录", message: message)
                    Button("重试") { Task { await load() } }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                }
            case .loaded:
                EmptyView()
            }
        }
        .task {
            if phase == .idle { await load() }
        }
    }

    private func load() async {
        phase = .loading
        do {
            let listed = try await EchoRemoteTimeout.run { [model, accountID, path] in
                try await model.cloudList(accountID: accountID, path: path)
            }
            guard !Task.isCancelled else { return }
            entries = listed
            pager.reset(total: listed.filter(\.isDirectory).count)
            phase = .loaded
        } catch {
            guard !Task.isCancelled, !AppModel.isCancellation(error) else { return }
            phase = .failed(EchoRemoteFailure.message(for: error, fallback: AppModel.humanError(error)))
        }
    }

    private func toggle(_ path: String) {
        if selected.contains(path) { selected.remove(path) }
        else { selected.insert(path) }
    }
}

#endif
