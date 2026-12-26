import SwiftUI

struct KeiraMediaBadgeDescriptor {
    let title: String
    let systemImage: String
    var tint: Color = .white
}

enum KeiraMediaTileProminence {
    case standard
    case hero
}

/// A width-constrained version of Keira Desktop's square library card.
///
/// The exact square supplied by `GeometryReader` is intentional. A resizable
/// image given only a height can return its source aspect ratio as an ideal
/// width and make a vertical ScrollView wider than the device. Every artwork
/// surface in the mobile library flows through this component instead.
struct KeiraMediaTile<Artwork: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String
    let source: String?
    let leadingBadge: KeiraMediaBadgeDescriptor?
    let trailingBadge: KeiraMediaBadgeDescriptor?
    let prominence: KeiraMediaTileProminence
    private let artwork: Artwork

    init(
        title: String,
        source: String? = nil,
        leadingBadge: KeiraMediaBadgeDescriptor? = nil,
        trailingBadge: KeiraMediaBadgeDescriptor? = nil,
        prominence: KeiraMediaTileProminence = .standard,
        @ViewBuilder artwork: () -> Artwork
    ) {
        self.title = title
        self.source = source
        self.leadingBadge = leadingBadge
        self.trailingBadge = trailingBadge
        self.prominence = prominence
        self.artwork = artwork()
    }

    var body: some View {
        GeometryReader { geometry in
            let length = min(geometry.size.width, geometry.size.height)
            let contentWidth = max(0, length - 24)

            ZStack {
                artwork
                    .frame(width: length, height: length)
                    .clipped()

                LinearGradient(
                    colors: [.clear, .black.opacity(0.08), .black.opacity(0.84)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .allowsHitTesting(false)

                VStack(alignment: .leading, spacing: 7) {
                    HStack(alignment: .top, spacing: 8) {
                        if let leadingBadge {
                            KeiraMediaBadge(descriptor: leadingBadge)
                        }
                        Spacer(minLength: 0)
                        if let trailingBadge {
                            KeiraMediaBadge(descriptor: trailingBadge)
                        }
                    }
                    .frame(width: contentWidth)

                    Spacer(minLength: 0)

                    if let source, !source.isEmpty, !dynamicTypeSize.isAccessibilitySize {
                        Text(source.uppercased())
                            .font(.caption2.weight(.bold))
                            .tracking(0.35)
                            .foregroundStyle(.white.opacity(0.72))
                            .lineLimit(1)
                    }

                    Text(title)
                        .font(titleFont)
                        .foregroundStyle(.white)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 2)
                        .truncationMode(.tail)
                        .multilineTextAlignment(.leading)
                        .frame(width: contentWidth, alignment: .leading)
                }
                .padding(12)
                .frame(width: length, height: length, alignment: .leading)
            }
            .frame(width: length, height: length)
            .clipShape(tileShape)
            .overlay {
                tileShape
                    .strokeBorder(.white.opacity(0.16), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(0.14), radius: 8, y: 4)
            .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
        }
        .aspectRatio(1, contentMode: .fit)
        .contentShape(tileShape)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }

    private var titleFont: Font {
        switch prominence {
        case .standard: .subheadline.weight(.semibold)
        case .hero: .system(.title2, design: .rounded, weight: .bold)
        }
    }

    private var tileShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: KeiraTheme.cardCornerRadius, style: .continuous)
    }

    private var accessibilityLabel: String {
        [title, source, leadingBadge?.title, trailingBadge?.title]
            .compactMap { $0 }
            .joined(separator: ", ")
    }
}

struct KeiraMediaBadge: View {
    let descriptor: KeiraMediaBadgeDescriptor

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Label(descriptor.title, systemImage: descriptor.systemImage)
            Image(systemName: descriptor.systemImage)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(descriptor.tint)
        .lineLimit(1)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(descriptor.tint.opacity(0.28), lineWidth: 0.5)
        }
        .accessibilityLabel(descriptor.title)
    }
}

/// Desktop-inspector-style artwork and identity block used on selected items.
/// Library tiles stay visually quiet; richer metadata belongs on this screen.
struct KeiraDetailHero<Artwork: View>: View {
    let title: String
    let metadata: [(String, String)]
    private let artwork: Artwork

    init(
        title: String,
        metadata: [(String, String)] = [],
        @ViewBuilder artwork: () -> Artwork
    ) {
        self.title = title
        self.metadata = metadata
        self.artwork = artwork()
    }

