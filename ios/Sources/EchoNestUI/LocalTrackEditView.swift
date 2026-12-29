import SwiftUI
import PlaybackCore
#if canImport(PhotosUI)
import PhotosUI
#endif
#if canImport(UIKit)
import UIKit
import UniformTypeIdentifiers
#endif

/// 本地歌编辑：歌名/歌手/专辑、自定义封面、歌词导入（歌词文件或粘贴文本）。
/// 保存后曲库/播放页/迷你条/锁屏同步，重启保留（覆盖层存沙盒）。
struct LocalTrackEditView: View {
    @ObservedObject var model: AppModel
    let track: Track
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var artist: String
    @State private var album: String
    @State private var lyricsText = ""
    @State private var coverData: Data?
    @State private var busy = false
    #if canImport(PhotosUI)
    @State private var photoItem: PhotosPickerItem?
    #endif

    init(model: AppModel, track: Track) {
        self.model = model
        self.track = track
        _title = State(initialValue: track.title)
        _artist = State(initialValue: track.artist)
        _album = State(initialValue: track.album ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("歌曲信息") {
                    HStack(spacing: 16) {
                        coverPreview
                        VStack(alignment: .leading, spacing: 4) {
                            Text(title.isEmpty ? track.title : title)
                                .font(.headline).lineLimit(2)
                            Text(artist.isEmpty ? track.artist : artist)
                                .font(.subheadline).foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    TextField("歌名", text: $title)
                    TextField("歌手", text: $artist)
                    TextField("专辑（可空）", text: $album)
                    Button("保存歌曲信息") {
                        Task {
                            busy = true
                            await model.editLocalMetadata(
                                track, title: title, artist: artist, album: album)
                            busy = false
                        }
                    }
                    .disabled(busy)
                    Text("字段留空恢复文件自带信息。")
                        .font(.footnote).foregroundStyle(.secondary)
                }

                Section("封面") {
                    #if canImport(PhotosUI)
                    PhotosPicker(selection: $photoItem, matching: .images) {
                        Label("从相册选图片", systemImage: "photo")
                    }
                    #endif
                    Button {
                        pickFile(types: [.image]) { url in
                            Task {
                                if let data = try? Data(contentsOf: url) {
                                    busy = true
                                    await model.setLocalCover(track, imageData: data)
                                    coverData = data
                                    busy = false
                                }
                            }
                        }
                    } label: {
                        Label("从文件选图片", systemImage: "folder")
                    }
                    Button(role: .destructive) {
                        Task {
                            busy = true
                            await model.removeLocalCover(track)
                            coverData = await model.coverData(for: track, size: 600)
                            busy = false
                        }
                    } label: {
                        Label("恢复原封面", systemImage: "arrow.uturn.backward")
                    }
                    .disabled(busy)
                }

                Section("歌词") {
                    Button {
                        pickFile(types: lyricsTypes) { url in
                            Task {
                                busy = true
                                await model.importLocalLyricsFile(track, fileURL: url)
                                lyricsText = await model.localLyricsText(track)
                                busy = false
                            }
                        }
                    } label: {
                        Label("导入歌词文件（LRC/YRC/QRC/TTML）", systemImage: "doc.text")
                    }
                    TextEditor(text: $lyricsText)
                        .frame(minHeight: 160)
                        .font(.footnote.monospaced())
                        .overlay(alignment: .topLeading) {
                            if lyricsText.isEmpty {
                                Text("粘贴歌词文本，带 [00:12.34] 时间戳可同步高亮；纯文本静态显示")
                                    .font(.footnote).foregroundStyle(.tertiary)
                                    .padding(.top, 8).padding(.leading, 5)
                                    .allowsHitTesting(false)
                            }
                        }
                    Button("保存歌词") {
                        Task {
                            busy = true
                            await model.importLocalLyrics(track, text: lyricsText)
                            busy = false
                        }
                    }
                    .disabled(busy || lyricsText.trimmingCharacters(
                        in: .whitespacesAndNewlines).isEmpty)
                    Button(role: .destructive) {
                        Task {
                            await model.deleteLocalLyrics(track)
                            lyricsText = ""
                        }
                    } label: {
                        Label("删除歌词", systemImage: "trash")
                    }
                }
            }
            .echoFormBackdrop()
            .navigationTitle("编辑歌曲")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .task {
                coverData = await model.coverData(for: track, size: 600)
                lyricsText = await model.localLyricsText(track)
            }
            #if canImport(PhotosUI)
            .onChange(of: photoItem) { _, item in
                guard let item else { return }
                Task {
                    busy = true
                    if let data = try? await item.loadTransferable(type: Data.self) {
                        await model.setLocalCover(track, imageData: data)
                        coverData = data
                    }
                    busy = false
                    // 选完复位：否则再次选同一张图时 selection 没变化，onChange 不触发。
                    photoItem = nil
                }
            }
            #endif
        }
    }

    @ViewBuilder
    private var coverPreview: some View {
        Color.clear
            .overlay {
                ZStack {
                    LinearGradient(
                        colors: [.indigo.opacity(0.75), .teal.opacity(0.75)],
                        startPoint: .topLeading, endPoint: .bottomTrailing)
                    #if canImport(UIKit)
                    if let coverData, let ui = UIImage(data: coverData) {
                        Image(uiImage: ui).resizable().scaledToFill()
                    } else {
                        Image(systemName: "music.note")
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    #else
                    Image(systemName: "music.note")
                        .foregroundStyle(.white.opacity(0.85))
                    #endif
                }
            }
            .frame(width: 72, height: 72)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var lyricsTypes: [UTType] {
        var types: [UTType] = [.plainText, .text, .xml]
        for ext in ["lrc", "yrc", "qrc", "ttml", "lys", "lyl", "lqe"] {
            if let type = UTType(filenameExtension: ext) { types.append(type) }
        }
        return types
    }

    private func pickFile(types: [UTType], onPick: @escaping (URL) -> Void) {
        #if canImport(UIKit)
        EditFilePicker.present(types: types, onPick: onPick)
        #endif
    }
}

#if canImport(UIKit)
/// 编辑页文件选择：asCopy 从顶层弹出（照本地导入能用的做法），
/// 不嵌 sheet 选择器，避免回调被吞。
final class EditFilePicker: NSObject, UIDocumentPickerDelegate {
    private static var retained: EditFilePicker?
    private let onPick: (URL) -> Void
    private init(onPick: @escaping (URL) -> Void) { self.onPick = onPick }

    static func present(types: [UTType], onPick: @escaping (URL) -> Void) {
        let picker = EditFilePicker(onPick: onPick)
        retained = picker
        let controller = UIDocumentPickerViewController(
            forOpeningContentTypes: types, asCopy: true)
        controller.allowsMultipleSelection = false
        controller.delegate = picker
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        var top = scenes.flatMap(\.windows).first(where: \.isKeyWindow)?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        guard let top else { retained = nil; return }
        top.present(controller, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController,
                        didPickDocumentsAt urls: [URL]) {
        let callback = onPick
        Self.retained = nil
        guard let url = urls.first else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { callback(url) }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        Self.retained = nil
    }
}
#endif
