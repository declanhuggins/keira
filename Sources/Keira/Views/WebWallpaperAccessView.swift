import SwiftUI

struct WebWallpaperAccessView: View {
    let store: WallpaperStore
    @State private var options: [Option]?
    enum Permission: String, CaseIterable {
        case lyrics = "Synced Lyrics"
        case artwork = "Album Artwork"
        case weather = "Current Weather"
        case fonts = "Download Fonts"
        case images = "Unsplash Images"

        func supports(_ record: WebServiceManifest) -> Bool {
            switch self {
            case .lyrics: record.lyrics
            case .artwork: record.artwork
            case .weather: record.weather
            case .fonts: !record.fonts.isEmpty
            case .images: !record.images.isEmpty
            }
        }
    }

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
                    .help("This can include filenames and media from private windows.")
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
                }
            }

            if let options {
                if options.isEmpty {
                    Text("No installed web wallpapers use online services.").foregroundStyle(.secondary)
                }
                ForEach(Permission.allCases, id: \.self) { permission in
                    let rows = options.filter { permission.supports($0.manifest) }
                    if !rows.isEmpty {
                        Section(permission.rawValue) {
                            ForEach(rows) { option in
                                if let project = store.project(withID: option.id), store.isContentVisible(project) {
                                    WebServiceControls(store: store, project: project, permission: permission,
                                                       record: option.manifest)
                                        .id(option.manifest.key)
                                }
                            }
                        }
                    }
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                    Text("Checking web wallpapers…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 34, alignment: .center)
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
    let store: WallpaperStore
    let project: WallpaperProject
    let permission: WebWallpaperAccessView.Permission
    private var settings: UserSettings { store.settings }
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
        switch permission {
        case .lyrics:
            Toggle(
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
            ) { wallpaperLabel }
            .help(media ? "Allow synced lyrics from LRCLIB" : "Enable media sharing and choose a music player.")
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
            if access[key].lyrics {
                HStack {
                    Text(media ? access.lyricStatus[key] ?? "LRCLIB" : "Offline")
                    Spacer()
                    Link("LRCLIB privacy", destination: URL(string: "https://lrclib.net/privacy")!)
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        case .artwork:
            Toggle(isOn: binding(key, \.artwork)) { wallpaperLabel }
                .disabled(!covers && !access[key].artwork)
                .help(covers ? "Use Now Playing, Music or Spotify covers." : "Enable media sharing and choose a compatible player.")
        case .weather:
            let location = WebWeatherLocation(latitude: Double(latitude) ?? .nan, longitude: Double(longitude) ?? .nan)
            Toggle(
                isOn: Binding(
                    get: { access[key].weather != nil },
                    set: { access[key].weather = $0 && location.isValid ? location : nil }
                )
            ) { wallpaperLabel }
            .disabled(access[key].weather == nil && !location.isValid)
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
        case .fonts:
            Toggle(isOn: binding(key, \.fonts)) { wallpaperLabel }
                .help("Fontsource via jsDelivr · " + record.fonts.joined(separator: ", "))
        case .images:
            Toggle(isOn: binding(key, \.images)) { wallpaperLabel }
                .help("Only photos listed by this wallpaper.")
        }
    }

    private var wallpaperLabel: some View {
        HStack(spacing: 10) {
            SettingsWallpaperIcon(store: store, project: project)
            Text(verbatim: project.title).lineLimit(1).truncationMode(.middle)
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: project.title))
    }

    private func binding(_ key: String, _ path: WritableKeyPath<WebServiceGrant, Bool>) -> Binding<Bool> {
        Binding(get: { access[key][keyPath: path] }, set: { access[key][keyPath: path] = $0 })
    }
}
