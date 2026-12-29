import SwiftUI

@main
struct PlayheadApp: App {
    @State private var model = AppModel()
    @State private var navigator = Navigator()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(navigator)
                .environment(model.library)
                .environment(model.player)
                .environment(model.importer)
                .environment(model.spotify)
                .environment(model.releases)
                .environment(model.taste)
                .environment(model.output)
                .environment(\.openDriveMode, { model.share.openDriveMode() })
                .preferredColorScheme(.dark)
                .task { await model.start() }
                .onChange(of: phase) { _, phase in
                    if phase == .active { model.share.collect(); model.output.refresh() }
                    if phase == .active, !ProcessInfo.processInfo.arguments.contains("-uitest") { model.player.catchUp(); Task { await model.importer.syncIfNeeded(); model.importer.continueIfNeeded(); model.importer.fixAlbums(); await model.taste.refreshIfNeeded(); await model.releases.refresh(from: model.library) } }
                    if phase == .background { model.library.saveNow(); model.share.shareSession(); model.share.shareLibrary() }
                }
        }
    }
}

extension EnvironmentValues {
    /// Opens Redline's Drive mode with the music.
    @Entry var openDriveMode: @MainActor () -> Void = {}
}

@MainActor
final class AppModel {
    let library: Library
    let player: Player
    let importer: Importer
    let spotify = SpotifyLogin()
    let releases = NewReleases()
    let taste: TasteStore
    let output = AudioOutput()
    let share: DriveShare

    init() {
        let isUITest = ProcessInfo.processInfo.arguments.contains("-uitest")
        library = Library(folder: isUITest ? .temporaryDirectory.appending(path: UUID().uuidString) : .applicationSupportDirectory)
        if isUITest, !ProcessInfo.processInfo.arguments.contains("-empty") { library.loadSample() }
        player = Player(library: library)
        taste = TasteStore(library: library)
        share = DriveShare(library: library, player: player)
        if isUITest { UserDefaults.standard.set(false, forKey: "unfinishedImport") }
        importer = Importer(library: library)
        if isUITest, ProcessInfo.processInfo.arguments.contains("-imported") {
            importer.add([.init(name: "Liked Songs", isLikedSongs: true, songs: [.init(title: "Example", artist: "Someone")])], origin: .spotifyFile)
            importer.findSongs()
        }
    }

    func start() async {
        await taste.refreshTaste()
        share.shareLibrary()
        guard !ProcessInfo.processInfo.arguments.contains("-uitest") else { return }
        DiagnosticLog.note("opened, \(library.tracks.count) songs, \(library.playlists.count) lists, \(library.playlists.map(\.missing.count).reduce(0, +)) missing")
        await importer.syncIfNeeded()
        importer.continueIfNeeded()
        await AppleMusic.refreshDownloads(in: library)
        importer.fixAlbums()
        await player.warmUp()
        await taste.refreshIfNeeded()
        await releases.refresh(from: library)
        await library.measureSound()
    }
}
