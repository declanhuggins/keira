import Foundation

enum WallpaperEngineLanguage {
    private static let supportedCodes = """
        ar-sa be-by bg-bg cs-cz da-dk de-de el-gr en-us es-es es-419 fa-ir fi-fi fil-ph fr-fr
        he-il hu-hu id-id it-it ja-jp ko-kr lt-lt ms-my nb-no nl-nl pl-pl pt-br pt-pt ro-ro
        ru-ru sk-sk sl-si sv-se th-th tr-tr uk-ua vi-vn zh-chs zh-cht
        """.split(whereSeparator: \.isWhitespace).map(String.init)

    static func preferredCode(for identifiers: [String] = Locale.preferredLanguages) -> String {
        for identifier in identifiers {
            let language = Locale.Language(identifier: identifier)
            guard let code = language.languageCode?.identifier.lowercased() else { continue }
            let region = language.region?.identifier.lowercased()
            switch code {
            case "zh":
                if language.script?.identifier == "Hant" || ["tw", "hk", "mo"].contains(region) {
                    return "zh-cht"
                }
                return "zh-chs"
            case "es":
                return region == nil || region == "es" ? "es-es" : "es-419"
            case "pt":
                return region == "pt" ? "pt-pt" : "pt-br"
            default:
                if let supported = supportedCodes.first(where: { $0.hasPrefix(code + "-") }) {
                    return supported
                }
            }
        }
        return "en-us"
    }

    static func propertyLabel(
        _ label: String,
        localization: [String: JSONValue],
        languageCode: String
    ) -> String {
        guard label.hasPrefix("user_") || label.hasPrefix("ui_") else { return label }
        for code in [languageCode, "en-us"] {
            if let localized = localization[code]?.objectValue?[label]?.stringValue,
               !localized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return localized
            }
        }
        return label
    }
}
