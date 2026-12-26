// SPDX-License-Identifier: MIT

import Foundation
import simd

struct ScriptVariable {
    var value: ScriptValue
    let constant: Bool
}

struct ScriptState {
    var lastAnimationTime: Double?
    struct Timer {
        let id: UInt64
        var deadline: Double
        let interval: Double?
        let body: SceneScriptProgram.Body
        var captured: [[String: ScriptVariable]]
    }

    struct Animation {
        let from, to: Vector
        let start, duration: Double
        let easing: SceneScriptProgram.Animation.Easing

        func sample(_ time: Double) -> Vector {
            let t = min(1.0, max(0.0, (time - start) / duration))
            let fraction: Double
            switch easing {
            case .linear: fraction = t
            case .easeIn: fraction = t * t
            case .easeOut: fraction = t * (2 - t)
            case .easeInOut: fraction = t < 0.5 ? 2 * t * t : 1 - 2 * (1 - t) * (1 - t)
            }
            return from + (to - from) * fraction
        }
    }

    // A manually started property track uses a local clock even when its
    // authored timeline starts paused. Rewinding discards the local clock.
    var timelineStart: Double?
    var timelineOffset = 0.0
    var timelinePaused = false

    func timelineValue(_ timeline: Track, time: Double) -> Vector {
        guard let timelineStart else { return timeline.at(time) }
        return timeline.at(timelineOffset + (timelinePaused ? 0 : max(0, time - timelineStart)), playing: true)
    }

    var animation: Animation?
    var timers = [Timer]()
    var nextTimer: UInt64 = 0
    var historyWindows = ScriptHistoryWindows()
    var value: Vector
    var text: String?
    var randomState: UInt64
    var initialized = false
    var alignment = [String: String]()
    var hover: ScriptCursor?
    var pressedInside = false
    var globals = [String: ScriptVariable]()
    var exports = Set<String>()
    var interruptedUpdate = false

    /// xorshift64* produces a repeatable sequence per binding. Staging the
    /// state with the frame also rolls back random draws on a failed frame.
    mutating func random() -> Double {
        randomState ^= randomState >> 12
        randomState ^= randomState << 25
        randomState ^= randomState >> 27
        let bits = (randomState &* 2685821657736338717) >> 11
        return Double(bits) / 9_007_199_254_740_992
    }
}

final class ScriptEvaluator {
    typealias Program = SceneScriptProgram
    typealias Value = ScriptValue
    let slot: SceneScriptBinding
    let frame: ScriptFrame
    private var state: ScriptState
    private var scopes = [[String: ScriptVariable]]()
    private var functionScope: Int?
    private var generated = 0
    private var createdText = false
    private var copies = 0
    private var reportingDepth = 0
    private enum LookupError: Error { case missingLayer, emptyFilteredList }
    private var markerTime: Double?

    init(slot: SceneScriptBinding, frame: ScriptFrame, state: ScriptState) {
        self.slot = slot
        self.frame = frame
        self.state = state
    }

    // Exported layer rotations are stored in radians. Only the scripting
    // interface uses degrees, including the previous value passed to update.
    private var angleScale: Double {
        guard slot.field == "angles", let index = slot.layer,
              let layer = frame.layers[index], layer.angles.owns(slot) else { return 1 }
        return layer.angleScale
    }

    private var current: Value {
        if let text = state.text { return .text(text) }
        if ["visible", "pathfollow", "followpath", "pathalign"].contains(slot.field) { return .boolean(state.value.x != 0) }
        if slot.width == 1 { return .number(state.value.x) }
        return .vector(state.value * angleScale, slot.width)
    }

    private func output(_ result: Value) throws -> Vector {
        let vector = try result.expanded(slot.width)
        let scale = angleScale
        var output = state.value
        for i in 0..<slot.width {
            guard vector[i].isFinite, abs(vector[i]) <= 10_000_000 else { throw Value.invalid }
            output[i] = vector[i] / scale
        }
        return output
    }

    private func publish(_ value: Value) throws {
        if state.text != nil {
            let text = try value.string()
            guard text.utf8.count <= 4096 else { throw SceneDrawingError.budget("SceneScript text") }
            state.text = text
        } else {
            state.value = try output(value)
        }
    }

    private func animate(_ spec: Program.Animation) throws {
        guard state.text == nil else { throw SceneDrawingError.unsupported("text animation") }
        guard spec.field == slot.field else { throw SceneDrawingError.unsupported("cross-property animation") }
        let duration = try evaluate(spec.duration).scalar()
        let delay = try spec.delay.map { try evaluate($0).scalar() } ?? 0
        guard duration > 0, duration <= 1e7, (0...1e7).contains(delay) else { throw Value.invalid }
        let from = try spec.from.map { try output(evaluate($0)) } ?? state.value
        let to = try output(evaluate(spec.to))
        state.value = from
        state.animation = .init(from: from, to: to, start: frame.time + delay, duration: duration, easing: spec.easing)
    }

    func invokeExport(_ name: String) throws -> ScriptState {
        guard state.exports.contains(name) else { throw Value.invalid }
        _ = try invoke(name, [])
        return state
    }

    func run() throws -> ScriptState {
        if let timeline = slot.timeline { state.value = state.timelineValue(timeline, time: frame.time) }
        // A pending initialization overrides the first timeline sample.
        // Subsequent ticks continue to sample the authored animation.
        if slot.field == "origin", let index = slot.layer, frame.layers[index]?.origin?.owns(slot) == true {
            frame.initialOrigins.pending.remove(index)
            if let origin = frame.initialOrigins.values.removeValue(forKey: index) { state.value = origin }
        }
        if let animation = state.animation {
            try frame.budget.step()
            state.value = animation.sample(frame.time)
            if frame.time >= animation.start + animation.duration { state.animation = nil }
        }
        if !state.timers.isEmpty { try runTimers() }
        let initial = !state.initialized
        if initial {
            try hoist(slot.program.globalScope.variables, into: &state.globals)
            _ = try execute(slot.program.globals)
            try event(.initialize, argument: current, writesProperty: true)
            guard generated == (slot.program.layerCreation?.count ?? 0),
                  createdText == (slot.program.textLayer != nil) else { throw Value.invalid }
            guard copies == (slot.copies?.indices.count ?? 0) else { throw Value.invalid }
            try event(.applyUserProperties, argument: .namespace(.changes))
            state.initialized = true
        } else {
            if !frame.changed.isEmpty { try event(.applyUserProperties, argument: .namespace(.changes)) }
            if frame.resized { try event(.resizeScreen, argument: .size(frame.size)) }
        }
        if slot.program.usesMedia {
            let previous = initial ? nil : frame.previousMedia
            let current = frame.media
            if initial || (current == nil) != (previous == nil) {
                try event(.mediaStatusChanged, argument: .namespace(.media))
            }
            if initial || current?.playback != previous?.playback {
                try event(.mediaPlaybackChanged, argument: .namespace(.media))
            }
            if current?.properties != previous?.properties {
                try event(.mediaPropertiesChanged, argument: .namespace(.media))
            }
            if current?.properties != previous?.properties || current?.palette != previous?.palette {
                try event(.mediaThumbnailChanged, argument: .namespace(.media))
            }
            if let current, current.playback != .stopped, current.duration > 0,
               current.position != previous?.position || current.duration != previous?.duration {
                try event(.mediaTimelineChanged, argument: .namespace(.media))
            }
        }
        if slot.program.handlers[.animationEvent] != nil, let layer = slot.layer {
            for (time, marker) in try frame.animations.events(layer: layer, after: state.lastAnimationTime, frame: frame) {
                markerTime = time
                try event(.animationEvent, argument: .animationEvent(marker), writesProperty: true)
                markerTime = nil
            }
            state.lastAnimationTime = frame.time
        }
        if let layer = slot.cursorLayer { try cursorEvents(frame.cursorHits[layer]) }
        do {
            try event(.update, argument: current, writesProperty: true)
        } catch LookupError.emptyFilteredList {
            // The initializer ran successfully. Keep the writes that preceded
            // the failed dereference, but stop this update and expose the fault.
            state.interruptedUpdate = true
        }
        return state
    }

