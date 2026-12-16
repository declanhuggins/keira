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
                        .keiraGlass(cornerRadius: 20, tint: KEIRATheme.pathGold.opacity(0.12))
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
                .foregroundStyle(KEIRATheme.auroraCyan, KEIRATheme.motionViolet)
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
        .keiraGlass(cornerRadius: 24, tint: KEIRATheme.motionViolet.opacity(0.1))
    }

    private func setupStep(number: Int, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 13) {
            Text("\(number)")
                .font(.headline.monospacedDigit())
                .frame(width: 34, height: 34)
                .keiraGlass(cornerRadius: 12, tint: KEIRATheme.motionViolet.opacity(0.34))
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
    // Keep the signed shortcut filename and existing Shortcuts installations addressable.
    static let name = "Set KEIRA Wallpaper"
    static let configuredDefaultsKey = "wallpaperShortcutConfigured"
    static var bundledShortcutURL: URL? {
        Bundle.main.url(forResource: name, withExtension: "shortcut")
    }
    static let runURL: URL = {
        var components = URLComponents()
        components.scheme = "shortcuts"
        components.host = "run-shortcut"
        components.queryItems = [URLQueryItem(name: "name", value: name)]
        return components.url!
    }()
}

struct WallpaperShortcutSetupView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @AppStorage(WallpaperShortcutConfiguration.configuredDefaultsKey)
    private var isConfigured = false
    @State private var showsShortcutInstaller = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 8) {
                        Image(systemName: "shortcuts")
                            .font(.system(size: 40, weight: .semibold))
                            .foregroundStyle(KEIRATheme.auroraCyan, KEIRATheme.motionViolet)
                        Text("Set this wallpaper with Shortcuts")
                            .font(.title.bold())
                        Text("Keira includes the complete signed shortcut. Add it once, then future exports can run it directly without using Photos.")
                            .foregroundStyle(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 16) {
                        setupStep(1, "Install Keira’s shortcut", "Tap Install below, choose Shortcuts in Apple’s sheet, review the two included actions, then tap Add Shortcut.")
                        setupStep(2, "Run it from Keira", "Tap Run once after installation. Future Set with Shortcuts taps render the latest crop and launch it directly.")
                    }
                    .padding(18)
                    .keiraGlass(cornerRadius: 24)

                    Button {
                        showsShortcutInstaller = true
                    } label: {
                        Label("Install Keira Shortcut", systemImage: "square.and.arrow.down")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(WallpaperShortcutConfiguration.bundledShortcutURL == nil)

                    Button {
                        isConfigured = true
                        openURL(WallpaperShortcutConfiguration.runURL)
                    } label: {
                        Label("Run Wallpaper Shortcut", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(GlassPrimaryButtonStyle())

                    Label("Apple requires one Add Shortcut approval for bundled shortcut files. After that, Keira’s in-app button is the one-click trigger.", systemImage: "hand.raised")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(16)
                        .keiraGlass(cornerRadius: 20, tint: KEIRATheme.pathGold.opacity(0.1))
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
            .sheet(isPresented: $showsShortcutInstaller) {
                if let url = WallpaperShortcutConfiguration.bundledShortcutURL {
                    ActivityShareSheet(items: [url])
                        .presentationDetents([.medium, .large])
                }
            }
        }
    }

    private func setupStep(_ number: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 13) {
            Text("\(number)")
                .font(.headline.monospacedDigit())
                .frame(width: 34, height: 34)
                .keiraGlass(cornerRadius: 12, tint: KEIRATheme.motionViolet.opacity(0.34))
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
