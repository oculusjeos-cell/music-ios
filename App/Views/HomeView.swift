import MusicCore
import SwiftUI

struct HomeView: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(Importer.self) private var importer
    @Environment(NewReleases.self) private var releases
    @Environment(TasteStore.self) private var taste
    @State private var showsSources = false
    @State private var picks: [Recommender.Pick] = []
    @State private var fresh: [Recommender.Pick] = []
    @State private var showsImport = false

    var body: some View {
        @Bindable var player = player
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                ImportStatus()
                if library.tracks.isEmpty {
                    if library.playlists.allSatisfy(\.entries.isEmpty) { welcome } else { quickGrid }
                } else {
                    quickGrid
                    mixCard(adventure: $player.adventure)
                    stats
                    if !library.topGenres.isEmpty { genres }
                    if !releases.releases.isEmpty { newReleases }
                    shelf("Made for right now", picks)
                    recent
                    if !fresh.isEmpty { shelf("New to you", fresh) }
                }
            }
            .padding()
        }
        .navigationTitle("Home")
        .toolbar { NavigationLink(value: Navigator.Route.settings) { Label("Settings", systemImage: "gearshape") } }
        .sheet(isPresented: $showsImport) { NavigationStack { ImportView() } }
        .sheet(isPresented: $showsSources) { NavigationStack { TasteSourcesView() } }
        .task(id: taste.profile.lifetime.plays + taste.profile.month.songs.count) { await refresh() }
        .task(id: library.tracks.count) { await refresh(); await findNew() }
        .refreshable { await refresh(); await releases.refresh(from: library, now: true); await findNew() }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Bring your music over").font(.largeTitle.bold())
            Text("Log in once and all your playlists and liked songs come with you.").foregroundStyle(.secondary)
            SpotifyButton()
            Button("Other ways to add music") { showsImport = true }.frame(maxWidth: .infinity)
            if !importer.isUnfinished, let message = importer.message { Text(message).font(.subheadline).foregroundStyle(.secondary) }
        }
        .controlSize(.large).fontWeight(.semibold)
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
                Button { player.startMix() } label: {
                    Image(systemName: "play.fill").font(.title2).foregroundStyle(.black).frame(width: 60, height: 60).background(.white, in: .circle)
                }
                .accessibilityLabel("Play your mix")
                .accessibilityIdentifier("playMix")
            }
            VStack(spacing: 4) {
                Slider(value: adventure, in: 0...1) { Text("How adventurous") } onEditingChanged: { if !$0 { Task { await refresh() } } }
                    .tint(.white)
                HStack { Text("Favorites"); Spacer(); Text("Surprise me") }.font(.caption.weight(.medium)).foregroundStyle(.white.opacity(0.8))
            }
        }
        .padding(20)
        .background(LinearGradient(colors: [.accentColor, Color(red: 0.55, green: 0.12, blue: 0.45)], startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: .rect(cornerRadius: 24))
    }

    /// The playlists used most are one tap away at the top.
    private var quickGrid: some View {
        LazyVGrid(columns: [GridItem(spacing: 10), GridItem()], spacing: 10) {
            ForEach(library.playlists.filter { !$0.entries.isEmpty }.prefix(6)) { list in
                NavigationLink(value: Navigator.Route.playlist(list.id)) {
                    HStack(spacing: 10) {
                        PlaylistArt(list: list, size: 54, radius: 0)
                        Text(list.name).font(.subheadline.weight(.semibold)).lineLimit(2).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .background(.white.opacity(0.1)).clipShape(.rect(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var genres: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(library.topGenres, id: \.self) { genre in
                    Button("\(genre) mix") {
                        player.startMix(seeds: Array(library.tracks.filter { $0.genre == genre }.shuffled().prefix(10)))
                    }
                    .font(.subheadline.weight(.semibold)).buttonStyle(.bordered).buttonBorderShape(.capsule).tint(.primary)
                }
            }
        }
        .scrollIndicators(.hidden).scrollClipDisabled()
    }

    @ViewBuilder private var recent: some View {
        let tracks = library.recentTracks
        if !tracks.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Jump back in").font(.title2.bold())
                ForEach(Array(tracks.prefix(4).enumerated()), id: \.element.id) { index, track in
                    TrackRow(track: track) { player.play(tracks, startingAt: index) }
                }
            }
        }
    }

    /// A glance at the user's listening, or the way to bring it in.
    @ViewBuilder private var stats: some View {
        let month = taste.profile.month
        if taste.profile.isEmpty {
            Button { showsSources = true } label: { statsCard("Make it know your taste", "Bring your listening history from stats.fm or Spotify") }
                .buttonStyle(.plain).accessibilityIdentifier("connectTaste")
        } else {
            NavigationLink(value: Navigator.Route.stats) {
                statsCard("Your stats", month.artists.isEmpty ? "Your top songs and artists" : "Lately: " + month.artists.prefix(3).map(\.name).joined(separator: ", "))
            }
            .buttonStyle(.plain).accessibilityIdentifier("stats")
        }
    }

    private func statsCard(_ title: String, _ text: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "chart.bar.fill").font(.title3).foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
        }
        .padding(16).background(.white.opacity(0.1), in: .rect(cornerRadius: 16)).contentShape(.rect)
    }

    private var newReleases: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New from your artists").font(.title2.bold())
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(releases.releases.prefix(40)) { release in
                        NavigationLink(value: Navigator.Route.release(release)) {
                            CoverCard(track: release.cover, title: release.title,
                                      subtitle: "\(release.artist)\n\(release.date.formatted(.dateTime.month().day()))").frame(width: 150)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollIndicators(.hidden).scrollClipDisabled().scrollTargetBehavior(.viewAligned)
        }
    }

    private func shelf(_ title: String, _ picks: [Recommender.Pick]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title2.bold())
            let tracks = picks.compactMap { library.byID[$0.trackID] }
            let reasons = Dictionary(picks.map { ($0.trackID, $0.reason) }, uniquingKeysWith: { a, _ in a })
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                        Button {
                            player.play(tracks, startingAt: index, reasons: reasons)
                        } label: {
                            CoverCard(track: track, title: track.title, subtitle: "\(track.artist)\n\(reasons[track.id] ?? "")").frame(width: 150)
                        }
                        .buttonStyle(.plain)
                        .contextMenu { TrackActions(track: track) }
                    }
                }
                .scrollTargetLayout()
            }
            .scrollIndicators(.hidden).scrollClipDisabled().scrollTargetBehavior(.viewAligned)
        }
    }

    private func refresh() async {
        let listening = library.listening, adventure = player.adventure
        let found = await Task.detached(priority: .userInitiated) {
            // Favorites the user never saved are no strangers, so they may show up here but not under "New to you".
            let played = Set((listening.taste?.songs ?? [:]).keys), recommender = listening.recommender
            let new = Set(listening.tracks.filter { !$0.inLibrary }.map(\.id)).subtracting(played)
            let own = Set(listening.tracks.filter(\.inLibrary).map(\.id))
            return (recommender.picks(.init(count: 8, adventure: adventure, exclude: new)),
                    recommender.picks(.init(count: 8, adventure: 1, exclude: own.union(played))))
        }.value
        guard !Task.isCancelled else { return }
        (picks, fresh) = found
    }

    private func findNew() async {
        guard !ProcessInfo.processInfo.arguments.contains("-uitest"), !library.tracks.isEmpty else { return }
        let listening = library.listening
        let base = await Task.detached(priority: .utility) { listening.recommender.picks(.init(count: 10, adventure: 0.2)) }.value.compactMap { library.byID[$0.trackID] }
        let found = await AppleMusic.discover(near: base)
        let new = await Task.detached(priority: .utility) {
            let matcher = SongMatcher(tracks: listening.tracks.filter(\.inLibrary))
            return found.filter { matcher.match(SongReference(title: $0.title, artist: $0.artist)) == nil }
        }.value
        for track in new { library.add(track) }
        await refresh()
    }
}
