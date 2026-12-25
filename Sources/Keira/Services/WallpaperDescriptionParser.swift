import Darwin
import Foundation

struct WallpaperDescriptionDocument: Equatable, Sendable {
    enum Trait: Hashable, Sendable {
        case bold
        case italic
        case underline
        case strikethrough
        case heading(Int)
        case quote
        case code
        case spoiler
        case center
    }

    struct Span: Equatable, Sendable {
        var text: String
        var traits: Set<Trait>
        var link: URL?
    }

    enum ImageSource: Equatable, Sendable, Hashable {
        case remote(URL)
        case local(URL)

        var url: URL {
            switch self {
            case let .remote(url), let .local(url): url
            }
        }
    }

    enum Block: Equatable, Sendable {
        case text([Span])
        case image(ImageSource, link: URL?)
        case divider
    }

    var blocks: [Block]

    static func immediatePlainText(_ text: String) -> Self? {
        guard text.utf8.prefix(513).count <= 512, !text.contains("[") else { return nil }
        return WallpaperDescriptionParser().parse(text)
    }
}

enum WallpaperDescriptionRemoteImagePolicy {
    static func allows(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              url.user == nil,
              url.password == nil,
              let rawHost = url.host,
              !rawHost.isEmpty else { return false }

        let host = canonicalHost(rawHost)
        guard !host.isEmpty, !isLocalHostName(host) else { return false }

        if let address = ipv4Address(host) {
            return isGlobalIPv4(address)
        }
        if let address = ipv6Address(host) {
            return isGlobalIPv6(address)
        }

        // Single-label names are resolved through local search domains on many
        // networks. Never let untrusted Workshop metadata probe those names.
        return host.contains(".")
    }

    /// Performs the DNS half of the policy immediately before URLSession is
    /// allowed to issue a request. Every resolved address must be globally
    /// routable; a mixed public/private answer is rejected as a whole.
    static func allowsResolvedTarget(_ url: URL) -> Bool {
        guard allows(url), let rawHost = url.host else { return false }
        let host = canonicalHost(rawHost)
        if ipv4Address(host) != nil || ipv6Address(host) != nil {
            return true
        }
        return resolvedAddressesAreGlobal(host)
    }

    private static func canonicalHost(_ host: String) -> String {
        var value = host.lowercased()
        while value.hasSuffix(".") {
            value.removeLast()
        }
        return value
    }

    private static func isLocalHostName(_ host: String) -> Bool {
        let localSuffixes = ["localhost", "local", "localdomain", "lan", "home", "internal"]
        return localSuffixes.contains { suffix in
            host == suffix || host.hasSuffix(".\(suffix)")
        }
    }

    private static func ipv4Address(_ host: String) -> in_addr? {
        var address = in_addr()
        let result = host.withCString { inet_aton($0, &address) }
        return result == 1 ? address : nil
    }

    private static func ipv6Address(_ host: String) -> in6_addr? {
        // URL.host decodes an RFC 6874 zone identifier. Strip it before
        // parsing; the resulting link-local address is rejected below.
        let addressText = host.split(separator: "%", maxSplits: 1).first.map(String.init) ?? host
        var address = in6_addr()
        let result = addressText.withCString { inet_pton(AF_INET6, $0, &address) }
        return result == 1 ? address : nil
    }

    private static func isGlobalIPv4(_ address: in_addr) -> Bool {
        let value = UInt32(bigEndian: address.s_addr)
        let first = UInt8((value >> 24) & 0xff)
        let second = UInt8((value >> 16) & 0xff)
        let third = UInt8((value >> 8) & 0xff)

        if first == 0 || first == 10 || first == 127 || first >= 224 { return false }
        if first == 100, (64 ... 127).contains(second) { return false }
        if first == 169, second == 254 { return false }
        if first == 172, (16 ... 31).contains(second) { return false }
        if first == 192, second == 0, third == 0 { return false }
        if first == 192, second == 0, third == 2 { return false }
        if first == 192, second == 88, third == 99 { return false }
        if first == 192, second == 168 { return false }
        if first == 198, (second == 18 || second == 19) { return false }
        if first == 198, second == 51, third == 100 { return false }
        if first == 203, second == 0, third == 113 { return false }
        return true
    }

