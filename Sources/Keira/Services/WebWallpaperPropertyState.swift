import Foundation

/// Builds Wallpaper Engine's Web property events from a manifest and the
/// user's current overrides. File selections are staged by the renderer.
struct WebWallpaperPropertyState {
    private let definitions: [String: [String: JSONValue]]
    private let defaults: [String: JSONValue]
    private let layoutIDs: Set<String>
    private var deliveredValues: [String: JSONValue]?

    init(
        properties: [WallpaperProperty],
        selectableFileIDs: Set<String>,
        audioProcessingEnabled: Bool?
    ) {
        var definitions: [String: [String: JSONValue]] = [:]
        var defaults: [String: JSONValue] = [:]
        var layoutIDs = Set<String>()
        for property in properties.prefix(ProjectParser.maximumPropertyCount) {
            guard !property.kind.isLayout else {
                layoutIDs.insert(property.id)
                continue
            }

            // Property entries in a Web event contain their authored metadata.
            // The current value is filled in below, after file access is resolved.
            var definition = property.rawConfiguration.filter { key, value in
                key != "value" && Self.isScalar(value)
            }
            definition["type"] = definition["type"] ?? .string(property.kind.rawValue)
            definition["text"] = definition["text"] ?? .string(property.title)
            if let minimum = property.minimum {
                definition["min"] = definition["min"] ?? .number(minimum)
            }
            if let maximum = property.maximum {
                definition["max"] = definition["max"] ?? .number(maximum)
            }
            if let order = property.order {
                definition["order"] = definition["order"] ?? .number(Double(order))
            }
            if property.kind == .combo {
                let options = property.rawConfiguration["options"]?.arrayValue
                    ?? property.options.prefix(ProjectParser.maximumOptionsPerProperty).map {
                        .object(["label": .string($0.label), "value": $0.value])
                    }
                definition["options"] = .array(options.prefix(ProjectParser.maximumOptionsPerProperty)
                    .compactMap { option in
                        guard let fields = option.objectValue,
                              let label = fields["label"]?.stringValue,
                              let value = fields["value"], Self.isScalar(value) else { return nil }
                        return .object(["label": .string(label), "value": value])
                    })
            }
            definitions[property.id] = definition
            // An authored file path is not a user selection. Use the standard
            // empty value so the page can fall back to its bundled artwork.
            defaults[property.id] = selectableFileIDs.contains(property.id)
                ? .string("") : property.value ?? .null
        }

        if audioProcessingEnabled != nil {
            definitions["audioprocessing"] = ["type": .string("bool")]
        }
        self.definitions = definitions
        self.defaults = defaults
        self.layoutIDs = layoutIDs
        self.audioProcessingEnabled = audioProcessingEnabled
    }

    private let audioProcessingEnabled: Bool?

    mutating func nextEvent(overrides: [String: JSONValue]) -> [String: [String: JSONValue]]? {
        var values = defaults.merging(overrides) { _, selected in selected }
        for key in layoutIDs {
            values.removeValue(forKey: key)
        }
        if let audioProcessingEnabled {
            values["audioprocessing"] = .bool(audioProcessingEnabled)
        }

        var changes = values
        if let deliveredValues {
            changes = values.filter { deliveredValues[$0.key] != $0.value }
            for key in deliveredValues.keys where values[key] == nil {
                changes[key] = .null
            }
            guard !changes.isEmpty else { return nil }
        }

        deliveredValues = values
        var event: [String: [String: JSONValue]] = [:]
        for (key, value) in changes {
            event[key] = definitions[key] ?? [:]
            event[key]?["value"] = value
        }
        return event
    }

    mutating func resetDelivery() {
        deliveredValues = nil
    }

    private static func isScalar(_ value: JSONValue) -> Bool {
        switch value {
        case .string, .bool, .null: true
        case .number(let number): number.isFinite
        case .object, .array: false
        }
    }
}
