// SPDX-License-Identifier: MIT

import CoreImage
import CoreText
import ImageIO
import SceneInput

/// Shared decoded inputs survive property edits. All file access goes through SceneArchive.
final class SceneResources {
    private static let textureBudget = 384 * 1024 * 1024
    private let textureDivisor: Int
    private let maximumDimension: Int
    let archive: SceneArchive
    private var documents: [String: Object] = [:]
    private var textures: [String: Texture] = [:]
    var stockCaustics: (Texture, Texture)?
    private struct FontKey: Hashable {
        let name: String
        var characters: [UInt16]?
    }
    private var fonts: [FontKey: (face: CGFont, data: Data)] = [:]
    // Pinned readers account for every byte, even during rejected property edits.
    private var labelFonts: [String: SceneLabelFont] = [:]
    private var fontBytes = 0
    private var decodedBytes = 0
    private var remainingMipBytes: Int
    private var jsonBytes = 0
    private var meshes: [String: SceneMesh] = [:]
    private var vertexCount = 0
    private var interpreter: FragmentPass?
    private var imageMotion: ImageMotionPass?
    var fragmentCombinations: FragmentCombinations?
    let commandQueue: MTLCommandQueue?
    private(set) var surface: SurfaceRenderer?
    private let useSavedMaterials: Bool
    private let sceneScriptEnabled: Bool
    private var scriptInputs = [String: [ScriptMaterialInput]]()
    // Decoded materials survive a property edit. Only documents read by
    // this graph can contribute disabled bindings to this graph.
    private var cachedScriptCounts = [String: Int]()
    private var activeScriptCounts = [String: Int]()
    var materialScriptCount: Int { activeScriptCounts.values.reduce(0, +) }

    func surfaceRenderer() throws -> SurfaceRenderer {
        if let surface { return surface }
        let value = try SurfaceRenderer(queue: commandQueue)
        surface = value
        return value
    }

    // The dictionaries are copy-on-write. A rejected property edit must
    // not consume metadata, texture or script capacity in the live graph.
    func withStagedCaches<T>(_ build: () throws -> T) rethrows -> T {
        let assets = (documents, textures, fonts, meshes, stockCaustics)
        let quotas = (jsonBytes, decodedBytes, fontBytes, vertexCount, remainingMipBytes)
        let scripts = (cachedScriptCounts, activeScriptCounts, scriptInputs)
        activeScriptCounts.removeAll(keepingCapacity: true)
        do {
            return try build()
        } catch {
            (documents, textures, fonts, meshes, stockCaustics) = assets
            (jsonBytes, decodedBytes, fontBytes, vertexCount, remainingMipBytes) = quotas
            (cachedScriptCounts, activeScriptCounts, scriptInputs) = scripts
            throw error
        }
    }

    func motionRenderer() throws -> ImageMotionPass {
        if let imageMotion { return imageMotion }
        let renderer = try ImageMotionPass()
        imageMotion = renderer
        return renderer
    }

    func fragmentRenderer() throws -> FragmentPass {
        if let interpreter { return interpreter }
        let renderer = try FragmentPass()
        interpreter = renderer
        return renderer
    }

    init(_ archive: SceneArchive, useSavedMaterials: Bool = false, commandQueue: MTLCommandQueue? = nil,
         maximumDimension: Int = 16_384, sceneScriptEnabled: Bool = false) {
        self.maximumDimension = maximumDimension
        self.commandQueue = commandQueue
        self.archive = archive
        self.useSavedMaterials = useSavedMaterials
        self.sceneScriptEnabled = sceneScriptEnabled
        textureDivisor = archive.suggestedTextureDivisor(for: Self.textureBudget)
        // Share the regular decoded budget only when the package's
        // preflight still selects full resolution with room for mips.
        let reserve = 32 * 1024 * 1024
        remainingMipBytes = textureDivisor == 1 && archive.canReserveMipBytes(reserve, within: Self.textureBudget)
            ? reserve : 0
    }

    func font(_ name: String, pointSize: Double, text: String?) throws -> (face: CTFont, data: Data?) {
        guard name.contains("/") || name.contains("\\") else {
            let prefix = "systemfont_"
            if name.lowercased().hasPrefix(prefix) {
                // The editor serializes an alias rather than a PostScript
                // name. These labels use the same units as packaged fonts.
                let alias = String(name.dropFirst(prefix.count))
                let family: String
                let substitute: String
                switch alias.lowercased() {
                case "consolas": (family, substitute) = ("Consolas", "Menlo")
                case "comicsans": (family, substitute) = ("Comic Sans MS", "Chalkboard SE")
                // Calendar digits in the editor sit on a common baseline.
                // Charter's lining figures preserve that shape and advance.
                case "cambria": (family, substitute) = ("Cambria", "Charter-Roman")
                case "arial": (family, substitute) = ("Arial", "Helvetica")
                case "segoeui": (family, substitute) = ("Segoe UI", "Arial")
                default: (family, substitute) = (alias, "Helvetica")
                }
                let size = SceneGlyphLine.emSize(points: pointSize)
                let requested = CTFontCreateWithName(family as CFString, size, nil)
                let actual = CTFontCopyFamilyName(requested) as String
                let matched = actual.caseInsensitiveCompare(family) == .orderedSame ||
                    (CTFontCopyPostScriptName(requested) as String).caseInsensitiveCompare(family) == .orderedSame
                if matched { return (requested, nil) }
                // A Consolas cell advances 1126/2048 em. Menlo's 1233-unit
                // cell otherwise enlarges both clocks and fixed-width tables.
                let fallbackSize = substitute == "Menlo" ? size * 1126 / 1233 : size
                return (CTFontCreateWithName(substitute as CFString, fallbackSize, nil), nil)
            }
            return (CTFontCreateWithName(name as CFString, pointSize, nil), nil)
        }
        let em = SceneGlyphLine.emSize(points: pointSize)
        var key = FontKey(name: name)
        if let cached = fonts[key] {
            return (CTFontCreateWithGraphicsFont(cached.face, em, nil, nil), cached.data)
        }
        let remaining = 16 * 1024 * 1024 - fontBytes
        let bytes: Data
        let source: SceneArchive.DrawingFont
        if let pinned = labelFonts[name] {
            source = .label(pinned)
        } else {
            do {
                source = try archive.drawingFont(at: name)
            } catch SceneInputError.missing where archive.generateNoiseFields {
                guard let local = SceneLocalType.face(name, size: em) else {
                    throw SceneInputError.missing(name)
                }
                return (local, nil)
            }
        }
        switch source {
        case .bytes(let data):
            bytes = data
        case .label(let candidate):
            guard let text else { throw SceneInputError.unsupported("dynamic text with oversized font") }
            key.characters = try SceneLabelFont.characters(in: text)
            if let cached = fonts[key] {
                return (CTFontCreateWithGraphicsFont(cached.face, em, nil, nil), cached.data)
            }
            guard fonts.count < 32, labelFonts[name] != nil || labelFonts.count < 32 else {
                throw SceneDrawingError.budget("scene fonts")
            }
            // Different paths to a single entry share one read allowance.
            let reader = try labelFonts.values.first { try $0.sharesSource(with: candidate) } ?? candidate
            labelFonts[name] = reader
            bytes = try reader.subset(for: text, maximumSize: remaining)
        }
        guard fonts.count < 32, bytes.count <= remaining else { throw SceneDrawingError.budget("scene fonts") }
        guard let provider = CGDataProvider(data: bytes as CFData), let face = CGFont(provider) else {
            throw SceneDrawingError.invalid("scene font")
        }
        let font = CTFontCreateWithGraphicsFont(face, em, nil, nil)
        if let characters = key.characters {
            var glyphs = [CGGlyph](repeating: 0, count: characters.count)
            guard CTFontGetGlyphsForCharacters(font, characters, &glyphs, characters.count), !glyphs.contains(0) else {
                throw SceneDrawingError.invalid("scene font coverage")
            }
        }
        fonts[key] = (face, bytes)
        fontBytes += bytes.count
        return (font, bytes)
    }