    private func cursorEvents(_ hit: ScriptCursor?) throws {
        // During a drag the pressed layer keeps receiving moves beyond its
        // bounds. Reconcile all hover states only when capture ends.
        if frame.cursorCaptured {
            if state.pressedInside, let hit, state.hover?.world != hit.world {
                try event(.cursorMove, argument: .cursor(hit))
                state.hover = hit
            }
            return
        }
        if let hit, hit.inside {
            if state.hover == nil { try event(.cursorEnter, argument: .cursor(hit)) }
            if state.hover?.world != hit.world { try event(.cursorMove, argument: .cursor(hit)) }
            state.hover = hit
            if frame.pointerDown && !frame.wasPointerDown {
                state.pressedInside = true
                try event(.cursorDown, argument: .cursor(hit))
            }
        }
        if !frame.pointerDown && frame.wasPointerDown {
            if hit?.inside == true || state.pressedInside, let release = hit ?? state.hover {
                try event(.cursorUp, argument: .cursor(release))
                if state.pressedInside, hit?.inside == true { try event(.cursorClick, argument: .cursor(release)) }
            }
            state.pressedInside = false
        }
        if hit?.inside != true, let previous = state.hover {
            try event(.cursorLeave, argument: .cursor(hit ?? previous))
            state.hover = nil
        }
    }

    private func event(_ event: Program.Event, argument: Value, writesProperty: Bool = false) throws {
        guard let handler = slot.program.handlers[event] else { return }
        var scope = [String: ScriptVariable]()
        if let name = handler.parameters.first { scope[name] = ScriptVariable(value: argument, constant: false) }
        if event == .animationEvent, handler.parameters.count == 2 {
            scope[handler.parameters[1]] = ScriptVariable(value: current, constant: false)
        }
        if let result = try executeFunction(handler.function, parameters: scope), writesProperty, result != .undefined {
            try publish(result)
        }
    }

    private func hoist(_ names: Set<String>, into scope: inout [String: ScriptVariable]) throws {
        for name in names where scope[name] == nil {
            try frame.budget.step()
            scope[name] = .init(value: .undefined, constant: false)
        }
    }

    private func executeFunction(_ body: Program.Body, parameters: [String: ScriptVariable] = [:]) throws -> Value? {
        var scope = parameters
        try hoist(body.variables, into: &scope)
        let parent = functionScope
        functionScope = scopes.count
        scopes.append(scope)
        defer {
            scopes.removeLast()
            functionScope = parent
        }
        return try execute(body.statements)
    }

    // A var initializer writes to the function's binding (including an
    // existing parameter). Never bypass a block-local or protected counter.
    private func initializeVariable(_ name: String, to value: Value) throws {
        if let functionScope {
            guard local(name) == functionScope else { throw Value.invalid }
            scopes[functionScope][name]?.value = value
        } else {
            state.globals[name]?.value = value
        }
    }

    private func execute(_ statements: [Program.Statement]) throws -> Value? {
        try frame.budget.enter()
        defer { frame.budget.leave() }
        for statement in statements {
            try frame.budget.step()
            switch statement {
            case .declare(let name, let expr, let kind):
                if kind == .function {
                    if let expr { try initializeVariable(name, to: evaluate(expr)) }
                    continue
                }
                let value = try expr.map { try evaluate($0) } ?? .undefined
                let variable = ScriptVariable(value: value, constant: kind == .constant)
                if scopes.isEmpty {
                    guard state.globals.updateValue(variable, forKey: name) == nil else { throw Value.invalid }
                } else {
                    guard scopes[scopes.count - 1].updateValue(variable, forKey: name) == nil else { throw Value.invalid }
                }
            case .assign(let name, let field, let operation, let expr):
                let rhs = try evaluate(expr)
                // Optional media colors can arrive after property setup.
                // No value to publish yet, just like update returning undefined.
                if operation == "=", (name == "thisObject" || name == "thisLayer"),
                   field == "color", slot.field == field, rhs == .undefined,
                   case .member(.variable("shared"), _) = expr { continue }
                try assign(name, field: field, operation: operation, rhs: rhs)
            case .assignLayer(let expression, let field, let operation, let rhs):
                switch try evaluate(expression) {
                case .layer(let layer):
                    let value = try evaluate(rhs)
                    // Do not alter a sound's gain before the slider has
                    // published its first sample. Zero is a valid sample.
                    if operation == "=", field == "volume", frame.layers[layer]?.soundVolume != nil,
                       value == .undefined, case .member(.variable("shared"), _) = rhs { continue }
                    try assignLayer(layer, field: field, operation: operation, rhs: value)
                case .effect(let layer, let index) where field == "visible" && operation == "=":
                    try assignEffect(layer, index, value: evaluate(rhs))
                default: throw Value.invalid
                }
            case .appendNumber(let name, let expression):
                let item = try evaluate(expression)
                if case .spawnedParticle = item {
                    try appendLayer(name, item)
                    continue
                }
                if case .layer = item, !state.initialized,
                   slot.program.layerCreation != nil || slot.program.layerCopies != nil || slot.program.collectsLayers {
                    try appendLayer(name, item)
                    continue
                }
                let value = try item.scalar()
                try editNumbers(name) { values in
                    guard values.count < 64 else { throw SceneDrawingError.budget("SceneScript numeric array") }
                    values.append(value)
                }
            case .setUTCYear(let name, let expression):
                let year = try evaluate(expression).scalar()
                let index = local(name)
                guard var variable = index.flatMap({ scopes[$0][name] }) ?? state.globals[name] else {
                    throw Value.invalid
                }
                variable.value = try variable.value.replacingUTCYear(year, zone: frame.clock.zone)
                if let index { scopes[index][name] = variable } else { state.globals[name] = variable }
            case .editHistory(let name, let row, let prepend, let limit):
                let offset = try Double(row) ?? evaluate(.variable(row)).scalar()
                let item = try prepend.map { try evaluate($0).scalar() }
                let bound = try limit.map { try evaluate($0).historyScalar() }
                guard try editHistory(name, index: offset, edit: { entry in
                    if let item, let bound {
                        return try state.historyWindows.insert(item, limit: bound, row: entry)
                    }
                    guard case .samples(var values) = entry else { throw Value.invalid }
                    if let item {
                        guard values.count < 64 else { throw SceneDrawingError.budget("SceneScript numeric array") }
                        values.insert(item, at: 0)
                    } else {
                        _ = values.popLast()
                    }
                    return .samples(values)
                }) else { throw Value.invalid }
            case .writeNumber(let name, let counter, let operation, let expression):
                let index = try Int(counter) ?? Int(exactly: evaluate(.variable(counter)).scalar())
                let value = try evaluate(expression)
                if slot.program.usesHistory, let index,
                   try editHistory(name, index: Double(index), allowSparse: operation == "=", edit: { entry in
                       let result = try operation == "=" ? value : entry.operation(String(operation.prefix(1)), value)
                       return try .number(result.checked().scalar())
                   }) { continue }
                try editNumbers(name) { values in
                    guard let index, values.indices.contains(index) else { throw Value.invalid }
                    let result = try operation == "=" ? value :
                        Value.number(values[index]).operation(String(operation.prefix(1)), value)
                    values[index] = try result.checked().scalar()
                }
            case .textureRate(let expression):
                guard let index = slot.layer else { throw Value.invalid }
                _ = try frame.textures.update(index, method: nil, args: [evaluate(expression)], frame: frame)
            case .invoke(let expression):
                // A controller may send a transport command to a soundtrack
                // omitted from this export. There is no player to command.
                // Keep missing property reads and invalid receivers strict.
                if case .call(let lookup?, let method, let args) = expression,
                   [.play, .pause, .stop].contains(method), args.isEmpty,
                   case .call(.variable("thisScene")?, let query, _) = lookup,
                   query == .getLayer || query == .getLayerByID {
                    let target = try evaluate(lookup)
                    if target != .undefined { _ = try call(target, method, []) }
                    continue
                }
                _ = try evaluate(expression)
            case .restartInitializer:
                // The parser has proved this setup consists of one delayed
                // task. Do not retain or chain the previous timer's locals.
                let caller = scopes
                scopes = []
                defer { scopes = caller }
                try event(.initialize, argument: current)
            case .forEach(let collection, let prefix, let item, let index, let body):
                let values: [Value]
                switch try evaluate(collection) {
                case .labels(let labels): values = labels.map(Value.text)
                case .samples(let numbers): values = numbers.map(Value.number)
                case .arguments(let arguments): values = arguments
                default: throw Value.invalid
                }
                guard values.count <= 128 else { throw SceneDrawingError.budget("SceneScript loop iterations") }
                for (offset, value) in values.enumerated() {
                    try frame.budget.step()
                    var value = value
                    if let prefix {
                        try frame.budget.step()
                        guard case .text(let name) = try member(value, "name") else { throw Value.invalid }
                        if !name.utf8.starts(with: prefix.utf8) { value = .undefined }
                    }
                    var scope = [item: ScriptVariable(value: value, constant: false)]
                    if let index { scope[index] = ScriptVariable(value: .number(Double(offset)), constant: false) }
                    _ = try executeFunction(body, parameters: scope)
                }
            case .countedLoop(let name, let functionScoped, let start, let condition, let delta, let body):
                if let plan = slot.program.layerCreation,
                   case .declare(_, .call(_, .createLayer, _)?, _)? = body.first {
                    try materialize(plan)
                    if functionScoped { try initializeVariable(name, to: .number(Double(plan.count + 1))) }
                    continue
                }
                if let result = try loop(name, functionScoped: functionScoped, start: start, condition: condition,
                                         delta: delta, body: body) {
                    return result
                }
            case .animate(let spec):
                try animate(spec)
            case .block(let statements):
                if let result = try executeBlock(statements) { return result }
            case .reportingMissingLayer(let statements):
                reportingDepth += 1
                defer { reportingDepth -= 1 }
                do {
                    if let result = try executeBlock(statements) { return result }
                } catch LookupError.missingLayer {
                    try frame.budget.step()
                }
            case .recoveringLayer(let statements, let recovery):
                reportingDepth += 1
                defer { reportingDepth -= 1 }
                do {
                    if let result = try executeBlock(statements) { return result }
                } catch LookupError.missingLayer {
                    if let result = try executeBlock(recovery) { return result }
                }
            case .exportHelper(let name): state.exports.insert(name)
            case .callShared(let name):
                guard frame.controllers.requests.count < 16 else { throw SceneDrawingError.budget("SceneScript calls") }
                frame.controllers.requests.append(name)
            case .branch(let condition, let yes, let no):
                let body = try evaluate(condition).truthy ? yes : no
                if let result = try executeBlock(body) { return result }
            case .selection(let key, let clauses):
                if let result = try selection(evaluate(key), clauses) { return result }
            case .control(let control):
                throw control
            case .lengthLoop(let condition, let body):
                for i in 0...128 {
                    try frame.budget.step()
                    guard try evaluate(condition).truthy else { break }
                    guard i < 128 else { throw SceneDrawingError.budget("SceneScript loop iterations") }
                    do {
                        if let result = try executeBlock(body) { return result }
                    } catch Program.Control.exit { break }
                    catch Program.Control.next { continue }
                }
            case .result(let expression):
                return try expression.map { try evaluate($0) } ?? .undefined
            }
        }
        return nil
    }

