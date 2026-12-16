import SwiftUI
import UIKit

struct AcquireWallpaperView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var isSheet = false

    @State private var source = ""
    @State private var metadata: SteamWorkshopMetadata?
    @State private var isLookingUp = false
    @State private var isAcquiring = false
    @State private var showsPairing = false
    @State private var errorMessage: String?
    @State private var lookupGeneration: UInt64 = 0
    @FocusState private var isInputFocused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                intro
                inputCard
                if isLookingUp {
                    lookupPlaceholder
                } else if let metadata {
                    resultCard(metadata)
                } else if let errorMessage {
                    ContentUnavailableView(
                        "Couldn’t find that wallpaper",
                        systemImage: "exclamationmark.magnifyingglass",
                        description: Text(errorMessage)
                    )
                    .frame(minHeight: 230)
                } else {
                    howItWorks
                }
            }
            .padding(18)
            .padding(.bottom, 120)
        }
        .background(AuroraBackdrop(intensity: 0.55))
        .navigationTitle("Workshop ID")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isSheet {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
        .onSubmit { Task { await lookup() } }
        .onChange(of: model.pendingWorkshopInput, initial: true) { _, input in
            guard let input else { return }
            source = input
            model.pendingWorkshopInput = nil
            Task { await lookup() }
        }
        .sheet(isPresented: $showsPairing) {
            NavigationStack { PairHostView() }
        }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .font(.system(size: 38, weight: .medium))
                .foregroundStyle(KEIRATheme.auroraCyan, KEIRATheme.motionViolet)
            Text("Find a Workshop world")
                .font(.largeTitle.bold())
            Text("Paste a Wallpaper Engine Workshop ID or link. Your paired desktop renders it with the full Keira engine and sends a phone-ready wallpaper to this iPhone.")
                .foregroundStyle(.secondary)
        }
    }

    private var inputCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Workshop ID or link")
                .font(.headline)
            HStack(spacing: 10) {
                TextField("1234567890", text: $source)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($isInputFocused)
                    .submitLabel(.search)
                Button("Paste", systemImage: "doc.on.clipboard") {
                    if let value = UIPasteboard.general.string { source = value }
                }
                .labelStyle(.iconOnly)
                .accessibilityLabel("Paste")
            }
            .padding(14)
            .background(.black.opacity(0.13), in: RoundedRectangle(cornerRadius: 17))

            Button {
                Task { await lookup() }
            } label: {
                if isLookingUp {
                    ProgressView().frame(maxWidth: .infinity)
                } else {
                    Label("Find Wallpaper", systemImage: "magnifyingglass")
                        .frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(GlassPrimaryButtonStyle())
            .disabled(source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isLookingUp)
        }
        .padding(18)
        .keiraGlass(cornerRadius: 25)
    }

    private var lookupPlaceholder: some View {
        VStack(spacing: 12) {
            ArtworkPlaceholder(kind: .unknown)
                .frame(height: 250)
                .clipShape(RoundedRectangle(cornerRadius: 26))
            RoundedRectangle(cornerRadius: 8).frame(height: 24)
            RoundedRectangle(cornerRadius: 8).frame(width: 180, height: 16)
        }
        .foregroundStyle(.secondary.opacity(0.3))
        .redacted(reason: .placeholder)
    }

    private func resultCard(_ metadata: SteamWorkshopMetadata) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            WorkshopArtwork(metadata: metadata)
                .frame(height: 300)
                .clipShape(RoundedRectangle(cornerRadius: 28))
            VStack(alignment: .leading, spacing: 7) {
                Text(metadata.title)
                    .font(.title2.bold())
                Text("Workshop \(metadata.id.rawValue)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Label(metadata.contentRating.rawValue.capitalized, systemImage: "checkmark.shield")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                if !metadata.summary.isEmpty {
                    Text(metadata.summary)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(5)
                }
            }
            if !metadata.tags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(metadata.tags.prefix(10), id: \.self) { tag in
                            Text(tag)
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(.thinMaterial, in: Capsule())
                        }
                    }
                }
            }

            Button {
                if model.pairedHost == nil {
                    showsPairing = true
                } else {
                    Task { await acquire(metadata) }
                }
            } label: {
                if let progress = model.syncProgressByItem[metadata.id.rawValue],
                   progress.phase != .failed {
                    HStack { ProgressView(); Text("Importing from desktop…") }
                    .frame(maxWidth: .infinity)
                } else if model.isInstalled(metadata) {
                    Label("In Library", systemImage: "checkmark.circle.fill")
                        .frame(maxWidth: .infinity)
                } else if model.pairedHost == nil {
                    Label("Pair Desktop to Import", systemImage: "qrcode.viewfinder")
                        .frame(maxWidth: .infinity)
                } else {
                    Label("Get from Desktop", systemImage: "macbook.and.iphone")
                        .frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(GlassPrimaryButtonStyle())
            .disabled(
                (model.syncProgressByItem[metadata.id.rawValue].map { $0.phase != .failed } ?? false)
                    || model.isInstalled(metadata)
            )

            Text("Keira Desktop performs the full-quality render in the background without changing the wallpaper currently playing on your Mac.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Link(destination: metadata.id.workshopURL) {
                Label("View, subscribe, or report on Steam", systemImage: "arrow.up.right.square")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            Text("Workshop community content is moderated and reportable on Steam. Keira rejects banned, non-public, wrong-app, and disallowed mature items before showing their details.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(18)
        .keiraGlass(cornerRadius: 30, tint: KEIRATheme.motionViolet.opacity(0.1))
    }

    private var howItWorks: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("How it works").font(.title2.bold())
            workflowRow(1, "Discover", "Browse public Wallpaper Engine artwork or paste a specific ID.")
            workflowRow(2, "Render", "Your paired desktop builds a mobile-ready wallpaper in an isolated background renderer.")
            workflowRow(3, "Receive", "Keira verifies the transfer and adds the finished wallpaper to your iPhone library.")
            workflowRow(4, "Export", "Preview the Lock Screen composition, then save it for Apple’s wallpaper picker.")
        }
        .padding(20)
        .keiraGlass(cornerRadius: 26)
    }

    private func workflowRow(_ number: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 13) {
            Text("\(number)")
                .font(.caption.bold())
                .frame(width: 28, height: 28)
                .background(KEIRATheme.motionViolet, in: Circle())
                .foregroundStyle(.white)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private func lookup() async {
        lookupGeneration &+= 1
        let generation = lookupGeneration
        let submittedSource = source
        isInputFocused = false
        metadata = nil
        errorMessage = nil
        isLookingUp = true
        do {
            let result = try await model.lookupWorkshop(submittedSource)
            guard generation == lookupGeneration else { return }
            metadata = result
        } catch {
            guard generation == lookupGeneration else { return }
            errorMessage = error.localizedDescription
        }
        if generation == lookupGeneration { isLookingUp = false }
    }

    private func acquire(_ metadata: SteamWorkshopMetadata) async {
        isAcquiring = true
        do {
            try await model.acquire(metadata)
            Haptics.success(enabled: model.settings.hapticsEnabled)
            if isSheet { dismiss() }
        } catch {
            model.notice = AppNotice(
                kind: .error,
                title: "Couldn’t acquire wallpaper",
                message: error.localizedDescription
            )
        }
        isAcquiring = false
    }

}
