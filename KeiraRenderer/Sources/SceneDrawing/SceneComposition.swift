// SPDX-License-Identifier: MIT

import CoreImage
import SceneInput
import simd

/// A playback session owns one composition. Call its methods serially on the render queue.
/// The returned image is a lazy graph. The caller owns the CIContext and display surface.
public final class SceneComposition {
    private let resources: SceneResources
    private let scene: Object
    private let optionSource: Data?
    private let sceneScriptEnabled: Bool
    private var disabledSceneScripts: Int
    public var disabledScriptCount: Int {
        disabledSceneScripts + resources.materialScriptCount - graph.bindings.materialScriptCount
    }
    /// Number of distinct update handlers interrupted by an empty filtered
    /// layer selection since initialization. Separate from disabled scripts.
    public var interruptedScriptHandlerCount: Int { graph.bindings.interruptedHandlerCount }
    /// Ordinary script ticks that retained a previously committed frame
    /// following a wall-clock deadline miss during this session.
    public var heldScriptFrameCount: UInt64 { graph.bindings.heldScriptFrames }
    private let quality: SceneQuality
    private var graph: Graph
    private var cameraHistory: (seconds: Double, offset: CGPoint, displacement: CGPoint)?
    private var staticFrame: CIImage?
    private var staticStretch = false
    private var workLimit: (display: CGSize, stretch: Bool, size: CGSize)?

    /// Logical scene dimensions before display fitting or camera movement.
    public var canvasSize: CGSize { graph.projection }
    public var requiresLinearColor: Bool { graph.linearMeshes || graph.bloom.hdr }

    /// When true, a host can suspend its frame timer after drawing. Invalidate on
    /// resize or property changes and check this flag again after each update.
    public var isStatic: Bool { graph.isStatic }
    public var usesSpectrum: Bool { graph.bindings.usesSpectrum || graph.reactiveEffects }
    public var usesMedia: Bool { graph.bindings.usesMedia }
    public var soundtrack: SceneSoundtrack { graph.soundtrack }
    /// Optional explicit input. The desktop host must grant access separately.
    public func setMediaState(_ media: SceneMediaState?) { graph.bindings.overlay?.media = media }
    public func consumeSoundCommands() -> [String: Bool] { graph.bindings.overlay?.consumeSounds() ?? [:] }

    /// The provider calls this only after a successful frame. Previews
    /// never receive a sound mix, even when the script requests playback.
    @MainActor public func applyScriptSounds() {
        guard !graph.soundVolumes.isEmpty, let time = cameraHistory?.seconds else { return }
        let levels = graph.soundVolumes.compactMapValues { $0.isConstant ? nil : $0.at(time).x }
        graph.soundtrack.apply(graph.bindings.scriptSounds(), levels: levels)
        if graph.bindings.controlsPlayback {
            graph.soundtrack.reportCompletedSounds(graph.bindings.soundCompleted)
        }
    }

    public init(archive: SceneArchive, properties: [String: String] = [:], sceneScriptEnabled: Bool = false,
                postProcessing: Bool = true, shadows: Bool = true, reflections: Bool = true,
                volumetrics: Bool = true, useSavedScriptValues: Bool = false,
                instancedParticles: Bool = false, commandQueue: MTLCommandQueue? = nil,
                sampling: SceneSampling = .standard) throws {
        quality = SceneQuality(postProcessing: postProcessing, shadows: shadows,
                               reflections: reflections, volumetrics: volumetrics, instancedParticles: instancedParticles,
                               sampling: sampling)
        self.sceneScriptEnabled = sceneScriptEnabled
        resources = SceneResources(archive, useSavedMaterials: useSavedScriptValues,
                                   commandQueue: commandQueue, maximumDimension: sampling.maximumDimension,
                                   sceneScriptEnabled: sceneScriptEnabled)
        var skipped = 0
        let fallback: (() -> Void)? = useSavedScriptValues ? { skipped += 1 } : nil
        let values = archive.propertyDefaults.merging(properties) { _, chosen in chosen }
        let bindings = try Bindings(values, scalarControls: archive.scalarControls, sceneScriptEnabled: sceneScriptEnabled,
                                    useSavedScriptValues: useSavedScriptValues)
        let data = try archive.sceneData()
        var hasOptions = false
        scene = try document(data, limit: 8_388_608, sceneScriptEnabled: sceneScriptEnabled,
                             selecting: bindings, onSelection: { hasOptions = true }, onDisabledScript: fallback)
        optionSource = hasOptions ? data : nil
        disabledSceneScripts = skipped
        graph = try Graph(scene, resources: resources, quality: quality, bindings: bindings, selectable: hasOptions)
    }

    /// Replaces all property overrides together. Keep the old graph if validation fails.
    public func update(properties: [String: String]) throws {
        let values = resources.archive.propertyDefaults.merging(properties) { _, chosen in chosen }
        let bindings = try Bindings(values, scalarControls: resources.archive.scalarControls,
                                    sceneScriptEnabled: sceneScriptEnabled, previous: graph.bindings)
        var skipped = 0
        let fallback: (() -> Void)? = bindings.useSavedScriptValues ? { skipped += 1 } : nil
        let selected = try optionSource.map {
            try document($0, limit: 8_388_608, sceneScriptEnabled: sceneScriptEnabled,
                         selecting: bindings, onDisabledScript: fallback)
        } ?? scene
        graph = try resources.withStagedCaches {
            try Graph(selected, resources: resources, quality: quality, bindings: bindings, selectable: optionSource != nil)
        }
        if optionSource != nil { disabledSceneScripts = skipped }
        cameraHistory = nil
        staticFrame = nil
        workLimit = nil
    }

    /// Available only for an unmodified frame on the ordered consumer
    /// queue. Encode the presentation read before requesting another frame.
    public func presentationTexture(for image: CIImage) -> MTLTexture? {
        graph.stream?.presentationTexture(for: image)
    }

    /// Aspect-fills the output with the center of the scene. Time is in seconds.
    /// Pointer coordinates are normalized, relative to the upper left.
    /// Presenters can supply a separate hit position in the rendered viewport
    /// while scripts and camera controls retain the original screen position.
    /// With consumingQueue, encode all reads on that queue before requesting
    /// another frame. Omit it for snapshots, CPU reads or retained images.
    /// A presenting caller may opt into a smaller working surface on
    /// pixel-budget failure. Always present the actual returned extent.
    public func frame(at time: Double, size requested: CGSize, pointer: CGPoint?, spectrum: [Float] = [],
                      screenSize: CGSize? = nil, stretch: Bool = false, fitWorkingSet: Bool = false,
                      pointerDown: Bool = false, date: Date? = nil, hitPointer: CGPoint? = nil,
                      consumingQueue: MTLCommandQueue? = nil) throws -> CIImage {
        var size = requested
        guard time.isFinite, time >= 0, time < 1e12,
              (1...16_384).contains(size.width), (1...16_384).contains(size.height),
              size.width * size.height <= 33_554_432 else {
            throw SceneDrawingError.invalid("time or output size")
        }
        let target = pointer ?? CGPoint(x: 0.5, y: 0.5)
        guard target.x.isFinite, target.y.isFinite else { throw SceneDrawingError.invalid("pointer") }
        if let hitPointer, !hitPointer.x.isFinite || !hitPointer.y.isFinite || pointer == nil {
            throw SceneDrawingError.invalid("hit pointer")
        }
        let display = screenSize ?? requested
        if fitWorkingSet {
            if let limit = workLimit, limit.display == display, limit.stretch == stretch,
               abs(requested.width * limit.size.height - requested.height * limit.size.width)
                <= requested.width + requested.height {
                if limit.size.width < size.width { size = limit.size }
            } else { workLimit = nil }
        }
        if let staticFrame, staticFrame.extent.size == size, staticStretch == stretch { return staticFrame }
        try graph.bindings.beginFrame(time: time, canvas: graph.projection, size: screenSize ?? size,
                                      pointer: pointer, spectrum: spectrum, date: date, pointerDown: pointerDown)
        var offset = CGPoint(x: 0.5 - min(1, max(0, target.x)), y: min(1, max(0, target.y)) - 0.5)
        let displacement = graph.cameraShake(at: time)
        var parallaxOrigin = displacement
        if let previous = cameraHistory, previous.seconds <= time, graph.delay > 0 {
            let elapsed = time - previous.seconds
            let fade = graph.parallaxDecay.map { exp(elapsed * $0) } ?? exp(-elapsed / graph.delay)
            offset.x += fade * (previous.offset.x - offset.x)
            offset.y += fade * (previous.offset.y - offset.y)
            let fraction = graph.parallaxDecay == nil ? min(1, elapsed * 7.5 / graph.delay) : 1 - fade
            parallaxOrigin.x = previous.displacement.x + fraction * (displacement.x - previous.displacement.x)
            parallaxOrigin.y = previous.displacement.y + fraction * (displacement.y - previous.displacement.y)
        }
        var retry = false
        func draw() throws -> CIImage {
            let cursor = pointer.map {
                CGPoint(x: Double($0.x).clamped(to: 0...1) * size.width, y: (1 - Double($0.y).clamped(to: 0...1)) * size.height)
            }

            let result = try graph.frame(time: time, size: size, offset: offset, stretch: stretch,
                            spectrum: spectrum, cursor: cursor, pointerInput: hitPointer ?? pointer,
                            screenPointer: pointer, pointerDown: pointerDown, screenSize: display,
                            displacement: displacement, parallaxOrigin: parallaxOrigin, retry: retry,
                            reduced: size.width * 1.25 <= display.width && size.height * 1.25 <= display.height)
            graph.stream?.finishCanvas(result)
            return result
        }
        // Each attempt owns a full command scope. A failed scope discards
        // unfinished encoders and synchronizes submitted work. Scripts, the
        // clock and camera history must still advance just once per tick.
        let output: CIImage
        while true {
            do {
                if let surface = graph.surfaceRenderer {
                    output = try surface.renderFrame(consumingQueue: graph.isStatic ? nil : consumingQueue, draw)
                } else if let stream = graph.stream {
                    output = try stream.frame(consumingQueue: graph.isStatic ? nil : consumingQueue, draw)
                } else {
                    output = try draw()
                }
                break
            } catch {
                guard fitWorkingSet, let next = Self.smallerSurface(size, after: error) else { throw error }
                graph.stream?.discardOversizedScratch()
                size = next
                retry = true
            }
        }
        if retry { workLimit = (display, stretch, size) }
        staticStretch = stretch
        if graph.isStatic { staticFrame = output }
        cameraHistory = (time, offset, parallaxOrigin)
        return output
    }

    /// Depth Parallax projects directions into layer UV space. Each screen
    /// axis keeps its own gain, even on a rotated, non-square layer.
    static func depthPointer(_ point: CGPoint, transform m: CGAffineTransform, size: CGSize) -> CGPoint {
        if m.b == 0, m.c == 0, m.a > 0, m.d > 0 { return point }
        let determinant = m.a * m.d - m.b * m.c
        guard determinant != 0, size.width > 0, size.height > 0 else { return point }
        // The inverse columns share a scalar that cancels on normalization.
        // Keep its sign so a mirrored plane also reverses the viewing ray.
        let u = CGPoint(x: m.d * size.height, y: -m.b * size.width)
        let v = CGPoint(x: -m.c * size.height, y: m.a * size.width)
        let width = hypot(u.x, u.y), height = hypot(v.x, v.y)
        guard width > 0, height > 0, width.isFinite, height.isFinite else { return point }
        let sign: CGFloat = determinant < 0 ? -1 : 1
        let x = (point.x - 0.5) * sign, y = (point.y - 0.5) * sign
        return CGPoint(x: 0.5 + x * (u.x / width) + y * (v.x / height),
                       y: 0.5 + x * (u.y / width) + y * (v.y / height))
    }

    static func smallerSurface(_ size: CGSize, after error: Error) -> CGSize? {
        switch error {
        case SceneDrawingError.budget("framebuffer memory"), SceneDrawingError.budget("effect textures"),
             SceneDrawingError.budget("particle fill"), SceneDrawingError.budget("model texture samples"):
            // Sprite fill and projected mesh uploads scale with the viewport.
            // Source size, simulation and draw-call limits remain strict.
            break
        default: return nil
        }
        // Stop at the standard preview area. Even a maximum-size frame
        // needs at most seven smaller attempts. Never relax a resource cap.
        let area = size.width * size.height
        let floorArea = 960.0 * 540
        guard area > floorArea else { return nil }
        // Ease into the smaller step near HD. A coarse jump from just
        // above that band can otherwise skip a fitting display resolution.
        let transition = 2.0 * 1920 * 1080
        let step = min(0.8, max(0.625, 0.8 * sqrt(transition / area)))
        let factor = max(sqrt(floorArea / area), step)
        return CGSize(width: max(1, floor(size.width * factor)), height: max(1, floor(size.height * factor)))
    }
}

struct SceneQuality {
    let postProcessing: Bool
    let shadows: Bool
    let reflections: Bool
    let volumetrics: Bool
    let instancedParticles: Bool
    var sampling: SceneSampling = .standard
}

private struct Graph {
    let quality: SceneQuality
    let bindings: Bindings
    let soundtrack: SceneSoundtrack
    let soundVolumes: [Int: Track]
    let meshPass: MeshPass?
    private let availableImagePasses: Int
    let lightVolume: SceneLightVolume?
    let linearMeshes: Bool
    let spritePass: SpritePass?
    let surfaceRenderer: SurfaceRenderer?
    let stream: SceneCommands?
    private let artworkCache = PlacedArtwork()
    let wind: ParticleWind
    let ambient: Track
    let skylight: Track
    let fov: Double
    let parallelImageView: Bool
    private let particleFocalLength: Double
    let worldCamera: SceneWorldCamera?
    let layers: [Layer]
    let surfaces: [(index: Int, material: Material)]
    private let compiledSurfaceCount: Int
    private let compiledParticleCount: Int
    let projection: CGSize
    let clear: Track
    let parallax: Double
    let mouseInfluence: Double
    let delay: Double
    let parallaxDecay: Double?
    let zoom: Track
    let shake: Track
    let frequency: Track
    let roughness: Track
    let bloom: SceneBloom
    let isStatic: Bool
    let reactiveEffects: Bool
    let sharedLayers: [Int: Int]
    let inputOrder: [Int]
    let checkpoint: (index: Int, renderer: SurfaceRenderer)?
    private let localGroups: [Int: [Int]]
    private let canRevealLayer: Bool
    private let scrollingBackground: (parent: Int, children: Set<Int>)?

