import Foundation
import JavaScriptCore

/// The editor only changes inline property bindings. Imported scripts remain
/// opaque until their author explicitly requests a check or an edit.
struct EditorSceneScripts: Sendable, Equatable {
    typealias Object = [String: Any]
    typealias Layer = EditorSceneLayout.Layer

    enum Field: String, CaseIterable, Identifiable {
        case origin, scale, angles, visible, alpha, brightness, color, text
        var id: Self { self }
        var title: String {
            switch self {
            case .origin: "Position"
            case .angles: "Rotation"
            case .alpha: "Opacity"
            case .visible: "Visibility"
            case .color: "Tint"
            default: rawValue.capitalized
            }
        }

        func fallback(_ layer: Layer) -> Any? {
            switch self {
            case .origin: return layer.origin.map { "\($0.x) \($0.y) 0" }
            case .scale: return layer.scale.map { "\($0.x) \($0.y) 1" }
            case .angles: return layer.rotation.map { "0 0 \($0 * layer.angleUnit)" }
            case .visible: return layer.visible
            case .alpha: return layer.alpha
            case .brightness: return layer.brightness
            case .text: return layer.text
            case .color:
                guard ["text", "image", "light"].contains(layer.kind) else { return nil }
                if layer.kind == "light" {
                    let v = layer.light.tint
                    return "\(v.x) \(v.y) \(v.z)"
                }
                let v = layer.kind == "text" ? layer.textStyle.tint : layer.imageTint
                return "\(v.x) \(v.y) \(v.z)"
            }
        }
    }

    private var originals = [Field: String]()
    private var sources = [Field: String]()
    private var blocked = Set<Field>()
    var modified: Bool { sources != originals }

    init(object: Object = [:]) {
        for field in Field.allCases {
            guard let wrapper = object[field.rawValue] as? Object else { continue }
            if let script = wrapper["script"] as? String, !script.isEmpty, script.utf8.count <= 16_384 {
                originals[field] = script
            } else if wrapper["user"] != nil || wrapper["condition"] != nil || wrapper["animation"] != nil ||
                        wrapper["script"] != nil && wrapper["script"] as? String != "" {
                blocked.insert(field)
            }
        }
        sources = originals
    }

    func source(_ field: Field) -> String? { sources[field] }

    func allows(_ field: Field, on layer: Layer) -> Bool {
        guard !layer.manualFields.contains(field.rawValue), !blocked.contains(field),
              field.fallback(layer) != nil, layer.kind != "sound" else { return false }
        if originals[field] != nil { return true }
        if let name = EditorSceneControls.Field(rawValue: field.rawValue), layer.controls.labels[name] != nil { return false }
        if let name = EditorSceneAnimation.Field(rawValue: field.rawValue), layer.animation.tracks[name] != nil { return false }
        return true
    }

    mutating func set(_ source: String?, for field: Field) throws {
        if let source { try EditorScriptSyntax.check(source) }
        sources[field] = source
    }

    func apply(to object: inout Object, layer: Layer) throws {
        guard modified else { return }
        for field in Field.allCases where originals[field] != sources[field] {
            let name = field.rawValue
            if layer.manualFields.contains(name) { continue }
            var wrapper = object[name] as? Object ?? [:]
            if let source = sources[field] {
                guard allows(field, on: layer), let fallback = field.fallback(layer) else {
                    throw EditorFailure("Remove the existing binding on \(field.title) before attaching a script.")
                }
                if wrapper["value"] == nil {
                    wrapper["value"] = object[name] is Object ? fallback : object[name] ?? fallback
                }
                wrapper["script"] = source
            } else {
                wrapper.removeValue(forKey: "script")
                wrapper.removeValue(forKey: "scriptproperties")
                wrapper.removeValue(forKey: "scriptProperties")
            }
            object[name] = wrapper.count == 1 && wrapper["value"] != nil ? wrapper["value"] : wrapper
        }
    }

    static func validateBudget(_ root: Object) throws {
        var remaining = 100_000, scripts = 64, bytes = 131_072
        func visit(_ node: Any, depth: Int) throws {
            remaining -= 1
            guard remaining >= 0, depth < 48 else { throw EditorFailure("This Scene exceeds the script document limits.") }
            if let dictionary = node as? Object {
                if let source = dictionary["script"], !(source is NSNull), source as? String != "" {
                    guard let text = source as? String, text.utf8.count <= 16_384, scripts > 0, bytes >= text.utf8.count else {
                        throw EditorFailure("Keep the Scene within 64 scripts, 16 KiB each and 128 KiB combined.")
                    }
                    scripts -= 1
                    bytes -= text.utf8.count
                }
                for child in dictionary.values { try visit(child, depth: depth + 1) }
            } else if let items = node as? [Any] {
                for child in items { try visit(child, depth: depth + 1) }
            }
        }
        try visit(root, depth: 0)
    }
}

