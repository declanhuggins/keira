import AppKit

@MainActor
enum KeiraMenuBarIcon {
    // The Prism K uses wider gaps than the full app artwork at menu bar scale.
    static let image: NSImage = {
        let image = NSImage(size: NSSize(width: 20, height: 20), flipped: true) { _ in
            let path = NSBezierPath()
            func facet(_ points: [(CGFloat, CGFloat)]) {
                guard let first = points.first else { return }
                path.move(to: NSPoint(x: first.0, y: first.1))
                for (x, y) in points.dropFirst() {
                    path.line(to: NSPoint(x: x, y: y))
                }
                path.close()
            }

            facet([(0.9, 3), (17.5, 1.4), (19.1, 2.65), (18, 4), (2.2, 5.2), (0.8, 4.35)])
            facet([
                (2.5, 6.4), (5.9, 6.1), (5.7, 11), (11.2, 5.7), (14, 5.45),
                (8.35, 11.55), (15.2, 18.5), (11, 18.5), (5.65, 13.1), (5.4, 18.5), (1.55, 18.5)
            ])
            facet([(14.7, 5.5), (17.55, 5.25), (18.6, 18.4), (16.65, 18.4), (15.15, 16.8)])
            NSColor.black.setFill()
            path.fill()
            return true
        }
        image.isTemplate = true
        return image
    }()
}