    /// Only the pinned label reader can extend a private subset. Requests
    /// share the original read, glyph, face-count and decoded-byte limits.
    func labelExpansion(for name: String, pointSize: Double, initial: String) throws -> SceneCaption.ExpandFont? {
        guard labelFonts[name] != nil else { return nil }
        var coverage = Set(try SceneLabelFont.characters(in: initial))
        return { [self] value in
            let characters = try SceneLabelFont.characters(in: value)
            guard !coverage.isSuperset(of: characters) else { return nil }
            let combined = coverage.union(characters)
            let text = String(decoding: combined.sorted(), as: UTF16.self)
            let next = try font(name, pointSize: pointSize, text: text)
            coverage = combined
            return next
        }
    }

    func json(_ path: String) throws -> Object {
        if let cached = documents[path] {
            if let count = cachedScriptCounts[path] { activeScriptCounts[path] = count }
            return cached
        }
        let data = try archive.data(at: path)
        guard jsonBytes + data.count <= 4_194_304 else { throw SceneDrawingError.budget("asset metadata") }
        var disabled = 0
        let material = path.lowercased().hasPrefix("materials/")
        let fallback: (() -> Void)? = (useSavedMaterials || sceneScriptEnabled) && material ? { disabled += 1 } : nil
        // Some materials and effect definitions comment out whole fields. Only
        // strip standalone comment lines, never a URL or inline script text.
        let input: Data
        let definition = path.lowercased().hasPrefix("effects/") && path.lowercased().hasSuffix("/effect.json")
        if material || definition, data.count <= 1_048_576, data.range(of: Data("//".utf8)) != nil {
            var normalized = Data()
            for line in data.split(separator: 10, omittingEmptySubsequences: false) {
                if !line.drop(while: { $0 == 32 || $0 == 9 }).starts(with: [47, 47]) {
                    normalized.append(contentsOf: line)
                }
                normalized.append(10)
            }
            input = normalized.dropLast()
        } else { input = data }
        let object = try document(input, limit: 1_048_576, onDisabledScript: fallback)
        if disabled > 0 {
            guard cachedScriptCounts.values.reduce(0, +) + disabled <= 64 else {
                throw SceneDrawingError.budget("material scripts")
            }
            if sceneScriptEnabled { scriptInputs[path] = try ScriptMaterialInput.inputs(input, path: path) }
            cachedScriptCounts[path] = disabled
            activeScriptCounts[path] = disabled
        }
        documents[path] = object
        jsonBytes += data.count
        return object
    }

