import SwiftUI

struct SteamWorkshopDiscoverySettingsView: View {
    @Bindable var settings: UserSettings
    @State private var credentials = SteamWorkshopCredentials.shared
    @AppStorage("discover.recommendations") private var recommendations = true
    @AppStorage("discover.personalizeTopics") private var personalizeTopics = true
    @State private var draftAPIKey = ""
    @State private var feedback: Feedback?
    @State private var isTesting = false
    @State private var showLogin = false
    @State private var signingOut = false
    @State private var showDownloadSetup = false
    @State private var disconnectFailed = false
    @State private var replacingKey = false
    @State private var showsRemoveConfirmation = false

    private let registrationURL = URL(string: "https://steamcommunity.com/dev/apikey")!
    private let termsURL = URL(string: "https://steamcommunity.com/dev/apiterms")!

    var body: some View {
        Section {
            Toggle("Show Discover in the sidebar", isOn: $settings.enablesWorkshopDiscovery)
            if settings.enablesWorkshopDiscovery {
                Toggle("Show recommendations", isOn: $recommendations)
                if recommendations && (credentials.hasAPIKey || credentials.usesCommunity) {
                    Toggle("Personalize topics from my library", isOn: $personalizeTopics)
                }
            }
        } header: {
            Text("Discover")
        } footer: {
            if settings.enablesWorkshopDiscovery && (credentials.hasAPIKey || credentials.usesCommunity) && recommendations && personalizeTopics {
                Text("Keira chooses topics on this Mac. Steam receives your search terms.")
            }
        }

        Section {
            Picker("Access", selection: Binding(get: { credentials.access }, set: { choice in
                credentials.select(choice)
                feedback = nil
                draftAPIKey = ""
                replacingKey = false
            })) {
                Text("Guest").tag(WorkshopAccess.guest)
                Text("Steam").tag(WorkshopAccess.steam)
                Text("API Key").tag(WorkshopAccess.apiKey)
            }
            .pickerStyle(.segmented)
            .disabled(signingOut || credentials.downloadBusy || isTesting)
            switch credentials.access {
            case .guest: EmptyView()
            case .steam:
                if credentials.communityConnected {
                    LabeledContent("Steam Community") {
                        Button("Sign Out") {
                            signingOut = true
                            Task {
                                await SteamCommunitySite.signOut()
                                signingOut = false
                            }
                        }
                        .settingsButton().disabled(signingOut || credentials.downloadBusy)
                    }
                } else {
                    SettingsActionRow("Steam Community", "Sign In…", "Sign in on Steam Community") { showLogin = true }
                        .sheet(isPresented: $showLogin) {
                            SteamCommunitySheet(onSignIn: { settings.enablesWorkshopDiscovery = true })
                        }
                }
            case .apiKey: keyControls
            }
        } header: {
            Text("Steam Workshop")
        } footer: {
            switch credentials.access {
            case .guest:
                Text("Search public wallpapers and sets or paste a Workshop link. Sign in from any wallpaper to download or subscribe. Guest pauses saved connections.")
            case .steam:
                Text("Subscribe and unsubscribe directly in the wallpaper inspector. Steam handles sign-in on this Mac.")
            case .apiKey:
                Text("Use native subscription controls, creator pages and featured creators. Your key stays in Keychain and is sent only to Steam.")
            }
        }

        Section {
            if let session = credentials.downloadSession {
                LabeledContent("Steam account") {
                    Text(verbatim: session.name)
                    Button("Disconnect") {
                        do { try credentials.disconnectDownload() } catch { disconnectFailed = true }
                    }.settingsButton().disabled(credentials.downloadBusy)
                }
            } else {
                SettingsActionRow("Download without subscribing", "Set Up…", "Authorize local downloads") {
                    showDownloadSetup = true
                }
                .sheet(isPresented: $showDownloadSetup) {
                    WorkshopDownloadSheet()
                        .onDisappear {
                            if credentials.downloadSession != nil { settings.enablesWorkshopDiscovery = true }
                        }
                }
            }
        } header: {
            Text("Local Downloads")
        } footer: {
            if credentials.downloadSession != nil && credentials.access == .guest {
                Text("Downloads are paused. Select Steam or API Key to use this account.")
            } else {
                Text("Steam requires approval from an account that owns Wallpaper Engine. Presets can include a separate base wallpaper download. Steam Community sign-in is optional.")
            }
        }
        .alert("Couldn’t remove the local download session.", isPresented: $disconnectFailed) {}
    }

