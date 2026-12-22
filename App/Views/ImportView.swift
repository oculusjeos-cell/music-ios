import MusicCore
import SwiftUI
import UniformTypeIdentifiers

struct ImportView: View {
    private enum Picker { case spotify, audio }

    @Environment(Library.self) private var library
    @Environment(Importer.self) private var importer
    @Environment(SpotifyLogin.self) private var spotify
    @Environment(\.dismiss) private var dismiss
    @State private var picker = Picker.spotify
    @State private var showsPicker = false
    @State private var note: String?
    @State private var isCopying = false

    var body: some View {
        @Bindable var spotify = spotify
        Form {
            if importer.isRunning {
                Section {
                    ProgressView(value: Double(importer.done), total: Double(max(importer.total, 1))) {
                        Text("Finding songs: \(importer.done) of \(importer.total)")
                    }
                    Button("Stop", role: .destructive) { importer.stop() }
                }
            } else if let text = note ?? importer.message { Section { Text(text) } }

            Section {
                TextField("Client ID", text: $spotify.clientID).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button(spotify.isConnected ? "Import again from Spotify" : "Log in with Spotify") { importFromSpotify() }
                    .disabled(spotify.clientID.isEmpty || spotify.isBusy || importer.isRunning)
                if spotify.isBusy { HStack { ProgressView(); Text("Reading your playlists") } }
            } header: { Text("Spotify login") } footer: {
                Text("Make a free app at developer.spotify.com/dashboard, add \(SpotifyLogin.redirect) as its redirect address, and paste its client ID here. Needs Premium.")
            }

            Section {
                Button("Choose Spotify data files") { picker = .spotify; showsPicker = true }.disabled(importer.isRunning)
            } header: { Text("Spotify data file") } footer: {
                Text("No login needed. Ask for your data on Spotify's privacy page, unzip what they email you, then choose Playlist1.json and YourLibrary.json. Add the StreamingHistory files too, so your mixes know your taste from day one.")
            }

            Section {
                Button("Choose audio files") { picker = .audio; showsPicker = true }.disabled(isCopying)
                if isCopying { HStack { ProgressView(); Text("Copying songs") } }
            } header: { Text("Your own files") } footer: {
                Text("From this phone, Google Drive or iCloud. FLAC and ALAC are kept exactly as they are and always play offline.")
            }
        }
        .navigationTitle("Import music")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Done") { dismiss() } }
        .fileImporter(isPresented: $showsPicker, allowedContentTypes: picker == .audio ? [.audio] : [.json], allowsMultipleSelection: true) { result in
            note = nil
            guard case .success(let urls) = result else { return }
            if picker == .audio { copy(urls) } else { importer.addSpotifyFiles(urls) }
        }
    }

    private func importFromSpotify() {
        note = nil
        Task {
            do { importer.add(try await spotify.fetchPlaylists(), origin: .spotifyLogin); importer.findSongs() }
            catch { note = error.localizedDescription }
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
