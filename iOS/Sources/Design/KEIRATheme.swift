import SwiftUI

enum KEIRATheme {
    static let thresholdInk = Color(red: 8 / 255, green: 10 / 255, blue: 36 / 255)
    static let otherworldIndigo = Color(red: 23 / 255, green: 20 / 255, blue: 72 / 255)
    static let auroraCyan = Color(red: 87 / 255, green: 231 / 255, blue: 242 / 255)
    static let motionViolet = Color(red: 107 / 255, green: 117 / 255, blue: 255 / 255)
    static let auroraOrchid = Color(red: 183 / 255, green: 90 / 255, blue: 243 / 255)
    static let hearthCopper = Color(red: 255 / 255, green: 128 / 255, blue: 105 / 255)
    static let pathGold = Color(red: 255 / 255, green: 191 / 255, blue: 117 / 255)
    static let standingStone = Color(red: 220 / 255, green: 229 / 255, blue: 255 / 255)

    static let pageInset: CGFloat = 18
    static let sectionSpacing: CGFloat = 28
    static let gridSpacing: CGFloat = 14
    static let cardCornerRadius: CGFloat = 18
    static let panelCornerRadius: CGFloat = 22
    static let compactTileLength: CGFloat = 174
}

struct AuroraBackdrop: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var intensity: Double = 1

    @ViewBuilder
    var body: some View {
        Group {
            if reduceMotion {
                mesh(phase: 0.5)
            } else {
                TimelineView(.animation(minimumInterval: 1 / 24)) { timeline in
                    mesh(phase: Float(timeline.date.timeIntervalSinceReferenceDate
                        .truncatingRemainder(dividingBy: 18) / 18))
                }
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    private func mesh(phase: Float) -> some View {
        MeshGradient(
            width: 3,
            height: 3,
            points: [
                [0, 0], [0.5, 0], [1, 0],
                [0, 0.5], [0.42 + 0.08 * sin(phase * .pi * 2), 0.46], [1, 0.5],
                [0, 1], [0.55, 1], [1, 1],
            ],
            colors: [
                KEIRATheme.thresholdInk,
                KEIRATheme.otherworldIndigo,
                KEIRATheme.thresholdInk,
                KEIRATheme.otherworldIndigo,
                KEIRATheme.motionViolet.opacity(0.74 * intensity),
                KEIRATheme.auroraOrchid.opacity(0.52 * intensity),
                KEIRATheme.thresholdInk,
                KEIRATheme.auroraCyan.opacity(0.38 * intensity),
                KEIRATheme.thresholdInk,
            ],
            background: KEIRATheme.thresholdInk,
            smoothsColors: true
        )
        .overlay {
            LinearGradient(
                colors: [.clear, KEIRATheme.thresholdInk.opacity(0.72)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }
}

extension View {
    @ViewBuilder
    func keiraGlass(
        cornerRadius: CGFloat = KEIRATheme.cardCornerRadius,
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        if #available(iOS 26, *) {
            glassEffect(
                .regular.tint(tint).interactive(interactive),
                in: .rect(cornerRadius: cornerRadius)
            )
        } else {
            background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius))
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .stroke(.white.opacity(0.14), lineWidth: 0.5)
                }
        }
    }

    func keiraContentSurface(
        cornerRadius: CGFloat = KEIRATheme.panelCornerRadius,
        tint: Color = .clear
    ) -> some View {
        background {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(.thinMaterial)
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(tint)
                }
        }
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(.white.opacity(0.12), lineWidth: 0.5)
        }
    }
}

struct GlassPrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        if #available(iOS 26, *) {
            configuration.label
                .buttonStyle(.plain)
                .padding(.horizontal, 18)
                .padding(.vertical, 13)
                .foregroundStyle(.white)
                .keiraGlass(
                    cornerRadius: 18,
                    tint: KEIRATheme.motionViolet.opacity(configuration.isPressed ? 0.5 : 0.72),
                    interactive: true
                )
                .scaleEffect(configuration.isPressed ? 0.98 : 1)
        } else {
            configuration.label
                .padding(.horizontal, 18)
                .padding(.vertical, 13)
                .foregroundStyle(.white)
                .background(KEIRATheme.motionViolet, in: RoundedRectangle(cornerRadius: 18))
                .scaleEffect(configuration.isPressed ? 0.98 : 1)
        }
    }
}

struct StatusPill: View {
    let title: String
    let systemImage: String
    var tint: Color = KEIRATheme.motionViolet

    var body: some View {
        Label(title, systemImage: systemImage)
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .foregroundStyle(.white)
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(tint.opacity(0.42), lineWidth: 0.75)
            }
    }
}
