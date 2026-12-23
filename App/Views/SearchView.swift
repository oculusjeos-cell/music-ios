import MusicCore
import SwiftUI

struct SearchView: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @State private var text = ""
    @State private var results: [Track] = []
    @State private var problem: String?

    private var mine: [Track] {
        text.isEmpty ? [] : Array(library.tracks.filter { "\($0.title) \($0.artist) \($0.album) \($0.genre ?? "")".localizedCaseInsensitiveContains(text) }.prefix(6))
    }

    var body: some View {
        List {
            if text.isEmpty, !library.topGenres.isEmpty {
                LazyVGrid(columns: [GridItem(spacing: 12), GridItem()], spacing: 12) {
                    ForEach(Array(library.topGenres.enumerated()), id: \.element) { index, genre in
                        Button { text = genre } label: {
                            Text(genre).font(.headline).foregroundStyle(.white).frame(maxWidth: .infinity, minHeight: 72, alignment: .bottomLeading).padding(12)
                                .background(Color(hue: Double(index) * 0.13 + 0.02, saturation: 0.65, brightness: 0.6).gradient, in: .rect(cornerRadius: 14))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .listRowSeparator(.hidden)
            }
            if !mine.isEmpty {
                Section("In your library") {
                    ForEach(mine) { track in TrackRow(track: track) { player.play([track]) } }
                }
            }
            if !results.isEmpty {
                Section("Apple Music") {
                    ForEach(results) { track in
                        // Searching alone never changes the library. Playing keeps the song so the app can learn from it.
                        SearchRow(track: track) { player.play([library.add(track)]) } save: {
                            var kept = track
                            kept.inLibrary = true
                            library.add(kept)
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if let problem, results.isEmpty, mine.isEmpty {
                ContentUnavailableView("Can't search Apple Music", systemImage: "wifi.slash", description: Text(problem))
            } else if text.isEmpty, library.topGenres.isEmpty {
                ContentUnavailableView("Find any song", systemImage: "magnifyingglass", description: Text("Search your library and Apple Music."))
            }
        }
        .navigationTitle("Search")
        .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Songs and artists")
        .task(id: text) {
            guard !text.isEmpty else { results = []; return }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            do {
                let found = try await AppleMusic.search(text)
                if !Task.isCancelled { results = found; problem = nil }
            } catch { if !Task.isCancelled { results = []; problem = AppleMusic.explain(error); DiagnosticLog.failed("search", error) } }
        }
    }
}

private struct SearchRow: View {
    @Environment(Library.self) private var library
    let track: Track
    let play: () -> Void
    let save: () -> Void

    var body: some View {
        let isSaved = library.tracks.contains { $0.appleID == track.appleID }
        HStack {
            Button(action: play) {
                HStack(spacing: 12) {
                    ArtView(track: track, size: 48, radius: 6)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title).lineLimit(1)
                        HStack(spacing: 5) {
                            QualityBadge(quality: track.quality)
                            Text(track.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            Button(action: save) { Image(systemName: isSaved ? "checkmark.circle.fill" : "plus.circle").font(.title3).frame(width: 44, height: 44) }
                .buttonStyle(.plain).foregroundStyle(isSaved ? Color.accentColor : .secondary).disabled(isSaved)
                .accessibilityLabel(isSaved ? "In your library" : "Add to library")
        }
    }
}