    private func executeBlock(_ statements: [Program.Statement]) throws -> Value? {
        scopes.append([:])
        defer { scopes.removeLast() }
        return try execute(statements)
    }

    /// Report only a missing result from a direct, well-formed name lookup.
    /// Script errors, malformed inputs and budget failures always escape.
    private func isNamedLayerRead(_ expression: Program.Expression, field: String) -> Bool {
        guard case .call(.variable("thisScene")?, let method, let args) = expression,
              method == .getLayer || method == .getLayerByID, args.count == 1,
              case .literal(.text(let name)) = args[0], !name.isEmpty else { return false }
        return ["name", "origin", "size", "scale", "angles", "visible", "color", "alpha", "opacity",
                "brightness", "parallaxDepth", "alignment"].contains(field)
    }

    private func selection(_ key: Value, _ clauses: [Program.Clause]) throws -> Value? {
        var start: Int?
        for (i, clause) in clauses.enumerated() {
            try frame.budget.step()
            if clause.label == nil { start = i }
            if clause.label == key {
                start = i
                break
            }
        }
        guard let start else { return nil }
        scopes.append([:])
        defer { scopes.removeLast() }
        // Cases fall through in the same lexical scope. A continue still
        // belongs to the enclosing loop and a return to the current function.
        for clause in clauses[start...] {
            try frame.budget.step()
            do {
                if let result = try execute(clause.body) { return result }
            } catch Program.Control.exit { break }
        }
        return nil
    }

    private func local(_ name: String) -> Int? {
        scopes.indices.last { scopes[$0][name] != nil }
    }

    private func removeElement(_ name: String, first: Bool) throws -> Value {
        let index = local(name)
        guard var variable = index.flatMap({ scopes[$0][name] }) ?? state.globals[name] else { throw Value.invalid }
        let removed: Value
        switch variable.value {
        case .labels(var items):
            guard !items.isEmpty else { return .undefined }
            removed = .text(first ? items.removeFirst() : items.removeLast())
            variable.value = .labels(items)
        case .samples(var items):
            guard !items.isEmpty else { return .undefined }
            removed = .number(first ? items.removeFirst() : items.removeLast())
            variable.value = .samples(items)
        case .arguments(var items):
            guard !items.isEmpty else { return .undefined }
            removed = first ? items.removeFirst() : items.removeLast()
            variable.value = .arguments(items)
        default: throw Value.invalid
        }
        if let index { scopes[index][name] = variable } else { state.globals[name] = variable }
        return removed
    }

    private func appendLayer(_ name: String, _ item: Value) throws {
        let index = local(name)
        guard var variable = index.flatMap({ scopes[$0][name] }) ?? state.globals[name] else { throw Value.invalid }
        var items: [Value]
        switch variable.value {
        case .labels(let list) where list.isEmpty: items = []
        case .samples(let list) where list.isEmpty: items = []
        case .arguments(let list) where list.count < 64: items = list
        default: throw Value.invalid
        }
        items.append(item)
        variable.value = .arguments(items)
        if let index { scopes[index][name] = variable } else { state.globals[name] = variable }
    }

    /// The compiler proved the allocation count, insertion point, and
    /// loop-invariant writes. Charge for each instance and property while
    /// resolving handles in the original creation order.
    private func materialize(_ plan: ScriptLayerPlan) throws {
        guard !state.initialized, generated == 0, let owner = slot.layer,
              try evaluate(.variable(plan.insertion)) == .number(Double(owner - plan.count)),
              try evaluate(.variable("thisScene")) == .namespace(.scene) else { throw Value.invalid }
        let writes = try plan.assignments.map { ($0.0, try evaluate($0.1)) }
        for offset in 1...plan.count {
            try frame.budget.step()
            let index = owner - offset
            for (field, value) in writes {
                try frame.budget.step()
                try assignLayer(index, field: field, operation: "=", rhs: value)
            }
            if let array = plan.array {
                try frame.budget.step()
                try appendLayer(array, .layer(index))
            }
        }
        generated = plan.count
    }

