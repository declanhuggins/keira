import Foundation

/// A projection of the fields we can edit, indexed by object position rather
/// than an optional/non-unique name. Only changed values are written back.
struct EditorSceneLayout: Sendable {
    private typealias Object = [String: Any]
    struct Layer: Identifiable, Equatable, Sendable {
        var id: Int
        var name: String
        let sourceIndex: Int?
        var objectID: Int?
        let parentID: Int?
        let kind: String
        let dimensions: CGSize?
        let linkedFields: [String]
        var manualFields = Set<String>()
        let angleUnit: Double
        var rotation: Double?
        var pointSize: Double?
        var brightness: Double?
        var effects: EditorSceneEffects
        var textStyle: EditorSceneTextStyle
        var audio: EditorSceneAudio
        var particles: EditorSceneParticles
        var animation: EditorSceneAnimation
        var asset: EditorSceneAsset?
        let child: Bool
        var origin: CGPoint?
        var scale: CGPoint?
        var visible: Bool?
        var alpha: Double?
        var text: String?

        var scaledSize: CGSize? {
            guard let dimensions, let scale else { return nil }
            let w = abs(dimensions.width * scale.x), h = abs(dimensions.height * scale.y)
            guard (0.01...16_777_216).contains(w), (0.01...16_777_216).contains(h) else { return nil }
            return CGSize(width: w, height: h)
        }

        func contains(_ point: CGPoint) -> Bool {
            guard !child, visible != false, alpha != 0, let origin, let scaledSize else { return false }
            let offset = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
                .applying(CGAffineTransform(rotationAngle: -(rotation ?? 0) * .pi / 180))
            return abs(offset.x) <= scaledSize.width / 2 && abs(offset.y) <= scaledSize.height / 2
        }

        mutating func move(by delta: CGSize, on canvas: CGSize, projection: CGSize) {
            guard let origin, canvas.width > 0, canvas.height > 0 else { return }
            self.origin = CGPoint(x: origin.x + delta.width * projection.width / canvas.width,
                                  y: origin.y - delta.height * projection.height / canvas.height)
        }
    }
    let size: CGSize
    let layers: [Layer]
    let angleUnit: Double
    private let hdrBrightness: Bool
    private static let invalid = EditorFailure("This scene needs a 2D canvas and editable layers.")

    private static func value(_ raw: Any?) -> Any? {
        if let field = raw as? Object { return field["value"] }
        return raw
    }

    private static func number(_ raw: Any?) -> Double? {
        let v = value(raw)
        let n = (v as? Double) ?? (v as? String).flatMap(Double.init)
        guard let n, n.isFinite else { return nil }
        return n
    }

    private static func vector(_ raw: Any?) -> [Double]? {
        let v = value(raw)
        let parts: [Any]
        if let string = v as? String, string.utf8.count <= 256 {
            parts = string.split(whereSeparator: \.isWhitespace).map(String.init)
        } else if let array = v as? [Any] { parts = array }
        else { return nil }
        guard (2...4).contains(parts.count) else { return nil }
        let numbers = parts.compactMap(number)
        return numbers.count == parts.count ? numbers : nil
    }

