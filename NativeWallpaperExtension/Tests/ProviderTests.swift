// SPDX-License-Identifier: MIT
import AppKit
import AVFoundation
import IOSurface
import Metal
import ObjectiveC

@MainActor
enum ProviderTests {
    private struct Destination {
        var size = CGSize(width: 96, height: 64)
        var scaleFactor: CGFloat = 2
        var directDisplayID: UInt32? = nil
    }
    private struct Creation {
        let destination = Destination()
        var isPreview = false
        var presentationMode = "locked"
        var activityState = "active"
    }
    private struct Message { let rawValue: Creation }
    private struct Identifier: Encodable { let id: UUID }

    // Connect a second, offscreen context just as a resizing system host
    // would. A valid context ID alone cannot show that the movie survived.
    private static func exerciseMoviePresentation(_ surface: HostedSurface) async {
        guard let hostType = NSClassFromString("CALayerHost") as? CALayer.Type,
              let container = CAContext.remoteContext(withOptions: [:]),
              let video = surface.root.sublayers?.first as? AVSampleBufferDisplayLayer,
              let clock = video.controlTimebase else { preconditionFailure("Missing hosted movie") }
        let original = (surface.root.bounds.size, surface.root.contentsScale)
        let id = surface.remote.contextId
        let host = hostType.init()
        host.anchorPoint = .zero
        host.setValue(true, forKey: "resizesHostedContext")
        host.setValue(id, forKey: "contextId")
        let parent = CALayer()
        parent.addSublayer(host)
        container.layer = parent
        defer {
            container.layer = nil
            surface.resize(original)
        }
        for index in 0..<100 {
            let size = CGSize(width: 96 + index, height: 64 + index)
            let scale: CGFloat = index.isMultiple(of: 2) ? 1 : 2
            host.bounds = CGRect(origin: .zero, size: size)
            surface.presentation.hostingRoot.position = CGPoint(x: size.width / 2, y: size.height / 2)
            surface.resize((size, scale))
            surface.remote.layer = surface.presentation.refresh()
            CATransaction.flush()
            precondition(surface.remote.contextId == id && surface.remote.layer?.frame == host.bounds)
            precondition(surface.root.frame == host.bounds && video.superlayer === surface.root)
            precondition(video.frame == surface.root.bounds && video.contentsScale == scale)
        }
        let start = CMTimebaseGetTime(clock)
        let deadline = ContinuousClock.now + .seconds(5)
        while CMTimebaseGetTime(clock) - start < CMTime(value: 1, timescale: 5) {
            precondition(ContinuousClock.now < deadline, "Rehosting stopped the movie clock")
            await Task.yield()
        }
        precondition(video.sampleBufferRenderer.status == .rendering)
    }

    static func run() async throws {
        guard let interface = WallpaperKit.interface(), WallpaperKit.interface(proxy: true) != nil else {
            preconditionFailure("WallpaperExtensionKit is unavailable")
        }
        var count: UInt32 = 0
        let methods = protocol_copyMethodDescriptionList(interface.protocol, true, true, &count)
        defer { free(methods) }
        for index in 0..<Int(count) {
            let selector = methods![index].name!
            precondition(WallpaperEndpoint.instancesRespond(to: selector), NSStringFromSelector(selector))
        }
        let downloads = interface.classes(for: NSSelectorFromString("isChoiceDownloadedWith:reply:"),
                                          argumentIndex: 0, ofReply: true)
        precondition(downloads.contains(where: { ($0.base as? AnyClass) === NSNumber.self }) == true)
        let id = UUID()
        let encoded = WallpaperKit.object(Identifier(id: id), key: "WallpaperID", type: "WallpaperIDXPC")
        precondition(WallpaperKit.identifier(encoded) == id)
        precondition(WallpaperKit.context(0) == nil && WallpaperKit.context(123) != nil)

        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let store = PublicationStore(documents: root)
        let entry = PublishedWallpaper(id: UUID().uuidString, filename: "wallpaper.first.png", kind: "image")
        let folder = root.appendingPathComponent("videos/" + entry.id)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 16, pixelsHigh: 16, bitsPerSample: 8,
                                     samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0)!
        let png = image.representation(using: .png, properties: [:])!
        let metadata = folder.appendingPathComponent("metadata.json")
        try png.write(to: folder.appendingPathComponent(entry.filename))
        try JSONEncoder().encode(entry).write(to: metadata)
        try JSONSerialization.data(withJSONObject: ["schemaVersion": 1, "entryID": entry.id])
            .write(to: root.appendingPathComponent("active-selection.json"))
        var receipt: NativeHostLivenessSnapshot?
        // Wake refreshes the power policy. Test rehosting with a running clock
        // even when this machine is on a nearly empty battery or its screen is dim.
        let provider = WallpaperProvider(store: store, readPower: { PowerReading() }) { receipt = $0 }
        func acquire(_ key: UUID, preview: Bool) async -> Bool {
            let event = PresentationEvent(Message(rawValue: Creation(isPreview: preview)))
            return await withCheckedContinuation { continuation in
                provider.acquire(key, event: event) { object, error in
                    continuation.resume(returning: object != nil && error == nil)
                }
            }
        }
        let preview = UUID()
        let gotPreview = await acquire(preview, preview: true)
        precondition(gotPreview && receipt?.activeDesktopContextCount == 0)
        precondition(receipt?.activeNonPreviewEntryIDs.isEmpty == true)
        let gotDesktop = await acquire(id, preview: false)
        precondition(gotDesktop && receipt?.activeNonPreviewEntryIDs == [entry.id])
        let desktop = provider.surfaces[id]!
        let context = desktop.remote.contextId
        precondition(context != provider.surfaces[preview]?.remote.contextId)
        precondition(desktop.playback.isScreenLocked)
        let snapshot = await desktop.snapshot()
        precondition(snapshot != nil)
        let pixels = Mirror(reflecting: snapshot!).descendant("rawValue", "surface") as? IOSurface
        precondition(pixels?.width == 192 && pixels?.height == 128)
        // Exercise the real XPC encoder, including IOSurface port transfer.
        let server = SnapshotListener(provider: provider)
        let listener = NSXPCListener.anonymous()
        listener.delegate = server
        listener.resume()
        let client = NSXPCConnection(listenerEndpoint: listener.endpoint)
        client.remoteObjectInterface = interface
        client.resume()
        let received: Bool = await withCheckedContinuation { continuation in
            let proxy = client.remoteObjectProxyWithErrorHandler { _ in
                continuation.resume(returning: false)
            } as AnyObject
            proxy.snapshot!(encoded!) { result, error in
                guard let result, error == nil else { continuation.resume(returning: false); return }
                let frame = Mirror(reflecting: result).descendant("rawValue", "surface") as? IOSurface
                continuation.resume(returning: frame?.width == 192 && frame?.height == 128)
            }
        }
        withExtendedLifetime(server) { client.invalidate(); listener.invalidate() }
        precondition(received, "WallpaperSnapshotXPC could not transport the IOSurface")
        provider.sleep(true)
        provider.sleep(false)
        provider.lock(false)
        precondition(desktop.remote.contextId == context)
        provider.invalidate(id)
        precondition(receipt?.activeDesktopContextCount == 0 && receipt?.activeNonPreviewEntryIDs.isEmpty == true)
        let reused = await acquire(id, preview: false)
        precondition(reused && provider.surfaces[id]?.remote.contextId == context)

