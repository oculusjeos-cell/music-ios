import AVKit
import MusicCore
import SwiftUI

struct NowPlayingView: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(\.openDriveMode) private var openDriveMode
    @State private var panel = Panel.cover
    @State private var swipe: CGFloat = 0
    private enum Panel { case cover, lyrics, queue }

    var body: some View {
        let track = player.current
        VStack(spacing: 22) {
            Capsule().fill(.white.opacity(0.35)).frame(width: 40, height: 5).padding(.top, 10)
            if panel == .queue { QueueView() } else if panel == .lyrics, let track { LyricsView(track: track) } else {
                Spacer(minLength: 0)
                GeometryReader { space in
                    let side = min(space.size.width, space.size.height)
                    ArtView(track: track, size: side, radius: 20)
                        .shadow(color: .black.opacity(0.4), radius: 30, y: 16)
                        .scaleEffect(player.isPlaying ? 1 : 0.9)
                        .animation(.spring(duration: 0.45), value: player.isPlaying)
                        .offset(x: swipe)
                        .opacity(1 - min(0.6, abs(swipe) / 400))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(.rect)
                        .onTapGesture(count: 2) { if let track, !library.isLiked(track.id) { library.toggleLike(track) } }
                        .gesture(DragGesture(minimumDistance: 20).onChanged {
                            // Mostly sideways only, so pulling down still closes the player.
                            swipe = abs($0.translation.width) > abs($0.translation.height) ? $0.translation.width : 0
                        }.onEnded { _ in
                            if swipe < -90 { player.next() } else if swipe > 90 { player.previous() }
                            withAnimation(.spring(duration: 0.35)) { swipe = 0 }
                        })
                }
                .frame(maxHeight: 360)
                Spacer(minLength: 0)
            }
            if let track {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.title).font(.title2.bold()).lineLimit(2)
                        Text(track.artist).font(.title3).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                        if let reason = player.reasons[track.id] {
                            Label(reason, systemImage: "sparkles").font(.caption).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                        }
                    }
                    Spacer()
                    Button { library.toggleLike(track) } label: {
                        Image(systemName: library.isLiked(track.id) ? "heart.fill" : "heart").font(.title2).frame(width: 48, height: 48)
                    }
                    .accessibilityLabel(library.isLiked(track.id) ? "Unlike" : "Like")
                    .accessibilityIdentifier("like")
                    TrackMenu(track: track)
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
    }

    private func panelButton(_ name: String, _ icon: String, _ target: Panel) -> some View {
        Button { withAnimation { panel = panel == target ? .cover : target } } label: { Image(systemName: icon).font(.title3).frame(width: 44, height: 44) }
            .foregroundStyle(panel == target ? Color.accentColor : .white)
            .accessibilityLabel(name)
    }

    private var controls: some View {
        HStack {
            Button { player.setShuffle(!player.queue.isShuffled) } label: { Image(systemName: "shuffle").font(.title3).frame(width: 44, height: 56) }
                .foregroundStyle(player.queue.isShuffled ? Color.accentColor : .white)
                .accessibilityLabel(player.queue.isShuffled ? "Shuffle on" : "Shuffle off")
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
            Section("Up next") {
                ForEach(Array(player.queue.upNext.enumerated()), id: \.offset) { offset, id in
                    if let track = library.byID[id] {
                        Button { player.skip(to: offset) } label: {
                            HStack(spacing: 12) {
                                ArtView(track: track, size: 44, radius: 6)
                                VStack(alignment: .leading) {
                                    Text(track.title).lineLimit(1)
                                    Text(player.reasons[id] ?? track.artist).font(.caption).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .onDelete { offsets in offsets.sorted(by: >).forEach(player.removeUpNext) }
                .onMove { from, to in if let first = from.first { player.moveUpNext(from: first, to: to) } }
                .listRowBackground(Color.clear)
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
