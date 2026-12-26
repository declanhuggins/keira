import CoreGraphics
import Foundation

enum WallpaperCropMode: String, CaseIterable, Identifiable, Sendable {
    case free
    case fill
    case fit
    case stretch
    case center

    var id: String { rawValue }

    var title: String {
        switch self {
        case .free: "Free"
        case .fill: "Fill"
        case .fit: "Fit"
        case .stretch: "Stretch"
        case .center: "Center"
        }
    }
}

struct WallpaperCrop: Equatable, Sendable {
    var mode: WallpaperCropMode = .fill
    var horizontalPosition: CGFloat = 0
    var verticalPosition: CGFloat = 0
    var zoom: CGFloat = 1

    static let `default` = WallpaperCrop()

    func normalized() -> WallpaperCrop {
        var value = self
        value.horizontalPosition = value.horizontalPosition.clamped(to: -1 ... 1)
        value.verticalPosition = value.verticalPosition.clamped(to: -1 ... 1)
        value.zoom = value.zoom.clamped(to: 1 ... 4)
        return value
    }

    func drawRect(sourceSize: CGSize, targetSize: CGSize) -> CGRect {
        guard sourceSize.width > 0, sourceSize.height > 0,
              targetSize.width > 0, targetSize.height > 0 else {
            return CGRect(origin: .zero, size: targetSize)
        }

        let scale: CGFloat
        switch mode {
        case .fill, .free:
            scale = max(targetSize.width / sourceSize.width, targetSize.height / sourceSize.height)
                * (mode == .free ? normalized().zoom : 1)
        case .fit:
            scale = min(targetSize.width / sourceSize.width, targetSize.height / sourceSize.height)
        case .center:
            scale = targetSize.width / sourceSize.width
        case .stretch:
            return CGRect(origin: .zero, size: targetSize)
        }

        let drawSize = CGSize(width: sourceSize.width * scale, height: sourceSize.height * scale)
        let centeredOrigin = CGPoint(
            x: (targetSize.width - drawSize.width) / 2,
            y: (targetSize.height - drawSize.height) / 2
        )
        guard mode == .free else {
            return CGRect(origin: centeredOrigin, size: drawSize)
        }

        let value = normalized()
        let overflowX = max(0, (drawSize.width - targetSize.width) / 2)
        let overflowY = max(0, (drawSize.height - targetSize.height) / 2)
        return CGRect(
            x: centeredOrigin.x + value.horizontalPosition * overflowX,
            y: centeredOrigin.y + value.verticalPosition * overflowY,
            width: drawSize.width,
            height: drawSize.height
        )
    }

    func applyingDrag(
        _ translation: CGSize,
        sourceSize: CGSize,
        targetSize: CGSize
    ) -> WallpaperCrop {
        guard mode == .free else { return self }
        let rect = drawRect(sourceSize: sourceSize, targetSize: targetSize)
        let overflowX = max(0, (rect.width - targetSize.width) / 2)
        let overflowY = max(0, (rect.height - targetSize.height) / 2)
        var value = self
        if overflowX > 0 { value.horizontalPosition += translation.width / overflowX }
        if overflowY > 0 { value.verticalPosition += translation.height / overflowY }
        return value.normalized()
    }
}

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
