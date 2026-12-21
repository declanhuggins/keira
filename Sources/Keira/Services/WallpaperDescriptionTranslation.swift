import Foundation

/// Translation can change text only. Link destinations, images and formatting
/// stay in the parsed document and never come from a model response.
extension WallpaperDescriptionDocument {
    private static func translatableLines(_ span: Span) -> [String] {
        guard !span.traits.contains(.code) else { return [] }
        return span.text.components(separatedBy: "\n").compactMap { line in
            let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, text.utf8.count <= 8192,
                  text != span.link?.absoluteString,
                  !text.contains("://"), text.unicodeScalars.contains(where: CharacterSet.letters.contains)
            else { return nil }
            return text
        }
    }

    func translated(target: String, revision: Int,
                    translate: @escaping WallpaperTitleIndex.Translate) async -> Self? {
        var seen: Set<String> = []
        var requests: [WallpaperTranslationRequest] = []
        var bytes = 0
        for case let .text(spans) in blocks {
            for span in spans {
                for text in Self.translatableLines(span) where seen.insert(text).inserted {
                    guard requests.count < 64, bytes + text.utf8.count <= 16384 else { continue }
                    bytes += text.utf8.count
                    requests.append(.init(text: text, target: target, revision: revision))
                }
            }
        }
        guard !requests.isEmpty, !Task.isCancelled else { return nil }
        let replacements = await WallpaperTranslationRequest.results(for: requests, translate: translate)
        guard !replacements.isEmpty, !Task.isCancelled else { return nil }
        var document = self
        var remainingGrowth = 65536
        for index in blocks.indices {
            guard case var .text(spans) = blocks[index] else { continue }
            for i in spans.indices where !spans[i].traits.contains(.code) {
                spans[i].text = spans[i].text.components(separatedBy: "\n").map { line in
                    let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard text != spans[i].link?.absoluteString, let value = replacements[text],
                          let range = line.range(of: text) else { return line }
                    let growth = max(0, value.utf8.count - text.utf8.count)
                    guard growth <= remainingGrowth else { return line }
                    remainingGrowth -= growth
                    return line.replacingCharacters(in: range, with: value)
                }.joined(separator: "\n")
            }
            document.blocks[index] = .text(spans)
        }
        return document
    }
}
