import AVKit
import MusicCore
import SwiftUI

struct NowPlayingView: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @State private var dragged: Double?
    @State private var showsQueue = false

    var body: some View {
        let track = player.current
        VStack(spacing: 22) {
            Capsule().fill(.white.opacity(0.35)).frame(width: 40, height: 5).padding(.top, 10)
            if showsQueue { QueueView() } else {
                Spacer(minLength: 0)
                GeometryReader { space in
                    let side = min(space.size.width, space.size.height)
                    ArtView(track: track, size: side, radius: 20)
                        .shadow(color: .black.opacity(0.4), radius: 30, y: 16)
                        .scaleEffect(player.isPlaying ? 1 : 0.9)
                        .animation(.spring(duration: 0.45), value: player.isPlaying)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                progress(track)
            }
            controls
            HStack {
                RoutePicker().frame(width: 44, height: 44)
                Spacer()
                if let quality = player.liveQuality {
                    Label(quality, systemImage: "waveform").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.8))
                }
                Spacer()
                Button { withAnimation { showsQueue.toggle() } } label: { Image(systemName: "list.bullet").font(.title3).frame(width: 44, height: 44) }
                    .foregroundStyle(showsQueue ? Color.accentColor : .white)
                    .accessibilityLabel("Queue")
            }
        }
        .padding(.horizontal, 26).padding(.bottom, 12)
        .foregroundStyle(.white).tint(.white)
        .background {
            LinearGradient(colors: [ArtView.color(for: track), .black], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
                .animation(.easeInOut(duration: 0.6), value: track?.id)
        }
    }

    private func progress(_ track: Track) -> some View {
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

private struct QueueView: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player

    var body: some View {
        List {
            Section("Up next") {
                ForEach(Array(player.queue.upNext.enumerated()), id: \.offset) { _, id in
                    if let track = library.byID[id] {
                        HStack(spacing: 12) {
                            ArtView(track: track, size: 40, radius: 6)
                            VStack(alignment: .leading) {
                                Text(track.title).lineLimit(1)
                                Text(player.reasons[id] ?? track.artist).font(.caption).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                            }
                        }
                    }
                }
                .onDelete { offsets in offsets.sorted(by: >).forEach(player.removeUpNext) }
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain).scrollContentBackground(.hidden)
    }
}

private struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .white
        return view
    }
    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}