    init(_ scene: Object, resources: SceneResources, quality: SceneQuality, bindings: Bindings, selectable: Bool) throws {
        let scene = try bindings.expandingLayers(scene)
        let combinations = FragmentCombinations()
        resources.fragmentCombinations = combinations
        defer { resources.fragmentCombinations = nil }
        self.quality = quality
        self.bindings = bindings
        let general = scene["general"] as? Object ?? [:]
        try scene.rejectActive(["timeline", "globaltimeline", "effects", "animationlayers"])
        try general.rejectActive(["fogdistance", "fogheight"])
        wind = try ParticleWind(general, bindings: bindings)
        let camera = general["orthogonalprojection"] as? Object ?? general["orthographicprojection"] as? Object
        let perspective = try bindings.scalar(general, "perspective") != 0
        fov = try bindings.scalar(general, perspective ? "fov" : "perspectiveoverridefov", 60).clamped(to: 5...170)
        // In exports with a separate perspective override, keep that FOV
        // off the flat image lighting pass. Older scenes match a finite eye.
        parallelImageView = !perspective && general.present("perspectiveoverridefov") != nil
        if try bindings.scalar(general, "clearenabled", 1) == 0 {
            throw SceneDrawingError.unsupported("frame feedback")
        }
        let objects = try scene.objects("objects", limit: SceneOptions.recordLimit)
        try bindings.prepareLayerWrites(in: scene)
        var volumes = [Int: Track]()
        for (index, object) in objects.enumerated() where object.present("sound") != nil {
            guard volumes.count < 16 else { throw SceneDrawingError.budget("sound layers") }
            volumes[index] = try bindings.inLayer(index) {
                try bindings.layerTrack(object, "volume", .white)
            }
        }
        soundVolumes = volumes
        let audio = try SceneSoundtrack(archive: resources.archive, objects: objects, bindings: bindings,
                                        volumes: volumes)
        soundtrack = audio
        var ids: [Int: Int] = [:]
        for (index, object) in objects.enumerated() {
            if let raw = object["id"] {
                guard let id = try Int(exactly: number(raw, field: "id", default: -1)), id >= 0,
                      ids.updateValue(index, forKey: id) == nil else {
                    throw SceneDrawingError.invalid("layer identifier")
                }
            }
        }
        let streams = ParticleStream.layers(objects, ids: ids, selectable: selectable)
        var layers: [Layer] = []
        var surfaces: [(index: Int, material: Material)] = []
        var textBytes = 0
        var pathPoints = 0
        var movingPathPoints = 0
        var particleCount = 0
        var vertexCount = 0
        var puppetBudget = 64 * 1024 * 1024
        var lightCount = 0
        let authoredCamera = scene["camera"] as? Object
        let exported = authoredCamera?["eye"] != nil && authoredCamera?["up"] != nil
        // An export can keep an old HDR gain (even zero) in an SDR scene.
        // Local scenes without this flag still support ordinary layer gain.
        let hdrBrightness = try bindings.scalar(general, "hdr", 1) != 0
        for var object in objects {
            if !hdrBrightness, object.present("text") != nil || object.present("image") != nil {
                object.removeValue(forKey: "brightness")
            }
            let layer = try bindings.inLayer(layers.count) {
                try Layer(object, ids: ids, resources: resources, bindings: bindings,
                          perspective: perspective, exported: exported, puppetBudget: &puppetBudget,
                          canvas: camera, particleStream: streams[layers.count])
            }
            if bindings.cursorLayers.contains(layers.count), layer.isText || object["image"] != nil,
               layer.mesh == nil || layer.puppet?.scriptedBones == true,
               layer.particles == nil, !layer.perspective, layer.material?.readsCanvas == false {
                layer.acceptsScriptCursor = true
                layer.acceptsCursor = try bindings.scalar(object, "solid", 1) != 0
            }
            // A single, unlit image at Z=0 has perspective divisor one.
            // Keep it in the ordinary image color space, including bloom.
            if objects.count == 1, layer.isFlatPerspectiveImage { layer.mesh = nil }
            if let path = layer.path {
                pathPoints += path.count
                if !path.isStatic { movingPathPoints += path.count }
                guard pathPoints <= 2048, movingPathPoints <= 512 else {
                    throw SceneDrawingError.budget("scene path points")
                }
            }
            if layer.light != nil { lightCount += 1 }
            if let mesh = layer.mesh { vertexCount += mesh.vertices.count }
            guard vertexCount <= 600_000, lightCount <= 16 else {
                throw SceneDrawingError.budget("mesh geometry, passes or lights")
            }
            if let material = layer.material {
                surfaces.append((layers.count, material))
                for other in layer.additionalMaterials { surfaces.append((layers.count, other)) }
            }
            guard surfaces.count <= 256 else { throw SceneDrawingError.budget("scene surfaces") }
            particleCount += layer.particles?.capacity ?? 0
            if !quality.instancedParticles && particleCount > 256 { throw SceneDrawingError.budget("active particles") }
            if layer.isText, let image = layer.material?.texture.first {
                textBytes += Int(image.extent.width * image.extent.height) * 4
                guard textBytes <= 64 * 1024 * 1024 else { throw SceneDrawingError.budget("text memory") }
            }
            layers.append(layer)
        }
        // A bare passthrough positioning mesh children cannot form a flat
        // clipping group. Retain its transforms without splitting the depth
        // pass to copy the unchanged framebuffer. Keep flat groups intact.
        let meshPivots = Set(layers.compactMap { layer -> Int? in
            guard layer.mesh != nil, let parent = layer.parent, layers[parent].plainPassthrough else { return nil }
            return parent
        })
        surfaces.removeAll { meshPivots.contains($0.index) }
        try SceneOptions.checkModels(objects, pivots: meshPivots) { index in
            let layer = layers[index]
            guard let material = layer.material else { return false }
            return (layer.mesh == nil || layer.mesh?.imagePlaneSize != nil) && layer.puppet == nil &&
                !layer.castsShadow && !layer.perspective && material.meshProgram == nil &&
                layer.effects.allSatisfy({ $0.isSurfacePass && $0.independentOfCanvas && $0.referenceID == nil }) &&
                layer.additionalMaterials.isEmpty && !material.readsCanvas && material.programs.isEmpty
        }
        var runs = 0
        var inRun = false
        var drawable = Set<Int>()
        var animatedCoverage = false
        var hasVolume = false
        var animatedVolume = false
        for (index, layer) in layers.enumerated() {
            var parent = layer.parent
            var hidden = layer.alwaysHidden
            var moving = layer.hasAnimatedCoverage
            var attached = layer.attachment != nil
            if let name = layer.attachment, parent.flatMap({ layers[$0].puppet })?.hasAttachment(name) != true {
                throw SceneDrawingError.invalid("puppet attachment parent")
            }
            if layer.follower.requiresPath, parent.flatMap({ layers[$0].path }) == nil {
                throw SceneDrawingError.invalid("path parent")
            }
            for _ in 0..<32 {
                guard let index = parent else { break }
                // Match resolvePose. A transparent image can still position
                // visible children, which need their own effect and depth budgets.
                let ancestor = layers[index]
                hidden = hidden || (attached || ancestor.localImageOpacity ? ancestor.alwaysInvisible : ancestor.alwaysHidden)
                moving = moving || ancestor.hasAnimatedCoverage
                attached = ancestor.attachment != nil
                parent = ancestor.parent
            }
            guard parent == nil else { throw SceneDrawingError.invalid("parent cycle or depth") }
            if !hidden, let light = layer.light, light.canScatter {
                hasVolume = true
                animatedVolume = animatedVolume || moving || !light.isStatic ||
                    !layer.tint.isConstant || !layer.brightness.isConstant
            }
            // Inactive variants consume geometry memory but never start or
            // split a depth pass. Parent visibility applies to all children.
            if !hidden, layer.material != nil, !meshPivots.contains(index) {
                drawable.insert(index)
                animatedCoverage = animatedCoverage || moving
                if layer.mesh != nil, !inRun { runs += 1 }
                inRun = layer.mesh != nil
            }
        }
        let flatVolumes = quality.volumetrics && !perspective && hasVolume &&
            layers.allSatisfy { !$0.perspective && ($0.mesh == nil || $0.imagePuppet || $0.mesh?.imagePlaneSize != nil) }
        canRevealLayer = animatedCoverage || (flatVolumes && animatedVolume)
        // A light-only scene has no artwork from which to infer the canvas.
        let first = layers.first(where: { $0.material != nil })
        guard first != nil || (flatVolumes && camera?["width"] != nil && camera?["height"] != nil) else {
            throw SceneDrawingError.empty
        }
        // Offscreen inputs have their own dependency order. They may come
        // from hidden layers, and must not change the canvas paint order.
        var sources = [Int: Int]()
        var order = [Int]()
        var active = Set<Int>()
        func visitInput(_ id: Int) throws {
            guard let index = ids[id] else { throw SceneDrawingError.invalid("effect dependency") }
            if sources[index] != nil { return }
            let layer = layers[index]
            guard active.count < 32, active.insert(index).inserted,
                  let material = layer.material, !material.readsCanvas, material.programs.isEmpty,
                  layer.mesh == nil, layer.particles == nil, layer.additionalMaterials.isEmpty,
                  layer.effects.allSatisfy(\.independentOfCanvas) else {
                throw SceneDrawingError.invalid("effect dependency")
            }
            for reference in layer.effects.compactMap(\.referenceID) { try visitInput(reference) }
            active.remove(index)
            sources[index] = id
            order.append(index)
        }
        for layer in layers {
            for id in layer.effects.compactMap(\.referenceID) { try visitInput(id) }
        }
        let activeSurfaces = layers.indices.filter { drawable.contains($0) }
        if runs > MeshPass.batchLimit {
            // A plain unlit image between two coplanar batches can use
            // the same depth attachment. Keep authored order. A different
            // Z, framebuffer read or shadow still requires the original split.
            for i in activeSurfaces.indices.dropFirst().dropLast() where runs > MeshPass.batchLimit {
                let index = activeSurfaces[i]
                let layer = layers[index]
                guard layer.mesh == nil, layer.canJoinPlaneBatch || layer.depthIndependentPlane,
                      sources[index] == nil, layers[activeSurfaces[i - 1]].mesh != nil,
                      layers[activeSurfaces[i + 1]].mesh != nil else { continue }
                var start = i - 1, end = i + 1
                while start > 0, layers[activeSurfaces[start - 1]].mesh != nil { start -= 1 }
                while end + 1 < activeSurfaces.count, layers[activeSurfaces[end + 1]].mesh != nil { end += 1 }
                // Disabled depth testing and writing make placement in Z
                // irrelevant. At least one entire neighboring run must also
                // ignore depth so no draw can see a previous run's depth.
                let independent = layer.depthIndependentPlane && !perspective &&
                    (activeSurfaces[start..<i].allSatisfy { layers[$0].depthIndependentPlane } ||
                     activeSurfaces[(i + 1)...end].allSatisfy { layers[$0].depthIndependentPlane })
                guard independent || activeSurfaces[start...end].allSatisfy({ layers[$0].canJoinPlaneBatch }) else { continue }
                let plane = try SceneMesh.plane(size: layer.size, anchor: layer.anchor)
                vertexCount += plane.vertices.count
                guard vertexCount <= 600_000 else { throw SceneDrawingError.budget("mesh geometry") }
                layers[index].mesh = plane
                runs -= 1
            }
            guard runs <= MeshPass.batchLimit else { throw SceneDrawingError.budget("mesh passes") }
        }
        // Local lighting must leave room for every scene depth batch.
        availableImagePasses = MeshPass.batchLimit - runs
        // Keep the shared inputs live across both pages. Never separate
        // adjacent mesh draws that rely on one depth buffer, even where an
        // intervening image may be hidden by a timeline or property.
        func cost(_ index: Int) -> Int {
            let layer = layers[index]
            guard layer.effects.reduce(0, { $0 + $1.passCount }) <= 32 else { return 33 }
            let filters = LayerEffect.retainedPasses(layer.effects)
            return filters * (1 + layer.additionalMaterials.count) + (layer.material?.programs.count ?? 0)
                + layer.additionalMaterials.reduce(0) { $0 + $1.programs.count }
        }
        let retained = order.reduce(0) { $0 + cost($1) }
        var remaining = activeSurfaces.reduce(0) { $0 + (sources[$1] == nil ? cost($1) : 0) }
        var used = retained
        var split: Int?
        var conditionalSplit: Int?
        var inDepthRun = false
        let lastMesh = activeSurfaces.last { layers[$0].mesh != nil } ?? -1
        for index in activeSurfaces {
            // A dynamic separator might vanish on a later tick. A boundary
            // before a depth run or at a permanent separator is safe even
            // when intervening alpha and visibility tracks change.
            let layer = layers[index]
            if layer.alwaysSeparatesDepth || index > lastMesh { inDepthRun = false }
            if retained + remaining <= 32, used <= 32 {
                if !inDepthRun { split = index }
                // A controller can mark every visibility track as mutable.
                // Keep a flat separator as a last resort. The draw loop
                // checks the actual depth batch before taking a checkpoint.
                else if layer.mesh == nil { conditionalSplit = index }
            }
            if layer.mesh != nil { inDepthRun = true }
            if sources[index] == nil {
                remaining -= cost(index)
                used += cost(index)
            }
        }
        // A mesh batch consumes its input images before it returns a
        // single color attachment. For dense exports, bound the peak live
        // set across these existing boundaries. Only a permanent separator
        // can release the pending inputs. Charge transient separators too,
        // since a visible one may leave another attachment in the canvas.
        func fitsMaterializedBatches() -> Bool {
            guard objects.count > SceneOptions.objectLimit, runs > 1 else { return false }
            var live = retained, pending = 0
            var inBatch = false
            for index in activeSurfaces {
                let layer = layers[index]
                let passes = sources[index] == nil ? cost(index) : 0
                if layer.mesh != nil {
                    pending += passes
                    inBatch = true
                } else {
                    if inBatch { live += 1 }
                    if layer.alwaysSeparatesDepth { pending = 0 }
                    inBatch = false
                    live += passes
                }
                guard live + pending <= 32 else { return false }
            }
            return true
        }
        if used <= 32 {
            checkpoint = nil
        } else if let split = split ?? conditionalSplit {
            checkpoint = (split, try resources.surfaceRenderer())
        } else if fitsMaterializedBatches() {
            checkpoint = nil
        } else {
            throw SceneDrawingError.budget("layer effects")
        }
        sharedLayers = sources
        inputOrder = order
        self.layers = layers
        let scrolling = Self.backgroundGroup(layers, active: activeSurfaces)
        scrollingBackground = scrolling
        let groups = Self.adjustableGroups(layers, active: activeSurfaces, scrolling: scrolling?.0, split: checkpoint?.index)
        localGroups = groups
        let grouped = Set(groups.values.joined())
        compiledSurfaceCount = surfaces.count
        compiledParticleCount = particleCount
        self.surfaces = surfaces.filter { !grouped.contains($0.index) }
        reactiveEffects = layers.contains { $0.effects.contains(where: \.usesSpectrum) || $0.particles?.usesSpectrum == true } ||
            surfaces.contains { $0.material.meshProgram?.id == 21 }
        if wind.acceleration != .zero && !layers.contains(where: { $0.particles?.hasMovement == true }) {
            throw SceneDrawingError.unsupported("wind without moving particles")
        }
        let preferBatch = quality.instancedParticles &&
            (particleCount > 16 || layers.contains { $0.particles?.sequence != nil }) &&
            layers.allSatisfy { $0.particles?.canBatch($0.blend) != false }
        let batch = preferBatch || particleCount > 256 || layers.contains {
            $0.particles != nil && ($0.material?.distortion != nil || $0.material?.mote != nil)
        }
        surfaceRenderer = resources.surface
        stream = try resources.surface?.stream ??
            (batch || vertexCount > 0 || flatVolumes ? SceneCommands(queue: resources.commandQueue) : nil)
        lightVolume = try flatVolumes ? stream.map { try SceneLightVolume(stream: $0) } : nil
        stream?.reservePuppetStorage = layers.lazy.filter { $0.puppet != nil }.prefix(2).count > 1
        spritePass = try batch ? SpritePass(stream: stream) : nil
        let fixedPrograms = surfaces.contains { $0.material.meshProgram != nil }
        meshPass = try vertexCount > 0 ? MeshPass(meshes: layers.map(\.mesh), programs: fixedPrograms,
                                                  stream: stream, puppets: layers.map(\.puppet),
                                                  samples: quality.sampling.samples) : nil
        // A lit 2D material returns a color-tagged surface. Its local
        // lighting calculation must not make subsequent SDR fades linear.
        // The same applies to an unlit layer promoted for batching.
        linearMeshes = surfaces.contains { surface in
            let layer = layers[surface.index]
            guard layer.mesh != nil, surface.material.meshProgram == nil else { return false }
            if !layer.perspective, surface.material.imageLighting,
               layer.imagePuppet || layer.mesh?.imagePlaneSize != nil { return false }
            if !layer.lit, layer.mesh?.imagePlaneSize != nil, layer.canJoinPlaneBatch { return false }
            // A reflective 2D puppet shades its own backdrop in linear
            // light. Like an image light, it returns a color-tagged surface.
            return !layer.imagePuppet || layer.lit || layer.perspective ||
                surface.material.emission > 0 || surface.material.emissionTrack != nil
        }
        ambient = try bindings.layerTrack(general, "ambientcolor", Vector(repeating: lightCount == 0 ? 1 : 0.05), count: 3)
        skylight = try bindings.layerTrack(general, "skylightcolor", .zero, count: 3)
        // A 2D export can also contain editor camera data. Enter world
        // space only for a root-level model stack with no orthographic canvas.
        if let authoredCamera, exported, authoredCamera["center"] != nil,
           general.present("orthogonalprojection") == nil, general.present("orthographicprojection") == nil,
           general["perspective"] == nil || perspective,
           objects.contains(where: { $0.present("model") != nil }),
           layers.allSatisfy({ $0.parent == nil && ($0.material == nil || $0.particles != nil ||
               $0.material?.readsCanvas == true || $0.material?.meshProgram?.id == 42 ||
               ($0.mesh != nil && $0.mesh?.imagePlaneSize == nil && $0.puppet?.isRigged != true)) }) {
            worldCamera = try SceneWorldCamera(camera: authoredCamera, general: general,
                                               bindings: bindings, resources: resources)
        } else {
            worldCamera = nil
        }
        let reference = worldCamera == nil ? first?.size ?? .zero : CGSize(width: 1920, height: 1080)
        let width = try bindings.scalar(camera ?? [:], "width", reference.width)
        let height = try bindings.scalar(camera ?? [:], "height", reference.height)
        guard (1...65_536).contains(width), (1...65_536).contains(height) else {
            throw SceneDrawingError.invalid("projection dimensions")
        }
        projection = CGSize(width: width, height: height)
        if bindings.canWriteLayer("origin"), worldCamera == nil {
            // An omitted 2D root origin defaults to the projection center.
            // Preserve that default until the first successful script write.
            for (index, layer) in layers.enumerated() where layer.parent == nil && objects[index]["origin"] == nil {
                layer.origin?.layerChannel?.base = Vector(width / 2, height / 2, 0, 0)
            }
        }
        let particleFov = general.present("perspectiveoverridefov") == nil ? 95 : fov
        particleFocalLength = height / (2 * tan(particleFov * .pi / 360))
        clear = try bindings.layerTrack(general, "clearcolor", .zero, count: 3)
        let parallaxEnabled = try bindings.scalar(general, "cameraparallax") != 0
        let amount = try bindings.scalar(general, "cameraparallaxamount", 0.1).clamped(to: 0...2)
        mouseInfluence = try bindings.scalar(general, "cameraparallaxmouseinfluence", 1).clamped(to: -4...4)
        parallax = parallaxEnabled ? amount : 0
        delay = try bindings.scalar(general, "cameraparallaxdelay", exported ? 0.1 : 0)
            .clamped(to: 0...(exported ? 3 : 2))
        // At 60 Hz exported scenes move (3 - delay) / 18 of the remaining
        // distance each tick for both mouse and camera shake. Match this
        // decay in elapsed seconds. An explicit zero bypasses smoothing.
        parallaxDecay = exported ? 60 * log1p((delay - 3) / 18) : nil
        zoom = try worldCamera == nil ? bindings.layerTrack(general, "zoom", .white) : Track(.white)
        let shakeEnabled = try bindings.scalar(general, "camerashake") != 0
        shake = try shakeEnabled ? bindings.layerTrack(general, "camerashakeamplitude", .white) : Track(.zero)
        frequency = try bindings.layerTrack(general, "camerashakespeed", .white)
        roughness = try bindings.layerTrack(general, "camerashakeroughness", .white)
        bloom = try SceneBloom(general, bindings: bindings)
        isStatic = bindings.overlay?.active != true && parallax == 0 && zoom.isConstant && shake.isConstant && shake.at(0).x <= 0 &&
            clear.isConstant && ambient.isConstant && skylight.isConstant && volumes.values.allSatisfy(\.isConstant) &&
            bloom.isStatic && worldCamera?.isStatic != false && layers.allSatisfy(\.isStatic)
        try combinations.validate()
        bindings.setScriptLayers(layers.enumerated().map { index, layer in
            let object = objects[index]
            return ScriptLayer(name: object["name"] as? String ?? "", parent: layer.parent, origin: layer.origin,
                               scale: layer.scale, angles: layer.angles, size: layer.size, visible: layer.visible,
                               alpha: layer.alpha, color: layer.tint, id: (object["id"] as? NSNumber)?.stringValue,
                               angleScale: layer.angleScale,
                               frameEnds: bindings.controlsTexture(for: index)
                                   ? layer.material?.texture.frames.map(\.end) ?? [] : [],
                               brightness: layer.brightness, parallaxDepth: layer.depth,
                               light: layer.light?.scriptType, lightTracks: layer.light?.scriptTracks ?? [:],
                               soundVolume: volumes[index], startsSilent: audio.startsSilent(index),
                               isParticle: layer.particles != nil, puppet: layer.puppet,
                               imageAlignment: object["image"] == nil ? nil : object["alignment"] as? String ?? "center")
        }, sceneTracks: [
            "clearcolor": clear, "ambientcolor": ambient, "skylightcolor": skylight, "zoom": zoom,
            "camerashakeamplitude": shake, "camerashakespeed": frequency, "camerashakeroughness": roughness,
            "bloomstrength": bloom.standardStrength, "bloomthreshold": bloom.standardThreshold,
            "bloomhdrstrength": bloom.hdrStrength, "bloomhdrthreshold": bloom.hdrThreshold, "bloomtint": bloom.tint
        ], sceneValues: [
            "bloom": .boolean(bloom.enabled), "clearenabled": .boolean(true),
            "camerashake": .boolean(shakeEnabled), "camerafade": .boolean((general["camerafade"] as? Bool) == true),
            "cameraparallax": .boolean(parallaxEnabled), "cameraparallaxamount": .number(amount),
            "cameraparallaxdelay": .number(delay), "cameraparallaxmouseinfluence": .number(mouseInfluence)
        ])
        try bindings.validateScripts(in: scene)
        try resources.validateMaterialScripts(bindings)
    }

