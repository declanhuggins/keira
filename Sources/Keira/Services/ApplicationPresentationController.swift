import AppKit
import SwiftUI

/// Pure policy used by the AppKit bridge and its unit tests.
enum ApplicationPresentationPolicy {
    enum ActivationMode: Equatable {
        case accessory
        case regular

        var appKitPolicy: NSApplication.ActivationPolicy {
            switch self {
            case .accessory: .accessory
            case .regular: .regular
            }
        }
    }

    static func activationMode(
        hidesDockIcon: Bool,
        presentedWorkspaceCount: Int,
        isPreparingToPresentWorkspace: Bool
    ) -> ActivationMode {
        let shouldUseRegularMode = !hidesDockIcon
            || presentedWorkspaceCount > 0
            || isPreparingToPresentWorkspace
        return shouldUseRegularMode ? .regular : .accessory
    }

    static func shouldPresentNewWorkspace(
        hidesDockIcon: Bool,
        isPreparingToPresentWorkspace: Bool
    ) -> Bool {
        !hidesDockIcon || isPreparingToPresentWorkspace
    }

    static func shouldPresentInitialWorkspace(
        launchedAsLoginItem: Bool,
        launchArguments: [String]
    ) -> Bool {
        !launchedAsLoginItem && !launchArguments.contains("--launch-hidden")
    }

    /// Opening a workspace from a menu-bar extra happens while AppKit is still
    /// tracking and dismissing its menu. That dismissal can restore the
    /// previously active application after the action has already foregrounded
    /// Keira, so confirm focus once menu tracking has returned to the main loop.
    static func shouldReaffirmWorkspaceFocus(
        isApplicationActive: Bool,
        isWindowKey: Bool
    ) -> Bool {
        !isApplicationActive || !isWindowKey
    }
}

/// Keeps Keira out of the Dock while idle when requested, promoting it to a
/// regular app for as long as a library or settings workspace is presented.
@MainActor
final class ApplicationPresentationController {
    static let shared = ApplicationPresentationController()

    enum Workspace: String {
        case library
        case settings
    }

    private struct PresentedWindow {
        weak var window: NSWindow?
        let workspace: Workspace
        let closeObserver: NSObjectProtocol
    }

    private struct DormantWindow {
        weak var window: NSWindow?
    }

    private var hidesDockIcon = true
    private var presentedWindows: [ObjectIdentifier: PresentedWindow] = [:]
    private var dormantWindows: [Workspace: DormantWindow] = [:]
    private var isPreparingToPresentWorkspace = false
    private var presentationGeneration = UUID()
    private var hasFinishedLaunching = false

    private init() {}

    func configure(hidesDockIcon: Bool) {
        self.hidesDockIcon = hidesDockIcon
        reconcileActivationPolicy()
    }

    func applicationWillFinishLaunching(
        _ application: NSApplication,
        shouldPresentInitialWorkspace: Bool
    ) {
        if shouldPresentInitialWorkspace {
            presentationGeneration = UUID()
            isPreparingToPresentWorkspace = true
        }
        let mode = ApplicationPresentationPolicy.activationMode(
            hidesDockIcon: hidesDockIcon,
            presentedWorkspaceCount: presentedWindows.count,
            isPreparingToPresentWorkspace: isPreparingToPresentWorkspace
        )
        applyActivationMode(mode, to: application)
    }

    func applicationDidFinishLaunching() {
        hasFinishedLaunching = true
        // The initial SwiftUI WindowGroup may attach its NSWindow one run-loop
        // turn after the app delegate callback.
        DispatchQueue.main.async { [weak self] in
            self?.reconcileActivationPolicy()
            if self?.isPreparingToPresentWorkspace == true {
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    /// Finder and `open` deliver a reopen event when the menu-bar app is
    /// already running. Prefer the dormant startup window; if the user closed
    /// every workspace, let AppKit/SwiftUI create a fresh WindowGroup scene.
    func applicationShouldHandleReopen() -> Bool {
        if activateExistingWorkspace(.library) {
            return false
        }
        prepareToPresentWorkspace()
        return true
    }

    func prepareToPresentWorkspace() {
        presentationGeneration = UUID()
        let generation = presentationGeneration
        isPreparingToPresentWorkspace = true
        applyActivationMode(.regular)
        NSApp.activate(ignoringOtherApps: true)

        // Clear the transitional state if scene creation unexpectedly fails.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.presentationGeneration == generation else { return }
            self.isPreparingToPresentWorkspace = false
            self.reconcileActivationPolicy()
        }
    }

    /// Context menus and save panels can temporarily own key focus.
    /// The sharing picker must attach to the originating Library window.
    var libraryWindow: NSWindow? {
        let windows = presentedWindows.values.filter { $0.workspace == .library }.compactMap(\.window)
        if let window = windows.first(where: \.isKeyWindow) ?? windows.first(where: \.isMainWindow)
            ?? windows.first(where: \.isVisible) { return window }
        // A document-open launch can expose SwiftUI’s initial Library before
        // the workspace reporter has promoted it from the dormant set.
        return NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("library-") == true }
            ?? windows.first ?? dormantWindows[.library]?.window
    }

    @discardableResult
    func activateExistingWorkspace(_ workspace: Workspace) -> Bool {
        pruneReleasedWindows()
        if let window = presentedWindows.values.first(where: { presented in
            presented.workspace == workspace
        })?.window {
            presentationGeneration = UUID()
            isPreparingToPresentWorkspace = false
            applyActivationMode(.regular)
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            foreground(window)
            return true
        }

        guard let window = dormantWindows[workspace]?.window else { return false }
        dormantWindows.removeValue(forKey: workspace)
        prepareToPresentWorkspace()
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        register(window: window, workspace: workspace)
        return true
    }

    func register(window: NSWindow, workspace: Workspace) {
        guard ApplicationPresentationPolicy.shouldPresentNewWorkspace(
            hidesDockIcon: hidesDockIcon,
            isPreparingToPresentWorkspace: isPreparingToPresentWorkspace
        ) else {
            // SwiftUI creates the first WindowGroup automatically on macOS 14
            // and may also restore one from saved state. Close that implicit
            // window before it can turn a quiet menu-bar launch into a regular
            // app launch. Explicit menu-bar actions call
            // prepareToPresentWorkspace() before opening their scene.
            dormantWindows[workspace] = DormantWindow(window: window)
            window.orderOut(nil)
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window else { return }
                if ApplicationPresentationPolicy.shouldPresentNewWorkspace(
                    hidesDockIcon: self.hidesDockIcon,
                    isPreparingToPresentWorkspace: self.isPreparingToPresentWorkspace
                ) {
                    self.register(window: window, workspace: workspace)
                } else {
                    self.dormantWindows[workspace] = DormantWindow(window: window)
                    window.orderOut(nil)
                    self.reconcileActivationPolicy()
                }
            }
            return
        }

        let identifier = ObjectIdentifier(window)
        dormantWindows.removeValue(forKey: workspace)
        if presentedWindows[identifier] == nil {
            let observer = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: window,
                queue: .main
            ) { [weak self, weak window] _ in
                guard let self, let window else { return }
                MainActor.assumeIsolated {
                    self.windowWillClose(window)
                }
            }
            presentedWindows[identifier] = PresentedWindow(
                window: window,
                workspace: workspace,
                closeObserver: observer
            )
        }