    private static func isGlobalIPv6(_ address: in6_addr) -> Bool {
        let bytes = withUnsafeBytes(of: address) { Array($0.prefix(16)) }
        guard bytes.count == 16 else { return false }

        // Only global-unicast 2000::/3 is eligible. Exclude special-purpose
        // ranges inside it: 2001:0000::/23, documentation, 6to4, and 3fff::/20.
        guard bytes[0] & 0xe0 == 0x20 else { return false }
        if bytes[0] == 0x20, bytes[1] == 0x01, bytes[2] <= 0x01 { return false }
        if bytes[0] == 0x20, bytes[1] == 0x01, bytes[2] == 0x0d, bytes[3] == 0xb8 { return false }
        if bytes[0] == 0x20, bytes[1] == 0x02 { return false }
        if bytes[0] == 0x3f, bytes[1] == 0xff, bytes[2] & 0xf0 == 0 { return false }
        return true
    }

    private static func resolvedAddressesAreGlobal(_ host: String) -> Bool {
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, nil, &result) == 0, let result else { return false }
        defer { freeaddrinfo(result) }

        var foundAddress = false
        var cursor: UnsafeMutablePointer<addrinfo>? = result
        while let current = cursor {
            let info = current.pointee
            cursor = info.ai_next
            guard let socketAddress = info.ai_addr else { continue }

            switch info.ai_family {
            case AF_INET:
                foundAddress = true
                let address = UnsafeRawPointer(socketAddress)
                    .assumingMemoryBound(to: sockaddr_in.self)
                    .pointee.sin_addr
                guard isGlobalIPv4(address) else { return false }
            case AF_INET6:
                foundAddress = true
                let address = UnsafeRawPointer(socketAddress)
                    .assumingMemoryBound(to: sockaddr_in6.self)
                    .pointee.sin6_addr
                guard isGlobalIPv6(address) else { return false }
            default:
                break
            }
        }
        return foundAddress
    }
}

/// Parses a deliberately small, inert subset of Steam-style BBCode. It never
/// creates an HTML/WebView surface, so unknown tags and HTML remain plain text.
struct WallpaperDescriptionParser: Sendable {
    static let maximumSourceCharacters = 64_000
    static let maximumNestingDepth = 64
    static let maximumImageBlocks = 16

    fileprivate struct Style {
        var traits: Set<WallpaperDescriptionDocument.Trait> = []
        var link: URL?
    }

    private struct Frame {
        let tag: String
        let previousStyle: Style
    }

    private struct Tag {
        let name: String
        let value: String?
        let isClosing: Bool
    }

    private struct ListState {
        let isOrdered: Bool
        var nextIndex = 1
    }

    private let baseDirectoryURL: URL?

    init(baseDirectoryURL: URL? = nil) {
        self.baseDirectoryURL = baseDirectoryURL
    }

