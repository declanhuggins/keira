import Foundation
import ImageIO
import UniformTypeIdentifiers

enum WebArtworkSource: Equatable, Sendable {
    case embedded(Data)
    case spotify(String)
    case music(String)
    case musicMetadata(String, String, String)

    func load(client: WebServiceClient) async throws -> WebMediaArtwork {
        let data: Data
        switch self {
        case .embedded(let bytes): data = bytes
        case .spotify(let url): data = try await client.data(for: .spotifyCover(url))
        case .music, .musicMetadata: data = try musicArtwork()
        }
        try Task.checkCancellation()
        return try WebMediaArtwork(data: data)
    }

    // Music exposes the original image via an Apple event. Use source output
    // to preserve binary data, without writing artwork to a temporary file.
    private func musicArtwork() throws -> Data {
        let process = Process()
        let pipe = Pipe()
        let setup: String
        let match: String
        switch self {
        case .spotify, .embedded: throw URLError(.unsupportedURL)
        case .music(let id):
            guard id.wholeMatch(of: #/[A-Fa-f0-9]{16}/#) != nil else { throw URLError(.badURL) }
            setup = ""
            match = "persistent ID of t is \"\(id)\""
        case .musicMetadata(let title, let artist, let album):
            // Catalog streams can lack a library ID. Compare the exact track
            // before reading art. Metadata never becomes script or arguments.
            let fields = [title, artist, album]
            let bytes = Data(fields.joined(separator: "\n").utf8)
            guard bytes.count <= 4096, fields.allSatisfy({ $0.rangeOfCharacter(from: .newlines) == nil }) else {
                throw URLError(.cannotDecodeContentData)
            }
            let input = Pipe()
            try input.fileHandleForWriting.write(contentsOf: bytes)
            try input.fileHandleForWriting.close()
            process.standardInput = input
            setup = """
                use framework "Foundation"
                use scripting additions
                set input to current application's NSFileHandle's fileHandleWithStandardInput()'s readDataToEndOfFile()
                set trackIdentifier to (current application's NSString's alloc()'s initWithData:input encoding:4) as text
                """
            match = "trackIdentifier is ((name of t) & linefeed & (artist of t) & linefeed & (album of t))"
        }
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = [
            "-s", "s", "-e",
            """
            \(setup)
            with timeout of 4 seconds
              if application id "com.apple.Music" is running then
                tell application id "com.apple.Music"
                  set t to current track
                  considering case
                    if \(match) then return raw data of artwork 1 of t
                  end considering
                end tell
              end if
            end timeout
            """,
        ]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer {
            pipe.fileHandleForReading.closeFile()
            process.waitUntilExit()
        }
        var bytes = Data()
        while let chunk = try pipe.fileHandleForReading.read(upToCount: 64 * 1024), !chunk.isEmpty {
            guard bytes.count + chunk.count <= 8_388_640, !Task.isCancelled else {
                process.terminate()
                throw URLError(.dataLengthExceedsMaximum)
            }
            bytes.append(chunk)
        }
        return try Self.decodeArtwork(bytes)
    }

    static func decodeArtwork(_ bytes: Data) throws -> Data {
        let prefix = Data("«data ".utf8)
        guard bytes.starts(with: prefix), let end = bytes.lastIndex(of: 0xc2), end > prefix.count + 4 else {
            throw URLError(.cannotDecodeContentData)
        }
        let hex = bytes.dropFirst(prefix.count + 4).prefix(upTo: end)
        guard hex.count.isMultiple(of: 2) else { throw URLError(.cannotDecodeContentData) }
        var data = Data(capacity: hex.count / 2)
        var high: UInt8?
        for c in hex {
            let digit: UInt8
            switch c {
            case 48...57: digit = c - 48
            case 65...70: digit = c - 55
            case 97...102: digit = c - 87
            default: throw URLError(.cannotDecodeContentData)
            }
            if let h = high {
                data.append(h << 4 | digit)
                high = nil
            } else {
                high = digit
            }
        }
        return data
    }
}

struct WebMediaArtwork: Sendable {
    let png: String
    let colors: [String]
    let foreground: String

    init(data: Data, maxSide: Int = 512) throws {
        guard data.count <= 4_194_304,
            let source = CGImageSourceCreateWithData(data as CFData, nil),
            let type = CGImageSourceGetType(source) as String?,
            [UTType.jpeg.identifier, UTType.png.identifier].contains(type),
            let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let w = info[kCGImagePropertyPixelWidth] as? Int, (1...8192).contains(w),
            let h = info[kCGImagePropertyPixelHeight] as? Int, (1...8192).contains(h),
            w * h <= 32_000_000,
            let image = CGImageSourceCreateThumbnailAtIndex(
                source, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxSide,
                ] as CFDictionary),
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
            let sample = CGContext(
                data: nil, width: 24, height: 24, bitsPerComponent: 8, bytesPerRow: 96,
                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
            let pixels = sample.data?.assumingMemoryBound(to: UInt8.self)
        else { throw URLError(.cannotDecodeContentData) }
        // Render into a fresh bitmap so no tags or original image bytes cross the bridge.
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let output = NSMutableData()
        guard let bitmap = context.makeImage(),
            let dest = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)
        else { throw URLError(.cannotDecodeContentData) }
        CGImageDestinationAddImage(dest, bitmap, nil)
        guard CGImageDestinationFinalize(dest) else { throw URLError(.cannotDecodeContentData) }
        png = "data:image/png;base64," + (output as Data).base64EncodedString()

        sample.draw(bitmap, in: CGRect(x: 0, y: 0, width: 24, height: 24))
        var histogram: [Int: Int] = [:]
        for i in stride(from: 0, to: 24 * 96, by: 4) {
            let r = Int(pixels[i] & 0xf0)
            let g = Int(pixels[i + 1] & 0xf0)
            let b = Int(pixels[i + 2] & 0xf0)
            histogram[(r << 16) | (g << 8) | b, default: 0] += 1
        }
        let ranked = histogram.keys.sorted { histogram[$0]! > histogram[$1]! }
        let first = ranked.first ?? 0
        colors = (0..<3).map { String(format: "#%06X", ranked[$0 % ranked.count]) }
        func linear(_ channel: Int) -> Double {
            let x = Double(channel & 255) / 255
            return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(first >> 16) + 0.7152 * linear(first >> 8) + 0.0722 * linear(first)
        foreground = luminance > 0.179 ? "#000000" : "#FFFFFF"
    }

    var thumbnail: [String: String] {
        [
            "thumbnail": png, "primaryColor": colors[0], "secondaryColor": colors[1],
            "tertiaryColor": colors[2], "textColor": foreground, "highContrastColor": foreground,
        ]
    }
}
