import Foundation

struct EditorSpectrum: Codable, Sendable, Equatable {
    enum Style: String, Codable, CaseIterable, Sendable { case bars, centered, radial }
    enum Channel: String, Codable, CaseIterable, Sendable { case stereo, left, right }

    var style = Style.bars
    var channel = Channel.stereo
    var bars = 32
    var gain = 1.5
    var gap = 0.22
    var smoothing = 0.65

    var isValid: Bool {
        (4...64).contains(bars) && (0.1...8).contains(gain)
            && (0...0.9).contains(gap) && (0...0.95).contains(smoothing)
    }
}

enum EditorMediaField: String, Codable, CaseIterable, Sendable {
    case title, artist, albumTitle, titleAndArtist, albumArt

    var label: String {
        switch self {
        case .title: "Track"
        case .artist: "Artist"
        case .albumTitle: "Album"
        case .titleAndArtist: "Track and Artist"
        case .albumArt: "Album Art"
        }
    }
}

// Stored options are absent in legacy drafts. Use nonoptional bindings only
// for compatible layers. Validation enforces the same invariant when loading.
extension EditorLayer {
    var visualization: EditorSpectrum {
        get { spectrum ?? .init() }
        set { spectrum = newValue }
    }

    var trackInformation: EditorMediaField {
        get { mediaField ?? .title }
        set { mediaField = newValue }
    }
}
