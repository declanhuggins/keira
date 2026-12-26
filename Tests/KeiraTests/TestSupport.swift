import Foundation
import Metal
import XCTest

// Public macOS runners without a Metal device can execute JavaScript, but
// WebKit cannot paint the editor canvas there. Keep physical Mac runs strict.
func requireEditorCanvas() throws {
    let environment = ProcessInfo.processInfo.environment
    if environment["KEIRA_RUNNER"] == "github-hosted" && MTLCreateSystemDefaultDevice() == nil {
        throw XCTSkip("WebKit canvas readback needs a Metal device. Run the full suite on an Apple silicon Mac.")
    }
}

func withTemporaryDirectory<T>(_ body: (URL) throws -> T) throws -> T {
    let directoryURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("KeiraTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directoryURL) }
    return try body(directoryURL)
}

@MainActor
func withTemporaryDirectory<T>(_ body: @MainActor (URL) async throws -> T) async throws -> T {
    let directoryURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("KeiraTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directoryURL) }
    return try await body(directoryURL)
}

func createDirectory(_ url: URL) throws {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
}

func writeUTF8(_ string: String, to url: URL) throws {
    try createDirectory(url.deletingLastPathComponent())
    try Data(string.utf8).write(to: url)
}

func writeJSON(_ object: [String: Any], to url: URL) throws {
    try createDirectory(url.deletingLastPathComponent())
    let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    try data.write(to: url)
}

func escapedVDFString(_ value: String) -> String {
    value
        .replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
}