    /// RG88 displacement maps store two independent coordinates. Converting
    /// gray + alpha through premultiplied color destroys X where Y approaches zero.
    func vectorMap(_ path: String) throws -> Texture {
        let source = try image(path)
        if let field = source.vectorField { return Texture(vector: field) }
        guard source.texFormat == 8, !source.isAnimated,
              let base = (source.decodedStill ?? source.first).cgImage,
              base.bitsPerComponent == 8, base.bitsPerPixel == 16,
              base.bytesPerRow == 2 * base.width,
              base.height <= (Self.textureBudget - decodedBytes) / base.bytesPerRow,
              let bytes = base.dataProvider?.data,
              CFDataGetLength(bytes) == base.bytesPerRow * base.height else { return source }
        let field = CIImage(bitmapData: bytes as Data, bytesPerRow: base.bytesPerRow,
                            size: CGSize(width: base.width, height: base.height),
                            format: .RG8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        decodedBytes += CFDataGetLength(bytes)
        textures[path]?.vectorField = field
        return Texture(vector: field)
    }

    func image(_ path: String) throws -> Texture {
        try image(path, allowAuthoredMip: false)
    }

    private func image(_ path: String, allowAuthoredMip: Bool) throws -> Texture {
        if let existing = textures[path] { return existing }
        var remaining = Self.textureBudget - decodedBytes
        let texture: Texture
        func checkMovieCount() throws {
            guard textures.values.lazy.filter(\.isVideo).prefix(8).count < 8 else {
                throw SceneDrawingError.budget("active movie decoders")
            }
        }
        switch try archive.visual(at: path, decodedByteLimit: remaining, preferredDivisor: textureDivisor,
                                  maximumDimension: maximumDimension,
                                  additionalMipLimit: allowAuthoredMip ? remainingMipBytes : 0) {
        case let .texture(frames):
            texture = try Texture(decoded: frames, remaining: &remaining)
            if let mip = frames.halfSizeImage { remainingMipBytes -= mip.bytesPerRow * mip.height }
        case let .video(bytes):
            // Even a tiny encoded movie reserves a codec session and its own
            // decode buffers in addition to the visible pixel memory budget.
            try checkMovieCount()
            texture = Texture(video: try SceneVideo(data: bytes, remaining: &remaining))
        case let .streamedVideo(slice):
            try checkMovieCount()
            texture = Texture(video: try SceneVideo(slice: slice, remaining: &remaining))
        }
        decodedBytes = Self.textureBudget - remaining
        textures[path] = texture
        return texture
    }

    func model(_ raw: Any, object: Object, bindings: Bindings) throws -> (SceneMesh, Material) {
        let spec: Object
        if let path = raw as? String {
            spec = try path.lowercased().hasSuffix(".json") ? json(path) : ["mesh": path]
        } else if let descriptor = raw as? Object {
            spec = descriptor
        } else {
            throw SceneDrawingError.invalid("model descriptor")
        }
        try spec.rejectActive(["bones", "animations", "animationlayers", "puppet", "skin"])
        let mesh: SceneMesh
        if let path = spec["mesh"] as? String ?? spec["file"] as? String {
            if let existing = meshes[path] {
                mesh = existing
            } else {
                guard path.lowercased().hasSuffix(".obj") else {
                    throw SceneDrawingError.unsupported("model format \(path.prefix(80))")
                }
                mesh = try SceneMesh(obj: archive.data(at: path))
                guard mesh.vertices.count <= 600_000 - vertexCount else {
                    throw SceneDrawingError.budget("model vertices")
                }
                vertexCount += mesh.vertices.count
                meshes[path] = mesh
            }
        } else {
            mesh = try SceneMesh(inline: spec["mesh"] as? Object ?? spec)
        }
        var surface: Material
        if let name = object["material"] as? String ?? spec["material"] as? String {
            surface = try material(name, bindings: bindings)
        } else if let name = spec["texture"] as? String {
            surface = try Material(texture: image(name))
        } else {
            let white = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1))
            surface = Material(texture: Texture(white))
        }
        surface.lighting = try bindings.scalar(object, "lighting", surface.unlit ? 0 : 1) != 0
        return (mesh, surface)
    }

    func validateMaterialScripts(_ bindings: Bindings) throws {
        guard useSavedMaterials || materialScriptCount == bindings.materialScriptCount else {
            throw SceneDrawingError.unsupported("SceneScript material binding")
        }
    }

    func material(_ path: String, bindings: Bindings, instance: Object? = nil, imageLayer: Bool = false,
                  allowAuthoredMip: Bool = false) throws -> Material {
        guard path.lowercased().hasSuffix(".json") else {
            return Material(texture: try image(path, allowAuthoredMip: allowAuthoredMip))
        }
        let model = try json(path)
        try model.rejectActive(["puppet", "mesh", "puppetwarp", "bones", "animationlayers"])
        let material: Object
        if let reference = model["material"] as? String {
            material = try json(reference)
        } else {
            material = model
        }
        var passes = try material.objects("passes", limit: 8)
        guard let pass = passes.first else { throw SceneDrawingError.invalid("empty material") }
        let shader = try pass.text("shader", default: "genericimage2").lowercased()
        var tracks = [String: Track]()
        if imageLayer, let inputs = scriptInputs[model["material"] as? String ?? path] {
            var values = pass["constantshadervalues"] as? Object ?? [:]
            for input in inputs {
                guard let track = try bindings.materialTrack(input) else { continue }
                tracks[input.key.field] = track
                values[input.name] = track
            }
            passes[0]["constantshadervalues"] = values
        }
        if let fixed = try FragmentImageMaterial.resolve(shader, passes: passes, resources: self, bindings: bindings) {
            return fixed
        }
        if shader == "particle", passes.count == 1,
           try MeshProgram.pair(shader, resources: self) == MoteProgram.digest {
            return try MoteProgram.material(pass, resources: self, bindings: bindings)
        }
        let litShaders = ["generic", "generic2", "genericmodel", "genericmodel2", "model", "standard", "pbr", "lit"]
        let solid = shader == "flat" && model["solidlayer"] as? Bool == true
        if ["composelayer", "passthrough"].contains(shader),
           let names = pass["textures"] as? [String], names.count == 1,
           names[0].lowercased() == "_rt_fullframebuffer" {
            let pixel = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1))
            return Material(texture: Texture(pixel), readsCanvas: true)
        }
        guard solid || ["genericimage", "genericimage2", "genericimage3", "genericimage4", "image", "particle", "particles", "genericparticle", "unlit"]
            .contains(shader) || litShaders.contains(shader) else {
            if let fixed = try MeshProgram.resolve(shader, passes: passes, resources: self, bindings: bindings) {
                return fixed
            }
            let steps = try passes.map { try MaterialStep($0, resources: self, bindings: bindings) }
            let source = (pass["textures"] as? [Any])?.first as? String ?? ""
            let framebuffer = ["_rt_fullframebuffer", "_rt_framebuffer"].contains(source.lowercased())
            let base = try framebuffer || source.isEmpty
                ? Texture(CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1)))
                : image(source)
            var material = try Material(texture: base, blend: Blend(pass.text("blending", default: "normal")))
            material.programs = steps
            material.readsCanvas = framebuffer || source.isEmpty
            return material
        }
        var textures = pass["textures"] as? [Any] ?? []
        guard textures.count <= 16 else { throw SceneDrawingError.budget("material texture count") }
        let rawParameters = try shader == "genericparticle" ? MaterialStep.parameters(pass, bindings: bindings)
            : pass["constantshadervalues"] as? Object ?? [:]
        var parameters = Object()
        for (key, value) in rawParameters {
            let name = key.lowercased()
            guard parameters.updateValue(value, forKey: name) == nil else {
                throw SceneDrawingError.invalid("duplicate material uniform")
            }
        }
        let rawFlags = pass["combos"] as? Object ?? [:]
        var flags = Object()
        for (key, value) in rawFlags {
            guard flags.updateValue(value, forKey: key.uppercased()) == nil else {
                throw SceneDrawingError.invalid("duplicate material flag")
            }
        }
        if shader == "genericparticle" {
            let allowed = ["color", "tint", "alpha", "brightness", "overbright", "ui_editor_properties_overbright",
                           "refractamount", "ui_editor_properties_refract_amount"]
            guard parameters.keys.allSatisfy(allowed.contains), let path = textures.first as? String,
                  textures.count <= 2 else { throw SceneDrawingError.unsupported("particle material") }
            try flags.rejectActive(["COLORBLENDMODE", "BLENDMODE", "AUDIORESPONSIVE", "CUTOUT"])
            let gain = parameters["overbright"] == nil ? "ui_editor_properties_overbright" : "overbright"
            var result = try Material(texture: image(path), blend: Blend(pass.text("blending", default: "normal")),
                                      tint: bindings.vector(parameters, parameters["color"] == nil ? "tint" : "color", .white),
                                      alpha: bindings.scalar(parameters, "alpha", 1),
                                      brightness: bindings.scalar(parameters, "brightness", 1) * bindings.scalar(parameters, gain, 1))
            result.spriteScale = 0.5
            if try bindings.scalar(flags, "REFRACT") != 0 {
                let key = parameters["refractamount"] == nil ? "ui_editor_properties_refract_amount" : "refractamount"
                result.distortion = try bindings.scalar(parameters, key, 0.05).clamped(to: -16...16)
                if textures.count > 1, let normal = textures[1] as? String, !normal.isEmpty {
                    result.normals = try image(normal)
                }
            }
            result.programs = try passes.dropFirst().map { try MaterialStep($0, resources: self, bindings: bindings) }
            return result
        }
        if shader == "generic" {
            // The static model format orders its optional normal, light and
            // reflection inputs consecutively. Do not bind an absent normal
            // as a light map, or resolve a framebuffer token as a file.
            let allowed = ["normalmap", "lightmap", "reflection", "detailinalpha"]
            guard flags.keys.allSatisfy({ allowed.contains($0.lowercased()) }),
                  parameters.keys.allSatisfy({ ["metal", "rough", "light"].contains($0) }),
                  let paths = textures as? [String], let albedo = paths.first, !albedo.isEmpty else {
                throw SceneDrawingError.unsupported("generic model material")
            }
            var result = try Material(texture: image(albedo), blend: Blend(pass.text("blending", default: "normal")))
            var index = 1
            func nextMap() throws -> Texture {
                guard paths.indices.contains(index), !paths[index].isEmpty else {
                    throw SceneDrawingError.invalid("model map slot")
                }
                defer { index += 1 }
                return try image(paths[index])
            }
            if try bindings.scalar(flags, "NORMALMAP") != 0 { result.normals = try nextMap() }
            if try bindings.scalar(flags, "LIGHTMAP") != 0 { result.lightMap = try nextMap() }
            result.reflectivity = 0
            if try bindings.scalar(flags, "REFLECTION") != 0 {
                guard paths.indices.contains(index), paths[index].lowercased() == "_rt_reflection" else {
                    throw SceneDrawingError.unsupported("model reflection source")
                }
                result.reflectivity = 1
                index += 1
            }
            guard index == paths.count else { throw SceneDrawingError.unsupported("model texture layout") }
            result.detailInAlpha = try bindings.scalar(flags, "DETAILINALPHA") != 0
            result.roughness = try bindings.scalar(parameters, "rough", 0.7).clamped(to: 0.04...1)
            result.metalness = try bindings.scalar(parameters, "metal").clamped(to: 0...1)
            result.emission = try bindings.scalar(parameters, "light").clamped(to: 0...64)
            result.lighting = true
            result.programs = try passes.dropFirst().map { try MaterialStep($0, resources: self, bindings: bindings) }
            return result
        }
        let genericImage = ["genericimage2", "genericimage3", "genericimage4"].contains(shader)
        // Instanced images share a material. Their local texture slots are
        // also the fallback artwork when a system thumbnail is unavailable.
        // Never resolve a usertextures system name as an asset or URL.
        if genericImage, model["instanced"] as? Bool == true, let raw = instance?.present("textures") {
            guard let overrides = raw as? [Any] else { throw SceneDrawingError.invalid("instance textures") }
            guard overrides.count <= 16 else { throw SceneDrawingError.budget("material texture count") }
            for (index, slot) in overrides.enumerated() where !(slot is NSNull) {
                guard let name = slot as? String else { throw SceneDrawingError.invalid("instance texture") }
                guard !name.isEmpty else { continue }
                while textures.count <= index { textures.append(NSNull()) }
                textures[index] = name
            }
        }
        let uniforms = ["color", "alpha", "brightness", "roughness", "metalness", "metallic",
                        "emissivebrightness", "emissivecolor", "reflectivity", "speculartint"]
        if let key = parameters.keys.first(where: { !uniforms.contains($0) }) {
            throw SceneDrawingError.unsupported("material parameter \(key)")
        }
        try flags.rejectActive(["COLORBLENDMODE", "BLENDMODE", "AUDIORESPONSIVE"])
        let lighting = flags["LIGHTING"] != nil ? "LIGHTING" : "USELIGHTING"
        let lit = try bindings.scalar(flags, lighting, litShaders.contains(shader) ? 1 : 0) != 0
        let base: Texture
        if let name = textures.first as? String, !name.isEmpty {
            base = try image(name, allowAuthoredMip: allowAuthoredMip)
        } else if solid || litShaders.contains(shader) {
            base = Texture(CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1)))
        } else {
            throw SceneDrawingError.invalid("material texture")
        }
        let blend = try Blend(pass.text("blending", default: "normal"))
        var result = try Material(texture: base, blend: blend,
                                  tint: bindings.vector(parameters, "color", .white),
                                  alpha: bindings.scalar(parameters, "alpha", 1),
                                  brightness: bindings.scalar(parameters, "brightness", 1))
        result.tintTrack = tracks["color"]
        result.alphaTrack = tracks["alpha"]
        // The unversioned genericimage2 pass has brightness and alpha only.
        if let explicit = pass["shader"] as? String, explicit.lowercased() == "genericimage2", flags["VERSION"] == nil {
            result.usesLayerColor = false
        }
        result.lighting = lit
        // The original genericimage2 material has four light inputs and
        // different defaults. An omitted shader is also used by plain images.
        let fourLights = lit && shader == "genericimage2" && pass["shader"] != nil
        if genericImage && lit {
            if fourLights { result.imageLightModel = .fourLights }
            else if shader == "genericimage3" { result.imageLightModel = .inverseSquare }
            else { result.imageLightModel = .finite }
        }
        if genericImage { result.imageState = ImageMeshState(pass) }
        result.unlit = shader == "unlit"
        result.roughness = try bindings.scalar(parameters, "roughness", fourLights ? 0.5 : 0.7).clamped(to: 0.04...1)
        let metal = parameters["metalness"] == nil ? "metallic" : "metalness"
        result.metalness = try bindings.scalar(parameters, metal, fourLights ? 0.5 : 0).clamped(to: 0...1)
        if genericImage || parameters["reflectivity"] != nil || flags["REFLECTION"] != nil {
            let enabled = try bindings.scalar(flags, "REFLECTION", parameters["reflectivity"] == nil ? 0 : 1)
            // Some image exports enable the reflection variant on every
            // layer even when there is no reflection channel or material
            // strength. Only an actual packed map implies full reflectivity.
            let mapped = textures.indices.contains(2) && (textures[2] as? String)?.isEmpty == false
            let fallback = genericImage && !mapped ? 0.0 : 1.0
            result.reflectivity = try enabled == 0 ? 0 : bindings.scalar(parameters, "reflectivity", fallback).clamped(to: 0...64)
        }
        result.specularTint = try bindings.vector(parameters, "speculartint", .white)
        result.emissiveColor = try bindings.vector(parameters, "emissivecolor", .white)
        for (index, raw) in textures.enumerated().dropFirst() {
            if raw is NSNull || raw as? String == "" { continue }
            guard lit || genericImage, let path = raw as? String else { throw SceneDrawingError.unsupported("material texture") }
            switch index {
            case 1: result.normals = try image(path)
            case 2 where genericImage: result.mask = try image(path)
            case 2: result.emissive = try image(path)
            default: throw SceneDrawingError.unsupported("material texture slot \(index)")
            }
        }
        // Lit genericimage4 exports also store emission in the control
        // texture's alpha channel, without a separate emissive texture.
        let packedEmission = shader == "genericimage4" && lit && result.mask != nil
        let defaultEmission: Vector = result.emissive != nil || packedEmission ? .white : .zero
        let brightness = try bindings.track(parameters, "emissivebrightness", defaultEmission)
        if brightness.isConstant {
            result.emission = brightness.at(0).x.clamped(to: 0...64)
        } else {
            result.emissionTrack = brightness
        }
        result.programs = try passes.dropFirst().map { try MaterialStep($0, resources: self, bindings: bindings) }
        return result
    }
}