    // Adjustable compositions own a rectangle in the scene. Group adjacent
    // flat children before applying the parent's filters. Do not reorder depth
    // draws, cross a framebuffer checkpoint or absorb an unrelated sibling.
    private static func adjustableGroups(_ layers: [Layer], active: [Int], scrolling: Int?,
                                         split: Int?) -> [Int: [Int]] {
        var groups = [Int: [Int]]()
        for (position, index) in active.enumerated() {
            let parent = layers[index]
            guard parent.adjustable, index != scrolling, parent.mesh == nil, !parent.perspective,
                  parent.material?.readsCanvas == true || parent.transparentComposition,
                  parent.material?.programs.isEmpty == true,
                  parent.effects.allSatisfy({ $0.independentOfCanvas || $0.usesProjectedNoise ||
                      (!parent.transparentComposition && $0.acceptsLocalBackdrop) }) else { continue }
            // Walk validated parent chains, including non-drawing pivots.
            // Keep the export's paint order, even for a child before its pivot.
            let children = active.filter { candidate in
                var ancestor = layers[candidate].parent
                while let current = ancestor, current != index { ancestor = layers[current].parent }
                return ancestor == index
            }
            guard !children.isEmpty || !parent.transparentComposition,
                  active.dropFirst(position + 1).starts(with: children),
                  children.allSatisfy({ child in
                      let layer = layers[child]
                      return child != split && layer.mesh == nil && layer.particles == nil &&
                          !layer.adjustable && !layer.perspective && layer.additionalMaterials.isEmpty &&
                          layer.material?.readsCanvas == false && layer.material?.programs.isEmpty == true &&
                          layer.effects.allSatisfy(\.independentOfCanvas) && layer.colorBlend == nil
                  }) else { continue }
            groups[index] = children
        }
        return groups
    }

    /// A leading scroll can be distributed across contiguous images when
    /// there is no group fade or tint to apply after the scroll.
    private static func backgroundGroup(_ layers: [Layer], active: [Int]) -> (Int, Set<Int>)? {
        guard let root = active.first else { return nil }
        let group = layers[root]
        guard group.parent == nil, group.material?.readsCanvas == true, group.material?.programs.isEmpty == true,
              group.alpha.isConstant, group.alpha.at(0).x == 1, group.tint.isConstant,
              group.tint.at(0) == .white, group.brightness.isConstant, group.brightness.at(0).x == 1,
              group.mesh == nil, group.effects.count == 1, group.effects[0].translatesComposition,
              group.colorBlend == nil, case .normal = group.blend else { return nil }
        var children = Set<Int>()
        for index in active.dropFirst() {
            let child = layers[index]
            var ancestor = child.parent
            while let parent = ancestor, parent != root { ancestor = layers[parent].parent }
            guard ancestor == root else { break }
            guard child.mesh == nil, child.particles == nil, !child.isText, child.material?.readsCanvas == false,
                  child.material?.programs.isEmpty == true, child.effects.allSatisfy(\.independentOfCanvas),
                  child.colorBlend == nil, case .normal = child.blend else { return nil }
            children.insert(index)
        }
        return children.isEmpty ? nil : (root, children)
    }

    func cameraShake(at time: Double) -> CGPoint {
        let amplitude = shake.at(time).x.clamped(to: 0...128)
        guard amplitude > 0 else { return .zero }
        let speed = frequency.at(time).x.clamped(to: 0...100)
        let phase = speed * speed * time
        let x = cos(phase), y = sin(phase * 1.333)
        let r = roughness.at(time).x.clamped(to: 0...10)
        let length = hypot(x, y)
        guard length > 0 else { return .zero }
        let gain = r == 0 ? 1 : pow(length, r * r * r - 1)
        let distance = gain * amplitude * 0.01 * min(projection.width, projection.height)
        guard distance.isFinite, distance <= 16_777_216 else { return .zero }
        return CGPoint(x: x * distance, y: y * distance)
    }