        var replacement = entry
        replacement.filename = "wallpaper.next.png"
        try JSONEncoder().encode(replacement).write(to: metadata, options: .atomic)
        provider.reload(updateCatalog: true)
        precondition(desktop.acknowledgement?.filename == entry.filename)
        try png.write(to: folder.appendingPathComponent(replacement.filename))
        provider.reload(updateCatalog: true)
        precondition(receipt?.hostedMedia.count == 2)
        precondition(receipt?.hostedMedia.allSatisfy { $0.filename == replacement.filename } == true)
        provider.invalidate(preview)
        let video = PublishedWallpaper(id: entry.id, filename: "wallpaper.test.mov", kind: "video",
                                       fallbackFilename: replacement.filename)
        try await MovieFixture.makeMovie(at: folder.appendingPathComponent(video.filename))
        try JSONEncoder().encode(video).write(to: metadata, options: .atomic)
        provider.reload(updateCatalog: false)
        precondition(desktop.acknowledgement?.filename == replacement.filename)
        let playing = await acquire(id, preview: false)
        precondition(playing && desktop.acknowledgement?.filename == video.filename)
        precondition(desktop.remote.contextId == context)
        await exerciseMoviePresentation(desktop)

        // A corrupt generation must leave a working movie and its receipt intact.
        var broken = video
        broken.filename = "wallpaper.bad.mov"
        try Data("bad".utf8).write(to: folder.appendingPathComponent(broken.filename))
        try JSONEncoder().encode(broken).write(to: metadata, options: .atomic)
        let rejected = await acquire(id, preview: false)
        precondition(!rejected && desktop.acknowledgement?.filename == video.filename)

        if MTLCreateSystemDefaultDevice() != nil {
            var scene = replacement
            scene.kind = "scene"
            let surface = IOSurface(properties: [
                .width: 96, .height: 64, .bytesPerElement: 4, .pixelFormat: 0x42475241
            ])!
            defer { withExtendedLifetime(surface) {} }
            let token = UUID().uuidString
            var descriptor: [String: Any] = ["schemaVersion": 1, "sessionToken": token,
                "providerPID": getpid(), "contextID": 1, "surfaceID": IOSurfaceGetID(surface)]
            let session = folder.appendingPathComponent("scene-session.json")
            try JSONSerialization.data(withJSONObject: descriptor).write(to: session)
            let request = folder.appendingPathComponent("scene-request.json")
            descriptor["sessionToken"] = "wrong"
            try JSONSerialization.data(withJSONObject: descriptor).write(to: request)
            try JSONEncoder().encode(scene).write(to: metadata, options: .atomic)
            provider.reload(updateCatalog: false)
            precondition(desktop.liveScene == nil && desktop.installed?.kind == "scene")
            descriptor["sessionToken"] = token
            try JSONSerialization.data(withJSONObject: descriptor).write(to: request, options: .atomic)
            provider.reload(updateCatalog: false)
            let deadline = ContinuousClock.now + .seconds(5)
            while desktop.liveScene == nil && ContinuousClock.now < deadline { await Task.yield() }
            precondition(desktop.liveScene?.sessionToken == token && desktop.liveScene?.surfaceID == IOSurfaceGetID(surface))
            precondition(receipt?.hostedScenes.first == desktop.liveScene)
            precondition(desktop.remote.contextId == context)
        }
        provider.invalidate(id)
        precondition(receipt?.activeContextCount == 0)
        print("ProviderTests passed")
    }
}

/// A private listener for generated test media. No registration, global
/// notifications, user data, or real WallpaperAgent connection.
private final class SnapshotListener: NSObject, NSXPCListenerDelegate {
    let provider: WallpaperProvider
    init(provider: WallpaperProvider) { self.provider = provider }
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        // A local test peer is not signed by Apple. Reject it through the
        // production entry point before installing the isolated test service.
        precondition(!AgentConnection().accept(connection: connection))
        connection.exportedInterface = WallpaperKit.interface()
        connection.exportedObject = WallpaperEndpoint(connection: connection) { [provider] in provider }
        connection.resume()
        return true
    }
}