/// Account each image only once, regardless of how many frames share the same atlas.
/// The frame table stores rectangles, keeping only the current crop in the render graph.
struct Texture {
    private(set) var generatedNoise = false

    /// These lighting effects sample a very narrow band across the tile seam.
    /// Centre that band on a brighter, more varied part of the generated
    /// field. Leave authored maps and the phase of film grain untouched.
    var lightingField: CIImage {
        let image = first.opaqueField()
        guard generatedNoise else { return image }
        let shifted = image.transformed(by: CGAffineTransform(translationX: 8, y: 0))
        let wrap = shifted.transformed(by: CGAffineTransform(translationX: -image.extent.width, y: 0))
        return shifted.composited(over: wrap).cropped(to: image.extent)
    }

    let first: CIImage
    private(set) var wrapped: CIImage?
    private(set) var texFormat: Int?
    private(set) var normalizedArtwork = false
    private(set) var solidWhite = false
    // Keep the same pixels available before stretching a smaller mip to
    // authored coordinates. A lit plane samples them by normalized UV.
    private(set) var decodedStill: CIImage?
    private(set) var authoredHalf: CIImage?
    fileprivate var vectorField: CIImage?
    private(set) var repeatsAtEdges = false
    private(set) var nearestSampling = false
    private(set) var pageSize: CGSize?