    func frame(time: Double, size: CGSize, offset: CGPoint, stretch: Bool, spectrum: [Float], cursor: CGPoint?,
               pointerInput: CGPoint?, screenPointer: CGPoint?, pointerDown: Bool, screenSize: CGSize,
               displacement: CGPoint, parallaxOrigin: CGPoint, retry: Bool, reduced: Bool) throws -> CIImage {
        let output = CGRect(origin: .zero, size: size)
        // An individually valid render target can still exhaust the GPU when
        // repeated across layers. Count whole-frame and interpreted passes together.
        var remainingPixels = 50_331_648
        func reserve(_ bounds: CGRect, passes: Int = 1) throws {
            let area = bounds.integral.width * bounds.integral.height
            guard area.isFinite, area > 0, area * Double(passes) <= Double(remainingPixels) else {
                throw SceneDrawingError.budget("framebuffer memory")
            }
            remainingPixels -= Int(area) * passes
        }
        artworkCache.preparePlanes(for: size)
        let scale = max(size.width / projection.width, size.height / projection.height)
        // Zoom moves scene layers around the camera center. Project filters
        // still use the canvas resolution, independent of the camera.
        let magnification = zoom.at(time).x.clamped(to: 0.1...8)
        let dx = (stretch ? size.width / projection.width : scale) * magnification
        let dy = (stretch ? size.height / projection.height : scale) * magnification
        // Depth effects see the same camera movement as the layer roots,
        // before each layer's depth and the scene parallax amount are applied.
        let parallaxPointer = CGPoint(x: 0.5 - offset.x * mouseInfluence + parallaxOrigin.x / projection.width,
                                      y: 0.5 - offset.y * mouseInfluence + parallaxOrigin.y / projection.height)
        let view = try worldCamera?.view(at: time, aspect: size.width / size.height,
            offset: CGPoint(x: 2 * (offset.x * parallax * mouseInfluence - displacement.x / projection.width),
                            y: 2 * (offset.y * parallax * mouseInfluence - displacement.y / projection.height)))
        let camera = CGAffineTransform(translationX: size.width / 2, y: size.height / 2)
            .scaledBy(x: dx, y: dy)
            .translatedBy(x: -projection.width / 2, y: -projection.height / 2)
        var poses = Array<Pose?>(repeating: nil, count: layers.count)
        // Skinning and all attached children must use the same bone sample,
        // including when the child is drawn before the parent.
        var rigs: [Int: ScenePuppet.Pose] = [:]
        func rig(_ index: Int) throws -> ScenePuppet.Pose {
            if let cached = rigs[index] { return cached }
            guard let puppet = layers[index].puppet else { throw SceneDrawingError.invalid("puppet parent") }
            let result = try puppet.pose(at: time)
            rigs[index] = result
            return result
        }
        func resolvePose(_ index: Int) throws -> Pose {
            let layer = layers[index]
            var inherited: Pose
            if let parent = layer.parent {
                guard let state = poses[parent] else { throw SceneDrawingError.invalid("parent pose") }
                if let name = layer.attachment, let puppet = layers[parent].puppet {
                    let model = layers[parent].meshTransform(puppet.mesh, state: state, time: time)
                    let offset = try puppet.attachment(name, in: rig(parent))
                    let (x, y, z, position) = (model * offset).columns
                    let xy = CGAffineTransform(a: CGFloat(x.x), b: CGFloat(x.y), c: CGFloat(y.x), d: CGFloat(y.y),
                                               tx: CGFloat(position.x), ty: CGFloat(position.y))
                    inherited = Pose(transform: xy, alpha: state.attachmentAlpha, z: Double(position.z), zScale: Double(z.z),
                                     cameraShift: state.cameraShift)
                } else if layers[parent].localImageOpacity {
                    // A painted image can position other layers (e.g. a
                    // shadow under a record). Its alpha controls its own
                    // paint. Propagate visibility and enclosing group fades.
                    inherited = Pose(transform: state.transform, alpha: state.attachmentAlpha,
                                     z: state.z, zScale: state.zScale, cameraShift: state.cameraShift)
                } else {
                    inherited = state
                }
            } else {
                inherited = Pose(transform: view == nil ? camera : .identity, alpha: 1, z: 0, zScale: view == nil ? scale : 1)
            }
            var origin = layer.origin?.at(time) ?? (layer.parent == nil && view == nil
                ? Vector(projection.width / 2, projection.height / 2, 0, 0) : .zero)
            var angles = layer.rotationDegrees(at: time)
            if let parent = layer.parent, let path = layers[parent].path {
                layer.follower.apply(path, at: time, origin: &origin, angles: &angles)
            }
            // Only roots move relative to the camera. Children inherit the same
            // shift, even when attached to a mesh or animated path.
            if layer.parent == nil, view == nil {
                let depth = layer.depth.at(time)
                let x = origin.x - projection.width / 2 + offset.x * mouseInfluence * projection.width - parallaxOrigin.x
                let y = origin.y - projection.height / 2 + offset.y * mouseInfluence * projection.height - parallaxOrigin.y
                let shift = CGPoint(x: x * parallax * depth.x - displacement.x,
                                    y: y * parallax * depth.y - displacement.y)
                inherited = Pose(transform: camera.translatedBy(x: shift.x, y: shift.y), alpha: 1, z: 0,
                                 zScale: inherited.zScale, cameraShift: CGPoint(x: dx * shift.x, y: dy * shift.y))
            }
            let scale = layer.scale.at(time)
            var transform = inherited.transform.translatedBy(x: origin.x, y: origin.y)
                .rotated(by: angles.z * .pi / 180)
            // Project Ry * Rx onto the XY plane for flat layers and their children.
            // Mesh and light orientation are handled in 3D by their own passes.
            if layer.mesh == nil, layer.light == nil, angles.x != 0 || angles.y != 0 {
                let pitch = angles.x * .pi / 180, yaw = angles.y * .pi / 180
                transform = CGAffineTransform(a: cos(yaw), b: 0, c: sin(yaw) * sin(pitch),
                                              d: cos(pitch), tx: 0, ty: 0).concatenating(transform)
            }
            transform = transform.scaledBy(x: scale.x, y: scale.y)
            guard [transform.a, transform.b, transform.c, transform.d, transform.tx, transform.ty]
                .allSatisfy({ abs($0) <= 16_777_216 }) else {
                throw SceneDrawingError.budget("layer transform")
            }
            let visibility = layer.visible.at(time).x == 0 ? 0 : inherited.alpha
            let alpha = visibility * layer.alpha.at(time).x.clamped(to: 0...1)
            let z = inherited.z + origin.z * inherited.zScale
            let zScale = inherited.zScale * scale.z
            guard abs(z) <= 16_777_216, abs(zScale) <= 16_777_216 else {
                throw SceneDrawingError.budget("layer depth")
            }
            let result = Pose(transform: transform, alpha: alpha, z: z, zScale: zScale,
                              cameraShift: inherited.cameraShift, attachmentAlpha: visibility)
            poses[index] = result
            return result
        }

        func pose(_ index: Int) throws -> Pose {
            if let cached = poses[index] { return cached }
            // Ancestors may be drawn after their children. Resolve the
            // validated chain root-first without recursive worker frames.
            var pending = [Int]()
            var ancestor = layers[index].parent
            while let parent = ancestor, poses[parent] == nil {
                pending.append(parent)
                ancestor = layers[parent].parent
            }
            for parent in pending.reversed() { _ = try resolvePose(parent) }
            return try resolvePose(index)
        }

        func anchor(_ layer: Layer, at index: Int) -> CGPoint {
            if !layer.isText, let alignment = bindings.scriptAlignment(for: index, field: "alignment") {
                return CGPoint(x: alignment.contains("left") ? 0 : alignment.contains("right") ? 1 : 0.5,
                               y: alignment.contains("bottom") ? 0 : alignment.contains("top") ? 1 : 0.5)
            }
            guard layer.isText else { return layer.anchor }
            var point = layer.anchor
            if let h = bindings.scriptAlignment(for: index, field: "horizontalalign") {
                point.x = h == "right" ? 1 : h == "center" ? 0.5 : 0
            }
            if let v = bindings.scriptAlignment(for: index, field: "verticalalign") {
                point.y = v == "top" ? 1 : v == "bottom" ? 0 : 0.5
            }
            // Align the glyph content, not the transparent effect margin.
            if let material = layer.material, material.captionPadding != .zero {
                let bounds = material.caption?.currentImage?.extent ?? material.texture.first.extent
                point.x += (1 - 2 * point.x) * material.captionPadding.width / bounds.width
                point.y += (1 - 2 * point.y) * material.captionPadding.height / bounds.height
            }
            return point
        }
        if !retry && !bindings.cursorLayers.isEmpty {
            // Hit-test the last committed script state with this tick's camera
            // and timelines. A handler may then move its own layer, so do not
            // reuse these cached poses when painting the new state.
            var hits = [Int: ScriptCursor]()
            if view == nil, let pointerInput {
                let point = CGPoint(x: pointerInput.x * size.width, y: (1 - pointerInput.y) * size.height)
                let world = point.applying(camera.inverted())
                for index in bindings.cursorLayers where layers[index].acceptsScriptCursor &&
                    (bindings.scriptSolid(index) ?? layers[index].acceptsCursor) {
                    let layer = layers[index]
                    let state = try pose(index)
                    let transform = state.transform
                    guard abs(transform.a * transform.d - transform.b * transform.c) > 1e-12 else { continue }
                    let local = point.applying(transform.inverted())
                    let size = try layer.material?.caption?.image(at: time, pointSize: bindings.scriptPointSize(index))
                        .extent.size ?? layer.size
                    let pivot = anchor(layer, at: index)
                    let x = local.x + size.width * pivot.x
                    let y = size.height * (1 - pivot.y) - local.y
                    guard x.isFinite, y.isFinite, world.x.isFinite, world.y.isFinite else { continue }
                    let inside = state.attachmentAlpha > 0 && (0...1).contains(pointerInput.x) &&
                        (0...1).contains(pointerInput.y) && x >= 0 && x < size.width && y >= 0 && y < size.height
                    hits[index] = ScriptCursor(world: Vector(world.x, world.y, 0, 0),
                                               local: Vector(x, y, 0, 0), inside: inside)
                }
                poses = Array(repeating: nil, count: layers.count)
                rigs.removeAll(keepingCapacity: true)
            }
            try bindings.advanceScripts(time: time, canvas: projection, size: screenSize, pointer: screenPointer,
                                        spectrum: spectrum, cursorHits: hits, pointerDown: pointerDown)
        }
        let color = clear.at(time)
        var canvas = CIImage(color: CIColor(red: color.x.clamped(to: 0...1), green: color.y.clamped(to: 0...1),
                                            blue: color.z.clamped(to: 0...1))).cropped(to: output)
        let batch = !linearMeshes && !bloom.hdr && view == nil && scrollingBackground == nil
            ? surfaceRenderer.flatMap { $0.canvas?.batch(renderer: $0, bounds: output, clear: color) } : nil
        var drawn = false
        var lights: [MeshLight] = []
        var volumes: [MeshLight] = []
        for (index, layer) in layers.enumerated() {
            guard let light = layer.light else { continue }
            let state = try pose(index)
            guard state.alpha > 0 else { continue }
            let position = SIMD3<Float>(Float(state.transform.tx - state.cameraShift.x),
                                        Float(state.transform.ty - state.cameraShift.y), Float(state.z))
            let tint = layer.tint.at(time) * (layer.brightness.at(time).x * state.alpha)
            var angles = layer.rotationDegrees(at: time)
            if view == nil, layer.parent != nil {
                // Inherit in-plane rotation from groups, animated paths and
                // attachments. Remove the output aspect before measuring it.
                angles.z = atan2(state.transform.b / dy, state.transform.a / dx) * 180 / .pi
            }
            var sample = light.sample(time: time, position: position, angles: angles,
                                      color: tint, scale: view == nil ? scale : 1, quality: quality)
            // The camera magnifies projected XY only. Undo zoom and
            // stretch before comparing surface distance to a scene radius.
            if view == nil, !layer.perspective {
                sample.falloffAndScale.y = Float(scale / dx)
                sample.falloffAndScale.z = Float(scale / dy)
            }
            if lightVolume != nil, light.canScatter, sample.effects.y > 0 {
                let color = sample.colorAndRange
                if max(color.x, color.y, color.z) > 0, position.z + color.w > 0 {
                    var volume = sample
                    volume.positionAndKind.x = Float(state.transform.tx)
                    volume.positionAndKind.y = Float(state.transform.ty)
                    volumes.append(volume)
                }
                sample.effects.y = 0 // do not also scatter on each lit mesh
            }
            lights.append(sample)
        }
        let particleBudget = ParticleFrameBudget()
        let sampling = SceneLayerSampling()
        var models: [MeshDraw] = []
        var meshBatches = 0
        var imagePasses = availableImagePasses
        var inputs: [Int: CIImage] = [:]
        let pointer = CGPoint(x: (cursor?.x ?? output.midX) / output.width, y: (cursor?.y ?? output.midY) / output.height)
        func flushModels() throws {
            guard !models.isEmpty, let meshPass else { return }
            meshBatches += 1
            guard meshBatches <= MeshPass.batchLimit else { throw SceneDrawingError.budget("mesh passes") }
            try reserve(output)
            let focalLength = projection.height * scale / (2 * tan(fov * .pi / 360))
            let image = try meshPass.render(models, size: size, lights: lights, background: canvas, ambient: ambient.at(time),
                                            focalLength: focalLength, sampling: sampling, camera: view,
                                            time: time, spectrum: spectrum, sky: skylight.at(time),
                                            displayBlending: !linearMeshes && !bloom.hdr)
            // Additive batches preload their backdrop. Large display-space
            // puppets may also render directly on the registered canvas.
            if models.contains(where: \.additive) || stream?.texture(for: image) != nil {
                canvas = image
            } else if let attachment = meshPass.colorAttachment, let batch,
                      batch.append(attachment, transform: CGAffineTransform(translationX: image.extent.minX,
                                                                           y: image.extent.minY)) {
                // The next image can share this pass before a canvas read.
            } else {
                canvas = image.composited(over: canvas).cropped(to: output)
            }
            meshPass.releaseAttachment()
            drawn = true
            models.removeAll(keepingCapacity: true)
        }
        var detailedLayer: Int?
        var fittedColorLayer: Int?
        var alignedLayer: (index: Int, grid: WarpGrid)?
        // A lit image feeds its painted coverage to Shine. Fading the
        // already glowing result instead washes out translucent artwork.
        func paintsOpacity(_ layer: Layer, _ material: Material) -> Bool {
            view == nil && !layer.perspective && layer.localImageOpacity && layer.lit &&
                material.imageLighting && !material.readsCanvas && layer.mesh?.imagePlaneSize != nil &&
                layer.effects.contains { $0.castsShine(at: time) }
        }
        func shade(_ index: Int, _ layer: Layer, _ material: Material, _ matrix: CGAffineTransform, _ tint: Vector,
                   alignToPixels: Bool = false, composition: CIImage? = nil, compositeBlur: Bool = false,
                   visiblePlane: CGRect? = nil, illuminatedPlane: simd_float4x4? = nil) throws -> CIImage {
            var input: CIImage
            if let composition {
                input = composition
            } else if let caption = material.caption {
                input = try caption.image(at: time, horizontal: bindings.scriptAlignment(for: index, field: "horizontalalign"),
                                          pointSize: bindings.scriptPointSize(index))
                try reserve(input.extent)
            } else {
                if material.readsCanvas {
                    input = canvas
                } else if let frame = bindings.scriptFrame(for: index), material.texture.frames.indices.contains(frame) {
                    input = material.texture.frames[frame].image
                } else {
                    input = material.texture.frame(at: time)
                }
            }
            // Flat solids have one texel. Keep the spatial detail of a
            // painted mask instead of averaging it into a single opacity.
            // Generated bars need the authored dimensions for their pitch.
            if let effect = layer.effects.first, !material.readsCanvas,
               let size = effect.generatesAudioBars ? layer.size : effect.paintMaskSize,
               material.programs.isEmpty, input.extent.size == CGSize(width: 1, height: 1) {
                let area = CGRect(origin: .zero, size: size)
                guard area.width * area.height <= 16_777_216 else { throw SceneDrawingError.budget("solid effect dimensions") }
                input = input.clampedToExtent().cropped(to: area)
            }
            // Cache only the first upload of unchanged decoded artwork.
            // A resize may use either bilinear filtering or a budgeted mip pyramid.
            let litShine = paintsOpacity(layer, material)
            // A text surface entering the Nitro pass has already applied
            // opacity to glyph color and coverage. The final layer still
            // has its normal opacity, unlike a solid or an untreated caption.
            let shadedText = layer.isText && layer.effects.contains { $0.shadesTextOpacity(at: time) }
            let localOpacity = litShine || shadedText || illuminatedPlane != nil
            let opacity = localOpacity ? try pose(index).alpha * material.alpha(at: time) : 1
            let paintAlpha = shadedText ? opacity * opacity : opacity
            let original = illuminatedPlane == nil && paintAlpha == 1 && !material.readsCanvas &&
                !layer.isText && material.programs.isEmpty &&
                !material.texture.isAnimated && material.texture.first === input &&
                layer.tint.isConstant && layer.brightness.isConstant ? input : nil
            let artworkSize = composition != nil ? layer.size : material.readsCanvas ? nil : input.extent.size
            var filtered = false
            let caustics = layer.effects.first?.usesWaterCaustics == true
            let passCount = layer.effects.reduce(material.programs.count) { $0 + $1.fragmentCount }
            var target: CGRect?
            var pointScroll = false
            var fittedBounds: CGRect?
            if passCount > 0 {
                // Filter enlarged source art at its rendered size. This keeps
                // the transient textures proportional to the display area.
                if material.texture.nearestSampling, material.programs.isEmpty, layer.effects.count == 1,
                   !material.readsCanvas, layer.mesh == nil, layer.particles == nil,
                   let expanded = layer.effects[0].scrollExtent(input.extent, time: time),
                   sampling.reserveSource(input.extent) {
                    pointScroll = true
                    target = expanded
                    // Sample at display resolution when affordable. Enlarged
                    // point art can then move one screen pixel at a time.
                    let width = ceil(hypot(matrix.a, matrix.b) * layer.size.width)
                    let height = ceil(hypot(matrix.c, matrix.d) * layer.size.height)
                    let display = CGRect(x: 0, y: 0, width: width, height: height)
                    if width >= expanded.width, height >= expanded.height, sampling.reserveSource(display) {
                        target = display
                    }
                } else if !material.readsCanvas && !layer.isText && layer.particles == nil {
                    let fitX = hypot(matrix.a, matrix.b) * layer.size.width / input.extent.width
                    let fitY = hypot(matrix.c, matrix.d) * layer.size.height / input.extent.height
                    let fitting = max(fitX, fitY)
                    // Keep a deformation margin for meshes at native size.
                    // For upscaled 2D puppets, honor the chosen render scale
                    // instead of expanding every intermediate by another 2.25x.
                    let fittedPuppet = reduced && layer.puppet != nil && view == nil && !layer.perspective
                    let mesh = layer.mesh != nil && layer.mesh?.imagePlaneSize == nil && !fittedPuppet
                    let independent = view == nil && !reduced && sharedLayers[index] == nil &&
                        material.programs.isEmpty && !material.texture.nearestSampling
                    let imageMesh = illuminatedPlane != nil || layer.imagePuppet && original != nil
                    let filter = independent && imageMesh ? quality.sampling.imageMeshFilter(
                        fitting: fitting, stages: passCount, warp: layer.effects.first?.samplesSource(at: fitting) == true,
                        illuminated: illuminatedPlane != nil, perspective: layer.perspective
                    ) : nil
                    let detail = filter?.detail ?? (mesh ? 1.5 : 1)
                    let ceiling = sqrt(16_777_216 / (input.extent.width * input.extent.height))
                    var scale = min(1, fitting * detail, ceiling)
                    // Translating a lit plane needs no more detail than its decoded mip.
                    // Keep shared outputs and custom passes at their requested size.
                    if layer.lit, layer.mesh?.imagePlaneSize != nil, view == nil, !layer.perspective,
                       sharedLayers[index] == nil, material.programs.isEmpty,
                       layer.effects.first?.translatesComposition == true, input === material.texture.first,
                       let pixels = material.texture.decodedStill {
                        scale = min(scale, max(pixels.extent.width / input.extent.width,
                                               pixels.extent.height / input.extent.height))
                    }
                    // Keep displaced texels on their original grid up to the mesh draw.
                    // A fitted warp followed by trilinear projection filters the art twice.
                    let shakePlane = layer.mesh?.imagePlaneSize != nil && layer.effects.count == 1 &&
                        layer.effects[0].startsWithShake && input.extent.width * input.extent.height <= 1_048_576
                    if independent, original != nil, !layer.perspective, layer.imagePuppet || shakePlane,
                       layer.effects.first?.samplesSource(at: fitting) == true,
                       let bounds = sampling.reserveMeshWarp(input.extent, fitX: fitX, fitY: fitY, scale: scale,
                                                             stages: passCount, quality: quality.sampling) {
                        fittedBounds = bounds
                        scale = 1
                        fittedColorLayer = index
                    }
                    // A small composite with a referenced image can use the
                    // original base grid and a single bilinear placement.
                    // Charge the upload here and the full effect pass below.
                    if independent, original != nil, layer.mesh == nil, passCount == 1,
                       layer.effects.count == 1, layer.effects[0].referenceID != nil,
                       quality.sampling.tier == .high || quality.sampling.tier == .ultra,
                       scale >= 0.5, scale < 0.9, input.extent.width * input.extent.height <= 1_048_576,
                       sampling.reserveSource(input.extent) {
                        scale = 1
                        fittedColorLayer = index
                    }
                    if scale < 0.9 || ceiling < 1 {
                        let rounding: FloatingPointRoundingRule = ceiling < 1 ? .down : .up
                        let w = max(1, (input.extent.width * scale).rounded(rounding))
                        let h = max(1, (input.extent.height * scale).rounded(rounding))
                        var bounds = CGRect(x: 0, y: 0, width: w, height: h)
                        if !zoom.isConstant, view == nil, !layer.perspective, !litShine, original != nil,
                           sharedLayers[index] == nil, !material.texture.nearestSampling,
                           let fine = sampling.zoomDetail(input.extent, target: bounds, scale: scale,
                                                          zoom: magnification, stages: passCount) {
                            fittedBounds = bounds
                            detailedLayer = index
                            bounds = fine
                        }
                        let resize = CGAffineTransform(scaleX: bounds.width / input.extent.width,
                                                       y: bounds.height / input.extent.height)
                        if !litShine, fittedBounds == nil, sharedLayers[index] == nil,
                           material.programs.isEmpty, !material.texture.nearestSampling,
                           let shine = layer.effects.firstIndex(where: { $0.castsShine(at: time) }),
                           layer.effects[..<shine].contains(where: { $0.usesMotionBlur(at: time) }),
                           sampling.reserveTemporalShine(input.extent, target: bounds, stages: passCount,
                                                         quality: quality.sampling) {
                            // Preserve the glints consumed by the threshold. The
                            // shared source allowance covers the extra pass pixels.
                            fittedBounds = bounds
                        } else if litShine, sharedLayers[index] == nil,
                           sampling.reserveShineDetail(input.extent, target: bounds, stages: passCount) {
                            // The optional detail budget covers the difference.
                            // Keep the graph's original fitted-size charge.
                            fittedBounds = bounds
                        } else if material.programs.isEmpty,
                           layer.mesh == nil || fittedPuppet || filter == .illuminatedWarp,
                           layer.effects.first?.samplesSource(at: scale) == true,
                           !material.texture.isAnimated, material.texture.first === input,
                           tint.x == 1, tint.y == 1, tint.z == 1,
                           let detail = sampling.warpSource(input.extent, target: bounds, quality: quality.sampling,
                                                            paintedWave: layer.effects.first?.isSinglePaintedWave == true) {
                            // Warp in output coordinates, sampling the finest affordable
                            // source at the displaced position before compositing.
                            if detail != input.extent {
                                let transform = CGAffineTransform(scaleX: detail.width / input.extent.width,
                                                                  y: detail.height / input.extent.height)
                                input = input.clampedToExtent().transformed(by: transform, highQualityDownsample: true)
                                    .cropped(to: detail)
                                filtered = true
                            }
                            target = bounds
                            if alignToPixels, view == nil, layer.mesh == nil, !layer.perspective,
                               layer.effects.count == 1, layer.effects[0].canAlignWarp,
                               let grid = WarpGrid(matrix: matrix, size: layer.size, anchor: anchor(layer, at: index)) {
                                alignedLayer = (index, grid)
                                target = grid.bounds
                            }
                        } else if fittedBounds == nil, batch != nil, original != nil, sharedLayers[index] == nil, layer.mesh == nil,
                                  !material.texture.nearestSampling, passCount >= 2, ceiling >= 1,
                                  layer.effects.first?.samplesSource(at: 1) == false,
                                  layer.effects.last?.samplesSource(at: 0.5) == true,
                                  caustics || layer.effects.dropLast().contains(where: { $0.samplesSource(at: 0.5) }),
                                  let fine = sampling.reserveWarpDetail(input.extent, scale: scale, stages: passCount,
                                                                        caustics: caustics,
                                                                        quality: quality.sampling) {
                            // A color pass before the first warp prevents the direct source path.
                            // Draw those passes on the finer grid without an initial mip reduction.
                            let fit = CGAffineTransform(scaleX: fine.width / input.extent.width,
                                                       y: fine.height / input.extent.height)
                            input = input.transformed(by: fit).cropped(to: fine)
                            fittedBounds = bounds
                            detailedLayer = index
                        } else {
                            let available = sampling.available
                            if filter == .shadedPuppet, ceiling >= 1 {
                                // Sample directly into the fitted grid and reuse
                                // it for the mesh draw without another mip pass.
                                input = input.transformed(by: resize).cropped(to: bounds)
                                fittedColorLayer = index
                            } else {
                                input = sampling.place(input, by: resize, croppedTo: bounds)
                            }
                            filtered = sampling.available < available
                        }
                    }
                }
                try reserve(fittedBounds ?? target ?? input.extent, passes: passCount)
            }
            if !material.programs.isEmpty { try stream?.synchronize() }
            let shaded = try material.programs.reduce(input) { try $1.apply(to: $0, time: time, canvas: canvas) }
            var colored = shaded.tint(tint, alpha: paintAlpha)
            if let illuminatedPlane, let meshPass {
                // The stock ray gates see the illuminated image. Light it in
                // its local buffer, then let the normal mesh pass place the
                // filtered pixels without a second lighting calculation.
                try reserve(colored.extent)
                imagePasses -= 1
                let plane = MeshDraw(index: index, transform: illuminatedPlane, perspective: false,
                                     color: colored, normals: nil, emissive: nil, lighting: true,
                                     roughness: material.roughness, metalness: material.metalness,
                                     emission: 0, reflection: 0, castsShadow: false,
                                     specularTint: material.specularTint, cameraShift: try pose(index).cameraShift,
                                     imageLighting: parallelImageView ? .parallel : .finite, imageState: material.imageState)
                let empty = CIImage(color: .clear).cropped(to: colored.extent)
                let focalLength = projection.height * scale / (2 * tan(fov * .pi / 360))
                colored = try meshPass.render([plane], size: colored.extent.size, lights: lights, background: empty,
                                              ambient: ambient.at(time), focalLength: focalLength, sampling: sampling,
                                              sky: skylight.at(time), displayBlending: true, imageViewport: size)
                if let texture = meshPass.colorAttachment { surfaceRenderer?.reuse(colored, texture) }
                meshPass.releaseAttachment()
            }
            // On an SDR target the source color of a translucent sprite
            // saturates before source-over blending. Unbounded highlights
            // otherwise brighten even nearly transparent edges of a star.
            // Refractive sprites must sample the backdrop before this clamp.
            if !bloom.hdr, !linearMeshes, layer.particles != nil, case .normal = layer.blend,
               material.distortion == nil, material.brightness > 1 {
                colored = colored.applyingFilter("CIColorClamp")
            }
            // A constant local filter (often a masked blur) before an
            // animated warp has the same pixels every tick. Reuse its
            // upload independently of final camera placement.
            let staticPrefix = layer.effects.count > 1 && layer.effects[0].isFixedImageFilter &&
                layer.effects[1].fragmentCount > 0 && target == nil && original != nil
            // Only a linear sequence of local Metal passes owns all of its
            // intermediates. Other operations may hold a lazy CI dependency
            // or keep their input for temporal feedback.
            let localChain = layer.effects.count >= 3 && original != nil && stream?.hasOrderedConsumer == true &&
                layer.effects.allSatisfy(\.isSurfacePass)
            let depthPointer = view == nil
                ? SceneComposition.depthPointer(parallaxPointer, transform: matrix, size: layer.size)
                : parallaxPointer
            var intermediate: MTLTexture?
            return try layer.effects.enumerated().reduce(colored) { image, stage in
                if stage.element.requiresCompletion { try stream?.synchronize() }
                var source = image
                if staticPrefix, stage.offset == 1, let original, let renderer = surfaceRenderer {
                    let key = index + layers.count
                    source = try artworkCache.place(image, index: key, transform: .identity, source: original,
                                                    renderer: renderer, modulation: tint, filtered: filtered)
                    if let upload = artworkCache.texture(for: source, index: key) {
                        renderer.reuse(source, upload)
                    }
                }
                var hit: CGPoint? = pointerInput == nil && stage.element.usesCursorRipple ? nil : pointer
                let xray = stage.element.usesXRay
                if stage.element.usesCursorRipple || xray, view == nil, !material.readsCanvas || composition != nil {
                    let fallback = xray ? CGPoint(x: 0.5, y: 0.5) : nil
                    hit = WorkshopRipple.project(pointerInput ?? fallback, output: size, matrix: matrix,
                                                 size: layer.isText ? source.extent.size : layer.size,
                                                 pivot: anchor(layer, at: index), clipToLayer: !xray)
                }
                // A Full Composition mask spans the authored scene, even
                // when Fill crops it. The backdrop already includes parallax.
                let waterProjection = material.readsCanvas && layer.usesLayerResolution && !layer.adjustable && view == nil
                    ? CGSize(width: projection.width * dx, height: projection.height * dy) : nil
                let backdrop = stage.element.acceptsLocalBackdrop ? composition ?? canvas : canvas
                var visibleRegion: CGRect?
                if let visiblePlane {
                    if stage.offset == layer.effects.count - 1 {
                        visibleRegion = visiblePlane
                    } else if stage.offset == layer.effects.count - 2, !staticPrefix {
                        visibleRegion = layer.effects[stage.offset + 1].flowInputRegion(visiblePlane, time: time)
                    }
                }
                var magnification = CGSize(width: 1, height: 1)
                if material.readsCanvas && layer.usesLayerResolution {
                    // A local capture is already fitted to the authored
                    // layer. Magnifying it again shrinks the blur grid.
                    if let composition {
                        magnification = CGSize(width: composition.extent.width / layer.size.width,
                                               height: composition.extent.height / layer.size.height)
                    } else {
                        magnification = CGSize(width: hypot(matrix.a, matrix.b), height: hypot(matrix.c, matrix.d))
                    }
                }
                // A fullscreen precise blur samples the current framebuffer.
                // Scaling its tap spacing by the scene projection a second
                // time makes the blur narrower on lower resolution displays.
                let screenBlur = layer.fullscreen && stage.element.isPreciseBlur
                let result = try stage.element.apply(to: source, time: time, canvas: backdrop, spectrum: spectrum,
                                        implicitBarBackdrop: stage.offset == 0 && layer.implicitBarBackdrop,
                                        compositeBlur: compositeBlur && source === canvas,
                                        visiblePlane: visibleRegion,
                                        pointer: hit ?? .zero, pointerActive: hit != nil, pointerDown: pointerDown,
                                        parallaxPointer: depthPointer,
                                        waterProjection: waterProjection,
                                        previousLayers: inputs, grid: alignedLayer?.index == index ? alignedLayer?.grid : nil,
                                        target: stage.offset == 0 ? target : nil,
                                        pointScroll: pointScroll, artwork: stage.offset == 0 ? original : nil,
                                        filtered: filtered, sourceTint: tint,
                                        normalized: material.texture.normalizedArtwork,
                                        canvasScale: material.readsCanvas && !screenBlur ? scale : 1,
                                        magnification: magnification,
                                        artworkSize: stage.element.directLight ? layer.size : artworkSize,
                                        renderer: surfaceRenderer)
                if localChain, result !== source {
                    let output = surfaceRenderer?.texture(for: result)
                    if let intermediate, let output, intermediate !== output {
                        stream?.recycleIntermediate(intermediate)
                    }
                    intermediate = output
                }
                return result
            }
        }
        for index in inputOrder {
            let layer = layers[index]
            guard let id = sharedLayers[index], let material = layer.material else {
                throw SceneDrawingError.invalid("effect dependency")
            }
            let layerColor = material.usesLayerColor ? layer.tint.at(time) : .white
            let tint = layerColor * material.tint(at: time) * (layer.brightness.at(time).x * material.brightness)
            let image = try shade(index, layer, material, pose(index).transform, tint)
            try reserve(image.extent)
            inputs[id] = image
        }
        var boundary = checkpoint
        var scrollTiles: [(offset: CGPoint, clip: CGRect)]?
        func compose(_ source: CIImage, layer: Layer, over backdrop: CIImage) throws -> CIImage {
            guard let blend = layer.colorBlend else {
                return layer.blend.composite(source, over: backdrop).cropped(to: output)
            }
            // A layer blend runs in screen space, after shading, opacity and
            // placement. Pixels outside the transformed quad are transparent.
            // For small overlays restrict the compute pass and its two
            // uploads to the actual overlap. Replace the tile including
            // coverage, since it already contains the original backdrop.
            let clip = source.extent.intersection(output)
            if !clip.isEmpty, clip == clip.integral, clip.width * clip.height * 16 <= output.width * output.height {
                try reserve(clip)
                let local = CGAffineTransform(translationX: -clip.minX, y: -clip.minY)
                let front = source.cropped(to: clip).transformed(by: local)
                let back = backdrop.cropped(to: clip).transformed(by: local)
                let tile = try blend.renderer.composite(front, over: back, mode: blend.mode)
                let result = tile.transformed(by: local.inverted())
                return result.applyingFilter("CIBlendWithAlphaMask", parameters: [
                    kCIInputBackgroundImageKey: backdrop,
                    kCIInputMaskImageKey: CIImage(color: .white).cropped(to: clip),
                ]).cropped(to: output)
            }
            try reserve(output)
            let clipped = source.cropped(to: output)
            let foreground = clipped.extent == output ? clipped
                : clipped.composited(over: CIImage(color: .clear).cropped(to: output))
            return try blend.renderer.composite(foreground, over: backdrop, mode: blend.mode)
        }
        func localImage(_ children: [Int], parent: Layer, matrix: CGAffineTransform,
                        inheritedAlpha: Double) throws -> (CIImage, CGAffineTransform)? {
            // Preserve the authored axes even when the rectangle is rotated,
            // mirrored or partly off screen. Bound allocations before capture.
            let width = parent.size.width, height = parent.size.height
            let origin = matrix.translatedBy(x: -parent.anchor.x * width, y: -parent.anchor.y * height)
            let area = CGRect(x: 0, y: 0, width: width, height: height).applying(origin)
            guard area.intersects(output) else { return nil }
            guard area.width < 16_777_216, area.height < 16_777_216 else {
                throw SceneDrawingError.budget("composition coverage")
            }
            let bounds = CGRect(x: 0, y: 0, width: ceil(min(width, width * hypot(matrix.a, matrix.b))),
                                height: ceil(min(height, height * hypot(matrix.c, matrix.d))))
            guard bounds.width <= 16_384, bounds.height <= 16_384,
                  bounds.width * bounds.height <= 16_777_216 else {
                throw SceneDrawingError.budget("composition size")
            }
            try reserve(bounds)
            let placement = origin.scaledBy(x: width / bounds.width, y: height / bounds.height)
            let inverse = placement.inverted()
            // The copied SDR framebuffer has already clipped highlights.
            // Otherwise a later darkening mask reveals out-of-range colors.
            let background = bloom.hdr || linearMeshes ? canvas : canvas.applyingFilter("CIColorClamp")
            var image = parent.transparentComposition ? CIImage(color: .clear).cropped(to: bounds)
                : background.transformed(by: inverse).cropped(to: bounds)
            if image.extent != bounds {
                // An offscreen edge must not move the filter origin or compress its UV range.
                image = image.composited(over: CIImage(color: .clear).cropped(to: bounds))
            }
            for child in children {
                let layer = layers[child]
                let state = try pose(child)
                let transform = state.transform
                guard let material = layer.material, state.alpha * material.alpha(at: time) > 0,
                      abs(transform.a * transform.d - transform.b * transform.c) > 1e-12 else { continue }
                let color = material.usesLayerColor ? layer.tint.at(time) : .white
                let tint = color * material.tint(at: time) * (layer.brightness.at(time).x * material.brightness)
                let source = try sharedLayers[child].flatMap { inputs[$0] }
                    ?? shade(child, layer, material, transform, tint)
                let displayed = layer.isText ? source.extent.size : layer.size
                let pivot = anchor(layer, at: child)
                let local = transform.translatedBy(x: -pivot.x * displayed.width, y: -pivot.y * displayed.height)
                    .scaledBy(x: displayed.width / source.extent.width, y: displayed.height / source.extent.height)
                    .concatenating(inverse)
                let coverage = source.extent.applying(local)
                guard coverage.width < 16_777_216, coverage.height < 16_777_216 else {
                    throw SceneDrawingError.budget("composition child")
                }
                // The enclosing fade is applied once to the finished group.
                let foreground = source.tint(.white, alpha: (state.alpha / inheritedAlpha) * material.alpha(at: time))
                    .transformed(by: local).cropped(to: bounds)
                image = layer.blend.composite(foreground, over: image).cropped(to: bounds)
            }
            return (image, placement)
        }
        // Adjacent sprite layers can blend in order on one attachment.
        // Resolve it before any reader of the canvas or depth batch.
        var pendingSprites: SpriteBatch?
        func flushSprites() throws {
            guard let batch = pendingSprites, let spritePass else { return }
            pendingSprites = nil
            guard !batch.instances.isEmpty else { return }
            try reserve(output)
            canvas = try spritePass.draw(batch, over: canvas, normalMap: nil, refraction: nil)
        }
        // Templates are compiled surfaces but never draw by themselves.
        // Merge live instances at their script indices, accounting for
        // non-drawing layers and layers with multiple material passes.
        var ordered = surfaces
        var spawns = [Int: ScriptParticlePool.Instance]()
        let templates = bindings.particleTemplates
        if !templates.isEmpty {
            let originalCount = layers.count - templates.count
            guard compiledSurfaceCount - templates.count + bindings.spawnedParticles.count <= 256 else {
                throw SceneDrawingError.budget("scene surfaces")
            }
            var capacity = compiledParticleCount
            for index in templates.values { capacity -= layers[index].particles?.capacity ?? 0 }
            ordered.removeAll { $0.index >= originalCount }
            var cursor = 0
            for (offset, spawn) in bindings.spawnedParticles.sorted(by: { $0.index < $1.index }).enumerated() {
                guard let template = templates[spawn.path], let material = layers[template].material else {
                    throw SceneDrawingError.invalid("SceneScript particle layer")
                }
                capacity += layers[template].particles?.capacity ?? 0
                if spritePass == nil && capacity > 256 { throw SceneDrawingError.budget("active particles") }
                while cursor < ordered.count, ordered[cursor].index < spawn.index - offset { cursor += 1 }
                ordered.insert((template, material), at: cursor)
                spawns[cursor] = spawn
                cursor += 1
            }
        }
        for (position, surface) in ordered.enumerated() {
            let (index, material) = surface
            let layer = layers[index]
            let state = try pose(index)
            let alpha = state.alpha * material.alpha(at: time)
            let matrix = state.transform
            guard alpha > 0, abs(matrix.a * matrix.d - matrix.b * matrix.c) > 1e-12 else { continue }
            let layerColor = material.usesLayerColor ? layer.tint.at(time) : .white
            let tint = layerColor * material.tint(at: time) * (layer.brightness.at(time).x * material.brightness)
            let mergeSprites = layer.particles != nil && material.distortion == nil && material.normals == nil &&
                !material.readsCanvas && material.programs.isEmpty && layer.effects.isEmpty && !material.texture.isVideo
            if !mergeSprites { try flushSprites() }
            if layer.mesh == nil { try flushModels() }
            if layer.particles != nil || layer.mesh != nil || material.readsCanvas || localGroups[index] != nil ||
                !material.programs.isEmpty || !layer.effects.allSatisfy(\.independentOfCanvas) {
                try batch?.flush(over: &canvas)
            }
            // A zero-alpha boundary can disappear at draw time. Delay the
            // checkpoint until the next visible layer, and reject a split
            // inside a depth batch instead of changing its occlusion.
            if let page = boundary, index >= page.index {
                guard models.isEmpty else { throw SceneDrawingError.budget("layer effects") }
                try flushSprites()
                try reserve(output)
                try batch?.flush(over: &canvas)
                if stream?.texture(for: canvas) == nil {
                    canvas = try page.renderer.flatten(canvas, bounds: output, asCanvas: batch != nil)
                }
                boundary = nil
            }
            if spectrum.isEmpty, layer.mesh == nil, layer.particles == nil, material.programs.isEmpty,
               !material.readsCanvas, layer.effects.first?.clearsSilentBars(at: time) == true,
               layer.effects.dropFirst().allSatisfy(\.preservesSilence),
               layer.colorBlend == nil, case .normal = layer.blend {
                drawn = true
                continue
            }
            // The canvas shortcut is valid only when the composition's
            // local axes span the output exactly. Cropping away overscan
            // before the effect would stretch its mask to the viewport.
            if let children = localGroups[index], view == nil,
               !children.isEmpty || matrix.b != 0 || matrix.c != 0 ||
                abs(layer.size.width * matrix.a - output.width) > 0.0001 ||
                abs(layer.size.height * matrix.d - output.height) > 0.0001 ||
                abs(matrix.tx - layer.anchor.x * output.width) > 0.0001 ||
                abs(matrix.ty - layer.anchor.y * output.height) > 0.0001 ||
                layer.effects.contains(where: \.usesProjectedNoise) ||
                ((abs(matrix.a) > 1 || abs(matrix.d) > 1) && layer.effects.contains(where: \.usesQuarterBlur)) {
                guard let (input, placement) = try localImage(children, parent: layer, matrix: matrix,
                                                            inheritedAlpha: state.attachmentAlpha) else { continue }
                let filtered = try shade(index, layer, material, matrix, tint, composition: input)
                let source = filtered.tint(.white, alpha: alpha).cropped(to: input.extent)
                    .transformed(by: placement).cropped(to: output)
                canvas = try compose(source, layer: layer, over: canvas)
                drawn = true
                continue
            }
            if let group = scrollingBackground, index == group.parent,
               matrix.b == 0, matrix.c == 0, matrix.a > 0, matrix.d > 0 {
                let area = CGRect(x: -layer.anchor.x * layer.size.width, y: -layer.anchor.y * layer.size.height,
                                  width: layer.size.width, height: layer.size.height).applying(matrix)
                let phase = layer.effects[0].compositionPhase(at: time)
                guard phase.x.isFinite, phase.y.isFinite, area.width < 16_777_216, area.height < 16_777_216 else {
                    throw SceneDrawingError.budget("composition scroll")
                }
                // Split at the wrap seam. The translated source and its
                // reappearing edge are disjoint, even for translucent art.
                let x = phase.x - floor(phase.x), y = phase.y - floor(phase.y)
                var tiles = [(offset: CGPoint, clip: CGRect)]()
                for row in 0...(y == 0 ? 0 : 1) {
                    for column in 0...(x == 0 ? 0 : 1) {
                        let dx = (CGFloat(column) - x) * area.width
                        let dy = (CGFloat(row) - y) * area.height
                        let clip = area.intersection(area.offsetBy(dx: dx, dy: dy)).intersection(output)
                        if !clip.isEmpty { tiles.append((CGPoint(x: dx, y: dy), clip)) }
                    }
                }
                scrollTiles = tiles
                drawn = true
                continue
            }
            let source: CIImage
            var filteredTexture: MTLTexture?
            var planeTexture: MTLTexture?
            var scrollUV: SIMD4<Float>?
            var linearPlane: PlacedArtwork.LinearPlane?
            var planeOpacity: Float = 1
            var scroll: MeshDraw.Scroll?
            let displayPlane = layer.lit && material.imageLighting && material.imageLightModel != .off &&
                layer.mesh?.imagePlaneSize != nil && layer.additionalMaterials.isEmpty &&
                view == nil && !layer.perspective && !linearMeshes && !bloom.hdr && !layer.castsShadow &&
                !material.detailInAlpha && material.meshProgram == nil && material.programs.isEmpty &&
                !material.readsCanvas && sharedLayers[index] == nil
            let meshTransform = try layer.mesh.map { mesh in
                let transform = layer.meshTransform(mesh, state: state, time: time, world: view != nil)
                guard (0..<4).allSatisfy({ column in
                    (0..<4).allSatisfy { row in abs(transform[column][row]) <= 16_777_216 }
                }) else { throw SceneDrawingError.budget("mesh transform") }
                return transform
            }
            // Retain the original draw for materials requiring an environment
            // or auxiliary maps, whose UVs must stay registered with the mesh.
            let localLighting = displayPlane && imagePasses > 0 && material.imageLightModel == .finite &&
                material.mask == nil && material.normals == nil && material.emissive == nil && material.lightMap == nil &&
                material.emission == 0 && material.emissionTrack == nil && layer.reflection == 0 && layer.localImageOpacity &&
                layer.effects.contains { $0.castsRays(at: time) }
            let canvasPlane = batch != nil && layer.mesh == nil && layer.particles == nil &&
                !layer.isText && !material.readsCanvas && material.programs.isEmpty && layer.effects.count == 1 &&
                layer.colorBlend == nil && sharedLayers[index] == nil && scrollTiles == nil
            // Address only the visible part of a scrolling background. The
            // texture and wrap period stay fixed while the phase advances.
            let directScroll = (canvasPlane || (displayPlane && alpha == 1)) &&
                tint.x == 1 && tint.y == 1 && tint.z == 1 && material.texture.normalizedArtwork
            let projectedPlane = CGSize(width: layer.size.width * hypot(matrix.a, matrix.b),
                                        height: layer.size.height * hypot(matrix.c, matrix.d))
            // For ordinary minified stills, use the closest authored mip
            // in log space. Keep the scene pivot and placement unchanged.
            var stillSource = material.texture.first
            if let half = material.texture.authoredHalf, view == nil, layer.mesh == nil,
               !layer.perspective, layer.particles == nil, layer.effects.isEmpty, material.programs.isEmpty,
               !material.readsCanvas, sharedLayers[index] == nil,
               max(projectedPlane.width / half.extent.width, projectedPlane.height / half.extent.height) <= sqrt(2) {
                stillSource = half
            }
            var scrolling: (CIImage, MTLTexture, MeshDraw.Scroll)?
            if directScroll, let pixels = material.texture.decodedStill, let renderer = surfaceRenderer,
               let motion = LayerEffect.planeScroll(layer.effects, at: time),
               let texture = try artworkCache.plane(pixels, index: index, projected: projectedPlane, renderer: renderer, scroll: displayPlane) {
                // Count the scrolling surface once, including on cache hits.
                // Its UV transform replaces the separate effect passes.
                try reserve(artworkCache.planeBounds(at: index))
                scrolling = (pixels, texture, motion)
            }
            if canvasPlane, let batch, let (_, texture, motion) = scrolling {
                let textureBounds = CGRect(x: 0, y: 0, width: texture.width, height: texture.height)
                let pivot = anchor(layer, at: index)
                let placement = matrix.translatedBy(x: -pivot.x * layer.size.width, y: -pivot.y * layer.size.height)
                    .scaledBy(x: layer.size.width / textureBounds.width, y: layer.size.height / textureBounds.height)
                let bounds = textureBounds.applying(placement)
                if bounds.width < 16_777_216, bounds.height < 16_777_216,
                   batch.append(texture, transform: placement, alpha: alpha, blend: layer.blend, scroll: motion.phase) {
                    drawn = true
                    continue
                }
            }
            if displayPlane, let (pixels, texture, motion) = scrolling {
                source = pixels
                planeTexture = texture
                scrollUV = artworkCache.planeUV(at: index)
                scroll = motion
            } else if spritePass != nil, layer.particles?.sequence != nil {
                // A sequence takes only the logical sprite size here.
                // The batch applies color and opacity to each atlas cell.
                source = material.texture.first
            } else if material.meshProgram != nil {
                // These samples carry data channels. Tint and coverage must
                // be applied to the finished surface, not its input maps.
                source = material.texture.first
            } else if stillSource !== material.texture.first {
                source = stillSource.tint(tint, alpha: alpha)
            } else {
                // A single normal composition blur already has the backdrop
                // in its last pass. No intervening consumer needs its layer.
                var compositeBlur = false
                if material.readsCanvas, layer.effects.count == 1, layer.mesh == nil, layer.particles == nil,
                   layer.colorBlend == nil, case .normal = layer.blend, alpha == 1, batch != nil,
                   sharedLayers[index] == nil, stream?.texture(for: canvas) != nil {
                    compositeBlur = true
                }
                // Limit final orthographic warps to visible texels. An earlier
                // pass can use this region only if the next read is bounded.
                var visible: CGRect?
                let localShake = canvasPlane && layer.effects[0].startsWithShake && view == nil &&
                    !layer.perspective && anchor(layer, at: index) == layer.anchor
                if displayPlane || localShake, !layer.fitMesh, matrix.b == 0, matrix.c == 0, matrix.a > 0, matrix.d > 0,
                   projectedPlane.width > output.width * (localShake ? 1.25 : 1.5), layer.rotationDegrees(at: time).x == 0,
                   layer.rotationDegrees(at: time).y == 0, projectedPlane.height > 0 {
                    visible = CGRect(x: layer.anchor.x - matrix.tx / projectedPlane.width,
                                     y: layer.anchor.y - matrix.ty / projectedPlane.height,
                                     width: output.width / projectedPlane.width, height: output.height / projectedPlane.height)
                }
                let filtered = try sharedLayers[index].flatMap { inputs[$0] }
                    ?? shade(index, layer, material, matrix, tint, alignToPixels: scrollTiles == nil && sharedLayers[index] == nil,
                             compositeBlur: compositeBlur, visiblePlane: visible, illuminatedPlane: localLighting ? meshTransform : nil)
                if compositeBlur, stream?.texture(for: filtered) != nil {
                    canvas = filtered
                    drawn = true
                    continue
                }
                filteredTexture = surfaceRenderer?.texture(for: filtered)
                if filteredTexture != nil { scrollUV = surfaceRenderer?.stripUV(for: filtered) }
                source = localLighting || paintsOpacity(layer, material) ? filtered : filtered.tint(.white, alpha: alpha)
            }
            if let mesh = layer.mesh, let transform = meshTransform {
                if localLighting {
                    models.append(MeshDraw(index: index, transform: transform, perspective: false, color: source,
                                           normals: nil, emissive: nil, lighting: false, roughness: 0, metalness: 0,
                                           emission: 0, reflection: 0, castsShadow: false, additive: layer.blend.isAdditive,
                                           imageState: material.imageState, surfaceTexture: filteredTexture))
                    continue
                }
                let perSurface = !layer.additionalMaterials.isEmpty
                let reflection = perSurface ? (material.reflectivity ?? 0) : layer.reflection
                // Unmasked lit image layers sample the already painted scene.
                // A clear color by itself is not a reflection environment.
                let hasBackdrop = drawn || !material.imageLighting || material.mask != nil
                let imageLayer = view == nil && !layer.perspective && (layer.imagePuppet || mesh.imagePlaneSize != nil)
                // RG88 normals use gray and alpha even on flat image planes.
                // BC-compressed planes retain their RGB normal interpretation.
                let normalFormat = material.normals?.texFormat
                let litPlane = imageLayer && mesh.imagePlaneSize != nil && material.imageLighting && material.meshProgram == nil
                // Only bypass the logical resize for unmodified artwork. A tint,
                // mask or effect baked into the color must still reach the GPU.
                let color = litPlane && source === material.texture.first ? material.texture.decodedStill ?? source : source
                // A display-space image shader would undo the linear upload
                // immediately. Reuse the exact filtered or decoded pixels.
                if displayPlane, planeTexture == nil {
                    planeTexture = filteredTexture
                    if filteredTexture != nil, !paintsOpacity(layer, material) { planeOpacity = Float(alpha) }
                    if planeTexture == nil, alpha == 1, layer.effects.isEmpty, color === material.texture.decodedStill,
                       material.texture.normalizedArtwork, let renderer = surfaceRenderer {
                        if projectedPlane.width < color.extent.width || projectedPlane.height < color.extent.height {
                            linearPlane = artworkCache.linearPlane(color, index: index, projected: projectedPlane)
                        }
                        if linearPlane == nil {
                            planeTexture = try artworkCache.plane(color, index: index, projected: projectedPlane, renderer: renderer)
                        }
                    }
                }
                func planeMap(_ texture: Texture?) -> CIImage? {
                    if imageLayer, material.imageLighting, material.meshProgram == nil,
                       let pixels = texture?.decodedStill { return pixels }
                    return texture?.frame(at: time)
                }
                var imageLighting = MeshDraw.ImageLighting.off
                if material.imageLighting, view == nil, !layer.perspective {
                    imageLighting = material.imageLightModel
                    if imageLighting == .finite && parallelImageView { imageLighting = .parallel }
                }
                models.append(MeshDraw(index: index, transform: transform, perspective: layer.perspective,
                                       color: color, normals: planeMap(material.normals),
                                       emissive: material.emissive?.frame(at: time), lighting: perSurface ? material.lighting : layer.lit,
                                       roughness: material.roughness, metalness: material.metalness,
                                       emission: (material.emissionTrack?.at(time).x ?? material.emission).clamped(to: 0...64),
                                       reflection: quality.reflections && hasBackdrop ? reflection : 0,
                                       castsShadow: layer.castsShadow,
                                       posedVertices: try layer.puppet?.isStatic == false
                                            ? layer.puppet?.vertices(in: rig(index), indexed: true) : nil,
                                       mask: planeMap(material.mask), specularTint: material.specularTint,
                                       emissiveColor: material.emissiveColor, vertexRange: material.vertexRange,
                                       lightMap: material.lightMap?.frame(at: time), detailInAlpha: material.detailInAlpha,
                                       secondUV: material.secondUV,
                                       additive: (perSurface ? material.blend : layer.blend).isAdditive,
                                       cameraShift: state.cameraShift,
                                       imageLighting: imageLighting,
                                       imageState: imageLayer ? material.imageState : nil,
                                       tileColor: mesh.imagePlaneSize == nil && material.texture.repeatsAtEdges,
                                       tileNormals: mesh.imagePlaneSize == nil && material.normals?.repeatsAtEdges == true,
                                       fittedColor: fittedColorLayer == index,
                                       surfaceTexture: planeTexture ?? surfaceRenderer?.texture(for: color),
                                       displayOpacity: planeTexture != nil ? planeOpacity : nil, scroll: scroll, scrollUV: scrollUV,
                                       linearPlane: linearPlane,
                                       normalFormat: mesh.imagePlaneSize == nil || normalFormat == 8 ? normalFormat : nil,
                                       program: material.meshProgram, reflected: quality.reflections && layer.reflected,
                                       modulation: SIMD4(Float(tint.x), Float(tint.y), Float(tint.z), Float(alpha))))
                continue
            }
            if let particles = layer.particles {
                let spawn = spawns[position]
                guard let particleTime = spawn.map({ max(0, time - $0.start) }) ??
                    bindings.particlePlaybackTime(for: index, at: time) else { continue }
                let placement = spawn.map {
                    state.transform.translatedBy(x: $0.origin.x, y: $0.origin.y)
                } ?? state.transform
                // In a sheet draw the shader samples both maps at the particle's own atlas UV.
                let normalMap = particles.sequence == nil ? material.normals?.frame(at: time)
                    : material.normals?.frames.first?.source
                let batch = pendingSprites ?? spritePass?.batch(output, over: canvas,
                    normalMap: normalMap, refraction: material.distortion, budget: particleBudget)
                batch?.clampRefraction = !bloom.hdr && !linearMeshes
                batch?.immutableSource = particles.sequence?.page ?? (material.texture.isAnimated ? nil : material.texture.first)
                batch?.decodedSource = particles.sequence == nil ? material.texture.decodedStill : nil
                let units = view == nil ? scale : 1
                if try particles.draw(source, time: particleTime, transform: placement,
                                      blend: layer.blend, canvas: &canvas, pointer: cursor, spectrum: spectrum,
                                      wind: wind.acceleration.applying(camera), camera: view == nil ? camera : nil,
                                      budget: particleBudget, batch: batch, instance: spawn?.id ?? 0,
                                      inherited: spawn.map { ParticleAppearance(size: $0.size, opacity: 1, tint: .white) },
                                      world: view.map { WorldParticleProjection(clip: $0.clip, size: size,
                                          z: state.z, zScale: state.zScale) },
                                      perspective: view == nil ? ParticlePerspective(focalLength: particleFocalLength * scale,
                                          z: state.z, zScale: state.zScale) : nil,
                                      moteDepth: SIMD2(state.z / units, state.zScale / units),
                                      moteSink: batch?.appendMote, sheet: batch.flatMap { page in
                                          particles.sequence.map { .init(sequence: $0, batch: page, tint: tint, opacity: alpha) }
                                      }, birthGate: bindings.particleBirthGate(for: index)) {
                    if mergeSprites {
                        pendingSprites = batch
                    } else if let batch, let spritePass, !batch.instances.isEmpty {
                        try reserve(output)
                        canvas = try spritePass.draw(batch, over: canvas, normalMap: normalMap,
                                                     refraction: material.distortion)
                    }
                    drawn = true
                }
                continue
            }
            if material.readsCanvas {
                // A disabled passthrough on the opaque SDR canvas is an identity.
                if source === canvas, batch != nil, layer.colorBlend == nil, case .normal = layer.blend,
                   stream?.texture(for: canvas) != nil {
                    drawn = true
                    continue
                }
                // A full-screen filter has already sampled its backdrop.
                // Composite its independent result on that attachment.
                if let batch, let texture = filteredTexture, source.extent == output,
                   stream?.texture(for: canvas) !== texture,
                   batch.append(texture, transform: .identity, alpha: alpha,
                                blend: layer.blend, mode: layer.colorBlend?.mode) {
                    if layer.colorBlend != nil { try reserve(output) }
                } else {
                    canvas = try compose(source, layer: layer, over: canvas)
                }
                drawn = true
                continue
            }
            if let scrollTiles, scrollingBackground?.children.contains(index) == true {
                let size = layer.size
                let base = matrix.translatedBy(x: -layer.anchor.x * size.width, y: -layer.anchor.y * size.height)
                    .scaledBy(x: size.width / source.extent.width, y: size.height / source.extent.height)
                for tile in scrollTiles {
                    let transform = base.concatenating(CGAffineTransform(translationX: tile.offset.x, y: tile.offset.y))
                    let bounds = source.extent.applying(transform)
                    guard bounds.width < 16_777_216, bounds.height < 16_777_216 else {
                        throw SceneDrawingError.budget("layer coverage")
                    }
                    let clip = bounds.integral.intersection(tile.clip)
                    guard !clip.isEmpty else { continue }
                    let image = sampling.place(source, by: transform, croppedTo: clip,
                                               pageSize: layer.effects.isEmpty ? material.texture.pageSize : nil)
                    canvas = try compose(image, layer: layer, over: canvas)
                    drawn = true
                }
                continue
            }
            let displayed = layer.isText ? source.extent.size : layer.size
            let pivot = anchor(layer, at: index)
            let placement = alignedLayer?.index == index ? alignedLayer?.grid.placement : nil
            let transform = placement ?? state.transform
                .translatedBy(x: -pivot.x * displayed.width, y: -pivot.y * displayed.height)
                .scaledBy(x: displayed.width / source.extent.width, y: displayed.height / source.extent.height)
            let bounds = source.extent.applying(transform)
            guard bounds.intersects(output), bounds.width > 0, bounds.height > 0 else { continue }
            guard bounds.width < 16_777_216, bounds.height < 16_777_216 else {
                throw SceneDrawingError.budget("layer coverage")
            }
            let clip = output.intersection(bounds.integral)
            // Shader outputs already match the fitted layer size. Skip
            // re-filtering subpixel round-off when placing those textures.
            let inverse = transform.inverted()
            let prefiltered = fittedColorLayer == index ||
                layer.isText && LayerEffect.prefilteredCaption(layer.effects, at: time)
            let footprint = prefiltered ? 1 : max(hypot(inverse.a, inverse.b), hypot(inverse.c, inverse.d))
            let point = material.texture.nearestSampling && material.programs.isEmpty &&
                (layer.effects.isEmpty || (layer.effects.count == 1 &&
                    layer.effects[0].scrollExtent(material.texture.first.extent, time: time) != nil))
            // A moving camera changes placement every frame, even when the
            // decoded texels never change. Keep those texels in object space.
            let cacheable = material.programs.isEmpty && sharedLayers[index] == nil &&
                !material.texture.isAnimated && layer.effects.allSatisfy(\.isFixedImageFilter)
            let enlarged = abs(transform.a) > 1 || abs(transform.d) > 1
            let page = layer.effects.isEmpty ? material.texture.pageSize : nil
            if let batch, filteredTexture == nil, cacheable, !point,
               !enlarged || material.texture.wrapped == nil || !layer.effects.isEmpty,
               footprint <= 1 || page == nil || page == source.extent.size ||
                   (footprint <= 2 && source.extent.width.truncatingRemainder(dividingBy: 2) == 0 && source.extent.height.truncatingRemainder(dividingBy: 2) == 0),
               layer.isText || parallax != 0 || shake.at(time).x > 0,
               footprint <= 2 || (source.extent.width * source.extent.height <= 1_048_576 &&
                   source.extent.width >= 2 && source.extent.height >= 2),
               let texture = try artworkCache.moving(source, source: material.caption?.currentImage ?? stillSource,
                                                     index: index, renderer: batch.renderer,
                                                     modulation: Vector(tint.x, tint.y, tint.z, alpha),
                                                     byteSource: layer.effects.isEmpty && material.texture.normalizedArtwork &&
                                                        max(tint.x, tint.y, tint.z) <= 1,
                                                     mipmapped: footprint > 2),
               batch.append(texture, transform: transform, blend: layer.blend, mode: layer.colorBlend?.mode,
                            footprint: footprint, sampling: sampling, clip: clip) {
                if layer.colorBlend != nil { try reserve(output) }
                drawn = true
                continue
            }
            // The logical image retains its full extent. A direct draw
            // starts at the first stored column of the visible strip.
            var storageTransform = transform
            if let uv = scrollUV, let texture = filteredTexture {
                let first = (-CGFloat(uv.z) * CGFloat(texture.width)).rounded()
                storageTransform = transform.translatedBy(x: first, y: 0)
            }
            if let batch, let texture = filteredTexture, source.extent.origin == .zero,
               footprint <= 2, !point,
               batch.append(texture, transform: storageTransform, alpha: alpha, blend: layer.blend,
                            mode: layer.colorBlend?.mode, footprint: detailedLayer == index ? 1 : footprint,
                            sampling: sampling, clip: clip, fittedEffect: !layer.effects.isEmpty) {
                if layer.colorBlend != nil { try reserve(output) }
                drawn = true
                continue
            }
            let initialBudget = sampling.available
            var rendered: CIImage
            if point {
                rendered = source.samplingNearest().transformed(by: transform).cropped(to: clip)
            } else if prefiltered {
                rendered = source.placed(by: transform, croppedTo: clip)
            } else if let wrapped = material.texture.wrapped, layer.effects.isEmpty, material.programs.isEmpty,
               transform.b == 0, transform.c == 0, abs(transform.a) > 1 || abs(transform.d) > 1 {
                rendered = wrapped.tint(tint, alpha: alpha).transformed(by: transform).cropped(to: clip)
            } else {
                let storage = layer.effects.isEmpty && material.programs.isEmpty ? material.texture.pageSize : nil
                rendered = sampling.place(source, by: transform, croppedTo: clip, pageSize: storage)
            }
            // The sampling budget can change when earlier layers appear.
            // Never reuse a bilinear placement in place of a mip reduction.
            let reducedArtwork = sampling.available < initialBudget
            if (reducedArtwork || batch != nil), let renderer = surfaceRenderer,
               !linearMeshes, !bloom.hdr, cacheable, material.caption == nil {
                rendered = try artworkCache.place(rendered, index: index, transform: transform,
                                                   source: stillSource, renderer: renderer,
                                                   modulation: Vector(tint.x, tint.y, tint.z, alpha), filtered: reducedArtwork)
                if let batch, let texture = artworkCache.texture(for: rendered, index: index),
                   batch.append(texture, transform: .init(translationX: rendered.extent.minX, y: rendered.extent.minY),
                                blend: layer.blend, mode: layer.colorBlend?.mode) {
                    if layer.colorBlend != nil { try reserve(output) }
                    drawn = true
                    continue
                }
            }
            // A clock or animated overlay should only resolve its own
            // cropped pixels. Keep the much larger backdrop in tile memory.
            if let batch, batch.hasBackdrop, try batch.appendOverlay(rendered, blend: layer.blend, mode: layer.colorBlend?.mode) {
                if layer.colorBlend != nil { try reserve(output) }
                drawn = true
                continue
            }
            try batch?.flush(over: &canvas)
            canvas = try compose(rendered, layer: layer, over: canvas)
            drawn = true
        }
        try flushSprites()
        try flushModels()
        try batch?.flush(over: &canvas)
        if !volumes.isEmpty, let lightVolume, let stream {
            canvas = try lightVolume.apply(volumes, over: canvas, stream: stream, reserve: reserve)
            drawn = true
        }
        // A fade-in or a scripted reveal can start with only the clear color.
        // A permanently hidden graph still fails the warm-up check.
        guard drawn || canRevealLayer else { throw SceneDrawingError.empty }
        // Close only a remaining lazy tail. The queued consumer can then
        // upscale the resolved texture without another full-size CI pass.
        if batch != nil, let renderer = surfaceRenderer, renderer.stream.hasOrderedConsumer,
           renderer.stream.texture(for: canvas) == nil {
            canvas = try renderer.flatten(canvas, bounds: output, asCanvas: true)
        }
        guard quality.postProcessing else { return canvas }
        let result = try bloom.apply(canvas, time: time, linearSource: linearMeshes, stream: stream)
        return result.extent == output ? result : result.cropped(to: output)
    }
}

