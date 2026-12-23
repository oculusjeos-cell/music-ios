import MusicCore
import SwiftUI
import WebKit

/// Spotify import through exportify.app, a free open source tool with its own Spotify approval.
/// The user signs in on Spotify's own page. This app presses the tool's two buttons and reads the file it makes.
struct SpotifyImportView: View {
    @Environment(Importer.self) private var importer
    @Environment(\.dismiss) private var dismiss
    @State private var session = SpotifyWebSession()
    @State private var showsPage = false

    private var coversPage: Bool { !showsPage && session.stage != .signIn }

    var body: some View {
        NavigationStack {
            ZStack {
                WebPage(webView: session.webView).opacity(coversPage ? 0 : 1).allowsHitTesting(!coversPage)
                if coversPage { progress }
                if let popup = session.popup { WebPage(webView: popup).id(ObjectIdentifier(popup)) }
            }
            .safeAreaInset(edge: .bottom) {
                if session.stage == .signIn, !showsPage, session.popup == nil {
                    Text(session.isAskingApple
                        ? "Asking your iPhone for Face ID. If it doesn't show within 10 seconds, Apple's own page opens. Tap Passwords above the keyboard there to fill it in with Face ID."
                        : "This is Spotify's own page. Sign in with Apple or your email. Google doesn't allow its button inside apps.")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .padding(12).frame(maxWidth: .infinity).background(.bar)
                }
            }
            .navigationTitle("Spotify").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if session.popup == nil { Button("Cancel") { dismiss() } } else { Button("Back") { session.closePopup() } }
                }
            }
        }
        .interactiveDismissDisabled()
        .onAppear { session.start() }
        .onDisappear { session.stop() }
        .onChange(of: session.playlists) { _, found in
            guard let found else { return }
            importer.add(found, origin: .spotifyFile)
            importer.findSongs()
            dismiss()
        }
    }

    private var progress: some View {
        VStack(spacing: 18) {
            if let problem = session.problem {
                Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(.secondary)
                Text(problem).multilineTextAlignment(.center)
                Button("Try again") { session.start() }.buttonStyle(.borderedProminent)
            } else {
                ProgressView().controlSize(.large)
                Text(session.stage == .exporting ? "Getting your playlists and liked songs" : "Opening Spotify").font(.title3.bold())
                if session.stage == .exporting { Label(session.accountName.map { "Logged in as \($0)" } ?? "Logged in to Spotify", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                if let detail = session.detail { Text(detail).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center) }
            }
            Button("Show the page") { showsPage = true }.font(.footnote)
            Text("Uses Exportify, a free tool. It only reads your playlists.").font(.footnote).foregroundStyle(.secondary)
        }
        .padding(30).frame(maxWidth: .infinity, maxHeight: .infinity).background(.background)
    }
}

private struct WebPage: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

@MainActor @Observable
final class SpotifyWebSession: NSObject {
    enum Stage { case opening, signIn, exporting }

    private static let host = "exportify.app"

    private(set) var stage = Stage.opening
    private(set) var accountName: String?
    private(set) var detail: String?
    private(set) var problem: String? {
        didSet { if let problem { DiagnosticLog.failed("Spotify import at \(stage)", CocoaError(.featureUnsupported, userInfo: [NSLocalizedDescriptionKey: problem])) } }
    }
    private(set) var playlists: [ImportedPlaylist]?

    /// A window opened by the sign-in page.
    private(set) var popup: WKWebView?
    /// iOS first tries its own sign-in sheet for "Continue with Apple". Until that answers, the page shows no change at all.
    private(set) var isAskingApple = false

    @ObservationIgnored let webView = WKWebView()
    @ObservationIgnored private var watcher: Task<Void, Never>?
    @ObservationIgnored private var file: URL?

    override init() {
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
    }

    func closePopup() { popup = nil }

    func start() {
        problem = nil
        popup = nil
        stage = .opening
        webView.load(URLRequest(url: URL(string: "https://\(Self.host)/")!))
    }

    func stop() { watcher?.cancel(); webView.stopLoading() }

    /// Looks at Exportify's page twice a second and presses "Get started", then "Export all". Never runs on Spotify's pages.
    private func watch() {
        watcher?.cancel()
        watcher = Task {
            var pressedLogin = false, pressedExport = false, waited = 0
            while !Task.isCancelled, webView.url?.host() == Self.host {
                let state = try? await webView.callAsyncJavaScript(Self.look, arguments: ["pressLogin": !pressedLogin, "pressExport": !pressedExport],
                                                                  in: nil, contentWorld: .defaultClient) as? [String: Any]
                if Task.isCancelled { return }
                if state?["login"] as? Bool == true { pressedLogin = true }
                if state?["export"] as? Bool == true { pressedExport = true }
                if let error = state?["error"] as? String, !error.isEmpty { problem = "Spotify's export stopped. \(error)"; return }
                if let name = state?["name"] as? String, !name.isEmpty { accountName = name }
                if state?["ready"] as? Bool == true { stage = .exporting }
                if let text = state?["progress"] as? String, !text.isEmpty { detail = text }
                waited = pressedLogin || pressedExport ? 0 : waited + 1
                if waited > 60 { problem = "The import page didn't load. Check your connection and try again."; return }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    private static let look = """
        const text = (query) => (document.querySelector(query)?.innerText ?? '').trim();
        const press = (query, wanted) => {
            const button = document.querySelector(query);
            if (!wanted || !button || button.disabled) return false;
            button.click();
            return true;
        };
        // Liked songs come first and show only the account's id, so the name comes from one of its own playlists.
        const owner = () => {
            const links = [...document.querySelectorAll('#playlists tbody td:nth-child(3) a')];
            const me = links[0];
            return links.find((link) => link.href === me.href && link.innerText !== me.innerText)?.innerText ?? '';
        };
        const error = text('#loginError') || text('#apiError');
        return {
            error: error,
            ready: !!document.querySelector('#playlists tbody'),
            name: owner(),
            progress: text('#playlists .progress'),
            login: !error && press('#loginButton', pressLogin),
            export: !error && press('#playlists th.export button', pressExport),
        };
        """
}

extension SpotifyWebSession: WKUIDelegate {
    // Without this, a web view silently drops every window that a page opens.
    // The new view must use the given configuration, so that it can hand the result back to Spotify's page.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        let opened = WKWebView(frame: webView.bounds, configuration: configuration)
        opened.uiDelegate = self
        popup = opened
        return opened
    }

    func webViewDidClose(_ webView: WKWebView) {
        if webView === popup { closePopup() }
    }
}

extension SpotifyWebSession: WKNavigationDelegate, WKDownloadDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if webView.url?.host() == Self.host { stage = .opening; watch() } else { watcher?.cancel(); stage = .signIn }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        // Moving on to another page also ends a load, which is not a failure.
        guard (error as? URLError)?.code != .cancelled, (error as NSError).domain != "WebKitErrorDomain" else { return }
        stage = .opening
        problem = error.localizedDescription
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        if action.targetFrame?.isMainFrame == true { isAskingApple = action.request.url?.host() == "appleid.apple.com" }
        return action.shouldPerformDownload ? .download : .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        response.canShowMIMEType ? .allow : .download
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { download.delegate = self }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString + ".zip")
        file = url
        return url
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let file else { return }
        defer { try? FileManager.default.removeItem(at: file) }
        watcher?.cancel()
        do {
            playlists = try ExportifyFile.read(Data(contentsOf: file)) { try (($0 as NSData).decompressed(using: .zlib)) as Data }
        } catch { problem = "The export couldn't be read. Please try again." }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) { problem = error.localizedDescription }
}