    /// Compressed effect targets use the page pivot. The decoded artwork
    /// occupies its top left, so the cropped image's pivot moves right and
    /// down. Keep this local to the quad, independent of parallax and scale.
    func effectAnchor(_ pivot: CGPoint) -> CGPoint {
        let size = first.extent.size
        guard let pageSize, texFormat == 4 || texFormat == 6 || texFormat == 7,
              size.width > 0, size.height > 0,
              (0..<64).contains(pageSize.width - size.width),
              (0..<64).contains(pageSize.height - size.height) else { return pivot }
        return CGPoint(x: pivot.x * pageSize.width / size.width,
                       y: 1 - (1 - pivot.y) * pageSize.height / size.height)
    }
    struct Frame {
        let end: Double
        let source: CIImage
        let bounds: CGRect
        let orientation: CGImagePropertyOrientation
        let displaySize: CGSize

        var image: CIImage {
            if bounds == source.extent && orientation == .up && source.extent.size == displaySize { return source }
            // Clamp before the final crop so linear interpolation cannot sample a
            // neighboring frame when the atlas is enlarged to wallpaper dimensions.
            let crop = source.clamped(to: bounds).cropped(to: bounds)
                .transformed(by: CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))
                .oriented(orientation)
            return Texture.atLogicalSize(crop, displaySize)
        }
    }
    private(set) var frames: [Frame] = []
    private var video: SceneVideo?

    var isAnimated: Bool { frames.count > 1 || video != nil }
    var isVideo: Bool { video != nil }

    init(_ image: CIImage) { first = image }
    // Only the two-channel RG8 bitmap from vectorMap has this guarantee.
    fileprivate init(vector: CIImage) {
        first = vector
        normalizedArtwork = true
    }
    init(video: SceneVideo) {
        first = video.first
        self.video = video
    }

    init(decoded: SceneTextureFrames, remaining: inout Int) throws {
        generatedNoise = decoded.generatedNoise
        texFormat = decoded.texFormat
        repeatsAtEdges = decoded.repeatsAtEdges
        nearestSampling = decoded.nearestSampling
        let images = decoded.images, samples = decoded.frames
        guard let base = images.first, images.count <= 256, samples.count <= 4096 else {
            throw SceneDrawingError.budget("texture atlas")
        }
        // Raw TEX pixel decoders use DeviceRGB or DeviceGray. A
        // color-managed wide-gamut image or floating-point source must
        // still take the half-float upload path.
        if let space = base.colorSpace, base.bitsPerComponent == 8 {
            normalizedArtwork = space.name == CGColorSpace.sRGB || space == CGColorSpaceCreateDeviceRGB()
                || space == CGColorSpaceCreateDeviceGray()
        }
        for image in images {
            guard image.height > 0, image.bytesPerRow <= remaining / image.height else {
                throw SceneDrawingError.budget("decoded texture memory")
            }
            remaining -= image.bytesPerRow * image.height
        }
        guard !samples.isEmpty else {
            guard images.count == 1 else { throw SceneDrawingError.invalid("texture array") }
            // Tiny solid images often back generated audio meters. A
            // scrolling sampler cannot change a constant, opaque texture.
            if normalizedArtwork, base.width <= 16, base.height <= 16, base.bitsPerPixel == 32,
               base.bytesPerRow == base.width * 4, let bytes = base.dataProvider?.data,
               CFDataGetLength(bytes) == base.bytesPerRow * base.height, let pixels = CFDataGetBytePtr(bytes) {
                solidWhite = UnsafeBufferPointer(start: pixels, count: CFDataGetLength(bytes)).allSatisfy { $0 == 255 }
            }
            if let mip = decoded.halfSizeImage {
                guard mip.height > 0, mip.bytesPerRow <= remaining / mip.height else {
                    throw SceneDrawingError.budget("decoded mip memory")
                }
                remaining -= mip.bytesPerRow * mip.height
                authoredHalf = CIImage(cgImage: mip)
            }
            let size = decoded.logicalSize ?? CGSize(width: base.width, height: base.height)
            pageSize = decoded.pageSize
            if decoded.repeatsAtEdges, let padded = Self.extendingEdges(of: base, remaining: &remaining) {
                let transform = CGAffineTransform(scaleX: size.width / CGFloat(base.width),
                                                  y: size.height / CGFloat(base.height))
                let full = transform.isIdentity ? padded : padded.transformed(by: transform)
                wrapped = full
                first = full.cropped(to: CGRect(origin: .zero, size: size))
            } else {
                let pixels = CIImage(cgImage: base)
                if !nearestSampling, !repeatsAtEdges, pixels.extent.width < size.width, pixels.extent.height < size.height {
                    decodedStill = pixels
                }
                first = Self.atLogicalSize(pixels, size)
            }
            return
        }
        let atlas = images.map { CIImage(cgImage: $0) }
        var duration = 0.0
        var sequence: [Frame] = []
        for sample in samples {
            guard atlas.indices.contains(sample.imageIndex), sample.duration.isFinite, sample.duration > 0,
                  sample.rect.width > 0, sample.rect.height > 0, sample.displaySize == samples.first?.displaySize else {
                throw SceneDrawingError.invalid("texture animation frame")
            }
            let source = atlas[sample.imageIndex]
            // TEX uses a top-left pixel origin. CIImage's origin is at the bottom left.
            var bounds = sample.rect
            bounds.origin.y = source.extent.maxY - sample.rect.maxY
            guard source.extent.contains(bounds) else {
                throw SceneDrawingError.invalid("texture animation bounds")
            }
            duration += sample.duration
            guard duration.isFinite else { throw SceneDrawingError.invalid("texture animation duration") }
            sequence.append(Frame(end: duration, source: source, bounds: bounds,
                                  orientation: sample.orientation, displaySize: sample.displaySize))
        }
        guard let initial = sequence.first else { throw SceneDrawingError.invalid("texture animation") }
        first = initial.image
        frames = sequence
    }

    /// Keep the scene transform independent of which mip fit the decode
    /// budget. Core Image can combine this scale with the layer transform.
    private static func atLogicalSize(_ image: CIImage, _ size: CGSize) -> CIImage {
        let physical = image.extent.size
        guard physical != size else { return image }
        let transform = CGAffineTransform(scaleX: size.width / physical.width, y: size.height / physical.height)
        return image.clampedToExtent().transformed(by: transform).cropped(to: CGRect(origin: .zero, size: size))
    }

    /// Give linear sampling the texels just beyond each edge of a repeating
    /// image. A cropped view and the padded view share one allocation. Doing
    /// this at decode time avoids an additional tiling pass on every frame.
    private static func extendingEdges(of base: CGImage, remaining: inout Int) -> CIImage? {
        let width = base.width, height = base.height
        let stride = base.bytesPerRow, row = (width + 2) * 4
        let total = row * (height + 2)
        guard width > 0, height > 0, width <= 16_382, height <= 16_382,
              base.bitsPerComponent == 8, base.bitsPerPixel == 32, stride == width * 4,
              base.alphaInfo == .last, total - stride * height <= remaining,
              let space = base.colorSpace, let bytes = base.dataProvider?.data,
              CFDataGetLength(bytes) >= stride * height, let src = CFDataGetBytePtr(bytes)
        else { return nil }
        var expanded = Data(count: total)
        expanded.withUnsafeMutableBytes { buffer in
            guard let target = buffer.baseAddress else { return }
            for y in 0..<(height + 2) {
                let input = src.advanced(by: ((y + height - 1) % height) * stride)
                let output = target.advanced(by: y * row)
                output.copyMemory(from: input.advanced(by: stride - 4), byteCount: 4)
                output.advanced(by: 4).copyMemory(from: input, byteCount: stride)
                output.advanced(by: row - 4).copyMemory(from: input, byteCount: 4)
            }
        }
        guard let provider = CGDataProvider(data: expanded as CFData),
              let image = CGImage(width: width + 2, height: height + 2, bitsPerComponent: 8,
                                  bitsPerPixel: 32, bytesPerRow: row, space: space, bitmapInfo: base.bitmapInfo,
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        remaining -= total - stride * height
        return CIImage(cgImage: image).transformed(by: CGAffineTransform(translationX: -1, y: -1))
    }

    func frame(at time: Double) -> CIImage {
        if let video { return video.frame(at: time) }
        guard let duration = frames.last?.end else { return first }
        let position = time.truncatingRemainder(dividingBy: duration)
        var lo = 0
        var hi = frames.count - 1
        while lo < hi {
            let middle = (lo + hi) / 2
            if position < frames[middle].end { hi = middle } else { lo = middle + 1 }
        }
        return frames[lo].image
    }
}

