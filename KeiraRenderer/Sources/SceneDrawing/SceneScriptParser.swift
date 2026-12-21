// SPDX-License-Identifier: MIT

import Foundation

/// A closed property language. Call targets must be a built-in or a statically
/// resolved function in this document. Module names can only designate
/// built-in namespaces. No load, dynamic dispatch or host bridge occurs.
struct SceneScriptProgram {
    static let unsupportedArray = "mutable or numeric SceneScript arrays"
    enum Event: String {
        case initialize = "init", update, applyUserProperties, resizeScreen, animationEvent
        case cursorEnter, cursorMove, cursorLeave, cursorDown, cursorUp, cursorClick, mediaPropertiesChanged
        case mediaStatusChanged, mediaPlaybackChanged, mediaTimelineChanged, mediaThumbnailChanged
    }

    var usesCursorEvents: Bool {
        handlers[.cursorEnter] != nil || handlers[.cursorMove] != nil ||
            handlers[.cursorLeave] != nil || handlers[.cursorClick] != nil ||
            handlers[.cursorDown] != nil || handlers[.cursorUp] != nil
    }

    var usesMedia: Bool {
        handlers[.mediaPropertiesChanged] != nil || handlers[.mediaStatusChanged] != nil ||
            handlers[.mediaPlaybackChanged] != nil || handlers[.mediaTimelineChanged] != nil ||
            handlers[.mediaThumbnailChanged] != nil
    }

    /// A material is shared by every image using it. It has no owning layer,
    /// event source, mutable scene state or independently scheduled work.
    static func checkMaterial(_ source: String) throws {
        let forbidden: Set<String> = ["thisLayer", "thisScene", "thisObject", "shared", "localStorage",
                                      "input", "setTimeout", "setInterval", "animate"]
        guard try forbidden.isDisjoint(with: Parser.scan(source)) else {
            throw SceneDrawingError.unsupported("SceneScript material context")
        }
        let program = try Self(source)
        guard program.handlers.keys.allSatisfy({ [.initialize, .update, .applyUserProperties].contains($0) }) else {
            throw SceneDrawingError.unsupported("SceneScript material callback")
        }
    }

    // Collect var declarations once per function, including branches that
    // might never execute. Their initializers stay in the original blocks.
    struct Body {
        let statements: [Statement]
        var variables = Set<String>()
    }

    struct Handler {
        let parameters: [String]
        let function: Body
        var body: [Statement] { function.statements }
        var defaults = [Int: ScriptValue]()
        var rest: String?

        func accepts(_ count: Int) -> Bool {
            if count > parameters.count { return rest != nil }
            return (count..<parameters.count).allSatisfy { defaults[$0] != nil }
        }
    }

    enum Declaration { case function, block, constant }
    enum Control: Error { case exit, next }

    struct Clause {
        let label: ScriptValue?
        let body: [Statement]
    }

    enum Statement {
        case declare(String, Expression?, Declaration)
        case assign(String, field: String?, operation: String, Expression)
        case assignLayer(Expression, field: String, operation: String, Expression)
        case appendNumber(String, Expression)
        case writeNumber(String, index: String, operation: String, Expression)
        case editHistory(String, index: String, prepend: Expression?, limit: Expression?)
        case setUTCYear(String, Expression)
        case textureRate(Expression)
        case animate(Animation)
        case branch(Expression, [Statement], [Statement])
        case selection(Expression, [Clause])
        case lengthLoop(Expression, [Statement])
        case control(Control)
        case block([Statement])
        case reportingMissingLayer([Statement])
        case recoveringLayer([Statement], [Statement])
        case exportHelper(String)
        case callShared(String)
        case countedLoop(name: String, functionScoped: Bool, start: Expression, condition: Expression, delta: Int, body: [Statement])
        case forEach(Expression, namePrefix: String?, item: String, index: String?, body: Body)
        case invoke(Expression)
        case restartInitializer
        case result(Expression?)
    }

    struct Animation {
        enum Easing: String {
            case linear = "EASING_LINEAR", easeIn = "EASING_EASE_IN", easeOut = "EASING_EASE_OUT"
            case easeInOut = "EASING_EASE_IN_OUT"
        }

        let field: String
        let from: Expression?
        let to: Expression
        let duration: Expression
        let delay: Expression?
        let easing: Easing
    }

    indirect enum Expression {
        case literal(ScriptValue)
        case variable(String)
        case member(Expression, String)
        case index(Expression, Expression)
        case sum(Expression)
        case call(Expression?, Method, [Expression])
        case helper(String, [Expression])
        case timer(repeats: Bool, delay: Expression?, body: Body)
        case unary(String, Expression)
        case binary(String, Expression, Expression)
        case conditional(Expression, Expression, Expression)
        case store(String, field: String?, Expression)
    }

    enum Method: String {
        case includes, toLowerCase, match, RegExp, getInitialLayerConfig
        case parseInt
        case getLayerIndex, createLayer, sortLayer, registerAsset, destroyLayer, openUserShortcut
        case split, indexOf, lastIndexOf, pop, shift, String, Array, isNaN
        case getEffect, getEffectCount
        case getBoneCount, getBoneIndex, getBoneTransform, setBoneTransform, translation, applyBonePhysicsImpulse
        case getParent, getChildren, getLayer, getLayerByID, getLayerCount, enumerateLayers
        case getTextureAnimation, getAnimation, setFrame, getFrame, isPlaying, play, pause, stop, join
        case Vec2, Vec3, Vec4, isArray
        case rgb2hsv, hsv2rgb, normalizeColor, expandColor
        case angleVector2, vectorAngle2
        case sin, cos, tan, asin, acos, atan, atan2, abs, floor, ceil, round, sqrt, exp, log, pow, min, max, sign
        case isDesktopDevice, isMobileDevice, isWallpaper, isScreensaver, isPortrait, isLandscape, isRunningInEditor
        case registerAudioBuffers, hasOwnProperty, now
        case Date, getTime, getHours, getMinutes, getSeconds, getMilliseconds
        case getDay, getDate, getMonth, getFullYear, slice, substring, replace
        case getUTCHours, getUTCMinutes, getUTCSeconds, getUTCMilliseconds
        case getUTCDay, getUTCDate, getUTCMonth, getUTCFullYear, getTimezoneOffset
        case random, trunc, hypot, log2, log10, cbrt
        case copy, add, subtract, multiply, divide, mix, dot, length, lengthSqr, normalize, negate, clamp, distance
        case distanceSqr, reflect, refract, project, angle, angleBetween, perpendicular, rotate, cross
        case mod, fract, step, smoothStep, isFinite, equals, toString, fromSpherical, toSpherical
        case get, set, trim, getTransformMatrix
    }

    var usesSpectrum: Bool {
        globals.contains {
            if case .declare(_, .call(.variable("engine")?, .registerAudioBuffers, _)?, _) = $0 { return true }
            return false
        }
    }

    let controls: [String: ScriptValue]
    let globalScope: Body
    var globals: [Statement] { globalScope.statements }
    let handlers: [Event: Handler]
    let helpers: [String: Handler]
    let sharedReads: Set<String>
    let referencesLayers: Bool
    let controlsTexture: Bool
    let historyReductions: [String: ScriptHistoryReduction]
    let usesHistory: Bool
    let controlsBones: Bool
    let textLayer: ScriptTextPlan?
    let particleAsset: String?
    let layerCreation: ScriptLayerPlan?
    let layerCopies: ScriptLayerCopies?
    let collectsLayers: Bool
    let controlsCollection: Bool

    /// Find potentially mutable tracks before hidden layers are culled.
    /// The same bounded scanner used for parsing skips strings and comments.
    /// Dynamic aliases can refer to any layer in the selected graph.
    static func layerAssignments(in source: String, onLocal: ((String) -> Void)? = nil,
                                 onPlayback: () -> Void = {}, onEffect: (Bool) -> Void = { _ in },
                                 onNamed: ((String, String) -> Bool)? = nil) throws -> Set<String> {
        let tokens = try Parser.scan(source)
        guard tokens.contains("thisScene") || tokens.contains("thisLayer") else { return [] }
        let aliases = onNamed == nil ? [:] : namedAliases(tokens)
        var fields = Set<String>()
        for i in tokens.indices where tokens[i] == "." && i > 0 && i + 2 < tokens.count {
            if tokens[i + 2] == "(", tokens[i + 1] == "getEffect" || tokens[i + 1] == "getEffectCount" {
                onEffect(tokens[i + 1] == "getEffect")
            }
            if ["play", "pause", "stop", "isPlaying"].contains(tokens[i + 1]), tokens[i + 2] == "(" {
                onPlayback()
            }
            guard tokens[i - 1] != "shared", tokens[i - 1] != "thisObject",
                  ["=", "+=", "-=", "*=", "/=", "%=", "++", "--"].contains(tokens[i + 2]) else { continue }
            let field = tokens[i + 1] == "opacity" ? "alpha" : tokens[i + 1]
            // A direct effect switch does not change the layer's own visibility.
            if i >= 4, tokens[i - 4] == "getEffect", tokens[i - 3] == "(", tokens[i - 1] == ")" { continue }
            if let name = aliases[tokens[i - 1]], onNamed?(name, field) == true { continue }
            if tokens[i - 1] == "thisLayer", let onLocal { onLocal(field) }
            else { fields.insert(field) }
        }
        return fields
    }