    /// Flat numeric storage belongs to the staged variable. Arrays do
    /// not alias across bindings, helper arguments or failed frames.
    private func editNumbers(_ name: String, _ edit: (inout [Double]) throws -> Void) throws {
        let index = local(name)
        guard var variable = index.flatMap({ scopes[$0][name] }) ?? state.globals[name] else { throw Value.invalid }
        var values: [Double]
        switch variable.value {
        case .labels(let list) where list.isEmpty: values = []
        case .samples(let list): values = list
        default: throw Value.invalid
        }
        try edit(&values)
        variable.value = .samples(values)
        if let index { scopes[index][name] = variable } else { state.globals[name] = variable }
    }

    private func editHistory(_ name: String, index: Double, allowSparse: Bool = false,
                             edit: (Value) throws -> Value) throws -> Bool {
        let scope = local(name)
        guard var variable = scope.flatMap({ scopes[$0][name] }) ?? state.globals[name],
              let index = Int(exactly: index), (0..<64).contains(index) else { throw Value.invalid }
        var entries: [Value]
        switch variable.value {
        case .history(let list): entries = list
        case .labels(let list) where list.isEmpty && allowSparse: entries = []
        case .samples: return false
        default: throw Value.invalid
        }
        if allowSparse {
            while entries.count <= index { entries.append(.undefined) }
        }
        guard entries.indices.contains(index) else { throw Value.invalid }
        entries[index] = try edit(entries[index])
        variable.value = .history(entries)
        if let scope { scopes[scope][name] = variable } else { state.globals[name] = variable }
        return true
    }

    private func effect(_ layer: Int, _ index: Int) throws -> ScriptEffect {
        guard let target = frame.layers[layer], target.effects.indices.contains(index) else { throw Value.invalid }
        return target.effects[index]
    }

    private func assignEffect(_ layer: Int, _ index: Int, value: Value) throws {
        let visible = try effect(layer, index).visible
        if visible.owns(slot) { return try publish(value) }
        guard let channel = visible.layerChannel else {
            throw SceneDrawingError.unsupported("SceneScript effect assignment")
        }
        try frame.layerWrites.set(channel, value: value, unitScale: 1)
    }

    private func assignLayer(_ index: Int, field: String, operation: String, rhs: Value) throws {
        if field == "alignment", operation == "=", case .text(let alignment) = rhs {
            guard ["center", "centre", "top", "bottom", "left", "right", "topleft", "topright",
                   "bottomleft", "bottomright"].contains(alignment) else { throw Value.invalid }
            frame.playback.imageAlignment[index] = alignment
            return
        }
        let field = field == "opacity" ? "alpha" : field
        guard let layer = frame.layers[index] else { throw Value.invalid }
        let value = try operation == "=" ? rhs :
            member(.layer(index), field).operation(String(operation.prefix(1)), rhs).checked()
        if field == "solid", case .boolean(let solid) = value {
            frame.playback.solid[index] = solid
            return
        }
        if field == "pointsize", let size = try? value.scalar(), (1...512).contains(size), layer.textChannel != nil {
            frame.playback.pointSize[index] = size
            return
        }
        if index == slot.layer, field == slot.field {
            try publish(value)
        } else if field == "visible", layer.clickVisibility,
                  slot.program.collectsLayers || slot.program.handlers[.mediaPlaybackChanged] != nil,
                  case .boolean(let visible) = value {
            frame.controllers.visibility[index] = visible
        } else if slot.program.collectsLayers, field == "alpha", !layer.alpha.acceptsLayerWrites {
            let alpha = try value.scalar()
            guard alpha.isFinite, abs(alpha) <= 10_000_000 else { throw Value.invalid }
            frame.controllers.opacity[index] = alpha
        } else if slot.program.collectsLayers, field == "text", frame.controllers.previousCaption[index] != nil {
            let text = try value.string()
            guard text.utf8.count <= 4096 else { throw Value.invalid }
            frame.controllers.caption[index] = text
        } else if field == "origin", !state.initialized, frame.initialOrigins.pending.contains(index) {
            let origin = try value.expanded(3)
            guard (0..<3).allSatisfy({ origin[$0].isFinite && abs(origin[$0]) <= 10_000_000 }) else { throw Value.invalid }
            frame.initialOrigins.values[index] = origin
        } else {
            try layer.assign(field, value: value, frame: frame)
        }
    }

    private func assign(_ name: String, field: String?, operation: String, rhs: Value) throws {
        func combine(_ old: Value) throws -> Value {
            guard operation != "=" else { return rhs }
            return try old.operation(String(operation.prefix(1)), rhs).checked()
        }
        if name == "thisLayer" || name == "thisObject" {
            if name == "thisLayer", slot.layer != nil, operation == "=", case .text(let text) = rhs,
               let field, field == "horizontalalign" || field == "verticalalign" {
                if field == "horizontalalign" {
                    state.alignment[field] = ["center", "right"].contains(text) ? text : "left"
                } else {
                    state.alignment[field] = ["top", "bottom"].contains(text) ? text : "center"
                }
                return
            }
            if field == "alpha", slot.field != "alpha", name == "thisLayer", operation == "=",
               let layer = slot.layer, slot.program.usesMedia, !slot.program.collectsLayers {
                let opacity = try rhs.scalar()
                guard opacity.isFinite, abs(opacity) <= 10_000_000 else { throw Value.invalid }
                frame.mediaWrites.alpha[layer] = opacity
                return
            }
            if name == "thisLayer", let layer = slot.layer, let field, field != slot.field {
                return try assignLayer(layer, field: field, operation: operation, rhs: rhs)
            }
            guard field == slot.field else { throw SceneDrawingError.unsupported("cross-property SceneScript assignment") }
            try publish(combine(current))
            return
        }
        let index = local(name)
        if name == "thisScene", let field, index == nil, state.globals[name] == nil {
            if slot.layer == nil, slot.field == field { return try publish(combine(current)) }
            guard let channel = frame.layers.sceneTracks[field]?.layerChannel else { throw Value.invalid }
            return try frame.layerWrites.set(channel, value: combine(member(.namespace(.scene), field)), unitScale: 1)
        }
        if name == "shared", let field, index == nil, state.globals[name] == nil {
            try frame.shared.set(field, combine(frame.shared[field]))
            return
        }
        guard var variable = index.flatMap({ scopes[$0][name] }) ?? state.globals[name] else {
            throw Value.invalid
        }
        if let field {
            if case .effect(let layer, let index) = variable.value, field == "visible", operation == "=" {
                return try assignEffect(layer, index, value: rhs)
            }
            if case .spawnedParticle(let id) = variable.value, operation == "=" {
                return try frame.playback.dynamicParticles.assign(id, field: field, value: rhs)
            }
            if case .layer(let layer) = variable.value {
                return try assignLayer(layer, field: field, operation: operation, rhs: rhs)
            }
            if case .trackDetails(let title, let artist) = variable.value, operation == "=",
               case .text(let value) = rhs, field == "title" || field == "artist" {
                variable.value = field == "title" ? .trackDetails(value, artist) : .trackDetails(title, value)
                if let index { scopes[index][name] = variable } else { state.globals[name] = variable }
                return
            }
            if case .textureAnimation(let layer) = variable.value, field == "rate" {
                let value = try combine(.number(frame.textures.rate(layer)))
                _ = try frame.textures.update(layer, method: nil, args: [value], frame: frame)
                return
            }
            guard let component = Value.component(field), case .vector(var vector, let width) = variable.value,
                  component < width else { throw Value.invalid }
            vector[component] = try combine(.number(vector[component])).scalar()
            variable.value = .vector(vector, width)
        } else {
            guard !variable.constant else { throw Value.invalid }
            variable.value = try combine(variable.value)
        }
        if let index { scopes[index][name] = variable } else { state.globals[name] = variable }
    }

