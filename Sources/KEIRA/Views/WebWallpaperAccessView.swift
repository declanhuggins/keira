import SwiftUI

struct WebWallpaperAccessView: View {
    let store: WallpaperStore
    let project: WallpaperProject
    private let access = WebWallpaperAccess.shared
    @State private var manifest: WebServiceManifest?
    @State private var latitude = ""
    @State private var longitude = ""
    @State private var confirmingLyrics = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let manifest {
                InspectorSection("Wallpaper Access", systemImage: "hand.raised") {
                    controls(manifest)
                }
                .toggleStyle(.switch)
                .controlSize(.small)
            }
        }
        .task(id: store.libraryContentGeneration) {
            guard let entry = project.entryURL else { return }
            let root = project.directoryURL
            let record = await Task.detached(priority: .utility) {
                WebServiceManifest.inspect(entry: entry, root: root)
            }.value
            guard !Task.isCancelled else { return }
            manifest = record
            if let key = record?.key, let location = access[key].weather {
                latitude = String(location.latitude)
                longitude = String(location.longitude)
            }
        }
    }

    @ViewBuilder
    private func controls(_ record: WebServiceManifest) -> some View {
        let key = record.key
        let players = store.settings.webMediaPlayers
        let system = store.settings.allowsWebMediaIntegration && players.contains(.nowPlaying)
        let media = system || (store.settings.allowsWebMediaIntegration && players.contains(where: \.isMusic))
        let covers = store.settings.allowsWebMediaIntegration && players.contains { $0 != .otherAudio }
        if (record.lyrics && !media) || (record.artwork && !covers) {
            Text("In Settings → Playback, enable “Share media metadata” and choose Music, Spotify or Browsers and other Now Playing apps. Swinsian also supports lyrics.")
                .font(.callout).foregroundStyle(.secondary)
            SettingsLink { Text("Open Settings…") }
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
                Toggle("Include browsers and other players", isOn: Binding(
                    get: { access[key].nowPlayingLyrics == true },
                    set: { access[key].nowPlayingLyrics = $0 }
                ))
                Text("Send music titles and artists reported by other Now Playing apps to LRCLIB. This can include private windows.")
                    .font(.caption).foregroundStyle(.secondary)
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
            Text("Use Now Playing artwork, embedded Music artwork or covers from Spotify’s image service.")
                .font(.caption).foregroundStyle(.secondary)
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
            }.disabled(access[key].weather != nil)
            Text(
                "Share these coordinates with [Open-Meteo](https://open-meteo.com/) and this wallpaper. For noncommercial use. Turn off to edit."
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
            Text("Keira requests only the photo IDs bundled with this wallpaper.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func binding(_ key: String, _ path: WritableKeyPath<WebServiceGrant, Bool>) -> Binding<Bool> {
        Binding(get: { access[key][keyPath: path] }, set: { access[key][keyPath: path] = $0 })
    }
}
