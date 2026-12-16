import SwiftUI
import UIKit

struct PairHostView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var flow = PairingFlowState()
    @State private var discovery = DesktopHostDiscovery()
    @State private var cameraAuthorization = PairingCameraAuthorization.current
    @State private var scannerSessionID = UUID()
    @State private var pairingTaskActive = false
    @State private var externalInviteSummary: ExternalPairingInviteSummary?
    @FocusState private var focusedField: Field?

    private enum Field { case address, token }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                hero
                methodPicker
                methodContent
            }
            .frame(maxWidth: 680)
            .padding(.horizontal, 18)
            .padding(.top, 8)
            .padding(.bottom, flow.method == .manual ? 112 : 32)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Desktop Sync")
        .navigationBarTitleDisplayMode(.inline)
        .background(AuroraBackdrop(intensity: 0.38))
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close") { dismiss() }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if flow.method == .manual {
                verificationBar
            }
        }
        .onAppear(perform: prepareInitialState)
        .onChange(of: model.pendingExternalPairingInvite) { _, invite in
            if let invite { consumeExternalInvite(invite) }
        }
        .onDisappear { discovery.stop() }
        .onChange(of: flow.method) { _, method in
            focusedField = nil
            if method == .nearby {
                discovery.start()
            } else {
                discovery.stop()
                if method == .scan, cameraAuthorization == .authorized {
                    flow.beginScanning()
                }
            }
        }
    }

    private var hero: some View {
        HStack(spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(KEIRATheme.motionViolet.opacity(0.22))
                Image(systemName: "macbook.and.iphone")
                    .font(.system(size: 31, weight: .semibold))
                    .foregroundStyle(KEIRATheme.auroraCyan, KEIRATheme.motionViolet)
            }
            .frame(width: 68, height: 68)
            .keiraGlass(cornerRadius: 18, tint: KEIRATheme.motionViolet.opacity(0.2))

            VStack(alignment: .leading, spacing: 4) {
                Text("Bring your desktop library with you")
                    .font(.title2.bold())
                    .fixedSize(horizontal: false, vertical: true)
                Text("Scan once. Keira verifies the desktop and keeps the credential in this iPhone’s Keychain.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var methodPicker: some View {
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: 10) {
                methodButtons
            }
        } else {
            methodButtons
        }
    }

    private var methodButtons: some View {
        HStack(spacing: 10) {
            ForEach(PairingMethod.allCases, id: \.self) { method in
                Button {
                    withAnimation(.snappy) { flow.method = method }
                    Haptics.selection(enabled: model.settings.hapticsEnabled)
                } label: {
                    VStack(spacing: 8) {
                        Image(systemName: method.systemImage)
                            .font(.system(size: 23, weight: .semibold))
                        Text(method.title)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(flow.method == method ? .white : .secondary)
                    .frame(maxWidth: .infinity, minHeight: 78)
                    .contentShape(Rectangle())
                    .keiraGlass(
                        cornerRadius: 20,
                        tint: flow.method == method
                            ? KEIRATheme.motionViolet.opacity(0.55)
                            : nil,
                        interactive: true
                    )
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(flow.method == method ? .isSelected : [])
            }
        }
    }

    @ViewBuilder
    private var methodContent: some View {
        switch flow.method {
        case .scan:
            scanContent
        case .nearby:
            nearbyContent
        case .manual:
            manualContent
        }
    }

    @ViewBuilder
    private var scanContent: some View {
        switch cameraAuthorization {
        case .notDetermined:
            permissionCard(
                title: "Scan the code on your Mac",
                message: "Camera access is used only to read Keira’s pairing QR code. No image is saved.",
                systemImage: "qrcode.viewfinder",
                actionTitle: "Use Camera",
                action: requestCameraAccess
            )
        case .authorized:
            VStack(alignment: .leading, spacing: 14) {
                ZStack {
                    PairingQRScannerView(
                        onCode: handleScannedCode,
                        onFailure: { message in flow.fail(message) }
                    )
                    .id(scannerSessionID)
                    .aspectRatio(1, contentMode: .fit)

                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .stroke(.white.opacity(0.42), lineWidth: 1)

                    ScannerCorners()
                        .stroke(KEIRATheme.auroraCyan, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        .padding(48)

                    VStack {
                        Spacer()
                        Text(scanOverlayTitle)
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .keiraGlass(cornerRadius: 16, tint: .black.opacity(0.28))
                            .padding(16)
                    }

                    if flow.phase == .verifying {
                        verifyingOverlay
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                .accessibilityLabel("Keira Desktop QR scanner")

                if case .failed(let message) = flow.phase {
                    errorCard(message: message, retryTitle: "Scan Again") {
                        flow.retry()
                        scannerSessionID = UUID()
                    }
                } else {
                    Label("The code contains the desktop address and pairing credential. Keira verifies both before saving anything.", systemImage: "lock.shield")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        case .denied:
            permissionCard(
                title: "Camera access is off",
                message: "Allow Camera in Settings to scan, or use Nearby or Manual instead.",
                systemImage: "camera.fill",
                actionTitle: "Open Settings",
                action: openAppSettings
            )
        case .unavailable:
            permissionCard(
                title: "Camera unavailable",
                message: "Use Nearby on the same Wi-Fi network, or enter a desktop address manually.",
                systemImage: "camera.slash",
                actionTitle: "Find Nearby",
                action: { flow.method = .nearby }
            )
        }
    }

    private var scanOverlayTitle: String {
        if case .failed = flow.phase { return "Code not accepted" }
        return "Point at the QR code in Keira Desktop"
    }

    private var verifyingOverlay: some View {
        ZStack {
            Color.black.opacity(0.52)
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.large)
                    .tint(.white)
                Text("Verifying Keira Desktop…")
                    .font(.headline)
            }
            .foregroundStyle(.white)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Verifying Keira Desktop")
    }

    @ViewBuilder
    private var nearbyContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Nearby desktops")
                        .font(.headline)
                    Text("Same Wi-Fi or Ethernet network")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if discovery.status == .searching || flow.phase == .resolving {
                    ProgressView()
                } else {
                    Button("Refresh", systemImage: "arrow.clockwise") {
                        discovery.restart()
                    }
                    .labelStyle(.iconOnly)
                    .accessibilityLabel("Refresh nearby desktops")
                }
            }

            switch discovery.status {
            case .idle, .searching:
                nearbyPlaceholder
            case .ready where discovery.hosts.isEmpty:
                ContentUnavailableView {
                    Label("No Keira desktops yet", systemImage: "macbook")
                } description: {
                    Text("Open Keira on your Mac or PC and keep both devices on the same local network.")
                } actions: {
                    Button("Search Again") { discovery.restart() }
                }
                .frame(maxWidth: .infinity, minHeight: 220)
                .keiraGlass(cornerRadius: 24)
            case .ready:
                ForEach(discovery.hosts) { host in
                    Button {
                        resolve(host)
                    } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "desktopcomputer")
                                .font(.title2.weight(.semibold))
                                .foregroundStyle(KEIRATheme.auroraCyan)
                                .frame(width: 48, height: 48)
                                .background(
                                    KEIRATheme.motionViolet.opacity(0.2),
                                    in: RoundedRectangle(cornerRadius: 14)
                                )
                            VStack(alignment: .leading, spacing: 3) {
                                Text(host.displayName)
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                Text(host.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.bold())
                                .foregroundStyle(.tertiary)
                        }
                        .padding(14)
                        .contentShape(Rectangle())
                        .keiraGlass(cornerRadius: 20, interactive: true)
                    }
                    .buttonStyle(.plain)
                    .disabled(flow.phase.isBusy)
                }
            case .permissionDenied:
                errorCard(
                    message: "Local Network access is off. Allow it in Settings to find Keira Desktop automatically.",
                    retryTitle: "Open Settings",
                    retry: openAppSettings
                )
            case .failed(let message):
                errorCard(message: message, retryTitle: "Try Again") {
                    discovery.restart()
                }
            }

            Label("Nearby discovery shares no credential. After choosing a desktop, paste its pairing token to authenticate.", systemImage: "key.horizontal")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var nearbyPlaceholder: some View {
        VStack(spacing: 12) {
            ForEach(0 ..< 2, id: \.self) { _ in
                HStack(spacing: 14) {
                    RoundedRectangle(cornerRadius: 14)
                        .fill(.secondary.opacity(0.2))
                        .frame(width: 48, height: 48)
                    VStack(alignment: .leading, spacing: 8) {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(.secondary.opacity(0.2))
                            .frame(width: 150, height: 14)
                        RoundedRectangle(cornerRadius: 4)
                            .fill(.secondary.opacity(0.14))
                            .frame(width: 110, height: 10)
                    }
                    Spacer()
                }
                .padding(14)
                .keiraGlass(cornerRadius: 20)
            }
        }
        .redacted(reason: .placeholder)
        .accessibilityLabel("Searching for nearby Keira desktops")
    }

    private var manualContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let externalInviteSummary {
                externalInviteNotice(externalInviteSummary)
            }

            VStack(alignment: .leading, spacing: 16) {
                Label("Desktop address", systemImage: "network")
                    .font(.headline)
                TextField("http://192.168.1.20:43196", text: $flow.address)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.next)
                    .focused($focusedField, equals: .address)
                    .onSubmit { focusedField = .token }
                    .padding(13)
                    .background(.black.opacity(0.16), in: RoundedRectangle(cornerRadius: 14))

                Label("Pairing token", systemImage: "key.fill")
                    .font(.headline)
                SecureField("Paste from Keira Desktop", text: $flow.token)
                    .textContentType(.password)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .focused($focusedField, equals: .token)
                    .onSubmit {
                        if flow.inviteProvenance == .externalURL {
                            focusedField = nil
                        } else {
                            Task { await pair() }
                        }
                    }
                    .padding(13)
                    .background(.black.opacity(0.16), in: RoundedRectangle(cornerRadius: 14))

                if let displayName = flow.displayName {
                    Label(displayName, systemImage: "desktopcomputer")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(18)
            .keiraGlass(cornerRadius: 24)

            if case .failed(let message) = flow.phase {
                errorCard(message: message, retryTitle: "Try Again") { flow.retry() }
            }

            Label("HTTPS works anywhere. HTTP is limited to localhost, .local names, private LAN addresses, and Tailscale’s encrypted address range.", systemImage: "lock.shield")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func externalInviteNotice(_ invite: ExternalPairingInviteSummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Pairing link opened", systemImage: "link.badge.plus")
                .font(.headline)
                .foregroundStyle(KEIRATheme.auroraCyan)
            Text("Review this desktop, then tap Verify & Pair. Opening a link never changes your saved pairing by itself.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 4) {
                Text("Desktop")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(invite.displayName)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Address")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(invite.baseURL.absoluteString)
                    .font(.caption.monospaced())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            if let pairedHost = model.pairedHost {
                Divider()
                Label {
                    Text("\(pairedHost.displayName) stays paired until you explicitly verify this replacement.")
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.shield.fill")
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(KEIRATheme.pathGold)
            }
        }
        .padding(18)
        .keiraGlass(cornerRadius: 24, tint: KEIRATheme.motionViolet.opacity(0.16))
        .accessibilityElement(children: .combine)
    }

    private var verificationBar: some View {
        VStack(spacing: 8) {
            Button {
                Task { await pair() }
            } label: {
                HStack(spacing: 9) {
                    if flow.phase == .verifying {
                        ProgressView().tint(.white)
                        Text("Verifying Desktop…")
                    } else {
                        Image(systemName: "checkmark.shield.fill")
                        Text("Verify & Pair")
                    }
                }
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
            }
            .buttonStyle(GlassPrimaryButtonStyle())
            .disabled(
                flow.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || flow.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || flow.phase.isBusy
            )
            Text("Nothing is saved until Keira Desktop answers with a valid authenticated v1 manifest.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 18)
        .padding(.top, 10)
        .padding(.bottom, 6)
        .background(.ultraThinMaterial)
    }

    private func permissionCard(
        title: String,
        message: String,
        systemImage: String,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 14) {
            Image(systemName: systemImage)
                .font(.system(size: 45, weight: .semibold))
                .foregroundStyle(KEIRATheme.auroraCyan, KEIRATheme.motionViolet)
            Text(title)
                .font(.title3.bold())
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button(actionTitle, action: action)
                .buttonStyle(GlassPrimaryButtonStyle())
        }
        .frame(maxWidth: .infinity, minHeight: 280)
        .padding(24)
        .keiraGlass(cornerRadius: 28)
    }

    private func errorCard(
        message: String,
        retryTitle: String,
        retry: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline)
                .foregroundStyle(KEIRATheme.hearthCopper)
                .fixedSize(horizontal: false, vertical: true)
            Button(retryTitle, action: retry)
                .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .keiraGlass(cornerRadius: 20, tint: KEIRATheme.hearthCopper.opacity(0.16))
    }

    private func prepareInitialState() {
        if let invite = model.pendingExternalPairingInvite {
            consumeExternalInvite(invite)
            return
        }
        if let host = model.pairedHost {
            flow.address = host.baseURL.absoluteString
            flow.displayName = host.displayName
        }
        if cameraAuthorization == .authorized { flow.beginScanning() }
    }

    private func consumeExternalInvite(_ invite: PairingInvite) {
        externalInviteSummary = ExternalPairingInviteSummary(invite: invite)
        flow.apply(invite, provenance: .externalURL)
        model.pendingExternalPairingInvite = nil
        focusedField = nil
    }

    private func requestCameraAccess() {
        Task {
            cameraAuthorization = await PairingCameraAuthorization.request()
            if cameraAuthorization == .authorized {
                flow.beginScanning()
                scannerSessionID = UUID()
            }
        }
    }

    private func handleScannedCode(_ code: String) {
        do {
            let invite = try PairingInvite(parsing: code)
            externalInviteSummary = nil
            flow.apply(invite, provenance: .inAppQRScanner)
            Haptics.selection(enabled: model.settings.hapticsEnabled)
            Task { await pair() }
        } catch {
            flow.fail(error.localizedDescription)
            Haptics.error(enabled: model.settings.hapticsEnabled)
        }
    }

    private func resolve(_ host: DiscoveredDesktopHost) {
        flow.beginResolving()
        Task {
            do {
                let url = try await discovery.resolve(host)
                externalInviteSummary = nil
                flow.prefill(address: url, displayName: host.displayName)
                focusedField = .token
            } catch is CancellationError {
                flow.retry()
            } catch {
                flow.fail(error.localizedDescription)
            }
        }
    }

    private func pair() async {
        guard !pairingTaskActive,
              !flow.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !flow.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        pairingTaskActive = true
        defer { pairingTaskActive = false }
        focusedField = nil
        flow.beginVerification()
        do {
            try await model.pairHost(
                address: flow.address,
                token: flow.token,
                displayName: flow.displayName
            )
            flow.complete()
            Haptics.success(enabled: model.settings.hapticsEnabled)
            dismiss()
        } catch is CancellationError {
            flow.retry()
        } catch {
            flow.fail(error.localizedDescription)
            Haptics.error(enabled: model.settings.hapticsEnabled)
        }
    }

    private func openAppSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

private extension PairingMethod {
    var title: String {
        switch self {
        case .scan: "Scan"
        case .nearby: "Nearby"
        case .manual: "Manual"
        }
    }

    var systemImage: String {
        switch self {
        case .scan: "qrcode.viewfinder"
        case .nearby: "dot.radiowaves.left.and.right"
        case .manual: "keyboard"
        }
    }
}

private struct ExternalPairingInviteSummary: Equatable {
    let displayName: String
    let baseURL: URL

    init(invite: PairingInvite) {
        displayName = invite.displayName ?? invite.baseURL.host ?? "Keira Desktop"
        baseURL = invite.baseURL
    }
}

private struct ScannerCorners: Shape {
    func path(in rect: CGRect) -> Path {
        let length = min(rect.width, rect.height) * 0.22
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + length))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + length, y: rect.minY))
        path.move(to: CGPoint(x: rect.maxX - length, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + length))
        path.move(to: CGPoint(x: rect.maxX, y: rect.maxY - length))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX - length, y: rect.maxY))
        path.move(to: CGPoint(x: rect.minX + length, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - length))
        return path
    }
}
