import Darwin
import Foundation

/// Only a dedicated Scene process has an unambiguous wallpaper owner.
/// A warm switch can reuse the PID, so include the apply operation as well.
struct SceneResourceSource: Hashable, Sendable {
    let projectID: String
    let processID: pid_t
    let operationID: UUID
}

struct SceneResourceCounters: Equatable, Sendable {
    let startTime: UInt64
    let cpuTicks: UInt64
    let footprint: UInt64
    let interruptWakeups: UInt64
    let energyNanojoules: UInt64?

    static func read(processID: pid_t) -> Self? {
        guard processID > 0 else { return nil }
        var info = rusage_info_v6()
        func readUsage(_ flavor: Int32) -> Bool {
            withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(processID, flavor, $0) == 0
                }
            }
        }
        // V0 is the common prefix and remains useful without energy counters.
        let reportsEnergy = readUsage(RUSAGE_INFO_V6)
        guard reportsEnergy || readUsage(RUSAGE_INFO_V0), info.ri_proc_exit_abstime == 0 else { return nil }
        let (cpu, overflow) = info.ri_user_time.addingReportingOverflow(info.ri_system_time)
        guard !overflow else { return nil }
        return Self(
            startTime: info.ri_proc_start_abstime,
            cpuTicks: cpu,
            footprint: info.ri_phys_footprint,
            interruptWakeups: info.ri_interrupt_wkups,
            energyNanojoules: reportsEnergy && info.ri_energy_nj > 0 ? info.ri_energy_nj : nil
        )
    }
}

struct SceneResourceUsage: Identifiable, Equatable, Sendable {
    struct Interval: Equatable, Sendable {
        let seconds: Double
        let cpuPercent: Double
        let interruptWakeupsPerSecond: Double
        let energyMillijoules: Double?
    }

    let id: String
    let providerCount: Int
    let footprintBytes: Int64?
    let interval: Interval?
}

/// Lives only while the Performance page is visible. CPU time and wall time
/// share the Mach absolute clock. Only wakeup rates need conversion to seconds.
struct SceneResourceMeter {
    private var previous: [SceneResourceSource: SceneResourceCounters] = [:]
    private var previousTime: UInt64?
    private let secondsPerTick: Double

    init(secondsPerTick: Double? = nil) {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        self.secondsPerTick = secondsPerTick ?? Double(timebase.numer) / Double(timebase.denom) / 1e9
    }

    mutating func sample(
        _ sources: [SceneResourceSource],
        now: UInt64 = mach_absolute_time(),
        read: (pid_t) -> SceneResourceCounters? = SceneResourceCounters.read
    ) -> [SceneResourceUsage] {
        var current: [SceneResourceSource: SceneResourceCounters] = [:]
        var seen = Set<pid_t>()
        let groups = Dictionary(grouping: sources.filter { seen.insert($0.processID).inserted },
                                by: \.projectID)
        defer {
            previous = current
            previousTime = now
        }

        let ticks = previousTime.map { now > $0 ? Double(now - $0) : 0 } ?? 0
        let seconds = ticks * secondsPerTick
        var result: [SceneResourceUsage] = []
        for (id, members) in groups.sorted(by: { $0.key < $1.key }) {
            var footprint: UInt64 = 0
            var cpuTicks = 0.0
            var wakeups = 0.0
            var energy = 0.0
            var hasEnergy = true
            var complete = true
            // Ignore long intervals after sleep or a blocked run loop.
            var comparable = seconds > 0 && seconds <= 10 &&
                previous.keys.filter { $0.projectID == id }.count == members.count

            for member in members {
                guard let sample = read(member.processID) else {
                    complete = false
                    continue
                }
                current[member] = sample
                footprint += sample.footprint
                guard let old = previous[member], sample.startTime == old.startTime,
                      sample.cpuTicks >= old.cpuTicks, sample.interruptWakeups >= old.interruptWakeups else {
                    comparable = false
                    continue
                }
                cpuTicks += Double(sample.cpuTicks - old.cpuTicks)
                wakeups += Double(sample.interruptWakeups - old.interruptWakeups)
                if let energyNow = sample.energyNanojoules, let energyThen = old.energyNanojoules,
                   energyNow >= energyThen {
                    energy += Double(energyNow - energyThen)
                } else {
                    hasEnergy = false
                }
            }

            let interval: SceneResourceUsage.Interval? = complete && comparable ? .init(
                seconds: seconds,
                cpuPercent: 100 * cpuTicks / ticks,
                interruptWakeupsPerSecond: wakeups / seconds,
                energyMillijoules: hasEnergy ? energy / 1e6 : nil
            ) : nil
            result.append(.init(id: id, providerCount: members.count,
                                footprintBytes: complete ? Int64(clamping: footprint) : nil,
                                interval: interval))
        }
        return result
    }
}
