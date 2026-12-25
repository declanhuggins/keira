import AppKit
import WebKit
import XCTest
@testable import Keira

@MainActor
final class SteamCommunityButtonTests: XCTestCase {
    private final class Receiver: NSObject, WKScriptMessageHandler {
        let loaded = XCTestExpectation(description: "Subscription control loaded")
        var events: [String] = []
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            if let event = message.body as? String { events.append(event) }
            if events.count == 1 { loaded.fulfill() }
        }
    }

    // Only local HTML runs here. No cookies, external resources, or Steam account.
    private func load(id: String = "123456789", signedIn: Bool = true, requiresApproval: Bool = false)
        async throws -> (WKWebView, Receiver) {
        let links = try XCTUnwrap(WorkshopLinks("123456789"))
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let receiver = Receiver()
        config.userContentController.add(receiver, contentWorld: .defaultClient, name: "workshopState")
        let source = try XCTUnwrap(SteamSubscriptionControl.script(id: links.id, inline: true))
        config.userContentController.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentEnd,
                                                               forMainFrameOnly: true, in: .defaultClient))
        let view = WKWebView(frame: .init(x: 0, y: 0, width: 144, height: 32), configuration: config)
        try await SteamSubscriptionControl.prepareInlineView(view)
        let html = """
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'">
        <script type="application/json" src="/sharedfiles_functions_logged_\(signedIn ? "in" : "out").js"></script>
        <script>
          function SubscribeItem() {
            document.getElementById('SubscribeItemBtn').classList.toggle('toggled');
            document.getElementById('SubscribeItemOptionSubscribed').classList.toggle('selected');
          }
        </script>
        <div id="RequiredItems"><span data-subscribed="\(requiresApproval ? 0 : 1)"></span></div>
        <div class="game_area_purchase_game">
          <a onclick="SubscribeItem( '\(id)', '431960' );" id="SubscribeItemBtn">
            <div id="SubscribeItemOptionSubscribed">Subscribed</div>
          </a>
        </div>
        """
        view.loadHTMLString(html, baseURL: links.page)
        await fulfillment(of: [receiver.loaded], timeout: 8)
        return (view, receiver)
    }

    func testOnlyMatchingSignedInPageOffersInlineControl() async throws {
        let (_, login) = try await load(signedIn: false)
        XCTAssertEqual(login.events, ["login"])
        let (_, mismatch) = try await load(id: "987654321")
        XCTAssertEqual(mismatch.events, ["page"])
        let (_, dependencies) = try await load(requiresApproval: true)
        XCTAssertEqual(dependencies.events, ["page"])
    }

    func testSyntheticClicksAndExternalStatusChangesDoNotStartDownloads() async throws {
        let (view, receiver) = try await load()
        let toggled = try await view.evaluateJavaScript("""
          document.getElementById('SubscribeItemBtn').click();
          document.getElementById('SubscribeItemBtn').classList.contains('toggled')
        """)
        XCTAssertEqual(toggled as? Bool, false)
        _ = try await view.evaluateJavaScript("SubscribeItem(); true")
        let label = try await view.evaluateJavaScript("document.getElementById('SubscribeItemBtn').getAttribute('aria-label')")
        XCTAssertEqual(label as? String, "Unsubscribe")
        XCTAssertEqual(receiver.events, ["ready"])
    }
}
