// SPDX-License-Identifier: MIT
import AppKit

// Finder positions icons in points from the top left of a 600 × 340 window.
let width = 600, height = 340
let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
for scale in [1, 2] {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width * scale,
        pixelsHigh: height * scale, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
        isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    bitmap.size = NSSize(width: width, height: height)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let bounds = NSRect(origin: .zero, size: bitmap.size)
    NSGradient(colors: [
        NSColor(srgbRed: 0.91, green: 0.96, blue: 1, alpha: 1),
        NSColor(srgbRed: 0.985, green: 0.98, blue: 1, alpha: 1),
        NSColor(srgbRed: 0.95, green: 0.92, blue: 1, alpha: 1)
    ])!.draw(in: bounds, angle: 26)

    func center(_ text: String, at y: CGFloat, font: NSFont, color: NSColor) {
        let line = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        line.draw(at: NSPoint(x: ((bounds.width - line.size().width) / 2).rounded(), y: y))
    }
    center("Install Keira", at: 260, font: .systemFont(ofSize: 27, weight: .semibold),
           color: NSColor(srgbRed: 0.10, green: 0.11, blue: 0.20, alpha: 1))
    center("Drag Keira to Applications, then open it from there.", at: 230,
           font: .systemFont(ofSize: 15), color: NSColor(white: 0.32, alpha: 1))

    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: 271, y: 143))
    arrow.line(to: NSPoint(x: 329, y: 143))
    arrow.move(to: NSPoint(x: 314, y: 158))
    arrow.line(to: NSPoint(x: 329, y: 143))
    arrow.line(to: NSPoint(x: 314, y: 128))
    arrow.lineWidth = 4
    arrow.lineJoinStyle = .round
    arrow.lineCapStyle = .round
    NSColor(srgbRed: 0.39, green: 0.36, blue: 0.77, alpha: 1).setStroke()
    arrow.stroke()
    NSGraphicsContext.restoreGraphicsState()
    let name = scale == 1 ? "Install.png" : "Install@2x.png"
    try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name))
}
