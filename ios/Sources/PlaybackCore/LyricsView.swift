import SwiftUI

/// Scrolling lyric list. The caller owns playback position and seeking,
/// so this view stays independent of any concrete player type:
/// pass the current position in seconds and handle taps via `onSeek`.
public struct LyricsView: View {
    private let lyrics: Lyrics
    private let currentTime: Double
    private let onSeek: (Double) -> Void

    public init(lyrics: Lyrics, currentTime: Double, onSeek: @escaping (Double) -> Void) {
        self.lyrics = lyrics
        self.currentTime = currentTime
        self.onSeek = onSeek
    }

    public var body: some View {
        let activeIndex = lyrics.activeLineIndex(at: currentTime)
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { index, line in
                        Text(line.text.isEmpty ? "♪" : line.text)
                            .font(.title3.weight(index == activeIndex ? .bold : .regular))
                            .foregroundStyle(index == activeIndex ? .primary : .secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .onTapGesture { onSeek(line.time) }
                            .id(index)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 40)
            }
            .onChange(of: activeIndex) { newIndex in
                guard let newIndex else { return }
                withAnimation(.easeInOut(duration: 0.35)) {
                    proxy.scrollTo(newIndex, anchor: .center)
                }
            }
        }
    }
}
