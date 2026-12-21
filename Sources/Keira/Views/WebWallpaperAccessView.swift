import SwiftUI

struct WebWallpaperAccessView: View {
    let store: WallpaperStore
    @State private var options: [Option]?
    @State private var selection = ""

    struct Option: Identifiable, Sendable {
        let id: String
        let title: String
        let manifest: WebServiceManifest

        nonisolated static func inspect(_ projects: [WallpaperProject]) -> [Self] {
            var result: [Self] = []
            for project in projects where project.kind == .web {
                guard !Task.isCancelled else { return [] }
                guard let entry = project.entryURL,
                      let manifest = WebServiceManifest.inspect(entry: entry, root: project.directoryURL)
                else { continue }
                result.append(Self(id: project.id, title: project.title, manifest: manifest))
            }
            return result.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
    }

    var body: some View {
        @Bindable var settings = store.settings
        Form {
            Section("Web Wallpapers") {
                Toggle("Share media metadata", isOn: $settings.allowsWebMediaIntegration)
                if settings.allowsWebMediaIntegration {
                    LabeledContent("Media players") {
                        Menu("\(settings.webMediaPlayers.count) selected") {
                            ForEach(WebMediaPlayer.allCases, id: \.self) { player in
                                Toggle(player.name, isOn: Binding(
                                    get: { settings.webMediaPlayers.contains(player) },
                                    set: { include in
                                        if include { settings.webMediaPlayers.insert(player) }
                                        else { settings.webMediaPlayers.remove(player) }
                                    }
                                ))
                            }
                        }
                        .fixedSize()
                    }
                    Text("Shared media can include filenames and private browser sessions.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Section("Online Services") {
                if let options {
                    if let selected = options.first(where: { $0.id == selection }) {
                        Picker("Wallpaper", selection: $selection) {
                            ForEach(options) { option in
                                Text(verbatim: option.title).lineLimit(1).tag(option.id)
                            }
                        }
                        WebServiceControls(settings: settings, record: selected.manifest)
                            .id(selected.manifest.key)
                    } else {
                        Text("No installed wallpapers use supported services.")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ProgressView("Checking web wallpapers…").controlSize(.small)
                }
            }
        }
        .keiraSettingsFormStyle()
        .onChange(of: settings.allowsWebMediaIntegration) { mediaSettingsChanged() }
        .onChange(of: settings.webMediaPlayers) { mediaSettingsChanged() }
        .task(id: store.libraryContentGeneration) {
            let projects = store.projects.filter { $0.kind == .web && store.isContentVisible($0) }
            let scan = Task.detached(priority: .utility) { Option.inspect(projects) }
            let results = await withTaskCancellationHandler {
                await scan.value
            } onCancel: {
                scan.cancel()
            }
            guard !Task.isCancelled else { return }
            let preferred = [selection, store.selectedProjectID, store.appliedProjectID].compactMap { $0 }
            selection = preferred.first { id in results.contains { $0.id == id } } ?? results.first?.id ?? ""
            options = results
        }
    }

    private func mediaSettingsChanged() {
        let settings = store.settings
        WebMediaIntegrationProvider.reset()
        store.desktopController.setWebMediaIntegration(settings.allowsWebMediaIntegration)
    }
}

private struct WebServiceControls: View {
    let settings: UserSettings
    let record: WebServiceManifest
    private let access = WebWallpaperAccess.shared
    @State private var latitude = ""
    @State private var longitude = ""
    @State private var confirmingLyrics = false

    var body: some View {
        let key = record.key
        let players = settings.webMediaPlayers
        let system = settings.allowsWebMediaIntegration && players.contains(.nowPlaying)
        let media = system || (settings.allowsWebMediaIntegration && players.contains(where: \.isMusic))
        let covers = settings.allowsWebMediaIntegration && players.contains { $0 != .otherAudio }
        if (record.lyrics && !media) || (record.artwork && !covers) {
            Text(settings.allowsWebMediaIntegration
                 ? "Choose a compatible media player above."
                 : "Turn on media sharing above to use music features.")
                .font(.caption).foregroundStyle(.secondary)
        }
        if record.lyrics {
            Toggle(
                "Synced lyrics",
                isOn: Binding(
                    get: { access[key].lyrics },
                    set: { enable in
                        if enable { confirmingLyrics = true }
                        else {
                            var updated = access[key]
                            updated.lyrics = false
                            updated.nowPlayingLyrics = nil
                            access[key] = updated
                        }
                    }
                )
            )
            .disabled(!media && !access[key].lyrics)
            .alert("Enable synced lyrics?", isPresented: $confirmingLyrics) {
                Button("Keep Offline", role: .cancel) {}
                Button("Enable Synced Lyrics") { access[key].lyrics = true }
            } message: {
                Text(
                    "While this wallpaper is active, Keira sends the song title and artist to LRCLIB. The service also sees your IP address."
                )
            }
            if system && access[key].lyrics {
                Toggle(isOn: Binding(
                    get: { access[key].nowPlayingLyrics == true },
                    set: { access[key].nowPlayingLyrics = $0 }
                )) {
                    Text("Include browsers and other players")
                    Text("LRCLIB may receive song titles and artists from private windows.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Text(access[key].lyrics && media ? access.lyricStatus[key] ?? "LRCLIB" : "Offline")
                Spacer()
                Link("LRCLIB privacy", destination: URL(string: "https://lrclib.net/privacy")!)
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        if record.artwork {
            Toggle("Album artwork", isOn: binding(key, \.artwork))
                .disabled(!covers && !access[key].artwork)
                .help("Use Now Playing, Music or Spotify covers.")
        }
        if record.weather {
            let location = WebWeatherLocation(latitude: Double(latitude) ?? .nan, longitude: Double(longitude) ?? .nan)
            Toggle(
                "Current weather",
                isOn: Binding(
                    get: { access[key].weather != nil },
                    set: { access[key].weather = $0 && location.isValid ? location : nil }
                )
            ).disabled(access[key].weather == nil && !location.isValid)
            HStack {
                TextField("Latitude", text: $latitude)
                TextField("Longitude", text: $longitude)
            }
            .disabled(access[key].weather != nil)
            .onAppear {
                if let location = access[key].weather {
                    latitude = String(location.latitude)
                    longitude = String(location.longitude)
                }
            }
            Text(
                "Coordinates go to [Open-Meteo](https://open-meteo.com/) and this wallpaper. Noncommercial use only."
            )
            .font(.caption).foregroundStyle(.secondary)
        }
        if !record.fonts.isEmpty {
            Toggle("Download fonts", isOn: binding(key, \.fonts))
            Text("Fontsource via jsDelivr · " + record.fonts.joined(separator: ", "))
                .font(.caption).foregroundStyle(.secondary)
        }
        if !record.images.isEmpty {
            Toggle("Download Unsplash images", isOn: binding(key, \.images))
            Text("Only photos listed by this wallpaper.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func binding(_ key: String, _ path: WritableKeyPath<WebServiceGrant, Bool>) -> Binding<Bool> {
        Binding(get: { access[key][keyPath: path] }, set: { access[key][keyPath: path] = $0 })
    }
}
