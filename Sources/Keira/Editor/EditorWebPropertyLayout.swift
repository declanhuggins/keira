import Foundation

/// Read the display data from the current source buffer. Only targeted edits
/// are written back to the original JSON, preserving unknown author fields.
struct EditorWebPropertyLayout {
    typealias Object = [String: Any]
    private let manifest: String
    let items: [Item]
    var groups: [Item] { items.filter { $0.kind == .group } }
    var defaults: [String: JSONValue] {
        Dictionary(uniqueKeysWithValues: items.compactMap { item in item.value.map { (item.id, $0) } })
    }

    struct Item: Identifiable {
        let id: String
        let label: String
        let kind: WallpaperPropertyKind
        let order: Int?
        let value: JSONValue?
        let condition: String?
        let open: Bool
        let choices: [Choice]
        var name: String { label == id ? id : "\(label.prefix(56)) (\(id.prefix(64)))" }

        struct Choice {
            let label: String
            let literal: String?
        }

        init(_ key: String, _ input: [String: JSONValue]) {
            id = key
            label = input["text"]?.stringValue ?? key
            let type = input["type"]?.stringValue ?? ""
            kind = type == "text" && (input["alerttype"] != nil || input["value"] == nil ||
                input["value"] == .null || input["value"] == .string("")) ? .description : .init(rawValue: type)
            order = (input["order"] ?? input["index"])?.intValue
            value = input["value"]
            condition = input["condition"]?.stringValue ?? input["displaycondition"]?.stringValue
            open = input["open"] == .bool(true)
            choices = (input["options"]?.arrayValue ?? []).prefix(ProjectParser.maximumOptionsPerProperty).map {
                let data = $0.objectValue
                let literal = data?["value"].flatMap(Rule.literal)
                return Choice(label: data?["label"]?.stringValue ?? literal ?? "", literal: literal)
            }
        }

        var canCompare: Bool {
            guard id.utf8.count <= 128, id.firstMatch(of: /^[a-zA-Z_][a-zA-Z0-9_]*$/) != nil else { return false }
            switch kind {
            case .bool, .slider, .text: return true
            case .combo: return choices.contains { $0.literal != nil }
            default: return false
            }
        }
    }

    init(_ manifest: String) throws {
        struct General: Decodable { let properties: [String: [String: JSONValue]]? }
        struct Root: Decodable { let general: General? }
        guard manifest.utf8.count <= EditorWebProject.fileLimit else { throw EditorFailure("Keep project.json within 2 MiB.") }
        let data = try JSONDecoder().decode(Root.self, from: Data(manifest.utf8)).general?.properties ?? [:]
        guard data.count <= ProjectParser.maximumPropertyCount else {
            throw EditorFailure("A project can have up to 512 properties.")
        }
        self.manifest = manifest
        items = data.map { Item($0.key, $0.value) }.sorted {
            switch ($0.order, $1.order) {
            case let (a?, b?) where a != b: a < b
            case (_?, nil): true
            case (nil, _?): false
            default: $0.id.localizedStandardCompare($1.id) == .orderedAscending
            }
        }
    }

    enum Match: String, CaseIterable {
        case keep = "Keep Existing", always = "Always", all = "All Rules", any = "Any Rule"
    }

    struct Rule: Identifiable {
        enum Comparison: String, CaseIterable {
            case equal = "==", different = "!=", greater = ">", less = "<", atLeast = ">=", atMost = "<="
        }
        let id = UUID()
        var key: String
        var comparison = Comparison.equal
        var operand: String

        init(_ source: Item) {
            key = source.id
            switch source.kind {
            case .bool: operand = "true"
            case .slider: operand = String(source.value?.doubleValue ?? 0)
            case .combo: operand = source.choices.compactMap(\.literal).first ?? ""
            default: operand = ""
            }
        }

        static func literal(_ value: JSONValue) -> String? {
            switch value {
            case .string(let text):
                guard text.utf8.count <= 512, text.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
                let escaped = text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                return "\"" + escaped + "\""
            case .number(let number): return number.isFinite ? String(number) : nil
            case .bool(let flag): return String(flag)
            default: return nil
            }
        }

        func render(sources: [Item]) throws -> String {
            let failure = EditorFailure("Check the property and value for each display rule.")
            guard let source = sources.first(where: { $0.id == key && $0.canCompare }),
                  source.kind == .slider || comparison == .equal || comparison == .different else { throw failure }
            let right: String
            switch source.kind {
            case .bool:
                guard operand == "true" || operand == "false" else { throw failure }
                right = operand
            case .slider:
                guard let n = Double(operand), n.isFinite else { throw failure }
                right = String(n)
            case .combo:
                guard source.choices.contains(where: { $0.literal == operand }) else { throw failure }
                right = operand
            case .text:
                guard let quoted = Self.literal(.string(operand)) else { throw failure }
                right = quoted
            default: throw failure
            }
            return "\(key).value \(comparison.rawValue) \(right)"
        }
    }

    struct Edit {
        var existing = false
        var type = EditorWebPropertyTemplate.slider
        var key = ""
        var label = ""
        var group: String?
        var open = false
        var closeGroup = true
        var choiceLabels = [String]()
        var match = Match.always
        var rules = [Rule]()

        init(_ item: Item? = nil) {
            guard let item else { return }
            existing = true
            key = item.id
            label = item.label
            open = item.open
            choiceLabels = item.choices.map(\.label)
            match = .keep
        }
    }