private struct Pose {
    let transform: CGAffineTransform
    let alpha: Double
    let z: Double
    let zScale: Double
    var cameraShift: CGPoint = .zero
    var attachmentAlpha: Double = 1
}

// A graph owns each layer for its lifetime. Keep the tracks and materials off the
// preparation worker’s limited stack when drawing and shading a frame.
private final class Layer {
    var acceptsScriptCursor = false
    var acceptsCursor = false
    let parent: Int?
    let attachment: String?
    let path: ScenePath?
    let follower: ScenePathFollower
    let origin: Track?
    let angles: Track
    let angleScale: Double

    func rotationDegrees(at time: Double) -> Vector { angles.at(time) * angleScale }
    let scale: Track
    let depth: Track
    let visible: Track
    let alpha: Track
    let tint: Track
    let brightness: Track
    let material: Material?
    let usesLayerResolution: Bool
    let fullscreen: Bool
    var plainPassthrough = false
    let adjustable: Bool
    private(set) var transparentComposition = false
    private(set) var implicitBarBackdrop = false
    private(set) var additionalMaterials: [Material] = []
    let blend: Blend
    let colorBlend: (mode: Int, renderer: SurfaceRenderer)?
    let anchor: CGPoint
    let size: CGSize
    let isText: Bool
    let effects: [LayerEffect]
    let particles: SpriteSystem?
    var mesh: SceneMesh?
    let puppet: ScenePuppet?
    let imagePuppet: Bool
    let localImageOpacity: Bool
    let fitMesh: Bool
    let perspective: Bool
    let light: SceneLight?
    let lit: Bool
    let reflection: Double
    let castsShadow: Bool
    let reflected: Bool

