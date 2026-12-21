import Darwin
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Create a local submission for review. This path never signs in, launches a
/// command, sends files, or inherits an identity from a downloaded manifest.
struct EditorWorkshop: Sendable {
    enum Source: Sendable {
        case draft(EditorProject)
        case web(EditorWebProject, EditorWebProject.Changes)
        case scene(EditorSceneCopy, [EditorSceneLayout.Layer], EditorSceneOptions)
    }

    var title: String
    var description = ""
    var tags = ""
    var rating = "Everyone"
    var updateID = ""
    var notes = ""

    /// Seed the review form from the source that will actually be packaged.
    /// Loading a subscription must never preselect the item to update.
    static func metadata(for source: Source, sceneTitle: String? = nil) throws -> Self {
        let data: Data
        let fallback: String
        switch source {
        case .draft(let draft):
            return Self(title: draft.scene.title, rating: draft.scene.rating)
        case .web(let project, let changes):
            if let text = changes[EditorWebProject.manifest] {
                guard text.utf8.count <= EditorWebProject.fileLimit else { throw EditorFailure("Shorten project.json.") }
                data = Data(text.utf8)
            } else {
                data = try EditorMedia.read(project.directory.appendingPathComponent("project.json"), limit: 16_777_216)
            }
            fallback = project.title
        case .scene(let copy, _, _):
            data = try EditorMedia.read(copy.directory.appendingPathComponent("project.json"), limit: 16_777_216)
            fallback = copy.source.title
        }
        guard let info = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw EditorFailure("Check project.json before preparing the submission.")
        }
        let rating = WallpaperContentRating(projectValue: info["contentrating"] as? String)
        return Self(title: sceneTitle ?? info["title"] as? String ?? fallback,
                    description: info["description"] as? String ?? "",
                    tags: (info["tags"] as? [String] ?? []).joined(separator: ", "),
                    rating: WallpaperContentRating.standardCases.contains(rating) ? rating.title : "")
    }

    static func cover(_ data: Data) throws -> Data {
        _ = try EditorMedia.imageSize(data)
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                       kCGImageSourceCreateThumbnailWithTransform: true,
                                       kCGImageSourceThumbnailMaxPixelSize: 1024]
        let result = NSMutableData()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let original = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: 512, height: 512, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let target = CGImageDestinationCreateWithData(result, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw EditorFailure("Select a local preview image.") }
        let scale = 512 / CGFloat(min(original.width, original.height))
        let w = CGFloat(original.width) * scale, h = CGFloat(original.height) * scale
        ctx.interpolationQuality = .high
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fill(CGRect(x: 0,y: 0,width: 512,height: 512))
        ctx.draw(original, in: CGRect(x: (512-w)/2, y: (512-h)/2, width: w, height: h))
        guard let jpeg = ctx.makeImage() else { throw EditorFailure("Choose a different cover.") }
        CGImageDestinationAddImage(target, jpeg, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        guard CGImageDestinationFinalize(target), result.length < 1_000_000 else {
            throw EditorFailure("Choose a simpler cover image.")
        }
        return result as Data
    }

    func vdf(folder: URL, preview: URL) throws -> String {
        let validID = UInt64(updateID).map { $0 > 0 && String($0) == updateID } ?? false
        guard updateID.isEmpty || validID, (1...128).contains(title.utf8.count),
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              description.utf8.count <= 8_000, notes.utf8.count <= 1_000, tags.utf8.count <= 512,
              ["Everyone","Questionable","Mature"].contains(rating) else {
            throw EditorFailure("Check the title, rating, update ID and description lengths.")
        }
        var fields = [("appid","431960"), ("publishedfileid",updateID.isEmpty ? "0" : updateID),
                      ("contentfolder",folder.path), ("previewfile",preview.path), ("title",title),
                      ("description",description), ("changenote",notes)]
        if updateID.isEmpty { fields.append(("visibility","2")) }
        var result = "\"workshopitem\"\n{\n"
        for (key,value) in fields {
            let value = value.replacingOccurrences(of: "\n", with: " ")
            guard !value.contains("\""), !value.contains("\\"), value.rangeOfCharacter(from: .controlCharacters) == nil
            else { throw EditorFailure("Avoid quotes, backslashes and control characters in the fields and export path.") }
            result += "\t\"\(key)\" \"\(value)\"\n"
        }
        return result + "}\n"
    }

    func prepare(_ source: Source, image: Data, into parent: URL) throws -> URL {
        let fm = FileManager.default
        guard parent.isFileURL, parent.standardizedFileURL.path == parent.resolvingSymlinksInPath().path,
              try parent.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw EditorFailure("Choose a local folder without links.")
        }
        if case .web(let project, _) = source, let file = project.sourceURL {
            var relation: FileManager.URLRelationship = .other
            try fm.getRelationship(&relation, ofDirectoryAt: file.deletingLastPathComponent(), toItemAt: parent)
            guard relation == .other else {
                throw EditorFailure("Choose a folder outside the Web project so local submission files stay separate.")
            }
        }
        let stage = parent.appendingPathComponent(".keira-submission-\(UUID())", isDirectory: true)
        let output = parent.appendingPathComponent("Workshop-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let vdf = try vdf(folder: output.appendingPathComponent("content"),
                          preview: output.appendingPathComponent("preview.jpg"))
        let cover = try Self.cover(image)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: stage) }
        let exported: URL
        switch source {
        case .draft(var draft):
            draft.scene.title = title
            draft.scene.rating = rating
            exported = try EditorFiles.export(draft, preview: cover, into: stage)
            // The published page already contains everything it needs.
            try fm.removeItem(at: exported.appendingPathComponent("Source.keira"))
        case .web(let project, let changes):
            exported = try project.export(changes, into: stage)
        case .scene(let scene, let layers, let options):
            exported = try scene.publish(layers, title: title, into: stage, options: options).directoryURL
        }
        let content = stage.appendingPathComponent("content", isDirectory: true)
        if exported.path != content.path { try fm.moveItem(at: exported, to: content) }
        let manifest = content.appendingPathComponent("project.json")
        let bytes = try EditorMedia.read(manifest, limit: 16_777_216)
        guard var info = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else {
            throw EditorFailure("Invalid project description.")
        }
        let name = "keira-cover-\(UUID().uuidString).jpg"
        try cover.write(to: content.appendingPathComponent(name), options: .withoutOverwriting)
        info["title"] = title
        info["description"] = description
        info["contentrating"] = rating
        if (info["tags"] as? [String])?.joined(separator: ", ") != tags {
            info["tags"] = tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        info["preview"] = name
        for key in ["workshopid", "workshopurl", "publishedfileid"] { info.removeValue(forKey: key) }
        try EditorWebProject.json(info).write(to: manifest, options: .atomic)
        let parsed = try ProjectParser().parse(directoryURL: content)
        guard parsed.canApply, parsed.workshopID == nil, [.scene,.web].contains(parsed.kind) else {
            throw EditorFailure("The packaged wallpaper could not be reopened.")
        }
        try cover.write(to: stage.appendingPathComponent("preview.jpg"), options: .withoutOverwriting)
        try Data(vdf.utf8).write(to: stage.appendingPathComponent("workshop.vdf"), options: .withoutOverwriting)
        guard renamex_np(stage.path, output.path, UInt32(RENAME_EXCL)) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        return output
    }
}

