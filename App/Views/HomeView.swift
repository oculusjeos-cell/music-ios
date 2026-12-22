import MusicCore
import SwiftUI

struct HomeView: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @State private var picks: [Recommender.Pick] = []
    @State private var fresh: [Recommender.Pick] = []
    @State private var showsImport = false

    var body: some View {
        @Bindable var player = player
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if library.tracks.isEmpty { welcome } else {
                    mixCard(adventure: $player.adventure)
                    section("Made for right now", picks)
                    if !fresh.isEmpty { section("New to you", fresh) }
                }
            }
            .padding()
        }
        .navigationTitle("Home")
        .toolbar { NavigationLink { SettingsView() } label: { Label("Settings", systemImage: "gearshape") } }
        .sheet(isPresented: $showsImport) { NavigationStack { ImportView() } }
        .task(id: library.tracks.count) { refresh(); await findNew() }
        .refreshable { refresh(); await findNew() }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Bring your music over").font(.largeTitle.bold())
            Text("Import your Spotify playlists and liked songs. They play from Apple Music in the best quality it has, or from your own files.")
                .foregroundStyle(.secondary)
            Button { showsImport = true } label: { Text("Import music").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).controlSize(.large).fontWeight(.semibold)
        }
        .padding(.top, 60)
    }

    private func mixCard(adventure: Binding<Double>) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Your mix").font(.title.bold())
                    Text("Never ends. Learns from each play and skip.").font(.subheadline).foregroundStyle(.white.opacity(0.8))
                }
                Spacer()
                Button { player.setShuffle(false); player.startMix() } label: {
                    Image(systemName: "play.fill").font(.title2).foregroundStyle(.black).frame(width: 60, height: 60).background(.white, in: .circle)
                }
                .accessibilityLabel("Play your mix")
                .accessibilityIdentifier("playMix")
            }
            VStack(spacing: 4) {
                Slider(value: adventure, in: 0...1) { Text("How adventurous") } onEditingChanged: { if !$0 { refresh() } }
                    .tint(.white)
                HStack { Text("Favorites"); Spacer(); Text("Surprise me") }.font(.caption.weight(.medium)).foregroundStyle(.white.opacity(0.8))
            }
        }
        .padding(20)
        .background(LinearGradient(colors: [.accentColor, Color(red: 0.55, green: 0.12, blue: 0.45)], startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: .rect(cornerRadius: 24))
    }

    private func section(_ title: String, _ picks: [Recommender.Pick]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title2.bold())
            let tracks = picks.compactMap { library.byID[$0.trackID] }
            let reasons = Dictionary(picks.map { ($0.trackID, $0.reason) }, uniquingKeysWith: { a, _ in a })
            ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                TrackRow(track: track, note: "\(track.artist) \u{00B7} \(reasons[track.id] ?? "")") {
                    player.setShuffle(false)
                    player.play(tracks, startingAt: index, reasons: reasons)
                }
            }
        }
    }

    private func refresh() {
        let new = Set(library.allTracks.filter { !$0.inLibrary }.map(\.id))
        picks = library.recommender.picks(.init(count: 8, adventure: player.adventure, exclude: new))
        fresh = library.recommender.picks(.init(count: 8, adventure: 1, exclude: Set(library.tracks.map(\.id))))
    }

    private func findNew() async {
        guard !ProcessInfo.processInfo.arguments.contains("-uitest"), !library.tracks.isEmpty else { return }
        let base = library.recommender.picks(.init(count: 6, adventure: 0)).compactMap { library.byID[$0.trackID] }
        let matcher = SongMatcher(tracks: library.tracks)
        for track in await AppleMusic.discover(near: base) where matcher.match(SongReference(title: track.title, artist: track.artist)) == nil {
            library.add(track)
        }
        refresh()
    }
}
