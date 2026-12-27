import Foundation
import WebKit
import XCTest

// A hosted Mac can advertise Metal but return transparent black from an
// opaque canvas. Check a plain WebKit page independently of Keira's player.
// Never skip the actual pixel assertions on a physical Mac.
@MainActor
func requireEditorCanvas() async throws {
    guard ProcessInfo.processInfo.environment["KEIRA_RUNNER"] == "github-hosted" else { return }
    guard await referenceCanvas.value else {
        throw XCTSkip("WebKit could not read back a solid red reference canvas on this hosted Mac.")
    }
}

@MainActor
private let referenceCanvas = Task { @MainActor in
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 640, height: 360), configuration: configuration)
    view.loadHTMLString("<!doctype html><body></body>", baseURL: nil)
    let deadline = ContinuousClock.now.advanced(by: .seconds(8))
    while view.isLoading && ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(20))
    }
    let sample = """
        (() => {
            const canvas = document.createElement('canvas');
            canvas.width = 1280;
            canvas.height = 720;
            document.body.append(canvas);
            const ctx = canvas.getContext('2d', {alpha:false});
            if (!ctx) return [];
            ctx.fillStyle = '#ff0000';
            ctx.fillRect(0, 0, canvas.width, canvas.height);
            const copy = document.createElement('canvas');
            copy.width = 640;
            copy.height = 360;
            const target = copy.getContext('2d');
            if (!target) return [];
            target.drawImage(canvas, 0, 0, copy.width, copy.height);
            return Array.from(target.getImageData(320, 180, 1, 1).data);
        })()
        """
    // Only this standalone probe handles unsupported readback. An error
    // evaluating any of the actual editor tests still fails that test.
    do {
        let pixel = try await view.evaluateJavaScript(sample) as? [Int]
        print("WebKit reference canvas RGBA: \(pixel ?? [])")
        return pixel == [255, 0, 0, 255]
    } catch {
        let details = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String
        print("WebKit reference canvas unavailable: \(details ?? error.localizedDescription)")
        return false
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