    @ViewBuilder private var keyControls: some View {
        if credentials.hasAPIKey {
            LabeledContent("Saved key") {
                if let key = credentials.maskedAPIKey {
                    Text(key).monospaced()
                }
                Button(replacingKey ? "Cancel" : "Replace…") {
                    draftAPIKey = ""
                    replacingKey.toggle()
                }
                .settingsButton()
            }
        }
        if !credentials.hasAPIKey || replacingKey {
            keyEditor
            HStack {
                Link("Get a Steam API Key", destination: registrationURL)
                Spacer()
                Link("Steam Terms", destination: termsURL)
            }
        }
        if credentials.hasAPIKey {
            HStack {
                Button("Remove Key…", role: .destructive) { showsRemoveConfirmation = true }
                    .settingsButton()
                    .confirmationDialog("Remove the Steam Web API key from Keychain?",
                                        isPresented: $showsRemoveConfirmation) {
                        Button("Remove API Key", role: .destructive) { removeKey() }
                    }
                Spacer()
                if isTesting { ProgressView().controlSize(.small) }
                Button("Test Connection") { Task { await testConnection() } }
                    .settingsButton()
                    .disabled(isTesting)
            }
        }
        if let feedback {
            Label(feedback.message, systemImage: feedback.systemImage)
                .font(.callout)
                .foregroundStyle(feedback.color)
        } else if let errorMessage = credentials.errorMessage {
            Label(errorMessage, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
        }
    }

    private var keyEditor: some View {
        HStack {
            SecureField("32-character API key", text: $draftAPIKey)
                .textContentType(.password)
                .fontDesign(.monospaced)
                .onSubmit { saveKey() }
            Button("Save Key") { saveKey() }
                .settingsButton()
                .disabled(draftAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func saveKey() {
        do {
            try credentials.save(draftAPIKey)
            settings.enablesWorkshopDiscovery = true
            draftAPIKey = ""
            replacingKey = false
            feedback = Feedback(
                message: "API key saved securely in Keychain.",
                systemImage: "checkmark.circle.fill",
                color: .green
            )
        } catch {
            feedback = Feedback(
                message: error.localizedDescription,
                systemImage: "exclamationmark.triangle.fill",
                color: .orange
            )
        }
    }

    private func testConnection() async {
        guard let apiKey = credentials.apiKey else { return }
        isTesting = true
        defer { isTesting = false }
        feedback = nil
        do {
            try await SteamWorkshopAPIClient().validate(apiKey: apiKey)
            guard !Task.isCancelled else { return }
            feedback = Feedback(
                message: "Connected to the Wallpaper Engine Workshop.",
                systemImage: "checkmark.circle.fill",
                color: .green
            )
        } catch {
            guard !Task.isCancelled else { return }
            feedback = Feedback(
                message: error.localizedDescription,
                systemImage: "exclamationmark.triangle.fill",
                color: .orange
            )
        }
    }

    private func removeKey() {
        do {
            try credentials.remove()
            draftAPIKey = ""
            replacingKey = false
            feedback = Feedback(
                message: "API key removed from Keychain.",
                systemImage: "checkmark.circle.fill",
                color: .green
            )
        } catch {
            feedback = Feedback(
                message: error.localizedDescription,
                systemImage: "exclamationmark.triangle.fill",
                color: .orange
            )
        }
    }

    private struct Feedback {
        let message: String
        let systemImage: String
        let color: Color
    }
}
