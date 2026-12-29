import AVKit
import MusicCore
import SwiftUI

struct NowPlayingView: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(Importer.self) private var importer
    @Environment(\.openDriveMode) private var openDriveMode
    @State private var panel = Panel.cover
    @State private var swipe = Swipe()
    /// Apple's list of who is on the song, for the popup behind its name.
    @State private var credits: (song: UUID, artists: [ArtistRef])?
    private enum Panel { case cover, lyrics, queue }

    var body: some View {
        let track = player.current
        VStack(spacing: 22) {
            Capsule().fill(.white.opacity(0.35)).frame(width: 40, height: 5).padding(.top, 10)
            if panel == .queue { QueueView() } else if panel == .lyrics, let track { LyricsView(track: track) } else {
                Spacer(minLength: 0)
                GeometryReader { space in
                    let side = min(space.size.width, space.size.height)
                    // Far enough apart that the covers beside this one are just off the screen.
                    let step = space.size.width + 36
                    SongPager(swipe: swipe, width: step) { song, isCurrent in
                        ArtView(track: song, size: side, radius: 20)
                            // Cast by a plain shape, which is much lighter to move than the shadow of a picture.
                            .background { RoundedRectangle(cornerRadius: 20).fill(Color.black.shadow(.drop(color: .black.opacity(0.4), radius: 30, y: 16))) }
                            .scaleEffect(isCurrent && !player.isPlaying ? 0.9 : 1)
                            .animation(.spring(duration: 0.45), value: player.isPlaying)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .modifier(SongSwipe(swipe: swipe, width: step))
                    .onTapGesture(count: 2) { if let track, !library.isLiked(track.id) { library.toggleLike(track) } }
                }
                .frame(maxHeight: 360)
                Spacer(minLength: 0)
            }
            if let track {
                HStack {
                    // The names move with the covers.
                    SongPager(swipe: swipe, width: 374, alignment: .leading) { song, isCurrent in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(song.title).font(.title2.bold()).lineLimit(isCurrent ? 2 : 1)
                            HStack(spacing: 5) {
                                Text(song.artist).font(.title3).lineLimit(1)
                                Image(systemName: "chevron.down").font(.caption2.bold())
                            }
                            .foregroundStyle(.white.opacity(0.7))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .clipped()
                    .accessibilityHidden(true)
                    // Lies over the names, so it stays still while they slide.
                    .overlay {
                        Menu { SongLinks(track: track, artists: credits?.song == track.id ? credits?.artists ?? [] : []) } label: { Color.clear.contentShape(.rect) }
                            .menuOrder(.fixed)
                            .accessibilityLabel([track.title, track.artist, player.reasons[track.id]].compactMap { $0 }.joined(separator: ", "))
                            .accessibilityHint("Shows its album and artists")
                            .accessibilityIdentifier("songTitle")
                    }
                    if player.isSuggestion(track) {
                        Button { withAnimation { player.keep(track) } } label: {
                            Image(systemName: "plus.circle.fill").font(.title2).foregroundStyle(Color.accentColor).frame(width: 44, height: 48)
                        }
                        .accessibilityLabel("Add to \(player.keepName)")
                        .accessibilityIdentifier("keep")
                    }
                    Button { library.toggleLike(track) } label: {
                        Image(systemName: library.isLiked(track.id) ? "heart.fill" : "heart").font(.title2).frame(width: 48, height: 48)
                    }
                    .accessibilityLabel(library.isLiked(track.id) ? "Unlike" : "Like")
                    .accessibilityIdentifier("like")
                    TrackMenu(track: track)
                }
                if let reason = player.reasons[track.id] {
                    // On its own line, because beside the buttons it was cut off.
                    Label(reason, systemImage: "sparkles").font(.caption).lineLimit(1).minimumScaleFactor(0.8)
                        .foregroundStyle(player.isSuggestion(track) ? Color.accentColor : .white.opacity(0.7))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, -16)
                        .accessibilityHidden(true)
                }
                SongProgress(track: track)
            }
            controls
            HStack {
                OutputButton()
                Spacer(minLength: 8)
                Button(action: openDriveMode) { Image(systemName: "steeringwheel").font(.title3).frame(width: 44, height: 44) }
                    .accessibilityLabel("Drive mode")
                panelButton("Lyrics", "quote.bubble", .lyrics)
                panelButton("Queue", "list.bullet", .queue)
            }
        }
        .padding(.horizontal, 26).padding(.bottom, 12)
        .foregroundStyle(.white).tint(.white)
        .sensoryFeedback(.impact(weight: .light), trigger: player.isPlaying)
        .sensoryFeedback(.success, trigger: track.map { library.isLiked($0.id) } ?? false) { _, liked in liked }
        .background {
            ArtBackdrop(track: track)
        }
        .task(id: track?.id) {
            guard let track else { return }
            // Songs skipped past aren't looked up.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let artists = await ArtistPage.credits(for: track)
            if !Task.isCancelled { credits = (track.id, artists) }
            await importer.fixAlbum(of: track)
        }
    }

    private func panelButton(_ name: String, _ icon: String, _ target: Panel) -> some View {
        Button { withAnimation { panel = panel == target ? .cover : target } } label: { Image(systemName: icon).font(.title3).frame(width: 44, height: 44) }
            .foregroundStyle(panel == target ? Color.accentColor : .white)
            .accessibilityLabel(name)
    }

    private var shuffleName: String {
        switch player.shuffleMode {
        case .off: "Shuffle off"
        case .on: "Shuffle on"
        case .smart: "Smart shuffle on"
        }
    }

    private var controls: some View {
        HStack {
            Button { withAnimation { player.nextShuffleMode() } } label: {
                Image(systemName: "shuffle").font(.title3)
                    .overlay(alignment: .topTrailing) {
                        if player.shuffleMode == .smart { Image(systemName: "sparkles").font(.caption.bold()).offset(x: 11, y: -8).transition(.scale.combined(with: .opacity)) }
                    }
                    .frame(width: 44, height: 56)
            }
            .foregroundStyle(player.shuffleMode == .off ? .white : Color.accentColor)
            .accessibilityLabel(shuffleName)
            .sensoryFeedback(.selection, trigger: player.shuffleMode)
            Spacer()
            Button { player.previous() } label: { Image(systemName: "backward.fill").font(.title).frame(width: 56, height: 56) }
                .accessibilityLabel("Previous song")
            Spacer()
            Button { player.toggle() } label: {
                Group { if player.isLoading { ProgressView().tint(.black) } else { Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.largeTitle) } }
                    .foregroundStyle(.black).frame(width: 76, height: 76).background(.white, in: .circle)
            }
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            Spacer()
            Button { player.next() } label: { Image(systemName: "forward.fill").font(.title).frame(width: 56, height: 56) }
                .accessibilityLabel("Next song")
            Spacer()
            Button {
                let all = RepeatMode.allCases
                player.setRepeat(all[(all.firstIndex(of: player.queue.repeatMode)! + 1) % all.count])
            } label: { Image(systemName: player.queue.repeatMode == .one ? "repeat.1" : "repeat").font(.title3).frame(width: 44, height: 56) }
                .foregroundStyle(player.queue.repeatMode == .off ? .white : Color.accentColor)
                .accessibilityLabel("Repeat \(player.queue.repeatMode.rawValue)")
        }
    }
}