    func parse(_ input: String) -> WallpaperDescriptionDocument {
        let boundedPrefix = input.prefix(Self.maximumSourceCharacters + 1)
        let wasTruncated = boundedPrefix.count > Self.maximumSourceCharacters
        let source = wasTruncated
            ? String(boundedPrefix.dropLast())
            : input
        let builder = Builder()
        var style = Style()
        var frames: [Frame] = []
        var listStates: [ListState] = []
        var imageBlockCount = 0
        var cursor = source.startIndex

        while cursor < source.endIndex {
            // Description parsing normally runs in a utility task. Respecting
            // cancellation prevents rapid selection or compact/full swaps from
            // leaving superseded Workshop descriptions competing for CPU.
            guard !Task.isCancelled else { break }
            guard let openingBracket = source[cursor...].firstIndex(of: "[") else {
                builder.append(String(source[cursor...]), style: style)
                break
            }
            if cursor < openingBracket {
                builder.append(String(source[cursor..<openingBracket]), style: style)
            }
            guard let closingBracket = source[openingBracket...].firstIndex(of: "]") else {
                builder.append(String(source[openingBracket...]), style: style)
                break
            }

            let afterTag = source.index(after: closingBracket)
            let rawTag = String(source[openingBracket..<afterTag])
            let contents = String(source[source.index(after: openingBracket)..<closingBracket])
            guard let tag = Self.parseTag(contents) else {
                builder.append(rawTag, style: style, detectsBareLinks: false)
                cursor = afterTag
                continue
            }

            if !tag.isClosing, tag.name == "code" || tag.name == "noparse" {
                let closingText = "[/\(tag.name)]"
                guard let closingRange = source.range(
                    of: closingText,
                    options: .caseInsensitive,
                    range: afterTag..<source.endIndex
                ) else {
                    builder.append(rawTag, style: style, detectsBareLinks: false)
                    cursor = afterTag
                    continue
                }
                let contents = String(source[afterTag..<closingRange.lowerBound])
                var literalStyle = style
                if tag.name == "code" {
                    literalStyle.traits.insert(.code)
                }
                builder.append(contents, style: literalStyle, detectsBareLinks: false)
                cursor = closingRange.upperBound
                continue
            }

            if !tag.isClosing, tag.name == "img" {
                guard let closingRange = source.range(
                    of: "[/img]",
                    options: .caseInsensitive,
                    range: afterTag..<source.endIndex
                ) else {
                    builder.append(rawTag, style: style, detectsBareLinks: false)
                    cursor = afterTag
                    continue
                }
                let imageText = String(source[afterTag..<closingRange.lowerBound])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if let imageSource = safeImageSource(imageText),
                   imageBlockCount < Self.maximumImageBlocks {
                    builder.appendImage(imageSource, link: style.link)
                    imageBlockCount += 1
                } else {
                    builder.append(
                        imageBlockCount >= Self.maximumImageBlocks
                            ? "[Additional image omitted]"
                            : rawTag + String(source[afterTag..<closingRange.upperBound]),
                        style: style,
                        detectsBareLinks: false
                    )
                }
                cursor = closingRange.upperBound
                continue
            }

            if !tag.isClosing, tag.name == "url", tag.value == nil {
                guard let closingRange = source.range(
                    of: "[/url]",
                    options: .caseInsensitive,
                    range: afterTag..<source.endIndex
                ) else {
                    builder.append(rawTag, style: style, detectsBareLinks: false)
                    cursor = afterTag
                    continue
                }
                let label = String(source[afterTag..<closingRange.lowerBound])
                if let link = Self.safeLink(label.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    var linkedStyle = style
                    linkedStyle.link = link
                    builder.append(label, style: linkedStyle, detectsBareLinks: false)
                } else {
                    builder.append(
                        rawTag + String(source[afterTag..<closingRange.upperBound]),
                        style: style,
                        detectsBareLinks: false
                    )
                }
                cursor = closingRange.upperBound
                continue
            }

            if tag.isClosing, tag.name == "hr" {
                // Steam documents horizontal rules as [hr][/hr]. The opening
                // tag emitted the divider, so the paired close is a no-op.
                cursor = afterTag
                continue
            }

            if tag.isClosing {
                guard let frame = frames.last, frame.tag == tag.name else {
                    builder.append(rawTag, style: style, detectsBareLinks: false)
                    cursor = afterTag
                    continue
                }
                frames.removeLast()
                style = frame.previousStyle
                if tag.name == "list" || tag.name == "olist" {
                    _ = listStates.popLast()
                }
                if Self.blockLikeTags.contains(tag.name) {
                    builder.appendLineBreakIfNeeded(style: style)
                }
                cursor = afterTag
                continue
            }

            switch tag.name {
            case "br":
                builder.append("\n", style: style, detectsBareLinks: false)
            case "hr":
                builder.appendDivider()
            case "*":
                if let listIndex = listStates.indices.last {
                    if listStates[listIndex].isOrdered {
                        let marker = "\(listStates[listIndex].nextIndex). "
                        listStates[listIndex].nextIndex += 1
                        builder.appendListItem(marker: marker, style: style)
                    } else {
                        builder.appendListItem(marker: "• ", style: style)
                    }
                } else {
                    builder.appendListItem(marker: "• ", style: style)
                }
            case "b", "i", "u", "strike", "spoiler", "center", "h1", "h2", "h3",
                 "quote", "list", "olist", "table", "tr", "th", "td", "url":
                guard tag.name != "url" || Self.safeLink(tag.value ?? "") != nil else {
                    builder.append(rawTag, style: style, detectsBareLinks: false)
                    cursor = afterTag
                    continue
                }
                if Self.blockLikeTags.contains(tag.name) {
                    builder.appendLineBreakIfNeeded(style: style)
                    if tag.name == "quote" {
                        if let author = tag.value?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !author.isEmpty {
                            builder.append("\(author) wrote:\n", style: style, detectsBareLinks: false)
                        }
                        builder.append("▎ ", style: style, detectsBareLinks: false)
                    }
                }
                if tag.name == "th" || tag.name == "td" {
                    builder.appendTableCellSeparatorIfNeeded(style: style)
                }
                guard frames.count < Self.maximumNestingDepth else {
                    builder.append(rawTag, style: style, detectsBareLinks: false)
                    cursor = afterTag
                    continue
                }
                frames.append(Frame(tag: tag.name, previousStyle: style))
                Self.apply(tag, to: &style)
                if tag.name == "list" || tag.name == "olist" {
                    listStates.append(ListState(isOrdered: tag.name == "olist"))
                }
            default:
                builder.append(rawTag, style: style, detectsBareLinks: false)
            }
            cursor = afterTag
        }

        if wasTruncated {
            builder.append("\n…", style: Style(), detectsBareLinks: false)
        }

        return WallpaperDescriptionDocument(blocks: builder.finish())
    }

