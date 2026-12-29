import SwiftUI

struct SettingsView: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(SpotifyLogin.self) private var spotify
    @State private var confirmsReset = false
    @State private var sendsLogs = DiagnosticLog.isOn
    @State private var sendResult: String?
    @State private var confirmsDisconnect = false

    var body: some View {
        @Bindable var player = player
        Form {
            Section {
                Toggle("Keep playing when a list ends", isOn: $player.autoplay)
            } footer: { Text("Your mix picks what comes next.\n\nLyrics are written by people on lrclib.net, a free site. It is asked for each song by title, artist, album and length.") }
            Section {
                LabeledContent("Crossfade", value: player.crossfade == 0 ? "Off" : "\(player.crossfade.formatted()) \(player.crossfade == 1 ? "second" : "seconds")")
                Slider(value: $player.crossfade, in: 0...12, step: 0.5) { Text("Crossfade") } minimumValueLabel: { Text("0") } maximumValueLabel: { Text("12") }
                    .accessibilityIdentifier("crossfade")
            } header: { Text("Audio") } footer: {
                Text("Each song fades into the next for this long. A change counts from the next song you pick. Songs that follow each other on an album stay unbroken.\n\nApple doesn't let apps change the equalizer or volume leveling for Apple Music songs.")
            }
            Section {
                Picker("Play through the Music app", selection: $player.carMode) {
                    Text("In the car").tag(Player.CarMode.auto)
                    Text("Always").tag(Player.CarMode.always)
                    Text("Never").tag(Player.CarMode.never)
                }
                .accessibilityIdentifier("carMode")
            } header: { Text("Car screen") } footer: {
                Text("Plugged into a car, your songs play through Apple's Music app in the background, because cars read song names from there. You still control everything here. Crossfade then follows Settings, Apps, Music.")
            }
            Section {
                Button("Open Settings") { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) }
            } header: { Text("Audio quality") } footer: {
                Text("Apple Music plays at the quality set in Settings, Apps, Music, Audio Quality. Turn on Lossless there. The player shows what you're really hearing. Bluetooth headphones can't carry lossless.")
            }
            Section {
                Toggle("Send problem reports", isOn: $sendsLogs)
                Button(sendResult ?? "Send a report now") {
                    sendResult = "Sending"
                    Task {
                        player.noteState()
                        await DiagnosticLog.checkAppleMusic()
                        do { try await DiagnosticLog.send(); sendResult = "Sent" } catch { sendResult = "Couldn't send. Tap to try again." }
                    }
                }
                .disabled(sendResult == "Sending")
                ReportButton()
            } header: { Text("Help fix problems") } footer: {
                Text("When something fails, beatsnav sends an encrypted report through ntfy.sh. It holds no logins, names or songs.")
            }
            Section {
                Button("Reset what it learned", role: .destructive) { confirmsReset = true }
                if spotify.isConnected { Button("Disconnect Spotify", role: .destructive) { confirmsDisconnect = true } }
            } footer: { Text("\(library.events.count) plays and skips learned here. They stay on this phone.\n\nIf you connect stats.fm, beatsnav asks it for your public stats by username.") }
        }
        .onChange(of: sendsLogs) { DiagnosticLog.isOn = sendsLogs }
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
