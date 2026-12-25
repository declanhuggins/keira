import SwiftUI

enum WallpaperPreviewStatus: Equatable {
    case loading
    case active
    case failed(String)

    static func resolve(
        projectID: String,
        lifecycle: WallpaperApplyLifecycle
    ) -> WallpaperPreviewStatus? {
        if lifecycle.projectID == projectID {
            switch lifecycle {
            case .idle:
                break
            case .loading:
                return .loading
            case .active:
                return .active
            case let .failed(_, message):
                return .failed(message)
            }
        }
        return nil
    }

    var title: String {
        switch self {
        case .loading: "Applying…"
        case .active: "Active"
        case .failed: "Failed"
        }
    }

    fileprivate var helpText: String {
        if case let .failed(message) = self { return message }
        return title
    }
}

struct WallpaperPreviewStatusBadge: View {
    let status: WallpaperPreviewStatus

    var body: some View {
        switch status {
        case .loading:
            ProgressView()
                .controlSize(.small)
                .environment(\.colorScheme, .dark)
                .tint(.white)
                .scaleEffect(1.15)
                .shadow(color: .black.opacity(0.9), radius: 1)
                .wallpaperOverlaySymbol()
                .accessibilityLabel(status.title)
                .help(status.title)
        case .active:
            WallpaperCardBadge(symbol: "play.fill", label: status.title, tint: .green)
        case .failed:
            WallpaperCardBadge(symbol: "exclamationmark.triangle.fill", label: status.title,
                               tint: .red, detail: status.helpText)
        }
    }
}

struct WallpaperCardBadge: View {
    let symbol: String
    let label: String
    var tint: Color = .white
    var detail: String? = nil

    var body: some View {
        Image(systemName: symbol)
            .resizable()
            .scaledToFit()
            .symbolRenderingMode(.monochrome)
            .fontWeight(.semibold)
            .frame(width: 14, height: 14)
            .foregroundStyle(tint)
            .wallpaperOverlaySymbol()
            .accessibilityLabel(label)
            .help(detail ?? label)
    }
}

struct WorkshopApprovalBadge: View {
    static func matches(_ tags: [String]) -> Bool {
        tags.contains { $0.caseInsensitiveCompare("Approved") == .orderedSame }
    }

    var body: some View {
        WallpaperCardBadge(symbol: "trophy.fill", label: "Approved wallpaper", tint: .yellow)
    }
}