    /// A single named target must not make every dormant layer renderable.
    /// Require a unique top-level declaration, one literal initializer or
    /// assignment, and only member uses. Any shadowing, reassignment or
    /// other use keeps the conservative scene-wide write registration.
    private static func namedAliases(_ tokens: [String]) -> [String: String] {
        var declared = Set<String>(), ambiguous = Set<String>()
        var targets = [String: String]()
        var depth = 0
        for i in tokens.indices {
            let name = tokens[i]
            if name == "{" { depth += 1 }
            if name == "}" { depth -= 1 }
            guard i > 0, i + 1 < tokens.count, name.utf8.first.map(Parser.letter) == true else { continue }
            if depth == 0, ["var", "let", "const"].contains(tokens[i - 1]) {
                if !declared.insert(name).inserted { ambiguous.insert(name) }
                if tokens[i + 1] == ";" { continue }
            }
            if tokens[i + 1] == "." { continue }
            if i + 8 < tokens.count, tokens[(i + 1)...].starts(with: ["=", "thisScene", ".", "getLayer", "("]),
               tokens[i + 7] == ")", tokens[i + 8] == ";", targets[name] == nil {
                let literal = tokens[i + 6]
                if (literal.first == "'" || literal.first == "\""), !literal.contains("\\") {
                    targets[name] = String(literal.dropFirst().dropLast())
                    continue
                }
            }
            ambiguous.insert(name)
        }
        return targets.filter { declared.contains($0.key) && !ambiguous.contains($0.key) }
    }

    init(_ source: String) throws {
        var parser = try Parser(source)
        (globalScope, handlers) = try parser.parse()
        collectsLayers = parser.collectsLayers
        controlsCollection = parser.collectsLayers && parser.indexesLayers
        textLayer = parser.textLayer
        particleAsset = try ScriptParticlePool.registeredAsset(globalScope.statements)
        if textLayer != nil || particleAsset != nil {
            guard parser.graphOperations == 2, textLayer == nil || particleAsset == nil else {
                throw SceneDrawingError.unsupported("dynamic SceneScript layers")
            }
        }
        let unplanned = textLayer == nil && particleAsset == nil ? parser.graphOperations : 0
        layerCopies = try ScriptLayerCopies.validate(handlers[.initialize], operations: unplanned)
        let operations = layerCopies == nil ? unplanned : 0
        layerCreation = try ScriptLayerPlan.validate(handlers[.initialize], globals: globalScope.statements,
                                                    operations: operations)
        controls = parser.controls
        helpers = parser.helpers
        sharedReads = parser.sharedReads
        referencesLayers = parser.referencesLayers
        controlsTexture = parser.controlsTexture
        usesHistory = !parser.historyNames.isEmpty
        historyReductions = usesHistory ? helpers.compactMapValues(ScriptHistoryReduction.init) : [:]
        controlsBones = parser.controlsBones
    }
}

private struct Parser {
    typealias Program = SceneScriptProgram
    typealias Expression = Program.Expression
    typealias Statement = Program.Statement

    private(set) var controls = [String: ScriptValue]()
    private(set) var helpers = [String: Program.Handler]()
    private(set) var sharedReads = Set<String>()
    private(set) var referencesLayers = false
    private(set) var controlsTexture = false
    private(set) var controlsBones = false
    private(set) var textLayer: ScriptTextPlan?
    private(set) var graphOperations = 0
    private(set) var collectsLayers = false
    private(set) var indexesLayers = false
    private var exportedBindings = Set<String>()
    private(set) var containsGenerator = false
    private(set) var historyNames = Set<String>()
    private var fixedAngles: ScriptFixedAngles?
    private var currentFunction = ""
    private var layerWrites = Set<String>()
    private var variables = Set<String>()
    private var timerDepth = 0
    private var restartsInitializer = false
    private var timerHandles = Set<String>()
    private var dependencies = [String: Set<String>]()
    private var argumentCounts = [String: Set<Int>]()
    private var loopCounters = [String]()
    private var lengthLoops = 0
    private var selections = 0
    private let tokens: [String]
    private var index = 0
    private var expressionNodes = 0
    private static let syntax = SceneDrawingError.unsupported("this SceneScript syntax")
    private static let precedence = [
        "||": 1, "&&": 2, "|": 3, "^": 4, "&": 5,
        "==": 6, "!=": 6, "===": 6, "!==": 6, "<": 7, ">": 7, "<=": 7, ">=": 7, "instanceof": 7,
        "+": 8, "-": 8, "*": 9, "/": 9, "%": 9
    ]

    /// Linear byte scanner. UTF-8 comments and quoted data are opaque, while
    /// keywords and operators are ASCII. Never treat quoted text as source.
    init(_ source: String) throws {
        guard source.utf8.count <= 16_384 else { throw SceneDrawingError.budget("SceneScript source") }
        tokens = try Self.scan(source)
        for i in tokens.indices where tokens[i] == "thisScene" && i + 4 < tokens.count {
            if tokens[i + 1] == ".", tokens[i + 2] == "createLayer", tokens[i + 3] == "(" {
                // Standalone calls cannot supply an independently scoped
                // handle. Reject those at the same point as before.
                guard i >= 3, tokens[i - 1] == "=",
                      ["const", "let"].contains(tokens[i - 3]) || tokens[i + 4] == "{" else {
                    throw SceneDrawingError.unsupported("dynamic SceneScript layers")
                }
                containsGenerator = true
            }
        }
    }

