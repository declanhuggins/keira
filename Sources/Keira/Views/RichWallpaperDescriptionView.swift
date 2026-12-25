import AppKit
import CoreGraphics
import SwiftUI

struct RichWallpaperDescriptionView: View {
    let text: String
    let baseDirectoryURL: URL?

    var body: some View {
        let request = DescriptionRequest(text: text, baseDirectoryURL: baseDirectoryURL)
        DescriptionContent(request: request)
            .id(request)
    }
}

private struct DescriptionRequest: Hashable, Sendable {
    let text: String
    let baseDirectoryURL: URL?
}

private struct DescriptionContent: View {
    let request: DescriptionRequest
    @AppStorage("translation.enabled") private var enabled = false
    @AppStorage("translation.target") private var target = "en"
    @AppStorage("translation.revision") private var revision = 0
    @AppStorage(WallpaperTextKind.descriptions.key) private var included = true
    @State private var document: WallpaperDescriptionDocument?
    @State private var translation: (WallpaperTitleIndex.Configuration, WallpaperDescriptionDocument)?
    @State private var showsOriginal = false

    init(request: DescriptionRequest) {
        self.request = request
        // Short plain descriptions (including macOS catalog entries) can be
        // laid out immediately. Keep markup, media and large documents off the
        // main actor, including any path checks the rich parser might perform.
        _document = State(initialValue: WallpaperDescriptionDocument.immediatePlainText(request.text))
    }

    private var configuration: WallpaperTitleIndex.Configuration? {
        guard #available(macOS 26, *), enabled, included else { return nil }
        return .init(target: target, revision: revision)
    }

    var body: some View {
        Group {
            if let document, !document.blocks.isEmpty {
                let translated = translation?.0 == configuration ? translation?.1 : nil
                InspectorSection("About", systemImage: "text.alignleft", actions: {
                    if translated != nil {
                        Spacer(minLength: 4)
                        Button(showsOriginal ? "Show Translation" : "Show Original", systemImage: "translate") {
                            showsOriginal.toggle()
                        }
                        .buttonStyle(.borderless)
                        .font(.callout)
                    }
                }) {
                    DescriptionBlocks(document: showsOriginal ? document : (translated ?? document))
                }
                .task(id: configuration) {
                    showsOriginal = false
                    guard #available(macOS 26, *), let configuration else { return }
                    if translation?.0 == configuration { return }
                    // Avoid starting model work for a selection the user is passing through.
                    do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                    let result = await document.translated(target: configuration.target,
                                                            revision: configuration.revision) {
                        await WallpaperTranslator.shared.translate($0)
                    }
                    guard !Task.isCancelled, let result else { return }
                    translation = (configuration, result)
                }
            } else if document == nil {
                Color.clear.frame(height: 1)
            }
        }
        .task {
            guard document == nil else { return }
            let parseTask = Task.detached(priority: .userInitiated) { [request] in
                WallpaperDescriptionParser(baseDirectoryURL: request.baseDirectoryURL).parse(request.text)
            }
            let parsed = await withTaskCancellationHandler {
                await parseTask.value
            } onCancel: {
                parseTask.cancel()
            }
            guard !Task.isCancelled else { return }
            document = parsed
        }
    }
}

private struct DescriptionBlocks: View {
    let document: WallpaperDescriptionDocument
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isExpanded = false
    @State private var isCollapsing = false
    @State private var previewSize: CGSize?
    @State private var collapsedTextHeights: [Int: CGFloat] = [:]
    @State private var fullTextHeights: [Int: CGFloat] = [:]

