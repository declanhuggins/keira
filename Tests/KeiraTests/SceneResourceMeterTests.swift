import SwiftUI
import XCTest
@testable import Keira

final class SceneResourceMeterTests: XCTestCase {
    @MainActor
    func testUsageHeightIsStableBetweenFirstAndLaterSamples() {
        func height(_ interval: SceneResourceUsage.Interval?) -> CGFloat {
            let sample = SceneResourceUsage(id: "A", providerCount: 1, footprintBytes: 1024, interval: interval)
            return NSHostingView(rootView: SceneUsageRows(usage: sample).frame(width: 420)).fittingSize.height
        }
        let initial = height(nil)
        XCTAssertGreaterThan(initial, 0)
        for energy in [nil, 75.3] {
            let sample = SceneResourceUsage.Interval(seconds: 2, cpuPercent: 20,
                interruptWakeupsPerSecond: 60, energyMillijoules: energy)
            XCTAssertEqual(height(sample), initial, accuracy: 0.5)
        }
    }

    private let source = SceneResourceSource(projectID: "A", processID: 32, operationID: UUID())

    private func counter(cpu: UInt64, start: UInt64 = 10, energy: UInt64? = nil) -> SceneResourceCounters {
        SceneResourceCounters(startTime: start, cpuTicks: cpu, footprint: 2048,
                              interruptWakeups: cpu / 10, energyNanojoules: energy)
    }

    func testMultipleProvidersAggregateOnlyMatchingWallpapers() throws {
        let clone = SceneResourceSource(projectID: "A", processID: 42, operationID: UUID())
        let other = SceneResourceSource(projectID: "B", processID: 55, operationID: UUID())
        let sources = [other, clone, source, source]
        var meter = SceneResourceMeter(secondsPerTick: 0.01)
        let initial = meter.sample(sources, now: 100) { _ in counter(cpu: 10, energy: 1_000_000) }
        XCTAssertEqual(initial.map(\.id), ["A", "B"])
        XCTAssertEqual(initial[0].providerCount, 2)
        XCTAssertEqual(initial[0].footprintBytes, 4096)
        XCTAssertNil(initial[0].interval)

        let next = meter.sample(sources, now: 300) { pid in
            pid == 55 ? counter(cpu: 30) : counter(cpu: 160, energy: 4_500_000)
        }
        let a = try XCTUnwrap(next[0].interval)
        XCTAssertEqual(a.seconds, 2)
        XCTAssertEqual(a.cpuPercent, 150)
        XCTAssertEqual(a.interruptWakeupsPerSecond, 15)
        XCTAssertEqual(a.energyMillijoules, 7)
        let b = try XCTUnwrap(next[1].interval)
        XCTAssertEqual(b.cpuPercent, 10)
        XCTAssertNil(b.energyMillijoules)
    }

    func testProcessAndProjectChangesResetBaselines() {
        var meter = SceneResourceMeter(secondsPerTick: 0.01)
        _ = meter.sample([source], now: 100) { _ in counter(cpu: 10) }
        let replaced = meter.sample([source], now: 200) { _ in counter(cpu: 20, start: 11) }
        XCTAssertNil(replaced.first?.interval)
        let switched = SceneResourceSource(projectID: "B", processID: source.processID, operationID: UUID())
        XCTAssertNil(meter.sample([switched], now: 300) { _ in
            counter(cpu: 30, start: 11)
        }.first?.interval)
        let reapplied = SceneResourceSource(projectID: "B", processID: switched.processID, operationID: UUID())
        XCTAssertNil(meter.sample([reapplied], now: 400) { _ in
            counter(cpu: 40, start: 11)
        }.first?.interval)
        XCTAssertTrue(meter.sample([], now: 500).isEmpty)
        XCTAssertNil(meter.sample([reapplied], now: 600) { _ in
            counter(cpu: 50, start: 11)
        }.first?.interval)
    }

    func testIncompleteReadAndChangedDisplayCountNeverProducePartialTotals() {
        var meter = SceneResourceMeter(secondsPerTick: 0.01)
        let clone = SceneResourceSource(projectID: "A", processID: 67, operationID: UUID())
        let both = [source, clone]
        _ = meter.sample(both, now: 100) { _ in counter(cpu: 10) }
        let missing = meter.sample(both, now: 200) { id in id == 67 ? nil : counter(cpu: 20) }
        XCTAssertNil(missing.first?.footprintBytes)
        XCTAssertNil(missing.first?.interval)
        XCTAssertNil(meter.sample(both, now: 300) { _ in counter(cpu: 30) }.first?.interval)
        XCTAssertNil(meter.sample([source], now: 400) { _ in counter(cpu: 40) }.first?.interval)
        XCTAssertNotNil(meter.sample([source], now: 500) { _ in counter(cpu: 50) }.first?.interval)
        XCTAssertNil(meter.sample([source], now: 500) { _ in counter(cpu: 51) }.first?.interval)
        XCTAssertNil(meter.sample([source], now: 2000) { _ in counter(cpu: 90) }.first?.interval)
        XCTAssertNil(meter.sample([source], now: 2100) { _ in counter(cpu: 20) }.first?.interval)
    }

    func testOnlyCurrentTestProcessIsSampled() throws {
        let counters = try XCTUnwrap(SceneResourceCounters.read(processID: getpid()))
        XCTAssertGreaterThan(counters.footprint, 0)
        XCTAssertGreaterThan(counters.cpuTicks, 0)
        XCTAssertNil(SceneResourceCounters.read(processID: -1))
    }
}
