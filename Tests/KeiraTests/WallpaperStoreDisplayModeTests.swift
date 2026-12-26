@testable import Keira
import Testing

@Suite("Wallpaper store display-mode routing")
struct WallpaperStoreDisplayModeTests {
    @Test("Every renderable wallpaper rebuilds when display mode changes")
    func renderableKindsRebuildForDisplayModeChanges() {
        for kind in [WallpaperKind.scene, .image, .web, .video] {
            #expect(WallpaperStore.displayModeRequiresRendererRebuild(kind))
        }
    }

    @Test("Non-renderable project kinds ignore display mode changes")
    func nonRenderableKindsDoNotRebuild() {
        for kind in [WallpaperKind.application, .unknown] {
            #expect(!WallpaperStore.displayModeRequiresRendererRebuild(kind))
        }
    }
}