struct EditorWorkshopSheet: View {
    let session: EditorSession
    @State private var entry = EditorWorkshop(title: "")
    @State private var loaded = false
    @State private var image: Data?
    @State private var preparing = false
    @State private var error = ""
    @State private var update = false
    @Environment(\.dismiss) private var dismiss

    private var source: EditorWorkshop.Source {
        if let packed = session.packed { return .scene(packed.copy, packed.layers, packed.options) }
        if let web = session.web { return .web(web.project, web.changes) }
        return .draft(session.project)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Prepare Workshop Submission").font(.title2.bold())
            HStack(alignment: .top, spacing: 18) {
                VStack {
                    if let image, let photo = NSImage(data: image) {
                        Image(nsImage: photo).resizable().frame(width: 152, height: 152).cornerRadius(8)
                    } else {
                        Image(systemName: "photo").font(.largeTitle)
                            .frame(width: 152, height: 152).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                    }
                    Button("Choose Cover…", action: chooseCover)
                    if session.packed == nil {
                        Button("Capture Preview") { capture() }.disabled(session.web != nil && session.web?.renderer == nil)
                    }
                }
                Form {
                    TextField("Title", text: $entry.title)
                    TextField("Description", text: $entry.description, axis: .vertical).lineLimit(3...5)
                    TextField("Tags", text: $entry.tags, prompt: Text("Nature, Landscape"))
                    Picker("Rating", selection: $entry.rating) {
                        if entry.rating.isEmpty { Text("Choose a rating").tag("") }
                        ForEach(["Everyone","Questionable","Mature"], id: \.self) { Text($0).tag($0) }
                    }
                    Toggle("Update my existing item", isOn: $update)
                    if update {
                        TextField("Workshop ID", text: $entry.updateID)
                        TextField("Change note", text: $entry.notes)
                    }
                }.textFieldStyle(.roundedBorder)
            }.disabled(!loaded)
            Text("Creates a local content folder, square preview and Steam test configuration. New items use private visibility. Review all files, ownership and the all-ages cover before submitting through Steam. Keira does not upload or sign in.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            HStack {
                Link("Workshop guide", destination: URL(string: "https://docs.wallpaperengine.io/en/scene/first/publishing.html")!)
                Spacer()
                if preparing { ProgressView().controlSize(.small) }
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Prepare…", action: prepare).keyboardShortcut(.defaultAction)
                    .disabled(!loaded || image == nil || entry.rating.isEmpty || (update && entry.updateID.isEmpty))
            }
        }.padding(20).frame(width: 620).disabled(preparing).interactiveDismissDisabled(preparing)
        .task {
            guard !loaded else { return }
            let input = source
            let title = session.packed?.title
            do {
                entry = try await Task.detached(priority: .userInitiated) {
                    try EditorWorkshop.metadata(for: input, sceneTitle: title)
                }.value
                loaded = true
            } catch { self.error = error.localizedDescription }
        }
    }

    private func chooseCover() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.jpeg, .png, .heic, .tiff, .webP]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        preparing = true
        Task {
            defer { preparing = false }
            do {
                image = try await Task.detached { try EditorWorkshop.cover(EditorSceneAsset.normalizedImage(at: url)) }.value
                error = ""
            } catch { self.error = error.localizedDescription }
        }
    }

    private func capture() {
        preparing = true
        Task {
            defer { preparing = false }
            do {
                let data: Data?
                if let web = session.web { data = await web.renderer?.captureRepresentativeImageData() }
                else { data = try await session.getPoster?() }
                guard let data else { throw EditorFailure("Run the preview first.") }
                image = try EditorWorkshop.cover(data)
                error = ""
            } catch { self.error = error.localizedDescription }
        }
    }

    private func prepare() {
        guard let image else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Prepare Here"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        preparing = true
        if !update { entry.updateID = ""; entry.notes = "" }
        let input = source
        Task {
            defer { preparing = false }
            do {
                let output = try await Task.detached(priority: .userInitiated) { [entry] in
                    try entry.prepare(input, image: image, into: folder)
                }.value
                NSWorkspace.shared.activateFileViewerSelecting([output])
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}
