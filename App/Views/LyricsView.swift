import MusicCore
import SwiftUI

/// The words of the song, moving along with it. A tap on a line jumps there.
struct LyricsView: View {
    @Environment(Player.self) private var player
    let track: Track
    @State private var answer: LyricsSource.Answer?
    @State private var line: Int?
    /// While the user reads ahead, the words stay where they were put.
    @State private var followsAgain = Date.distantPast

    var body: some View {
        Group {
            switch answer {
            case nil: ProgressView().tint(.white)
            case .found(let lyrics)? where !lyrics.lines.isEmpty: words(lyrics)
            case .found?: note("Instrumental", "This song has no words.")
            case LyricsSource.Answer.none?: note("No lyrics yet", "Nobody has added the words for this song.")
            case .offline?: note("Can't load lyrics", "Check your connection.")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: track.id) {
            answer = nil
            line = nil
            followsAgain = .distantPast
            let found = await LyricsSource.lyrics(for: track)
            guard !Task.isCancelled else { return }
            answer = found
            guard case .found(let lyrics) = found, lyrics.isTimed else { return }
            while !Task.isCancelled {
                // A touch early, because a line that lights up late feels wrong.
                let now = lyrics.index(at: player.livePosition + 0.2)
                if now != line { line = now }
                try? await Task.sleep(for: .milliseconds(120))
            }
        }
    }

    private func note(_ title: String, _ text: String) -> some View {
        VStack(spacing: 6) {
            Text(title).font(.title3.bold())
            Text(text).font(.subheadline).foregroundStyle(.white.opacity(0.7))
        }
    }

    private func words(_ lyrics: Lyrics) -> some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: lyrics.isTimed ? 18 : 8) {
                    ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { index, words in
                        if let time = words.time {
                            Button { followsAgain = .distantPast; line = index; player.seek(to: time) } label: {
                                Text(words.text.isEmpty ? "♪" : words.text).font(.title2.bold()).multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .opacity(index == line ? 1 : 0.4)
                            .animation(.easeOut(duration: 0.25), value: line)
                            .id(index)
                        } else {
                            Text(words.text.isEmpty ? " " : words.text).font(.title3.weight(.semibold)).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(.vertical, 60)
            }
            .scrollIndicators(.hidden)
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.1), .init(color: .black, location: 0.9), .init(color: .clear, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
            .onScrollPhaseChange { _, phase in if phase == .interacting { followsAgain = Date(timeIntervalSinceNow: 4) } }
            .onChange(of: line, initial: true) { old, new in
                guard let new, Date() > followsAgain else { return }
                withAnimation(old == nil ? nil : .smooth(duration: 0.45)) { reader.scrollTo(new, anchor: UnitPoint(x: 0, y: 0.35)) }
            }
        }
        .accessibilityIdentifier("lyrics")
    }
}
