import SwiftUI
import PlaybackCore
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Cover Flow（专辑封面横滑）
// 几何照经典 Cover Flow：居中封面正对观众，两侧转 66° 朝向居中并重叠，
// 地面倒影渐隐。拖动连续跟手，松手按速度滑行落到最近一张，
// 点两侧封面滑到居中，点居中封面进专辑，居中封面右上角可直接播放整张。

private struct CoverFlowGeometry {
    static let reflectionRatio: CGFloat = 0.42
    static let sideAngle: Double = 66
    static let sideScale: CGFloat = 0.9
    static let firstGap: CGFloat = 0.62
    static let step: CGFloat = 0.25

    let side: CGFloat
    let centerY: CGFloat
    let reach: Int

    init(size: CGSize) {
        side = min(400, max(60, min(size.height * 0.56, size.width * 0.62)))
        centerY = max(side / 2 + 8, size.height * 0.42)
        let slots = (size.width / 2 / side - Self.firstGap) / Self.step
        reach = max(2, Int(slots.rounded(.up)) + 2)
    }

    func x(_ distance: CGFloat) -> CGFloat {
        let near = min(1, max(-1, distance))
        return (near * Self.firstGap + (distance - near) * Self.step) * side
    }

    /// 手指移动多少距离换一张封面。
    var dragStep: CGFloat { side * 0.42 }

    func angle(_ distance: CGFloat) -> Double {
        -Double(min(1, max(-1, distance))) * Self.sideAngle
    }

    func scale(_ distance: CGFloat) -> CGFloat {
        1 - abs(min(1, max(-1, distance))) * (1 - Self.sideScale)
    }

    func dimming(_ distance: CGFloat) -> Double {
        let d = abs(distance)
        return Double(min(0.6, min(1, d) * 0.16 + max(0, d - 1) * 0.05))
    }

    func visible(around position: CGFloat, count: Int) -> Range<Int> {
        guard count > 0 else { return 0..<0 }
        let middle = min(count - 1, max(0, Int(position.rounded())))
        return max(0, middle - reach)..<min(count, middle + reach + 1)
    }
}

struct CoverFlowAlbumsView: View {
    @ObservedObject var model: AppModel
    @Environment(\.echoNavigate) private var navigate
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var position: CGFloat = 0
    @State private var dragOrigin: CGFloat?
    @State private var lastTickIndex = 0
    @State private var placed = false

    /// 全部专辑按 id 去重（服务器/本地/云盘合并后可能重复）。
    private var albums: [Album] {
        var seen = Set<String>()
        return model.allAlbums.filter { seen.insert($0.id).inserted }
    }

    /// 深色黑地面，浅色白地面。
    private var floor: Color { colorScheme == .dark ? .black : .white }

