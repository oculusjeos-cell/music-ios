import CryptoKit
import Foundation
import MusicCore
import MusicKit
import OSLog
import SwiftUI

/// What went wrong, sent to the developer by itself so nobody has to describe it. Holds no names, songs, logins or tokens.
/// It is encrypted on the phone and only the developer's private key, which is not in this app or its source, opens it.
/// The mailbox (ntfy.sh) is public, so without that key it holds only noise, and it forgets messages after 12 hours.
@MainActor
enum DiagnosticLog {
    private static let mailbox = URL(string: "https://ntfy.sh/bn-c6fae4b94d600c835646bde4")!
    private static let developerKey = "++qFbvTMIfx00LBIH8shMFM5aS0opOSMeAvpSSCKURU="
    private static let started = Date()
    private static let isTest = ProcessInfo.processInfo.arguments.contains("-uitest") && !ProcessInfo.processInfo.arguments.contains("-sends")
    private static var pending: Task<Void, Never>?
    private static var lines: [String] = []

    static var isOn: Bool {
        get { UserDefaults.standard.object(forKey: "sendsLogs") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "sendsLogs") }
    }

    static func note(_ text: String) {
        lines.append("\(Date().formatted(.iso8601)) \(LogText.clean(text))")
        if lines.count > 120 { lines.removeFirst(lines.count - 120) }
    }

    /// Notes a failure and sends the log a few seconds later, so that failures close together travel as one.
    static func failed(_ step: String, _ error: Error) {
        note("FAILED \(step): \(describe(error))")
        guard isOn, !isTest, pending == nil else { return }
        pending = Task {
            try? await Task.sleep(for: .seconds(4))
            await checkAppleMusic()
            try? await send()
            pending = nil
        }
    }

    /// The whole chain of causes. Apple's outer error is often only "Unknown error".
    nonisolated static func describe(_ error: Error) -> String {
        var parts = [String(reflecting: error)], next: NSError? = error as NSError
        while let current = next, parts.count < 6 {
            let detail = current.userInfo[NSDebugDescriptionErrorKey] as? String ?? current.localizedDescription
            parts.append("\(current.domain) \(current.code) \(detail)")
            next = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return parts.joined(separator: " < ")
    }

    /// Tries each thing a catalog request needs, one by one, to show which one Apple refuses. The tokens themselves are never noted.
    static func checkAppleMusic() async {
        note("permission: \(MusicAuthorization.currentStatus.rawValue)")
        guard MusicAuthorization.currentStatus == .authorized else { return }
        for line in await checkTokens() { note(line) }
        do {
            let plan = try await MusicSubscription.current
            note("subscription: plays \(plan.canPlayCatalogContent), cloud library \(plan.hasCloudLibraryEnabled), can join \(plan.canBecomeSubscriber)")
        } catch { note("subscription: \(describe(error))") }
        do { note("store: \(try await MusicDataRequest.currentCountryCode)") } catch { note("store: \(describe(error))") }
    }

    private nonisolated static func checkTokens() async -> [String] {
        let tokens = DefaultMusicTokenProvider()
        do {
            let token = try await tokens.developerToken(options: .ignoreCache)
            do { _ = try await tokens.userToken(for: token, options: .ignoreCache) } catch { return ["app token: ok", "user token: \(describe(error))"] }
            return ["app token: ok", "user token: ok"]
        } catch { return ["app token: \(describe(error))"] }
    }

    static func text() async -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        let header = "beatsnav \(info["CFBundleVersion"] ?? "?"), iOS \(UIDevice.current.systemVersion), \(model)"
        let system = await systemLines()
        return ([header] + lines + (system.isEmpty ? [] : ["system:"] + system)).joined(separator: "\n")
    }

    static func send() async throws {
        guard !isTest else { return }
        var kept = await text().components(separatedBy: "\n")
        // One message holds 4096 characters. The first line names the build, and the newest lines matter most.
        var message = try seal(kept.joined(separator: "\n"))
        while message.count > 4096, kept.count > 2 {
            kept.removeSubrange(1...max(1, kept.count / 8))
            message = try seal(kept.joined(separator: "\n"))
        }
        var request = URLRequest(url: mailbox)
        request.httpMethod = "POST"
        request.httpBody = Data(message.utf8)
        let (_, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
    }

    private static func seal(_ text: String) throws -> String {
        let key = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: Data(base64Encoded: developerKey)!)
        let once = Curve25519.KeyAgreement.PrivateKey()
        let secret = try once.sharedSecretFromKeyAgreement(with: key)
            .hkdfDerivedSymmetricKey(using: SHA256.self, salt: once.publicKey.rawRepresentation, sharedInfo: Data("beatsnav-log".utf8), outputByteCount: 32)
        let packed = try (Data(text.utf8) as NSData).compressed(using: .zlib) as Data
        return try (once.publicKey.rawRepresentation + ChaChaPoly.seal(packed, using: secret).combined).base64EncodedString()
    }

    private static var model: String {
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    /// What Apple's own music and sign-in code wrote inside this app. It names causes that the errors leave out.
    private static func systemLines() async -> [String] {
        let start = started
        return await Task.detached {
            guard let store = try? OSLogStore(scope: .currentProcessIdentifier),
                  let entries = try? store.getEntries(at: store.position(date: max(start, Date(timeIntervalSinceNow: -300)))) else { return [] }
            var seen = Set<String>()
            let found = entries.compactMap { $0 as? OSLogEntryLog }.filter { entry in
                let source = entry.subsystem.lowercased()
                guard ["music", "itunescloud", "applemediaservices", "appsso", "authenticationservices"].contains(where: source.contains) else { return false }
                let words = entry.composedMessage.lowercased()
                return entry.level == .error || entry.level == .fault || words.contains("fail") || words.contains("error domain")
            }.map { "[\($0.subsystem)] \(LogText.clean(String($0.composedMessage.prefix(900))))" }
            return Array(found.reversed().filter { seen.insert($0).inserted }.prefix(15).reversed())
        }.value
    }
}

/// Gathers the report, then offers it to any app on the phone.
struct ReportButton: View {
    @State private var report: String?

    var body: some View {
        Group {
            if let report { ShareLink("Share report", item: report) } else { Label("Preparing report", systemImage: "hourglass").foregroundStyle(.secondary) }
        }
        .task {
            await DiagnosticLog.checkAppleMusic()
            report = await DiagnosticLog.text()
        }
    }
}
