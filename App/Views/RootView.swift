import MusicCore
import SwiftUI

struct RootView: View {
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    @State private var showsPlayer = false

    var body: some View {
        TabView {
            Tab("Home", systemImage: "house.fill") { NavigationStack { HomeView() } }
            Tab("Library", systemImage: "square.stack.fill") { NavigationStack { LibraryView() } }
            Tab(role: .search) { NavigationStack { SearchView() } }
        }
        .modifier(MiniPlayerBar(isShown: player.current != nil) { showsPlayer = player.current != nil })
        .sheet(isPresented: $showsPlayer) { NowPlayingView().modifier(PlayProblem(isOnTop: true)) }
        .modifier(PlayProblem(isOnTop: !showsPlayer))
        .alert("Your library couldn't be read", isPresented: .constant(library.loadError != nil)) {} message: {
            Text("Nothing was deleted. Update the app and open it again.\n\(library.loadError ?? "")")
        }
    }
}

/// Says why a song can't play, on the screen in front. From behind the open player it would close the player.
private struct PlayProblem: ViewModifier {
    @Environment(Player.self) private var player
    let isOnTop: Bool

    func body(content: Content) -> some View {
        content.alert("Can't play that", isPresented: Binding { isOnTop && player.errorMessage != nil } set: { if !$0, isOnTop { player.errorMessage = nil } }) {
            Button("OK") {}
        } message: { Text(player.errorMessage ?? "") }
    }
}

/// Shows the small player only once something plays, where the system allows hiding it.
private struct MiniPlayerBar: ViewModifier {
    let isShown: Bool
    let open: () -> Void

    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: isShown) { MiniPlayer(open: open) }
        } else {
            content.tabViewBottomAccessory { MiniPlayer(open: open) }
        }
    }
}

struct MiniPlayer: View {
    @Environment(Player.self) private var player
    @Environment(AudioOutput.self) private var output
    let open: () -> Void
    @State private var swipe: CGFloat = 0

    @ViewBuilder private var songs: some View {
        if player.current == nil {
            row(nil)
        } else {
            SongPager(swipe: swipe, width: 280, alignment: .leading) { song, _ in row(song) }.clipped()
        }
    }

    private func row(_ song: Track?) -> some View {
        HStack(spacing: 10) {
            ArtView(track: song, size: 32, radius: 6)
            VStack(alignment: .leading, spacing: 0) {
                Text(song?.title ?? "Nothing playing").font(.subheadline.weight(.semibold)).lineLimit(1)
                if let artist = song?.artist {
                    HStack(spacing: 4) {
                        if !output.device.isThisPhone {
                            Image(systemName: output.device.icon).foregroundStyle(Color.accentColor).accessibilityLabel("Playing on \(output.device.name)")
                        }
                        Text(artist).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .font(.caption)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
        .contentShape(.rect)
    }

    var body: some View {
        HStack(spacing: 10) {
            Button(action: open) { songs }
                .buttonStyle(.plain)
                .accessibilityIdentifier("miniPlayer")
            if player.isLoading { ProgressView().frame(width: 40) } else {
                Button { player.toggle() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.title3).frame(width: 40, height: 40)
                }
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            }
            Button { player.next() } label: { Image(systemName: "forward.fill").frame(width: 36, height: 40) }
                .accessibilityLabel("Next song")
        }
        .tint(.primary)
        .padding(.horizontal, 14)
        .frame(maxHeight: .infinity)
        .overlay(alignment: .bottom) {
            if player.current != nil { ProgressLine().padding(.horizontal, 22).padding(.bottom, 3) }
        }
        // Swiping the bar changes songs, so it works with one thumb.
        .modifier(SongSwipe(swipe: $swipe, width: 280))
        .sensoryFeedback(.impact(weight: .light), trigger: player.current?.id)
        .disabled(player.current == nil)
    }
}