        presentationGeneration = UUID()
        isPreparingToPresentWorkspace = false
        applyActivationMode(.regular)
        foreground(window)
    }

    private func foreground(_ window: NSWindow) {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        let identifier = ObjectIdentifier(window)
        DispatchQueue.main.async { [weak self, weak window] in
            guard
                let self,
                let window,
                self.presentedWindows[identifier]?.window === window,
                ApplicationPresentationPolicy.shouldReaffirmWorkspaceFocus(
                    isApplicationActive: NSApp.isActive,
                    isWindowKey: window.isKeyWindow
                )
            else { return }

            // Menu-bar menu dismissal may have handed activation back to the
            // previous app after the synchronous presentation above.
            self.applyActivationMode(.regular)
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func windowWillClose(_ window: NSWindow) {
        let identifier = ObjectIdentifier(window)
        if let presented = presentedWindows.removeValue(forKey: identifier) {
            NotificationCenter.default.removeObserver(presented.closeObserver)
        }
        DispatchQueue.main.async { [weak self] in
            self?.reconcileActivationPolicy()
        }
    }

    private func reconcileActivationPolicy() {
        guard hasFinishedLaunching else { return }
        pruneReleasedWindows()
        let mode = ApplicationPresentationPolicy.activationMode(
            hidesDockIcon: hidesDockIcon,
            presentedWorkspaceCount: presentedWindows.count,
            isPreparingToPresentWorkspace: isPreparingToPresentWorkspace
        )
        applyActivationMode(mode)
    }

    private func pruneReleasedWindows() {
        let releasedIdentifiers = presentedWindows.compactMap { identifier, presented in
            presented.window == nil ? identifier : nil
        }
        for identifier in releasedIdentifiers {
            if let presented = presentedWindows.removeValue(forKey: identifier) {
                NotificationCenter.default.removeObserver(presented.closeObserver)
            }
        }
        dormantWindows = dormantWindows.filter { $0.value.window != nil }
    }

    private func applyActivationMode(_ mode: ApplicationPresentationPolicy.ActivationMode) {
        guard let application = NSApp else { return }
        applyActivationMode(mode, to: application)
    }

    private func applyActivationMode(
        _ mode: ApplicationPresentationPolicy.ActivationMode,
        to application: NSApplication
    ) {
        let policy = mode.appKitPolicy
        guard application.activationPolicy() != policy else { return }
        _ = application.setActivationPolicy(policy)
    }
}

/// A zero-size AppKit bridge that reports the NSWindow SwiftUI attached to a
/// workspace. It intentionally owns no window state.
struct WorkspaceWindowReporter: NSViewRepresentable {
    let workspace: ApplicationPresentationController.Workspace

    func makeNSView(context: Context) -> ReportingView {
        ReportingView(workspace: workspace)
    }

    func updateNSView(_ nsView: ReportingView, context: Context) {
        nsView.workspace = workspace
        nsView.reportAttachedWindow()
    }

    final class ReportingView: NSView {
        var workspace: ApplicationPresentationController.Workspace
        private weak var reportedWindow: NSWindow?

        init(workspace: ApplicationPresentationController.Workspace) {
            self.workspace = workspace
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            reportAttachedWindow()
        }

        func reportAttachedWindow() {
            guard let window, reportedWindow !== window else { return }
            reportedWindow = window
            ApplicationPresentationController.shared.register(
                window: window,
                workspace: workspace
            )
        }
    }
}