    private func safeImageSource(_ value: String) -> WallpaperDescriptionDocument.ImageSource? {
        guard !value.isEmpty else { return nil }
        if let url = URL(string: value), url.scheme != nil {
            guard WallpaperDescriptionRemoteImagePolicy.allows(url) else { return nil }
            return .remote(url)
        }

        guard let baseDirectoryURL,
              !value.hasPrefix("/"),
              !value.hasPrefix("~") else { return nil }
        let base = baseDirectoryURL.standardizedFileURL.resolvingSymlinksInPath()
        let candidate = base.appendingPathComponent(value)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let basePath = base.path.hasSuffix("/") ? base.path : base.path + "/"
        guard candidate.path.hasPrefix(basePath) else { return nil }
        return .local(candidate)
    }

    private static func apply(_ tag: Tag, to style: inout Style) {
        switch tag.name {
        case "b": style.traits.insert(.bold)
        case "i": style.traits.insert(.italic)
        case "u": style.traits.insert(.underline)
        case "strike": style.traits.insert(.strikethrough)
        case "spoiler": style.traits.insert(.spoiler)
        case "center": style.traits.insert(.center)
        case "h1": style.traits.insert(.heading(1))
        case "h2": style.traits.insert(.heading(2))
        case "h3": style.traits.insert(.heading(3))
        case "quote": style.traits.insert(.quote)
        case "url": style.link = safeLink(tag.value ?? "")
        default: break
        }
    }

    private static func safeLink(_ value: String) -> URL? {
        var normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.count >= 2,
           let first = normalized.first,
           let last = normalized.last,
           (first == "\"" && last == "\"") || (first == "'" && last == "'") {
            normalized.removeFirst()
            normalized.removeLast()
        }
        guard !normalized.isEmpty,
              !normalized.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { return nil }

        let candidate: String
        if URLComponents(string: normalized)?.scheme == nil {
            candidate = normalized.hasPrefix("//")
                ? "https:\(normalized)"
                : "https://\(normalized)"
        } else {
            candidate = normalized
        }

        guard let components = URLComponents(string: candidate),
              let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = components.host,
              !host.isEmpty else { return nil }
        return components.url
    }