    private func evaluate(_ expression: Program.Expression) throws -> Value {
        try frame.budget.enter()
        defer { frame.budget.leave() }
        try frame.budget.step()
        switch expression {
        case .literal(let value): return value
        case .variable(let name):
            if let index = local(name), let local = scopes[index][name] { return local.value }
            if let global = state.globals[name] { return global.value }
            switch name {
            case "shared": return .namespace(.shared)
            case "localStorage": return .namespace(.storage)
            case "NaN": return .missingNumber
            case "Math": return .namespace(.math)
            case "Array": return .namespace(.array)
            case "Vec3": return .namespace(.vec3)
            case "Date": return .namespace(.date)
            case "engine": return .namespace(.engine)
            case "scriptProperties": return .namespace(.controls)
            case "input": return .namespace(.input)
            case "thisScene": return .namespace(.scene)
            case "thisLayer":
                if let index = slot.layer, frame.layers[index] != nil {
                    return scopes.isEmpty ? .undefined : .layer(index)
                }
                return .namespace(.layer)
            case "thisObject": return .namespace(.layer)
            default: throw SceneDrawingError.unsupported("SceneScript identifier")
            }
        case .member(let base, let name):
            if case .index(.variable(let list), .literal(.number(0))) = base,
               name == "alpha", local(list) == nil, state.globals[list]?.value == .labels([]),
               ScriptPlaylist.filteredLayers(slot.program)?.list == list {
                throw LookupError.emptyFilteredList
            }
            let value = try evaluate(base)
            if reportingDepth > 0, case .undefined = value, isNamedLayerRead(base, field: name) {
                throw LookupError.missingLayer
            }
            return try member(value, name)
        case .store(let name, let field, let expression):
            let rhs = try evaluate(expression)
            try assign(name, field: field, operation: "=", rhs: rhs)
            return rhs
        case .index(let base, let key):
            let value = try evaluate(base), index = try evaluate(key)
            if case .text(let name) = index {
                if value == .namespace(.media), !SceneMediaState.thumbnailFields.contains(name) { throw Value.invalid }
                return try member(value, name)
            }
            if case .text(let text) = value {
                guard let offset = try Int(exactly: index.scalar()), offset >= 0,
                      offset < text.utf16.count else { return .undefined }
                let unit = text.utf16[text.utf16.index(text.utf16.startIndex, offsetBy: offset)]
                return .text(String(decoding: [unit], as: UTF16.self))
            }
            if case .labels(let labels) = value {
                if index == .missingNumber { return .undefined }
                // A missing label is undefined. As with an update that
                // returns nothing, a direct lookup keeps the prior text.
                guard let index = try Int(exactly: index.scalar()), labels.indices.contains(index) else {
                    return .undefined
                }
                return .text(labels[index])
            }
            if case .history(let entries) = value {
                guard let i = try Int(exactly: index.scalar()), (0..<64).contains(i) else { throw Value.invalid }
                return entries.indices.contains(i) ? entries[i] : .undefined
            }
            if case .window(let id) = value {
                guard let i = try Int(exactly: index.scalar()) else { throw Value.invalid }
                return try state.historyWindows[id].sample(i)
            }
            if case .samples(let values) = value {
                guard let index = try Int(exactly: index.scalar()), values.indices.contains(index) else { throw Value.invalid }
                return .number(values[index])
            }
            if case .arguments(let args) = value {
                guard let index = try Int(exactly: index.scalar()), args.indices.contains(index) else { throw Value.invalid }
                return args[index]
            }
            guard case .bands(let resolution, let channel) = value else { throw Value.invalid }
            return try frame.audio(channel, resolution: resolution, index: index.scalar())
        case .sum(let base):
            let samples = try evaluate(base)
            let count: Int
            switch samples {
            case .samples(let values): count = values.count
            case .arguments(let args): count = args.count
            case .bands(let resolution, _): count = resolution
            default: throw Value.invalid
            }
            guard count > 0 else { throw Value.invalid }
            var total = 0.0
            for index in 0..<count {
                try frame.budget.step()
                switch samples {
                case .samples(let values): total += values[index]
                case .arguments(let args): total += try args[index].scalar()
                case .bands(_, let channel):
                    total += try frame.audio(channel, resolution: count, index: Double(index)).scalar()
                default: throw Value.invalid
                }
            }
            return try Value.number(total).checked()
        case .helper(let name, let args):
            return try invoke(name, args.map(evaluate))
        case .timer(let repeats, let delay, let body):
            let seconds = try delay.map { try evaluate($0).scalar() / 1000 } ?? 0
            if repeats && seconds <= 0 { return .undefined }
            let deadline = frame.time + max(0, seconds)
            guard !scopes.isEmpty, deadline.isFinite, state.timers.count < 16,
                  scopes.reduce(0, { $0 + $1.count }) <= 32, state.nextTimer < UInt64.max else {
                throw SceneDrawingError.budget("SceneScript timers")
            }
            state.nextTimer += 1
            state.timers.append(.init(id: state.nextTimer, deadline: deadline, interval: repeats ? seconds : nil,
                                      body: body, captured: scopes))
            return .timerHandle(state.nextTimer)
        case .call(let base, let method, let args):
            if case .variable(let name)? = base, (method == .pop || method == .shift), args.isEmpty {
                return try removeElement(name, first: method == .shift)
            }
            let receiver = try base.map { try evaluate($0) }
            return try call(receiver, method, args.map(evaluate)).checked()
        case .unary(let op, let expression):
            let value = try evaluate(expression)
            if op == "--", case .variable(let name) = expression {
                try assign(name, field: nil, operation: "-=", rhs: .number(1))
                return .number(try value.scalar())
            }
            if op == "+" { return try value.asNumber() }
            if op == "!" { return .boolean(!value.truthy) }
            if op == "instanceof String" { return .boolean(false) }
            if op == "typeof" {
                switch value {
                case .text: return .text("string")
                case .number, .missingNumber: return .text("number")
                case .boolean: return .text("boolean")
                case .undefined: return .text("undefined")
                default: return .text("object")
                }
            }
            return try .number((op == "-" ? -1 : 1) * value.scalar())
        case .binary(let op, let left, let right):
            let first = try evaluate(left)
            if op == "&&" { return try first.truthy ? evaluate(right) : first }
            if op == "||" { return try first.truthy ? first : evaluate(right) }
            let second = try evaluate(right)
            if slot.program.usesHistory { return try first.historyOperation(op, second) }
            return try first.operation(op, second).checked()
        case .conditional(let condition, let yes, let no):
            return try evaluate(evaluate(condition).truthy ? yes : no)
        }
    }

    private var changes: [String: Value] { state.initialized ? frame.changed : frame.properties }