    /// A declaration scan has no parser or evaluator. It may end at the
    /// token budget, but only complete declarations can contribute data.
    fileprivate static func scan(_ source: String, declarationsOnly: Bool = false) throws -> [String] {
        let bytes = Array(source.utf8.prefix(16_384))
        var i = 0
        var result = [String]()
        var audioBuffers = false
        func peek(_ offset: Int = 0) -> UInt8 { i + offset < bytes.count ? bytes[i + offset] : 0 }
        func digit(_ b: UInt8) -> Bool { (48...57).contains(b) }
        while i < bytes.count {
            if declarationsOnly && result.count == 2048 { break }
            let start = i
            let b = peek()
            if b == 32 || (9...13).contains(b) {
                i += 1
                continue
            }
            if b == 47 && peek(1) == 47 {
                i += 2
                while i < bytes.count && peek() != 10 && peek() != 13 { i += 1 }
                continue
            }
            if b == 47 && peek(1) == 42 {
                i += 2
                while i < bytes.count && !(peek() == 42 && peek(1) == 47) { i += 1 }
                guard i < bytes.count else { throw Self.syntax }
                i += 2
                continue
            }
            if Self.letter(b) {
                repeat { i += 1 } while Self.letter(peek()) || digit(peek())
            } else if b == 91, audioBuffers, result.last == "=", result.count >= 3,
                      ["let", "var", "const"].contains(result[result.count - 3]),
                      let end = try ScriptHistoryLiteral.end(in: bytes, at: i) {
                // Homogeneous numeric tables are data tokens. They cannot
                // contain code, references, expressions or further nesting.
                i = end
            } else if digit(b) || b == 46 && digit(peek(1)) {
                while digit(peek()) { i += 1 }
                if peek() == 46 {
                    i += 1
                    while digit(peek()) { i += 1 }
                }
                if peek() == 101 || peek() == 69 {
                    i += 1
                    if peek() == 43 || peek() == 45 { i += 1 }
                    guard digit(peek()) else { throw Self.syntax }
                    while digit(peek()) { i += 1 }
                }
            } else if b == 34 || b == 39 {
                i += 1
                while i < bytes.count && peek() != b {
                    guard peek() >= 32 else { throw Self.syntax }
                    if peek() == 92 {
                        i += 1
                        guard [34, 39, 47, 48, 92, 110, 114, 116].contains(peek()),
                              peek() != 48 || !digit(peek(1)) else { throw Self.syntax }
                    }
                    i += 1
                }
                guard i < bytes.count else { throw Self.syntax }
                i += 1
            } else {
                if b == 47 && result.suffix(2).elementsEqual(["match", "("]) {
                    i += 1
                    while i < bytes.count && peek() != 47 && i - start <= 32 { i += 1 }
                    guard peek() == 47, peek(1) == 103 else { throw Self.syntax }
                    let pattern = String(decoding: bytes[(start + 1)..<i], as: UTF8.self)
                    guard ScriptPlaylist.wrapWidth(pattern) != nil, result.count < 2048 else { throw Self.syntax }
                    result.append("'" + pattern.replacingOccurrences(of: "\\", with: "\\\\") + "'")
                    i += 2
                    continue
                }
                if b == 96 && result.suffix(3).elementsEqual([".", "log", "("]) {
                    // Only the numeric interpolation in a diagnostic is evaluated.
                    i += 1
                    while i < bytes.count && peek() != 96 && i - start <= 256 { i += 1 }
                    guard peek() == 96, result.count <= 2042 else { throw Self.syntax }
                    let template = String(decoding: bytes[(start + 1)..<i], as: UTF8.self)
                    guard let match = template.wholeMatch(of: #/[^$]*\$\{Math\.abs\(([a-zA-Z_]\w*)\)\}[^$]*/#) else { throw Self.syntax }
                    result += ["Math", ".", "abs", "(", String(match.1), ")"]
                    i += 1
                    continue
                }
                guard "{}()[];.,?:+-*/%!=<>&|^".utf8.contains(b) else { throw Self.syntax }
                i += 1
                if peek() == 61 && "+-*/%!=<>".utf8.contains(b) {
                    i += 1
                    if (b == 61 || b == 33) && peek() == 61 { i += 1 }
                } else if b == peek() && "&|+-".utf8.contains(b) { i += 1 }
                else if b == 61 && peek() == 62 { i += 1 }
            }
            guard i - start <= 256, result.count < 2048 else {
                throw SceneDrawingError.budget("SceneScript tokens")
            }
            // A declaration beginning with a numeric or nested list
            // cannot be an immutable label array. Reject at this token,
            // before allocating or parsing the rest of an unsupported
            // audio history. Comments and string contents are opaque.
            let n = result.count
            if !declarationsOnly, n >= 4, result[n - 1] == "[", result[n - 2] == "=",
               ["var", "let", "const"].contains(result[n - 4]),
               result[n - 3].utf8.first.map(Self.letter) == true, digit(b) || b == 91 {
                throw SceneDrawingError.unsupported(Program.unsupportedArray)
            }
            let token = String(decoding: bytes[start..<i], as: UTF8.self)
            if token == "registerAudioBuffers", result.suffix(2).elementsEqual(["engine", "."]) {
                audioBuffers = true
            }
            result.append(token)
        }
        return result
    }

    fileprivate static func letter(_ b: UInt8) -> Bool {
        (65...90).contains(b) || (97...122).contains(b) || b == 95 || b == 36
    }

    private var token: String { index < tokens.count ? tokens[index] : "" }

    @discardableResult private mutating func take(_ expected: String) -> Bool {
        guard token == expected else { return false }
        index += 1
        return true
    }

    private mutating func require(_ expected: String) throws {
        guard take(expected) else { throw Self.syntax }
    }

    private mutating func identifier() throws -> String {
        guard let first = token.utf8.first, Self.letter(first) else { throw Self.syntax }
        defer { index += 1 }
        return token
    }

    mutating func parse() throws -> (Program.Body, [Program.Event: Program.Handler]) {
        var globals = [Statement]()
        var handlers = [Program.Event: Program.Handler]()
        var exportedHelpers = Set<String>()
        if take("'use strict'") || take("\"use strict\"") { take(";") }
        while !token.isEmpty {
            if take(";") { continue }
            if take("import") {
                try require("*")
                try require("as")
                let name = try identifier()
                try require("from")
                let namespace: ScriptValue.Namespace
                switch try quoted() {
                case "WEMath": namespace = .weMath
                case "WEColor": namespace = .weColor
                case "WEVector": namespace = .weVector
                default: throw Self.syntax
                }
                take(";")
                globals.append(.declare(name, .literal(.namespace(namespace)), .constant))
                continue
            }
            if isDeclaration {
                globals.append(contentsOf: try declarations())
                continue
            }
            let exported = take("export")
            if exported && isDeclaration && tokens.indices.contains(index + 1) && tokens[index + 1] != "scriptProperties" {
                globals.append(contentsOf: try declarations())
                continue
            }
            if exported && isDeclaration {
                try controlDeclaration()
                continue
            }
            try require("function")
            let name = try identifier()
            try require("(")
            var parameters = [String]()
            var defaults = [Int: ScriptValue]()
            var rest: String?
            if !take(")") {
                repeat {
                    let variadic = take(".")
                    if variadic {
                        try require(".")
                        try require(".")
                    }
                    let parameter = try identifier()
                    guard parameters.count < 8, !parameters.contains(parameter) else { throw Self.syntax }
                    if variadic {
                        guard token == ")" else { throw Self.syntax }
                        rest = parameter
                        break
                    }
                    if take("=") { defaults[parameters.count] = try literal(expression()) }
                    parameters.append(parameter)
                } while take(",")
                try require(")")
            }
            guard token == "{" else { throw Self.syntax }
            if containsGenerator && exported && name == "update" {
                fixedAngles = ScriptFixedAngles(globals: globals, tokens: tokens)
            }
            currentFunction = name
            var handler = try Program.Handler(parameters: parameters, function: functionBody(0), defaults: defaults, rest: rest)
            // An omitted exclusion index lets this pass update every row.
            if !historyNames.isEmpty, !exported, parameters.count == 1, defaults.isEmpty, rest == nil,
               handler.body.count == 1, case .countedLoop(let i, _, _, _, _, let loop) = handler.body[0],
               loop.count == 1, case .branch(let test, _, _) = loop[0],
               case .binary("!=", .variable(i), .variable(parameters[0])) = test {
                handler.defaults[0] = .undefined
            }
            currentFunction = ""
            fixedAngles = nil
            if exported, let event = Program.Event(rawValue: name) {
                guard handlers[event] == nil, parameters.count <= (event == .animationEvent ? 2 : 1),
                      rest == nil, defaults.isEmpty else { throw Self.syntax }
                if event == .mediaThumbnailChanged || (event == .mediaPropertiesChanged && Self.playsTimeline(handler.body)) {
                    guard let argument = parameters.first, !handler.body.isEmpty,
                          Self.mediaAnimation(handler.body, argument: argument, thumbnail: event == .mediaThumbnailChanged)
                    else { throw Self.syntax }
                } else if event == .mediaStatusChanged || event == .mediaPlaybackChanged ||
                            event == .mediaTimelineChanged || event == .mediaPropertiesChanged {
                    guard let argument = parameters.first, !handler.body.isEmpty,
                          Self.directMedia(handler.body, event: event, argument: argument) ||
                            (collectsLayers && ScriptPlaylist.acceptsMedia(handler.body, argument: argument)) ||
                            (event == .mediaPlaybackChanged && Self.playsTimeline(handler.body) &&
                             Self.mediaAnimation(handler.body, argument: argument, thumbnail: false))
                    else { throw Self.syntax }
                }
                handlers[event] = handler
            } else {
                // A formatting helper can carry an export marker. Accept
                // only local calls and never reinterpret host callbacks.
                if exported {
                    guard !name.hasPrefix("media"), !name.hasPrefix("cursor"),
                          !name.hasPrefix("key") else { throw Self.syntax }
                    exportedHelpers.insert(name)
                }
                guard Program.Event(rawValue: name) == nil, helpers[name] == nil,
                      !["eval", "Function", "engine", "Math", "input", "thisLayer", "thisObject"].contains(name)
                else { throw Self.syntax }
                guard helpers.count < 32 else { throw SceneDrawingError.budget("SceneScript helpers") }
                helpers[name] = handler
            }
        }
        // A creator can comment out the last handler and leave only the
        // editor's asset identifier. There is no global code to execute.
        if tokens.isEmpty { return (.init(statements: []), [:]) }
        if handlers.isEmpty, helpers.isEmpty, globals.count == 1,
           case .declare("__workshopId", .literal(.text)?, _) = globals[0] {
            return (.init(statements: []), [:])
        }
        guard !handlers.isEmpty, exportedHelpers.isSubset(of: Set(argumentCounts.keys).union(exportedBindings)),
              exportedBindings.allSatisfy({ helpers[$0]?.parameters.isEmpty == true }) else { throw Self.syntax }
        if collectsLayers, handlers[.mediaPropertiesChanged] != nil {
            for name in argumentCounts.keys where argumentCounts[name]?.contains(0) == true {
                if var helper = helpers[name], helper.parameters.count == 1,
                   case .branch(.binary("!=", .variable(let key), .literal(.undefined)), _, _)? = helper.body.first,
                   key == helper.parameters[0] {
                    helper.defaults[0] = .undefined
                    helpers[name] = helper
                }
            }
        }
        if restartsInitializer {
            // Only allow an asynchronous restart of a parameterless timer
            // setup. It cannot call another handler or itself synchronously.
            guard let setup = handlers[.initialize], setup.parameters.isEmpty, setup.body.count == 1,
                  case .invoke(.timer(false, .literal(.number(let delay))?, _)) = setup.body[0],
                  delay > 0 else { throw Self.syntax }
        }
        if handlers[.mediaPlaybackChanged] != nil || handlers[.mediaStatusChanged] != nil ||
            handlers[.mediaTimelineChanged] != nil {
            // Only the visibility controller's guarded fade initialization
            // may write an additional alpha on the same layer.
            if layerWrites.count > 1 {
                guard layerWrites == ["visible", "alpha"],
                      let setup = handlers[.initialize]?.body, setup.count == 1,
                      case .branch(_, let yes, let no) = setup[0], no.isEmpty, yes.count == 1,
                      case .assign("thisLayer", "alpha", "=", .literal(.number)) = yes[0] else { throw Self.syntax }
            }
        }
        try validateCalls()
        return (.init(statements: globals, variables: variables), handlers)
    }

    private static func playsTimeline(_ body: [Statement]) -> Bool {
        body.contains {
            switch $0 {
            case .invoke(.call(.call(.variable("thisObject"), .getAnimation, let options), .play, let args)):
                return options.isEmpty && args.isEmpty
            case .branch(_, let yes, let no): return playsTimeline(yes) || playsTimeline(no)
            default: return false
            }
        }
    }

    // Media handlers can restart their own track, set same-layer visibility
    // and share color vectors. No arbitrary event fields or callable handles
    // other than the interpreter’s own animations and timers are exposed.
    private static func mediaAnimation(_ body: [Statement], argument: String, thumbnail: Bool) -> Bool {
        func allowed(_ value: Expression) -> Bool {
            switch value {
            case .literal(.number), .literal(.boolean), .literal(.undefined), .variable: return true
            case .member(.variable("thisLayer"), "visible"), .member(.variable("shared"), _): return true
            case .member(.variable("scriptProperties"), _): return true
            case .index(.variable(argument), .variable): return thumbnail
            case .member(.variable(argument), let key):
                return thumbnail ? SceneMediaState.thumbnailFields.contains(key) : key == "state"
            case .binary(let op, let left, let right):
                return ["==", "===", "!=", "!==", "&&", "||"].contains(op) && allowed(left) && allowed(right)
            case .unary("!", let value): return allowed(value)
            case .call(.variable("thisObject"), .getAnimation, let args): return args.isEmpty
            case .timer(false, .literal(.number)?, let callback):
                return mediaAnimation(callback.statements, argument: argument, thumbnail: thumbnail)
            default: return false
            }
        }
        return body.allSatisfy {
            switch $0 {
            case .assign(let name, let target, "=", let value):
                return (target == nil || name == "shared" ||
                        (["thisLayer", "thisObject"].contains(name) && (target == "alpha" || target == "visible"))) &&
                    allowed(value)
            case .declare(_, let value?, _): return allowed(value)
            case .invoke(.call(let target?, let method, let args)):
                return args.isEmpty && (method == .play || method == .stop || method == .pause) && allowed(target)
            case .invoke(.helper(_, let args)): return args.isEmpty
            case .result(nil): return true
            case .branch(let test, let yes, let no):
                return allowed(test) && mediaAnimation(yes, argument: argument, thumbnail: thumbnail) &&
                    mediaAnimation(no, argument: argument, thumbnail: thumbnail)
            default: return false
            }
        }
    }

    // Keep unsupported callbacks on the saved-value path. These handlers
    // can cache a scalar, compare playback flags, or set layer visibility.
    private static func directMedia(_ body: [Statement], event: Program.Event, argument: String) -> Bool {
        func accepts(_ expression: Expression) -> Bool {
            switch expression {
            case .literal(.boolean), .literal(.number), .literal(.undefined): return true
            case .variable(let name): return name != argument
            case .member(.variable(argument), let key):
                switch event {
                case .mediaStatusChanged: return key == "enabled"
                case .mediaPlaybackChanged: return key == "state" || key == "duration" || key == "position"
                case .mediaTimelineChanged: return key == "duration" || key == "position"
                case .mediaPropertiesChanged: return SceneMediaState.emptyProperties[key] != nil || key == "duration"
                default: return false
                }
            case .member(.variable("scriptProperties"), _): return true
            case .call(.variable("Date"), .now, let args): return args.isEmpty
            case .call(.variable("Math"), let method, let args):
                return (method == .min || method == .max) && !args.isEmpty && args.allSatisfy(accepts)
            case .unary("!", let value): return accepts(value)
            case .binary(_, let lhs, let rhs): return accepts(lhs) && accepts(rhs)
            default: return false
            }
        }
        return body.allSatisfy { statement in
            switch statement {
            case .assign(let name, let field, "=", let value):
                if let field {
                    guard name == "thisLayer" || name == "thisObject",
                          field == (event == .mediaPropertiesChanged ? "text" : "visible") else { return false }
                }
                return accepts(value)
            case .selection(let key, let clauses):
                return accepts(key) && clauses.allSatisfy { directMedia($0.body, event: event, argument: argument) }
            case .control(.exit): return true
            case .invoke(.helper(_, let args)): return args.isEmpty
            case .branch(let test, let yes, let no):
                return accepts(test) && directMedia(yes, event: event, argument: argument) &&
                    directMedia(no, event: event, argument: argument)
            default: return false
            }
        }
    }

    private var isDeclaration: Bool { token == "let" || token == "var" || token == "const" }

    private mutating func declarations() throws -> [Statement] {
        let kind: Program.Declaration = token == "var" ? .function : token == "const" ? .constant : .block
        index += 1
        var result = [Statement]()
        repeat {
            let name = try identifier()
            let value: Expression?
            if take("=") {
                if tokens[index...].starts(with: ["new", "Array", "("]),
                   index + 4 < tokens.count, let count = Int(tokens[index + 3]), tokens[index + 4] == ")" {
                    value = try labelTable(name, count: count)
                } else {
                    value = try expression()
                }
            } else { value = nil }
            guard kind != .constant || value != nil else { throw Self.syntax }
            if case .literal(.history)? = value { historyNames.insert(name) }
            if kind == .function { variables.insert(name) }
            if case .timer? = value { timerHandles.insert(name) }
            result.append(.declare(name, value, kind))
        } while take(",")
        take(";")
        return result
    }

    private mutating func functionBody(_ depth: Int) throws -> Program.Body {
        let parent = variables
        let control = (loopCounters, lengthLoops, selections)
        variables = []
        (loopCounters, lengthLoops, selections) = ([], 0, 0)
        defer {
            variables = parent
            (loopCounters, lengthLoops, selections) = control
        }
        let statements = try block(depth)
        return .init(statements: statements, variables: variables)
    }

    private mutating func block(_ depth: Int) throws -> [Statement] {
        guard depth <= 12 else { throw SceneDrawingError.budget("SceneScript branches") }
        guard take("{") else {
            if isDeclaration { return try declarations() }
            return [try statement(depth)]
        }
        var statements = [Statement]()
        while !take("}") {
            if take(";") { continue }
            if isDeclaration { statements.append(contentsOf: try declarations()) }
            else { statements.append(try statement(depth)) }
        }
        return historyNames.isEmpty ? statements : ScriptHistoryReduction.combineWindows(statements)
    }

    private mutating func statement(_ depth: Int) throws -> Statement {
        if token == "{" { return try .block(block(depth + 1)) }
        if take("try") {
            // A diagnostic handler may report a missing layer. Its arguments
            // must be inert, and no script data is logged outside the scene.
            guard token == "{" else { throw Self.syntax }
            let body = try block(depth + 1)
            try require("catch")
            try require("(")
            let error = try identifier()
            try require(")")
            try require("{")
            if token != "console" {
                let flag = try identifier()
                try require("=")
                try require("true")
                take(";")
                try require("return")
                take(";")
                try require("}")
                return .recoveringLayer(body, [.assign(flag, field: nil, operation: "=", .literal(.boolean(true))), .result(nil)])
            }
            try require("console")
            try require(".")
            try require("error")
            try require("(")
            expressionNodes = 0
            let values = try arguments(1)
            guard !values.isEmpty, values.allSatisfy({ value in
                if case .literal(.text) = value { return true }
                if case .variable(let name) = value { return name == error }
                return false
            }) else { throw Self.syntax }
            take(";")
            try require("}")
            return .reportingMissingLayer(body)
        }
        if take("for") { return try countedLoop(depth) }
        if take("switch") { return try selection(depth + 1) }
        if take("while") {
            try require("(")
            var condition = try expression()
            switch condition {
            case .binary(let op, .member(_, "length"), _) where op == "<" || op == "<=": break
            case .binary("==", .variable, .variable): break
            case .binary("&&", .binary(">", .member(.variable(let queue), "length"), .literal(.number(0))),
                         .binary("<=", .index(.variable(let source), .literal(.number(0))), _)) where source == queue: break
            case .variable(let name) where take("--"):
                condition = .unary("--", .variable(name))
            default: throw Self.syntax
            }
            try require(")")
            lengthLoops += 1
            defer { lengthLoops -= 1 }
            return try .lengthLoop(condition, block(depth + 1))
        }
        if token == "break" || token == "continue" {
            let exit = token == "break"
            guard !loopCounters.isEmpty || lengthLoops > 0 || (exit && selections > 0) else { throw Self.syntax }
            index += 1
            guard take(";") || token == "}" || token == "case" || token == "default" else { throw Self.syntax }
            return .control(exit ? .exit : .next)
        }
        if take("if") {
            try require("(")
            let condition = try expression()
            try require(")")
            let yes = try block(depth + 1)
            let no = try take("else") ? block(depth + 1) : []
            return .branch(condition, yes, no)
        }
        if take("return") {
            let value = try token == ";" || token == "}" ? nil : expression()
            take(";")
            return .result(value)
        }
        let start = index
        if token == "(" {
            let value = try expression()
            guard case .conditional = value else { throw Self.syntax }
            take(";")
            return .invoke(value)
        }
        if take("++") || take("--") {
            let operation = tokens[start]
            let name = try identifier()
            take(";")
            return .assign(name, field: nil, operation: operation, .literal(.number(1)))
        }
        let name = try identifier()
        if name == "thisLayer" || name == "thisScene" { referencesLayers = true }
        if token == "[", let end = tokens[index...].firstIndex(of: "]"),
           end + 2 < tokens.count, tokens[end + 1] == ".", ["play", "pause", "stop", "volume"].contains(tokens[end + 2]) {
            try require("[")
            let key = try expression()
            try require("]")
            try require(".")
            let target = try identifier()
            let layer = Expression.index(.variable(name), key)
            if target == "volume" {
                try require("=")
                let rhs = try expression()
                take(";")
                return .assignLayer(layer, field: target, operation: "=", rhs)
            }
            guard let method = Program.Method(rawValue: target) else { throw Self.syntax }
            try require("(")
            try require(")")
            take(";")
            return .invoke(.call(layer, method, []))
        }
        if historyNames.contains(name), token == "[", index + 5 < tokens.count,
           tokens[index + 2] == "]", tokens[index + 3] == ".", tokens[index + 5] == "(",
           ["unshift", "pop"].contains(tokens[index + 4]) {
            index += 1
            let row: String
            if let n = Int(token), (0..<64).contains(n) {
                row = token
                index += 1
            } else {
                row = try identifier()
            }
            let prepend = tokens[index + 2] == "unshift"
            index += 4
            let item = try prepend ? expression() : nil
            try require(")")
            take(";")
            return .editHistory(name, index: row, prepend: item, limit: nil)
        }
        if token == "[", index + 3 < tokens.count, tokens[index + 2] == "]",
           ["=", "+=", "-=", "*=", "/=", "%=", "++", "--"].contains(tokens[index + 3]) {
            // Restrict writes to a counter owned by an enclosing bounded
            // loop. The evaluator also checks the array's current length.
            let counter = tokens[index + 1], operation = tokens[index + 3]
            let historyIndex = historyNames.contains(name) &&
                (counter.utf8.first.map(Self.letter) == true || (0..<64).contains(Int(counter) ?? -1))
            guard loopCounters.contains(counter) || historyIndex, operation.hasSuffix("=") else {
                throw SceneDrawingError.unsupported(Program.unsupportedArray)
            }
            index += 4
            let rhs = try expression()
            take(";")
            return .writeNumber(name, index: counter, operation: operation, rhs)
        }
        if take("(") {
            if name == "init", currentFunction == "init", timerDepth > 0 {
                try require(")")
                take(";")
                restartsInitializer = true
                return .restartInitializer
            }
            expressionNodes = 0
            let invocation = try helperCall(name, depth: 1)
            if token == "?" {
                index = start
                let value = try expression()
                guard case .conditional = value else { throw Self.syntax }
                take(";")
                return .invoke(value)
            }
            take(";")
            return .invoke(invocation)
        }
        let field = try take(".") ? identifier() : nil
        if name == "shared", let field {
            if take("(") {
                try require(")")
                take(";")
                return .callShared(field)
            }
            if tokens[index...].starts(with: ["=", field, ";"]),
               tokens.indices.contains(where: { tokens[$0...].starts(with: ["function", field, "(", ")"]) }) {
                exportedBindings.insert(field)
                index += 3
                return .exportHelper(field)
            }
        }
        if name == "Math", let field, field == "min" || field == "max", take("(") {
            expressionNodes = 0
            let args = try arguments(1)
            guard !args.isEmpty else { throw Self.syntax }
            take(";")
            return .invoke(.call(.variable(name), field == "min" ? .min : .max, args))
        }
        if name == "localStorage", field == "set", take("(") {
            expressionNodes = 0
            let args = try arguments(1)
            guard args.count == 2 else { throw Self.syntax }
            take(";")
            return .invoke(.call(.variable(name), .set, args))
        }
        if field == "setUTCFullYear", take("(") {
            let year = try expression()
            try require(")")
            take(";")
            return .setUTCYear(name, year)
        }
        if name == "console", field == "log", take("(") {
            expressionNodes = 0
            let values = try arguments(1)
            take(";")
            // Evaluate the arguments for side effects, without logging any
            // private wallpaper, user or media data to the host.
            return .block(values.map(Statement.invoke))
        }
        if field == "getEffect" { return try effectAssignment(.variable(name)) }
        if let field, let method = Program.Method(rawValue: field),
           (name == "thisScene" && (method == .getLayer || method == .getLayerByID)) ||
           (name == "thisLayer" && method == .getParent) {
            try require("(")
            expressionNodes = 0
            let layer = try Expression.call(.variable(name), method, arguments(1))
            try require(".")
            let target = try identifier()
            if target == "getEffect" { return try effectAssignment(layer) }
            if let playback = Program.Method(rawValue: target), [.play, .pause, .stop].contains(playback) {
                try require("(")
                try require(")")
                take(";")
                return .invoke(.call(layer, playback, []))
            }
            guard ["visible", "alpha", "opacity", "brightness", "color", "origin", "scale", "angles", "parallaxDepth", "volume", "text",
                   "intensity", "radius", "exponent", "controlpoint", "outercone", "innercone", "castshadow",
                   "castvolumetrics", "density", "volumetricsscattering", "volumetricsexponent"].contains(target),
                  ["=", "+=", "-=", "*=", "/=", "%="].contains(token) else { throw Self.syntax }
            let operation = token
            index += 1
            let value = try expression()
            take(";")
            return .assignLayer(layer, field: target, operation: operation, value)
        }
        if (name == "engine" && field == "openUserShortcut") ||
            (name == "thisScene" && field == "destroyLayer") || field == "shift" {
            index = start
            let invocation = try expression()
            guard case .call = invocation else { throw Self.syntax }
            take(";")
            return .invoke(invocation)
        }
        if name == "thisScene", field == "sortLayer", take("(") {
            graphOperations += 1
            expressionNodes = 0
            let args = try arguments(1)
            take(";")
            return .invoke(.call(.variable(name), .sortLayer, args))
        }
        if field == "push", take("(") {
            let value = try expression()
            try require(")")
            take(";")
            return .appendNumber(name, value)
        }
        if name == "engine" && field == "animate" { return try animation() }
        if name == "engine", field == "setTimeout" || field == "setInterval" {
            index = start
            let value = try expression()
            guard case .timer = value else { throw Self.syntax }
            take(";")
            return .invoke(value)
        }
        if field == "getTextureAnimation", name == "thisLayer", token == "(",
           tokens[index...].starts(with: ["(", ")", ".", "rate", "="]) {
            controlsTexture = true
            index += 5
            let value = try expression()
            take(";")
            return .textureRate(value)
        }
        if token == "(", let field,
           ["setBoneTransform", "applyBonePhysicsImpulse", "getTextureAnimation", "getAnimation", "setFrame", "play", "pause", "stop", "join",
            "add", "subtract", "multiply", "divide"].contains(field) {
            index = start
            let value = try expression()
            guard case .call(_, let method, _) = value,
                  [.setBoneTransform, .applyBonePhysicsImpulse, .setFrame, .play, .pause, .stop, .join,
                   .add, .subtract, .multiply, .divide].contains(method)
            else { throw Self.syntax }
            take(";")
            return .invoke(value)
        }
        if field == "forEach" || (name == "thisScene" && field == "enumerateLayers") {
            var collection = Expression.variable(name)
            var prefix: String?
            try require("(")
            if field == "enumerateLayers" {
                try require(")")
                try require(".")
                collection = .call(collection, .enumerateLayers, [])
                collectsLayers = true
                if take("map") {
                    // Only a pure name test can be mapped without retaining
                    // arbitrary callback values. Keep null slots and indices.
                    try require("(")
                    let grouped = take("(")
                    let element = try identifier()
                    if grouped { try require(")") }
                    for token in ["=>", element, ".", "name", ".", "startsWith", "("] { try require(token) }
                    prefix = try quoted()
                    for token in [")", "?", element, ":", "null", ")", "."] { try require(token) }
                }
                try require("forEach")
                try require("(")
            }
            let grouped = take("(")
            let item = try identifier()
            let offset = try grouped && take(",") ? identifier() : nil
            guard offset != item else { throw Self.syntax }
            if grouped { try require(")") }
            try require("=>")
            let body: Program.Body
            if token == "{" {
                body = try functionBody(depth + 1)
            } else {
                let result = try expression()
                guard case .store(let target, .some, _) = result, target == item else { throw Self.syntax }
                body = Program.Body(statements: [.invoke(result)])
            }
            try require(")")
            take(";")
            return .forEach(collection, namePrefix: prefix, item: item, index: offset, body: body)
        }
        if token == "?" || token == "==" || token == "===" {
            index = start
            let value = try expression()
            guard case .conditional = value else { throw Self.syntax }
            take(";")
            return .invoke(value)
        }
        let operation = token
        guard ["=", "+=", "-=", "*=", "/=", "%=", "++", "--"].contains(operation) else {
            throw Self.syntax
        }
        index += 1
        let operand: Expression = try operation == "++" || operation == "--" ? .literal(.number(1)) : expression()
        if let field, name == "thisLayer" || name == "thisObject" { layerWrites.insert(field) }
        if operation == "=", field == nil, case .timer = operand { timerHandles.insert(name) }
        take(";")
        return .assign(name, field: field, operation: operation, operand)
    }

    private mutating func effectAssignment(_ layer: Expression) throws -> Statement {
        try require("(")
        expressionNodes = 0
        let args = try arguments(1)
        guard args.count == 1 else { throw Self.syntax }
        try require(".")
        try require("visible")
        try require("=")
        let value = try expression()
        take(";")
        return .assignLayer(.call(layer, .getEffect, args), field: "visible", operation: "=", value)
    }

    private mutating func expression() throws -> Expression {
        expressionNodes = 0
        return try parseExpression(0, depth: 0)
    }

    /// Bound both the parser stack and the constructed tree, including left
    /// associative chains which do not increase the parser's recursion depth.
    private mutating func node() throws {
        expressionNodes += 1
        guard expressionNodes <= 64 else { throw SceneDrawingError.budget("SceneScript expression") }
    }

    private mutating func parseExpression(_ minimum: Int, depth: Int) throws -> Expression {
        guard depth <= 24 else { throw SceneDrawingError.budget("SceneScript nesting") }
        try node()
        let first = token
        var left: Expression
        if take("(") {
            left = try parseExpression(0, depth: depth + 1)
            try require(")")
        } else if take("-") || take("+") || take("!") || take("typeof") {
            left = try .unary(first, parseExpression(10, depth: depth + 1))
        } else if let number = Double(first), number.isFinite {
            index += 1
            left = .literal(.number(number))
        } else if first.first == "'" || first.first == "\"" {
            left = try .literal(.text(quoted()))
        } else if first.first == "[", first != "[" {
            index += 1
            left = try .literal(ScriptHistoryLiteral.value(first))
        } else if take("[") {
            left = try stringArray(end: "]")
        } else if tokens[index...].starts(with: ["{", "title", ":", "\"\"", ",", "artist", ":", "\"\"", "}"]) {
            index += 9
            left = .literal(.trackDetails("", ""))
        } else if take("{") {
            // WEColor accepts a plain vector literal. Lower only ordered
            // numeric components to a constructor, never a general object.
            var values = [Expression]()
            for field in ["x", "y", "z", "w"] {
                try require(field)
                try require(":")
                values.append(try parseExpression(0, depth: depth + 1))
                if !take(",") || token == "}" { break }
            }
            try require("}")
            guard values.count >= 2 else { throw Self.syntax }
            let type: Program.Method = values.count == 2 ? .Vec2 : values.count == 3 ? .Vec3 : .Vec4
            left = .call(nil, type, values)
        } else if take("true") || take("false") {
            left = .literal(.boolean(first == "true"))
        } else if take("undefined") || take("null") {
            left = .literal(.undefined)
        } else if take("new") {
            let name = try identifier()
            try require("(")
            if name == "Array" {
                left = try stringArray(end: ")")
            } else {
                guard let type = Program.Method(rawValue: name), [.Vec2, .Vec3, .Vec4, .Date, .RegExp].contains(type) else {
                    throw Self.syntax
                }
                left = try .call(nil, type, arguments(depth + 1))
            }
        } else {
            let name = try identifier()
            if name == "thisLayer" || name == "thisScene" { referencesLayers = true }
            left = try take("(") ? helperCall(name, depth: depth + 1) : .variable(name)
        }
        while true {
            if take(".") {
                try node()
                let field = try identifier()
                if case .variable("shared") = left { sharedReads.insert(field) }
                if case .variable("ILightLayer") = left {
                    switch field {
                    case "TYPE_POINT": left = .literal(.text("lpoint"))
                    case "TYPE_DIRECTIONAL": left = .literal(.text("ldirectional"))
                    case "TYPE_SPOT": left = .literal(.text("lspot"))
                    case "TYPE_TUBE": left = .literal(.text("ltube"))
                    default: throw Self.syntax
                    }
                    continue
                }
                if case .variable("MediaPlaybackEvent") = left {
                    let playback: SceneMediaState.Playback
                    switch field {
                    case "PLAYBACK_STOPPED": playback = .stopped
                    case "PLAYBACK_PLAYING": playback = .playing
                    case "PLAYBACK_PAUSED": playback = .paused
                    default: throw Self.syntax
                    }
                    left = .literal(.number(Double(playback.rawValue)))
                    continue
                }
                if take("(") {
                    if field == "reduce" {
                        // Only the side-effect-free addition reducer is
                        // supported. Arbitrary closures cannot run here.
                        try require("(")
                        let sum = try identifier()
                        try require(",")
                        let item = try identifier()
                        guard sum != item else { throw Self.syntax }
                        try require(")")
                        try require("=>")
                        try require(sum)
                        try require("+")
                        try require(item)
                        try require(")")
                        left = .sum(left)
                        continue
                    }
                    if case .variable("engine") = left, field == "setTimeout" || field == "setInterval" {
                        left = try timer(repeats: field == "setInterval", depth: depth + 1)
                        continue
                    }
                    guard let method = Program.Method(rawValue: field) else { throw Self.syntax }
                    if method == .openUserShortcut {
                        guard case .variable("engine") = left, timerDepth == 0,
                              ["cursorClick", "cursorDown", "cursorUp"].contains(currentFunction) else { throw Self.syntax }
                    }
                    if method == .createLayer || method == .sortLayer { graphOperations += 1 }
                    if method == .createLayer, take("{") {
                        guard case .variable("thisScene") = left, currentFunction == "init", timerDepth == 0,
                              textLayer == nil else { throw Self.syntax }
                        var plan = ScriptTextPlan()
                        while !take("}") {
                            let key = try token.first == "'" || token.first == "\"" ? quoted() : identifier()
                            try require(":")
                            try plan.add(key, parseExpression(0, depth: depth + 1))
                            if token != "}" { try require(",") }
                        }
                        try require(")")
                        try plan.validate()
                        textLayer = plan
                        left = .call(left, method, [])
                        continue
                    }
                    if method == .indexOf { indexesLayers = true }
                    if method == .getTextureAnimation { controlsTexture = true }
                    if [.getBoneIndex, .getBoneCount, .getBoneTransform, .setBoneTransform, .applyBonePhysicsImpulse].contains(method) {
                        controlsBones = true
                    }
                    let beforeMember = expressionNodes - 1
                    let values = try arguments(depth + 1)
                    if case .variable("Math") = left, let value = fixedAngles?.fold(method, values) {
                        // The receiver, member call and argument tree become
                        // one literal. The argument itself was bounded too.
                        expressionNodes = beforeMember
                        left = .literal(value)
                    } else {
                        left = .call(left, method, values)
                    }
                } else {
                    left = .member(left, field)
                }
            } else if take("[") {
                try node()
                let key = try parseExpression(0, depth: depth + 1)
                if case .variable("shared") = left {
                    if case .literal(.text(let field)) = key { sharedReads.insert(field) }
                    else { sharedReads.insert("") } // A dynamic key cannot prove a missing producer.
                }
                left = .index(left, key)
                try require("]")
            } else { break }
        }
        while let level = Self.precedence[token], level >= minimum {
            try node()
            let operation = token
            index += 1
            if operation == "instanceof" {
                // Only primitive strings are representable. The boxed
                // String test is false, but still evaluates its operand.
                try require("String")
                left = .unary("instanceof String", left)
                continue
            }
            let right = try parseExpression(level + 1, depth: depth + 1)
            left = .binary(operation, left, right)
        }
        if minimum == 0 && take("?") {
            try node()
            let yes = try parseExpression(0, depth: depth + 1)
            try require(":")
            left = try .conditional(left, yes, parseExpression(0, depth: depth + 1))
        }
        if minimum == 0 && take("=") {
            try node()
            let rhs = try parseExpression(0, depth: depth + 1)
            switch left {
            case .variable(let name): return .store(name, field: nil, rhs)
            case .member(.variable(let name), let field): return .store(name, field: field, rhs)
            default: throw Self.syntax
            }
        }
        return left
    }

    private mutating func arguments(_ depth: Int) throws -> [Expression] {
        if take(")") { return [] }
        var values = [Expression]()
        repeat {
            guard values.count < 8 else { throw SceneDrawingError.budget("SceneScript arguments") }
            values.append(try parseExpression(0, depth: depth))
        } while take(",")
        try require(")")
        return values
    }
}

private extension Parser {
    /// Decode editor controls as metadata while parsing. The builder is never
    /// executed. Labels, ranges and options must be literal values.
    mutating func controlDeclaration() throws {
        guard controls.isEmpty else { throw Self.syntax }
        index += 1 // var, let or const
        for item in ["scriptProperties", "=", "createScriptProperties", "(", ")"] { try require(item) }
        while true {
            try require(".")
            let kind = try identifier()
            try require("(")
            if kind == "finish" {
                try require(")")
                take(";")
                return
            }
            guard controls.count < 32 else { throw SceneDrawingError.budget("SceneScript controls") }
            let fields = try metadata(optionsAllowed: kind == "addCombo")
            try require(")")
            guard case .text(let name) = fields["name"], !name.isEmpty, controls[name] == nil else {
                throw Self.syntax
            }
            let value = fields["value"] ?? fields["options"]
            switch (kind, value) {
            // Some older countdowns serialize the end-message text using a
            // checkbox declaration. Preserve the actual primitive type.
            case ("addSlider", .number), ("addCheckbox", .boolean), ("addCheckbox", .text), ("addColor", .vector(_, 3)),
                 ("addText", .text), ("addCombo", .text):
                controls[name] = value
            default: throw Self.syntax
            }
        }
    }

