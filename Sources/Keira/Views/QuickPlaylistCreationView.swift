import SwiftUI

struct QuickPlaylistCreationView: View {
    @Bindable var store: WallpaperStore
    let projectIDs: [String]

    @Environment(\.dismiss) private var dismiss
    @State private var name: String

    init(store: WallpaperStore, projectIDs: [String]) {
        self.store = store
        self.projectIDs = projectIDs
        _name = State(initialValue: "Collection \(store.playlists.count + 1)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Create Collection")
                    .font(.title2.weight(.semibold))
                Text("Includes \(projectIDs.count) wallpaper\(projectIDs.count == 1 ? "" : "s").")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            TextField("Collection name", text: $name)
                .textFieldStyle(.roundedBorder)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("Create") {
                    if store.createPlaylist(name: name, projectIDs: projectIDs) != nil {
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 380)
    }
}
