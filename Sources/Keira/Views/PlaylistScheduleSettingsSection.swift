import SwiftUI

struct PlaylistDuration {
    let hours: Int
    let minutes: Int
    let seconds: Int

    init(_ interval: TimeInterval) {
        let total = interval.isFinite ? Int(min(Double(Int32.max), max(1, interval.rounded()))) : 1
        hours = total / 3600
        minutes = total / 60 % 60
        seconds = total % 60
    }

    func updating(hours: Int? = nil, minutes: Int? = nil, seconds: Int? = nil) -> TimeInterval {
        let total = (hours ?? self.hours) * 3600 + (minutes ?? self.minutes) * 60 + (seconds ?? self.seconds)
        return TimeInterval(max(1, total))
    }

    var summary: String {
        [hours > 0 ? "\(hours)h" : nil, minutes > 0 ? "\(minutes)m" : nil, seconds > 0 ? "\(seconds)s" : nil]
            .compactMap { $0 }.joined(separator: " ")
    }
}

struct PrecisePlaylistIntervalEditor: View {
    let title: String
    @Binding var interval: TimeInterval

    var body: some View {
        let duration = PlaylistDuration(min(interval, 169 * 3600 - 1))
        let minimumSeconds = duration.hours == 0 && duration.minutes == 0 ? 1 : 0
        LabeledContent(title) {
            HStack(spacing: 12) {
                durationPart("Hours", suffix: "hr", value: duration.hours, range: 0...168) {
                    interval = duration.updating(hours: $0)
                }
                durationPart("Minutes", suffix: "min", value: duration.minutes, range: 0...59) {
                    interval = duration.updating(minutes: $0)
                }
                durationPart("Seconds", suffix: "sec", value: duration.seconds, range: minimumSeconds...59) {
                    interval = duration.updating(seconds: $0)
                }
            }
            .fixedSize()
            .frame(height: 26)
        }
    }

    private func durationPart(
        _ name: String, suffix: String, value: Int, range: ClosedRange<Int>,
        update: @escaping @MainActor @Sendable (Int) -> Void
    ) -> some View {
        HStack(spacing: 6) {
            Text("\(value) \(suffix)").monospacedDigit().frame(minWidth: 45, alignment: .trailing)
            Stepper(name, value: Binding(get: { value }, set: update), in: range)
                .labelsHidden()
                .frame(width: 22, height: 24)
                .accessibilityLabel("\(title), \(name)")
        }
    }
}

extension Array where Element == PlaylistScheduleWindow {
    mutating func removeReferences(to id: UUID) {
        for index in indices { self[index].itemIDs.removeAll { $0 == id } }
    }
}

extension WallpaperPlaylist {
    mutating func removeEntry(_ id: UUID) {
        items.removeAll { $0.id == id }
        scheduleWindows.removeReferences(to: id)
    }
}

enum PlaylistTiming {
    static func hasOverlap(_ windows: [PlaylistScheduleWindow]) -> Bool {
        var occupied = Set<Int>()
        for window in windows {
            for minute in 0..<1440 where window.contains(minuteOfDay: minute) {
                if !occupied.insert(minute).inserted { return true }
            }
        }
        return false
    }

    static func nextWindow(_ windows: [PlaylistScheduleWindow], interval: TimeInterval) -> PlaylistScheduleWindow? {
        let start = windows.last?.endMinuteOfDay ?? 480
        func available(_ minute: Int) -> Bool {
            !windows.contains { $0.contains(minuteOfDay: minute) }
        }
        guard let first = (start..<(start + 1440)).first(where: available) else { return nil }
        let end = ((first + 1)..<(first + 480)).first { !available($0) } ?? first + 480
        return PlaylistScheduleWindow(startMinuteOfDay: first, endMinuteOfDay: end, rotationInterval: interval)
    }
}

struct PlaylistScheduleSettingsSection: View {
    @Binding var windows: [PlaylistScheduleWindow]
    let items: [WallpaperPlaylistItem]
    let defaultInterval: TimeInterval
    let projectTitle: (WallpaperPlaylistItem) -> String?

    var body: some View {
        let next = PlaylistTiming.nextWindow(windows, interval: defaultInterval)
        Section {
            Button {
                if let next { windows.append(next) }
            } label: {
                Label("Add Time Window", systemImage: "plus")
            }
            .disabled(next == nil)
        } header: {
            Text("Daily Schedule")
        } footer: {
            if PlaylistTiming.hasOverlap(windows) {
                Label("Time windows overlap. Adjust the times before saving.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            } else {
                Text(next == nil ? "The schedule covers the full day." :
                     "Outside these times, the collection follows the default rotation.")
            }
        }

        ForEach($windows) { $window in
            let id = window.id
            PlaylistScheduleWindowRow(window: $window, items: items, projectTitle: projectTitle,
                                      remove: { windows.removeAll { $0.id == id } })
        }
    }
}

private struct PlaylistScheduleWindowRow: View {
    @Binding var window: PlaylistScheduleWindow
    let items: [WallpaperPlaylistItem]
    let projectTitle: (WallpaperPlaylistItem) -> String?
    let remove: () -> Void

    var body: some View {
        Section {
            HStack(spacing: 12) {
                Text("From")
                DatePicker("Start time", selection: minuteBinding(\.startMinuteOfDay),
                           displayedComponents: [.hourAndMinute]).labelsHidden().frame(width: 118, height: 26)
                Text("to")
                DatePicker("End time", selection: minuteBinding(\.endMinuteOfDay),
                           displayedComponents: [.hourAndMinute]).labelsHidden().frame(width: 118, height: 26)
                Spacer()
                Button(role: .destructive, action: remove) {
                    Label("Remove Time Window", systemImage: "trash").labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .controlHoverHighlight(in: .rect(cornerRadius: 5).inset(by: -4))
                .help("Remove this time window")
            }
            Picker("Wallpaper", selection: itemSelection) {
                Text("Rotate all wallpapers").tag("")
                ForEach(items) { item in
                    Text(projectTitle(item) ?? item.wallpaperID).lineLimit(1).tag(item.id.uuidString)
                }
            }
            .pickerStyle(.menu)
            .lineLimit(1)
            if window.itemIDs.isEmpty {
                PrecisePlaylistIntervalEditor(title: "Rotate every", interval: $window.rotationInterval)
            }
        } footer: {
            if window.startMinuteOfDay == window.endMinuteOfDay {
                Text("Equal start and end times cover the full day.")
            } else if window.startMinuteOfDay > window.endMinuteOfDay {
                Text("Ends the following day.")
            }
        }
    }

    private var itemSelection: Binding<String> {
        Binding(
            get: { window.itemIDs.first?.uuidString ?? "" },
            set: { value in
                window.itemIDs = UUID(uuidString: value).map { [$0] } ?? []
            }
        )
    }

    private func minuteBinding(
        _ keyPath: WritableKeyPath<PlaylistScheduleWindow, Int>
    ) -> Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(
                    byAdding: .minute,
                    value: window[keyPath: keyPath],
                    to: Calendar.current.startOfDay(for: Date())
                ) ?? Date()
            },
            set: { date in
                let components = Calendar.current.dateComponents([.hour, .minute], from: date)
                window[keyPath: keyPath] = (components.hour ?? 0) * 60 + (components.minute ?? 0)
            }
        )
    }
}