    var alwaysInvisible: Bool { visible.isConstant && visible.at(0).x == 0 }
    var alwaysHidden: Bool { alwaysInvisible || (alpha.isConstant && alpha.at(0).x <= 0) }
    var hasAnimatedCoverage: Bool {
        !visible.isConstant || !alpha.isConstant || !scale.isConstant || !angles.isConstant ||
            origin?.isConstant == false || !follower.isStatic || path?.isStatic == false
    }

    var alwaysSeparatesDepth: Bool {
        guard mesh == nil, parent == nil, material?.alpha ?? 0 > 0,
              visible.isConstant, visible.at(0).x != 0, alpha.isConstant, alpha.at(0).x > 0,
              scale.isConstant, angles.isConstant else { return false }
        let rotation = rotationDegrees(at: 0)
        // Even at the smallest supported display-to-projection ratio this
        // determinant remains safely above the draw loop's singularity test.
        return rotation.x == 0 && rotation.y == 0 && abs(scale.at(0).x * scale.at(0).y) >= 0.01
    }

    var isFlatPerspectiveImage: Bool {
        guard perspective, mesh?.imagePlaneSize != nil, !lit, !castsShadow, reflection == 0, material?.meshProgram == nil,
              !isText, effects.isEmpty, let material, material.programs.isEmpty, !material.readsCanvas,
              material.emission == 0, material.emissionTrack == nil, case .normal = blend,
              origin?.isConstant != false, (origin?.at(0).z ?? 0) == 0, angles.isConstant else { return false }
        let rotation = angles.at(0)
        return rotation.x == 0 && rotation.y == 0
    }

