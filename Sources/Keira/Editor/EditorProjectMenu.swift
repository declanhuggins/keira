import SwiftUI
import UniformTypeIdentifiers

enum EditorStart: Sendable {
    case scene(String, Int, Int, Int, URL?)
    case web(URL?)

    func prepare() throws -> EditorWallpaperImport {
        switch self {
        case .scene(let title, let width, let height, let background, let image):
            .packed(try EditorSceneCopy(title: title, width: width, height: height, background: background, imageURL: image))
        case .web(let source):
            .web(try EditorWebProject(source: source))
        }
    }
}

struct EditorProjectMenu: View {
    let session: EditorSession
    var body: some View {
        Menu {
            EditorProjectActions(session: session)
        } label: { Label("Project", systemImage: "doc") }
        .fixedSize()
    }
}

struct EditorProjectActions: View {
    let session: EditorSession
    var body: some View {
        Button("New Scene…", systemImage: "photo.on.rectangle") { session.showNewScene = true }
            .disabled(session.library == nil)
        Button("New Blank Web Draft", systemImage: "rectangle.stack.badge.plus") { session.newDocument() }
        Button("New from Northern Lights", systemImage: "sparkles") { session.newDocument(example: true) }
        Button("New Web Source Project", systemImage: "chevron.left.forwardslash.chevron.right") { session.create(.web(nil)) }
        Divider()
        Button("Open Draft…") { session.openDraft() }.keyboardShortcut("o")
        Button("Import Wallpaper Project…") { session.importWallpaper() }
        if let web = session.web {
            Button("Translate Property Labels…", systemImage: "globe") { web.showTranslations = true }
        }
        Button("Prepare Workshop Submission…", systemImage: "shippingbox") { session.showSubmission = true }
        Divider()
        if session.packed == nil, session.web == nil {
            Button("Save Draft As…") { _ = session.save(as: true) }
                .keyboardShortcut("s", modifiers: [.command, .shift])
            Button("Save Selected Layer As…") { session.saveLayer() }.disabled(session.selected == nil)
        }
    }
}

struct EditorNewSceneSheet: View {
    let session: EditorSession
    @State private var title = "Untitled Scene"
    @State private var width = "1920"
    @State private var height = "1080"
    @State private var background = Color(.sRGB, red: 0.08, green: 0.11, blue: 0.18)
    @State private var imageURL: URL?
    @State private var imageSize: CGSize?
    @State private var reading = false
    @State private var error = ""
    @Environment(\.dismiss) private var dismiss

    private var valid: Bool {
        guard let w = Int(width), let h = Int(height),
              (64...8192).contains(w), (64...8192).contains(h), !reading else { return false }
        return title.utf8.count <= 512 && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New Scene").font(.title2.bold())
            Form {
                TextField("Title", text: $title)
                LabeledContent("Canvas") {
                    HStack {
                        TextField("Width", text: $width).labelsHidden().frame(width: 60)
                        Text("×")
                        TextField("Height", text: $height).labelsHidden().frame(width: 60)
                        Menu("Preset") {
                            ForEach(["1920×1080", "2560×1440", "3440×1440", "3840×2160", "1080×1920", "2160×2160"], id: \.self) { size in
                                Button(size) {
                                    let parts = size.components(separatedBy: "×")
                                    width = parts[0]
                                    height = parts[1]
                                }
                            }
                            if let imageSize {
                                Button("Match Image") { match(imageSize) }
                            }
                        }.fixedSize()
                    }
                }
                ColorPicker("Background", selection: $background, supportsOpacity: false)
                LabeledContent("Image") {
                    HStack {
                        if reading { ProgressView().controlSize(.small) }
                        Button(imageURL?.lastPathComponent ?? "Choose Image…", action: chooseImage)
                            .lineLimit(1).truncationMode(.middle)
                        if imageURL != nil {
                            Button("Remove") { imageURL = nil; imageSize = nil }
                        }
                    }.disabled(reading)
                }
            }
            Text(error.isEmpty ? "Start with a solid color or fit an image to the canvas. Each side can be 64 to 8,192 pixels." : error)
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create Scene", action: create).keyboardShortcut(.defaultAction).disabled(!valid)
            }
        }
        .padding(24).frame(width: 440)
    }

    private func match(_ size: CGSize) {
        width = String(max(64, Int(size.width)))
        height = String(max(64, Int(size.height)))
    }

    private func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .webP]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        reading = true
        Task {
            defer { reading = false }
            do {
                let size = try await Task.detached {
                    try EditorMedia.imageSize(EditorSceneAsset.normalizedImage(at: url))
                }.value
                let pixels = CGSize(width: size.width, height: size.height)
                if title == "Untitled Scene" { title = String(url.deletingPathExtension().lastPathComponent.prefix(90)) }
                imageSize = pixels
                match(pixels)
                imageURL = url
                error = ""
            } catch { self.error = error.localizedDescription }
        }
    }

    private func create() {
        guard valid, let w = Int(width), let h = Int(height), let rgb = NSColor(background).usingColorSpace(.sRGB) else { return }
        let value = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].reduce(0) {
            ($0 << 8) | Int(min(255, max(0, ($1 * 255).rounded())))
        }
        dismiss()
        session.create(.scene(title, w, h, value, imageURL))
    }
}