/// Parse only. Never evaluate the author’s source, invoke functions or expose
/// host objects. JSCheckScriptSyntax accepts a non-module program, so blank
/// SceneScript's export tokens while preserving line numbers for diagnostics.
enum EditorScriptSyntax {
    static func check(_ source: String) throws {
        guard source.utf8.count <= 16_384, !source.utf8.contains(0) else {
            throw EditorFailure("Use at most 16 KiB of source and remove any null characters.")
        }
        var bytes = Array(source.utf8)
        var tokens = [String]()
        var i = 0
        func peek(_ offset: Int = 0) -> UInt8 { i + offset < bytes.count ? bytes[i + offset] : 0 }
        func letter(_ c: UInt8) -> Bool { (65...90).contains(c) || (97...122).contains(c) || c == 95 || c == 36 }
        func digit(_ c: UInt8) -> Bool { (48...57).contains(c) }
        while i < bytes.count {
            let c = peek()
            if c == 32 || (9...13).contains(c) { i += 1; continue }
            if c == 47, peek(1) == 47 {
                i += 2
                while i < bytes.count && peek() != 10 && peek() != 13 { i += 1 }
                continue
            }
            if c == 47, peek(1) == 42 {
                i += 2
                while i < bytes.count && !(peek() == 42 && peek(1) == 47) { i += 1 }
                guard i < bytes.count else { throw EditorFailure("Unclosed block comment.") }
                i += 2
                continue
            }
            let start = i
            i += 1
            if c == 34 || c == 39 {
                while i < bytes.count && peek() != c {
                    if peek() == 92 && i + 1 < bytes.count { i += 1 }
                    i += 1
                }
                if i < bytes.count { i += 1 }
            } else if letter(c) || digit(c) {
                while letter(peek()) || digit(peek()) { i += 1 }
            } else if c == 96 {
                throw EditorFailure("Use single or double quotes. Template strings are unsupported.")
            } else if peek() == 61 && "+-*/%!=<>".utf8.contains(c) {
                i += 1
                if (c == 61 || c == 33) && peek() == 61 { i += 1 }
            } else if c == peek() && "&|+-".utf8.contains(c) { i += 1 }
            guard i - start <= 256, tokens.count < 2048 else {
                throw EditorFailure("Keep each token within 256 bytes and each script within 2,048 tokens.")
            }
            let token = String(decoding: bytes[start..<i], as: UTF8.self)
            if token == "export" { for j in start..<i { bytes[j] = 32 } }
            if ["eval", "Function", "fetch", "XMLHttpRequest", "window", "document", "import", "while", "do"].contains(token) {
                throw EditorFailure("‘\(token)’ is unavailable in the Scene renderer.")
            }
            tokens.append(token)
        }

        let checkable = String(decoding: bytes, as: UTF8.self)
        guard let context = JSGlobalContextCreate(nil) else { throw EditorFailure("Syntax checker unavailable.") }
        defer { JSGlobalContextRelease(context) }
        let script = JSStringCreateWithUTF8CString(checkable)
        defer { JSStringRelease(script) }
        var exception: JSValueRef?
        if !JSCheckScriptSyntax(context, script, nil, 1, &exception) {
            var message = "Check brackets, quotes and statement syntax."
            if let exception, let description = JSValueToStringCopy(context, exception, nil) {
                defer { JSStringRelease(description) }
                var buffer = [CChar](repeating: 0, count: JSStringGetMaximumUTF8CStringSize(description))
                let size = JSStringGetUTF8CString(description, &buffer, buffer.count)
                message = String(decoding: buffer.prefix(max(0, size - 1)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
                if let object = JSValueToObject(context, exception, nil) {
                    let line = JSStringCreateWithUTF8CString("line")
                    defer { JSStringRelease(line) }
                    if let n = JSObjectGetProperty(context, object, line, nil),
                       let number = Int(exactly: JSValueToNumber(context, n, nil)), number > 0 {
                        message = "Line \(number) · \(message)"
                    }
                }
            }
            throw EditorFailure(String(message.prefix(320)))
        }

        let available = ["init", "update", "applyUserProperties", "resizeScreen", "animationEvent",
                         "cursorEnter", "cursorMove", "cursorLeave", "cursorDown", "cursorUp", "cursorClick",
                         "mediaPropertiesChanged", "mediaStatusChanged", "mediaPlaybackChanged",
                         "mediaTimelineChanged", "mediaThumbnailChanged"]
        var handlers = Set<String>()
        for i in tokens.indices where tokens[i] == "export" {
            guard i + 2 < tokens.count, ["function", "let", "var", "const"].contains(tokens[i + 1]) else {
                throw EditorFailure("Export a function or script property declaration.")
            }
            guard tokens[i + 1] == "function" else { continue }
            let name = tokens[i + 2]
            guard available.contains(name) else {
                throw EditorFailure("Unknown SceneScript handler ‘\(name)’. Use a supported handler or remove export from helpers.")
            }
            guard handlers.insert(name).inserted else { throw EditorFailure("Duplicate handler ‘\(name)’.") }
        }
        guard !handlers.isEmpty else { throw EditorFailure("Add an exported handler such as update(value).") }
    }
}