    var depthIndependentPlane: Bool {
        guard let material, let state = material.imageState, !state.testsDepth, !state.writesDepth,
              colorBlend == nil, !material.readsCanvas, material.programs.isEmpty, !perspective,
              !castsShadow, reflection == 0, additionalMaterials.isEmpty, puppet == nil,
              effects.allSatisfy({ $0.independentOfCanvas && $0.referenceID == nil }) else { return false }
        if let mesh { return mesh.imagePlaneSize != nil }
        guard case .normal = blend else { return false }
        return effects.isEmpty && !isText && particles == nil
    }

    var canJoinPlaneBatch: Bool {
        guard let material, colorBlend == nil, !material.readsCanvas, material.programs.isEmpty,
              !perspective, !castsShadow, reflection == 0, parent == nil,
              origin?.isConstant != false, (origin?.at(0).z ?? 0) == 0,
              angles.isConstant, angles.at(0).x == 0, angles.at(0).y == 0 else { return false }
        if let mesh { return mesh.imagePlaneSize != nil && effects.allSatisfy(\.independentOfCanvas) }
        guard case .normal = blend else { return false }
        return effects.isEmpty && !isText && particles == nil && material.texture.wrapped == nil
    }

    var isStatic: Bool {
        particles == nil && puppet?.isStatic != false && effects.allSatisfy(\.isStatic) &&
        material?.isStatic != false && additionalMaterials.allSatisfy(\.isStatic) && light?.isStatic != false &&
        path?.isStatic != false && follower.isStatic &&
        origin?.isConstant != false && angles.isConstant && scale.isConstant && depth.isConstant &&
        visible.isConstant && alpha.isConstant && tint.isConstant && brightness.isConstant
    }