    private static func parseTag(_ source: String) -> Tag? {
        var normalized = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return nil }
        if normalized.hasSuffix("/") {
            normalized.removeLast()
            normalized = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let isClosing = normalized.hasPrefix("/")
        if isClosing {
            normalized.removeFirst()
            normalized = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let assignmentIndex = normalized.firstIndex(of: "=")
        let nameSection = assignmentIndex.map { normalized[..<$0] } ?? normalized[...]
        let nameToken = nameSection.split(whereSeparator: \.isWhitespace).first ?? ""
        var name = String(nameToken).lowercased()
        guard !name.isEmpty else { return nil }
        if name == "s" { name = "strike" }
        let value = assignmentIndex.map { index in
            String(normalized[normalized.index(after: index)...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return Tag(name: name, value: value, isClosing: isClosing)
    }

    private static let blockLikeTags: Set<String> = [
        "h1", "h2", "h3", "center", "quote", "list", "olist", "table", "tr",
    ]
}

private final class Builder {
    typealias Document = WallpaperDescriptionDocument

    private static let maximumBlocks = 256
    private static let maximumSpans = 2_048

    private var blocks: [Document.Block] = []
    private var spans: [Document.Span] = []
    private var didOmitContent = false
    private let linkDetector = try? NSDataDetector(
        types: NSTextCheckingResult.CheckingType.link.rawValue
    )

    func append(
        _ text: String,
        style: WallpaperDescriptionParser.Style,
        detectsBareLinks: Bool = true
    ) {
        guard !text.isEmpty else { return }
        guard detectsBareLinks, style.link == nil, !style.traits.contains(.code), let linkDetector else {
            appendSpan(text, style: style)
            return
        }

        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        var cursor = text.startIndex
        for match in linkDetector.matches(in: text, options: [], range: fullRange) {
            guard let range = Range(match.range, in: text),
                  let url = match.url,
                  let safeURL = safeDetectedLink(url) else { continue }
            if cursor < range.lowerBound {
                appendSpan(String(text[cursor..<range.lowerBound]), style: style)
            }
            var linkedStyle = style
            linkedStyle.link = safeURL
            appendSpan(String(text[range]), style: linkedStyle)
            cursor = range.upperBound
        }
        if cursor < text.endIndex {
            appendSpan(String(text[cursor...]), style: style)
        }
    }

    func appendLineBreakIfNeeded(style: WallpaperDescriptionParser.Style) {
        guard !isAtLineStart else { return }
        append("\n", style: style, detectsBareLinks: false)
    }

    func appendListItem(marker: String, style: WallpaperDescriptionParser.Style) {
        appendLineBreakIfNeeded(style: style)
        append(marker, style: style, detectsBareLinks: false)
    }

    func appendTableCellSeparatorIfNeeded(style: WallpaperDescriptionParser.Style) {
        guard !isAtLineStart else { return }
        append("\t", style: style, detectsBareLinks: false)
    }

    func appendImage(_ source: Document.ImageSource, link: URL?) {
        flushText()
        appendBlock(.image(source, link: link))
    }

    func appendDivider() {
        flushText()
        appendBlock(.divider)
    }

    func finish() -> [Document.Block] {
        flushText()
        if didOmitContent {
            let marker = Document.Span(text: "\n…", traits: [], link: nil)
            if blocks.count < Self.maximumBlocks {
                blocks.append(.text([marker]))
            } else if !blocks.isEmpty {
                blocks[blocks.index(before: blocks.endIndex)] = .text([marker])
            } else {
                blocks.append(.text([marker]))
            }
        }
        return blocks
    }

    private var isAtLineStart: Bool {
        guard let last = spans.last?.text.last else { return true }
        return last == "\n"
    }

    private func appendSpan(_ text: String, style: WallpaperDescriptionParser.Style) {
        guard !text.isEmpty else { return }
        if let lastIndex = spans.indices.last,
           spans[lastIndex].traits == style.traits,
           spans[lastIndex].link == style.link {
            spans[lastIndex].text += text
        } else if spans.count < Self.maximumSpans {
            spans.append(Document.Span(text: text, traits: style.traits, link: style.link))
        } else {
            didOmitContent = true
        }
    }

    private func flushText() {
        // Block spacing belongs to the layout. A newline between two images
        // must not consume a preview slot or create an empty paragraph.
        while let first = spans.first, !first.traits.contains(.code) {
            let trimmed = first.text.drop(while: \.isWhitespace)
            if !trimmed.isEmpty {
                spans[0].text = String(trimmed)
                break
            }
            spans.removeFirst()
        }
        while let last = spans.last, !last.traits.contains(.code) {
            if let end = last.text.lastIndex(where: { !$0.isWhitespace }) {
                spans[spans.count - 1].text = String(last.text[...end])
                break
            }
            spans.removeLast()
        }
        guard !spans.isEmpty else { return }
        appendBlock(.text(spans))
        spans.removeAll(keepingCapacity: true)
    }

    private func appendBlock(_ block: Document.Block) {
        guard blocks.count < Self.maximumBlocks else {
            didOmitContent = true
            return
        }
        blocks.append(block)
    }

    private func safeDetectedLink(_ url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              url.host != nil else { return nil }
        return url
    }
}
