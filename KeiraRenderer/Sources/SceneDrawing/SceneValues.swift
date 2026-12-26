// SPDX-License-Identifier: MIT

import Foundation

public enum SceneDrawingError: LocalizedError {
    case invalid(String)
    case unsupported(String)
    case budget(String)
    case empty

    public var errorDescription: String? {
        switch self {
        case let .invalid(field): "Invalid scene \(field)."
        case let .unsupported(feature): "Keira cannot draw \(feature)."
        case let .budget(resource): "Scene exceeds the \(resource) limit."
        case .empty: "No visible layers intersect the scene."
        }
    }
}

typealias Object = [String: Any]
typealias Vector = SIMD4<Double>

func document(_ data: Data, limit: Int, sceneScriptEnabled enabled: Bool = false,
              selecting options: Bindings? = nil, onSelection: (() -> Void)? = nil,
              onDisabledScript: (() -> Void)? = nil) throws -> Object {
    guard data.count <= limit else { throw SceneDrawingError.budget("JSON size") }
    guard var root = try JSONSerialization.jsonObject(with: data) as? Object else {
        throw SceneDrawingError.invalid("document")
    }
    let savedPose = options != nil && onDisabledScript != nil && CoastalMaterial.useSavedPose(&root)
    if savedPose { onDisabledScript?() }
    let sceneScriptEnabled = enabled && !savedPose
    var remaining = 100_000
    var scriptBytes = 0
    var scriptCount = 0
    var sources = Set<String>()
    var dense = false
    // A compact export can still exceed the live binding count. Only
    // complete layer tables can take the same all-or-nothing saved path
    // as dense overlays. Ordinary per-script byte limits still apply.
    let canSnapshotLayers: Bool = {
        guard options != nil, onDisabledScript != nil, let objects = root["objects"] as? [Object],
              (1...SceneOptions.objectLimit).contains(objects.count) else { return false }
        let ids = objects.compactMap { $0["id"] as? Int }
        return ids.count == objects.count && ids.allSatisfy { $0 >= 0 } && Set(ids).count == ids.count
    }()
    var snapshot = false
    var hasSavedValues = true
    func validate(_ value: Any, depth: Int) throws -> Any? {
        remaining -= 1
        guard remaining >= 0, depth < 48 else { throw SceneDrawingError.budget("JSON complexity") }
        if let dictionary = value as? Object {
            let source = dictionary.present("script")
            let active = source != nil && (source as? String) != ""
            if active {
                guard let source = source as? String else { throw SceneDrawingError.invalid("SceneScript") }
                scriptCount += 1
                scriptBytes += source.utf8.count
                hasSavedValues = hasSavedValues && dictionary.present("value") != nil
                if source.utf8.count > 16_384 || scriptCount > 64 { snapshot = true }
                guard (!snapshot || dense || canSnapshotLayers), source.utf8.count <= (dense ? 65_536 : 16_384),
                      scriptCount <= 256, scriptBytes <= 131_072 else {
                    throw SceneDrawingError.budget("SceneScript document")
                }
                if sceneScriptEnabled, !snapshot, onDisabledScript != nil { sources.insert(source) }
                guard sceneScriptEnabled || onDisabledScript != nil else {
                    throw SceneDrawingError.unsupported("SceneScript")
                }
            }
            // Validate the entire binding, including fields discarded below.
            // Null dictionary entries stand for unset options in exported files.
            var result = Object()
            for (key, child) in dictionary {
                let validated = try validate(child, depth: depth + 1)
                if !(child is NSNull) || key == "value" { result[key] = validated }
            }
            if active && !sceneScriptEnabled && !dense { return result.present("value") }
            return result
        }
        if let array = value as? [Any] {
            // Null array slots matter, especially for texture sampler indices.
            return try array.map { try validate($0, depth: depth + 1) ?? NSNull() }
        }
        return value
    }
    var selected = root
    if let options, sceneScriptEnabled || onDisabledScript != nil,
       let objects = root["objects"] as? [Object], objects.count > SceneOptions.objectLimit {
        let variants = try SceneOptions(objects, bindings: options)
        // Validate each inactive option independently, without retaining its
        // data or running any code. Every node spends the original document
        // complexity budget. The entire selected graph shares one set of
        // script limits and will still be checked for dangling dependencies.
        for group in variants.dormant {
            for object in group { _ = try validate(object, depth: 2) }
            scriptCount = 0
            scriptBytes = 0
            hasSavedValues = true
            sources.removeAll()
        }
        dense = variants.selected.count > SceneOptions.objectLimit
        selected["objects"] = variants.selected
        onSelection?()
    }
    guard var result = try validate(selected, depth: 0) as? Object else { throw SceneDrawingError.invalid("document") }
    if !dense, let objects = result["objects"] as? [Object], objects.count > SceneOptions.objectLimit {
        throw SceneDrawingError.budget("objects")
    }
    if snapshot || (dense && !sceneScriptEnabled && scriptCount > 0) {
        // The overlay may have a single, oversized controller and hundreds
        // of dependents. Never run a partial set against stale shared state.
        // Only a complete compilation may replace the saved property values.
        guard hasSavedValues else { throw SceneDrawingError.budget("SceneScript document") }
        if sceneScriptEnabled, var layers = result["objects"] as? [Object] {
            if let options, let overlay = options.overlay {
                let camera = result["camera"] as? Object
                let exported = camera?["eye"] != nil && camera?["up"] != nil
                if (try? overlay.prepare(layers, count: scriptCount, bindings: options, exported: exported)) == true {
                    overlay.attach(to: &layers)
                    scriptCount = 0
                }
            }
            if scriptCount > 0 {
                guard onDisabledScript != nil else { throw SceneDrawingError.budget("SceneScript document") }
                OverlayDefaults.apply(to: &layers)
            }
            result["objects"] = layers
        }
        func saved(_ value: Any) -> Any {
            if var object = value as? Object {
                if let script = object["script"] as? String, !script.isEmpty {
                    object.removeValue(forKey: "script")
                    object.removeValue(forKey: "scriptproperties")
                }
                return object.mapValues(saved)
            }
            if let items = value as? [Any] { return items.map(saved) }
            return value
        }
        result = result.mapValues(saved)
    }
    if (!sceneScriptEnabled || snapshot), let onDisabledScript {
        for _ in 0..<scriptCount { onDisabledScript() }
    } else if let onDisabledScript, scriptCount > 0, var objects = result["objects"] as? [Object] {
        // Only after full validation, and only for selected layers. Keep user
        // bindings and timelines intact. Never suppress budget or runtime errors.
        let fallback = try SavedScriptBindings(sources: sources)
        for index in objects.indices {
            fallback.apply(to: &objects[index], fields: ["visible", "alpha", "color", "origin",
                                                         "scale", "text", "maxwidth"], onDisabledScript)
            if var effects = objects[index]["effects"] as? [Object] {
                for i in effects.indices {
                    fallback.apply(to: &effects[i], fields: ["visible"], onDisabledScript)
                    guard var passes = effects[i]["passes"] as? [Object] else { continue }
                    for j in passes.indices {
                        guard var values = passes[j]["constantshadervalues"] as? Object else { continue }
                        // Hidden passes still bind their tracks and receive media events.
                        fallback.apply(to: &values, fields: ["multiply", "alpha", "color"], onDisabledScript)
                        passes[j]["constantshadervalues"] = values
                    }
                    effects[i]["passes"] = passes
                }
                objects[index]["effects"] = effects
            }
            // Audio-driven playback can integrate the rate over each frame.
            // A separately animated count still needs a fixed inverse clock
            // to recover the birth time of each particle.
            if objects[index].present("particle") != nil,
               var overrides = objects[index]["instanceoverride"] as? Object,
               var rate = overrides["rate"] as? Object, rate.present("value") != nil,
               let source = rate["script"] as? String, !source.isEmpty {
                if (overrides["count"] as? Object)?.present("animation") == nil,
                   rate.present("animation") == nil {
                    do {
                        if try SceneScriptProgram(source).usesSpectrum { continue }
                    } catch SceneDrawingError.unsupported {
                        // Preserve the saved control for an unsupported program.
                    }
                }
                rate.removeValue(forKey: "script")
                overrides["rate"] = rate
                objects[index]["instanceoverride"] = overrides
                onDisabledScript()
            }
        }
        result["objects"] = objects
    }
    return result
}

