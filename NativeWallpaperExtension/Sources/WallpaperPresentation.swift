import Foundation
import QuartzCore

/// The system can resize the exported viewport before sending an update.
/// Propagate that change to the stable content tree in the same transaction.
private final class WallpaperHostingLayer: CALayer {
    override func resizeSublayers(withOldSize size: CGSize) {
        guard let content = sublayers?.first, content.frame != bounds else { return }
        WallpaperSurfaceGeometry.resizeContent(content, size: bounds.size, scale: content.contentsScale)
    }
}

/// An owned CAContext's presentation is replaceable; its content root is not.
/// Video startup tasks and Scene presenters retain the content root, so moving
/// individual renderer layers to another root would strand those references.
/// All mutable presentation state is confined to Lifecycle.queue.
final class WallpaperPresentation: @unchecked Sendable {
    static let layerName = "keira.presentation"
    let contentRoot: CALayer
    private(set) var hostingRoot: CALayer
    var recovery = WallpaperPresentationRecovery()
    var followUp: DispatchWorkItem?

    init(contentRoot: CALayer) {
        self.contentRoot = contentRoot
        hostingRoot = Self.container(for: contentRoot)
    }

    func refresh() -> CALayer {
        hostingRoot = Self.container(for: contentRoot)
        return hostingRoot
    }

    func cancelRecovery() {
        followUp?.cancel()
        followUp = nil
        recovery.cancel()
    }

    private static func container(for content: CALayer) -> CALayer {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let root = WallpaperHostingLayer()
        root.name = layerName
        updateHostingRoot(root, size: content.bounds.size)
        content.removeFromSuperlayer()
        WallpaperSurfaceGeometry.update(content, size: content.bounds.size, scale: content.contentsScale)
        content.masksToBounds = true
        root.addSublayer(content)
        CATransaction.commit()
        return root
    }

    /// CAContext exports this coordinate space to a CALayerHost owned by macOS.
    /// WallpaperAgent enables resizesHostedContext, so it can resize the exported
    /// root before our next geometry callback. A centered anchor with position
    /// zero translates that resized root by half the viewport, even if its model
    /// bounds were previously zero. Match the origin-anchored, point-sized root
    /// used by WallpaperExtensionKit; resizing bounds alone must not move it.
    static func updateHostingRoot(_ root: CALayer, size: CGSize) {
        root.anchorPoint = .zero
        root.bounds = CGRect(origin: .zero, size: size)
        root.position = .zero
        root.transform = CATransform3DIdentity
        root.sublayerTransform = CATransform3DIdentity
        root.contentsScale = 1
        root.masksToBounds = false
    }
}

/// Deterministic transition/coalescing state, separate from QuartzCore and time
/// sources so missed readiness, callback storms, and stale timers can be tested.
struct WallpaperPresentationRecovery {
    static let settleDelay: TimeInterval = 1
    static let minimumRefreshInterval: TimeInterval = 0.25
    private var mode: String?
    private var activity: String?
    private(set) var revision: UInt64 = 0
    private(set) var pendingReason: String?
    private var lastRefresh: TimeInterval?

    mutating func transition(mode newMode: String?, activity newActivity: String?) -> Bool {
        let needsRecovery = (newMode == "locked" && mode != "locked")
            || (newActivity == "active" && activity != "active")
        // A missing field must not synthesize a transition or forget suspension.
        if let newMode { mode = newMode }
        if let newActivity { activity = newActivity }
        return needsRecovery
    }

    mutating func request(reason: String) -> UInt64 {
        revision &+= 1
        pendingReason = reason
        return revision
    }

    mutating func cancel() {
        revision &+= 1
        pendingReason = nil
        mode = nil
        activity = nil
        lastRefresh = nil
    }

    mutating func takeImmediate(ready: Bool, now: TimeInterval) -> String? {
        guard ready, let reason = pendingReason,
              lastRefresh.map({ now - $0 >= Self.minimumRefreshInterval }) ?? true else { return nil }
        lastRefresh = now
        return reason
    }

    mutating func takeSettled(revision expected: UInt64, ready: Bool, now: TimeInterval) -> String? {
        guard expected == revision, ready, let reason = pendingReason else { return nil }
        pendingReason = nil
        lastRefresh = now
        return "\(reason)-settled"
    }
}

/// A decoder can finish after the surface has already switched to a Scene.
/// Only the create that still owns this slot can publish or remove its content.
struct WallpaperVideoStartup {
    private(set) var pending: UUID?

    mutating func begin() -> UUID? {
        guard pending == nil else { return nil }
        let token = UUID()
        pending = token
        return token
    }

    mutating func finish(_ token: UUID) -> Bool {
        guard pending == token else { return false }
        pending = nil
        return true
    }

    mutating func invalidate() { pending = nil }
}