    init(_ object: Object, ids: [Int: Int], resources: SceneResources, bindings: Bindings,
         perspective: Bool, exported: Bool, puppetBudget: inout Int, canvas: Object? = nil,
         particleStream: ParticleStream? = nil) throws {
        let imagePath = (object["image"] as? String)?.lowercased()
        adjustable = imagePath == "models/util/composelayer.json"
        usesLayerResolution = adjustable || imagePath == "models/util/projectlayer.json"
        try object.rejectActive(["puppet", "puppetwarp", "animation", "mask", "audioresponse", "colorblendingmode"])
        if let name = object["attachment"] as? String, !name.isEmpty {
            guard name.utf8.count <= 1_024 else { throw SceneDrawingError.budget("attachment name") }
            attachment = name
        } else {
            try object.rejectActive(["attachment"])
            attachment = nil
        }
        if let raw = object["parent"], !(raw is NSNull) {
            let value = try number(raw, field: "parent", default: -1)
            guard let id = Int(exactly: value), id == -1 || ids[id] != nil else {
                throw SceneDrawingError.invalid("parent reference")
            }
            parent = ids[id]
        } else {
            parent = nil
        }
        origin = try object["origin"] == nil && !bindings.canWriteLayer("origin")
            ? nil : bindings.layerTrack(object, "origin", .zero, count: 3, relative: true)
        angles = try bindings.layerTrack(object, "angles", .zero, count: 3, relative: true)
        // Exported camera scenes store rotations in radians. Legacy loose
        // fixtures also accept explicit degree rotations such as 90. Choose
        // once at load, never as an animation crosses a full revolution.
        let initial = angles.at(0)
        let radians = exported && max(abs(initial.x), abs(initial.y), abs(initial.z)) <= 2 * .pi + 0.0001
        angleScale = radians ? 180 / .pi : 1
        scale = try bindings.layerTrack(object, "scale", .white, count: 3, relative: true)
        depth = try bindings.layerTrack(object, object["parallaxdepth"] == nil ? "parallaxDepth" : "parallaxdepth",
                                        .white, count: 2, property: "parallaxDepth")
        visible = try bindings.layerTrack(object, "visible", .white)
        alpha = try bindings.layerTrack(object, "alpha", .white)
        tint = try bindings.layerTrack(object, "color", .white, count: 3)
        brightness = try bindings.layerTrack(object, "brightness", .white)
        isText = object.present("text") != nil
        self.perspective = try bindings.scalar(object, "perspective", perspective ? 1 : 0) != 0
        path = try ScenePath(object, bindings: bindings)
        follower = try ScenePathFollower(object, bindings: bindings)
        light = try object["light"] == nil ? nil : SceneLight(object, bindings: bindings,
                                                              planar: exported && !self.perspective)
        let layerID = try Int(exactly: number(object["id"], field: "id", default: -1))
        let authoredEffects = try object.objects("effects", limit: 64).compactMap {
            try LayerEffect($0, bindings: bindings, resources: resources, layerID: layerID)
        }
        effects = LayerEffect.coalesce(authoredEffects)
        if let path = (object["particle"] ?? object["particlesystem"]) as? String {
            particles = try SpriteSystem(path, layer: object, resources: resources, bindings: bindings,
                                         stream: particleStream, exported: exported)
        } else {
            particles = nil
        }
        var model: SceneMesh?
        let descriptor: Object
        if let path = object["image"] as? String, path.lowercased().hasSuffix(".json") {
            descriptor = try resources.json(path)
        } else { descriptor = [:] }
        fullscreen = descriptor["fullscreen"] as? Bool == true
        let direct = object["model"] as? String
        var flatMaterial: String?
        if let path = descriptor["puppet"] as? String ?? direct, path.lowercased().hasSuffix(".mdl") {
            do {
                let data = try resources.archive.data(at: path)
                guard data.count <= puppetBudget else { throw SceneDrawingError.budget("puppet data") }
                puppetBudget -= data.count
                puppet = try ScenePuppet(data: data, object: object, bindings: bindings)
            } catch SceneInputError.missing where direct == nil && descriptor["material"] is String &&
                    object.present("animationlayers") == nil &&
                    descriptor.keys.allSatisfy({ ["autosize", "cropoffset", "material", "puppet"].contains($0) }) {
                // Some image exports retain an unused rig path after the
                // artist removes the rig. Keep the authored flat artwork.
                flatMaterial = descriptor["material"] as? String
                puppet = nil
            }
        } else {
            try object.rejectActive(["animationlayers"])
            puppet = nil
        }
        imagePuppet = descriptor["puppet"] is String && puppet != nil
        localImageOpacity = object["image"] is String && !imagePuppet && direct == nil
        if let puppet {
            let override = object["material"] as? String ?? descriptor["material"] as? String
            model = puppet.mesh
            let entries = try puppet.surfaces.map { surface -> Material in
                let path = override ?? surface.path
                guard !path.isEmpty else { throw SceneDrawingError.invalid("puppet material") }
                var entry = try resources.material(path, bindings: bindings)
                entry.vertexRange = surface.range
                entry.secondUV = puppet.secondUV
                if puppet.surfaces.count > 1 {
                    if let override = object["blending"] as? String { entry.blend = try Blend(override) }
                    if case .filter = entry.blend, !entry.blend.isAdditive {
                        throw SceneDrawingError.unsupported("model surface blend")
                    }
                    entry.lighting = try bindings.scalar(object, "lighting", entry.lighting ? 1 : 0) != 0
                    entry.reflectivity = try bindings.scalar(object, "reflectionstrength", entry.reflectivity ?? entry.metalness)
                        .clamped(to: 0...64)
                }
                return entry
            }
            material = entries.first
            additionalMaterials = Array(entries.dropFirst())
        } else if let raw = object.present("model") {
            let result = try resources.model(raw, object: object, bindings: bindings)
            model = result.0
            material = result.1
        } else if let particles {
            material = particles.material
        } else if let image = object["image"] as? String {
            // Only the ordinary still projection can use the extra level.
            // Check resolved effects, including the visibility rules used at load time.
            let source = try resources.material(flatMaterial ?? image, bindings: bindings, instance: object["instance"] as? Object,
                                                imageLayer: true, allowAuthoredMip: effects.isEmpty && !self.perspective)
            if source.readsCanvas, source.programs.isEmpty, descriptor["passthrough"] as? Bool == true,
               fullscreen || adjustable, effects.isEmpty,
               object.keys.allSatisfy({ ["id", "name", "parent", "image", "disablepropagation", "parallaxDepth",
                                         "size", "origin", "angles", "scale", "visible", "castshadow"].contains($0) }) {
                plainPassthrough = true
            }
            if source.readsCanvas, source.programs.isEmpty,
               try bindings.scalar(object, "copybackground", 1) == 0 || effects.first?.generatesAudioBars == true {
                // Keep the local quad transparent when a generator is disabled.
                // A generator intersecting the opaque scene alpha can use that
                // coverage directly without pulling in the full desktop.
                implicitBarBackdrop = try bindings.scalar(object, "copybackground", 1) != 0
                transparentComposition = adjustable && !implicitBarBackdrop
                let extent = try bindings.vector(object, "size", Vector(512, 512, 0, 0), count: 2)
                guard (1...16_384).contains(extent.x), (1...16_384).contains(extent.y),
                      extent.x * extent.y <= 16_777_216 else { throw SceneDrawingError.budget("composition size") }
                let area = CGRect(x: 0, y: 0, width: extent.x, height: extent.y)
                material = Material(texture: Texture(CIImage(color: .clear).cropped(to: area)))
            } else {
                material = source
            }
        } else if object["shape"] as? String == "quad" {
            // A direct light-shaft quad generates its own color and alpha.
            let drawsLight = try object.objects("effects", limit: 64).contains {
                try $0.text("file").lowercased() == "effects/lightshafts/effect.json"
            }
            guard drawsLight else { throw SceneDrawingError.unsupported("quad material") }
            let area = CGRect(x: 0, y: 0, width: 1024, height: 1024)
            let mode: Blend = try effects.contains(where: \.directLight) ? Blend("additive") : .normal
            material = Material(texture: Texture(CIImage(color: .clear).cropped(to: area)), blend: mode)
        } else if isText {
            material = try Material.text(object, bindings: bindings, resources: resources,
                                         hidden: visible.isConstant && visible.at(0).x == 0)
        } else if object["group"] != nil || object["empty"] != nil || object["sound"] != nil || light != nil ||
                    path != nil || (object["id"] != nil && object["name"] != nil && object["shape"] == nil) {
            guard effects.isEmpty else { throw SceneDrawingError.unsupported("group effects") }
            material = nil
        } else {
            throw SceneDrawingError.unsupported("layer \(try object.text("name", default: "of unknown type"))")
        }
        if material?.meshProgram != nil || additionalMaterials.contains(where: { $0.meshProgram != nil }) {
            guard effects.isEmpty, particles == nil else { throw SceneDrawingError.unsupported("mesh post effects") }
        }
        if let mode = object["blending"] as? String {
            blend = try Blend(mode)
        } else {
            blend = material?.blend ?? .normal
        }
        let original = model.map { CGSize(width: max(1, Double($0.size.x)), height: max(1, Double($0.size.y))) }
            ?? material?.texture.first.extent.size ?? CGSize(width: 1, height: 1)
        var dimensions = try bindings.vector(object, "size", Vector(original.width, original.height, 0, 0), count: 2)
        if object["shape"] as? String == "quad", object["size"] == nil, let canvas {
            // A procedural quad has no source art. Its normalized corners
            // refer to the projection, independent of the backing texture.
            dimensions = try Vector(bindings.scalar(canvas, "width", original.width),
                                    bindings.scalar(canvas, "height", original.height), 0, 0)
        }
        if exported && dimensions.x == 0 && dimensions.y == 0 && object["image"] != nil {
            dimensions = Vector(original.width, original.height, 0, 0)
        }
        guard (0.001...65_536).contains(dimensions.x), (0.001...65_536).contains(dimensions.y) else {
            throw SceneDrawingError.invalid("layer size")
        }
        // The exported text bounds describe the original string at its original size.
        // Stretching new glyphs back into that rectangle cancels point size edits.
        size = isText ? original : CGSize(width: dimensions.x, height: dimensions.y)
        let horizontal = isText ? try object.text("horizontalalign", default: "center").lowercased() : "center"
        let vertical = isText ? try object.text("verticalalign", default: "center").lowercased() : "center"
        // A growing caption keeps its authored edge fixed on both axes.
        // An explicit layer alignment still takes precedence.
        let side = ["left", "right"].contains(horizontal) ? horizontal : ""
        let edge = ["top", "bottom"].contains(vertical) ? vertical : ""
        let fallback = edge.isEmpty && side.isEmpty ? "center" : edge + side
        let alignment = try object.text("alignment", default: fallback).lowercased()
            .replacingOccurrences(of: " ", with: "")
        switch alignment {
        case "center", "top", "bottom", "left", "right", "topleft", "topright", "bottomleft", "bottomright":
            let pivot = CGPoint(x: alignment.contains("left") ? 0 : alignment.contains("right") ? 1 : 0.5,
                                y: alignment.contains("bottom") ? 0 : alignment.contains("top") ? 1 : 0.5)
            // Only lit image planes center the intermediate effect page.
            // The plain image path and articulated meshes use logical bounds.
            if let material, material.imageLighting, !material.readsCanvas, model == nil,
               !self.perspective, !effects.isEmpty {
                anchor = material.texture.effectAnchor(pivot)
            } else {
                anchor = pivot
            }
        default: throw SceneDrawingError.unsupported("layer alignment \(alignment)")
        }
        lit = try bindings.scalar(object, "lighting", material?.lighting == true ? 1 : 0) != 0
        reflection = try bindings.scalar(object, "reflectionstrength", material?.reflectivity ?? material?.metalness ?? 0).clamped(to: 0...64)
        reflected = try bindings.scalar(object, "reflected", 0) != 0
        let shadowKey = object["castshadow"] == nil ? "castshadows" : "castshadow"
        castsShadow = try bindings.scalar(object, shadowKey, model == nil ? 0 : 1) != 0
        fitMesh = model != nil && puppet?.isRigged != true && object["size"] != nil
        let rotation = angles.at(0)
        if let model {
            mesh = model
        } else if material != nil && particles == nil &&
                    (material?.meshProgram != nil || lit || self.perspective || rotation.x != 0 || rotation.y != 0 ||
                     reflection > 0 || material?.emissionTrack != nil || (material?.emission ?? 0) > 0) {
            mesh = try SceneMesh.plane(size: size, anchor: anchor)
        } else {
            mesh = nil
        }
        if mesh != nil, case .filter = blend, !blend.isAdditive { throw SceneDrawingError.unsupported("model blend mode") }
        guard let mode = Int(exactly: try bindings.scalar(object, "colorBlendMode")), (0...32).contains(mode) else {
            throw SceneDrawingError.invalid("layer color blend mode")
        }
        colorBlend = try mode != 0 && material != nil && mesh == nil && particles == nil
            ? (mode, resources.surfaceRenderer()) : nil
    }

    func meshTransform(_ mesh: SceneMesh, state: Pose, time: Double, world: Bool = false) -> simd_float4x4 {
        let xy = state.transform
        var matrix = simd_float4x4(columns: (
            SIMD4(Float(xy.a), Float(xy.b), 0, 0),
            SIMD4(Float(xy.c), Float(xy.d), 0, 0),
            SIMD4(0, 0, Float(state.zScale), 0),
            SIMD4(Float(xy.tx), Float(xy.ty), Float(state.z), 1)
        ))
        if world {
            let factors = scale.at(time)
            let position = matrix.columns.3
            matrix = meshRotation(rotationDegrees(at: time)) *
                simd_float4x4(diagonal: SIMD4(Float(factors.x), Float(factors.y), Float(factors.z), 1))
            matrix.columns.3 = position
        } else {
            var rotation = rotationDegrees(at: time)
            rotation.z = 0
            matrix *= meshRotation(rotation)
        }
        if fitMesh {
            let x = mesh.size.x > 0 ? Float(size.width) / mesh.size.x : 1
            let y = mesh.size.y > 0 ? Float(size.height) / mesh.size.y : 1
            var fit = simd_float4x4(diagonal: SIMD4(x, y, min(x, y), 1))
            fit.columns.3 = fit * SIMD4(-mesh.center, 1)
            matrix *= fit
        }
        return matrix
    }
}