    private func member(_ base: Value, _ field: String) throws -> Value {
        switch base {
        case .trackDetails(let title, let artist):
            if field == "title" { return .text(title) }
            if field == "artist" { return .text(artist) }
        case .animationEvent(let marker):
            if field == "name" { return .text(marker.name) }
            if field == "frame" { return .number(marker.frame) }
        case .cursor(let cursor):
            if field == "worldPosition" { return .vector(cursor.world, 3) }
            if field == "localPosition" { return .vector(cursor.local, 3) }
            if field == "hitBox" { return .undefined }
        case .namespace(.math):
            if field == "PI" { return .number(.pi) }
            if field == "E" { return .number(exp(1.0)) }
        case .namespace(.weMath):
            if field == "deg2rad" { return .number(.pi / 180) }
            if field == "rad2deg" { return .number(180 / .pi) }
        case .namespace(.input):
            if field == "cursorLeftDown" { return .boolean(frame.pointerDown) }
            if field == "cursorWorldPosition" { return .vector(frame.worldPosition, 3) }
            if field == "cursorScreenPosition" { return .vector(frame.screenPosition, 2) }
        case .namespace(.engine):
            switch field {
            case "runtime": return .number(frame.time.truncatingRemainder(dividingBy: 432_000))
            case "frametime": return .number(frame.delta)
            case "screenResolution": return .size(frame.size)
            case "canvasSize": return .size(frame.canvas)
            case "timeOfDay": return .number(frame.clock.dayFraction)
            case "userProperties": return .namespace(.user)
            case "AUDIO_RESOLUTION_16": return .number(16)
            case "AUDIO_RESOLUTION_32": return .number(32)
            case "AUDIO_RESOLUTION_64": return .number(64)
            default: break
            }
        case .namespace(.shared): return frame.shared[field]
        case .namespace(.scene):
            if slot.layer == nil, field == slot.field { return current }
            return try frame.layers.sceneValue(field, frame: frame).checked()
        case .namespace(.controls): return slot.controls[field] ?? .undefined
        case .namespace(.user): return frame.properties[field] ?? .undefined
        case .namespace(.changes): return changes[field] ?? .undefined
        case .namespace(.media):
            switch field {
            case "enabled": return .boolean(frame.media != nil)
            case "hasThumbnail": return .boolean(frame.media?.palette != nil)
            case "primaryColor", "secondaryColor", "tertiaryColor", "textColor", "highContrastColor":
                return .vector(frame.media?.palette?[field] ?? .zero, 3)
            case "state": return .number(Double(frame.media?.playback.rawValue ?? 0))
            case "duration": return .number(frame.media?.duration ?? 0)
            case "position": return .number(frame.media?.position ?? 0)
            default: return .text(frame.media?.properties[field] ?? "")
            }
        case .namespace(.layer):
            if field == slot.field { return current }
        case .layer(let index):
            if field == "visible", let value = frame.controllers.visibility[index] { return .boolean(value) }
            if field == "alpha", let value = frame.controllers.opacity[index] { return .number(value) }
            if field == "text", let value = frame.controllers.caption[index] ?? frame.controllers.previousCaption[index] {
                return .text(value)
            }
            if field == "alignment", let value = frame.playback.imageAlignment[index] ?? frame.layers[index]?.imageAlignment {
                return .text(value)
            }
            let field = field == "opacity" ? "alpha" : field
            if index == slot.layer, field == slot.field { return current }
            if field == "origin", let value = frame.initialOrigins.values[index] { return .vector(value, 3) }
            if field == "visible", slot.program.usesMedia, let visible = frame.mediaWrites.visible[index] {
                return .boolean(visible)
            }
            guard let layer = frame.layers[index] else { throw Value.invalid }
            return try layer.value(field, frame: frame).checked()
        case .effect(let layer, let index):
            let target = try effect(layer, index)
            if field == "name" { return .text(target.name) }
            if field == "visible" {
                if target.visible.owns(slot) { return current }
                return .boolean(frame.layerWrites.sample(target.visible, frame: frame).x != 0)
            }
        case .textureAnimation(let index):
            if field == "rate" { return .number(frame.textures.rate(index)) }
            if field == "duration", let duration = frame.layers[index]?.frameEnds.last { return .number(duration) }
            if field == "frameCount", let layer = frame.layers[index] { return .number(Double(layer.frameEnds.count)) }
        case .audio(let resolution):
            if let channel = Value.Channel(rawValue: field) { return .bands(resolution, channel) }
        case .text(let text):
            if field == "length" { return .number(Double(text.utf16.count)) }
        case .labels(let labels):
            if field == "length" { return .number(Double(labels.count)) }
        case .history(let entries):
            if field == "length" { return .number(Double(entries.count)) }
        case .window(let id):
            if field == "length" { return .number(Double(state.historyWindows[id].count)) }
        case .samples(let values):
            if field == "length" { return .number(Double(values.count)) }
        case .transform(let columns):
            if field == "m" { return .samples(columns) }
        case .arguments(let args):
            if field == "length" { return .number(Double(args.count)) }
        case .bands(let resolution, _):
            if field == "length" { return .number(Double(resolution)) }
        case .vector(let vector, let width):
            if let lane = Value.component(field), lane < width { return .number(vector[lane]) }
        default: break
        }
        throw SceneDrawingError.unsupported("SceneScript member")
    }

