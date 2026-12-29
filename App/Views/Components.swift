import MusicCore
import SwiftUI

/// Loads covers once and keeps them, along with the main color of each.
@MainActor
enum ArtStore {
    final class Art: Sendable {
        let image: UIImage
        let color: Color
        init(image: UIImage, color: Color) { self.image = image; self.color = color }
    }

    private static let cache: NSCache<NSURL, Art> = {
        let cache = NSCache<NSURL, Art>()
        cache.countLimit = 700
        cache.totalCostLimit = 180_000_000
        return cache
    }()

    /// Rows ask for a small copy of the cover, which loads and draws much faster than the full one.
    static func address(_ url: URL?, small: Bool) -> URL? {
        guard small, let url, !url.isFileURL else { return url }
        return URL(string: url.absoluteString.replacingOccurrences(of: "/600x600", with: "/180x180")) ?? url
    }

    static func cached(_ url: URL?) -> Art? { url.flatMap { cache.object(forKey: $0 as NSURL) } }

    static func load(_ url: URL?) async -> Art? {
        guard let url else { return nil }
        if let art = cached(url) { return art }
        if let running = ahead[url] { return await running.value }
        guard let art = await make(url) else { return nil }
        keep(art, for: url)
        return art
    }

    private static var ahead: [URL: Task<Art?, Never>] = [:]

    /// Gets covers ready before they are needed. Unlike `load`, this goes on when the view that asked is gone.
    static func prepare(_ tracks: [Track]) {
        for track in tracks {
            // The full player shows the big one, the small player the small one.
            for url in Set([address(track.artworkURL, small: false), address(track.artworkURL, small: true)].compactMap { $0 }) where cached(url) == nil && ahead[url] == nil {
                ahead[url] = Task {
                    let art = await make(url)
                    if let art { keep(art, for: url) }
                    ahead[url] = nil
                    return art
                }
            }
        }
    }

    private static func keep(_ art: Art, for url: URL) {
        let size = art.image.size
        cache.setObject(art, forKey: url as NSURL, cost: Int(size.width * size.height * 4))
    }

    /// Runs off the main thread, so scrolling stays smooth while covers come in.
    @concurrent private nonisolated static func make(_ url: URL) async -> Art? {
        let request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad)
        guard let data = try? await URLSession.shared.data(for: request).0, !Task.isCancelled, let full = UIImage(data: data) else { return nil }
        let side = min(600, max(full.size.width, full.size.height))
        guard let image = await full.byPreparingThumbnail(ofSize: CGSize(width: side, height: side)) else { return nil }
        return Art(image: image, color: mainColor(image))
    }

    /// The average color, made a little stronger and kept dark enough for white text.
    private nonisolated static func mainColor(_ image: UIImage) -> Color {
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let source = image.cgImage,
              let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return .gray }
        context.interpolationQuality = .medium
        context.draw(source, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0
        UIColor(red: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255, blue: CGFloat(pixel[2]) / 255, alpha: 1)
            .getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil)
        return Color(hue: hue, saturation: min(0.8, saturation * 1.5), brightness: min(0.55, max(0.3, brightness)))
    }

    /// For songs without a cover. hashValue changes on each launch, so the color is made from the letters.
    static func fallbackColor(_ track: Track?) -> Color {
        guard let track else { return Color(white: 0.25) }
        let sum = (track.album + track.artist).unicodeScalars.reduce(7) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return Color(hue: Double(sum % 360) / 360, saturation: 0.6, brightness: 0.5)
    }
}

struct ArtView: View {
    let track: Track?
    /// nil fills the space given.
    var size: CGFloat?
    var radius: CGFloat = 8
    @State private var art: ArtStore.Art?
    private var url: URL? { ArtStore.address(track?.artworkURL, small: (size ?? 200) <= 60) }

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                // The small copy stands in while the big one loads.
                if let image = (ArtStore.cached(url) ?? art ?? ArtStore.cached(ArtStore.address(track?.artworkURL, small: true)))?.image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    let color = ArtStore.fallbackColor(track)
                    LinearGradient(colors: [color.mix(with: .white, by: 0.25), color], startPoint: .topLeading, endPoint: .bottomTrailing)
                    GeometryReader { space in
                        Image(systemName: "music.note").font(.system(size: space.size.width * 0.32, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.6)).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .frame(width: size, height: size)
            .clipShape(.rect(cornerRadius: radius))
            .task(id: url) { art = await ArtStore.load(url) }
            .accessibilityHidden(true)
    }
}

/// Fades from the cover's color to black behind a screen.
struct ArtBackdrop: View {
    let track: Track?
    var reach: UnitPoint = .bottom
    @State private var color: Color?

    var body: some View {
        LinearGradient(colors: [color ?? ArtStore.fallbackColor(track), .black], startPoint: .top, endPoint: reach)
            .background(.black)
            .ignoresSafeArea()
            // The color can come in later than the song, and blends over either way.
            .animation(.easeInOut(duration: 0.6), value: color)
            .task(id: track?.artworkURL ?? track.map { URL(string: "none:\($0.id)")! }) {
                color = await ArtStore.load(track?.artworkURL)?.color ?? ArtStore.fallbackColor(track)
            }
    }
}

