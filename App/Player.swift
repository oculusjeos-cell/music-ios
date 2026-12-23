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

    @ObservationIgnored private let library: Library
    @ObservationIgnored private let apple = ApplicationMusicPlayer.shared
    @ObservationIgnored private var filePlayer: AVAudioPlayer?
    /// Songs in Apple's queue right now, by the id of their queue entry.
    @ObservationIgnored private var appleBatch: [(entry: String, track: UUID)] = []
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
        setUpRemote()
    }

    // MARK: Controls

    func play(_ tracks: [MusicCore.Track], startingAt index: Int = 0, reasons: [UUID: String] = [:]) {
        logListen(skipped: true)
        self.reasons = reasons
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

    func next() { logListen(skipped: true); step() }

    func previous() {
        if time > 4 { seek(to: 0); return }
        logListen(skipped: true)
        queue.goBack()
        load()
    }

    func seek(to seconds: TimeInterval) {
        time = seconds
        if let filePlayer { filePlayer.currentTime = seconds; updateNowPlaying() } else { apple.playbackTime = seconds }
    }

    func setShuffle(_ on: Bool) { queue.setShuffle(on); refreshAppleQueue() }
    func setRepeat(_ mode: RepeatMode) { queue.repeatMode = mode; refreshAppleQueue() }
    func playNext(_ track: MusicCore.Track) { queue.playNext(track.id); refreshAppleQueue() }
    func addToQueue(_ track: MusicCore.Track) { queue.addToQueue(track.id); refreshAppleQueue() }
    func moveUpNext(from offset: Int, to target: Int) { queue.moveUpNext(from: offset, to: target); refreshAppleQueue() }

    /// Plays a song from the up next list right away.
    func skip(to offset: Int) {
        guard queue.upNext.indices.contains(offset) else { return }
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
        play(picks.compactMap { library.byID[$0.trackID] }, reasons: Dictionary(picks.map { ($0.trackID, $0.reason) }, uniquingKeysWith: { a, _ in a }))
    }

    // MARK: Moving through the queue

    private func step(ended: Bool = false) {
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
        filePlayer?.stop()
        filePlayer = nil
        appleBatch = []
        appleHasPlayed = false
        ticker?.invalidate()
        time = 0
        startedAt = Date()
        liveQuality = nil
        guard let track = current else { apple.stop(); isPlaying = false; isLoading = false; updateNowPlaying(); return }
        if let url = library.url(for: track) {
            apple.stop()
            playFile(track, url)
        } else {
            isLoading = true
            loadTask = Task { await playApple(resumeAt: 0) }
        }
        ticker = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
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

    private func playApple(resumeAt: TimeInterval) async {
        topUp()
        guard let wanted = current else { return }
        do {
            let playable = try await AppleMusic.playable(appleRun())
            guard !Task.isCancelled, queue.current == wanted.id else { return }
            guard playable.first?.track.id == wanted.id else { throw AppleMusic.Failure.notFound }
            let entries = playable.map { MusicPlayer.Queue.Entry($0.song) }
            appleBatch = zip(entries, playable).map { ($0.id, $1.track.id) }
            apple.queue = ApplicationMusicPlayer.Queue(entries, startingAt: entries[0])
            apple.state.repeatMode = queue.repeatMode == .one ? .one : MusicPlayer.RepeatMode.none
            apple.state.shuffleMode = .off
            try await apple.prepareToPlay()
            if resumeAt > 0 { apple.playbackTime = resumeAt }
            guard !Task.isCancelled else { return }
            try await apple.play()
            isLoading = false
            syncWithApple()
        } catch {
            guard !Task.isCancelled else { return }
            appleBatch = []
            isLoading = false
            isPlaying = false
            fail(error)
        }
    }

    /// Rebuilds Apple's list after the user changes what comes next.
    private func refreshAppleQueue() {
        guard !appleBatch.isEmpty, current != nil, appleRun().map(\.id) != appleBatch.map(\.track) else { return }
        let position = apple.playbackTime, playing = isPlaying
        guard playing else { appleBatch = []; return }
        loadTask?.cancel()
        loadTask = Task { await playApple(resumeAt: position) }
    }

    private func syncWithApple() {
        guard filePlayer == nil, !appleBatch.isEmpty, !isLoading else { return }
        let status = apple.state.playbackStatus
        isPlaying = status == .playing
        if isPlaying { appleHasPlayed = true }
        switch apple.state.audioVariant {
        case .lossless?: liveQuality = "Lossless"
        case .highResolutionLossless?: liveQuality = "Hi-Res Lossless"
        case .dolbyAtmos?: liveQuality = "Dolby Atmos"
        case .dolbyAudio?: liveQuality = "Dolby Audio"
        case .lossyStereo?: liveQuality = "Standard"
        default: liveQuality = nil
        }

        if let entry = apple.queue.currentEntry, let playing = appleBatch.first(where: { $0.entry == entry.id })?.track, playing != queue.current {
            moved(to: playing)
        } else if appleHasPlayed, queue.current == appleBatch.last?.track, status == .stopped || (status == .paused && nearEnd && apple.playbackTime < 1) {
            // Apple's batch ran out, so the next song is a file or a new batch.
            logListen(skipped: false, heardAll: true)
            step(ended: true)
            return
        }
        time = apple.playbackTime
    }

    private var nearEnd: Bool { current.map { $0.duration > 0 && time > $0.duration - 3 } ?? false }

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

    private func updateNowPlaying() {
        guard let filePlayer, let track = current else { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil; return }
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