    var body: some View {
        GeometryReader { proxy in
            let geometry = CoverFlowGeometry(size: proxy.size)
            ZStack(alignment: .top) {
                floor.ignoresSafeArea()
                if albums.isEmpty {
                    emptyState
                } else {
                    stage(geometry: geometry, size: proxy.size)
                    caption(geometry: geometry, width: proxy.size.width)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .contentShape(Rectangle())
            .gesture(drag(geometry))
        }
        .navigationTitle("Cover Flow")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { place() }
        .accessibilityElement(children: .contain)
        .accessibilityAdjustableAction { direction in
            move(to: position.rounded() + (direction == .increment ? 1 : -1))
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "opticaldisc")
                .font(.system(size: 40, weight: .regular))
                .foregroundStyle(.secondary)
            Text("暂无专辑")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.secondary)
            Text("连接音乐服务器或导入本地歌曲后，专辑封面会出现在这里")
                .font(.footnote).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func stage(geometry: CoverFlowGeometry, size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(geometry.visible(around: position, count: albums.count)), id: \.self) { index in
                let album = albums[index]
                let distance = CGFloat(index) - position
                cover(album: album, index: index, distance: distance, geometry: geometry)
                    .offset(x: size.width / 2 - geometry.side / 2 + geometry.x(distance),
                            y: geometry.centerY - geometry.side / 2)
                    .zIndex(-Double(abs(distance)))
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    private func cover(album: Album, index: Int, distance: CGFloat,
                       geometry: CoverFlowGeometry) -> some View {
        VStack(spacing: 1) {
            AlbumCoverView(model: model, album: album, cornerRadius: 2)
                .frame(width: geometry.side, height: geometry.side)
                .overlay(floor.opacity(geometry.dimming(distance)).allowsHitTesting(false))
                .overlay(alignment: .topTrailing) {
                    if abs(distance) < 0.5 {
                        playButton(album: album)
                            .opacity(Double(1 - abs(distance) * 2))
                    }
                }
            // 地面倒影：封面上下翻转，渐隐进地面。
            AlbumCoverView(model: model, album: album, cornerRadius: 2)
                .frame(width: geometry.side, height: geometry.side)
                .scaleEffect(x: 1, y: -1)
                .frame(width: geometry.side,
                       height: geometry.side * CoverFlowGeometry.reflectionRatio,
                       alignment: .top)
                .clipped()
                .overlay {
                    LinearGradient(colors: [floor.opacity(0.55), floor],
                                   startPoint: .top, endPoint: .bottom)
                }
                .allowsHitTesting(false)
        }
        .frame(width: geometry.side)
        .background(floor)
        .scaleEffect(geometry.scale(distance))
        .rotation3DEffect(.degrees(geometry.angle(distance)),
                          axis: (x: 0, y: 1, z: 0),
                          anchor: .center,
                          perspective: 0.24)
        .contentShape(Rectangle())
        .onTapGesture { tap(index) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(album.title)，\(album.artist)"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { tap(index) }
    }

    private func playButton(album: Album) -> some View {
        Button {
            Task {
                let tracks = await model.albumTracks(album)
                if let first = tracks.first {
                    await model.play(first, in: tracks)
                }
            }
        } label: {
            Image(systemName: "play.circle.fill")
                .font(.system(size: 34))
                .foregroundStyle(.white, .black.opacity(0.35))
                .shadow(color: .black.opacity(0.25), radius: 4, y: 1)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("播放专辑 \(album.title)")
    }

    /// 居中封面下方的专辑名/歌手，跟随滑动逐张切换。
    private func caption(geometry: CoverFlowGeometry, width: CGFloat) -> some View {
        let index = min(albums.count - 1, max(0, Int(position.rounded())))
        let album = albums[index]
        return VStack(spacing: 2) {
            Text(album.title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Text(captionSubtitle(album))
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: max(0, width - 160))
        .padding(.top, geometry.centerY + geometry.side / 2
                 + geometry.side * CoverFlowGeometry.reflectionRatio + 14)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }

    private func captionSubtitle(_ album: Album) -> String {
        var parts = [album.artist]
        if let year = album.year { parts.append(String(year)) }
        if let count = album.songCount { parts.append("\(count) 首") }
        return parts.joined(separator: " · ")
    }

    // MARK: - 手势与落点

    private var lastIndex: CGFloat { CGFloat(max(0, albums.count - 1)) }

    private func place() {
        guard !placed else { return }
        placed = true
        // 正在播放的专辑先居中，否则从第一张开始。
        if let currentAlbumID = model.currentTrack?.albumID,
           let index = albums.firstIndex(where: { $0.sourceAlbumID == currentAlbumID }) {
            position = CGFloat(index)
            lastTickIndex = index
        }
    }

    private func tap(_ index: Int) {
        guard albums.indices.contains(index) else { return }
        if abs(position - CGFloat(index)) < 0.5 {
            navigate(.album(albums[index]))
        } else {
            move(to: CGFloat(index))
        }
    }

    private func drag(_ geometry: CoverFlowGeometry) -> some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in
                let origin = dragOrigin ?? position
                dragOrigin = origin
                follow(origin - value.translation.width / geometry.dragStep)
            }
            .onEnded { value in
                dragOrigin = nil
                // SwiftUI 预测松手后 0.25 秒的位置，据此算释放速度滑行。
                let velocity = -(value.predictedEndTranslation.width
                                 - value.translation.width) / geometry.dragStep / 0.25
                move(to: (position + velocity * 0.22).rounded(), velocity: velocity)
            }
    }

    /// 超出两端时跟手变钝（橡皮筋）。
    private func follow(_ next: CGFloat) {
        let bounded = min(lastIndex, max(0, next))
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            position = bounded + (next - bounded) * 0.25
        }
        tick()
    }

    private func move(to target: CGFloat, velocity: CGFloat = 0) {
        let target = min(lastIndex, max(0, target))
        let distance = target - position
        guard distance != 0 else { position = target; return }
        if reduceMotion {
            follow(target)
            return
        }
        // 临界阻尼弹簧：不越过目标封面来回摆。
        let frequency: Double = abs(distance) > 4 ? 7 : 10
        let initial = max(-frequency, min(frequency, Double(velocity / distance)))
        withAnimation(.interpolatingSpring(mass: 1, stiffness: frequency * frequency,
                                           damping: 2 * frequency,
                                           initialVelocity: initial)) {
            position = target
        }
        tick()
    }

    /// 封面过中心时轻震一下；手指停在两张之间不重复震。
    private func tick() {
        guard !albums.isEmpty else { return }
        let index = min(albums.count - 1, max(0, Int(position.rounded())))
        guard index != lastTickIndex, abs(position - CGFloat(lastTickIndex)) > 0.55 else { return }
        lastTickIndex = index
        #if canImport(UIKit)
        UISelectionFeedbackGenerator().selectionChanged()
        #endif
    }
}
