import SwiftUI
import UIKit

struct ProjectArtwork: View {
    let project: WallpaperProject
    var contentMode: ContentMode = .fill
    @State private var image: UIImage?

    private var artworkURL: URL? { project.previewURL ?? project.preferredStillURL }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                ArtworkPlaceholder(kind: project.kind)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .accessibilityLabel("Preview of \(project.title)")
        .task(id: artworkURL) {
            guard let artworkURL else { image = nil; return }
            image = await SafeImageLoader.image(at: artworkURL, maximumPixelSize: 2_048)
        }
    }
}

struct RemoteArtwork: View {
    @Environment(AppModel.self) private var model
    let remote: RemoteWallpaper
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ArtworkPlaceholder(kind: remote.kind)
                    .redacted(reason: .placeholder)
            }
        }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .accessibilityLabel("Remote wallpaper \(remote.title)")
            .task(id: remote.manifestItem.manifestId) {
                guard let data = await model.remoteArtworkData(for: remote) else {
                    image = nil
                    return
                }
                image = await SafeImageLoader.image(data: data)
            }
    }
}

struct WorkshopArtwork: View {
    let metadata: SteamWorkshopMetadata
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                ArtworkPlaceholder(kind: .unknown).redacted(reason: .placeholder)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .task(id: metadata.previewURL) {
            guard let url = metadata.previewURL else { image = nil; return }
            image = await SafeImageLoader.remoteImage(at: url)
        }
    }
}

struct ArtworkPlaceholder: View {
    let kind: WallpaperKind

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    KeiraTheme.otherworldIndigo,
                    KeiraTheme.motionViolet.opacity(0.72),
                    KeiraTheme.auroraOrchid.opacity(0.55),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: symbol)
                .font(.system(size: 42, weight: .light))
                .foregroundStyle(.white.opacity(0.8))
                .symbolEffect(.pulse.byLayer, options: .repeat(.periodic(delay: 2.5)))
        }
    }

    private var symbol: String {
        switch kind {
        case .image: "photo"
        case .video: "play.rectangle.fill"
        case .web: "globe"
        case .scene: "sparkles.rectangle.stack"
        case .application: "app.badge"
        case .unknown: "waveform.path.ecg.rectangle"
        }
    }
}
