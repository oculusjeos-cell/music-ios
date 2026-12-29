import AVFoundation
import MusicCore
import Observation
import UIKit

/// Follows what the music is playing on as devices come and go.
@MainActor @Observable
final class AudioOutput: NSObject {
    private(set) var device: OutputDevice

    override init() {
        let (now, port) = Self.read()
        device = now
        super.init()
        DiagnosticLog.note("playing on \(port)")
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: AVAudioSession.routeChangeNotification, object: nil)
    }

    /// Also called when the app comes back, in case a change was missed while it slept.
    func refresh() {
        let (now, port) = Self.read()
        guard now != device else { return }
        device = now
        // The kind of connection only. The name can hold a person's name.
        DiagnosticLog.note("playing on \(port)")
    }

    @objc nonisolated private func changed(_ note: Notification) {
        Task { @MainActor in self.refresh() }
    }

    private static func read() -> (device: OutputDevice, port: String) {
        if ProcessInfo.processInfo.arguments.contains("-uitest") { return (OutputDevice(.bluetooth, reported: "AirPods Pro"), "sample") }
        let phone = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        guard let port = AVAudioSession.sharedInstance().currentRoute.outputs.first else { return (OutputDevice(.builtIn, reported: "", phone: phone), "none") }
        let connection: OutputDevice.Connection = switch port.portType {
        case .builtInSpeaker, .builtInReceiver: .builtIn
        case .headphones, .lineOut: .wired
        case .bluetoothA2DP, .bluetoothLE, .bluetoothHFP: .bluetooth
        case .airPlay: .airPlay
        case .carAudio: .car
        case .usbAudio: .usb
        default: .other
        }
        return (OutputDevice(connection, reported: port.portName, phone: phone), port.portType.rawValue)
    }
}