/// Some exported layer updates depend on unavailable callbacks, such as
/// media artwork or cursor events. Only opt-in playback may keep a saved
/// binding at these sites. Untracked scripts must still fail graph validation.
private struct SavedScriptBindings {
    private var unsupported = Set<String>()
    private var missingTint = Set<String>()
    private var missingText = Set<String>()

    init(sources: Set<String>) throws {
        var skippedWrites = Set<String>()
        var mediaWrites = Set<String>()
        var liveWrites = Set<String>()
        for source in sources {
            let callback = source.contains(#/\bexport\s+function\s+(?:media\w+|cursor\w+)\s*\(/#)
            let lookup = source.contains(#/\bthisLayer\.(?:getParent|getTextureAnimation)\s*\(/#)
                || source.contains(#/\bthisScene\.(?:createLayer|getLayer)\s*\(/#)
                || source.contains(#/\b\w+\.replace\s*\(/#)
            if callback || lookup || source.contains("[") {
                do {
                    _ = try SceneScriptProgram(source)
                } catch SceneDrawingError.unsupported(let feature) {
                    if callback || lookup || feature == SceneScriptProgram.unsupportedArray {
                        unsupported.insert(source)
                    }
                }
            }
            for match in source.matches(of: #/\bshared\.(\w+)\s*=(?!=)/#) {
                if unsupported.contains(source) {
                    skippedWrites.insert(String(match.1))
                    if source.contains(#/\bexport\s+function\s+media\w+\s*\(/#) {
                        mediaWrites.insert(String(match.1))
                    }
                } else { liveWrites.insert(String(match.1)) }
            }
        }
        // Keep ordinary reads of missing keys live, including explicit defaults.
        // Enforce normal parse limits before replacing dependent bindings.
        let missing = skippedWrites.subtracting(liveWrites)
        for source in sources where !unsupported.contains(source) && source.contains("shared") {
            guard !missing.isEmpty else { continue }
            let program = try SceneScriptProgram(source)
            let reads = program.sharedReads
            // A color mixer may also use live inputs, such as a fade
            // speed. An unconditional first read of a missing vector lane
            // still cannot run. Leave guarded reads and defaults intact.
            if let first = program.handlers[.update]?.body.first {
                switch first {
                case .declare(_, let value?, _), .result(let value?):
                    if Self.needsVector(value, missing: missing) { missingTint.insert(source) }
                default: break
                }
            }
            guard !reads.isEmpty, reads.isSubset(of: missing) else { continue }
            guard reads.count == 1, let key = reads.first, mediaWrites.contains(key) else { continue }
            if Self.forwardsColor(program, key: key) { missingTint.insert(source) }
            if Self.queuesText(program, key: key) { missingText.insert(source) }
        }
    }

    private static func needsVector(_ value: SceneScriptProgram.Expression, missing: Set<String>) -> Bool {
        switch value {
        case .member(.member(.variable("shared"), let field), let lane):
            return missing.contains(field) && ScriptValue.component(lane) != nil
        case .call(.variable("Math")?, _, let args), .call(nil, _, let args):
            return args.contains { needsVector($0, missing: missing) }
        case .binary(let op, let a, let b):
            return needsVector(a, missing: missing) ||
                (op != "&&" && op != "||" && needsVector(b, missing: missing))
        case .unary(_, let a): return needsVector(a, missing: missing)
        default: return false
        }
    }

    private static func forwardsColor(_ program: SceneScriptProgram, key: String) -> Bool {
        guard let setup = program.handlers[.applyUserProperties]?.body, setup.count == 1,
              case .assign(let target, "color", "=", .member(.variable("shared"), key)) = setup[0],
              target == "thisObject" || target == "thisLayer",
              let update = program.handlers[.update]?.body, update.count == 1,
              case .result(.member(.variable("shared"), key)) = update[0] else { return false }
        return true
    }

    // A typewriter starts with a blank string and enqueues a media label
    // only after a string type check. Preserve scripts with an else branch,
    // a nonempty initial label or a separate fallback return value.
    private static func queuesText(_ program: SceneScriptProgram, key: String) -> Bool {
        guard let initBody = program.handlers[.initialize]?.body,
              case .result(.literal(.text(""))) = initBody.last,
              let update = program.handlers[.update], let parameter = update.parameters.first,
              update.body.count >= 3, case .result(.variable(parameter)) = update.body.last,
              case .declare(let local, .member(.variable("shared"), key), _) = update.body[0],
              case .branch(let test, let yes, let no) = update.body[1], no.isEmpty, yes.count == 1,
              case .assign(let queue, nil, "=", .variable(local)) = yes[0],
              case .binary("||", .binary("===", .unary("typeof", .variable(local)), .literal(.text("string"))),
                           .unary("instanceof String", .variable(local))) = test else { return false }
        return program.globals.contains {
            if case .declare(queue, .literal(.text("")), let kind) = $0 { return kind != .constant }
            return false
        }
    }

    func apply(to object: inout Object, fields: [String], _ skipped: () -> Void) {
        for field in fields {
            guard var binding = object[field] as? Object, binding.present("value") != nil,
                  let source = binding["script"] as? String, !source.isEmpty else { continue }
            guard unsupported.contains(source) || (field == "color" && missingTint.contains(source)) ||
                (field == "text" && missingText.contains(source)) else { continue }
            binding.removeValue(forKey: "script")
            object[field] = binding
            skipped()
        }
    }
}

extension Dictionary where Key == String, Value == Any {
    func present(_ key: String) -> Any? {
        self[key] is NSNull ? nil : self[key]
    }

    /// Disabled options and empty editor metadata have no visual effect.
    func rejectActive(_ fields: [String]) throws {
        for key in fields {
            guard let raw = self[key], !(raw is NSNull) else { continue }
            if let array = raw as? [Any], array.isEmpty { continue }
            if let object = raw as? Object, object.isEmpty { continue }
            if let string = raw as? String, string.isEmpty || string == "0" || string == "false" { continue }
            if let value = raw as? NSNumber, value.doubleValue == 0 { continue }
            throw SceneDrawingError.unsupported(key)
        }
    }

    func objects(_ key: String, limit: Int) throws -> [Object] {
        guard let raw = present(key) else { return [] }
        guard let items = raw as? [Object] else { throw SceneDrawingError.invalid(key) }
        guard items.count <= limit else { throw SceneDrawingError.budget(key) }
        return items
    }

    func text(_ key: String, default fallback: String = "") throws -> String {
        guard let value = present(key) else { return fallback }
        guard let string = value as? String, string.utf8.count <= 4_096 else {
            throw SceneDrawingError.invalid(key)
        }
        return string
    }
}

func number(_ raw: Any?, field: String, default fallback: Double) throws -> Double {
    guard let raw, !(raw is NSNull) else { return fallback }
    let result: Double?
    switch raw {
    case let numeric as NSNumber:
        result = numeric.doubleValue
    case let string as String:
        switch string.lowercased() {
        case "true": result = 1
        case "false": result = 0
        default: result = Double(string)
        }
    default: result = nil
    }
    guard let result, result.isFinite, abs(result) <= 10_000_000 else {
        throw SceneDrawingError.invalid(field)
    }
    return result
}

func components(_ raw: Any?, field: String, default fallback: Vector, count: Int) throws -> Vector {
    guard let raw, !(raw is NSNull) else { return fallback }
    let parts: [Any]
    if let array = raw as? [Any] {
        parts = array
    } else if let string = raw as? String {
        guard string.utf8.count <= 512 else { throw SceneDrawingError.invalid(field) }
        parts = string.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init)
    } else {
        parts = [raw]
    }
    guard (1...4).contains(parts.count), count > 1 || parts.count == 1 else {
        throw SceneDrawingError.invalid(field)
    }
    var result = fallback
    for (i, part) in parts.enumerated() {
        guard !(part is NSNull) else { throw SceneDrawingError.invalid(field) }
        result[i] = try number(part, field: field, default: 0)
    }
    if parts.count == 1 && count > 1 {
        for i in 1..<count { result[i] = result.x }
    }
    return result
}

/// One lazily sampled local clock for every track and script in a frame.
/// Using the UTC offset at the sampled instant keeps the phase aligned to
/// clock time across daylight-saving changes, including the repeated hour.
final class SceneWallClock {
    private var sampled: Date?
    private var fraction: Double?
    private var calendarParts: DateComponents?
    let zone: TimeZone

    init(zone: TimeZone = .autoupdatingCurrent) { self.zone = zone }

    func beginFrame(date: Date? = nil) {
        sampled = date
        fraction = nil
        calendarParts = nil
    }

    var localCalendar: DateComponents {
        if let calendarParts { return calendarParts }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let result = calendar.dateComponents([.year, .month, .day, .weekday], from: date)
        calendarParts = result
        return result
    }

    var date: Date {
        if let sampled { return sampled }
        let value = Date()
        sampled = value
        return value
    }

    var dayFraction: Double {
        if let fraction { return fraction }
        let now = date
        let local = now.timeIntervalSince1970 + Double(zone.secondsFromGMT(for: now))
        let phase = local / 86_400
        let result = phase - floor(phase)
        fraction = result
        return result
    }
}

/// Bindings are resolved while building a graph. The render loop never parses JSON or strings.
struct Bindings {
    let properties: [String: String]
    private let scalarControls: Set<String>
    private let scripts: SceneScripts?
    var particleTemplates: [String: Int] { scripts?.particleTemplates ?? [:] }
    var spawnedParticles: [ScriptParticlePool.Instance] { scripts?.playback.dynamicParticles.instances ?? [] }
    func registerMarkers(_ clip: PuppetClip, rate: Track, visible: Track, blend: Track) throws {
        guard let scripts, let layer = scripts.currentLayer, scripts.animations.listeners.contains(layer),
              !clip.markers.isEmpty else { return }
        try scripts.animations.register(clip, layer: layer, rate: rate, visible: visible, blend: blend)
    }
    let useSavedScriptValues: Bool
    var materialScriptCount: Int { scripts?.materialTracks.count ?? 0 }

    func materialTrack(_ input: ScriptMaterialInput) throws -> Track? {
        guard let scripts, overlay?.active != true else { return nil }
        let key = input.key
        if let track = scripts.materialTracks[key] { return track }
        if scripts.materialFallbacks.contains(key) { return nil }
        let field = key.field
        let width = field == "color" ? 3 : 1
        do {
            guard input.binding.present("animation") == nil else {
                throw SceneDrawingError.unsupported("SceneScript material timeline")
            }
            try SceneScriptProgram.checkMaterial(input.source)
            let raw = try resolved(input.binding, scriptedTrack: true)
            let value = try components(raw, field: field, default: .white, count: width)
            let owner = scripts.currentLayer
            scripts.currentLayer = nil
            defer { scripts.currentLayer = owner }
            let slot = try scripts.bind(input.source, field: field, base: value, width: width,
                                        overrides: scriptOverrides(input.binding))
            let track = Track(value, script: slot)
            scripts.materialTracks[key] = track
            return track
        } catch SceneDrawingError.unsupported where useSavedScriptValues && input.binding.present("value") != nil {
            scripts.materialFallbacks.insert(key)
            return nil
        }
    }

    let overlay: SceneOverlay?
    let clock: SceneWallClock
    var usesSpectrum: Bool { scripts?.usesSpectrum == true || overlay?.usesSpectrum == true }
    var usesMedia: Bool { scripts?.usesMedia == true || overlay?.usesMedia == true }
    var cursorLayers: Set<Int> { overlay?.active == true ? (overlay?.cursorLayers ?? []) : (scripts?.cursorLayers ?? []) }

    func setScriptLayers(_ layers: @autoclosure () -> [ScriptLayer], sceneTracks: [String: Track] = [:],
                         sceneValues: [String: ScriptValue] = [:]) {
        scripts?.setLayers(layers(), sceneTracks: sceneTracks, sceneValues: sceneValues)
    }

    func prepareLayerWrites(in scene: Object) throws {
        try scripts?.prepareLayerWrites(in: scene)
    }

    func expandingLayers(_ scene: Object) throws -> Object {
        try scripts?.expandingLayers(scene) ?? scene
    }

    func canWriteLayer(_ field: String) -> Bool {
        scripts?.canWrite(field) == true
    }

    func effectVisibility(_ object: Object) throws -> Track {
        let visible = try track(object, "visible", .white)
        return try scripts?.registerEffect(visible, name: object["name"] as? String ?? "") ?? visible
    }

    var controlsPlayback: Bool { scripts?.controlsPlayback == true }
    var controlsBones: Bool { scripts?.controlsBones == true }
    func scriptSounds() -> [Int: ScriptSoundAction] { scripts?.playback.consumeSounds() ?? [:] }
    func soundCompleted(_ index: Int) { scripts?.playback.soundCompleted(index) }

    func particlePlaybackTime(for index: Int, at time: Double) -> Double? {
        guard let scripts else { return time }
        return scripts.playback.particleTime(index, at: time)
    }

    func particleBirthGate(for index: Int) -> ((Double) -> Bool)? {
        scripts?.playback.birthGate(index)
    }

    func scriptAlignment(for index: Int, field: String) -> String? {
        scripts?.alignment(for: index, field: field)
    }

    func scriptSolid(_ index: Int) -> Bool? { scripts?.playback.solid[index] }
    var heldScriptFrames: UInt64 { scripts?.heldFrames ?? 0 }
    var interruptedHandlerCount: Int { scripts?.interruptedHandlerCount ?? 0 }
    func scriptPointSize(_ index: Int) -> Double? { scripts?.playback.pointSize[index] }

    func controlsTexture(for index: Int) -> Bool { scripts?.controlsTexture(for: index) == true }
    func scriptFrame(for index: Int) -> Int? { scripts?.textureFrame(for: index) }

    func inLayer<T>(_ index: Int, _ read: () throws -> T) rethrows -> T {
        scripts?.currentLayer = index
        defer { scripts?.currentLayer = nil }
        return try read()
    }

    init(_ properties: [String: String], scalarControls: Set<String> = [],
         sceneScriptEnabled: Bool = false, previous: Bindings? = nil,
         useSavedScriptValues: Bool = false,
         clock: SceneWallClock = SceneWallClock()) throws {
        self.useSavedScriptValues = previous?.useSavedScriptValues ?? useSavedScriptValues
        guard properties.count <= 1024,
              properties.allSatisfy({ $0.key.utf8.count <= 256 && $0.value.utf8.count <= 4096 }) else {
            throw SceneDrawingError.budget("user property")
        }
        self.properties = properties
        self.scalarControls = scalarControls
        self.clock = clock
        overlay = sceneScriptEnabled ? SceneOverlay() : nil
        overlay?.media = previous?.overlay?.media
        scripts = sceneScriptEnabled ? SceneScripts(properties: properties, previous: previous?.scripts,
                                                    allowInitialHold: self.useSavedScriptValues && previous == nil) : nil
    }

    func beginFrame(time: Double, canvas: CGSize, size: CGSize, pointer: CGPoint?, spectrum: [Float] = [],
                    date: Date? = nil, pointerDown: Bool = false) throws {
        clock.beginFrame(date: date)
        // Hover geometry and script evaluation must share the same local
        // date. When subscribed, defer evaluation until the graph has poses.
        guard cursorLayers.isEmpty else { return }
        try advanceScripts(time: time, canvas: canvas, size: size, pointer: pointer, spectrum: spectrum,
                           cursorHits: [:], pointerDown: pointerDown)
    }

    func advanceScripts(time: Double, canvas: CGSize, size: CGSize, pointer: CGPoint?, spectrum: [Float],
                        cursorHits: [Int: ScriptCursor], pointerDown: Bool = false) throws {
        if let overlay, overlay.active {
            try overlay.advance(time: time, date: clock.date, size: size, pointer: pointer, down: pointerDown,
                                spectrum: spectrum, hits: cursorHits)
            return
        }
        try scripts?.advance(time: time, canvas: canvas, size: size, pointer: pointer, spectrum: spectrum,
                             clock: clock, cursorHits: cursorHits, media: overlay?.media,
                             pointerDown: pointerDown)
    }

    func validateScripts(in scene: Object) throws {
        try scripts?.validate(in: scene)
    }

    func resolved(_ raw: Any?, scriptedTrack: Bool = false) throws -> Any? {
        if raw is NSNull { return nil }
        guard let spec = raw as? Object else { return raw }
        if !scriptedTrack { try spec.rejectActive(["script"]) }
        guard spec["value"] != nil || spec["user"] != nil || spec["animation"] != nil || scriptedTrack else {
            throw SceneDrawingError.invalid("property binding")
        }
        try spec.rejectActive(["audioresponse", "expression"])
        guard let binding = spec.present("user") else { return spec.present("value") }
        let descriptor = binding as? Object
        guard let name = binding as? String ?? descriptor?["name"] as? String else {
            throw SceneDrawingError.invalid("user property")
        }
        guard let value = properties[name] else { return spec.present("value") }
        // An exported user descriptor contains an option token, including
        // spaces and operator characters. It is distinct from an Inspector
        // expression or an older sibling comparison on the binding itself.
        if let choice = descriptor?.present("condition") {
            if let token = choice as? String {
                guard token.utf8.count <= 512 else { throw SceneDrawingError.invalid("condition") }
                return value == token
            }
            if let number = choice as? NSNumber {
                let token = Int64(exactly: number)?.description ?? number.stringValue
                return value == token
            }
            throw SceneDrawingError.invalid("condition")
        }
        guard let expression = spec["condition"] as? String, !expression.isEmpty else { return value }
        guard expression.utf8.count <= 512 else { throw SceneDrawingError.invalid("condition") }
        let comparisons = ["===", "!==", "==", "!=", "<=", ">=", "<", ">"]
        guard let comparison = comparisons.first(where: { expression.contains($0) }),
              let delimiter = expression.range(of: comparison) else {
            throw SceneDrawingError.unsupported("this user property condition")
        }
        let leftHand = expression[..<delimiter.lowerBound].trimmingCharacters(in: .whitespaces)
        let rightHand = expression[delimiter.upperBound...].trimmingCharacters(in: .whitespaces)
        guard leftHand == "value" || leftHand == name, !rightHand.isEmpty,
              !rightHand.contains("&&"), !rightHand.contains("||") else {
            throw SceneDrawingError.unsupported("this user property condition")
        }
        let match = rightHand.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        switch comparison {
        case "==", "===": return value == match
        case "!=", "!==": return value != match
        case "<", "<=", ">", ">=":
            let left = try number(value, field: name, default: 0)
            let right = try number(match, field: name, default: 0)
            switch comparison {
            case "<": return left < right
            case "<=": return left <= right
            case ">": return left > right
            default: return left >= right
            }
        default: throw SceneDrawingError.unsupported("this user property condition")
        }
    }

    func scalar(_ object: Object, _ key: String, _ fallback: Double = 0) throws -> Double {
        if (object[key] as? Object)?.present("animation") != nil {
            throw SceneDrawingError.unsupported("animation on \(key)")
        }
        return try number(resolved(object[key]), field: key, default: fallback)
    }

    func vector(_ object: Object, _ key: String, _ fallback: Vector = .zero,
                count: Int = 3) throws -> Vector {
        if (object[key] as? Object)?.present("animation") != nil {
            throw SceneDrawingError.unsupported("animation on \(key)")
        }
        return try components(resolved(object[key]), field: key, default: fallback, count: count)
    }

    func scriptOverrides(_ binding: Object?) throws -> Object {
        var overrides = Object()
        if let raw = binding?.present("scriptproperties") ?? binding?.present("scriptProperties") {
            guard let controls = raw as? Object, controls.count <= 32 else {
                throw SceneDrawingError.invalid("SceneScript controls")
            }
            for (name, control) in controls {
                // A saved control may wrap an older user binding as its
                // fallback. Resolve from the outside in, keeping the first
                // live override and bounding chains independently of JSON.
                var value: Any? = control
                for _ in 0..<8 {
                    guard let object = value as? Object else { break }
                    try object.rejectActive(["animation"])
                    value = try resolved(object)
                }
                guard !(value is Object) else { throw SceneDrawingError.budget("SceneScript control depth") }
                if !(value is NSNull) { overrides[name] = value }
            }
        }
        return overrides
    }

    func textTrack(_ raw: Any?) throws -> SceneTextTrack {
        let binding = raw as? Object
        let source = binding?["script"] as? String ?? ""
        guard binding?.present("animation") == nil else { throw SceneDrawingError.unsupported("text timeline") }
        var value = try resolved(raw, scriptedTrack: !source.isEmpty)
        let user = binding?.present("user")
        let descriptor = user as? Object
        if let key = user as? String ?? descriptor?["name"] as? String,
           scalarControls.contains(key), descriptor?.present("condition") == nil,
           binding?.present("condition") == nil {
            value = binding?.present("value")
        }
        guard let initial = (value ?? "") as? String, initial.utf8.count <= 4096 else {
            throw SceneDrawingError.invalid("text")
        }
        guard !source.isEmpty else {
            var result = SceneTextTrack(initial: initial, script: nil, overlay: binding?["overlay"] as? OverlayChannel)
            if result.isConstant, let scripts, let index = scripts.currentLayer, canWriteLayer("text") {
                result.channel = scripts.makeTextChannel(layer: index, initial: initial)
            }
            return result
        }
        guard let scripts else { throw SceneDrawingError.unsupported("SceneScript") }
        let slot = try scripts.bind(source, field: "text", base: .zero, width: 1,
                                    overrides: scriptOverrides(binding), text: initial)
        return SceneTextTrack(initial: initial, script: slot)
    }

    /// Only top-level layer properties opt into this route. A shadowed
    /// material or effect parameter named "visible" is a different track.
    func layerTrack(_ object: Object, _ key: String, _ fallback: Vector, count: Int = 1,
                    relative: Bool = false, property: String? = nil) throws -> Track {
        var result = try track(object, key, fallback, count: count, relative: relative)
        if let scripts, scripts.animations.requestsTimelines, let layer = scripts.currentLayer,
           let name = result.timelineName, !name.isEmpty, result.usesSceneTimeline {
            let channel = scripts.makeChannel(layer: layer, field: property ?? key, base: result.at(0), width: count)
            channel.transient = true
            try scripts.animations.register(result, channel: channel, key: .init(layer: layer, name: name))
            result.layerChannel = channel
        } else if result.acceptsLayerWrites, let scripts, scripts.canWrite(property ?? key) {
            // General scene tracks use a distinct key outside graph indices.
            let channel = scripts.makeChannel(layer: scripts.currentLayer ?? -1, field: property ?? key,
                                              base: result.at(0), width: count)
            channel.transient = !result.isConstant && !result.emptyUpdate
            result.layerChannel = channel
        }
        return result
    }

    func track(_ object: Object, _ key: String, _ fallback: Vector,
               count: Int = 1, relative: Bool = false) throws -> Track {
        // Only validated fixed material layouts supply a native track here.
        if let material = object[key] as? Track { return material }
        let binding = object[key] as? Object
        let source = binding?["script"] as? String ?? ""
        let raw = try resolved(object[key], scriptedTrack: !source.isEmpty)
        let value = try components(raw, field: key, default: fallback, count: count)
        var timeline: Track?
        if let animation = binding?.present("animation") {
            guard var spec = animation as? Object else { throw SceneDrawingError.invalid("timeline on \(key)") }
            let transform = count == 3 && ["origin", "angles", "scale"].contains(key) && spec.present("options") != nil
            if transform {
                // On exported layer transforms, relative is a presence
                // flag. A serialized false still selects offset mode.
                spec["relative"] = spec["relative"] != nil
            }
            // An empty axis evaluates to zero, even in offset mode.
            // An omitted axis disables the entire exported vector.
            var base = value
            var complete = true
            if transform {
                for index in 0..<3 {
                    guard let keys = spec["c\(index)"] as? [Any] else { complete = false; continue }
                    if keys.isEmpty { base[index] = 0 }
                }
            }
            let parsed = try Track(base, timeline: spec, width: count, relative: relative, clock: clock)
            if complete { timeline = parsed }
        }
        guard !source.isEmpty else { return timeline ?? Track(value, overlay: binding?["overlay"] as? OverlayChannel) }
        guard let scripts else { throw SceneDrawingError.unsupported("SceneScript") }
        let overrides = try scriptOverrides(binding)
        let slot = try scripts.bind(source, field: key, base: value, width: count,
                                    overrides: overrides, timeline: timeline)
        // Comments and an editor asset ID have no executable statements.
        // Retain the binding for validation, but let another layer control
        // this property as if the empty script were absent.
        if slot.program.handlers.isEmpty, slot.program.globals.isEmpty, canWriteLayer(key) {
            return timeline ?? Track(value)
        }
        if key == "visible", binding?.present("user") != nil, slot.program.handlers[.mediaPlaybackChanged] != nil {
            // Playback is an additional condition on a user-controlled panel.
            // A track change must not override the user's explicit off switch.
            slot.mediaVisibilityDisabled = value.x == 0
        }
        return Track(value, script: slot)
    }
}

struct SceneTextTrack {
    let initial: String
    let script: SceneScriptBinding?
    var overlay: OverlayChannel?
    var channel: ScriptTextChannel?
    var value: String { overlay?.current.string ?? script?.state.text ?? channel?.value ?? initial }
    var isConstant: Bool { script == nil && overlay == nil && channel == nil }
}

extension Vector {
    static let white = Vector(repeating: 1)
}

struct Track {
    func owns(_ binding: SceneScriptBinding) -> Bool { script === binding }

    /// Sample the last published state. A rewind must not expose values
    /// from the future to a sibling binding's initializer.
    func scriptSample(at time: Double, rewind: Bool) -> Vector {
        // A scripted override of an animated field lasts one tick. Sample
        // the timeline again before applying this frame's staged writes.
        if layerChannel?.transient == true { return authoredValue(at: time, playing: false) }
        if rewind, let layerChannel { return layerChannel.base }
        if let layerChannel, emptyUpdate { return layerChannel.value ?? layerChannel.base }
        guard let script else { return at(time) }
        if let timeline = script.timeline {
            return rewind ? timeline.at(time) : script.state.timelineValue(timeline, time: time)
        }
        return rewind ? script.base : script.value
    }
    private enum Mode: String { case loop, mirror, single, timeOfDay = "time_of_day" }
    private enum Curve: String { case linear, step, smooth }
    private struct Key {
        let frame: Double
        let value: Vector
        let curve: Curve
    }

    private let base: Vector
    private var script: SceneScriptBinding?
    var layerChannel: ScriptLayerChannel?
    private var overlay: OverlayChannel?
    private var clock: SceneWallClock?
    private var keys: [Key] = []
    private var channels = [TimelineChannel]()
    private var wrap = false
    private var mode: Mode = .loop
    private var fps: Double = 30
    private(set) var startPaused = false
    private var duration: Double = 0
    private(set) var timelineName: String?
    private var relative = false

    var isConstant: Bool { keys.isEmpty && channels.isEmpty && script == nil && overlay == nil && layerChannel == nil }
    // A blank editor-generated update never writes its own track.
    // Controllers can still position that layer and read the staged value.
    var emptyUpdate: Bool {
        guard let script, script.timeline == nil, script.program.handlers.count == 1,
              script.program.handlers[.update]?.body.isEmpty == true else { return false }
        return script.program.helpers.isEmpty
    }
    var acceptsLayerWrites: Bool { (script == nil || emptyUpdate) && overlay == nil }
    var usesSceneTimeline: Bool { mode != .timeOfDay && (!channels.isEmpty || !keys.isEmpty) }
    var singleDuration: Double? { mode == .single ? duration / fps : nil }
    var particleClock: ParticlePlaybackClock? { script?.particleClock }

    init(_ value: Vector, script: SceneScriptBinding? = nil, overlay: OverlayChannel? = nil) {
        self.overlay = overlay
        base = value
        self.script = script
    }

    init(_ value: Vector, timeline: Object, width: Int, relative: Bool, clock: SceneWallClock? = nil) throws {
        base = value
        try timeline.rejectActive(["events", "audioresponse", "script"])
        let options: Object
        if let exported = timeline.present("options") {
            guard let descriptor = exported as? Object, timeline.present("keyframes") == nil else {
                throw SceneDrawingError.invalid("timeline options")
            }
            try descriptor.rejectActive(["events", "audioresponse", "script"])
            options = descriptor
        } else {
            options = timeline
        }
        let raw = try options.text("mode", default: "loop").lowercased()
        guard let mode = Mode(rawValue: raw == "timeofday" ? "time_of_day" : raw) else {
            throw SceneDrawingError.unsupported("this timeline mode")
        }
        self.mode = mode
        timelineName = options["name"] as? String
        if mode == .timeOfDay { self.clock = clock }
        self.relative = try number(timeline["relative"], field: "relative", default: relative ? 1 : 0) != 0
        let fps = try number(options["fps"], field: "fps", default: 30)
        guard fps > 0 && fps <= 1000 else { throw SceneDrawingError.invalid("fps") }
        startPaused = try number(options["startpaused"], field: "startpaused", default: 0) != 0
        self.fps = fps
        if timeline.present("options") != nil {
            duration = try number(options["length"], field: "timeline length", default: 0)
            guard duration > 0, (1...4).contains(width) else { throw SceneDrawingError.invalid("timeline length") }
            wrap = try number(options["wraploop"], field: "wraploop", default: 0) != 0 && mode == .loop
            var remaining = 4096
            for index in 0..<4 {
                let name = "c\(index)"
                guard timeline.present(name) != nil else { continue }
                guard index < width else { throw SceneDrawingError.invalid("timeline channel") }
                let entries = try timeline.objects(name, limit: remaining)
                remaining -= entries.count
                if !entries.isEmpty { channels.append(try TimelineChannel(index: index, entries: entries)) }
            }
            // A linked or preview-only timeline can carry timing metadata
            // without keys. Its authored property value is already in base.
            return
        }
        for entry in try timeline.objects("keyframes", limit: 4096) {
            let frame = try number(entry["frame"], field: "keyframe", default: -1)
            guard frame >= 0, frame > (keys.last?.frame ?? -1), let raw = entry.present("value") else {
                throw SceneDrawingError.invalid("keyframe order or value")
            }
            guard let curve = try Curve(rawValue: entry.text("interpolation", default: "smooth").lowercased()) else {
                throw SceneDrawingError.unsupported("this keyframe interpolation")
            }
            let sample = try components(raw, field: "keyframe", default: self.relative ? .zero : value, count: width)
            keys.append(Key(frame: frame, value: sample, curve: curve))
        }
        guard let last = keys.last else { throw SceneDrawingError.invalid("empty animation") }
        duration = try number(timeline["frames"], field: "frames", default: last.frame)
        guard duration >= last.frame, duration > 0 else { throw SceneDrawingError.invalid("timeline length") }
    }

    func at(_ seconds: Double, playing: Bool = false) -> Vector {
        if let layerChannel {
            if let value = layerChannel.value { return value }
            if !layerChannel.transient { return layerChannel.base }
        }
        return authoredValue(at: seconds, playing: playing)
    }

    private func authoredValue(at seconds: Double, playing: Bool) -> Vector {
        if let overlay { return overlay.vector }
        if let script { return script.value }
        guard !channels.isEmpty || !keys.isEmpty else { return base }
        let frame = startPaused && !playing ? 0 : seconds * fps
        let position: Double
        switch mode {
        case .timeOfDay: position = (clock ?? SceneWallClock()).dayFraction * duration
        case .single: position = min(frame, duration)
        case .loop: position = frame.truncatingRemainder(dividingBy: duration)
        case .mirror: position = duration - abs(frame.truncatingRemainder(dividingBy: duration * 2) - duration)
        }
        if !channels.isEmpty {
            var value = base
            for channel in channels {
                value[channel.index] = channel.sample(position, wrap: wrap ? duration : nil) +
                    (relative ? base[channel.index] : 0)
            }
            return value
        }
        guard let first = keys.first, let last = keys.last else { return base }
        let offset = relative ? base : .zero
        if position <= first.frame { return offset + first.value }
        if position >= last.frame { return offset + last.value }

        var lower = 0
        var upper = keys.count - 1
        while upper - lower > 1 {
            let midpoint = (lower + upper) / 2
            if keys[midpoint].frame <= position { lower = midpoint } else { upper = midpoint }
        }
        let left = keys[lower], right = keys[upper]
        var t = (position - left.frame) / (right.frame - left.frame)
        switch left.curve {
        case .step: t = 0
        case .smooth: t *= t * (3 - 2 * t)
        case .linear: break
        }
        return offset + left.value + (right.value - left.value) * t
    }
}

/// Exported timelines store independent component tracks. Never merge keys
/// across components: doing so changes the curve of an unaffected component.
private struct TimelineChannel {
    private struct Handle {
        let x, y: Double

        init?(_ raw: Any?, direction: Double) throws {
            guard let raw, !(raw is NSNull) else { return nil }
            guard let object = raw as? Object else { throw SceneDrawingError.invalid("timeline handle") }
            if let enabled = object["enabled"] as? NSNumber,
               CFGetTypeID(enabled) == CFBooleanGetTypeID(), !enabled.boolValue { return nil }
            let x = try number(object["x"], field: "handle x", default: 0)
            guard (0...2).contains(x * direction) else { throw SceneDrawingError.invalid("timeline handle x") }
            self.x = x
            y = try number(object["y"], field: "handle y", default: 0)
        }
    }

    private struct Key {
        let frame, value: Double
        let step: Bool
        let front, back: Handle?
    }

    let index: Int
    private let keys: [Key]

    init(index: Int, entries: [Object]) throws {
        self.index = index
        var keys = [Key]()
        for entry in entries {
            // A lead-in before frame zero can shape the first visible segment.
            guard let position = entry.present("frame") else { throw SceneDrawingError.invalid("channel keyframe") }
            let frame = try number(position, field: "channel keyframe", default: 0)
            guard frame > (keys.last?.frame ?? -.infinity), let raw = entry.present("value") else {
                throw SceneDrawingError.invalid("channel keyframe order or value")
            }
            let step = (entry["step"] as? NSNumber).map {
                CFGetTypeID($0) == CFBooleanGetTypeID() && $0.boolValue
            } ?? false
            keys.append(try Key(frame: frame, value: number(raw, field: "channel value", default: 0),
                                step: step, front: Handle(entry["front"], direction: 1), back: Handle(entry["back"], direction: -1)))
        }
        guard let last = keys.last, last.frame >= 0 else {
            throw SceneDrawingError.invalid("channel keyframe order or value")
        }
        self.keys = keys
    }

    func sample(_ frame: Double, wrap: Double?) -> Double {
        guard let first = keys.first, let last = keys.last else { return 0 }
        if keys.count == 1 { return first.value }
        if frame < first.frame || frame > last.frame {
            if let wrap, first.frame + wrap > last.frame {
                let offset = frame < first.frame ? frame + wrap : frame
                return interpolate(last, first, frame: offset, end: first.frame + wrap)
            }
            return frame < first.frame ? first.value : last.value
        }
        var lo = 0, hi = keys.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if keys[mid].frame <= frame { lo = mid } else { hi = mid }
        }
        let a = keys[lo], b = keys[hi]
        return interpolate(a, b, frame: frame, end: b.frame)
    }

    private func interpolate(_ a: Key, _ b: Key, frame: Double, end: Double) -> Double {
        // The exported step flag belongs to the destination. Only the
        // final authored frame changes value, including across a wrap.
        let start = b.step ? max(a.frame, end - 1) : a.frame
        if frame <= start { return a.value }
        if frame >= end { return b.value }
        let fraction = (frame - start) / (end - start)
        let delta = b.value - a.value
        if b.step || (a.front == nil && b.back == nil) { return a.value + fraction * delta }

        // X is in half-segment units. A missing handle sits on its key.
        // Handles can cross and still give a monotone time coordinate.
        let x1 = (a.front?.x ?? 0) / 2
        let x2 = 1 + (b.back?.x ?? 0) / 2
        var t = fraction
        if x1 != 1.0 / 3 || x2 != 2.0 / 3 {
            var lo = 0.0, hi = 1.0
            for _ in 0..<18 {
                let u = 1 - t
                let x = 3 * u * u * t * x1 + 3 * u * t * t * x2 + t * t * t
                if x < fraction { lo = t } else { hi = t }
                t = (lo + hi) / 2
            }
        }
        let p1 = a.value + (a.front?.y ?? 0)
        let p2 = b.value + (b.back?.y ?? 0)
        let u = 1 - t
        return u * u * u * a.value + 3 * u * u * t * p1 + 3 * u * t * t * p2 + t * t * t * b.value
    }
}
