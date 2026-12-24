import MusicCore
import SwiftUI
import UniformTypeIdentifiers

struct ImportView: View {
    private enum Picker { case spotify, audio }

    @Environment(Library.self) private var library
    @Environment(Importer.self) private var importer
    @Environment(SpotifyLogin.self) private var spotify
    @Environment(TasteStore.self) private var taste
    @Environment(\.dismiss) private var dismiss
    @State private var picker = Picker.spotify
    @State private var showsPicker = false
    @State private var note: String?
    @State private var isCopying = false
    @State private var showsMore = false

    var body: some View {
        Form {
            if importer.isRunning {
                Section {
                    ProgressView(value: Double(importer.done), total: Double(max(importer.total, 1))) {
                        Text("Finding songs: \(importer.done) of \(importer.total)")
                    }
                    Button("Stop", role: .destructive) { importer.stop() }
                }
            } else if importer.isUnfinished {
                ImportStatus().listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            } else if let text = note ?? importer.message { Section { Text(text) } }

            Section {
                SpotifyButton().listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            } footer: { Text("Brings in all your playlists and liked songs.") }

            Section {
                Button("Choose audio files") { picker = .audio; showsPicker = true }.disabled(isCopying)
                if isCopying { HStack { ProgressView(); Text("Copying songs") } }
            } header: { Text("Your own files") } footer: {
                Text("From this phone, Google Drive or iCloud. FLAC and ALAC are kept exactly as they are and always play offline.")
            }

            Section { Toggle("Show other ways to import", isOn: $showsMore.animation()) }

            if showsMore {
            Section {
                Button { Task { await importer.syncAppleMusic() } } label: {
                    HStack {
                        Text(importer.isLinked ? "Update from Apple Music now" : "Use my Apple Music library").fontWeight(.semibold)
                        Spacer()
                        if importer.isSyncing { ProgressView() }
                    }
                }
                .disabled(importer.isSyncing)
            } footer: { Text("After the first time, this happens by itself each time you open the app.") }

            // Direct login, only in builds that carry their own Spotify client ID.
            if !SpotifyLogin.clientID.isEmpty {
                Section {
                    Button("Log in directly") { Task { await importer.importFromSpotify(spotify) } }.disabled(spotify.isBusy || importer.isRunning)
                }
            }

            Section {
                Button("Choose Spotify data files") { picker = .spotify; showsPicker = true }.disabled(importer.isRunning)
            } header: { Text("Spotify data file") } footer: {
                Text("No login needed. Ask for your data on Spotify's privacy page, unzip what they email you, then choose Playlist1.json and YourLibrary.json. For your listening history, open Your stats on Home.")
            }
            }
        }
        .navigationTitle("Import music")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Done") { dismiss() } }
        .fileImporter(isPresented: $showsPicker, allowedContentTypes: picker == .audio ? [.audio] : [.json], allowsMultipleSelection: true) { result in
            note = nil
            guard case .success(let urls) = result else { return }
            if picker == .audio { copy(urls); return }
            let history = importer.addSpotifyFiles(urls)
            if !history.isEmpty { Task { await taste.addFiles(history) } }
        }
    }

    private func copy(_ urls: [URL]) {
        isCopying = true
        Task {
            var failed: [String] = []
            for url in urls { do { try await library.addFile(at: url) } catch { failed.append(url.lastPathComponent) } }
            isCopying = false
            note = failed.isEmpty ? "Added \(urls.count) songs." : "Couldn't add: \(failed.joined(separator: ", "))"
            await library.measureSound()
        }
    }
}

/// How far an import is, or why it stopped and a way to carry on. Carrying on needs no new login.
struct ImportStatus: View {
    @Environment(Importer.self) private var importer

    var body: some View {
        if importer.isRunning {
            ProgressView(value: Double(importer.done), total: Double(max(importer.total, 1))) {
                Text("Finding songs: \(importer.done) of \(importer.total)").font(.subheadline)
            }
        } else if importer.isUnfinished {
            VStack(alignment: .leading, spacing: 12) {
                Text(importer.message ?? "Some imported songs still need to be looked up.").font(.subheadline)
                HStack(spacing: 16) {
                    Button("Try again") { importer.findSongs() }.buttonStyle(.borderedProminent).accessibilityIdentifier("retryImport")
                    ReportButton().font(.subheadline)
                }
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(.white.opacity(0.1), in: .rect(cornerRadius: 16))
        }
    }
}

/// The one-tap way in: opens Spotify's own login page, then imports everything.
struct SpotifyButton: View {
    @Environment(Importer.self) private var importer
    @State private var showsLogin = false

    var body: some View {
        Button { showsLogin = true } label: {
            Text("Log in with Spotify").font(.headline).foregroundStyle(.black)
                .frame(maxWidth: .infinity, minHeight: 54)
                .background(Color(red: 0.12, green: 0.84, blue: 0.38), in: .capsule)
        }
        .buttonStyle(.plain)
        .disabled(importer.isRunning)
        .accessibilityIdentifier("spotifyLogin")
        .fullScreenCover(isPresented: $showsLogin) { SpotifyImportView() }
    }
}
