import Foundation

/// Read the descriptor sent for an acquire or choice change. Only the stable
/// catalog ID and UUID configuration are meaningful. Descriptions, file paths
/// and identifiers in unrelated nested objects are never selection inputs.
struct WallpaperChoiceRequest: Sendable {
    let isCurrent: Bool
    let entryID: String?

    init(_ request: Any?) {
        var value = request
        var identifier: String?
        var configuration: Data?
        // XPC boxes store a rawValue, which may itself wrap a descriptor.
        // Bound both the depth and the number of fields inspected per layer.
        for _ in 0 ..< 8 {
            guard let current = value else { break }
            let mirror = Mirror(reflecting: current)
            if mirror.displayStyle == .optional {
                value = mirror.children.first?.value
                continue
            }
            let fields = mirror.children.prefix(32)
            if let descriptor = fields.first(where: { $0.label == "descriptor" }) {
                value = descriptor.value
            } else if let raw = fields.first(where: { $0.label == "rawValue" }) {
                value = raw.value
            } else {
                identifier = fields.first(where: { $0.label == "identifier" })?.value as? String
                configuration = fields.first(where: { $0.label == "configuration" })?.value as? Data
                break
            }
        }
        isCurrent = identifier == keiraCurrentChoiceIdentifier
        if let identifier, PathSafety.isValidEntryID(identifier) {
            entryID = identifier
        } else if (isCurrent || identifier == nil), let configuration, configuration.count == 36,
           let id = String(data: configuration, encoding: .utf8), PathSafety.isValidEntryID(id) {
            entryID = id
        } else {
            entryID = nil
        }
    }
}
