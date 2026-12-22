import MusicCore
import SwiftUI

/// Album art, or a color made from the album's name when there is none.
struct ArtView: View {
    let track: Track?
    var size: CGFloat
    var radius: CGFloat = 8

    var body: some View {
        AsyncImage(url: track?.artworkURL) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            LinearGradient(colors: [Self.color(for: track), Self.color(for: track).opacity(0.45)], startPoint: .topLeading, endPoint: .bottomTrailing)
                .overlay { Image(systemName: "music.note").font(.system(size: size * 0.3, weight: .semibold)).foregroundStyle(.white.opacity(0.7)) }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: radius))
        .accessibilityHidden(true)
    }

    static func color(for track: Track?) -> Color {
        guard let track else { return .gray }
        // hashValue changes on each launch, so the color is made from the letters.
        let sum = (track.album + track.artist).unicodeScalars.reduce(7) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return Color(hue: Double(sum % 360) / 360, saturation: 0.55, brightness: 0.6)
    }
}

struct QualityBadge: View {
    let quality: AudioQuality?
    var body: some View {
        if let quality, quality != .lossy {
            Text(quality == .hiRes ? "HI-RES" : "LOSSLESS")
                .font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                .padding(.horizontal, 4).padding(.vertical, 2)
                .overlay { RoundedRectangle(cornerRadius: 3).stroke(.secondary.opacity(0.5)) }
        }
    }
}

struct TrackRow: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    let track: Track
    var note: String?
    let play: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: play) {
                HStack(spacing: 12) {
                    ArtView(track: track, size: 48, radius: 6)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title).lineLimit(1)
                            .foregroundStyle(player.current?.id == track.id ? Color.accentColor : .primary)
                        HStack(spacing: 5) {
                            if track.isOffline {
                                Image(systemName: "arrow.down.circle.fill").font(.caption2).foregroundStyle(.green)
                                    .accessibilityLabel("Available offline")
                            }
                            QualityBadge(quality: track.quality)
                            Text(note ?? track.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            TrackMenu(track: track)
        }
    }
}

struct TrackMenu: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    let track: Track

    var body: some View {
        Menu {
            Button("Play next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext(track) }
            Button("Add to queue", systemImage: "text.append") { player.addToQueue(track) }
            Button("Start a mix from this", systemImage: "sparkles") { player.startMix(seeds: [track]) }
            Divider()
            Button(library.isLiked(track.id) ? "Remove from Liked Songs" : "Like",
                   systemImage: library.isLiked(track.id) ? "heart.slash" : "heart") { library.toggleLike(track) }
            Menu("Add to playlist", systemImage: "music.note.list") {
                ForEach(library.playlists.filter { !$0.isLikedSongs }) { list in
                    Button(list.name) { library.update(track.id) { $0.inLibrary = true }; library.append(track, to: list.id) }
                }
            }
            Divider()
            Button("Don't play this again", systemImage: "hand.thumbsdown") { library.block(track); player.forget(track) }
            if track.inLibrary {
                Button("Remove from library", systemImage: "trash", role: .destructive) { player.forget(track); library.remove(track) }
            }
        } label: {
            Image(systemName: "ellipsis").frame(width: 36, height: 44).contentShape(.rect)
        }
        .tint(.secondary)
        .accessibilityLabel("More for \(track.title)")
    }
}

struct PlayButtons: View {
    @Environment(Player.self) private var player
    let tracks: [Track]

    var body: some View {
        HStack(spacing: 12) {
            Button { player.setShuffle(false); player.play(tracks) } label: {
                Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            Button { player.setShuffle(true); player.play(tracks, startingAt: Int.random(in: tracks.indices)) } label: {
                Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
        .controlSize(.large)
        .fontWeight(.semibold)
        .disabled(tracks.isEmpty)
    }
}

func clock(_ seconds: TimeInterval) -> String {
    let total = Int(max(0, seconds.isFinite ? seconds : 0))
    return "\(total / 60):" + String(format: "%02d", total % 60)
}