    mutating func metadata(optionsAllowed: Bool) throws -> [String: ScriptValue] {
        try require("{")
        var fields = [String: ScriptValue]()
        while !take("}") {
            let name = try identifier()
            try require(":")
            guard fields[name] == nil else { throw Self.syntax }
            if optionsAllowed && name == "options" {
                try require("[")
                while !take("]") {
                    guard case .text(let option) = try metadata(optionsAllowed: false)["value"] else {
                        throw Self.syntax
                    }
                    if fields[name] == nil { fields[name] = .text(option) }
                    if token != "]" { try require(",") }
                }
            } else {
                let expr = try expression()
                switch expr {
                case .call(nil, .Vec3, let arguments):
                    fields[name] = try ScriptValue.construct(.Vec3, arguments.map(literal))
                default: fields[name] = try literal(expr)
                }
            }
            if token != "}" { try require(",") }
        }
        return fields
    }

    func literal(_ expression: Expression) throws -> ScriptValue {
        switch expression {
        case .literal(let value): return value
        case .unary("-", .literal(.number(let x))): return .number(-x)
        default: throw Self.syntax
        }
    }
}

private extension Parser {
    /// Only the object/property overload is accepted. No getters, callbacks,
    /// timers or cancellation functions are exposed to the expression tree.
    mutating func animation() throws -> Statement {
        try require("(")
        guard take("thisLayer") || take("thisObject") else { throw Self.syntax }
        try require(",")
        guard case .literal(.text(let field)) = try expression() else { throw Self.syntax }
        try require(",")
        let first = try expression()
        try require(",")
        let from: Expression?, to: Expression
        if token == "{" {
            from = nil
            to = first
        } else {
            from = first
            to = try expression()
            try require(",")
        }
        try require("{")
        var duration: Expression?
        var delay: Expression?
        var easing = Program.Animation.Easing.linear
        while !take("}") {
            let key = try identifier()
            try require(":")
            switch key {
            case "seconds", "milliseconds", "delayseconds", "delaymilliseconds":
                var value = try expression()
                if key.hasSuffix("milliseconds") { value = .binary("/", value, .literal(.number(1000))) }
                if key.hasPrefix("delay") {
                    guard delay == nil else { throw Self.syntax }
                    delay = value
                } else {
                    guard duration == nil else { throw Self.syntax }
                    duration = value
                }
            case "easing":
                try require("IEngineAnimationOptions")
                try require(".")
                guard let mode = try Program.Animation.Easing(rawValue: identifier()) else { throw Self.syntax }
                easing = mode
            default: throw Self.syntax
            }
            if token != "}" { try require(",") }
        }
        try require(")")
        take(";")
        guard let duration else { throw Self.syntax }
        return .animate(.init(field: field, from: from, to: to, duration: duration, delay: delay, easing: easing))
    }
}

private extension Parser {
    /// A callback is a closed block in this program or a statically
    /// resolved helper. No arbitrary values can become call targets.
    mutating func timer(repeats: Bool, depth: Int) throws -> Expression {
        guard !currentFunction.isEmpty, timerDepth < 2 else { throw Self.syntax }
        timerDepth += 1
        defer { timerDepth -= 1 }
        let body: Program.Body
        let anonymous = take("function")
        if anonymous || token == "(" {
            try require("(")
            try require(")")
            if !anonymous { try require("=>") }
            guard token == "{" else { throw Self.syntax }
            let outer = expressionNodes
            body = try functionBody(1)
            expressionNodes = outer
        } else {
            let name = try identifier()
            argumentCounts[name, default: []].insert(0)
            dependencies[currentFunction, default: []].insert(name)
            body = .init(statements: [.invoke(.helper(name, []))])
        }
        let delay = try take(",") ? parseExpression(0, depth: depth) : nil
        guard !repeats || delay != nil else { throw Self.syntax }
        if timerDepth > 1 {
            guard !repeats, case .literal(.number(let milliseconds))? = delay, milliseconds > 0 else {
                throw Self.syntax
            }
        }
        try require(")")
        return .timer(repeats: repeats, delay: delay, body: body)
    }

