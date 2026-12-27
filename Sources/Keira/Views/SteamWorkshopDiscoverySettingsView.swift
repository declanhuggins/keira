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
                if recommendations && credentials.canManageSubscriptions {
                    Toggle("Personalize topics from my library", isOn: $personalizeTopics)
                }
            }
        } header: {
            Text("Discover")
        } footer: {
            if settings.enablesWorkshopDiscovery && credentials.canManageSubscriptions && recommendations && personalizeTopics {
                Text("Keira chooses topics on this Mac. Steam receives your search terms.")
            }
        }

        Section {
            SettingsSegments(title: "Access", selection: Binding(get: { credentials.access }, set: { choice in
                credentials.select(choice)
                feedback = nil
                draftAPIKey = ""
                replacingKey = false
            })) {
                Text("Guest").tag(WorkshopAccess.guest)
                Text("Steam").tag(WorkshopAccess.steam)
                Text("API Key").tag(WorkshopAccess.apiKey)
            }
            .disabled(credentials.downloadBusy || isTesting)
            if credentials.access == .apiKey { keyControls }
            if credentials.access != .guest || credentials.steamSession != nil {
                LabeledContent(credentials.access == .guest ? "Saved Steam account" : "Steam account") {
                    if let session = credentials.steamSession {
                        Text(verbatim: session.name).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if credentials.access != .guest && credentials.needsSteamSignIn {
                        Button("Sign In…") { showLogin = true }
                            .settingsButton()
                            .accessibilityLabel("Sign in with Steam Guard")
                    }
                    if credentials.steamSession != nil {
                        Button("Sign Out") {
                            do { try credentials.signOutOfSteam() } catch { disconnectFailed = true }
                        }
                        .settingsButton()
                    }
                }
                .disabled(credentials.downloadBusy || isTesting)
            }
        } header: {
            Text("Steam Workshop")
        } footer: {
            switch credentials.access {
            case .guest:
                Text("Browse wallpapers and collections. Guest mode pauses saved connections.")
            case .steam:
                if credentials.needsSteamSignIn {
                    Text("Sign in once with Steam Guard to subscribe and download. Use the account that owns Wallpaper Engine.")
                } else {
                    Text("Use this account to subscribe or download a local copy without subscribing.")
                }
            case .apiKey:
                Text("Your API key manages subscriptions and creator profiles. Downloads use the Steam account that owns Wallpaper Engine.")
            }
        }
        .sheet(isPresented: $showLogin) {
            WorkshopDownloadSheet()
                .onDisappear {
                    if credentials.activeSteamSession != nil { settings.enablesWorkshopDiscovery = true }
                }
        }
        .alert("Couldn’t sign out of Steam on this Mac.", isPresented: $disconnectFailed) {}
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
