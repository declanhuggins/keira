import SwiftUI
import WebKit

/// Only Steam's own pages handle credentials and subscription changes. Keep their
/// website data separate from both wallpaper web views and the native API client.
enum SteamCommunitySite {
    static let profile = URL(string: "https://steamcommunity.com/my/")!
    @MainActor static let store = WKWebsiteDataStore(forIdentifier: UUID(uuidString: "850A8098-7966-4DA8-A817-AB89316BF5D5")!)

    static func permits(_ url: URL) -> Bool {
        url.scheme == "https" && url.port == nil && url.user == nil && url.password == nil &&
        ["steamcommunity.com", "login.steampowered.com", "store.steampowered.com",
         "help.steampowered.com"].contains(url.host?.lowercased() ?? "")
    }

    static func isProfile(_ url: URL) -> Bool {
        let path = url.path.split(separator: "/")
        return permits(url) && url.host == "steamcommunity.com" && path.count == 2 &&
            (path[0] == "profiles" || path[0] == "id")
    }

    @MainActor static func signOut() async {
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        SteamWorkshopCredentials.shared.setCommunityConnected(false)
    }
}

struct SteamCommunitySheet: View {
    var item: WorkshopLinks?
    var subscription: SteamSubscriptionContext?
    var signInTitle: String?
    var onSignIn: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @State private var host = "steamcommunity.com"
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(host, systemImage: "lock.fill").foregroundStyle(.secondary)
                if let signInTitle {
                    Text("Sign in to subscribe to \(signInTitle)").lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                if item == nil {
                    Button("Check Sign-In") { retry() }
                }
                Button(item == nil ? "Cancel" : "Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding()
            Divider()
            if failed {
                ContentUnavailableView {
                    Label("Couldn’t Open Steam", systemImage: "network.slash")
                } actions: {
                    Button("Try Again") { retry() }
                }
            } else {
                SteamCommunityBrowser(item: item, subscription: subscription, host: $host, failed: $failed) {
                    SteamWorkshopCredentials.shared.setCommunityConnected(true)
                    onSignIn()
                    dismiss()
                }
                .id(attempt)
            }
        }
        .frame(minWidth: 650, idealWidth: 860, minHeight: 460, idealHeight: 640)
    }

    private func retry() {
        attempt += 1
        failed = false
    }
}

private struct SteamCommunityBrowser: NSViewRepresentable {
    let item: WorkshopLinks?
    let subscription: SteamSubscriptionContext?
    @Binding var host: String
    @Binding var failed: Bool
    let connected: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = SteamCommunitySite.store
        if let item, let subscription {
            let observer = SteamSubscriptionObserver(links: item, context: subscription) { _ in }
            observer.install(in: config, inline: false)
        }
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.load(URLRequest(url: item?.page ?? SteamCommunitySite.profile, cachePolicy: .reloadIgnoringLocalCacheData))
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {}
    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.navigationDelegate = nil
        view.stopLoading()
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        private let parent: SteamCommunityBrowser
        private var checkingProfile = false
        private var confirmedProfile: URL?
        init(_ parent: SteamCommunityBrowser) { self.parent = parent }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let frame = action.targetFrame, let url = action.request.url else { return .cancel }
            if !frame.isMainFrame { return url.scheme == "https" || url.absoluteString == "about:blank" ? .allow : .cancel }
            guard SteamCommunitySite.permits(url) else { return .cancel }
            if url == SteamCommunitySite.profile { checkingProfile = true }
            return .allow
        }

        // A link to someone else's profile is never evidence of a login.
        func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
            if checkingProfile, let url = webView.url, SteamCommunitySite.isProfile(url) {
                confirmedProfile = url
            }
            checkingProfile = false
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            checkingProfile = false
            if let url = webView.url, SteamCommunitySite.permits(url) {
                parent.host = url.host ?? ""
                if parent.item == nil, url == confirmedProfile { parent.connected() }
            }
            confirmedProfile = nil
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled { parent.failed = true }
        }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled { parent.failed = true }
        }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { parent.failed = true }
    }
}