struct Material {
    let texture: Texture
    var meshProgram: MeshProgram?
    var mote: MoteProgram?
    var blend: Blend = .normal
    var tint: Vector = .white
    var alpha = 1.0
    var tintTrack: Track?
    var alphaTrack: Track?
    func tint(at time: Double) -> Vector { tintTrack?.at(time) ?? tint }
    func alpha(at time: Double) -> Double { alphaTrack?.at(time).x ?? alpha }
    var brightness = 1.0
    var lighting = false
    var imageLightModel = MeshDraw.ImageLighting.off
    var imageLighting: Bool { imageLightModel != .off }
    var imageState: ImageMeshState?
    var unlit = false
    var roughness = 0.7
    var metalness = 0.0
    var emission = 0.0
    var reflectivity: Double?
    var mask: Texture?
    var specularTint: Vector = .white
    var emissiveColor: Vector = .white
    var emissionTrack: Track?
    var vertexRange: Range<Int>?
    var lightMap: Texture?
    var detailInAlpha = false
    var secondUV = false
    var normals: Texture?
    var emissive: Texture?
    var programs: [MaterialStep] = []
    var readsCanvas = false
    var usesLayerColor = true
    /// A zero amount still modulates particle artwork by the undisplaced scene.
    var distortion: Double?
    var spriteScale = 1.0
    var caption: SceneCaption?
    var captionPadding: CGSize = .zero

    var isStatic: Bool {
        tintTrack == nil && alphaTrack == nil &&
            meshProgram == nil && caption == nil && !texture.isAnimated && programs.allSatisfy(\.isStatic) &&
            mask?.isAnimated != true && emissionTrack?.isConstant != false &&
            normals?.isAnimated != true && emissive?.isAnimated != true && lightMap?.isAnimated != true
    }