    init(json: Data) throws {
        guard let object = try JSONSerialization.jsonObject(with: json) as? Object,
              let general = object["general"] as? Object,
              let camera = (general["orthogonalprojection"] ?? general["orthographicprojection"]) as? Object,
              let w = Self.number(camera["width"]), let h = Self.number(camera["height"]),
              (1...65536).contains(w), (1...65536).contains(h),
              let objects = object["objects"] as? [Object], (1...2048).contains(objects.count) else { throw Self.invalid }
        size = CGSize(width: w, height: h)
        let cameraData = object["camera"] as? Object
        let unit = cameraData?["eye"] != nil && cameraData?["up"] != nil ? Double.pi / 180 : 1
        angleUnit = unit
        let hdrBrightness = Self.number(general["hdr"]) != 0
        self.hdrBrightness = hdrBrightness
        layers = objects.enumerated().map { index, layer in
            let child = (Self.number(layer["parent"]) ?? -1) >= 0
            var point: CGPoint?
            if let values = Self.vector(layer["origin"]) {
                point = CGPoint(x: values[0], y: values[1])
            } else if layer["origin"] == nil {
                point = child ? .zero : CGPoint(x: w / 2, y: h / 2)
            }
            let scale = layer["scale"] == nil ? CGPoint(x: 1, y: 1)
                : Self.vector(layer["scale"]).map { CGPoint(x: $0[0], y: $0[1]) }
            let kind = ["image", "text", "particle", "model", "sound", "light"].first {
                layer[$0] != nil && !(layer[$0] is NSNull)
            }
            let name = (layer["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let visible = layer["visible"] == nil ? true : Self.number(layer["visible"]).map { $0 != 0 }
            let alpha = layer["alpha"] == nil ? 1 : Self.number(layer["alpha"])
            let text = Self.value(layer["text"]) as? String
            let audio = kind == "sound"
            let alignment = layer["alignment"] as? String ?? "center"
            let dimensions = kind == "image" && alignment == "center"
                ? Self.vector(layer["size"]).map { CGSize(width: $0[0], height: $0[1]) } : nil
            let linked = ["origin", "scale", "angles", "visible", "alpha", "brightness", "text", "pointsize"].filter { field in
                guard let wrapper = layer[field] as? Object, wrapper["value"] != nil else { return false }
                return wrapper["user"] != nil || wrapper["script"] != nil
            }
            let angles = Self.vector(layer["angles"])
            let angle = angles.flatMap { $0.count >= 3 ? $0[2] : nil }
            let angleUnit = abs(angle ?? 0) > 2 * .pi + 0.0001 ? 1 : unit
            let rotation = layer["angles"] == nil ? 0 : angle.map { $0 / angleUnit }
            let pointSize = layer["pointsize"] == nil ? 32 : Self.number(layer["pointsize"])
            let hasGain = hdrBrightness || (kind != "text" && kind != "image")
            let brightness = hasGain ? (layer["brightness"] == nil ? 1 : Self.number(layer["brightness"])) : nil
            return Layer(id: index, name: name.isEmpty ? "\(kind?.capitalized ?? "Layer") \(index + 1)" : String(name.prefix(128)),
                         sourceIndex: index, objectID: Self.number(layer["id"]).flatMap(Int.init(exactly:)),
                         parentID: child ? Self.number(layer["parent"]).flatMap(Int.init(exactly:)) : nil,
                         kind: kind ?? "layer", dimensions: dimensions, linkedFields: linked, angleUnit: angleUnit, rotation: audio ? nil : rotation,
                         pointSize: kind == "text" ? pointSize : nil, brightness: audio ? nil : brightness,
                         effects: EditorSceneEffects(object: layer),
                         textStyle: EditorSceneTextStyle(object: layer),
                         audio: EditorSceneAudio(object: layer), particles: EditorSceneParticles(object: layer),
                         animation: EditorSceneAnimation(object: layer),
                         child: child, origin: audio ? nil : point, scale: audio ? nil : scale,
                         visible: visible, alpha: audio ? nil : alpha,
                         text: (text?.utf8.count ?? 0) <= 4096 ? text : nil)
        }
    }

    func newLayer(id: Int, objectID: Int, asset: EditorSceneAsset? = nil) -> Layer {
        let raw = asset?.object ?? [:]
        return Layer(id: id, name: asset?.name ?? "Text", sourceIndex: nil, objectID: objectID,
                     parentID: nil, kind: asset == nil ? "text" : "image", dimensions: asset?.size, linkedFields: [], angleUnit: angleUnit,
                     rotation: 0, pointSize: asset == nil ? min(256, max(16, size.height / 12)) : nil,
                     brightness: hdrBrightness ? 1 : nil, effects: EditorSceneEffects(object: raw),
                     textStyle: EditorSceneTextStyle(object: raw),
                     audio: EditorSceneAudio(object: raw), particles: EditorSceneParticles(object: raw),
                     animation: EditorSceneAnimation(object: raw), asset: asset, child: false,
                     origin: CGPoint(x: size.width / 2, y: size.height / 2), scale: CGPoint(x: 1, y: 1),
                     visible: true, alpha: 1, text: asset == nil ? "Text" : nil)
    }

    func applying(_ edits: [Layer], to json: Data, soloID: Int? = nil, freezeParallax: Bool = false) throws -> Data {
        guard (1...2048).contains(edits.count), Set(edits.map(\.id)).count == edits.count,
              var object = try JSONSerialization.jsonObject(with: json) as? Object,
              let objects = object["objects"] as? [Object], objects.count == layers.count else { throw Self.invalid }
        var output: [Object] = []
        // One large source layer can be duplicated many times in memory through
        // copy-on-write. Bound the expanded payload before serializing the tree.
        var budget = 16_777_216
        for after in edits {
            if let index = after.sourceIndex, !layers.indices.contains(index) { throw Self.invalid }
            let before = after.sourceIndex.map { layers[$0] }
            var raw = after.sourceIndex.map { objects[$0] } ?? after.asset?.object ?? [:]
            if before == after { output.append(raw); continue }
            for field in after.linkedFields where after.manualFields.contains(field) {
                guard var wrapper = raw[field] as? Object, let value = wrapper["value"] else { continue }
                for key in ["user", "condition", "script"] { wrapper.removeValue(forKey: key) }
                raw[field] = wrapper.count == 1 ? value : wrapper
            }
            if before?.objectID != after.objectID { raw["id"] = after.objectID }
            if before?.name != after.name {
                guard after.name.utf8.count <= 512 else { throw EditorFailure("Shorten the layer name.") }
                raw["name"] = after.name
            }
            func set(_ key: String, _ value: Any) {
                if var wrapper = raw[key] as? Object {
                    wrapper["value"] = value
                    raw[key] = wrapper
                } else { raw[key] = value }
            }
            func setVector(_ key: String, _ p: CGPoint, z: Double) throws {
                guard abs(p.x) <= 16_777_216, abs(p.y) <= 16_777_216 else { throw Self.invalid }
                var vector = Self.vector(raw[key]) ?? [0, 0, z]
                vector[0] = p.x
                vector[1] = p.y
                if Self.value(raw[key]) is [Any] { set(key, vector) }
                else { set(key, vector.map { String($0) }.joined(separator: " ")) }
            }
            if before?.origin != after.origin, let p = after.origin {
                try setVector("origin", p, z: 0)
            }
            if before?.scale != after.scale, let scale = after.scale {
                try setVector("scale", scale, z: 1)
            }
            if before?.visible != after.visible, let visible = after.visible { set("visible", visible) }
            if before?.alpha != after.alpha, let alpha = after.alpha {
                guard (0...1).contains(alpha) else { throw Self.invalid }
                set("alpha", alpha)
            }
            if before?.text != after.text, let text = after.text {
                guard text.utf8.count <= 4096 else { throw EditorFailure("Shorten the text to 4096 bytes.") }
                set("text", text)
            }
            if before?.rotation != after.rotation, let rotation = after.rotation {
                guard abs(rotation) <= 360_000 else { throw Self.invalid }
                var angles = Self.vector(raw["angles"]) ?? [0, 0, 0]
                guard angles.count >= 3 else { throw Self.invalid }
                let degrees = after.angleUnit == 1 ? rotation : rotation.truncatingRemainder(dividingBy: 360)
                angles[2] = degrees * after.angleUnit
                if Self.value(raw["angles"]) is [Any] { set("angles", angles) }
                else { set("angles", angles.map { String($0) }.joined(separator: " ")) }
            }
            if before?.pointSize != after.pointSize, let value = after.pointSize {
                guard (1...512).contains(value) else { throw Self.invalid }
                set("pointsize", value)
            }
            if before?.brightness != after.brightness, let value = after.brightness {
                guard (0...10).contains(value) else { throw Self.invalid }
                set("brightness", value)
            }
            if before?.effects != after.effects { try after.effects.apply(to: &raw) }
            if after.kind == "text", before?.textStyle != after.textStyle { try after.textStyle.apply(to: &raw) }
            if after.kind == "sound", before?.audio != after.audio { try after.audio.apply(to: &raw) }
            if after.kind == "particle", before?.particles != after.particles { try after.particles.apply(to: &raw) }
            if before?.animation != after.animation { try after.animation.apply(to: &raw) }
            budget -= try JSONSerialization.data(withJSONObject: raw, options: .withoutEscapingSlashes).count
            guard budget >= 0 else { throw Self.invalid }
            output.append(raw)
        }
        // Apply isolation last, even to unchanged or visibility-bound layers.
        // The parent links use authored object IDs, unlike the editor's IDs.
        if let soloID, let selected = edits.first(where: { $0.id == soloID }) {
            var parents: [Int: Layer] = [:]
            for layer in edits {
                if let id = layer.objectID, parents[id] == nil { parents[id] = layer }
            }
            var visible = Set([selected.id])
            var next = selected.parentID
            while let id = next, let parent = parents[id], visible.insert(parent.id).inserted {
                next = parent.parentID
            }
            for i in edits.indices { output[i]["visible"] = visible.contains(edits[i].id) }
        }
        // Even the neutral pointer can displace authored layers. Keep the
        // manipulation plane aligned with the authored coordinates in Edit.
        if freezeParallax {
            if var general = object["general"] as? Object {
                general["cameraparallax"] = false
                object["general"] = general
            }
            if var camera = object["camera"] as? Object, var parallax = camera["parallax"] as? Object {
                parallax["enabled"] = false
                camera["parallax"] = parallax
                object["camera"] = camera
            }
        }
        object["objects"] = output
        let result = try JSONSerialization.data(withJSONObject: object, options: .withoutEscapingSlashes)
        guard result.count <= 16_777_216 else { throw Self.invalid }
        return result
    }
}
