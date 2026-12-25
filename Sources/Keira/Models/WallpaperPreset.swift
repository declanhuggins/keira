import Foundation

struct WallpaperPreset: Codable, Equatable, Identifiable, Sendable {
    static let maximumNameLength = 80
    static let maximumPerWallpaper = 32

    struct PropertyValue: Codable, Equatable, Sendable {
        let kind: WallpaperPropertyKind
        let value: JSONValue
    }

    let id: UUID
    let name: String
    let presentation: WallpaperPresentation
    let properties: [String: PropertyValue]

    static func validatedName(_ input: String) -> String? {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= maximumNameLength,
              name.utf8.count <= maximumNameLength * 4,
              name.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return name
    }

    static func nameKey(_ name: String) -> String { name.lowercased() }

    static func importedName(_ name: String, among presets: [Self]) -> String {
        let names = Set(presets.map { nameKey($0.name) })
        guard names.contains(nameKey(name)) else { return name }

        // With N existing names, one of these N suffixes must be available.
        for index in 2 ... (presets.count + 1) {
            let suffix = " (\(index))"
            var base = name.prefix(maximumNameLength - suffix.count)
            while base.utf8.count + suffix.utf8.count > maximumNameLength * 4 {
                base = base.dropLast()
            }
            let candidate = String(base) + suffix
            if !names.contains(nameKey(candidate)) { return candidate }
        }
        return name
    }

    static func capture(
        named name: String,
        presentation: WallpaperPresentation,
        definitions: [WallpaperProperty],
        overrides: [String: JSONValue]
    ) -> Self {
        let entries = definitions.compactMap { definition -> (String, PropertyValue)? in
            guard supports(definition.kind), let value = overrides[definition.id] ?? definition.value,
                  accepts(value, for: definition) else { return nil }
            return (definition.id, PropertyValue(kind: definition.kind, value: value))
        }
        return Self(
            id: UUID(),
            name: name,
            presentation: presentation,
            properties: Dictionary(entries, uniquingKeysWith: { first, _ in first })
        )
    }

    /// Ignore obsolete controls and option values after a Workshop update.
    /// Local file, directory, and texture grants stay outside presets.
    func applyingProperties(
        to definitions: [WallpaperProperty],
        currentOverrides: [String: JSONValue]
    ) -> [String: JSONValue] {
        var result = currentOverrides
        for definition in definitions where Self.supports(definition.kind) {
            guard let entry = properties[definition.id], entry.kind == definition.kind,
                  Self.accepts(entry.value, for: definition) else { continue }
            if result[definition.id] == nil, entry.value == definition.value { continue }
            result[definition.id] = entry.value
        }
        return result
    }

    static func supports(_ kind: WallpaperPropertyKind) -> Bool {
        switch kind {
        case .bool, .color, .combo, .slider, .text: true
        default: false
        }
    }

    private static func accepts(_ value: JSONValue, for definition: WallpaperProperty) -> Bool {
        switch definition.kind {
        case .bool:
            switch value {
            case .bool: return true
            case .number(let number): return number.isFinite
            case .string(let text): return ["true", "false", "1", "0"].contains(text.lowercased())
            default: return false
            }
        case .slider:
            guard let number = value.doubleValue, number.isFinite else { return false }
            return definition.minimum.map { number >= $0 } != false
                && definition.maximum.map { number <= $0 } != false
        case .combo:
            return definition.options.contains { $0.value == value }
        case .color, .text:
            return value.stringValue != nil
        default:
            return false
        }
    }
}
