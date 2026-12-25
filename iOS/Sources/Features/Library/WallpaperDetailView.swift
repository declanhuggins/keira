import SwiftUI

struct WallpaperDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsDeletion = false
    let project: WallpaperProject

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                KeiraDetailHero(
                    title: project.title,
                    metadata: detailMetadata
                ) {
                    ProjectArtwork(project: project)
                }

                if let summary = project.summary, !summary.isEmpty {
                    VStack(alignment: .leading, spacing: 7) {
                        Label("About", systemImage: "text.alignleft")
                            .font(.headline)
                        Text(summary)
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .lineLimit(8)
                    }
                }

                if project.kind == .scene {
                    Label {
                        Text("Preview the scene artwork with depth and parallax here. Play the full scene in Keira on your Mac.")
                    } icon: {
                        Image(systemName: "cpu")
                    }
                    .font(.subheadline)
                    .padding(16)
                    .keiraContentSurface(tint: KeiraTheme.pathGold.opacity(0.08))
                } else if project.kind == .web {
                    Label {
                        #if KEIRA_ENABLE_DOWNLOADED_WEB_RUNTIME
                            Text("This build can play local web wallpapers in the preview.")
                        #else
                            Text("Preview the artwork with depth effects here. Open the wallpaper on your Mac to play its web animations.")
                        #endif
                    } icon: {
                        Image(systemName: "globe.badge.chevron.backward")
                    }
                    .font(.subheadline)
                    .padding(16)
                    .keiraContentSurface(tint: KeiraTheme.pathGold.opacity(0.08))
                }

                if !project.tags.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(project.tags, id: \.self) { tag in
                                Text(tag)
                                    .font(.caption.weight(.medium))
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 7)
                            .background(.thinMaterial, in: Capsule())
                            }
                        }
                    }
                }

                if let workshopID = project.workshopID {
                    VStack(spacing: 10) {
                        Link(destination: workshopID.workshopURL) {
                            Label("View or report on Steam", systemImage: "exclamationmark.bubble")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        Button("Hide this Workshop item", systemImage: "eye.slash", role: .destructive) {
                            model.hideWallpaper(id: project.id)
                            dismiss()
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(KeiraTheme.pageInset)
            .padding(.bottom, 120)
        }
        .background(AuroraBackdrop(intensity: 0.35))
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            actionBar
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button(
                    model.isFavorite(project) ? "Remove Favorite" : "Favorite",
                    systemImage: model.isFavorite(project) ? "heart.fill" : "heart"
                ) {
                    model.toggleFavorite(project)
                }
                .tint(model.isFavorite(project) ? KeiraTheme.hearthCopper : nil)
                Button("Delete from This iPhone", systemImage: "trash", role: .destructive) {
                    confirmsDeletion = true
                }
            }
        }
        .confirmationDialog(
            "Delete \(project.title) from this iPhone?",
            isPresented: $confirmsDeletion,
            titleVisibility: .visible
        ) {
            Button("Delete Wallpaper", role: .destructive) {
                dismiss()
                Task { await model.deleteFromThisIPhone(project) }
            }
        } message: {
            Text("This removes Keira’s local copy. You can import it again later if it remains available on the paired desktop.")
        }
    }

    private var detailMetadata: [(String, String)] {
        var values = [(project.kind.title, project.kind.keiraSystemImage)]
        values.append((
            project.mobilePlaybackSupport == .previewOnly ? "Mobile Depth" : "Ready on iPhone",
            project.mobilePlaybackSupport == .previewOnly ? "cube.transparent" : "checkmark.circle.fill"
        ))
        if model.isFavorite(project) { values.append(("Favorite", "heart.fill")) }
        return values
    }

    private var actionBar: some View {
        KeiraGlassControlGroup(spacing: 12) {
            HStack(spacing: 12) {
                Button {
                    model.presentedSheet = .export(project.id)
                } label: {
                    Label("Export", systemImage: "photo.badge.arrow.down")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(GlassPrimaryButtonStyle())
                .disabled(project.mobilePlaybackSupport == .blocked)

                Button("Lock Screen Preview", systemImage: "iphone") {
                    model.play(project)
                }
                .labelStyle(.iconOnly)
                .font(.title3)
                .frame(width: 52, height: 52)
                .keiraGlass(cornerRadius: 18, interactive: true)
                .disabled(project.mobilePlaybackSupport == .blocked)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

}