    mutating func helperCall(_ name: String, depth: Int) throws -> Expression {
        let values = try arguments(depth)
        if ["String", "Array", "isNaN"].contains(name), let method = Program.Method(rawValue: name), values.count == 1 {
            return .call(nil, method, values)
        }
        if name == "parseInt", (1...2).contains(values.count) {
            return .call(nil, .parseInt, values)
        }
        argumentCounts[name, default: []].insert(values.count)
        dependencies[currentFunction, default: []].insert(name)
        return .helper(name, values)
    }

    /// Resolve forward references before the first frame. Peel one layer of
    /// leaves per pass to reject cycles, including in uncalled helpers, and to
    /// bound the longest call chain independently of declaration order.
    func validateCalls() throws {
        guard timerHandles.isDisjoint(with: helpers.keys), timerHandles.isDisjoint(with: ["eval", "Function"]) else {
            throw Self.syntax
        }
        for (name, counts) in argumentCounts {
            if counts == [0], timerHandles.contains(name) { continue }
            guard let helper = helpers[name], counts.allSatisfy(helper.accepts) else {
                throw SceneDrawingError.unsupported("SceneScript function or argument count")
            }
        }
        var pending = Set(helpers.keys)
        for _ in 0..<8 {
            if pending.isEmpty { return }
            let leaves = pending.filter { dependencies[$0]?.isDisjoint(with: pending) != false }
            guard !leaves.isEmpty else { throw SceneDrawingError.unsupported("recursive SceneScript functions") }
            pending.subtract(leaves)
        }
        guard pending.isEmpty else { throw SceneDrawingError.budget("SceneScript helper depth") }
    }

