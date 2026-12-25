#if DEBUG
import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

struct MobilePairingSettingsView: View {
    @Bindable var store: WallpaperStore
    @Environment(CompanionHostController.self) private var companionHost
    @State private var showsPairingToken = false
    @State private var showsRotateConfirmation = false
    @State private var presentedAddressQR: PairingAddressQR?
    @State private var customPairingAddress = ""
    @State private var actionMessage: String?

    var body: some View {
        @Bindable var settings = store.settings

        SettingsPage(title: "iPhone & iPad") {
            Form {
                Section {
                    Toggle(
                        "Allow pairing on this network",
                        isOn: Binding(
                            get: { settings.allowsMobileCompanionHosting },
                            set: { value in
                                settings.allowsMobileCompanionHosting = value
                                companionHost.setEnabled(value)
                            }
                        )
                    )
                    if settings.allowsMobileCompanionHosting { serviceStatus }

                    if settings.allowsMobileCompanionHosting, let pairingURL = companionHost.pairingURL,
                       let image = CompanionQRCodeGenerator.image(for: pairingURL) {
                        HStack(alignment: .top, spacing: 24) {
                            Image(nsImage: image)
                                .interpolation(.none)
                                .resizable()
                                .frame(width: 152, height: 152)
                                .padding(12)
                                .background(.white, in: RoundedRectangle(cornerRadius: 16))
                                .accessibilityLabel("Keira secure pairing QR code")

                            VStack(alignment: .leading, spacing: 12) {
                                Text("Scan with Keira on iPhone or iPad")
                                    .font(.headline)
                                Text("In the mobile app, open Settings → Desktop Sync. Keep this code private.")
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)

                                Button("Copy Pairing Link") {
                                    copy(pairingURL.absoluteString)
                                    actionMessage = "Pairing link copied."
                                }
                                .settingsButton()
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.vertical, 8)
                    }
                } footer: {
                    Text("Use a trusted network or HTTPS. Paired devices can access your library and request Steam subscriptions if you’ve saved a Steam key.")
                }

                if settings.allowsMobileCompanionHosting {
                    Section("Notifications") {
                        notificationStatus
                    }

                    Section {
                        DisclosureGroup("Manual pairing and Tailscale") {
                            Text("If this Mac doesn’t appear nearby, use a trusted private address and your pairing token.")
                                .foregroundStyle(.secondary)

                            ForEach(manualAddresses, id: \.absoluteString) { address in
                                LabeledContent(address.host ?? "Address") {
                                    HStack {
                                        Text(address.absoluteString)
                                            .font(.caption.monospaced())
                                            .textSelection(.enabled)
                                        Button {
                                            copy(address.absoluteString)
                                            actionMessage = "Address copied."
                                        } label: {
                                            Image(systemName: "doc.on.doc")
                                        }
                                        .buttonStyle(.borderless)
                                        .controlHoverHighlight(in: .rect(cornerRadius: 5).inset(by: -4))
                                        .help("Copy address")
                                        Button {
                                            showPairingQR(for: address)
                                        } label: {
                                            Image(systemName: "qrcode")
                                        }
                                        .buttonStyle(.borderless)
                                        .controlHoverHighlight(in: .rect(cornerRadius: 5).inset(by: -4))
                                        .help("Show pairing QR code for this address")
                                    }
                                }
                            }

                            VStack(alignment: .leading, spacing: 8) {
                                Text("Tailscale HTTPS or custom address")
                                    .font(.callout.weight(.medium))
                                HStack {
                                    TextField(
                                        "https://laptop.example-tailnet.ts.net",
                                        text: $customPairingAddress
                                    )
                                    Button("Show QR") { showCustomPairingQR() }
                                        .settingsButton()
                                        .disabled(customPairingAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                }
                                Text("Enter your Tailscale Serve or private HTTPS address.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            HStack {
                                if showsPairingToken {
                                    Text(companionHost.pairingToken)
                                        .font(.caption.monospaced())
                                        .textSelection(.enabled)
                                } else {
                                    Text(String(repeating: "•", count: 12))
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button(showsPairingToken ? "Hide Token" : "Show Token") {
                                    showsPairingToken.toggle()
                                }
                                .settingsButton()
                                Button("Copy Token") {
                                    copy(companionHost.pairingToken)
                                    actionMessage = "Pairing token copied."
                                }
                                .settingsButton()
                            }

                            Button("Rotate Pairing Token…", role: .destructive) {
                                showsRotateConfirmation = true
                            }
                            .settingsButton()
                            .help("Disconnect every currently paired mobile device and create a new token.")
                        }
                    }
                }

                if let actionMessage {
                    Section {
                        Text(actionMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .keiraSettingsFormStyle()
        }
        .confirmationDialog(
            "Rotate the pairing token?",
            isPresented: $showsRotateConfirmation
        ) {
            Button("Rotate Token", role: .destructive) {
                do {
                    try companionHost.rotatePairingToken()
                    showsPairingToken = false
                    actionMessage = "A new token was created. Previously paired devices must scan again."
                } catch {
                    actionMessage = error.localizedDescription
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every currently paired iPhone and iPad will be disconnected.")
        }
        .sheet(item: $presentedAddressQR) { value in
            PairingAddressQRCodeView(value: value)
        }
        .task {
            companionHost.refreshNotificationAuthorization()
        }
    }

    @ViewBuilder
    private var serviceStatus: some View {
        switch companionHost.state {
        case .stopped:
            EmptyView()
        case .starting:
            HStack {
                ProgressView().controlSize(.small)
                Text("Starting Keira's mobile service…")
            }
        case .ready:
            EmptyView()
        case .waiting(let reason):
            VStack(alignment: .leading, spacing: 6) {
                Label("Waiting for the network", systemImage: "wifi.exclamationmark")
                    .foregroundStyle(.orange)
                Text(reason).font(.caption).foregroundStyle(.secondary)
                Button("Retry") { companionHost.retry() }.settingsButton()
            }
        case .failed(let reason):
            VStack(alignment: .leading, spacing: 6) {
                Label("Mobile pairing could not start", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Text(reason).font(.caption).foregroundStyle(.secondary)
                Button("Retry") { companionHost.retry() }.settingsButton()
            }
        }
    }

    private var manualAddresses: [URL] {
        [companionHost.baseURL].compactMap { $0 } + companionHost.alternativeBaseURLs
    }

    @ViewBuilder
    private var notificationStatus: some View {
        switch companionHost.notificationAuthorization {
        case .enabled:
            SettingsActionRow("Transfer notifications", "Test", "Send Test Notification") {
                companionHost.sendTestNotification()
            }
        case .notDetermined:
            SettingsActionRow("Transfer notifications", "Enable…", "Enable Notifications") {
                Task { await companionHost.enableNotifications() }
            }
        case .disabled:
            SettingsActionRow("Notifications are off", "Settings…", "Open Notification Settings",
                              action: openNotificationSettings)
        }
    }

    private func openNotificationSettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        ) else { return }
        NSWorkspace.shared.open(url)
    }

    private func copy(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }

    private func showPairingQR(for address: URL) {
        do {
            let pairingURL = try CompanionPairingContract.pairingURL(
                baseURL: address,
                token: companionHost.pairingToken,
                displayName: companionHost.displayName
            )
            presentedAddressQR = PairingAddressQR(
                address: address,
                pairingURL: pairingURL
            )
        } catch {
            actionMessage = error.localizedDescription
        }
    }

    private func showCustomPairingQR() {
        let entered = customPairingAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = entered.contains("://") ? entered : "https://\(entered)"
        guard let address = URL(string: source),
              address.scheme?.lowercased() == "https",
              address.host?.isEmpty == false,
              address.user == nil,
              address.password == nil,
              address.query == nil,
              address.fragment == nil,
              address.path.isEmpty || address.path == "/" else {
            actionMessage = "Enter a complete HTTPS host address without a path, query, or credentials."
            return
        }
        showPairingQR(for: address)
    }
}

private struct PairingAddressQR: Identifiable {
    let address: URL
    let pairingURL: URL

    var id: String { address.absoluteString }
}

private struct PairingAddressQRCodeView: View {
    @Environment(\.dismiss) private var dismiss
    let value: PairingAddressQR

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                if let image = CompanionQRCodeGenerator.image(for: value.pairingURL) {
                    Image(nsImage: image)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 240, height: 240)
                        .padding(14)
                        .background(.white, in: RoundedRectangle(cornerRadius: 18))
                        .accessibilityLabel("Keira pairing QR code for \(value.address.host ?? "selected address")")
                }
                Text(value.address.absoluteString)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                Text("Scan this code in Keira on iPhone or iPad. It embeds this exact address and the current private pairing token.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            .padding(28)
            .navigationTitle("Pair with This Address")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .frame(minWidth: 520, minHeight: 430)
    }
}

enum CompanionQRCodeGenerator {
    static func image(for url: URL) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scale = 10.0
        let transformed = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let context = CIContext(options: [.useSoftwareRenderer: false])
        guard let image = context.createCGImage(transformed, from: transformed.extent) else {
            return nil
        }
        return NSImage(cgImage: image, size: NSSize(
            width: transformed.extent.width,
            height: transformed.extent.height
        ))
    }
}
#endif