    /// Rasterize once per change, using local fonts only. The layer transform is applied later.
    static func text(_ object: Object, bindings: Bindings, resources: SceneResources, hidden: Bool = false) throws -> Material {
        let content = try bindings.textTrack(object["text"])
        let pointSize = try bindings.scalar(object, "pointsize", 32)
        guard pointSize >= 1, pointSize <= 512 else { throw SceneDrawingError.invalid("point size") }
        let name = try object.text("font", default: "Helvetica")
        let font = try resources.font(name, pointSize: pointSize, text: content.initial)
        let expand = try content.isConstant ? nil
            : resources.labelExpansion(for: name, pointSize: pointSize, initial: content.initial)
        let horizontal = try object.text("horizontalalign", default: "center").lowercased()
        let vertical = try object.text("verticalalign", default: "center").lowercased()
        let limited = try bindings.scalar(object, "limitwidth") != 0
        let width = try bindings.track(object, "maxwidth", Vector(repeating: 500))
        let rows = try bindings.scalar(object, "limitrows") == 0
            ? nil : bindings.track(object, "maxrows", .white)
        let ellipsis = try rows != nil && bindings.scalar(object, "limituseellipsis") != 0
        let isSceneFont = name.contains("/") || name.lowercased().hasPrefix("systemfont_")
        let freeLabel = isSceneFont && vertical == "center" &&
            !limited && object["blockalign"] as? Bool != true &&
            object["opaquebackground"] as? Bool != true
        // Padding is a transparent border for the effect chain. It does not
        // affect advances, wrapping or the size of the glyphs themselves.
        let border = try bindings.vector(object, "padding", count: 2)
        guard (0...4096).contains(border.x), (0...4096).contains(border.y) else {
            throw SceneDrawingError.invalid("text padding")
        }
        let hasFilters = try !object.objects("effects", limit: 64).isEmpty
        let padding = hasFilters ? CGSize(width: ceil(border.x), height: ceil(border.y)) : .zero
        let clock = resources.archive.generateNoiseFields && font.data == nil ? SceneClockStyle(name: name, font: font.face) : nil
        let caption = try SceneCaption(content, font: font.face, labelAlignment: freeLabel ? horizontal : nil,
                                       fontData: font.data, pointSize: pointSize, deferred: hidden,
                                       maxWidth: limited ? width : nil, maxRows: rows,
                                       ellipsis: ellipsis, alignment: horizontal, padding: padding, expandFont: expand, clockStyle: clock)
        if hidden {
            // Large editor notes do not need a backing bitmap. A layer
            // reference still samples the real caption through image(),
            // which performs the same raster checks as a visible label.
            let empty = CIImage(color: .clear).cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1))
            var result = Material(texture: Texture(empty))
            result.caption = caption
            result.captionPadding = padding
            return result
        }
        var result = Material(texture: Texture(try caption.image()))
        result.captionPadding = padding
        if !content.isConstant || (limited && !width.isConstant) || rows?.isConstant == false {
            result.caption = caption
        }
        return result
    }
}

/// Reuse glyph bitmaps between ticks and refresh only the changed labels.
/// Each live caption owns one mutable bitmap in addition to its initial value.
final class SceneCaption {
    typealias ExpandFont = (String) throws -> (face: CTFont, data: Data?)?
    private let content: SceneTextTrack
    private var font: CTFont
    private let baseSize: Double
    private var currentSize: Double
    private let expandFont: ExpandFont?
    private let clockStyle: SceneClockStyle?
    private var last: (text: String, width: CGFloat?, rows: Int?, alignment: String, image: CIImage)?
    var currentImage: CIImage? { last?.image }
    private let maxWidth: Track?
    private let maxRows: Track?
    private let ellipsis: Bool
    private let alignment: String

    private let labelAlignment: String?
    private let padding: CGSize

    private var fontData: Data?
    private let cellSpacing: CGFloat?

    init(_ content: SceneTextTrack, font: CTFont, labelAlignment: String? = nil, fontData: Data? = nil, pointSize: Double? = nil,
         deferred: Bool = false, maxWidth: Track? = nil, maxRows: Track? = nil,
         ellipsis: Bool = false, alignment: String = "center", padding: CGSize = .zero,
         expandFont: ExpandFont? = nil, clockStyle: SceneClockStyle? = nil) throws {
        self.clockStyle = clockStyle
        self.expandFont = expandFont
        self.padding = padding
        self.maxWidth = maxWidth
        self.maxRows = maxRows
        self.ellipsis = ellipsis
        self.alignment = alignment
        self.fontData = fontData
        self.labelAlignment = labelAlignment
        self.content = content
        self.font = font
        baseSize = pointSize ?? CTFontGetSize(font)
        currentSize = baseSize
        cellSpacing = fontData != nil && labelAlignment == nil ? Self.monospaceCorrection(font) : nil
        if deferred {
            _ = try Self.lines(content.initial)
        } else {
            _ = try image()
        }
    }

    func image(at time: Double = 0, horizontal: String? = nil, pointSize: Double? = nil) throws -> CIImage {
        let size = pointSize ?? baseSize
        let value = content.value
        let width = maxWidth.map { CGFloat($0.at(time).x.clamped(to: 1...8192)) }
        let rows = maxRows.map { Int($0.at(time).x.clamped(to: 1...64)) }
        let alignment = horizontal ?? self.alignment
        if let last, currentSize == size, last.text == value, last.width == width, last.rows == rows,
           last.alignment == alignment { return last.image }
        if let next = try expandFont?(value) {
            font = next.face
            fontData = next.data
            currentSize = baseSize
        }
        if currentSize != size {
            guard (1...512).contains(size), currentSize > 0 else { throw SceneDrawingError.invalid("point size") }
            font = CTFontCreateCopyWithAttributes(font, CTFontGetSize(font) * size / currentSize, nil, nil)
            currentSize = size
            last = nil
        }
        let image = try render(value, widthLimit: width, rowLimit: rows, alignment: alignment)
        last = (value, width, rows, alignment, image)
        return image
    }

    private static func lines(_ value: String) throws -> [String] {
        guard value.utf8.count <= 4096 else { throw SceneDrawingError.budget("text length") }
        var lines = (value.isEmpty ? " " : value.replacingOccurrences(of: "\r\n", with: "\n"))
            .components(separatedBy: .newlines)
        // A terminal break ends the last row. Counting an extra, empty row
        // moves bottom-anchored logs up one line and can trigger an ellipsis.
        // Keep interior blank rows, including any additional final breaks.
        if lines.count > 1, lines.last == "" { lines.removeLast() }
        guard lines.count <= 64 else { throw SceneDrawingError.budget("text line count") }
        return lines
    }

