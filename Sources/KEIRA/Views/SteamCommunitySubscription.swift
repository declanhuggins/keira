import SwiftUI
import WebKit

/// Display Steam's own button in the inspector. The user clicks the original
/// element. Steam handles the request in WebKit, including all authentication.
/// The isolated content world reports only the button state, never page data.
enum SteamSubscriptionControl {
    // A user paging through Discover should not load each Workshop item's
    // full gallery and videos to display a single subscription control.
    @MainActor private static var mediaRules: WKContentRuleList?

    @MainActor static func prepareInlineView(_ view: WKWebView) async throws {
        if mediaRules == nil {
            let rules = #"""
            [{"trigger":{"url-filter":".*","resource-type":["image","media","font","style-sheet"]},
              "action":{"type":"block"}}]
            """#
            mediaRules = try await WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: "KEIRA.InlineWorkshopButton.v1", encodedContentRuleList: rules)
        }
        if let mediaRules { view.configuration.userContentController.add(mediaRules) }
    }

    static func script(id: String, inline: Bool) -> String? {
        guard let links = WorkshopLinks(id) else { return nil }
        return #"""
        (() => {
          const inline = \#(inline);
          const report = value => window.webkit.messageHandlers.workshopState.postMessage(value);
          if (location.href !== "\#(links.page.absoluteString)") return;
          const button = document.querySelector(".game_area_purchase_game #SubscribeItemBtn");
          const selected = document.getElementById("SubscribeItemOptionSubscribed");
          const action = button?.getAttribute("onclick")?.replace(/[\s'"]/g, "");
          if (document.querySelector('script[src*="/sharedfiles_functions_logged_out.js"]')) {
            report("login");
            return;
          }
          if (!button || !selected || !button.contains(selected) ||
              !/^SubscribeItem\(\#(id),431960\);?$/.test(action) ||
              !document.querySelector('script[src*="/sharedfiles_functions_logged_in.js"]')) {
            report("page");
            return;
          }
          const subscribed = () => button.classList.contains("toggled");
          if (subscribed() !== selected.classList.contains("selected") ||
              (inline && !subscribed() && document.querySelector("#RequiredItems [data-subscribed='0']"))) {
            report("page");
            return;
          }
          let pending = null;
          function update() {
            const current = subscribed();
            if (current !== selected.classList.contains("selected")) return;
            if (inline) button.setAttribute("aria-label", current ? "Unsubscribe" : "Subscribe");
            if (pending !== current) return;
            pending = null;
            report(current ? "subscribed" : "unsubscribed");
          }
          const observer = new MutationObserver(update);
          for (const node of [button, selected]) observer.observe(node, {attributeFilter:["class"]});
          button.addEventListener("click", event => {
            if (!event.isTrusted || pending !== null) {
              event.preventDefault();
              event.stopImmediatePropagation();
              return;
            }
            pending = !subscribed();
            report(pending ? "adding" : "removing");
          }, true);
          if (inline) {
            // Keep the actual Steam control and its event handler. Suppress the
            // rest of the page, including keyboard focus on unrelated links.
            for (const child of document.body.children) child.inert = true;
            document.body.appendChild(button);
            button.inert = false;
            button.setAttribute("role", "button");
            button.tabIndex = 0;
            button.setAttribute("href", "#");
            button.addEventListener("click", e => e.preventDefault());
            const style = document.createElement("style");
            style.textContent = `
              html,body {margin:0!important;overflow:hidden!important;background:transparent!important}
              body > :not(#SubscribeItemBtn), #SubscribeItemBtn > * {display:none!important}
              #SubscribeItemBtn {
                all:initial!important;position:fixed!important;inset:0!important;
                display:grid!important;place-items:center!important;cursor:default!important;
                font:500 13px -apple-system,system-ui!important;color:CanvasText!important;
                color-scheme:light dark!important;background:rgba(128,128,128,.22)!important;
                border-radius:999px!important
              }
              #SubscribeItemBtn:hover {background:rgba(128,128,128,.34)!important}
              #SubscribeItemBtn:active {background:rgba(128,128,128,.49)!important}
              #SubscribeItemBtn:focus-visible {box-shadow:inset 0 0 0 2px Highlight!important}
              #SubscribeItemBtn::before {content:attr(aria-label)!important}
              #SubscribeItemBtn::after {display:none!important}
            `;
            document.head.appendChild(style);
          }
          update();
          report("ready");
        })();
        """#
    }
}

struct SteamCommunitySubscription: View {
    let links: WorkshopLinks
    let library: WallpaperStore
    let item: SteamWorkshopItem?
    let project: WallpaperProject?
    @State private var status = "loading"
    @State private var showSheet = false
    @State private var attempt = 0

    var body: some View {
        Group {
            if status == "login" || status == "page" {
                Button {
                    showSheet = true
                } label: {
                    Text(status == "login" ? "Sign In…" : "Review on Steam…")
                        .lineLimit(1).minimumScaleFactor(0.75).frame(maxWidth: .infinity)
                }
                .keiraGlassButtonStyle()
                .controlSize(.large)
            } else {
                SteamButtonBrowser(links: links, library: library, item: item, project: project, status: $status)
                    .id(attempt)
                    .frame(maxWidth: .infinity).frame(height: 32)
                    .clipShape(Capsule())
                    .opacity(status == "ready" ? 1 : 0)
                    .allowsHitTesting(status == "ready")
                    .overlay {
                        if status != "ready" { ProgressView().controlSize(.small) }
                    }
            }
        }
        .sheet(isPresented: $showSheet, onDismiss: {
            status = "loading"
            attempt += 1
        }) {
            if status == "login" { SteamCommunitySheet(signInTitle: item?.title ?? project?.title) }
            else { SteamCommunitySheet(item: links, subscription: context) }
        }
    }

    private var context: SteamSubscriptionContext {
        SteamSubscriptionContext(library: library, item: item, project: project)
    }
}

@MainActor
struct SteamSubscriptionContext {
    let library: WallpaperStore
    let item: SteamWorkshopItem?
    let project: WallpaperProject?
}

/// An event is accepted only for the exact item, browsing session and direction
/// the user clicked. A page load, hover or pre-existing subscription does nothing.
@MainActor
final class SteamSubscriptionObserver: NSObject, WKScriptMessageHandler {
    let links: WorkshopLinks
    var context: SteamSubscriptionContext
    private let revision = SteamWorkshopCredentials.shared.keyRevision
    private let status: (String) -> Void
    private var timeout: Task<Void, Never>?
    private var pending: Bool?
    private var request: WorkshopAcquisition.Request?
    private var retainedView: WKWebView?

    init(links: WorkshopLinks, context: SteamSubscriptionContext, status: @escaping (String) -> Void) {
        self.links = links
        self.context = context
        self.status = status
    }

    func install(in config: WKWebViewConfiguration, inline: Bool) {
        guard let source = SteamSubscriptionControl.script(id: links.id, inline: inline) else { return }
        let content = config.userContentController
        content.add(self, contentWorld: .defaultClient, name: "workshopState")
        content.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentEnd,
                                            forMainFrameOnly: true, in: .defaultClient))
        if inline { startTimeout() }
    }

    private func startTimeout() {
        timeout?.cancel()
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            self?.failed()
        }
    }

    func failed() {
        timeout?.cancel()
        if pending == false { context.library.releaseWorkshopSelection(links.id) }
        retainedView = nil
        pending = nil
        request = nil
        status("page")
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, message.webView?.url == links.page,
              message.frameInfo.request.url == links.page, let event = message.body as? String,
              revision == SteamWorkshopCredentials.shared.keyRevision, SteamWorkshopCredentials.shared.usesCommunity else { return }
        let library = context.library
        switch event {
        case "ready", "page", "login":
            guard pending == nil else { return }
            timeout?.cancel()
            status(event)
        case "adding", "removing":
            guard pending == nil else { return }
            pending = event == "adding"
            if pending == true, let item = context.item, item.id == links.id {
                request = library.workshopAcquisition.begin(item, instant: library.settings.appliesWallpaperOnSelection, subscribed: true)
            } else if pending == false {
                library.workshopAcquisition.invalidate(itemID: links.id)
                if let project = context.project { library.retainWorkshopSelection(project) }
            }
            retainedView = message.webView
            startTimeout()
            status("busy")
        case "subscribed", "unsubscribed":
            guard pending == (event == "subscribed") else { return }
            timeout?.cancel()
            pending = nil
            retainedView = nil
            if let request, event == "subscribed" {
                library.workshopAcquisition.subscribed(request, library: library, revision: revision)
            }
            request = nil
            status("ready")
        default: break
        }
    }
}

extension SteamSubscriptionObserver: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        action.targetFrame?.isMainFrame == true && action.request.url == links.page ? .allow : .cancel
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed() }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { failed() }
}

private struct SteamButtonBrowser: NSViewRepresentable {
    let links: WorkshopLinks
    let library: WallpaperStore
    let item: SteamWorkshopItem?
    let project: WallpaperProject?
    @Binding var status: String

    func makeCoordinator() -> SteamSubscriptionObserver {
        SteamSubscriptionObserver(links: links, context: .init(library: library, item: item, project: project)) { status = $0 }
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = SteamCommunitySite.store
        config.mediaTypesRequiringUserActionForPlayback = .all
        context.coordinator.install(in: config, inline: true)
        let view = WKWebView(frame: .zero, configuration: config)
        view.underPageBackgroundColor = .clear
        view.navigationDelegate = context.coordinator
        Task { [weak view, weak observer = context.coordinator] in
            try? await Task.sleep(for: .milliseconds(120))
            guard let view, let observer, !Task.isCancelled else { return }
            do {
                try await SteamSubscriptionControl.prepareInlineView(view)
                view.load(URLRequest(url: links.page, cachePolicy: .reloadIgnoringLocalCacheData))
            } catch { observer.failed() }
        }
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.context = .init(library: library, item: item, project: project)
    }
}
