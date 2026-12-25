import AppKit
#if KEIRA_SPARKLE
import Sparkle
#endif
import SwiftUI

struct KeiraAboutView: View {
    let showRendererLog: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .frame(width: 128, height: 128)
                .accessibilityHidden(true)

            Text(KeiraBrand.productName)
                .font(.title.bold())
                .accessibilityAddTraits(.isHeader)

            if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                Text("Version \(version)")
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(.top, 3)
            }

            Link(KeiraBrand.websiteDisplayName, destination: KeiraBrand.websiteURL)
                .accessibilityLabel("Keira website, \(KeiraBrand.websiteDisplayName)")
                .padding(.top, 10)

            HStack(spacing: 8) {
                #if KEIRA_SPARKLE
                Button("Check for Updates…") { ApplicationUpdates.controller.checkForUpdates(nil) }
                    .settingsButton()
                #else
                Link("Updates", destination: KeiraBrand.updatesURL)
                    .settingsButton()
                #endif
                Link("Privacy", destination: KeiraBrand.privacyURL)
                    .settingsButton()
                Menu("Help") {
                    Link("Keira Help", destination: KeiraBrand.helpURL)
                    Link("Contact Support", destination: KeiraBrand.supportURL)
                    Divider()
                    Button("Show Renderer Log in Finder", action: showRendererLog)
                }
                .menuStyle(.button)
                .settingsButton()
            }
            .padding(.top, 22)
        }
        .multilineTextAlignment(.center)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("About Keira")
    }
}