    /// Packaged fixed-pitch captions use whole-pixel cells. Apply the
    /// spacing to Core Text before it wraps and aligns each row, keeping
    /// glyph sizes intact even across a long row of narrow columns.
    private static func monospaceCorrection(_ font: CTFont) -> CGFloat? {
        guard CTFontGetSymbolicTraits(font).contains(.traitMonoSpace) else { return nil }
        var zero: UniChar = 48, glyph: CGGlyph = 0
        guard CTFontGetGlyphsForCharacters(font, &zero, &glyph, 1), glyph != 0 else { return nil }
        var advance = CGSize.zero
        CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, &advance, 1)
        guard advance.width.isFinite, advance.width >= 1 else { return nil }
        return floor(advance.width + 0.0001) - advance.width
    }

    private func render(_ value: String, widthLimit: CGFloat?, rowLimit: Int?, alignment: String) throws -> CIImage {
        var runs = [CTLine]()
        var attributes: [NSAttributedString.Key: Any] = [
            .init(kCTFontAttributeName as String): font,
            .init(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)
        ]
        // Preserve the system's shaping and spacing for complex scripts.
        if let cellSpacing, value.utf16.allSatisfy({ (32...126).contains($0) || (160...255).contains($0) ||
                                                     $0 == 10 || $0 == 13 }) {
            attributes[.init(kCTKernAttributeName as String)] = cellSpacing
        }
        let lines = try Self.lines(value)
        var truncated = false
        paragraphs: for (index, text) in lines.enumerated() {
            let line = NSAttributedString(string: text.isEmpty ? " " : text, attributes: attributes)
            // Core Text returns UTF-16 boundaries. Never split a composed
            // character by indexing into its Swift string representation.
            let typesetter = CTTypesetterCreateWithAttributedString(line)
            var start = 0
            while start < line.length {
                guard runs.count < 64 else { throw SceneDrawingError.budget("text line count") }
                let length = widthLimit.map { CTTypesetterSuggestLineBreak(typesetter, start, $0) } ?? line.length
                guard length > 0 else { throw SceneDrawingError.invalid("text wrap") }
                let range = CFRange(location: start, length: length)
                var run = CTTypesetterCreateLine(typesetter, range)
                start += length
                // Manual breaks and soft wraps consume the same row budget.
                // Add the marker only if the author requested it and text is hidden.
                if runs.count + 1 == rowLimit && (start < line.length || index + 1 < lines.count) {
                    truncated = true
                    if ellipsis {
                        let fragment = line.attributedSubstring(from: NSRange(location: range.location, length: length))
                        let visible = fragment.string.trimmingCharacters(in: .whitespaces)
                        let marked = NSAttributedString(string: visible + "…", attributes: attributes)
                        run = CTLineCreateWithAttributedString(marked)
                        if let widthLimit, CTLineGetTypographicBounds(run, nil, nil, nil) > widthLimit {
                            let token = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
                            run = CTLineCreateTruncatedLine(run, widthLimit, .end, token) ?? token
                        }
                    }
                    runs.append(run)
                    break paragraphs
                }
                runs.append(run)
            }
        }
        let advance = ceil(CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font))
        let label = runs.count == 1 && !truncated ? labelAlignment.flatMap {
            SceneGlyphLine(runs[0], text: lines[0], font: font, alignment: $0)
        } : nil
        let measured = label?.size.width ?? ceil(runs.map { CTLineGetTypographicBounds($0, nil, nil, nil) }.max() ?? 0)
        let width = min(measured, ceil(widthLimit ?? measured))
        let height = label?.size.height ?? advance * Double(runs.count)
        let paddedWidth = width + 2 * padding.width, paddedHeight = height + 2 * padding.height
        guard width > 0, height > 0, paddedWidth <= 8192, paddedHeight <= 8192,
              paddedWidth * paddedHeight <= 4_194_304,
              let context = CGContext(data: nil, width: Int(width), height: Int(height), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw SceneDrawingError.budget("text raster size")
        }
        if let label {
            if clockStyle?.draw(lines[0], in: context) != true {
                label.draw(font: font, context: context, data: fontData)
            }
        } else {
            if attributes[.init(kCTKernAttributeName as String)] != nil { context.setShouldSmoothFonts(false) }
            for (i, line) in runs.enumerated() {
                let baseline = height - Double(i) * advance - CTFontGetAscent(font)
                let flush = alignment == "right" ? 1.0 : alignment == "center" ? 0.5 : 0
                let x = runs.count > 1 ? CTLineGetPenOffsetForFlush(line, flush, width) : 0
                context.textPosition = CGPoint(x: x, y: baseline)
                CTLineDraw(line, context)
            }
        }
        guard let result = context.makeImage() else { throw SceneDrawingError.invalid("text raster") }
        let image = CIImage(cgImage: result)
        guard padding != .zero else { return image }
        let bounds = CGRect(x: 0, y: 0, width: paddedWidth, height: paddedHeight)
        return image.transformed(by: CGAffineTransform(translationX: padding.width, y: padding.height))
            .composited(over: CIImage(color: .clear).cropped(to: bounds))
    }
}

enum Blend {
    case normal
    case filter(String)

    var isAdditive: Bool {
        if case .filter("CIAdditionCompositing") = self { return true }
        return false
    }

    init(_ mode: String) throws {
        switch mode.lowercased() {
        case "normal", "translucent", "alpha", "disabled", "opaque": self = .normal
        case "additive", "add": self = .filter("CIAdditionCompositing")
        case "multiply": self = .filter("CIMultiplyBlendMode")
        case "screen": self = .filter("CIScreenBlendMode")
        case "overlay": self = .filter("CIOverlayBlendMode")
        case "lighten": self = .filter("CILightenBlendMode")
        case "darken": self = .filter("CIDarkenBlendMode")
        case "difference": self = .filter("CIDifferenceBlendMode")
        case "colorburn": self = .filter("CIColorBurnBlendMode")
        case "colordodge": self = .filter("CIColorDodgeBlendMode")
        case "softlight": self = .filter("CISoftLightBlendMode")
        case "hardlight": self = .filter("CIHardLightBlendMode")
        case "hue": self = .filter("CIHueBlendMode")
        case "color": self = .filter("CIColorBlendMode")
        case "luminosity": self = .filter("CILuminosityBlendMode")
        case "saturation": self = .filter("CISaturationBlendMode")
        default: throw SceneDrawingError.unsupported("blend mode \(mode)")
        }
    }

    func composite(_ layer: CIImage, over background: CIImage) -> CIImage {
        switch self {
        case .normal: layer.composited(over: background)
        case let .filter(name): layer.applyingFilter(name, parameters: [kCIInputBackgroundImageKey: background])
        }
    }
}

extension CIImage {
    /// A fractional origin can snap to the integral clip when Core Image
    /// renders directly into a texture. Pad the sampler by one texel so the
    /// affine transform retains the subpixel position even at unit scale.
    /// Rotated sprites need transparent corners outside the transformed quad.
    func placed(by transform: CGAffineTransform, croppedTo bounds: CGRect) -> CIImage {
        let aligned = transform.b == 0 && transform.c == 0
        let fractional = transform.tx != transform.tx.rounded() || transform.ty != transform.ty.rounded()
        let unit = abs(transform.a) == 1 && abs(transform.d) == 1
        let clamp = aligned && (abs(transform.a) > 1 || abs(transform.d) > 1 || (unit && fractional))
        let source = clamp ? clampedToExtent().cropped(to: extent.insetBy(dx: -1, dy: -1)) : self
        var clip = bounds
        if clamp && unit {
            // Keep the padding outside the quad's covered pixel centers.
            var quad = extent.applying(transform)
            quad.origin = CGPoint(x: ceil(quad.minX - 0.5), y: ceil(quad.minY - 0.5))
            clip = clip.intersection(quad)
            guard !clip.isEmpty else { return .empty() }
        }
        return source.transformed(by: transform).cropped(to: clip)
    }

    func tint(_ color: Vector, alpha: Double) -> CIImage {
        guard alpha < 1 || color.x != 1 || color.y != 1 || color.z != 1 else { return self }
        return applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: color.x.clamped(to: 0...32), y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: color.y.clamped(to: 0...32), z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: color.z.clamped(to: 0...32), w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: alpha.clamped(to: 0...1))
        ])
    }
}

extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double {
        min(range.upperBound, max(range.lowerBound, self))
    }
}