    private func call(_ receiver: Value?, _ method: Program.Method, _ args: [Value]) throws -> Value {
        guard let receiver else {
            if method == .RegExp {
                guard args.count == 2, case .text(let pattern) = args[0], args[1] == .text("g"),
                      ScriptPlaylist.wrapWidth(pattern) != nil else { throw Value.invalid }
                return .text(pattern)
            }
            if args.count == 1 {
                switch method {
                case .String: return try .text(args[0].string())
                case .isNaN: return try .boolean(args[0].asNumber() == .missingNumber)
                case .Array:
                    guard let count = try Int(exactly: args[0].scalar()), (0...64).contains(count) else {
                        throw SceneDrawingError.budget("SceneScript string array")
                    }
                    return .labels(Array(repeating: "", count: count))
                default: break
                }
            }
            if method == .parseInt { return try Value.parseInteger(args) }
            if method == .Date {
                if !args.isEmpty { return try Value.date(args, zone: frame.clock.zone) }
                let epoch = frame.clock.date.timeIntervalSince1970
                let millis = floor(epoch * 1000)
                // Infer the integral offset from the same local clock sample as
                // engine.timeOfDay. Rounding the offset avoids a one-ms drift
                // when a fractional day lands just below a second boundary.
                let offset = (frame.clock.dayFraction * 86_400 - epoch).rounded()
                guard let local = Int(exactly: millis + offset * 1000), (0..<86_400_000).contains(local) else {
                    throw Value.invalid
                }
                return .timestamp(epochMilliseconds: millis, localMilliseconds: local, calendar: frame.clock.localCalendar)
            }
            return try Value.construct(method, args)
        }
        if method == .hasOwnProperty, args.count == 1, case .text(let field) = args[0] {
            switch receiver {
            case .vector(_, let width): return .boolean((Value.component(field) ?? width) < width)
            case .boolean, .number: return .boolean(false)
            case .text(let text): return .boolean(field == "length" || Int(field).map { (0..<text.utf16.count).contains($0) } == true)
            default: break
            }
        }
        switch receiver {
        case .namespace(.storage):
            guard case .text(let key)? = args.first, key.utf8.count <= 256 else { throw Value.invalid }
            if method == .get, args.count == 1 { return frame.shared.stored(key) }
            guard method == .set, args.count == 2 else { throw Value.invalid }
            try frame.shared.set(key, args[1], inStorage: true)
            return .undefined
        case .namespace(.array) where method == .isArray && args.count == 1:
            switch args[0] {
            case .samples, .arguments, .labels, .bands, .history, .window: return .boolean(true)
            default: return .boolean(false)
            }
        case .namespace(.engine) where method == .openUserShortcut:
            // Keira exposes no user-assigned system shortcuts. A project
            // property or a scene string is never permission to launch one.
            guard args.count == 1, case .text(let key) = args[0], !key.isEmpty, key.utf8.count <= 256 else {
                throw Value.invalid
            }
            return .boolean(false)
        case .namespace(.engine) where method == .registerAsset:
            guard scopes.isEmpty, let asset = slot.program.particleAsset, args == [.text(asset)] else { throw Value.invalid }
            return .particleAsset(asset)
        case .namespace(.scene):
            if let asset = slot.program.particleAsset {
                if method == .createLayer, args == [.particleAsset(asset)] {
                    return try frame.playback.dynamicParticles.create(asset, time: frame.time, layers: frame.layers.count)
                }
                if case .spawnedParticle(let id)? = args.first {
                    if method == .destroyLayer, args.count == 1 {
                        try frame.playback.dynamicParticles.remove(id)
                        return .undefined
                    }
                    if method == .sortLayer, args.count == 2, let index = try Int(exactly: args[1].scalar()) {
                        try frame.playback.dynamicParticles.sort(id, to: index, layers: frame.layers.count)
                        return .boolean(true)
                    }
                }
            }
            if method == .getLayerCount, args.isEmpty {
                return .number(Double(frame.layers.count + frame.playback.dynamicParticles.instances.count))
            }
            if slot.program.textLayer != nil, !state.initialized, let owner = slot.layer {
                if method == .createLayer, args.isEmpty, !createdText {
                    createdText = true
                    return .layer(owner - 1)
                }
                if method == .getLayerIndex, args == [.layer(owner)] { return .number(Double(owner - 1)) }
                if method == .sortLayer, createdText, args == [.layer(owner - 1), .number(Double(owner - 1))] {
                    return .boolean(true)
                }
            }
            if let plan = slot.copies, let template = plan.template, args == [.layer(template)], !state.initialized {
                if method == .getInitialLayerConfig { return .layer(template) }
                if method == .createLayer, copies < plan.indices.count {
                    defer { copies += 1 }
                    return .layer(plan.indices.lowerBound + copies)
                }
            }
            // Repeated insertion before the owner at its original index
            // gives the newly created layers reverse paint order.
            if method == .getLayerIndex, args.count == 1, case .layer(let index) = args[0] {
                if !state.initialized, let plan = slot.program.layerCreation, index == slot.layer {
                    return .number(Double(index - plan.count + generated))
                }
                return .number(Double(index))
            }
            return try frame.layers.query(method, args)
        case .namespace(.layer) where method == .getAnimation && args.isEmpty:
            return slot.timeline == nil ? .undefined : .namespace(.propertyAnimation)
        case .namespace(.propertyAnimation) where args.isEmpty:
            guard let timeline = slot.timeline else { throw Value.invalid }
            switch method {
            case .play:
                if !state.timelinePaused { state.timelineOffset = 0 }
                state.timelinePaused = false
            case .stop:
                state.timelineOffset = 0
                state.timelinePaused = true
            case .pause:
                if !state.timelinePaused {
                    state.timelineOffset += max(0, frame.time - (state.timelineStart ?? 0))
                }
                state.timelinePaused = true
            default: throw Value.invalid
            }
            state.timelineStart = frame.time
            state.value = state.timelineValue(timeline, time: frame.time)
            if let layer = slot.layer, frame.layers[layer]?.alpha.owns(slot) == true {
                frame.mediaWrites.alpha.removeValue(forKey: layer)
            }
            return .undefined
        case .transform(var columns) where method == .translation && columns.count == 16:
            if args.isEmpty { return .vector(Vector(columns[12], columns[13], columns[14], 0), 3) }
            guard args.count == 1, case .vector(let position, 3) = args[0] else { throw Value.invalid }
            for i in 0..<3 {
                guard abs(position[i]) <= 10_000_000 else { throw Value.invalid }
                columns[12 + i] = position[i]
            }
            return .transform(columns)
        case .layer(let index) where [.getBoneIndex, .getBoneCount, .getBoneTransform,
                                       .setBoneTransform, .applyBonePhysicsImpulse].contains(method):
            guard index == slot.layer, let puppet = frame.layers[index]?.puppet else { throw Value.invalid }
            return try frame.bones.invoke(layer: index, puppet: puppet, method: method,
                                          args: args, frame: frame) { try layerMatrix(index) }
        case .layer(let index) where method == .getEffect && args.count == 1:
            guard let layer = frame.layers[index] else { throw Value.invalid }
            return try layer.effect(args[0], layer: index)
        case .layer(let index) where method == .getEffectCount && args.isEmpty:
            guard let layer = frame.layers[index] else { throw Value.invalid }
            return .number(Double(layer.effects.count))
        case .layer(let index) where method == .getParent && args.isEmpty:
            return frame.layers.reference(frame.layers[index]?.parent)
        case .layer(let index) where method == .getTransformMatrix && args.isEmpty:
            return try transformMatrix(index)
        case .layer(let index) where method == .getChildren && args.isEmpty:
            return frame.layers.children(of: index)
        case .layer(let index) where method == .getAnimation:
            if index == slot.layer, let timeline = slot.timeline {
                if args.isEmpty || args == [.text(slot.field)] { return .namespace(.propertyAnimation) }
                if let name = timeline.timelineName, args == [.text(name)] { return .namespace(.propertyAnimation) }
            }
            guard args.count == 1, case .text(let name) = args[0] else { return .undefined }
            return frame.animations.lookup(.init(layer: index, name: name))
        case .layerTimeline(let key) where args.isEmpty:
            return try frame.animations.update(key, method: method, frame: frame, at: markerTime ?? frame.time)
        case .layer(let index) where method == .getTextureAnimation && args.isEmpty && (index == slot.layer || slot.program.collectsLayers):
            return frame.layers[index]?.frameEnds.isEmpty == false ? .textureAnimation(index) : .undefined
        case .layer(let index) where args.isEmpty:
            guard let layer = frame.layers[index] else { throw Value.invalid }
            if layer.isParticle { return try frame.playback.particle(index, method: method, at: frame.time) }
            guard layer.soundVolume != nil else { throw Value.invalid }
            return try frame.playback.sound(index, silent: layer.startsSilent, method: method)
        case .textureAnimation(let index):
            return try frame.textures.update(index, method: method, args: args, frame: frame)
        case .namespace(.math) where method == .random && args.isEmpty: return .number(state.random())
        case .namespace(.math): return try Value.math(method, args)
        case .namespace(.weMath): return try Value.weMath(method, args)
        case .namespace(.weColor): return try Value.weColor(method, args)
        case .namespace(.weVector): return try Value.weVector(method, args)
        case .namespace(.vec3) where method == .fromSpherical: return try Value.fromSpherical(args)
        case .namespace(.user), .namespace(.changes):
            guard method == .hasOwnProperty, args.count == 1, case .text(let key) = args[0] else {
                throw Value.invalid
            }
            return .boolean((receiver == .namespace(.user) ? frame.properties : changes)[key] != nil)
        case .namespace(.engine):
            switch (method, args.count) {
            case (.isDesktopDevice, 0), (.isWallpaper, 0): return .boolean(true)
            case (.isScreensaver, 0), (.isMobileDevice, 0), (.isRunningInEditor, 0): return .boolean(false)
            case (.isPortrait, 0): return .boolean(frame.size.height > frame.size.width)
            case (.isLandscape, 0): return .boolean(frame.size.width >= frame.size.height)
            case (.registerAudioBuffers, 1):
                guard scopes.isEmpty, let resolution = try Int(exactly: args[0].scalar()),
                      [16, 32, 64].contains(resolution) else { throw Value.invalid }
                return .audio(resolution)
            default: throw Value.invalid
            }
        case .text(let string) where method == .includes && args.count == 1:
            guard case .text(let part) = args[0] else { throw Value.invalid }
            return .boolean(part.isEmpty || string.contains(part))
        case .text(let string) where method == .toLowerCase && args.isEmpty:
            return try Value.text(string.lowercased()).checked()
        case .text(let string) where method == .match && args.count == 1:
            guard case .text(let pattern) = args[0] else { throw Value.invalid }
            return try ScriptPlaylist.wrap(string, pattern: pattern, budget: frame.budget)
        case .arguments(let values) where method == .indexOf && args.count == 1:
            return .number(Double(values.firstIndex(of: args[0]) ?? -1))
        case .labels(let labels) where method == .indexOf && labels.isEmpty && args.count == 1:
            return .number(-1)
        case .labels(let labels) where method == .join && args.count == 1:
            let separator = try args[0].string()
            guard labels.reduce(0, { $0 + $1.utf8.count }) + max(0, labels.count - 1) * separator.utf8.count <= 4096
            else { throw SceneDrawingError.budget("SceneScript text") }
            return .text(labels.joined(separator: separator))
        case .text(let string) where [.indexOf, .lastIndexOf, .split].contains(method) && args.count == 1:
            guard case .text(let separator) = args[0] else { throw Value.invalid }
            if method == .split {
                guard string.utf16.count <= 4096 else { throw SceneDrawingError.budget("SceneScript text") }
                let pieces = separator.isEmpty
                    ? string.utf16.map { String(decoding: [$0], as: UTF16.self) }
                    : string.components(separatedBy: separator)
                guard pieces.count <= 64 else { throw SceneDrawingError.budget("SceneScript string array") }
                return .labels(pieces)
            }
            if separator.isEmpty { return .number(method == .indexOf ? 0 : Double(string.utf16.count)) }
            let options: NSString.CompareOptions = method == .indexOf ? .literal : [.literal, .backwards]
            let range = (string as NSString).range(of: separator, options: options)
            return .number(range.location == NSNotFound ? -1 : Double(range.location))
        case .text(let string) where method == .slice || method == .substring:
            return try Value.slice(string, args, allowNegative: method == .slice)
        case .text(let string) where method == .replace:
            return try Value.replace(string, args)
        case .text(let string) where method == .trim && args.isEmpty:
            return .text(string.trimmingCharacters(in: .whitespacesAndNewlines))
        case .text, .number, .boolean:
            guard method == .toString, args.isEmpty else { throw Value.invalid }
            return try .text(receiver.string())
        case .timestamp(let epoch, let local, let calendar) where args.isEmpty:
            switch method {
            case .getTimezoneOffset:
                let date = Date(timeIntervalSince1970: epoch / 1000)
                return .number(Double(-frame.clock.zone.secondsFromGMT(for: date)) / 60)
            case .getUTCHours, .getUTCMinutes, .getUTCSeconds, .getUTCMilliseconds:
                let ms = epoch - floor(epoch / 86_400_000) * 86_400_000
                switch method {
                case .getUTCHours: return .number(floor(ms / 3_600_000))
                case .getUTCMinutes: return .number(floor(ms / 60_000).truncatingRemainder(dividingBy: 60))
                case .getUTCSeconds: return .number(floor(ms / 1000).truncatingRemainder(dividingBy: 60))
                default: return .number(ms.truncatingRemainder(dividingBy: 1000))
                }
            case .getUTCDay, .getUTCDate, .getUTCMonth, .getUTCFullYear:
                var utc = Calendar(identifier: .gregorian)
                utc.timeZone = .gmt
                let date = Date(timeIntervalSince1970: epoch / 1000)
                switch method {
                case .getUTCDay: return .number(Double(utc.component(.weekday, from: date) - 1))
                case .getUTCDate: return .number(Double(utc.component(.day, from: date)))
                case .getUTCMonth: return .number(Double(utc.component(.month, from: date) - 1))
                default: return .number(Double(utc.component(.year, from: date)))
                }
            case .getDay: return .number(Double((calendar.weekday ?? 1) - 1))
            case .getDate: return .number(Double(calendar.day ?? 1))
            case .getMonth: return .number(Double((calendar.month ?? 1) - 1))
            case .getFullYear: return .number(Double(calendar.year ?? 0))
            case .getTime: return .number(epoch)
            case .getHours: return .number(Double(local / 3_600_000))
            case .getMinutes: return .number(Double(local / 60_000 % 60))
            case .getSeconds: return .number(Double(local / 1000 % 60))
            case .getMilliseconds: return .number(Double(local % 1000))
            default: throw Value.invalid
            }
        case .namespace(.date) where method == .now && args.isEmpty:
            return .number(floor(frame.clock.date.timeIntervalSince1970 * 1000))
        case .vector: return try receiver.vectorMethod(method, args)
        default: throw Value.invalid
        }
    }
}

