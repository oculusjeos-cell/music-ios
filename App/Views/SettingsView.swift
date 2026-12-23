import SwiftUI

struct SettingsView: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(SpotifyLogin.self) private var spotify
    @State private var confirmsReset = false
    @State private var confirmsDisconnect = false

    var body: some View {
        @Bindable var player = player
        Form {
            Section {
                Toggle("Keep playing when a list ends", isOn: $player.autoplay)
            } footer: { Text("Your mix picks what comes next.") }
            Section {
                Button("Open Settings") { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) }
            } header: { Text("Audio quality") } footer: {
                Text("Apple Music plays at the quality set in Settings, Apps, Music, Audio Quality. Turn on Lossless there. The player shows what you're really hearing. Bluetooth headphones can't carry lossless.")
            }
            Section {
                ReportButton()
            } header: { Text("Help fix problems") } footer: {
                Text("Says what failed and why. It holds no logins, names or songs, and nothing is sent until you share it.")
            }
            Section {
                Button("Reset what it learned", role: .destructive) { confirmsReset = true }
                if spotify.isConnected { Button("Disconnect Spotify", role: .destructive) { confirmsDisconnect = true } }
            } footer: { Text("\(library.events.count) plays and skips learned. They stay on this phone.") }
        }
        .navigationTitle("Settings")
        .confirmationDialog("Forget all plays, skips and blocked songs?", isPresented: $confirmsReset, titleVisibility: .visible) {
            Button("Reset", role: .destructive) { library.resetTaste() }
        }
        .confirmationDialog("Disconnecting also removes the playlists imported through Spotify login. Their songs stay in your library.",
                            isPresented: $confirmsDisconnect, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) { spotify.disconnect(); library.removeSpotifyLoginData() }
        }
    }
}
