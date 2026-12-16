import Foundation

/// Converts the small HTML-like subset found in Wallpaper Engine property labels
/// into the inert BBCode document format already used by Keira descriptions.
enum WallpaperPropertyTextParser {
    static func formattedMarkup(from source: String) -> String? {
        guard source.contains("<"), source.contains(">") else { return nil }

        let bounded = String(source.prefix(WallpaperDescriptionParser.maximumSourceCharacters))
        let withoutActiveContent = replacingMatches(
            in: bounded,
            pattern: #"(?is)<(script|style)\b[^>]*>.*?</\1\s*>"#,
            with: ""
        )
        guard let expression = try? NSRegularExpression(pattern: #"(?s)<[^>]{1,2048}>"#) else {
            return nil
        }

        let range = NSRange(withoutActiveContent.startIndex..., in: withoutActiveContent)
        var output = ""
        var cursor = withoutActiveContent.startIndex
        var recognizedTagCount = 0
        var hasOpenLink = false

        for match in expression.matches(in: withoutActiveContent, range: range) {
            guard let tagRange = Range(match.range, in: withoutActiveContent) else { continue }
            if cursor < tagRange.lowerBound {
                output += decodeEntities(String(withoutActiveContent[cursor..<tagRange.lowerBound]))
            }

            let rawTag = String(withoutActiveContent[tagRange])
            if let replacement = replacement(for: rawTag, hasOpenLink: &hasOpenLink) {
                output += replacement
                recognizedTagCount += 1
            }
            cursor = tagRange.upperBound
        }
        if cursor < withoutActiveContent.endIndex {
            output += decodeEntities(String(withoutActiveContent[cursor...]))
        }

        guard recognizedTagCount > 0 else { return nil }
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func plainText(from source: String) -> String {
        guard let markup = formattedMarkup(from: source) else { return source }
        let document = WallpaperDescriptionParser().parse(markup)
        return document.blocks.compactMap { block in
            guard case let .text(spans) = block else { return nil }
            return spans.map(\.text).joined()
        }
        .joined(separator: "\n")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func replacement(for rawTag: String, hasOpenLink: inout Bool) -> String? {
        var contents = rawTag.dropFirst().dropLast()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let isClosing = contents.hasPrefix("/")
        if isClosing { contents.removeFirst() }
        let name = contents
            .split(whereSeparator: { $0.isWhitespace || $0 == "/" })
            .first?
            .lowercased() ?? ""

        switch name {
        case "b", "strong": return isClosing ? "[/b]" : "[b]"
        case "i", "em": return isClosing ? "[/i]" : "[i]"
        case "u": return isClosing ? "[/u]" : "[u]"
        case "s", "strike", "del": return isClosing ? "[/strike]" : "[strike]"
        case "h1", "h2", "h3": return isClosing ? "[/\(name)]" : "[\(name)]"
        case "h4", "h5", "h6": return isClosing ? "[/b]\n" : "\n[b]"
        case "center": return isClosing ? "[/center]" : "[center]"
        case "br", "hr": return "\n"
        case "p", "div": return "\n"
        // Wallpaper Engine property labels commonly use these presentation
        // wrappers. Keira renders property controls as compact native rows, so
        // retain their text while discarding the HTML-only styling.
        case "span", "small", "sub", "sup": return ""
        case "a":
            if isClosing {
                defer { hasOpenLink = false }
                return hasOpenLink ? "[/url]" : ""
            }
            guard let target = attribute("href", in: rawTag), let url = safeWebURL(target) else {
                return ""
            }
            hasOpenLink = true
            return "[url=\(url.absoluteString)]"
        case "img":
            guard !isClosing,
                  let target = attribute("src", in: rawTag),
                  let url = safeImageURL(target) else { return "" }
            return "[img]\(url.absoluteString)[/img]"
        default:
            // Treat unknown presentation tags as inert wrappers instead of
            // leaking their source into a native control label. Script/style
            // blocks were removed before this point and active links/images
            // still pass the explicit URL policies above.
            return ""
        }
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        let escapedName = NSRegularExpression.escapedPattern(for: name)
        let pattern = #"(?i)\b"# + escapedName + #"\s*=\s*(?:\"([^\"]*)\"|'([^']*)'|([^\s>]+))"#
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(
                in: tag,
                range: NSRange(tag.startIndex..., in: tag)
              ) else { return nil }
        for index in 1..<match.numberOfRanges where match.range(at: index).location != NSNotFound {
            guard let range = Range(match.range(at: index), in: tag) else { continue }
            return decodeEntities(String(tag[range]))
        }
        return nil
    }

    private static func safeWebURL(_ source: String) -> URL? {
        guard let components = normalizedWebComponents(source),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              components.host?.isEmpty == false else { return nil }
        return components.url
    }

    private static func safeImageURL(_ source: String) -> URL? {
        guard var components = normalizedWebComponents(source) else { return nil }
        if components.scheme?.lowercased() == "http" {
            components.scheme = "https"
        }
        guard let url = components.url,
              WallpaperDescriptionRemoteImagePolicy.allows(url) else { return nil }
        return url
    }

    private static func normalizedWebComponents(_ source: String) -> URLComponents? {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { return nil }
        if trimmed.hasPrefix("//") { return URLComponents(string: "https:\(trimmed)") }
        if URLComponents(string: trimmed)?.scheme == nil {
            return URLComponents(string: "https://\(trimmed)")
        }
        return URLComponents(string: trimmed)
    }

    private static func decodeEntities(_ source: String) -> String {
        var value = source
        let entities = [
            "&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">",
            "&quot;": "\"", "&#39;": "'",
        ]
        for (entity, replacement) in entities {
            value = value.replacingOccurrences(of: entity, with: replacement)
        }
        return value
    }

    private static func replacingMatches(in source: String, pattern: String, with replacement: String) -> String {
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return source }
        return expression.stringByReplacingMatches(
            in: source,
            range: NSRange(source.startIndex..., in: source),
            withTemplate: replacement
        )
    }
}