    private var showsFullContent: Bool { isExpanded || isCollapsing }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(visibleBlocks(in: document).enumerated()), id: \.offset) { index, block in
                    blockView(block, at: index)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGSize.self, of: \.size) { size in
                if !showsFullContent {
                    previewSize = size
                } else if previewSize?.width != size.width {
                    previewSize = nil
                }
            }
            .frame(height: isCollapsing ? previewSize?.height : nil, alignment: .top)
            .clipped()

            if showsFullContent || isDescriptionTruncated(document) {
                Button(action: toggleExpansion) {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.down")
                            .font(.caption.weight(.semibold))
                            .rotationEffect(.degrees(isExpanded ? 180 : 0))
                            .accessibilityHidden(true)
                        Text(isExpanded ? "Show Less" : "Show More")
                    }
                    .frame(minHeight: 20)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .font(.callout)
                .pointingHandCursor()
                .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
                .accessibilityHint(isExpanded
                    ? "Collapses the wallpaper description"
                    : "Shows the complete wallpaper description")
            }
        }
        .onPreferenceChange(CollapsedDescriptionTextHeightKey.self) { values in
            if !showsFullContent {
                collapsedTextHeights = values
            }
        }
        .onPreferenceChange(FullDescriptionTextHeightKey.self) { values in
            if !showsFullContent {
                fullTextHeights = values
            }
        }
        .onChange(of: document) {
            // A translation can wrap differently from the original.
            if showsFullContent { previewSize = nil }
        }
    }

    private func toggleExpansion() {
        // Keep selectable text and media in place until the closing edge passes
        // them. Dropping the extra blocks up front leaves an empty moving gap.
        let collapsing = isExpanded
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2), completionCriteria: .removed) {
            isCollapsing = isExpanded && !reduceMotion && previewSize != nil
            isExpanded.toggle()
        } completion: {
            if collapsing && !isExpanded { isCollapsing = false }
        }
    }

    private func visibleBlocks(
        in document: WallpaperDescriptionDocument
    ) -> ArraySlice<WallpaperDescriptionDocument.Block> {
        if showsFullContent {
            return document.blocks[...]
        } else {
            let textBlockIndices = Set(document.blocks.indices.filter { index in
                if case .text = document.blocks[index] { return true }
                return false
            })
            let visibleCount = WallpaperDescriptionExpansionMetrics.collapsedVisibleBlockCount(
                blockCount: document.blocks.count,
                textBlockIndices: textBlockIndices,
                collapsedTextHeights: collapsedTextHeights,
                fullTextHeights: fullTextHeights
            )
            let preview = document.blocks.prefix(visibleCount)
            if preview.count < document.blocks.count, case .divider = preview.last {
                return preview.dropLast()
            }
            return preview
        }
    }

    private func isDescriptionTruncated(
        _ document: WallpaperDescriptionDocument
    ) -> Bool {
        WallpaperDescriptionExpansionMetrics.isTruncated(
            blockCount: document.blocks.count,
            collapsedTextHeights: collapsedTextHeights,
            fullTextHeights: fullTextHeights
        )
    }

    @ViewBuilder
    private func blockView(
        _ block: WallpaperDescriptionDocument.Block,
        at index: Int
    ) -> some View {
        switch block {
        case let .text(spans):
            MeasuredDescriptionText(
                text: attributedText(from: spans),
                blockIndex: index,
                alignment: textAlignment(for: spans),
                expanded: showsFullContent
            )
            .frame(maxWidth: .infinity, alignment: frameAlignment(for: spans))
        case let .image(source, link):
            WallpaperDescriptionImageView(source: source, link: link, maximumHeight: showsFullContent ? 280 : 150)
                .id(source)
        case .divider:
            Divider()
        }
    }

    private func attributedText(from spans: [WallpaperDescriptionDocument.Span]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for span in spans {
            var font = baseFont(for: span.traits)
            if span.traits.contains(.italic) || span.traits.contains(.quote) {
                font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
            }
            var attributes: [NSAttributedString.Key: Any] = [.font: font]
            if span.traits.contains(.spoiler) {
                attributes[.backgroundColor] = NSColor.secondaryLabelColor.withAlphaComponent(0.16)
            }
            if let url = span.link { attributes[.link] = url }
            if span.traits.contains(.underline) || span.link != nil {
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
            }
            if span.traits.contains(.strikethrough) {
                attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            }
            result.append(NSAttributedString(string: span.text, attributes: attributes))
        }
        return result
    }

    private func baseFont(for traits: Set<WallpaperDescriptionDocument.Trait>) -> NSFont {
        let weight: NSFont.Weight = traits.contains(.bold) ? .semibold : .regular
        if traits.contains(.heading(1)) { return .systemFont(ofSize: 17, weight: .semibold) }
        if traits.contains(.heading(2)) { return .systemFont(ofSize: 15, weight: .semibold) }
        if traits.contains(.heading(3)) { return .systemFont(ofSize: 13, weight: .semibold) }
        if traits.contains(.code) { return .monospacedSystemFont(ofSize: 12, weight: weight) }
        return .systemFont(ofSize: 12, weight: weight)
    }

    private func textAlignment(for spans: [WallpaperDescriptionDocument.Span]) -> TextAlignment {
        spans.contains { $0.traits.contains(.center) } ? .center : .leading
    }

    private func frameAlignment(for spans: [WallpaperDescriptionDocument.Span]) -> Alignment {
        spans.contains { $0.traits.contains(.center) } ? .center : .leading
    }
}

