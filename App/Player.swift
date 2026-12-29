import AVFoundation
import Combine
import MediaPlayer
import MusicCore
import MusicKit
import Observation

/// Plays the queue. The user's own files play inside the app. Apple Music songs are handed to Apple's player in
/// batches, because that player keeps going while this app is asleep in the background.
@MainActor @Observable
final class Player: NSObject {
    private(set) var queue = PlayQueue()
    private(set) var isPlaying = false
    private(set) var isLoading = false
    private(set) var time: TimeInterval = 0
    private(set) var reasons: [UUID: String] = [:]
    /// What is really being heard, such as "Lossless".
    private(set) var liveQuality: String?
    var errorMessage: String?

    private func fail(_ error: Error, _ start: String = "") {
        errorMessage = start + AppleMusic.explain(error)
        DiagnosticLog.failed("playing", error)
    }

    /// Keeps the music going with picks when a list ends.
    var autoplay = UserDefaults.standard.object(forKey: "autoplay") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoplay, forKey: "autoplay") }
    }
    var adventure = UserDefaults.standard.object(forKey: "adventure") as? Double ?? 0.35 {
        didSet { UserDefaults.standard.set(adventure, forKey: "adventure") }
    }

    /// How long songs overlap, in seconds. 0 is off.
    var crossfade = UserDefaults.standard.object(forKey: "crossfade") as? Double ?? 1 {
        didSet { UserDefaults.standard.set(crossfade, forKey: "crossfade"); setTransition() }
    }

    /// When songs play through Apple's Music app. A car reads song names from there, and not from the player inside this app.
    enum CarMode: String, CaseIterable { case auto, always, never }
    var carMode = UserDefaults.standard.string(forKey: "carMode").flatMap(CarMode.init) ?? .auto {
        didSet { UserDefaults.standard.set(carMode.rawValue, forKey: "carMode"); musicAppFailedUntil = .distantPast; handOverToCar() }
    }

    enum ShuffleMode { case off, on, smart }
    var shuffleMode: ShuffleMode { !queue.isShuffled ? .off : isSmart ? .smart : .on }
    /// Whether shuffle mixes in songs the user doesn't have.
    private var isSmart = false
    /// Says why smart shuffle has nothing new.
    private(set) var smartNote: String?
    @ObservationIgnored private var smartTask: Task<Void, Never>?
    @ObservationIgnored private var pickTask: Task<Void, Never>?
    @ObservationIgnored private var smartRetry = Date.distantPast
    /// Goes up with each list played, so new songs found for an old list are dropped.
    @ObservationIgnored private var listNumber = 0
    /// The playlist being played, which new songs can be added to.
    private(set) var list: UUID?

    var current: MusicCore.Track? { queue.current.flatMap { library.byID[$0] } }
    var nextTrack: MusicCore.Track? { queue.upNext.first.flatMap { library.byID[$0] } }
    var previousTrack: MusicCore.Track? { queue.history.last.flatMap { library.byID[$0] } }

    /// The songs a few swipes away, in both directions.
    var nearby: [MusicCore.Track] { (queue.upNext.prefix(5) + queue.history.suffix(3)).compactMap { library.byID[$0] } }

    /// Told when the song changes or the music starts or stops.
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private var told: (track: UUID?, playing: Bool) = (nil, false)
    /// Where the song taken over from Redline goes on.
    @ObservationIgnored private var resumeAt: TimeInterval?

    @ObservationIgnored private let library: Library
    @ObservationIgnored private let inApp = ApplicationMusicPlayer.shared
    /// Apple's Music app, while it plays our songs so that a car can read them.
    @ObservationIgnored private var musicApp: SystemMusicPlayer?
    /// The one of Apple's players that is in use.
    private var apple: MusicKit.MusicPlayer { musicApp ?? inApp }
    private var appleEntry: MusicKit.MusicPlayer.Queue.Entry? {
        if let musicApp { return musicApp.queue.currentEntry }
        return inApp.queue.currentEntry
    }
    /// The Music app holds an older order than ours. Its list can only be added to, so the next song change puts it right.
    @ObservationIgnored private var isBehind = false
    @ObservationIgnored private var isHandingOver = false
    /// The Music app didn't take the songs, so the app's own player is used until then.
    @ObservationIgnored private var musicAppFailedUntil = Date.distantPast
    @ObservationIgnored private var filePlayer: AVAudioPlayer?
    /// Songs in Apple's queue right now.
    @ObservationIgnored private var appleBatch = PlayerLedger()
    /// The last entry that was none of our songs, so it is noted once.
    @ObservationIgnored private var unplaced: String?
    /// Apple's versions of songs, looked up ahead of time so a tap plays right away.
    @ObservationIgnored private var songs: [UUID: (libraryID: String?, appleID: String?, song: Song)] = [:]
    @ObservationIgnored private var fillTask: Task<Void, Never>?
    @ObservationIgnored private var skipTask: Task<Void, Never>?
    /// The song Apple's player was told to move to. Until it gets there, it still reports the old one.
    @ObservationIgnored private var expected: (track: UUID, until: Date)?
    @ObservationIgnored private var watch: AnyCancellable?
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var startedAt = Date()
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var appleHasPlayed = false

    init(library: Library) {
        self.library = library
        super.init()
        watchApple()
        NotificationCenter.default.addObserver(self, selector: #selector(interrupted), name: AVAudioSession.interruptionNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(routeChanged), name: AVAudioSession.routeChangeNotification, object: nil)
    }

    private func watchApple() {
        let queue = musicApp?.queue.objectWillChange ?? inApp.queue.objectWillChange
        watch = apple.state.objectWillChange.merge(with: queue)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.syncWithApple() } }
    }

    // MARK: Controls

    /// `shuffle` nil keeps the shuffle button as the user left it.
    func play(_ tracks: [MusicCore.Track], startingAt index: Int = 0, reasons: [UUID: String] = [:], shuffle: Bool? = nil, list: UUID? = nil) {
        let tracks = tracks.map(library.kept)
        logListen(skipped: true)
        if let shuffle { queue.setShuffle(shuffle); if !shuffle { isSmart = false } }
        self.list = list
        listNumber += 1
        smartRetry = .distantPast
        smartNote = nil
        self.reasons = reasons
        resumeAt = nil
        queue.play(tracks.map(\.id), startingAt: index) { self.shuffled($0) }
        load()
        fillSmart()
    }

    /// Starts a list in a new order, from the first song of that order.
    func shuffle(_ tracks: [MusicCore.Track], list: UUID? = nil) {
        let tracks = tracks.map(library.kept)
        let first = shuffled(tracks.map(\.id)).first
        play(tracks, startingAt: tracks.firstIndex { $0.id == first } ?? 0, shuffle: true, list: list)
    }

    private func shuffled(_ ids: [UUID]) -> [UUID] { library.shuffled(ids) }

    /// The shuffle button: off, shuffle, smart shuffle.
    func nextShuffleMode() {
        smartNote = nil
        switch shuffleMode {
        case .off: isSmart = false; queue.setShuffle(true) { self.shuffled($0) }
        case .on: isSmart = true; smartRetry = .distantPast; fillSmart()
        case .smart: isSmart = false; queue.setShuffle(false)
        }
        refreshAppleQueue()
    }

    // MARK: Smart shuffle

    /// A song smart shuffle brought in that the user hasn't kept yet.
    func isSuggestion(_ track: MusicCore.Track) -> Bool { queue.suggested.contains(track.id) && !track.inLibrary }

    /// Where keeping a suggestion puts it.
    var keepName: String { list.flatMap { library.playlist($0) }?.name ?? "Liked Songs" }

    func keep(_ track: MusicCore.Track) {
        let name = keepName
        library.update(track.id) { $0.inLibrary = true; $0.addedAt = Date() }
        if let list, let home = library.playlist(list), !home.isLikedSongs { library.append(track, to: list) }
        else if !library.isLiked(track.id) { library.toggleLike(track) }
        reasons[track.id] = "Added to \(name)"
    }

    /// Looks for new songs when few are left ahead, and mixes them in without touching the song that plays or the next one.
    private func fillSmart() {
        guard shuffleMode == .smart, smartTask == nil, queue.repeatMode != .one, Date() > smartRetry,
              queue.upNext.prefix(20).filter({ queue.suggested.contains($0) }).count < 3 else { return }
        let number = listNumber, songs = queue.source
        smartTask = Task {
            let found = await newSongs(near: songs)
            smartTask = nil
            guard number == listNumber else { fillSmart(); return }
            smartRetry = Date(timeIntervalSinceNow: found.isEmpty ? 300 : 90)
            guard shuffleMode == .smart else { return }
            smartNote = found.isEmpty ? "No new songs found right now. Your own songs keep playing." : nil
            DiagnosticLog.note("smart shuffle: \(found.count) new songs")
            queue.mixIn(found)
            refreshAppleQueue()
        }
    }

    /// Comparing finds with the whole library takes a moment, so it happens away from the screen.
    private func newSongs(near ids: [UUID]) async -> [UUID] {
        let listening = library.listening
        let seeds = await Task.detached(priority: .utility) {
            var artists = Set<String>()
            let byID = Dictionary(listening.tracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            // Different songs each time, so the finds differ too.
            return Array(listening.recommender.shuffled(ids).compactMap { byID[$0] }
                .filter { $0.appleID != nil && artists.insert(Recommender.mainArtist($0.artist)).inserted }.prefix(8))
        }.value
        let found = await AppleMusic.discover(near: seeds, withOwnSongs: true)
        let now = library.listening
        let chosen = await Task.detached(priority: .utility) {
            let heard = Set(now.events.map(\.trackID)), own = now.tracks.filter(\.inLibrary), strangers = now.tracks.filter { !$0.inLibrary }
            let known = Dictionary(strangers.compactMap { track in track.appleID.map { ($0, track) } }, uniquingKeysWith: { a, _ in a })
            let fresh = Suggestions.fresh(found, library: own, heard: strangers.filter { heard.contains($0.id) })
                .map { track in track.appleID.flatMap { known[$0] } ?? track }
            let artists = Set(own.map { Recommender.mainArtist($0.artist) })
            return Suggestions.choose(from: now.ranked(fresh, near: seeds.map(\.id)), knownArtists: artists, count: 10)
                .map { (track: $0, isFamiliar: artists.contains(Recommender.mainArtist($0.artist))) }
        }.value
        return chosen.map { track, isFamiliar in
            let kept = library.add(track)
            reasons[kept.id] = isFamiliar ? "New song, by an artist you have" : "New artist for you"
            return kept.id
        }
    }

    func toggle() {
        guard current != nil, !isLoading else { return }
        if let filePlayer {
            isPlaying ? filePlayer.pause() : { _ = filePlayer.play() }()
            isPlaying = filePlayer.isPlaying
            updateNowPlaying()
        } else if appleBatch.isEmpty {
            load()
        } else if isPlaying {
            apple.pause()
        } else if wantsMusicApp != (musicApp != nil) {
            // The car came or went while the music was paused.
            resumeAt = apple.playbackTime
            load()
        } else {
            Task { do { try await apple.play() } catch { fail(error) } }
        }
    }

    func next() {
        noteHoldUp(since: Date())
        resumeAt = nil
        logListen(skipped: true)
        if queue.upNext.isEmpty { topUp() }
        let held = neighbor(1)
        queue.advance { self.shuffled($0) }
        if let held, held == queue.current { moveApple(to: held, forward: true) } else { load() }
        afterSlide { $0.topUp(); $0.fillSmart() }
    }

    /// Notes how long the screen was held up by a skip, if it was long enough to see.
    private func noteHoldUp(since start: Date) {
        DispatchQueue.main.async {
            let held = Date().timeIntervalSince(start)
            if held > 0.05 { DiagnosticLog.note("skip held the screen for \(Int(held * 1000)) ms") }
        }
    }

    /// Runs once the covers have come to rest, so nothing gets in the way of the slide.
    private func afterSlide(_ work: @escaping @MainActor (Player) -> Void) {
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            if let self { work(self) }
        }
    }

    func previous() {
        if time > 4 || queue.history.isEmpty { seek(to: 0) } else { back() }
    }

    /// Always goes to the song before, also late in a song.
    func back() {
        guard !queue.history.isEmpty else { return }
        noteHoldUp(since: Date())
        resumeAt = nil
        logListen(skipped: true)
        let held = neighbor(-1)
        queue.goBack()
        if let held, held == queue.current { moveApple(to: held, forward: false) } else { load() }
    }

    /// The song Apple's player holds right before or after the current one.
    private func neighbor(_ step: Int) -> UUID? {
        guard filePlayer == nil, !isLoading, let current = queue.current,
              let index = appleBatch.held.lastIndex(where: { $0.track == current }), appleBatch.held.indices.contains(index + step) else { return nil }
        return appleBatch.held[index + step].track
    }

    /// Moves within the songs Apple's player already holds, which starts them without a gap.
    private func moveApple(to track: UUID, forward: Bool) {
        time = 0
        startedAt = Date()
        isPlaying = true
        expected = (track, Date(timeIntervalSinceNow: 4))
        let before = skipTask
        skipTask = Task {
            await before?.value
            guard !Task.isCancelled else { return }
            do {
                if forward { try await apple.skipToNextEntry() } else { try await apple.skipToPreviousEntry() }
                if apple.state.playbackStatus != .playing { try await apple.play() }
            } catch {
                guard !Task.isCancelled else { return }
                DiagnosticLog.note("move within queue: \(DiagnosticLog.describe(error))")
                if queue.current == track { load() }
            }
        }
        afterSlide { $0.refreshAppleQueue() }
    }

    func seek(to seconds: TimeInterval) {
        time = seconds
        if resumeAt != nil { resumeAt = seconds; return }
        if let filePlayer { filePlayer.currentTime = seconds; filePlayer.volume = 1; isFading = false; updateNowPlaying() } else { apple.playbackTime = seconds }
    }

    func setRepeat(_ mode: RepeatMode) {
        queue.repeatMode = mode
        if !appleBatch.isEmpty { apple.state.repeatMode = mode == .one ? .one : MusicKit.MusicPlayer.RepeatMode.none }
        refreshAppleQueue()
    }
    func playNext(_ track: MusicCore.Track) { queue.playNext(library.kept(track).id); refreshAppleQueue() }
    func addToQueue(_ track: MusicCore.Track) { queue.addToQueue(library.kept(track).id); refreshAppleQueue() }
    func moveUpNext(from offset: Int, to target: Int) { queue.moveUpNext(from: offset, to: target); refreshAppleQueue() }

    /// Plays a song from the up next list right away.
    func skip(to offset: Int) {
        guard queue.upNext.indices.contains(offset) else { return }
        resumeAt = nil
        logListen(skipped: true)
        for _ in 0...offset { queue.advance() }
        load()
    }

    func removeUpNext(at offset: Int) { queue.removeUpNext(at: offset); refreshAppleQueue() }

    func forget(_ track: MusicCore.Track) {
        let wasCurrent = queue.current == track.id
        if wasCurrent { step() }
        queue.forget(track.id)
        if !wasCurrent { refreshAppleQueue() }
    }

    /// Starts an endless mix, near `seeds` if there are any.
    func startMix(seeds: [MusicCore.Track] = []) {
        let seeds = seeds.map(library.kept)
        let picks = library.recommender.picks(.init(count: 25, adventure: adventure, seeds: seeds.map(\.id)))
        play(picks.compactMap { library.byID[$0.trackID] }, reasons: Dictionary(picks.map { ($0.trackID, $0.reason) }, uniquingKeysWith: { a, _ in a }), shuffle: false)
    }

    /// Takes over what Redline was playing, ready to go on from the same second.
    func adopt(_ tracks: [MusicCore.Track], at position: TimeInterval) {
        guard !isPlaying, !isLoading, let first = tracks.first else { return }
        logListen(skipped: false)
        loadTask?.cancel()
        fillTask?.cancel()
        skipTask?.cancel()
        filePlayer?.stop()
        filePlayer = nil
        appleBatch = .init()
        expected = nil
        startedAt = .distantPast
        // The order is Redline's, so nothing is shuffled again. The button keeps showing how it was left.
        let shuffled = queue.isShuffled
        isSmart = false
        list = nil
        listNumber += 1
        queue.setShuffle(false)
        queue.play(tracks.map(\.id))
        if shuffled { queue.markShuffled() }
        resumeAt = position
        time = position
        // What Redline wrote stands until something plays here.
        told = (first.id, false)
    }

    private func tellIfChanged() {
        guard !isLoading, told.track != queue.current || told.playing != isPlaying else { return }
        told = (queue.current, isPlaying)
        onChange?()
    }

    // MARK: Moving through the queue

    private func step(ended: Bool = false) {
        resumeAt = nil
        topUp()
        queue.advance(ended: ended) { self.shuffled($0) }
        load()
        fillSmart()
    }

    /// Lines up picks before the list runs out. Choosing takes a moment, so it happens away from the screen,
    /// except when there is nothing left to play.
    private func topUp() {
        guard autoplay, queue.repeatMode == .off, queue.upNext.count < 6, let current else { return }
        let request = Recommender.Request(count: 15, adventure: adventure, seeds: [current.id], exclude: Set(queue.history.suffix(50) + queue.upNext + [current.id]))
        let listening = library.listening
        if queue.upNext.isEmpty { extend(with: listening.recommender.picks(request)); return }
        guard pickTask == nil else { return }
        let number = listNumber
        pickTask = Task {
            let picks = await Task.detached(priority: .userInitiated) { listening.recommender.picks(request) }.value
            pickTask = nil
            guard number == listNumber, autoplay, queue.repeatMode == .off, queue.upNext.count < 6 else { return }
            extend(with: picks)
            refreshAppleQueue()
        }
    }

    private func extend(with picks: [Recommender.Pick]) {
        let known = Set(queue.upNext + [queue.current].compactMap { $0 })
        let new = picks.filter { !known.contains($0.trackID) }
        for pick in new { reasons[pick.trackID] = pick.reason }
        queue.extend(with: new.map(\.trackID))
    }

    private func logListen(skipped: Bool, heardAll: Bool = false) {
        guard let current, startedAt != .distantPast else { return }
        let heard = heardAll ? 1 : (current.duration > 0 ? time / current.duration : 0)
        startedAt = .distantPast
        guard heardAll || time > 1 else { return }
        let event = PlayEvent(trackID: current.id, date: Date(), heard: heard, skipped: skipped && heard < 0.85)
        afterSlide { $0.library.log(event) }
    }

    private func load() {
        loadTask?.cancel()
        fillTask?.cancel()
        skipTask?.cancel()
        skipTask = nil
        expected = nil
        filePlayer?.stop()
        filePlayer = nil
        appleBatch = .init()
        isBehind = false
        appleHasPlayed = false
        ticker?.invalidate()
        time = resumeAt ?? 0
        startedAt = Date()
        liveQuality = nil
        guard let track = current else { apple.stop(); isPlaying = false; isLoading = false; ownsRemote = false; return }
        if let url = library.url(for: track) {
            apple.stop()
            playFile(track, url)
            if let resumeAt { filePlayer?.currentTime = resumeAt }
            resumeAt = nil
        } else {
            ownsRemote = false
            isLoading = true
            loadTask = Task { await playApple() }
        }
        ticker = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        defer { tellIfChanged() }
        if let filePlayer {
            time = filePlayer.currentTime
            let left = filePlayer.duration - time
            if crossfade > 0, !isFading, filePlayer.isPlaying, left < crossfade + 0.25 { isFading = true; filePlayer.setVolume(0, fadeDuration: max(0.1, left)) }
        } else if !appleBatch.isEmpty { syncWithApple() }
    }

    // MARK: Own files

    /// A file is fading out.
    @ObservationIgnored private var isFading = false

    private func playFile(_ track: MusicCore.Track, _ url: URL) {
        do {
            let player = try AVAudioPlayer(contentsOf: url)
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback)
            // Asks a connected DAC to run at the file's own rate, so hi-res isn't resampled.
            try? session.setPreferredSampleRate(player.format.sampleRate)
            try session.setActive(true)
            player.delegate = self
            isFading = false
            if crossfade > 0 { player.volume = 0 }
            player.play()
            if crossfade > 0 { player.setVolume(1, fadeDuration: crossfade) }
            filePlayer = player
            ownsRemote = true
            isPlaying = true
            isLoading = false
            liveQuality = track.quality.map { quality in
                quality == .lossy ? "Standard" : "\(quality == .hiRes ? "Hi-Res Lossless" : "Lossless") \(player.format.sampleRate / 1000) kHz"
            }
            updateNowPlaying()
        } catch {
            isPlaying = false
            isLoading = false
            fail(error, "Couldn't play \(track.title). ")
        }
    }

    // MARK: Apple Music

    /// The current song plus the Apple Music songs right after it.
    private func appleRun() -> [MusicCore.Track] {
        let ids = [queue.current].compactMap { $0 } + (queue.repeatMode == .one ? [] : queue.upNext.prefix(60))
        return Array(ids.compactMap { library.byID[$0] }.prefix { $0.localFile == nil && $0.isOnAppleMusic })
    }

    private func setTransition() { inApp.transition = crossfade > 0 ? .crossfade(duration: crossfade) : .none }

    private var wantsMusicApp: Bool {
        guard Date() > musicAppFailedUntil, !ProcessInfo.processInfo.arguments.contains("-uitest") else { return false }
        switch carMode {
        case .always: return true
        case .never: return false
        case .auto: return AVAudioSession.sharedInstance().currentRoute.outputs.contains { [.usbAudio, .carAudio].contains($0.portType) }
        }
    }

    /// Moves a playing song over to the Music app, at the same second, when the phone is plugged into a car.
    private func handOverToCar() {
        guard filePlayer == nil, !isLoading, isPlaying, !appleBatch.isEmpty, musicApp == nil, wantsMusicApp else { return }
        DiagnosticLog.note("car: moving the song to the Music app")
        isHandingOver = true
        resumeAt = apple.playbackTime
        load()
    }

    /// Picks the player for the next song and silences the other one.
    private func choosePlayer() {
        let wanted = wantsMusicApp
        guard wanted != (musicApp != nil) else { return }
        if wanted { inApp.stop(); musicApp = .shared } else { musicApp?.pause(); musicApp = nil }
        DiagnosticLog.note("playing through \(wanted ? "the Music app" : "the player in the app")")
        watchApple()
    }

    /// Starts the current song with the songs after it that are looked up already. The others follow while it plays.
    private func playApple() async {
        let isHandover = isHandingOver
        isHandingOver = false
        topUp()
        guard let wanted = current else { return }
        do {
            try await lookUp([wanted])
            guard !Task.isCancelled, queue.current == wanted.id else { return }
            guard let song = song(for: wanted) else { throw AppleMusic.Failure.notFound }
            if Self.playsElsewhere { await lineUpAhead() }
            guard !Task.isCancelled, queue.current == wanted.id else { return }
            let ahead = readyRun().dropFirst()
            let entries = ([song] + ahead.map(\.song)).map { MusicKit.MusicPlayer.Queue.Entry($0) }
            DiagnosticLog.note("starting with \(entries.count) songs")
            appleBatch = PlayerLedger(zip(entries, [(track: wanted.id, song: song)] + ahead).map { (Self.describe($0, as: $1.song), $1.track) })
            // The song went on while the others were looked up.
            if isHandover, apple.playbackTime > 0 { resumeAt = apple.playbackTime }
            choosePlayer()
            // The Music app keeps its own shuffle, which would mix a new list right away.
            apple.state.shuffleMode = .off
            if let musicApp {
                musicApp.queue = MusicKit.MusicPlayer.Queue(entries, startingAt: entries[0])
            } else {
                // Apple's player takes the fade over only together with a new queue.
                setTransition()
                inApp.queue = ApplicationMusicPlayer.Queue(entries, startingAt: entries[0])
            }
            apple.state.repeatMode = queue.repeatMode == .one ? .one : MusicKit.MusicPlayer.RepeatMode.none
            apple.state.shuffleMode = .off
            try await apple.play()
            guard !Task.isCancelled else { return }
            if let start = resumeAt, start > 2 { apple.playbackTime = start }
            resumeAt = nil
            isLoading = false
            expected = (wanted.id, Date(timeIntervalSinceNow: 4))
            syncWithApple()
            refreshAppleQueue()
            // The car may have been plugged in meanwhile.
            handOverToCar()
        } catch {
            guard !Task.isCancelled else { return }
            if musicApp != nil {
                DiagnosticLog.failed("playing through the Music app", error)
                musicAppFailedUntil = Date(timeIntervalSinceNow: 600)
                load()
                return
            }
            appleBatch = .init()
            isLoading = false
            isPlaying = false
            // Sample songs can't play, so screen tests show one that is part way through.
            if ProcessInfo.processInfo.arguments.contains("-uitest") { time = 74 }
            fail(error)
        }
    }

    /// A car seems to read the list of songs only when the music starts, so there the coming songs are looked up first.
    /// Waits a moment at most: the first song matters more than the list.
    private func lineUpAhead() async {
        guard readyRun().count < appleRun().count else { return }
        var isDone = false
        Task { try? await lookUp(appleRun()); isDone = true }
        let limit = Date(timeIntervalSinceNow: 1.5)
        while !isDone, !Task.isCancelled, Date() < limit { try? await Task.sleep(for: .milliseconds(40)) }
    }

    /// Whether the music goes to a car, a speaker or the like, rather than the phone itself or wired headphones.
    private static var playsElsewhere: Bool {
        guard let port = AVAudioSession.sharedInstance().currentRoute.outputs.first?.portType else { return false }
        return ![.builtInSpeaker, .builtInReceiver, .headphones].contains(port)
    }

    private func song(for track: MusicCore.Track) -> Song? {
        // A song downloaded since then has a new copy, which is the one that plays offline. One moved to another album has one too.
        songs[track.id].flatMap { $0.libraryID == track.libraryID && $0.appleID == track.appleID ? $0.song : nil }
    }

    private func lookUp(_ tracks: [MusicCore.Track]) async throws {
        let unknown = tracks.filter { song(for: $0) == nil }
        guard !unknown.isEmpty else { return }
        for (track, song) in try await AppleMusic.playable(unknown) { songs[track.id] = (track.libraryID, track.appleID, song) }
    }

    /// The songs from the current one on that are looked up already, up to the first that isn't.
    private func readyRun() -> [(track: UUID, song: Song)] {
        var ready: [(track: UUID, song: Song)] = []
        for track in appleRun() {
            guard let song = song(for: track) else { break }
            ready.append((track.id, song))
        }
        return ready
    }

    /// Looks up the whole library in the background after launch, so that any song starts right when it is tapped.
    func warmUp() async {
        guard MusicAuthorization.currentStatus == .authorized else { return }
        let tracks = library.tracks.filter { $0.localFile == nil && $0.isOnAppleMusic }.prefix(3000)
        for start in stride(from: 0, to: tracks.count, by: 100) {
            do { try await lookUp(Array(tracks[start..<min(start + 100, tracks.count)])) } catch { return }
            try? await Task.sleep(for: .milliseconds(300))
        }
    }

    /// Brings Apple's list in line with ours while the song keeps playing. Only the songs after the current one are touched,
    /// and only from the first that differs, so nothing is heard.
    private func refreshAppleQueue() {
        guard !appleBatch.isEmpty, current != nil else { return }
        fillTask?.cancel()
        fillTask = Task {
            await skipTask?.value
            guard !Task.isCancelled else { return }
            topUp()
            // Songs Apple can't play are left out. Ours passes over them when Apple's player moves on.
            try? await lookUp(appleRun())
            guard !Task.isCancelled, !isLoading, filePlayer == nil, let current = queue.current,
                  let playing = appleEntry, trackID(of: playing) == current else { return }
            if let musicApp { await addToMusicApp(musicApp, after: current); return }
            guard let index = inApp.queue.entries.firstIndex(where: { $0.id == playing.id }) else { return }
            let wanted = appleRun().dropFirst().compactMap { track in song(for: track).map { (track: track.id, song: $0) } }
            let first = inApp.queue.entries.index(after: index)
            let existing = inApp.queue.entries[first...].map { trackID(of: $0) }
            guard let kept = QueueDiff.keep(existing: existing, wanted: wanted.map { Optional($0.track) }) else { return }
            let added = wanted.dropFirst(kept).map { (track: $0.track, song: $0.song, entry: MusicKit.MusicPlayer.Queue.Entry($0.song)) }
            let start = inApp.queue.entries.index(first, offsetBy: kept)
            inApp.queue.entries.replaceSubrange(start..<inApp.queue.entries.endIndex, with: added.map(\.entry))
            appleBatch.update(to: inApp.queue.entries.map { Self.describe($0) },
                              added: added.map { (Self.describe($0.entry, as: $0.song), $0.track) }, current: current)
            // A car reads the names of coming songs from here.
            let unnamed = inApp.queue.entries.count { $0.title.isEmpty }
            DiagnosticLog.note("queue changed, \(inApp.queue.entries.count) songs, \(unnamed) without a name")
        }
    }

    /// The Music app's list can't be read or reordered, only added to. Any other change waits for the next song.
    private func addToMusicApp(_ player: SystemMusicPlayer, after current: UUID) async {
        guard let index = appleBatch.held.lastIndex(where: { $0.track == current }) else { return }
        let wanted = appleRun().dropFirst().filter { song(for: $0) != nil }.map(\.id)
        let change = QueueDiff.addition(existing: appleBatch.held[(index + 1)...].map(\.track), wanted: wanted)
        isBehind = change == .rebuild
        guard case .add(let count, let atEnd) = change else { return }
        let added = (atEnd ? wanted.suffix(count) : wanted.prefix(count)).compactMap { id in
            library.byID[id].flatMap(song(for:)).map { (track: id, song: $0, entry: MusicKit.MusicPlayer.Queue.Entry($0)) }
        }
        // Known before they are handed over, because the song can change meanwhile.
        var held = appleBatch.held
        held.insert(contentsOf: added.map { (Self.describe($0.entry, as: $0.song), $0.track) }, at: atEnd ? held.count : index + 1)
        appleBatch = PlayerLedger(held)
        do {
            try await player.queue.insert(added.map(\.entry), position: atEnd ? .tail : .afterCurrentEntry)
            DiagnosticLog.note("Music app: \(count) songs added \(atEnd ? "at the end" : "next")")
        } catch {
            isBehind = true
            DiagnosticLog.note("Music app: adding songs: \(DiagnosticLog.describe(error))")
        }
    }

    /// Which of our songs a queue entry is.
    private func trackID(of entry: MusicKit.MusicPlayer.Queue.Entry) -> UUID? {
        appleBatch.track(of: Self.describe(entry), current: queue.current)
    }

    /// `song` is what the entry was made from. Apple's player leaves parts of it out at times.
    private static func describe(_ entry: MusicKit.MusicPlayer.Queue.Entry, as song: Song? = nil) -> PlayerLedger.Entry {
        var song = song
        if song == nil, case .song(let item)? = entry.item { song = item }
        let title = song.map(\.title) ?? ""
        return .init(id: entry.id, song: song?.id.rawValue ?? "", title: title.isEmpty ? entry.title : title,
                     artist: song.map(\.artistName) ?? entry.subtitle ?? "")
    }

    /// The song Apple is playing. If it isn't one we lined up, the library is searched for it, so the screen never keeps an old song.
    private func playingNow() -> UUID? {
        guard let entry = appleEntry else { return nil }
        if let track = trackID(of: entry) { unplaced = nil; return track }
        guard unplaced != entry.id else { return nil }
        unplaced = entry.id
        let about = Self.describe(entry)
        let found = library.tracks.first { !about.song.isEmpty && ($0.appleID == about.song || $0.libraryID == about.song) }
            ?? library.tracks.first { !about.title.isEmpty && !about.artist.isEmpty && $0.title == about.title && about.artist.localizedCaseInsensitiveContains($0.artist) }
        DiagnosticLog.note("playing a song it didn't line up, has id \(!about.song.isEmpty), has name \(!about.title.isEmpty), in library \(found != nil)")
        return found?.id
    }

    /// Notes for a report whether the screen and Apple's player agree. Names no song.
    func noteState() {
        guard filePlayer == nil, !appleBatch.isEmpty else { DiagnosticLog.note("player: nothing from Apple Music"); return }
        guard let entry = appleEntry else { DiagnosticLog.note("player: Apple has no current song"); return }
        let about = Self.describe(entry), shown = queue.current
        if musicApp != nil {
            DiagnosticLog.note("player: Music app, shown song \(trackID(of: entry) == shown ? "is" : "is NOT") Apple's, same name \(about.title == current?.title), \(appleBatch.held.count) known, behind \(isBehind)")
            return
        }
        let index = inApp.queue.entries.firstIndex { $0.id == entry.id }.map { inApp.queue.entries.distance(from: inApp.queue.entries.startIndex, to: $0) }
        DiagnosticLog.note("player: shown song \(trackID(of: entry) == shown ? "is" : "is NOT") Apple's, same name \(about.title == current?.title), entry \(index ?? -1) of \(inApp.queue.entries.count), \(appleBatch.held.count) known")
    }

    private func syncWithApple() {
        guard filePlayer == nil, !appleBatch.isEmpty, !isLoading else { return }
        let playing = playingNow()
        if let goal = expected {
            if playing == goal.track || Date() > goal.until { expected = nil; refreshAppleQueue() } else { return }
        }
        let status = apple.state.playbackStatus
        // Set only when they change, because each change redraws the screens that show them.
        if isPlaying != (status == .playing) { isPlaying.toggle() }
        if isPlaying { appleHasPlayed = true }
        let quality: String? = switch apple.state.audioVariant {
        case .lossless?: "Lossless"
        case .highResolutionLossless?: "Hi-Res Lossless"
        case .dolbyAtmos?: "Dolby Atmos"
        case .dolbyAudio?: "Dolby Audio"
        case .lossyStereo?: "Standard"
        default: nil
        }
        if liveQuality != quality { liveQuality = quality }

        if isBehind, let playing, playing != queue.current, playing != queue.upNext.first, playing == neighbor(1), !queue.upNext.isEmpty {
            // The Music app went on in its old order. The song that belongs here starts instead.
            logListen(skipped: true)
            step()
            return
        }
        // Past the end of our list, the Music app goes on with songs of its own.
        let ranOut = musicApp != nil && playing == nil && appleEntry != nil && queue.current == appleBatch.held.last?.track
        if let playing, playing != queue.current {
            moved(to: playing)
            DiagnosticLog.note("song changed, \(appleEntry?.title.isEmpty == false ? "has" : "has NO") name")
            refreshAppleQueue()
            fillSmart()
        } else if appleHasPlayed, queue.current == appleBatch.held.last?.track, ranOut || status == .stopped || (status == .paused && nearEnd && apple.playbackTime < 1) {
            // Apple's batch ran out, so the next song is a file or a new batch.
            logListen(skipped: false, heardAll: true)
            step(ended: true)
            return
        }
        time = apple.playbackTime
    }

    private var nearEnd: Bool { current.map { $0.duration > 0 && time > $0.duration - 3 } ?? false }

    /// Where the song is right now. Finer than `time`, for lyrics.
    var livePosition: TimeInterval { filePlayer?.currentTime ?? (appleBatch.isEmpty || expected != nil ? time : apple.playbackTime) }

    private func moved(to track: UUID) {
        let elapsed = Date().timeIntervalSince(startedAt)
        let before = queue
        let position = time
        guard let passed = queue.follow(to: track) else {
            // The user went back from the lock screen, or Apple's player holds a song that left our queue.
            startedAt = Date()
            return
        }
        let lengths = passed.compactMap { library.byID[$0]?.duration }
        if passed.count == 1, let first = before.current, let song = library.byID[first], song.duration > 0, position > 0,
           elapsed < song.duration * 0.8 {
            library.log(PlayEvent(trackID: first, date: Date(), heard: position / song.duration, skipped: position / song.duration < 0.85))
        } else if elapsed >= lengths.reduce(0, +) * 0.9 {
            // Enough time went by for every passed song to play in full.
            for id in passed { library.log(PlayEvent(trackID: id, date: Date(), heard: 1, skipped: false)) }
        }
        // Otherwise songs were skipped while the app slept and there is no telling which, so nothing is learned.
        startedAt = Date()
    }

    /// Called when the app comes back to the front.
    func catchUp() { tick(); handOverToCar() }

    // MARK: Lock screen (own files only, Apple's player shows its own)

    /// Whether the lock screen and the car take the song and their buttons from this app. Off while Apple's player plays:
    /// it shows its own songs, and next to it this app would look like a second player that has no song name.
    @ObservationIgnored private var ownsRemote = false {
        didSet {
            guard ownsRemote != oldValue else { return }
            if ownsRemote { setUpRemote() } else { giveUpRemote() }
        }
    }

    private func setUpRemote() {
        let remote = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor (Player) -> Void) {
            command.addTarget { [weak self] _ in
                guard let self else { return .commandFailed }
                Task { @MainActor in action(self) }
                return .success
            }
        }
        on(remote.playCommand) { if !$0.isPlaying { $0.toggle() } }
        on(remote.pauseCommand) { if $0.isPlaying { $0.toggle() } }
        on(remote.togglePlayPauseCommand) { $0.toggle() }
        on(remote.nextTrackCommand) { $0.next() }
        on(remote.previousTrackCommand) { $0.previous() }
        remote.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let self, let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = event.positionTime
            Task { @MainActor in self.seek(to: position) }
            return .success
        }
    }

    private func giveUpRemote() {
        let remote = MPRemoteCommandCenter.shared()
        for command in [remote.playCommand, remote.pauseCommand, remote.togglePlayPauseCommand, remote.nextTrackCommand,
                        remote.previousTrackCommand, remote.changePlaybackPositionCommand] { command.removeTarget(nil) }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func updateNowPlaying() {
        guard let filePlayer, let track = current else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPMediaItemPropertyPlaybackDuration: filePlayer.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: filePlayer.currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: filePlayer.isPlaying ? 1.0 : 0.0,
        ]
    }

    @objc nonisolated private func interrupted(_ note: Notification) {
        let ended = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.ended.rawValue
        let options = AVAudioSession.InterruptionOptions(rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
        Task { @MainActor in
            guard let filePlayer = self.filePlayer else { return }
            if ended, options.contains(.shouldResume) { filePlayer.play() }
            self.isPlaying = filePlayer.isPlaying
            self.updateNowPlaying()
        }
    }

    /// Pauses when headphones come out.
    @objc nonisolated private func routeChanged(_ note: Notification) {
        let isGone = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
        Task { @MainActor in
            if isGone { if self.filePlayer != nil, self.isPlaying { self.toggle() }; return }
            // A car needs a moment after plugging in before it listens for songs.
            try? await Task.sleep(for: .seconds(1))
            self.handOverToCar()
        }
    }
}

extension Player: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.logListen(skipped: false, heardAll: true)
            self.step(ended: true)
        }
    }
}
