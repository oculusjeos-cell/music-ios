import MusicCore
import SwiftUI

/// How far the songs are pulled to the side. On its own, so a swipe moves only the covers and names and redraws nothing else.
@MainActor @Observable
final class Swipe {
    var x: CGFloat = 0
    /// One movement for swipes, buttons and songs that end by themselves.
    static let slide = Animation.smooth(duration: 0.4)
}

private struct Slide: ViewModifier {
    let swipe: Swipe
    let place: CGFloat
    func body(content: Content) -> some View { content.offset(x: place + swipe.x) }
}

/// The previous, current and next song side by side. Each keeps its identity when the song changes, so the next one
/// slides into place from wherever the finger left it, and does the same when a button or the music itself moves on.
struct SongPager<Page: View>: View {
    @Environment(Player.self) private var player
    let swipe: Swipe
    /// How far apart the songs are.
    let width: CGFloat
    var alignment = Alignment.center
    @ViewBuilder let page: (Track, _ isCurrent: Bool) -> Page

    private struct Item: Identifiable { let id: String, track: Track, place: Int }

    private var items: [Item] {
        var used: Set<UUID> = []
        // The current song comes first, so it keeps its place when the same song is also next.
        return [(player.current, 0), (player.nextTrack, 1), (player.previousTrack, -1)].compactMap { track, place in
            track.map { Item(id: used.insert($0.id).inserted ? $0.id.uuidString : "\($0.id) \(place)", track: $0, place: place) }
        }
    }

    var body: some View {
        ZStack(alignment: alignment) {
            ForEach(items) { item in
                page(item.track, item.place == 0)
                    .modifier(Slide(swipe: swipe, place: CGFloat(item.place) * width))
                    .accessibilityHidden(item.place != 0)
                    .allowsHitTesting(item.place == 0)
                    .transition(.opacity)
            }
        }
        .animation(Swipe.slide, value: player.current?.id)
        // The covers after these are fetched now, so they are there before the next swipe.
        .task(id: player.current?.id) { ArtStore.prepare(player.nearby) }
    }
}

/// Swiping sideways to change songs. The songs follow the finger, a tap is felt where letting go changes the song,
/// and letting go before that puts everything back.
struct SongSwipe: ViewModifier {
    @Environment(Player.self) private var player
    let swipe: Swipe
    let width: CGFloat
    @State private var isSideways: Bool?
    @State private var willChange = false
    @GestureState private var isDown = false

    func body(content: Content) -> some View {
        content
            .contentShape(.rect)
            .simultaneousGesture(DragGesture(minimumDistance: 14)
                .updating($isDown) { _, down, _ in down = true }
                .onChanged { drag in
                    // Decided once per swipe, so pulling down still closes the player.
                    if isSideways == nil { isSideways = abs(drag.translation.width) > abs(drag.translation.height) }
                    guard isSideways == true else { return }
                    let x = drag.translation.width
                    swipe.x = hasSong(x) ? x : x / 4
                    willChange = hasSong(x) && abs(x) > width * 0.28
                }
                .onEnded { drag in
                    let x = drag.translation.width, far = drag.predictedEndTranslation.width
                    let goes = isSideways == true && hasSong(x) && (abs(x) > width * 0.28 || (abs(far) > width * 0.6 && far * x > 0))
                    withAnimation(Swipe.slide) {
                        if goes { x < 0 ? player.next() : player.back() }
                        swipe.x = 0
                    }
                    isSideways = nil
                    willChange = false
                })
            .onChange(of: isDown) { _, down in
                // The system can take a swipe away without ending it.
                guard !down, isSideways != nil else { return }
                isSideways = nil
                willChange = false
                withAnimation(Swipe.slide) { swipe.x = 0 }
            }
            .sensoryFeedback(.impact(weight: .light), trigger: willChange) { _, now in now }
    }

    private func hasSong(_ x: CGFloat) -> Bool { (x < 0 ? player.nextTrack : player.previousTrack) != nil }
}
