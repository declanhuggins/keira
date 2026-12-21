import AVFoundation
import CoreGraphics
import CoreVideo
import ImageIO
import Testing
@testable import KeiraiOS

struct DepthHEICExporterTests {
    @Test
    func writesAReadableCanonicalDisparityResource() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("keira-depth-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }

        let width = 64
        let height = 64
        let image = try makeImage(width: width, height: height)
        let mask = try makeMask(width: width, height: height)
        let output = directory.appendingPathComponent("depth.heic")

        try DepthHEICExporter.write(cgImage: image, mask: mask, to: output)

        let source = try #require(CGImageSourceCreateWithURL(output as CFURL, nil))
        #expect(CGImageSourceCreateImageAtIndex(source, 0, nil) != nil)
        let auxiliary = try #require(
            CGImageSourceCopyAuxiliaryDataInfoAtIndex(
                source,
                0,
                kCGImageAuxiliaryDataTypeDisparity
            ) as? [AnyHashable: Any]
        )
        let depth = try AVDepthData(fromDictionaryRepresentation: auxiliary)
        #expect(CVPixelBufferGetWidth(depth.depthDataMap) == width)
        #expect(CVPixelBufferGetHeight(depth.depthDataMap) == height)
    }

    private func makeImage(width: Int, height: Int) throws -> CGImage {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0 ..< height {
            for x in 0 ..< width {
                let index = (y * width + x) * 4
                pixels[index] = UInt8((x * 255) / max(1, width - 1))
                pixels[index + 1] = UInt8((y * 255) / max(1, height - 1))
                pixels[index + 2] = 180
                pixels[index + 3] = 255
            }
        }
        let data = Data(pixels) as CFData
        let provider = try #require(CGDataProvider(data: data))
        return try #require(CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        ))
    }

    private func makeMask(width: Int, height: Int) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_OneComponent32Float,
            nil,
            &buffer
        )
        #expect(status == kCVReturnSuccess)
        let mask = try #require(buffer)
        CVPixelBufferLockBaseAddress(mask, [])
        defer { CVPixelBufferUnlockBaseAddress(mask, []) }
        let rowBytes = CVPixelBufferGetBytesPerRow(mask)
        let base = try #require(CVPixelBufferGetBaseAddress(mask))
        for y in 0 ..< height {
            let row = base.advanced(by: y * rowBytes).assumingMemoryBound(to: Float32.self)
            for x in 0 ..< width {
                row[x] = (x > 15 && x < 48 && y > 10 && y < 54) ? 1 : 0
            }
        }
        return mask
    }
}
