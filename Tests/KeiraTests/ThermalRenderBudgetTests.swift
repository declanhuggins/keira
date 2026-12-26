import XCTest
@testable import Keira

final class ThermalRenderBudgetTests: XCTestCase {
    func testPressureAppliesImmediatelyAndRecoveryMustBeSustained() {
        var budget = ThermalRenderBudget()
        XCTAssertEqual(budget.update(.fair, uptime: 0), .normal)
        XCTAssertEqual(budget.update(.serious, uptime: 1), .serious)
        XCTAssertEqual(budget.update(.fair, uptime: 2), .serious)
        XCTAssertEqual(budget.update(.critical, uptime: 10), .critical)
        XCTAssertEqual(budget.update(.serious, uptime: 11), .critical)
        XCTAssertEqual(budget.update(.critical, uptime: 65), .critical)
        XCTAssertEqual(budget.update(.serious, uptime: 66), .critical)
        XCTAssertEqual(budget.update(.serious, uptime: 125), .critical)
        XCTAssertEqual(budget.update(.serious, uptime: 126), .serious)
        XCTAssertEqual(budget.update(.nominal, uptime: 127), .serious)
        XCTAssertEqual(budget.update(.fair, uptime: 187), .normal)
    }

    func testLimitsCombinePerAxisAndRespectManualPause() {
        let preferences = PlaybackPreferences(
            batteryPowerBehavior: .keepRunning,
            frameRate: .fps60,
            batteryRenderLimits: .init(frameRate: .fps15, resolutionScale: .threeQuarters),
            thermalRenderLimits: ThermalRenderBudget.seriousLimits
        )
        var state = PlaybackPolicyState()
        XCTAssertNil(PlaybackPolicyEvaluator.evaluate(state: state, preferences: preferences).batteryRenderLimits)
        state.thermalLevel = .serious
        let serious = PlaybackPolicyEvaluator.evaluate(state: state, preferences: preferences)
        XCTAssertEqual(serious.action, .play)
        XCTAssertEqual(serious.frameRate, .fps30)
        XCTAssertEqual(serious.batteryRenderLimits?.resolutionScale, .twoThirds)

        state.isOnBatteryPower = true
        let combined = PlaybackPolicyEvaluator.evaluate(state: state, preferences: preferences)
        XCTAssertEqual(combined.frameRate, .fps15)
        XCTAssertEqual(combined.batteryRenderLimits?.resolutionScale, .twoThirds)
        state.thermalLevel = .critical
        state.isManuallyPaused = true
        let critical = PlaybackPolicyEvaluator.evaluate(state: state, preferences: preferences)
        XCTAssertEqual(critical.action, .pause)
        XCTAssertEqual(critical.frameRate, .fps15)
        XCTAssertEqual(critical.batteryRenderLimits?.resolutionScale, .half)
        state.thermalLevel = .normal
        XCTAssertEqual(PlaybackPolicyEvaluator.evaluate(state: state, preferences: preferences).batteryRenderLimits,
                       preferences.batteryRenderLimits)
    }

    func testThermalBudgetNeverRaisesNormalSettingsAndCanBeDisabled() {
        var preferences = PlaybackPreferences(
            frameRate: .fps15,
            thermalRenderLimits: ThermalRenderBudget.seriousLimits
        )
        var state = PlaybackPolicyState()
        state.thermalLevel = .serious
        let decision = PlaybackPolicyEvaluator.evaluate(state: state, preferences: preferences)
        XCTAssertEqual(decision.frameRate, .fps15)
        XCTAssertEqual(decision.batteryRenderLimits?.limitResolution(.half), .half)
        preferences.thermalRenderLimits = nil
        state.thermalLevel = .critical
        XCTAssertNil(PlaybackPolicyEvaluator.evaluate(state: state, preferences: preferences).batteryRenderLimits)
    }

    @MainActor
    func testSettingIsEnabledByDefaultAndPersistsOptOut() throws {
        let suite = "KeiraThermalTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = UserSettings(defaults: defaults)
        XCTAssertTrue(settings.reducesRenderingWhenHot)
        XCTAssertEqual(settings.playbackPreferences.thermalRenderLimits, ThermalRenderBudget.seriousLimits)
        settings.reducesRenderingWhenHot = false
        let restored = UserSettings(defaults: defaults)
        XCTAssertFalse(restored.reducesRenderingWhenHot)
        XCTAssertNil(restored.playbackPreferences.thermalRenderLimits)
    }
}
