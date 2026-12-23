import AuthenticationServices
import CryptoKit
import MusicCore
import Observation
import Security

/// Signs in to Spotify and reads playlist names and song names. Spotify never provides audio.
@MainActor @Observable
final class SpotifyLogin: NSObject {
    static let redirect = "playhead://spotify"

    /// Names this app to Spotify. It is public by design, the sign-in is protected by PKCE instead of a secret.
    static let clientID = Bundle.main.object(forInfoDictionaryKey: "SpotifyClientID") as? String ?? ""

    /// The name on the Spotify account that is logged in.
    private(set) var accountName = UserDefaults.standard.string(forKey: "spotifyName")
    private(set) var isConnected = Keychain.read("spotifyRefresh") != nil
    private(set) var isBusy = false

    @ObservationIgnored private var session: ASWebAuthenticationSession?

    private struct Token: Decodable { let access_token: String; let refresh_token: String? }

    enum Failure: LocalizedError {
        case refused(Int), cancelled
        var errorDescription: String? {
            switch self {
            case .refused(403): "Spotify refused this account. It has to be on the app's user list at developer.spotify.com, and the app's owner needs Premium."
            case .refused(429): "Spotify's limit was reached. Try again later."
            case .refused(let code): "Spotify returned an error (\(code)). Try signing in again."
            case .cancelled: "Sign-in was cancelled."
            }
        }
    }

    func fetchPlaylists() async throws -> [ImportedPlaylist] {
        isBusy = true
        defer { isBusy = false }
        let token = try await accessToken()
        await readName(token)
        let liked: [SpotifyAPI.SavedTrack] = try await all("https://api.spotify.com/v1/me/tracks?limit=50", token)
        var result = [ImportedPlaylist(name: "Liked Songs", isLikedSongs: true, songs: liked.compactMap { $0.track?.reference })]
        let lists: [SpotifyAPI.PlaylistSummary] = try await all("https://api.spotify.com/v1/me/playlists?limit=50", token)
        for list in lists {
            do {
                let items: [SpotifyAPI.PlaylistItem] = try await all("https://api.spotify.com/v1/playlists/\(list.id)/items?limit=50", token)
                result.append(ImportedPlaylist(name: list.name, songs: items.compactMap { $0.song?.reference }))
            } catch Failure.refused(let code) where code == 403 || code == 404 {
                continue // Spotify only shares the songs of playlists the user owns.
            }
        }
        return result
    }

    func disconnect() {
        Keychain.write("spotifyRefresh", nil)
        UserDefaults.standard.removeObject(forKey: "spotifyName")
        accountName = nil
        isConnected = false
    }

    private func readName(_ token: String) async {
        struct Me: Decodable { let display_name: String?; let id: String? }
        var request = URLRequest(url: URL(string: "https://api.spotify.com/v1/me")!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let data = try? await send(request), let me = try? JSONDecoder().decode(Me.self, from: data) else { return }
        accountName = me.display_name ?? me.id
        UserDefaults.standard.set(accountName, forKey: "spotifyName")
    }

    private func all<Item: Decodable>(_ address: String, _ token: String) async throws -> [Item] {
        var next = URL(string: address), items: [Item] = []
        while let url = next {
            var request = URLRequest(url: url)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let page = try JSONDecoder().decode(SpotifyAPI.Page<Item>.self, from: try await send(request))
            items += page.items
            next = page.next
        }
        return items
    }

    private func send(_ request: URLRequest) async throws -> Data {
        for attempt in 0..<4 {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            if http.statusCode == 200 { return data }
            let wait = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 5
            guard http.statusCode == 429, attempt < 3, wait <= 60 else { throw Failure.refused(http.statusCode) }
            try await Task.sleep(for: .seconds(wait))
        }
        throw Failure.refused(429)
    }

    private func accessToken() async throws -> String {
        if let refresh = Keychain.read("spotifyRefresh"),
           let token = try? await token(["grant_type": "refresh_token", "refresh_token": refresh]) { return token }
        return try await signIn()
    }

    private func signIn() async throws -> String {
        let verifier = Self.random(), state = Self.random()
        let challenge = Self.urlSafe(Data(SHA256.hash(data: Data(verifier.utf8))))
        var link = URLComponents(string: "https://accounts.spotify.com/authorize")!
        link.queryItems = ["client_id": Self.clientID, "response_type": "code", "redirect_uri": Self.redirect, "state": state,
                           "scope": "user-library-read playlist-read-private playlist-read-collaborative",
                           "code_challenge_method": "S256", "code_challenge": challenge].map { URLQueryItem(name: $0, value: $1) }
        let answer: URL = try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: link.url!, callbackURLScheme: "playhead") { url, error in
                if let url { continuation.resume(returning: url) } else {
                    let closed = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
                    continuation.resume(throwing: closed ? Failure.cancelled : error ?? Failure.cancelled)
                }
            }
            session.presentationContextProvider = self
            self.session = session
            session.start()
        }
        let items = URLComponents(url: answer, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard items.first(where: { $0.name == "state" })?.value == state, let code = items.first(where: { $0.name == "code" })?.value
        else { throw Failure.cancelled }
        return try await token(["grant_type": "authorization_code", "code": code, "redirect_uri": Self.redirect, "code_verifier": verifier])
    }

    private func token(_ fields: [String: String]) async throws -> String {
        var request = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        request.httpBody = Data(fields.merging(["client_id": Self.clientID]) { a, _ in a }
            .map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: safe) ?? "")" }.joined(separator: "&").utf8)
        let token = try JSONDecoder().decode(Token.self, from: try await send(request))
        if let refresh = token.refresh_token { Keychain.write("spotifyRefresh", refresh) }
        isConnected = true
        return token.access_token
    }

    private static func random() -> String { urlSafe(SymmetricKey(size: .init(bitCount: 512)).withUnsafeBytes { Data($0) }) }

    private static func urlSafe(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

extension SpotifyLogin: ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
    }
}

enum Keychain {
    private static func query(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "playhead", kSecAttrAccount as String: name]
    }

    static func read(_ name: String) -> String? {
        var result: AnyObject?
        SecItemCopyMatching(query(name).merging([kSecReturnData as String: true]) { a, _ in a } as CFDictionary, &result)
        return (result as? Data).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func write(_ name: String, _ value: String?) {
        SecItemDelete(query(name) as CFDictionary)
        guard let value else { return }
        SecItemAdd(query(name).merging([kSecValueData as String: Data(value.utf8),
                                        kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]) { a, _ in a } as CFDictionary, nil)
    }
}
