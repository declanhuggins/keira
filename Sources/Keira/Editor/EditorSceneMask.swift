import Darwin
import SwiftUI

// Only reopen filenames minted by the editor. Never treat a sampler, shader
// binding, or model path from an imported Scene as an arbitrary file URL.
private func generatedFolder(_ path: String, prefix: String, file: String) -> String? {
    guard path.hasPrefix(prefix), path.hasSuffix("/" + file),
          let id = UUID(uuidString: String(path.dropFirst(prefix.count).dropLast(file.count + 1))) else { return nil }
    let name = prefix + id.uuidString.lowercased()
    return path == "\(name)/\(file)" ? name : nil
}

extension EditorSceneEffects.Effect {
    static func maskSlot(_ object: [String: Any]) -> (Bool, String?) {
        guard let file = object["file"] as? String,
              file == "effects/opacity/effect.json" || file == "effects/tint/effect.json",
              let passes = object["passes"] as? [[String: Any]], passes.count == 1,
              let slots = (passes[0]["textures"] ?? [Any]()) as? [Any] else { return (false, nil) }
        if slots.isEmpty { return (true, nil) }
        guard slots.count == 2, slots[0] is NSNull, let path = slots[1] as? String,
              let folder = generatedFolder(path, prefix: "keira-mask-", file: "mask.png") else { return (false, nil) }
        return (true, folder)
    }

    var hasMask: Bool { paintedMask != nil || (originalMask != nil && !removeMask) }
}

extension EditorSceneLayout.Layer {
    var projectAssets: [EditorSceneAsset] {
        [particles.replacement ?? asset].compactMap { $0 } + effects.stack.compactMap(\.paintedMask)
    }

    fileprivate var imageFolder: String? {
        guard let imageModel else { return nil }
        return generatedFolder(imageModel, prefix: "keira-image-", file: "model.json")
    }

    var canPaintMask: Bool {
        kind == "image" && (asset != nil || imageModel == "models/base.json" || imageFolder != nil)
    }
}

extension EditorSceneCopy {
    func maskSource(for layer: EditorSceneLayout.Layer, effect: EditorSceneEffects.Effect) throws
        -> (photo: Data, mask: Data?) {
        let failure = EditorFailure("The layer image or mask could not be opened.")
        guard layer.canPaintMask, effect.canPaintMask else { throw failure }

        func read(_ folder: URL, _ name: String) throws -> Data {
            let parent = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
            guard parent >= 0 else { throw failure }
            defer { close(parent) }
            let fd = openat(parent, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
            return try EditorMedia.readFileAndClose(fd, limit: EditorProject.maxMedia)
        }

        var png: Data?
        if let mask = effect.paintedMask {
            png = try read(mask.directory, "mask.png")
        } else if let folder = effect.originalMask, !effect.removeMask {
            png = try read(directory.appendingPathComponent(folder), "mask.png")
        }

        if let folder = layer.asset?.directory ?? layer.imageFolder.map({ directory.appendingPathComponent($0) }) {
            if let bytes = try? read(folder, "image.png") { return (bytes, png) }
            return (try read(folder, "image.jpg"), png)
        }
        guard let package = source.scenePackageURL else { throw failure }
        let extractor = ScenePackageExtractor()
        let entries = try extractor.entries(in: package)
        for name in ["materials/base.png", "materials/base.jpg"] {
            guard let entry = entries.first(where: { $0.path == name }),
                  entry.length <= EditorProject.maxMedia,
                  let data = try extractor.data(forEntryNamed: name, in: package),
                  data.count <= EditorProject.maxMedia else { continue }
            return (data, png)
        }
        throw failure
    }
}

struct EditorSceneMaskControls: View {
    let state: PackedSceneSession
    let layer: EditorSceneLayout.Layer
    let index: Int
    let effect: EditorSceneEffects.Effect
    @State private var brush: EditorPaintedMask?
    @State private var preparing = false

    var body: some View {
        HStack {
            Button(effect.hasMask ? "Edit Mask…" : "Paint Mask…", systemImage: "paintbrush", action: open)
                .disabled(preparing)
            if preparing { ProgressView().controlSize(.small) }
            if effect.hasMask {
                Button("Remove Mask", systemImage: "trash") {
                    do { try apply(nil) } catch { state.editor?.present(error) }
                }.labelStyle(.iconOnly).help("Remove Mask")
            }
        }
        .sheet(item: $brush) { mask in
            EditorPaintMaskSheet(mask: mask, title: "\(effect.title) Mask") {
                try apply(EditorSceneAsset(mask: mask.png()))
            }
        }
    }

    private func open() {
        guard !preparing else { return }
        preparing = true
        Task {
            defer { preparing = false }
            do {
                let bytes = try await Task.detached(priority: .userInitiated) { [copy = state.copy, layer, effect] in
                    try copy.maskSource(for: layer, effect: effect)
                }.value
                guard state.selected == layer, !state.selectionLocked else { return }
                brush = try EditorPaintedMask(photo: bytes.photo, mask: bytes.mask)
            } catch { state.editor?.present(error) }
        }
    }

    private func apply(_ asset: EditorSceneAsset?) throws {
        guard !state.selectionLocked, state.editor?.busy == false,
              var next = state.selected, next.id == layer.id, next.effects.stack.indices.contains(index),
              next.effects.stack[index] == effect else { throw EditorFailure("Select the effect again to edit its mask.") }
        next.effects.stack[index].paintedMask = asset
        next.effects.stack[index].removeMask = asset == nil && effect.originalMask != nil
        try EditorSceneAsset.validate(state.layers.flatMap { ($0.id == next.id ? next : $0).projectAssets })
        state.change(next)
    }
}
