import SwiftUI

struct PrivacyPolicyView: View {
    var body: some View {
        List {
            Section {
                Text("Keira has no user accounts, advertising SDKs, or analytics. Your wallpaper library and generated exports stay on your devices unless you choose to share them.")
            } header: {
                Text("Keira does not collect your data")
            }

            privacySection(
                "Paired host",
                systemImage: "macbook.and.iphone",
                text: "With your permission, Keira uses Bonjour to find Keira Desktop on the local network. Bonjour publishes only protocol, app, and display-name metadata—never a pairing token. The host address is stored in app preferences, while its token stays in this iPhone’s non-synchronizing Keychain. Authenticated sync traffic goes directly to that host over your LAN, Tailscale connection, or the HTTPS address you provide; it never passes through a Keira server."
            )

            privacySection(
                "Pairing camera",
                systemImage: "qrcode.viewfinder",
                text: "Camera access is requested only after you choose QR scanning. Keira reads the pairing code on-device and does not capture, save, or transmit a photo or video. You can pair through Nearby or Manual entry without camera access."
            )

            privacySection(
                "Steam and Workshop",
                systemImage: "shippingbox",
                text: "Discover and Workshop ID lookups contact steamcommunity.com and api.steampowered.com. Choosing Get asks your paired desktop to render the selected wallpaper and transfers that mobile-ready result directly to your iPhone. If you add a Steam Web API key, Keira stores it in the non-synchronizing Keychain and sends it only to api.steampowered.com over HTTPS when you explicitly request a desktop subscription. Workshop pages, moderation, and reports are handled by Valve and governed by Valve’s policies."
            )

            privacySection(
                "Photos and exports",
                systemImage: "photo.on.rectangle",
                text: "Keira requests add-only Photos access. It can save only the wallpaper export you choose and cannot browse your photo library."
            )

            privacySection(
                "Depth and motion",
                systemImage: "move.3d",
                text: "Depth segmentation and motion effects are processed on-device. Motion values are used only while an interactive Keira view is visible and are not recorded or transmitted. You can disable motion effects in Settings."
            )

            Section("Control and deletion") {
                Text("Forget Host removes the saved host and pairing token. Remove API Key deletes the Steam key. Deleting the app removes its local wallpaper files; Photos exports remain under your control in Photos or Files.")
                Text("Effective August 14, 2026")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Link("View policy online", destination: URL(string: "https://app.keiraengine.com/privacy")!)
                Link("Privacy questions", destination: URL(string: "https://app.keiraengine.com/support")!)
            }
        }
        .navigationTitle("Privacy")
        .navigationBarTitleDisplayMode(.inline)
        .scrollContentBackground(.hidden)
        .background(AuroraBackdrop(intensity: 0.24))
    }

    private func privacySection(
        _ title: String,
        systemImage: String,
        text: String
    ) -> some View {
        Section {
            Label(title, systemImage: systemImage)
                .font(.headline)
            Text(text)
        }
    }
}
