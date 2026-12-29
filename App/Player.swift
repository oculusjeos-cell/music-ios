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

    var current: MusicCore.Track? { queue.current.flatMap { library.byID[$0] } }

    /// Told when the song changes or the music starts or stops.
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private var told: (track: UUID?, playing: Bool) = (nil, false)
    /// Where the song taken over from Redline goes on.
    @ObservationIgnored private var resumeAt: TimeInterval?

    @ObservationIgnored private let library: Library
    @ObservationIgnored private let apple = ApplicationMusicPlayer.shared
    @ObservationIgnored private var filePlayer: AVAudioPlayer?
    /// Songs in Apple's queue right now, by the id of their queue entry.
    @ObservationIgnored private var appleBatch: [(entry: String, track: UUID)] = []
    /// Apple's versions of songs, looked up ahead of time so a tap plays right away.
    @ObservationIgnored private var songs: [UUID: (libraryID: String?, song: Song)] = [:]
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
        watch = apple.state.objectWillChange.merge(with: apple.queue.objectWillChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.syncWithApple() } }
        NotificationCenter.default.addObserver(self, selector: #selector(interrupted), name: AVAudioSession.interruptionNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(routeChanged), name: AVAudioSession.routeChangeNotification, object: nil)
    }

    // MARK: Controls

    /// `shuffle` nil keeps the shuffle button as the user left it.
    func play(_ tracks: [MusicCore.Track], startingAt index: Int = 0, reasons: [UUID: String] = [:], shuffle: Bool? = nil) {
        logListen(skipped: true)
        if let shuffle { queue.setShuffle(shuffle) }
        self.reasons = reasons
        resumeAt = nil
        queue.play(tracks.map(\.id), startingAt: index)
        load()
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
        } else {
            Task { do { try await apple.play() } catch { fail(error) } }
        }
    }

    func next() {
        resumeAt = nil
        logListen(skipped: true)
        topUp()
        let held = neighbor(1)
        queue.advance()
        if let held, held == queue.current { moveApple(to: held, forward: true) } else { load() }
    }

    func previous() {
        if time > 4 || queue.history.isEmpty { seek(to: 0); return }
        resumeAt = nil
        logListen(skipped: true)
        let held = neighbor(-1)
        queue.goBack()
        if let held, held == queue.current { moveApple(to: held, forward: false) } else { load() }
    }

    /// The song Apple's player holds right before or after the current one.
    private func neighbor(_ step: Int) -> UUID? {
        guard filePlayer == nil, !isLoading, let current = queue.current,
              let index = appleBatch.lastIndex(where: { $0.track == current }), appleBatch.indices.contains(index + step) else { return nil }
        return appleBatch[index + step].track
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
        refreshAppleQueue()
    }

    func seek(to seconds: TimeInterval) {
        time = seconds
        if resumeAt != nil { resumeAt = seconds; return }
        if let filePlayer { filePlayer.currentTime = seconds; updateNowPlaying() } else { apple.playbackTime = seconds }
    }

    func setShuffle(_ on: Bool) { queue.setShuffle(on); refreshAppleQueue() }
    func setRepeat(_ mode: RepeatMode) {
        queue.repeatMode = mode
        if !appleBatch.isEmpty { apple.state.repeatMode = mode == .one ? .one : MusicKit.MusicPlayer.RepeatMode.none }
        refreshAppleQueue()
    }
    func playNext(_ track: MusicCore.Track) { queue.playNext(track.id); refreshAppleQueue() }
    func addToQueue(_ track: MusicCore.Track) { queue.addToQueue(track.id); refreshAppleQueue() }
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
        appleBatch = []
        expected = nil
        startedAt = .distantPast
        // The order is Redline's, so nothing is shuffled again. The button keeps showing how it was left.
        let shuffled = queue.isShuffled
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
        queue.advance(ended: ended)
        load()
    }

    private func topUp() {
        guard autoplay, queue.repeatMode == .off, queue.upNext.count < 3, let current else { return }
        let picks = library.recommender.picks(.init(count: 15, adventure: adventure, seeds: [current.id],
                                                    exclude: Set(queue.history.suffix(50) + queue.upNext + [current.id])))
        for pick in picks { reasons[pick.trackID] = pick.reason }
        queue.extend(with: picks.map(\.trackID))
    }

    private func logListen(skipped: Bool, heardAll: Bool = false) {
        guard let current, startedAt != .distantPast else { return }
        let heard = heardAll ? 1 : (current.duration > 0 ? time / current.duration : 0)
        startedAt = .distantPast
        guard heardAll || time > 1 else { return }
        library.log(PlayEvent(trackID: current.id, date: Date(), heard: heard, skipped: skipped && heard < 0.85))
    }

    private func load() {
        loadTask?.cancel()
        fillTask?.cancel()
        skipTask?.cancel()
        skipTask = nil
        expected = nil
        filePlayer?.stop()
        filePlayer = nil
        appleBatch = []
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
        if let filePlayer { time = filePlayer.currentTime } else if !appleBatch.isEmpty { syncWithApple() }
    }

    // MARK: Own files

    private func playFile(_ track: MusicCore.Track, _ url: URL) {
        do {
            let player = try AVAudioPlayer(contentsOf: url)
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback)
            // Asks a connected DAC to run at the file's own rate, so hi-res isn't resampled.
            try? session.setPreferredSampleRate(player.format.sampleRate)
            try session.setActive(true)
            player.delegate = self
            player.play()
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

    /// Starts the current song by itself, which is quick. The songs after it follow while it plays.
    private func playApple() async {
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
            appleBatch = zip(entries, [wanted.id] + ahead.map(\.track)).map { ($0.id, $1) }
            apple.queue = ApplicationMusicPlayer.Queue(entries, startingAt: entries[0])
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
        } catch {
            guard !Task.isCancelled else { return }
            appleBatch = []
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
        // A song downloaded since then has a new copy, which is the one that plays offline.
        songs[track.id].flatMap { $0.libraryID == track.libraryID ? $0.song : nil }
    }

    private func lookUp(_ tracks: [MusicCore.Track]) async throws {
        let unknown = tracks.filter { song(for: $0) == nil }
        guard !unknown.isEmpty else { return }
        for (track, song) in try await AppleMusic.playable(unknown) { songs[track.id] = (track.libraryID, song) }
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
                  let playing = apple.queue.currentEntry, trackID(of: playing) == current,
                  let index = apple.queue.entries.firstIndex(where: { $0.id == playing.id }) else { return }
            let wanted = appleRun().dropFirst().compactMap { track in song(for: track).map { (track: track.id, song: $0) } }
            let first = apple.queue.entries.index(after: index)
            let existing = apple.queue.entries[first...].map { trackID(of: $0) }
            guard let kept = QueueDiff.keep(existing: existing, wanted: wanted.map { Optional($0.track) }) else { return }
            let added = wanted.dropFirst(kept).map { (track: $0.track, entry: MusicKit.MusicPlayer.Queue.Entry($0.song)) }
            let start = apple.queue.entries.index(first, offsetBy: kept)
            apple.queue.entries.replaceSubrange(start..<apple.queue.entries.endIndex, with: added.map(\.entry))
            let stay = Set(apple.queue.entries.map(\.id))
            appleBatch = appleBatch.filter { stay.contains($0.entry) } + added.map { ($0.entry.id, $0.track) }
            // A car reads the names of coming songs from here.
            let unnamed = apple.queue.entries.count { $0.title.isEmpty }
            DiagnosticLog.note("queue changed, \(apple.queue.entries.count) songs, \(unnamed) without a name")
        }
    }

    /// Which of our songs a queue entry is. Apple can give an entry a new id, so its song is the second way to tell.
    private func trackID(of entry: MusicKit.MusicPlayer.Queue.Entry) -> UUID? {
        if let known = appleBatch.first(where: { $0.entry == entry.id }) { return known.track }
        guard case .song(let song)? = entry.item else { return nil }
        let candidates = Set(appleBatch.map(\.track))
        return songs.first { candidates.contains($0.key) && $0.value.song.id == song.id }?.key
    }

    private func syncWithApple() {
        guard filePlayer == nil, !appleBatch.isEmpty, !isLoading else { return }
        let playing = apple.queue.currentEntry.flatMap { trackID(of: $0) }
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

        if let playing, playing != queue.current {
            moved(to: playing)
            DiagnosticLog.note("song changed, \(apple.queue.currentEntry?.title.isEmpty == false ? "has" : "has NO") name")
            refreshAppleQueue()
        } else if appleHasPlayed, queue.current == appleBatch.last?.track, status == .stopped || (status == .paused && nearEnd && apple.playbackTime < 1) {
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
        guard let passed = queue.jump(to: track) else {
            // The user went back from the lock screen.
            while queue.current != track, !queue.history.isEmpty { queue.goBack() }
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
    func catchUp() { tick() }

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
        guard (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
        Task { @MainActor in if self.filePlayer != nil, self.isPlaying { self.toggle() } }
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