    /// A counted loop owns its counter and moves in one direction by one.
    /// The evaluator also checks a hard iteration limit for dynamic bounds.
    mutating func countedLoop(_ depth: Int) throws -> Statement {
        try require("(")
        let declaresVar = take("var")
        let functionScoped = declaresVar || !take("let")
        let name = try identifier()
        guard declaresVar || !functionScoped || variables.contains(name) else { throw Self.syntax }
        if functionScoped { variables.insert(name) }
        try require("=")
        let start = try expression()
        try require(";")
        let condition = try expression()
        guard case .binary(let op, .variable(let counter), _) = condition, counter == name,
              ["<", "<=", ">", ">="].contains(op) else { throw Self.syntax }
        try require(";")
        let delta = op.first == "<" ? 1 : -1
        let increment = delta > 0 ? "++" : "--"
        if take(increment) {
            try require(name)
        } else {
            try require(name)
            if !take(increment) {
                try require(delta > 0 ? "+=" : "-=")
                try require("1")
            }
        }
        try require(")")
        loopCounters.append(name)
        defer { loopCounters.removeLast() }
        return try .countedLoop(name: name, functionScoped: functionScoped, start: start, condition: condition,
                                delta: delta, body: block(depth + 1))
    }
}

private extension Parser {
    mutating func selection(_ depth: Int) throws -> Statement {
        guard depth <= 12 else { throw SceneDrawingError.budget("SceneScript branches") }
        try require("(")
        let key = try expression()
        try require(")")
        try require("{")
        selections += 1
        defer { selections -= 1 }
        var clauses = [Program.Clause]()
        var hasDefault = false
        while !take("}") {
            guard clauses.count < 64 else { throw SceneDrawingError.budget("SceneScript switch cases") }
            let label: ScriptValue?
            if take("case") {
                let value = try literal(expression())
                switch value {
                case .number, .boolean, .text, .undefined: label = value
                default: throw Self.syntax
                }
            } else {
                guard take("default"), !hasDefault else { throw Self.syntax }
                label = nil
                hasDefault = true
            }
            try require(":")
            var statements = [Statement]()
            while token != "case" && token != "default" && token != "}" {
                if take(";") { continue }
                if isDeclaration { statements.append(contentsOf: try declarations()) }
                else { statements.append(try statement(depth)) }
            }
            clauses.append(.init(label: label, body: statements))
        }
        return .selection(key, clauses)
    }

