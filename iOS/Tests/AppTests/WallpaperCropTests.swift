import CoreGraphics
import Testing
@testable import KeiraiOS

struct WallpaperCropTests {
    private let landscape = CGSize(width: 1_920, height: 1_080)
    private let phone = CGSize(width: 900, height: 1_950)

    @Test
    func fillCoversThePhoneCanvas() {
        let rect = WallpaperCrop(mode: .fill).drawRect(
            sourceSize: landscape,
            targetSize: phone
        )

        #expect(rect.width >= phone.width)
        #expect(rect.height >= phone.height)
        #expect(rect.midX == phone.width / 2)
        #expect(rect.midY == phone.height / 2)
    }

    @Test
    func fitKeepsTheWholeSourceVisible() {
        let rect = WallpaperCrop(mode: .fit).drawRect(
            sourceSize: landscape,
            targetSize: phone
        )

        #expect(rect.width <= phone.width)
        #expect(rect.height <= phone.height)
        #expect(abs(rect.width / rect.height - landscape.width / landscape.height) < 0.0001)
    }

    @Test
    func freeDragReachesBothCropEdgesAndStaysBounded() {
        let left = WallpaperCrop(mode: .free).applyingDrag(
            CGSize(width: -10_000, height: 0),
            sourceSize: landscape,
            targetSize: phone
        )
        let right = WallpaperCrop(mode: .free).applyingDrag(
            CGSize(width: 10_000, height: 0),
            sourceSize: landscape,
            targetSize: phone
        )

        #expect(left.horizontalPosition == -1)
        #expect(right.horizontalPosition == 1)
        #expect(abs(left.drawRect(sourceSize: landscape, targetSize: phone).maxX - phone.width) < 0.001)
        #expect(abs(right.drawRect(sourceSize: landscape, targetSize: phone).minX) < 0.001)
    }

    @Test
    func centerFramingIsResolutionIndependent() {
        let small = WallpaperCrop(mode: .center).drawRect(
            sourceSize: landscape,
            targetSize: phone
        )
        let large = WallpaperCrop(mode: .center).drawRect(
            sourceSize: CGSize(width: landscape.width * 2, height: landscape.height * 2),
            targetSize: CGSize(width: phone.width * 2, height: phone.height * 2)
        )

        #expect(abs(large.minY / 2 - small.minY) < 0.001)
        #expect(abs(large.height / 2 - small.height) < 0.001)
    }

    @Test
    func freeZoomIsClampedToSupportedRange() {
        #expect(WallpaperCrop(mode: .free, zoom: 0.1).normalized().zoom == 1)
        #expect(WallpaperCrop(mode: .free, zoom: 8).normalized().zoom == 4)
    }
}