    func sources(for key: String) -> [Item] {
        items.filter { $0.id != key && $0.canCompare }
    }

    // Reopen simple generated rules only when rebuilding the expression is
    // lossless. Keep arbitrary author expressions untouched by default.
    func edit(for key: String?) -> Edit {
        guard let key, let item = items.first(where: { $0.id == key }) else { return Edit() }
        let original = Edit(item)
        guard let expression = item.condition, expression.utf8.count <= 1024 else { return original }
        let any = expression.contains(" || ")
        let clauses = expression.components(separatedBy: any ? " || " : " && ")
        guard clauses.count <= 12 else { return original }
        var result = original
        result.match = any ? .any : .all
        let available = sources(for: key)
        for clause in clauses {
            let fields = clause.split(separator: " ", maxSplits: 2)
            guard fields.count == 3, fields[0].hasSuffix(".value"),
                  let source = available.first(where: { $0.id == fields[0].dropLast(6) }),
                  let comparison = Rule.Comparison(rawValue: String(fields[1])),
                  source.kind == .slider || comparison == .equal || comparison == .different else { return original }
            var rule = Rule(source)
            rule.comparison = comparison
            if source.kind == .text {
                guard let value = try? JSONDecoder().decode(String.self, from: Data(fields[2].utf8)) else { return original }
                rule.operand = value
            } else {
                rule.operand = String(fields[2])
            }
            result.rules.append(rule)
        }
        return (try? condition(result)) == expression ? result : original
    }

    func condition(_ edit: Edit) throws -> String? {
        switch edit.match {
        case .keep: return items.first(where: { $0.id == edit.key })?.condition
        case .always: return nil
        case .all, .any:
            guard (1...12).contains(edit.rules.count) else { throw EditorFailure("Use 1 to 12 display rules.") }
            let available = sources(for: edit.key)
            let result = try edit.rules.map { try $0.render(sources: available) }
                .joined(separator: edit.match == .all ? " && " : " || ")
            guard result.utf8.count <= 1024 else { throw EditorFailure("Shorten the display rules to 1024 bytes.") }
            return result
        }
    }

    func applying(_ edit: Edit) throws -> String {
        let key = edit.key
        let old = items.first { $0.id == key }
        let mismatch = EditorFailure("Check the selected property and its group.")
        guard edit.existing == (old != nil) else { throw mismatch }
        let kind = old?.kind ?? WallpaperPropertyKind(rawValue: edit.type.rawValue)
        var source = manifest
        if !edit.existing {
            source = try edit.type.inserting(key: key, label: edit.label, in: source)
            if kind == .group && edit.closeGroup {
                source = try EditorWebPropertyTemplate.groupend.inserting(key: key + "_end", label: "", in: source)
            }
        }
        guard var root = try JSONSerialization.jsonObject(with: Data(source.utf8)) as? Object,
              var general = root["general"] as? Object,
              var properties = general["properties"] as? [String: Object], var entry = properties[key] else { throw mismatch }
        if let old, old.label != edit.label {
            guard !edit.label.isEmpty, edit.label.utf8.count <= 4096 else { throw EditorFailure("Use a label up to 4096 bytes.") }
            entry["text"] = edit.label
        }
        if kind == .group, old?.open != edit.open { entry["open"] = edit.open }
        if kind == .combo, !edit.choiceLabels.isEmpty {
            guard var options = entry["options"] as? [Object], options.count >= edit.choiceLabels.count,
                  old == nil || old?.choices.count == edit.choiceLabels.count,
                  edit.choiceLabels.count <= ProjectParser.maximumOptionsPerProperty else { throw mismatch }
            for (i, label) in edit.choiceLabels.enumerated() where old?.choices[i].label != label {
                guard !label.isEmpty, label.utf8.count <= 256 else { throw EditorFailure("Use option labels up to 256 bytes.") }
                options[i]["label"] = label
            }
            entry["options"] = options
        }
        if edit.match != .keep, kind != .groupEnd {
            let expression = try condition(edit)
            if expression != old?.condition || edit.match == .always {
                entry["displaycondition"] = nil
                entry["condition"] = expression
            }
        }
        properties[key] = entry
        if let group = edit.group, kind != .group, kind != .groupEnd {
            let order = items.filter { $0.id != key }
            let destination: Int
            if group.isEmpty {
                destination = order.firstIndex { $0.kind == .group } ?? order.endIndex
            } else {
                guard let start = order.firstIndex(where: { $0.id == group && $0.kind == .group }) else { throw mismatch }
                destination = order.dropFirst(start + 1).firstIndex { $0.kind == .group || $0.kind == .groupEnd }
                    ?? order.endIndex
            }
            var ids = order.map(\.id)
            ids.insert(key, at: destination)
            for (index, id) in ids.enumerated() { properties[id]?["order"] = index }
        } else if !edit.existing, items.contains(where: { $0.order == nil || $0.order == Int.max }) {
            // Ensure appended rows follow even a source with unordered keys.
            var ids = items.map(\.id) + [key]
            if kind == .group, edit.closeGroup { ids.append(key + "_end") }
            for (index, id) in ids.enumerated() { properties[id]?["order"] = index }
        }
        general["properties"] = properties
        root["general"] = general
        return String(decoding: try EditorWebProject.json(root), as: UTF8.self)
    }
}
