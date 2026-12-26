import Foundation

public extension WallpaperProject {
    /// True when the author exposed a real user control. Wallpaper Engine adds
    /// `schemecolor` to many projects solely to tint its own library UI; that
    /// reserved property by itself does not make the wallpaper customizable.
    var hasMeaningfulCustomization: Bool {
        properties.contains { !$0.isWallpaperEngineSchemeColor }
    }
}

public extension WallpaperProperty {
    var isWallpaperEngineSchemeColor: Bool {
        let normalizedID = id.unicodeScalars
            .filter(CharacterSet.alphanumerics.contains)
            .map { Character(String($0).lowercased()) }
        return String(normalizedID) == "schemecolor"
    }
}