    /// A common calendar idiom fills a fixed array with literal labels
    /// immediately after its declaration. Fold that initialization only
    /// when all slots are present, without enabling arbitrary array writes.
    mutating func labelTable(_ name: String, count: Int) throws -> Expression {
        guard (1...64).contains(count) else { throw SceneDrawingError.budget("SceneScript string array") }
        index += 5 // new Array ( count )
        var labels = [String?](repeating: nil, count: count)
        for _ in 0..<count {
            take(";")
            try require(name)
            try require("[")
            guard let slot = Int(token), labels.indices.contains(slot), labels[slot] == nil else { throw Self.syntax }
            index += 1
            try require("]")
            try require("=")
            labels[slot] = try quoted()
        }
        return .literal(.labels(labels.compactMap { $0 }))
    }

    mutating func quoted() throws -> String {
        guard token.first == "'" || token.first == "\"" else { throw Self.syntax }
        let bytes = token.utf8.dropFirst().dropLast()
        index += 1
        var decoded = [UInt8]()
        var escape = false
        for b in bytes {
            if escape {
                switch b {
                case 48: decoded.append(0)
                case 110: decoded.append(10)
                case 114: decoded.append(13)
                case 116: decoded.append(9)
                default: decoded.append(b)
                }
                escape = false
            } else if b == 92 { escape = true }
            else { decoded.append(b) }
        }
        return String(decoding: decoded, as: UTF8.self)
    }