private extension ScriptEvaluator {
    /// Resolve a column-major world matrix from the staged graph, before
    /// camera or parallax offsets. Never ask other scripts to run on demand.
    func transformMatrix(_ index: Int) throws -> Value {
        let world = try layerMatrix(index)
        return .transform((0..<16).map { world[$0 / 4][$0 % 4] })
    }

    func layerMatrix(_ index: Int) throws -> simd_double4x4 {
        var next: Int? = index
        var visited = Set<Int>()
        var world = matrix_identity_double4x4
        while let i = next {
            try frame.budget.step()
            guard visited.insert(i).inserted, let layer = frame.layers[i] else { throw Value.invalid }
            let origin = try member(.layer(i), "origin").expanded(3)
            let scale = try member(.layer(i), "scale").expanded(3)
            let angles = try member(.layer(i), "angles").expanded(3) * (.pi / 180)
            let x = simd_quatd(angle: angles.x, axis: SIMD3(1, 0, 0))
            let y = simd_quatd(angle: angles.y, axis: SIMD3(0, 1, 0))
            let z = simd_quatd(angle: angles.z, axis: SIMD3(0, 0, 1))
            var local = simd_double4x4(z * y * x) * simd_double4x4(diagonal: SIMD4(scale.x, scale.y, scale.z, 1))
            local.columns.3 = SIMD4(origin.x, origin.y, origin.z, 1)
            world = local * world
            next = layer.parent
        }
        for i in 0..<4 where !all(abs(world[i]) .<= 16_777_216) {
            throw SceneDrawingError.budget("layer transform")
        }
        return world
    }

    /// Run at most one callback per timer per accepted tick. Missed
    /// intervals advance the deadline without replaying unbounded work.
    func runTimers() throws {
        let due = state.timers.filter { $0.deadline <= frame.time }.sorted {
            $0.deadline == $1.deadline ? $0.id < $1.id : $0.deadline < $1.deadline
        }
        for timer in due {
            try frame.budget.step()
            guard let index = state.timers.firstIndex(where: { $0.id == timer.id }) else { continue }
            if let interval = timer.interval {
                let phase = (frame.time - timer.deadline).truncatingRemainder(dividingBy: interval)
                state.timers[index].deadline = frame.time + (interval - phase)
            } else {
                state.timers.remove(at: index)
            }
            scopes = timer.captured
            defer { scopes.removeAll(keepingCapacity: true) }
            _ = try executeFunction(timer.body)
            if let index = state.timers.firstIndex(where: { $0.id == timer.id }) {
                state.timers[index].captured = scopes
            }
        }
    }

    func invoke(_ name: String, _ args: [Value]) throws -> Value {
        if args.isEmpty, slot.program.helpers[name] == nil {
            guard case .timerHandle(let id) = try evaluate(.variable(name)) else { throw Value.invalid }
            state.timers.removeAll { $0.id == id }
            return .undefined
        }
        guard let helper = slot.program.helpers[name], helper.accepts(args.count),
              local(name) == nil, state.globals[name] == nil else { throw Value.invalid }
        if let reduction = slot.program.historyReductions[name], !args.isEmpty,
           let result = try reduction.evaluate(args, windows: state.historyWindows, budget: frame.budget) {
            return result
        }
        // Top-level helpers see their parameters and script globals only.
        // The caller's block locals never become visible to the callee.
        let caller = scopes
        var parameters = [String: ScriptVariable]()
        for (index, key) in helper.parameters.enumerated() {
            let input = args.indices.contains(index) ? args[index] : .undefined
            let value = input == .undefined ? helper.defaults[index] ?? .undefined : input
            parameters[key] = ScriptVariable(value: value, constant: false)
        }
        if let rest = helper.rest {
            let tail = Array(args.dropFirst(helper.parameters.count))
            for value in tail {
                switch value {
                case .number, .boolean, .text, .undefined, .vector, .samples, .labels: break
                default: throw Value.invalid
                }
            }
            parameters[rest] = ScriptVariable(value: .arguments(tail), constant: false)
        }
        scopes = []
        defer { scopes = caller }
        return try executeFunction(helper.function, parameters: parameters) ?? .undefined
    }


    func loop(_ name: String, functionScoped: Bool, start: Program.Expression, condition: Program.Expression, delta: Int,
              body: [Program.Statement]) throws -> Value? {
        let initial = try evaluate(start).scalar()
        guard abs(initial) <= 10_000_000, initial.rounded() == initial else { throw Value.invalid }
        for i in 0...128 {
            try frame.budget.step()
            let index = Value.number(initial + Double(delta * i))
            if functionScoped { try initializeVariable(name, to: index) }
            scopes.append([name: ScriptVariable(value: index, constant: true)])
            defer { scopes.removeLast() }
            guard try evaluate(condition).truthy else { return nil }
            guard i < 128 else { throw SceneDrawingError.budget("SceneScript loop iterations") }
            do {
                if let result = try execute(body) { return result }
            } catch Program.Control.exit { break }
            catch Program.Control.next { continue }
        }
        return nil
    }
}