/// A big cover with a title, for shelves and grids.
struct CoverCard: View {
    let track: Track?
    let title: String
    let subtitle: String
    var isRound = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ArtView(track: track, radius: isRound ? 500 : 12)
            Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
            Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true)
        }
        .multilineTextAlignment(.leading)
        .contentShape(.rect)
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
    /// For lists from Apple Music, where most songs aren't in the library yet.
    var showsAdd = false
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
            if showsAdd {
                let isSaved = library.has(track)
                Button { library.save(track) } label: {
                    Image(systemName: isSaved ? "checkmark.circle.fill" : "plus.circle").font(.title3).frame(width: 36, height: 44)
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.plain).foregroundStyle(isSaved ? Color.accentColor : .secondary).disabled(isSaved)
                .accessibilityLabel(isSaved ? "In your library" : "Add \(track.title) to library")
            }
            TrackMenu(track: track)
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button("Play next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext(track) }.tint(.accentColor)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(library.isLiked(track.id) ? "Unlike" : "Like", systemImage: library.isLiked(track.id) ? "heart.slash.fill" : "heart.fill") {
                library.toggleLike(library.kept(track))
            }
            .tint(.pink)
        }
    }
}

struct TrackMenu: View {
    let track: Track

    var body: some View {
        Menu { TrackActions(track: track) } label: {
            Image(systemName: "ellipsis").frame(width: 36, height: 44).contentShape(.rect)
        }
        .tint(.secondary)
        .accessibilityLabel("More for \(track.title)")
    }
}

/// Everything that can be done with a song. Used by the "..." button and by long press.
struct TrackActions: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    let track: Track

    var body: some View {
        Button("Play next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext(track) }
        Button("Add to queue", systemImage: "text.append") { player.addToQueue(track) }
        Button("Start a mix from this", systemImage: "sparkles") { player.startMix(seeds: [track]) }
        Divider()
        SongLinks(track: track)
        Divider()
        if !track.inLibrary {
            Button("Add to library", systemImage: "plus") { library.save(track) }
        }
        Button(library.isLiked(track.id) ? "Remove from Liked Songs" : "Like",
               systemImage: library.isLiked(track.id) ? "heart.slash" : "heart") { library.toggleLike(library.kept(track)) }
        Menu("Add to playlist", systemImage: "music.note.list") {
            ForEach(library.playlists.filter { !$0.isLikedSongs }) { list in
                Button(list.name) { library.save(track); library.append(library.kept(track), to: list.id) }
            }
        }
        Divider()
        Button("Don't play this again", systemImage: "hand.thumbsdown") { let kept = library.kept(track); library.block(kept); player.forget(kept) }
        if track.inLibrary {
            Button("Remove from library", systemImage: "trash", role: .destructive) { player.forget(track); library.remove(track) }
        }
    }
}

struct PlaylistArt: View {
    @Environment(Library.self) private var library
    let list: Playlist
    var size: CGFloat?
    var radius: CGFloat = 8

    var body: some View {
        if list.isLikedSongs {
            LinearGradient(colors: [.pink, .accentColor], startPoint: .topLeading, endPoint: .bottomTrailing)
                .aspectRatio(1, contentMode: .fit)
                .overlay { Image(systemName: "heart.fill").font(.system(size: (size ?? 160) * 0.4)).foregroundStyle(.white) }
                .frame(width: size, height: size).clipShape(.rect(cornerRadius: radius))
                .accessibilityHidden(true)
        } else { ArtView(track: library.tracks(in: list).first, size: size, radius: radius) }
    }
}

struct PlayButtons: View {
    @Environment(Player.self) private var player
    let tracks: [Track]
    var list: UUID?

    var body: some View {
        HStack(spacing: 12) {
            Button { player.play(tracks, shuffle: false, list: list) } label: {
                Label { Text("Play") } icon: { Image(systemName: "play.fill").foregroundStyle(.white) }.frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            Button { player.shuffle(tracks, list: list) } label: {
                Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
        .controlSize(.large)
        .fontWeight(.semibold)
        .disabled(tracks.isEmpty)
    }
}

/// A thin line that shows how far the song is. It updates on its own, so nothing around it is redrawn.
struct ProgressLine: View {
    @Environment(Player.self) private var player

    var body: some View {
        let length = player.current?.duration ?? 0
        let share = length > 0 ? min(1, max(0, player.time / length)) : 0
        Capsule().fill(.primary.opacity(0.18))
            .overlay(alignment: .leading) {
                Rectangle().fill(Color.accentColor)
                    .scaleEffect(x: share, anchor: .leading)
                    // Glides between updates, and jumps right back for a new song.
                    .animation(share > 0.01 ? .linear(duration: 0.5) : nil, value: share)
            }
            .clipShape(.capsule)
            .frame(height: 3)
            .accessibilityElement()
            .accessibilityLabel("Song progress")
            .accessibilityValue("\(Int(share * 100)) percent")
            .accessibilityIdentifier("miniProgress")
    }
}

func clock(_ seconds: TimeInterval) -> String {
    let total = Int(max(0, seconds.isFinite ? seconds : 0))
    return "\(total / 60):" + String(format: "%02d", total % 60)
}