private struct MeasuredDescriptionText: View {
    let text: NSAttributedString
    let blockIndex: Int
    let alignment: TextAlignment
    let expanded: Bool

    var body: some View {
        WallpaperDescriptionText(
            text: text,
            lineLimit: expanded ? nil : WallpaperDescriptionExpansionMetrics.collapsedLineLimit,
            alignment: alignment
        )
        .fixedSize(horizontal: false, vertical: true)
        // Separate backgrounds keep the full text from stretching the
        // preview's geometry reader to the unabridged height.
        .background {
            GeometryReader { proxy in
                Color.clear.preference(
                    key: CollapsedDescriptionTextHeightKey.self,
                    value: [blockIndex: proxy.size.height]
                )
            }
        }
        .background {
            if !expanded {
                WallpaperDescriptionText(text: text, lineLimit: nil, alignment: alignment)
                    .fixedSize(horizontal: false, vertical: true)
                    .hidden()
                    .accessibilityHidden(true)
                    .background {
                        GeometryReader { proxy in
                            Color.clear.preference(
                                key: FullDescriptionTextHeightKey.self,
                                value: [blockIndex: proxy.size.height]
                            )
                        }
                    }
            }
        }
    }
}

private struct CollapsedDescriptionTextHeightKey: PreferenceKey {
    static let defaultValue: [Int: CGFloat] = [:]