    var body: some View {
        VStack(spacing: 16) {
            artwork
                .frame(maxWidth: .infinity)
                .aspectRatio(1, contentMode: .fill)
                .clipped()
                .clipShape(RoundedRectangle(
                    cornerRadius: KeiraTheme.cardCornerRadius,
                    style: .continuous
                ))
                .overlay {
                    RoundedRectangle(cornerRadius: KeiraTheme.cardCornerRadius, style: .continuous)
                        .strokeBorder(.white.opacity(0.16), lineWidth: 1)
                }

            Text(title)
                .font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .fixedSize(horizontal: false, vertical: true)

            if !metadata.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(metadata.enumerated()), id: \.offset) { _, value in
                            Label(value.0, systemImage: value.1)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 11)
                                .padding(.vertical, 7)
                                .background(.thinMaterial, in: Capsule())
                        }
                    }
                    .padding(.horizontal, 1)
                }
            }
        }
    }
}

struct KeiraSectionHeader: View {
    let title: String
    var subtitle: String?
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                heading
                Spacer(minLength: 12)
                actionButton
            }
            VStack(alignment: .leading, spacing: 8) {
                heading
                actionButton
            }
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.title2.bold())
            if let subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var actionButton: some View {
        if let actionTitle, let action {
            Button(actionTitle, action: action)
                .font(.subheadline.weight(.semibold))
        }
    }
}

struct KeiraFilterControlLabel: View {
    let eyebrow: String
    let title: String
    let systemImage: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(KeiraTheme.auroraCyan)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(eyebrow.uppercased())
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.up.chevron.down")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .keiraGlass(cornerRadius: 17, interactive: true)
        .contentShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
    }
}

struct KeiraGlassControlGroup<Content: View>: View {
    private let spacing: CGFloat
    private let content: Content

    init(spacing: CGFloat = 10, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    @ViewBuilder
    var body: some View {
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

struct KeiraTileButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.985 : 1)
            .brightness(configuration.isPressed ? -0.035 : 0)
            .animation(
                reduceMotion ? nil : .easeOut(duration: 0.12),
                value: configuration.isPressed
            )
    }
}

/// A compact action that floats over media artwork without sacrificing the
/// recommended touch target. The visible glass circle is intentionally smaller
/// than its 48-point interactive frame.
struct KeiraCardActionButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var tint: Color = KeiraTheme.motionViolet

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.headline, design: .rounded, weight: .bold))
            .foregroundStyle(.white.opacity(isEnabled ? 1 : 0.68))
            .frame(width: 40, height: 40)
            .background(.ultraThinMaterial, in: Circle())
            .overlay {
                ZStack {
                    Circle()
                        .fill(tint.opacity(isEnabled ? 0.24 : 0.08))
                    Circle()
                        .strokeBorder(.white.opacity(0.28), lineWidth: 0.75)
                }
            }
            .shadow(color: .black.opacity(0.28), radius: 8, y: 3)
            .frame(width: 48, height: 48)
            .contentShape(Circle())
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.92 : 1)
            .animation(
                reduceMotion ? nil : .easeOut(duration: 0.12),
                value: configuration.isPressed
            )
    }
}

extension WallpaperKind {
    var keiraSystemImage: String {
        switch self {
        case .scene: "sparkles.rectangle.stack"
        case .web: "globe"
        case .video: "play.rectangle.fill"
        case .image: "photo"
        case .application: "app.badge"
        case .unknown: "rectangle.stack"
        }
    }
}

extension SteamWorkshopMetadata {
    var keiraInferredKind: WallpaperKind {
        inferredKind
    }
}

#Preview("Keira square media tile") {
    KeiraMediaTile(
        title: "A moving world with a title that wraps safely",
        source: "Keira Library",
        leadingBadge: .init(title: "Scene", systemImage: "sparkles.rectangle.stack"),
        trailingBadge: .init(title: "Favorite", systemImage: "heart.fill", tint: .pink)
    ) {
        ArtworkPlaceholder(kind: .scene)
    }
    .frame(width: 220)
    .padding()
    .background(AuroraBackdrop(intensity: 0.4))
}

#Preview("Keira tile — Accessibility text") {
    KeiraMediaTile(
        title: "A long wallpaper title stays inside its square artwork tile",
        source: "Steam Workshop",
        leadingBadge: .init(title: "Video", systemImage: "play.rectangle.fill"),
        trailingBadge: .init(title: "Favorite", systemImage: "heart.fill", tint: .pink)
    ) {
        ArtworkPlaceholder(kind: .video)
    }
    .frame(width: 300)
    .padding()
    .environment(\.dynamicTypeSize, .accessibility3)
    .background(AuroraBackdrop(intensity: 0.4))
}
