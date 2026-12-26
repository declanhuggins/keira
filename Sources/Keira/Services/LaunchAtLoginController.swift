import ServiceManagement

enum LaunchAtLoginDefaultPolicy {
    static func shouldEnable(hasAppliedDefault: Bool, isEnabled: Bool) -> Bool {
        !hasAppliedDefault && !isEnabled
    }
}

struct LaunchAtLoginController {
    private static let appliedDefaultKey = "application.didApplyLaunchAtLoginDefault"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    func enableByDefaultIfNeeded() throws {
        let hasAppliedDefault = defaults.bool(forKey: Self.appliedDefaultKey)
        if LaunchAtLoginDefaultPolicy.shouldEnable(
            hasAppliedDefault: hasAppliedDefault,
            isEnabled: isEnabled
        ) {
            try updateRegistration(enabled: true)
        }

        guard !hasAppliedDefault else { return }
        defaults.set(true, forKey: Self.appliedDefaultKey)
    }

    func setEnabled(_ enabled: Bool) throws {
        // An explicit user choice always supersedes the one-time default,
        // including when macOS rejects the requested registration change.
        defaults.set(true, forKey: Self.appliedDefaultKey)
        try updateRegistration(enabled: enabled)
    }

    private func updateRegistration(enabled: Bool) throws {
        if enabled {
            guard SMAppService.mainApp.status != .enabled else { return }
            try SMAppService.mainApp.register()
        } else {
            guard SMAppService.mainApp.status != .notRegistered else { return }
            try SMAppService.mainApp.unregister()
        }
    }
}
