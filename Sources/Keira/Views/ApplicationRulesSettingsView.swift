import SwiftUI

struct ApplicationRulesSettingsView: View {
    @Bindable var store: WallpaperStore

    @State private var newBundleIdentifier = ""
    @State private var pickerMessage: String?
    @State private var showsManualEntry = false

    private var normalizedBundleIdentifier: String {
        newBundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canAddManualRule: Bool {
        store.applicationRulesAreEditable
            && ApplicationBundleIdentifierKey.isValidForPersistence(normalizedBundleIdentifier)
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("New rule") {
                    Button("Choose App…", action: chooseApplication).settingsButton()
                    Button("Enter Bundle ID…") { showsManualEntry = true }
                        .settingsButton()
                        .help("Add an app by bundle identifier")
                }
                .disabled(!store.applicationRulesAreEditable)
                if let message = store.applicationRulesMessage ?? pickerMessage {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            } footer: {
                if store.applicationRules.rules.isEmpty {
                    Text("Choose an app, then decide when to pause, mute or switch wallpapers.")
                }
            }

            if !store.applicationRules.rules.isEmpty {
                Section("Rules") {
                    ForEach(store.applicationRules.rules) { rule in
                        ApplicationRuleRow(store: store, ruleID: rule.id)
                    }
                }
            }
        }
        .keiraSettingsFormStyle()
        .alert("Add by Bundle Identifier", isPresented: $showsManualEntry) {
            TextField("com.example.App", text: $newBundleIdentifier)
            Button("Cancel", role: .cancel) { newBundleIdentifier = "" }
            Button("Add", action: addManualRule).disabled(!canAddManualRule)
        }
    }

    private func addManualRule() {
        guard canAddManualRule else { return }
        if store.addApplicationRule(bundleIdentifier: normalizedBundleIdentifier) != nil {
            newBundleIdentifier = ""
            pickerMessage = nil
        }
    }

    private func chooseApplication() {
        do {
            guard let bundleIdentifier = try MacApplicationPicker.chooseBundleIdentifier() else {
                return
            }
            if store.addApplicationRule(bundleIdentifier: bundleIdentifier) != nil {
                pickerMessage = nil
            }
        } catch {
            pickerMessage = error.localizedDescription
        }
    }
}

private struct ApplicationRuleRow: View {
    @Bindable var store: WallpaperStore
    let ruleID: UUID

    @State private var editing = false

    private var rule: ApplicationRule? {
        store.applicationRules.rules.first(where: { $0.id == ruleID })
    }

    var body: some View {
        if let rule {
            HStack {
                ApplicationRuleLabel(rule: rule)
                Button("Edit…") { editing = true }
                    .settingsButton()
                    .disabled(!store.applicationRulesAreEditable)
            }
            .help(rule.bundleIdentifier)
            .sheet(isPresented: $editing) {
                VStack(alignment: .leading, spacing: 16) {
                    ApplicationRuleLabel(rule: rule)
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                        GridRow {
                            Text("Enabled")
                            Toggle("Enabled", isOn: binding(\.isEnabled, fallback: rule.isEnabled))
                                .labelsHidden()
                        }
                        GridRow {
                            Text("When the app")
                            Picker(
                                "When application",
                                selection: binding(\.condition, fallback: rule.condition)
                            ) {
                                ForEach(ApplicationRuleCondition.allCases, id: \.self) { condition in
                                    Text(condition.title).tag(condition)
                                }
                            }
                            .labelsHidden()
                        }
                        GridRow {
                            Text("Wallpaper action")
                            Picker(
                                "Wallpaper action",
                                selection: binding(\.action, fallback: rule.action)
                            ) {
                                ForEach(ApplicationRuleAction.allCases, id: \.self) { action in
                                    Text(action.title).tag(action)
                                }
                            }
                            .labelsHidden()
                        }
                        GridRow {
                            Text("Wallpaper")
                            Menu(rule.contentActionTitle(store: store)) {
                                Button("Keep current wallpaper") {
                                    updateContentAction(nil)
                                }
                                if let project = store.selectedProject {
                                    Divider()
                                    Button("Selected wallpaper: \(project.title)") {
                                        updateContentAction(.wallpaper(projectID: project.id))
                                    }
                                }
                                if !store.playlists.isEmpty {
                                    Divider()
                                    ForEach(store.playlists) { playlist in
                                        Button("Collection: \(playlist.name)") {
                                            updateContentAction(.playlist(playlistID: playlist.id))
                                        }
                                    }
                                }
                                if !store.displayProfiles.isEmpty {
                                    Divider()
                                    ForEach(store.displayProfiles) { profile in
                                        Button("Display profile: \(profile.name)") {
                                            updateContentAction(.displayProfile(profileID: profile.id))
                                        }
                                    }
                                }
                            }
                        }
                        GridRow {
                            Text("Priority")
                            Stepper(
                                "\(rule.priority)",
                                value: binding(\.priority, fallback: rule.priority),
                                in: ApplicationRule.supportedPriorityRange
                            )
                        }
                    }
                    Divider()
                    HStack {
                        Button("Remove Rule", role: .destructive) {
                            editing = false
                            store.removeApplicationRule(id: rule.id)
                        }
                        Spacer()
                        Button("Done") { editing = false }.keyboardShortcut(.defaultAction)
                    }
                }
                .padding(24)
                .frame(width: 460)
            }
        }
    }

    private func updateContentAction(_ action: ApplicationRuleContentAction?) {
        guard var updatedRule = rule else { return }
        updatedRule.contentAction = action
        _ = store.updateApplicationRule(updatedRule)
    }

    private func binding<Value>(
        _ keyPath: WritableKeyPath<ApplicationRule, Value>,
        fallback: Value
    ) -> Binding<Value> {
        Binding(
            get: { rule?[keyPath: keyPath] ?? fallback },
            set: { value in
                guard var updatedRule = rule else { return }
                updatedRule[keyPath: keyPath] = value
                _ = store.updateApplicationRule(updatedRule)
            }
        )
    }
}

private extension ApplicationRule {
    @MainActor
    func contentActionTitle(store: WallpaperStore) -> String {
        switch contentAction {
        case .wallpaper(let projectID):
            store.project(withID: projectID)?.title ?? "Unavailable wallpaper"
        case .playlist(let playlistID):
            store.playlist(withID: playlistID).map { "Collection: \($0.name)" } ?? "Unavailable collection"
        case .displayProfile(let profileID):
            store.displayProfiles.first(where: { $0.id == profileID }).map { "Profile: \($0.name)" }
                ?? "Unavailable display profile"
        case nil:
            "Keep current wallpaper"
        }
    }
}

private struct ApplicationRuleLabel: View {
    let rule: ApplicationRule

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let icon = MacApplicationPicker.icon(for: rule.bundleIdentifier) {
                    Image(nsImage: icon)
                        .resizable()
                        .scaledToFit()
                } else {
                    Image(systemName: "app")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 1) {
                Text(MacApplicationPicker.displayName(for: rule.bundleIdentifier))
                Text("\(rule.condition.title) · \(rule.action.title)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if !rule.isEnabled {
                Text("Off")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

extension ApplicationRuleCondition {
    var title: String {
        switch self {
        case .isRunning: "Is running"
        case .isFocused: "Is focused"
        case .isFullscreen: "Is fullscreen"
        }
    }
}

extension ApplicationRuleAction {
    var title: String {
        switch self {
        case .keepRunning: "Keep running"
        case .mute: "Mute"
        case .pause: "Pause"
        case .stopAndRelease: "Stop and free memory"
        }
    }
}
