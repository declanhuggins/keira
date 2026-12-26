import Foundation

public enum WallpaperScaling: String, CaseIterable, Codable, Sendable, Identifiable {
    case free
    case fill
    case fit
    case stretch
    case center

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .free: "Free"
        case .fill: "Fill"
        case .fit: "Fit"
        case .stretch: "Stretch"
        case .center: "Center"
        }
    }
}
