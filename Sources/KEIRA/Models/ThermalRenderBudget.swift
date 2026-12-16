import Foundation

/// Tighten immediately but require a sustained recovery before relaxing the
/// budget. A budget change can require a graceful restart of a Scene helper.
struct ThermalRenderBudget: Sendable {
    enum Level: Int, Sendable {
        case normal, serious, critical

        func limits(serious: BatteryRenderLimits?) -> BatteryRenderLimits? {
            guard let serious else { return nil }
            switch self {
            case .normal: return nil
            case .serious: return serious
            case .critical: return serious.restricted(by: .init(frameRate: .fps15, resolutionScale: .half))
            }
        }
    }

    static let seriousLimits = BatteryRenderLimits(frameRate: .fps30, resolutionScale: .twoThirds)
    static let recoverySeconds: TimeInterval = 60
    private(set) var level = Level.normal
    private var recoveringSince: TimeInterval?

    mutating func update(_ thermalState: ProcessInfo.ThermalState, uptime: TimeInterval) -> Level {
        let requested: Level
        switch thermalState {
        case .nominal, .fair: requested = .normal
        case .serious: requested = .serious
        case .critical: requested = .critical
        @unknown default: requested = .normal
        }

        if requested.rawValue >= level.rawValue {
            recoveringSince = nil
            level = requested
        } else if let start = recoveringSince, uptime - start >= Self.recoverySeconds {
            recoveringSince = nil
            level = requested
        } else if recoveringSince == nil {
            recoveringSince = uptime
        }
        return level
    }
}

extension BatteryRenderLimits {
    func restricted(by other: BatteryRenderLimits?) -> BatteryRenderLimits {
        guard let other else { return self }
        return BatteryRenderLimits(
            frameRate: frameRate.rawValue <= other.frameRate.rawValue ? frameRate : other.frameRate,
            resolutionScale: other.limitResolution(resolutionScale)
        )
    }
}