/// Where the song is, and a way to move in it. On its own, so the rest of the screen isn't redrawn as time passes.
private struct SongProgress: View {
    @Environment(Player.self) private var player
    let track: Track
    @State private var dragged: Double?

    var body: some View {
        VStack(spacing: 2) {
            Slider(value: Binding { min(dragged ?? player.time, max(track.duration, 1)) } set: { dragged = $0 }, in: 0...max(track.duration, 1)) {
                Text("Position")
            } onEditingChanged: { editing in
                if !editing, let to = dragged { player.seek(to: to); dragged = nil }
            }
            HStack { Text(clock(dragged ?? player.time)); Spacer(); Text("-" + clock(track.duration - (dragged ?? player.time))) }
                .font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.7))
        }
    }
}

private struct QueueView: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player

    var body: some View {
        List {
            Section {
                if let note = player.smartNote {
                    Text(note).font(.caption).foregroundStyle(.white.opacity(0.7)).listRowBackground(Color.clear)
                }
                ForEach(Array(player.queue.upNext.enumerated()), id: \.offset) { offset, id in
                    if let track = library.byID[id] {
                        Button { player.skip(to: offset) } label: {
                            HStack(spacing: 12) {
                                ArtView(track: track, size: 44, radius: 6)
                                VStack(alignment: .leading) {
                                    Text(track.title).lineLimit(1)
                                    if player.isSuggestion(track) {
                                        HStack(spacing: 4) { Image(systemName: "sparkles"); Text("New: \(track.artist)").lineLimit(1) }
                                            .font(.caption).foregroundStyle(Color.accentColor)
                                    } else {
                                        Text(player.reasons[id] ?? track.artist).font(.caption).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 0)
                                if player.isSuggestion(track) {
                                    Button { withAnimation { player.keep(track) } } label: {
                                        Image(systemName: "plus.circle").font(.title3).foregroundStyle(Color.accentColor).frame(width: 44, height: 44)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Add \(track.title) to \(player.keepName)")
                                }
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .onDelete { offsets in offsets.sorted(by: >).forEach(player.removeUpNext) }
                .onMove { from, to in if let first = from.first { player.moveUpNext(from: first, to: to) } }
                .listRowBackground(Color.clear)
            } header: {
                HStack {
                    Text("Up next")
                    Spacer()
                    if player.shuffleMode != .off {
                        Label(player.shuffleMode == .smart ? "Smart shuffle" : "Shuffle", systemImage: player.shuffleMode == .smart ? "sparkles" : "shuffle").font(.caption)
                    }
                }
            }
        }
        .listStyle(.plain).scrollContentBackground(.hidden)
    }
}

/// What the music is playing on and how good it sounds there. A tap opens the system's list of devices to switch to.
private struct OutputButton: View {
    @Environment(AudioOutput.self) private var output
    @Environment(Player.self) private var player

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: output.device.icon).font(.title3).frame(minWidth: 26)
                .contentTransition(.symbolEffect(.replace))
            VStack(alignment: .leading, spacing: 1) {
                Text(output.device.name).font(.subheadline.weight(.semibold)).lineLimit(1).accessibilityIdentifier("outputDevice")
                if let quality = player.liveQuality { Text(quality).font(.caption).foregroundStyle(.white.opacity(0.7)).lineLimit(1) }
            }
        }
        .foregroundStyle(output.device.isThisPhone ? .white : Color.accentColor)
        .frame(minHeight: 44)
        .contentShape(.rect)
        .overlay { RoutePicker() }
        .animation(.default, value: output.device)
    }
}

/// The system's own button for choosing a device. It is see-through and lies over ours, because only it can open the list.
private struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .clear
        view.activeTintColor = .clear
        view.accessibilityLabel = "Choose where the music plays"
        return view
    }
    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}
