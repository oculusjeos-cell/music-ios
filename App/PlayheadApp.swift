import SwiftUI

@main
struct PlayheadApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model.library)
                .environment(model.player)
                .environment(model.importer)
                .environment(model.spotify)
                .preferredColorScheme(.dark)
                .task { await model.start() }
                .onChange(of: phase) { _, phase in
                    if phase == .active { model.player.catchUp(); Task { await model.importer.syncIfNeeded() } }
                    if phase == .background { model.library.saveNow() }
                }
        }
    }
}

@MainActor
final class AppModel {
    let library: Library
    let player: Player
    let importer: Importer
    let spotify = SpotifyLogin()

    init() {
        let isUITest = ProcessInfo.processInfo.arguments.contains("-uitest")
        library = Library(folder: isUITest ? .temporaryDirectory.appending(path: UUID().uuidString) : .applicationSupportDirectory)
        if isUITest, !ProcessInfo.processInfo.arguments.contains("-empty") { library.loadSample() }
        player = Player(library: library)
        importer = Importer(library: library)
    }

    func start() async {
        guard !ProcessInfo.processInfo.arguments.contains("-uitest") else { return }
        await importer.syncIfNeeded()
        await AppleMusic.refreshDownloads(in: library)
        await library.measureSound()
    }
}
