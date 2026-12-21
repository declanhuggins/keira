import AppIntents
import SwiftUI
import UIKit

struct SystemWallpaperHandoffView: View {
    @Environment(\.dismiss) private var dismiss

    let format: WallpaperExportFormat
    let resourceURLs: [URL]
    @State private var showsShareSheet = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    heading
                    manualSetupSteps
                    shortcutSetup

                    if !resourceURLs.isEmpty {
                        Button {
                            showsShareSheet = true
                        } label: {
                            Label("Share Export", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(GlassPrimaryButtonStyle())
                    }

                    Label(systemDecisionMessage, systemImage: "info.circle")
                        .font(.subheadline)
                        .padding(16)
                        .keiraGlass(cornerRadius: 20, tint: KeiraTheme.pathGold.opacity(0.12))
                }
                .padding(18)
                .padding(.bottom, 24)
            }
            .background(AuroraBackdrop(intensity: 0.4))
            .navigationTitle("Finish Wallpaper Setup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showsShareSheet) {
                ActivityShareSheet(items: resourceURLs)
                    .presentationDetents([.medium, .large])
            }
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: "lock.display")
                .font(.system(size: 38, weight: .semibold))
                .foregroundStyle(KeiraTheme.auroraCyan, KeiraTheme.motionViolet)
            Text("Finish in Apple’s wallpaper editor")
                .font(.title.bold())
            Text("The Keira export is ready. iOS keeps the final system-wallpaper choice under your control.")
                .foregroundStyle(.secondary)
        }
    }

    private var manualSetupSteps: some View {
        VStack(alignment: .leading, spacing: 16) {
            setupStep(
                number: 1,
                title: "Open the wallpaper picker",
                detail: "Open Settings → Wallpaper, tap Add New Wallpaper, then choose Photos."
            )
            setupStep(
                number: 2,
                title: "Choose the newest Keira export",
                detail: formatInstruction
            )
            setupStep(
                number: 3,
                title: "Choose both screens",
                detail: "Adjust the crop and clock, tap Add, then choose Set as Wallpaper Pair or customize the Home Screen separately."
            )
        }
        .padding(18)
        .keiraGlass(cornerRadius: 24)
    }

    private var shortcutSetup: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Automate future changes", systemImage: "shortcuts")
                .font(.headline)
            Text("In Shortcuts, add Get Keira Wallpaper, then pass its image into Apple’s Set Wallpaper Photo action. Apple may ask for confirmation depending on the action and automation settings.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ShortcutsLink()
                .shortcutsLinkStyle(.automaticOutline)
        }
        .padding(18)
        .keiraGlass(cornerRadius: 24, tint: KeiraTheme.motionViolet.opacity(0.1))
    }

    private func setupStep(number: Int, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 13) {
            Text("\(number)")
                .font(.headline.monospacedDigit())
                .frame(width: 34, height: 34)
                .keiraGlass(cornerRadius: 12, tint: KeiraTheme.motionViolet.opacity(0.34))
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var formatInstruction: String {
        switch format {
        case .depthHEIC:
            "Select the HEIC, open the editor’s More menu, and try Depth Effect. iOS decides eligibility for the selected crop."
        case .livePhoto:
            "Select the Live Photo and make sure the Live Photo control is enabled before adding it to the Lock Screen."
        case .still:
            "Select the still image, then position and scale it for the Lock Screen preview."
        case .motionVideo:
            "Plain videos cannot be system wallpapers. Return to Keira and export a Live Photo for Lock Screen motion."
        }
    }

    private var systemDecisionMessage: String {
        switch format {
        case .depthHEIC:
            "Keira embeds a validated disparity map, but iOS may use its own subject analysis or decline Depth Effect for a particular crop."
        case .livePhoto:
            "Lock Screen motion depends on the device, Low Power Mode, Reduce Motion, and Apple’s wallpaper editor."
        case .still:
            "Still images work for both Lock Screen and Home Screen; iOS owns the final crop and legibility treatment."
        case .motionVideo:
            "The exported video is useful in Photos and other apps, but iOS does not accept a plain video as a system wallpaper."
        }
    }
}

struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [URL]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

enum WallpaperShortcutConfiguration {
    static let name = "Set Keira Wallpaper"
    static let configuredDefaultsKey = "wallpaperShortcutCreated"
    static let createURL = URL(string: "shortcuts://create-shortcut")!

    static func configuredRunURL(defaults: UserDefaults = .standard) -> URL? {
        if defaults.bool(forKey: configuredDefaultsKey) { return runURL() }
        // Existing installations may still use the original shortcut name.
        guard defaults.bool(forKey: "wallpaperShortcutConfigured") else { return nil }
        return runURL(named: "Set KEIRA Wallpaper")
    }

    static func runURL(named name: String = name) -> URL {
        var components = URLComponents()
        components.scheme = "shortcuts"
        components.host = "run-shortcut"
        components.queryItems = [URLQueryItem(name: "name", value: name)]
        return components.url!
    }
}

struct WallpaperShortcutSetupView: View {
    var hasPreparedExport = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @AppStorage(WallpaperShortcutConfiguration.configuredDefaultsKey)
    private var isConfigured = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 8) {
                        Image(systemName: "shortcuts")
                            .font(.system(size: 40, weight: .semibold))
                            .foregroundStyle(KeiraTheme.auroraCyan, KeiraTheme.motionViolet)
                        Text("Set up your wallpaper shortcut")
                            .font(.title.bold())
                        Text("Create a shortcut once to use your latest crop without saving it to Photos.")
                            .foregroundStyle(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 16) {
                        setupStep(1, "Create a shortcut", "Tap Create Shortcut and name it “\(WallpaperShortcutConfiguration.name)”.")
                        setupStep(2, "Add two actions", "Add Get Latest Keira Export. Pass its image to Set Wallpaper Photo and choose which screen to update.")
                        setupStep(3, "Return to Keira", "Save the shortcut, then come back here to confirm. Future exports can run it directly.")
                    }
                    .padding(18)
                    .keiraGlass(cornerRadius: 24)

                    Link(destination: WallpaperShortcutConfiguration.createURL) {
                        Label("Create Shortcut", systemImage: "plus")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)

                    Button {
                        isConfigured = true
                        if hasPreparedExport { openURL(WallpaperShortcutConfiguration.runURL()) }
                        dismiss()
                    } label: {
                        Label(hasPreparedExport ? "Confirm and Run Shortcut" : "Confirm Setup",
                              systemImage: hasPreparedExport ? "play.fill" : "checkmark")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(GlassPrimaryButtonStyle())

                    Label("Confirm only after you’ve saved the shortcut with the exact name above. iOS may ask for confirmation when it runs.", systemImage: "hand.raised")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(16)
                        .keiraGlass(cornerRadius: 20, tint: KeiraTheme.pathGold.opacity(0.1))
                }
                .padding(18)
                .padding(.bottom, 24)
            }
            .background(AuroraBackdrop(intensity: 0.4))
            .navigationTitle("Set with Shortcuts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func setupStep(_ number: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 13) {
            Text("\(number)")
                .font(.headline.monospacedDigit())
                .frame(width: 34, height: 34)
                .keiraGlass(cornerRadius: 12, tint: KeiraTheme.motionViolet.opacity(0.34))
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

}
