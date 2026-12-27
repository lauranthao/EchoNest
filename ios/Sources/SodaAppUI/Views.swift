import Foundation
import PlaybackCore
#if canImport(SwiftUI)
import SwiftUI
import UniformTypeIdentifiers

public struct RootView: View {
    @StateObject private var model = AppModel()
    @State private var showPlayer = false

    public init() {}

    public var body: some View {
        TabView {
            SearchView(model: model)
                .tabItem { Label("搜索", systemImage: "magnifyingglass") }
            LocalView(model: model)
                .tabItem { Label("本地", systemImage: "folder") }
            SettingsView(model: model)
                .tabItem { Label("设置", systemImage: "gearshape") }
        }
        .safeAreaInset(edge: .bottom) {
            if let track = model.currentTrack {
                MiniPlayerBar(model: model, track: track) { showPlayer = true }
            }
        }
        .sheet(isPresented: $showPlayer) { PlayerView(model: model) }
        .task { await model.restore() }
    }
}

struct MiniPlayerBar: View {
    @ObservedObject var model: AppModel
    let track: Track
    let onTap: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onTap) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title).lineLimit(1).font(.subheadline.weight(.semibold))
                    Text(model.isPreparing ? "加载中…" : track.artist)
                        .lineLimit(1).font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            Button { Task { await model.toggle() } } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title3).frame(width: 44, height: 44)
            }
            Button { Task { await model.next() } } label: {
                Image(systemName: "forward.fill").frame(width: 44, height: 44)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(.bar)
    }
}

public struct PlayerView: View {
    @ObservedObject var model: AppModel
    public init(model: AppModel) { self.model = model }

    public var body: some View {
        VStack(spacing: 24) {
            Spacer()
            RoundedRectangle(cornerRadius: 20)
                .fill(.quaternary)
                .overlay(Image(systemName: "music.note").font(.system(size: 64)).foregroundStyle(.secondary))
                .aspectRatio(1, contentMode: .fit)
                .padding(.horizontal, 40)
                .scaleEffect(model.isPlaying ? 1 : 0.92)
                .animation(.spring(response: 0.4), value: model.isPlaying)
            VStack(spacing: 6) {
                Text(model.currentTrack?.title ?? "没在播放")
                    .font(.title3.weight(.bold)).lineLimit(2).multilineTextAlignment(.center)
                Text(model.currentTrack?.artist ?? "")
                    .foregroundStyle(.secondary).lineLimit(1)
                if model.isPreparing { ProgressView().padding(.top, 4) }
                if let error = model.errorMessage {
                    Text(error).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
                }
            }
            .padding(.horizontal, 32)
            HStack(spacing: 40) {
                Button { Task { await model.previous() } } label: {
                    Image(systemName: "backward.fill").font(.title).frame(width: 56, height: 56)
                }
                Button { Task { await model.toggle() } } label: {
                    Image(systemName: model.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 72))
                }
                Button { Task { await model.next() } } label: {
                    Image(systemName: "forward.fill").font(.title).frame(width: 56, height: 56)
                }
            }
            Spacer()
        }
    }
}

struct SearchView: View {
    @ObservedObject var model: AppModel
    @State private var query = ""

    var body: some View {
        NavigationStack {
            List {
                if model.isSearching { HStack { ProgressView(); Text("搜索中…") } }
                ForEach(model.searchResults) { track in
                    TrackRow(track: track, isCurrent: track.id == model.currentTrack?.id) {
                        Task { await model.play(track, in: model.searchResults) }
                    }
                }
            }
            .navigationTitle("搜索")
            .searchable(text: $query, prompt: "歌名或歌手")
            .onSubmit(of: .search) { Task { await model.search(query) } }
            .overlay {
                if model.searchResults.isEmpty && !model.isSearching {
                    EmptyState(icon: "magnifyingglass", title: "搜你的服务器和本地歌曲",
                               message: model.errorMessage ?? "输入歌名回车搜索")
                }
            }
        }
    }
}

struct LocalView: View {
    @ObservedObject var model: AppModel
    @State private var importing = false

    var body: some View {
        NavigationStack {
            List {
                ForEach(model.localTracks) { track in
                    TrackRow(track: track, isCurrent: track.id == model.currentTrack?.id) {
                        Task { await model.play(track, in: model.localTracks) }
                    }
                }
            }
            .navigationTitle("本地")
            .toolbar {
                Button { importing = true } label: { Label("导入", systemImage: "plus") }
            }
            .fileImporter(isPresented: $importing,
                          allowedContentTypes: [.audio, .mp3, .mpeg4Audio, .wav, .aiff],
                          allowsMultipleSelection: true) { result in
                if case let .success(urls) = result {
                    Task { await model.importLocal(urls) }
                }
            }
            .overlay {
                if model.localTracks.isEmpty {
                    EmptyState(icon: "folder", title: "还没有本地歌曲",
                               message: "点右上角 + 导入音频文件")
                }
            }
        }
    }
}

struct TrackRow: View {
    let track: Track
    let isCurrent: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title).lineLimit(1)
                        .fontWeight(isCurrent ? .bold : .regular)
                    Text(track.artist).lineLimit(1)
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if isCurrent { Image(systemName: "speaker.wave.2.fill").foregroundStyle(.tint) }
                if let duration = track.durationSeconds {
                    Text(String(format: "%d:%02d", duration / 60, duration % 60))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @State private var password = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("音乐服务器（Subsonic）") {
                    TextField("https://music.example.com", text: $model.serverURLText)
                        .textContentType(.URL)
                        #if os(iOS)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                    TextField("用户名", text: $model.usernameText)
                        .textContentType(.username)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                    SecureField("密码", text: $password)
                        .textContentType(.password)
                    Button("保存并测试连接") {
                        Task {
                            await model.saveAndTestServer(password: password)
                            password = ""
                        }
                    }
                    .disabled(model.serverURLText.isEmpty || model.usernameText.isEmpty || password.isEmpty)
                    if model.hasServer {
                        Button("删除服务器", role: .destructive) {
                            Task { await model.deleteServer() }
                        }
                    }
                    Text(model.serverStatus).font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    Text("密码只存在这台设备的钥匙串里，不上传。服务器要用 https，局域网 http 暂时不支持。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let error = model.errorMessage {
                    Section { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle("设置")
        }
    }
}
struct EmptyState: View {
    let icon: String
    let title: String
    let message: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.largeTitle).foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(message).font(.footnote).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(32)
    }
}
#endif