    /// Literal month and weekday labels are immutable. No nested values,
    /// dynamically sized arrays, element assignments or prototype operations.
    mutating func stringArray(end: String) throws -> Expression {
        var labels = [String]()
        while !take(end) {
            guard labels.count < 64 else { throw SceneDrawingError.budget("SceneScript string array") }
            labels.append(try quoted())
            if token != end { try require(",") }
        }
        return .literal(.labels(labels))
    }
}

/// Conservative initialization hints for a saved overlay whose controller
/// cannot run. Only a literal in the first parameterless helper called by
/// init can supply the initial state of a direct text or alpha reader.
/// Never dispatch a handler, create a runtime or inspect disabled scripts.
enum OverlayDefaults {
    static func apply(to layers: inout [Object]) {
        let controllers = layers.compactMap { ($0["visible"] as? Object)?["script"] as? String }
            .filter { $0.utf8.count > 16_384 }
        guard controllers.count == 1, let tokens = try? Parser.scan(controllers[0], declarationsOnly: true),
              let values = defaults(tokens) else { return }
        for i in layers.indices {
            for field in ["text", "alpha"] {
                guard var binding = layers[i][field] as? Object, binding.keys.allSatisfy({ $0 == "script" || $0 == "value" }),
                      let source = binding["script"] as? String, source.utf8.count <= 16_384,
                      let reader = try? Parser.scan(source), let key = forwardedKey(reader),
                      let literal = values[key] else { continue }
                if field == "text", binding["value"] is String, literal == "''" || literal == "\"\"" {
                    binding["value"] = ""
                } else if field == "alpha", binding["value"] is NSNumber, let value = Double(literal),
                          (0...1).contains(value) {
                    binding["value"] = value
                }
                layers[i][field] = binding
            }
        }
    }

    private static func defaults(_ t: [String]) -> [String: String]? {
        var depth = 0
        var functions = [String: Int]()
        var entry: Int?
        for i in t.indices {
            if depth == 0, t[i] == "function", i + 5 < t.count {
                if i > 0, t[i - 1] == "export", t[i + 1] == "init", t[i + 2] == "(",
                   t[i + 4] == ")", t[i + 5] == "{" {
                    guard entry == nil else { return nil }
                    entry = i + 6
                } else if t[(i + 2)...].starts(with: ["(", ")", "{"]) {
                    guard functions.updateValue(i + 5, forKey: t[i + 1]) == nil else { return nil }
                }
            }
            if t[i] == "{" { depth += 1 }
            if t[i] == "}" { depth -= 1 }
            guard (0...48).contains(depth) else { return nil }
        }
        guard let entry, entry + 3 < t.count, t[(entry + 1)...].starts(with: ["(", ")", ";"]),
              let start = functions[t[entry]] else { return nil }
        var values = [String: String]()
        var assigned = Set<String>()
        depth = 1
        for i in start..<t.count {
            if t[i] == "{" { depth += 1 }
            if t[i] == "}" { depth -= 1 }
            if depth == 0 { return values }
            guard i + 5 < t.count, t[i] == "shared", t[i + 1] == ".", t[i + 3] == "=" else { continue }
            let key = t[i + 2]
            if depth == 1, (i == start || t[i - 1] == ";"), t[i + 5] == ";",
               assigned.insert(key).inserted {
                let value = t[i + 4]
                if value == "''" || value == "\"\"" || Double(value).map({ (0...1).contains($0) }) == true {
                    guard values.count < 128 else { return nil }
                    values[key] = value
                }
            } else {
                assigned.insert(key)
                values.removeValue(forKey: key)
            }
        }
        return nil
    }

    private static func forwardedKey(_ tokens: [String]) -> String? {
        var t = tokens[...]
        if t.first == "'use strict'" || t.first == "\"use strict\"" {
            t = t.dropFirst()
            if t.first == ";" { t = t.dropFirst() }
        }
        guard t.starts(with: ["export", "function", "update", "("]), t.count >= 12 else { return nil }
        t = t.dropFirst(4)
        let parameter = t.removeFirst()
        guard t.starts(with: [")", "{"]) else { return nil }
        t = t.dropFirst(2)
        let indirect = t.starts(with: [parameter, "="])
        guard indirect || t.first == "return" else { return nil }
        t = t.dropFirst(indirect ? 2 : 1)
        guard t.starts(with: ["shared", "."]), t.count >= 4 else { return nil }
        let key = t.dropFirst(2).first
        t = t.dropFirst(3)
        if indirect {
            guard t.starts(with: [";", "return", parameter]) else { return nil }
            t = t.dropFirst(3)
        }
        return t.elementsEqual([";", "}"]) || t.elementsEqual(["}"]) ? key : nil
    }
}