    static func reduce(value: inout [Int: CGFloat], nextValue: () -> [Int: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}

private struct FullDescriptionTextHeightKey: PreferenceKey {
    static let defaultValue: [Int: CGFloat] = [:]

    static func reduce(value: inout [Int: CGFloat], nextValue: () -> [Int: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}

struct WallpaperDescriptionImageView: View {
    let source: WallpaperDescriptionDocument.ImageSource
    let link: URL?
    let maximumHeight: CGFloat
    private let loader: WallpaperDescriptionImageLoader
    private enum Phase {
        case loading
        case loaded(WallpaperDescriptionLoadedImage)
        case failed
    }
    @State private var phase: Phase

    init(
        source: WallpaperDescriptionDocument.ImageSource,
        link: URL?,
        maximumHeight: CGFloat,
        loader: WallpaperDescriptionImageLoader = .shared
    ) {
        self.source = source
        self.link = link
        self.maximumHeight = maximumHeight
        self.loader = loader
        // Show Less removes trailing blocks. On re-expansion, lay out cached
        // badges and GIFs at their real size before SwiftUI starts any tasks.
        _phase = State(initialValue: loader.cachedContent(for: source.url).map(Phase.loaded) ?? .loading)
    }

    var body: some View {
        Group {
            switch phase {
            case let .loaded(content):
                WallpaperDescriptionMedia(
                    content: content, destination: destinationURL, maximumHeight: maximumHeight
                )
            case .failed:
                failureView
            case .loading:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Loading image…").font(.caption).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: source) {
            guard case .loading = phase else { return }
            let content = await loader.content(for: source)
            guard !Task.isCancelled else { return }
            phase = content.map(Phase.loaded) ?? .failed
        }
    }

    private var destinationURL: URL? {
        if let link { return link }
        if case let .remote(url) = source { return url }
        return nil
    }

    @ViewBuilder
    private var failureView: some View {
        if let destinationURL {
            Link(destination: destinationURL) {
                Label(
                    link == nil ? "Image unavailable — Open in Browser" : "Image unavailable — Open Link",
                    systemImage: "photo.badge.exclamationmark"
                )
                    .font(.caption)
            }
            .pointingHandCursor()
        } else {
            Label("Image unavailable", systemImage: "photo.badge.exclamationmark")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// Measure the image before laying out the link. A GIF's native NSImageView
/// otherwise asks for its full pixel size, even in a narrow inspector.
struct WallpaperDescriptionMedia: View {
    let content: WallpaperDescriptionLoadedImage
    let destination: URL?
    let maximumHeight: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let width = CGFloat(content.stillImage.width)
        let ratio = width / CGFloat(content.stillImage.height)
        Color.clear
            .aspectRatio(ratio, contentMode: .fit)
            .frame(maxWidth: min(width, maximumHeight * ratio))
            .fixedSize(horizontal: false, vertical: true)
            .overlay {
                if let destination {
                    Link(destination: destination) { image }
                        .buttonStyle(.plain)
                        .pointingHandCursor()
                        .help("Open in Browser")
                } else {
                    image
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder
    private var image: some View {
        if let data = content.animationData {
            WallpaperDescriptionAnimatedImage(data: data, isPaused: reduceMotion)
        } else {
            Image(content.stillImage, scale: 1, label: Text("Wallpaper description image"))
                .resizable()
                .scaledToFit()
        }
    }
}

struct WallpaperDescriptionText: NSViewRepresentable {
    let text: NSAttributedString
    let lineLimit: Int?
    let alignment: TextAlignment

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> WallpaperDescriptionNativeTextView {
        let textView = WallpaperDescriptionNativeTextView()
        textView.delegate = context.coordinator
        update(textView)
        return textView
    }

    func updateNSView(_ textView: WallpaperDescriptionNativeTextView, context: Context) {
        update(textView)
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        nsView textView: WallpaperDescriptionNativeTextView,
        context: Context
    ) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        return textView.fittingSize(for: width)
    }

    private func update(_ textView: WallpaperDescriptionNativeTextView) {
        let nativeText = NSMutableAttributedString(attributedString: text)
        let fullRange = NSRange(location: 0, length: nativeText.length)
        nativeText.addAttribute(
            .foregroundColor,
            value: NSColor.secondaryLabelColor,
            range: fullRange
        )
        nativeText.enumerateAttribute(.link, in: fullRange) { link, range, _ in
            guard link != nil else { return }
            nativeText.addAttribute(.foregroundColor, value: NSColor.linkColor, range: range)
        }
        nativeText.enumerateAttribute(.backgroundColor, in: fullRange) { background, range, _ in
            guard background != nil else { return }
            nativeText.addAttribute(.foregroundColor, value: NSColor.labelColor, range: range)
        }
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.alignment = alignment == .center ? .center : .left
        nativeText.addAttribute(
            .paragraphStyle,
            value: paragraphStyle,
            range: NSRange(location: 0, length: nativeText.length)
        )
        if !textView.attributedString().isEqual(to: nativeText) {
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            textView.textStorage?.setAttributedString(nativeText)
            textView.invalidateIntrinsicContentSize()
        }
        if let container = textView.textContainer, container.maximumNumberOfLines != (lineLimit ?? 0) {
            container.maximumNumberOfLines = lineLimit ?? 0
            container.lineBreakMode = lineLimit == nil ? .byWordWrapping : .byTruncatingTail
            textView.invalidateIntrinsicContentSize()
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        func textView(
            _ textView: NSTextView,
            clickedOnLink link: Any,
            at charIndex: Int
        ) -> Bool {
            let url: URL?
            switch link {
            case let value as URL: url = value
            case let value as NSURL: url = value as URL
            case let value as String: url = URL(string: value)
            default: url = nil
            }
            guard let url else { return false }
            NSWorkspace.shared.open(url)
            return true
        }
    }
}

final class WallpaperDescriptionNativeTextView: NSTextView {
    // SwiftUI probes several widths before assigning a frame. Share the text
    // storage, but never use the on-screen container to measure those proposals.
    private let measuringLayout = NSLayoutManager()
    private let measuringContainer = NSTextContainer(size: .zero)

    init() {
        let textContainer = NSTextContainer(size: .zero)
        let layoutManager = NSLayoutManager()
        let textStorage = NSTextStorage()
        textStorage.addLayoutManager(layoutManager)
        layoutManager.addTextContainer(textContainer)
        super.init(frame: .zero, textContainer: textContainer)

        drawsBackground = false
        isEditable = false
        isSelectable = true
        isRichText = true
        importsGraphics = false
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        textContainer.widthTracksTextView = true
        isHorizontallyResizable = false
        isVerticallyResizable = false
        textContainer.heightTracksTextView = true
        measuringContainer.lineFragmentPadding = 0
        measuringLayout.addTextContainer(measuringContainer)
        textStorage.addLayoutManager(measuringLayout)
        focusRingType = .none
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    func fittingSize(for width: CGFloat) -> CGSize {
        guard let textContainer else { return CGSize(width: width, height: 1) }
        measuringContainer.containerSize = CGSize(width: width, height: .greatestFiniteMagnitude)
        measuringLayout.ensureLayout(for: measuringContainer)
        var height = measuringLayout.usedRect(for: measuringContainer).height
        if textContainer.maximumNumberOfLines > 0 {
            // Use the complete layout: a truncated final fragment can include
            // hidden glyphs. Trim only empty lines at the end of the preview.
            let source = string as NSString
            var line = 0
            let visible = measuringLayout.glyphRange(for: measuringContainer)
            measuringLayout.enumerateLineFragments(forGlyphRange: visible) { _, used, _, glyphs, stop in
                let chars = self.measuringLayout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
                if source.rangeOfCharacter(from: .whitespacesAndNewlines.inverted, range: chars).location != NSNotFound {
                    height = used.maxY
                }
                line += 1
                if line == textContainer.maximumNumberOfLines { stop.pointee = true }
            }
        }
        return CGSize(width: width, height: max(1, ceil(height)))
    }
}

private extension View {
    func pointingHandCursor() -> some View {
        overlay(PointingHandCursorRegion())
    }
}

private struct PointingHandCursorRegion: NSViewRepresentable {
    func makeNSView(context: Context) -> PointingHandCursorRegionView {
        PointingHandCursorRegionView()
    }

    func updateNSView(_ nsView: PointingHandCursorRegionView, context: Context) {}
}

final class PointingHandCursorRegionView: NSView {
    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func setFrameSize(_ newSize: NSSize) {
        let sizeChanged = frame.size != newSize
        super.setFrameSize(newSize)
        if sizeChanged {
            window?.invalidateCursorRects(for: self)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.invalidateCursorRects(for: self)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

struct WallpaperDescriptionAnimatedImage: NSViewRepresentable {
    let data: Data
    let isPaused: Bool

    func makeNSView(context: Context) -> WallpaperDescriptionAnimatedImageView {
        let imageView = WallpaperDescriptionAnimatedImageView()
        imageView.setImageData(data)
        imageView.setPlaybackPaused(isPaused)
        return imageView
    }

    func updateNSView(_ imageView: WallpaperDescriptionAnimatedImageView, context: Context) {
        imageView.setImageData(data)
        imageView.setPlaybackPaused(isPaused)
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        nsView: WallpaperDescriptionAnimatedImageView,
        context: Context
    ) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height,
              width.isFinite, height.isFinite else { return nil }
        return CGSize(width: width, height: height)
    }

    static func dismantleNSView(
        _ imageView: WallpaperDescriptionAnimatedImageView,
        coordinator: Void
    ) {
        imageView.stopAnimating()
    }
}

final class WallpaperDescriptionAnimatedImageView: NSImageView {
    private var sourceData: Data?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        imageFrameStyle = .none
        imageAlignment = .alignCenter
        imageScaling = .scaleProportionallyUpOrDown
        animates = true
        setAccessibilityLabel("Wallpaper description image")
    }

    convenience init() {
        self.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    func setImageData(_ data: Data) {
        guard sourceData != data else { return }
        sourceData = data
        image = NSImage(data: data)
    }

    func setPlaybackPaused(_ isPaused: Bool) {
        animates = !isPaused
    }

    func stopAnimating() {
        animates = false
        image = nil
        sourceData = nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}
