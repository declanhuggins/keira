import SwiftUI

private enum AutomationTarget: Identifiable, Hashable {
    case trigger(WallpaperTrigger)
    case space

    var id: Self { self }
    var title: String {
        switch self {
        case .trigger(.light): "Light Mode"
        case .trigger(.dark): "Dark Mode"
        case .trigger(let trigger): trigger.title
        case .space: "This Space"
        }
    }
}

struct WallpaperAutomationView: View {
    let store: WallpaperStore
    private let automation = WallpaperAutomation.shared
    @State private var choosing: AutomationTarget?
    @State private var editingLocation = false

    var body: some View {
        Form {
            Section {
                assignment(.trigger(.light), symbol: "sun.max")
                assignment(.trigger(.dark), symbol: "moon")
            } header: {
                Text("Appearance")
            } footer: {
                Text("Wallpapers follow the appearance you set in General.")
            }

            Section {
                assignment(.trigger(.sunrise), symbol: "sunrise")
                assignment(.trigger(.sunset), symbol: "sunset")
                LabeledContent("Location") {
                    if let lat = automation.rules.latitude, let lon = automation.rules.longitude {
                        Text("\(lat, specifier: "%.2f")°, \(lon, specifier: "%.2f")°")
                    }
                    Button { editingLocation = true } label: {
                        Text(automation.rules.latitude == nil ? "Set Location…" : "Edit…").frame(minWidth: 72)
                    }
                    .settingsButton()
                }
            } header: {
                Text("Sunrise & Sunset")
            } footer: {
                if automation.rules.latitude == nil {
                    Text("Set a location to calculate sunrise and sunset on this Mac.")
                }
            }

            Section {
                assignment(.space, symbol: "rectangle.on.rectangle")
            } header: {
                Text("Mac Spaces")
            } footer: {
                Text("Switch to a desktop to assign its wallpaper. Assignments last until Keira quits.")
            }

            Section {
                DisclosureGroup("Shortcuts & Focus") {
                    Text("Use Shortcuts or Siri to change wallpapers or pause playback.")
                    Text("For a temporary wallpaper, add Keira as a Focus Filter in System Settings → Focus.")
                }
            }
        }
        .keiraSettingsFormStyle()
        .sheet(item: $choosing) { target in
            AutomationPicker(store: store, target: target, currentID: currentID(target)) { project in
                switch target {
                case .trigger(let trigger): automation.set(trigger, to: project.id)
                case .space: automation.assignCurrentSpace(project)
                }
            }
        }
        .sheet(isPresented: $editingLocation) { SolarLocationEditor(automation: automation) }
    }

    private func currentID(_ target: AutomationTarget) -> String? {
        switch target {
        case .trigger(let trigger): automation.rules.selections[trigger]
        case .space: automation.activeSpaceID
        }
    }

    private func assignment(_ target: AutomationTarget, symbol: String) -> some View {
        let id = currentID(target)
        return LabeledContent {
            if let id {
                if let project = store.project(withID: id), store.allowsAutomation(project) {
                    AutomationThumbnail(store: store, project: project)
                    Text(verbatim: store.automationTitle(project)).lineLimit(1)
                        .help(store.automationTitle(project))
                } else {
                    Text("Unavailable").foregroundStyle(.secondary)
                }
            }
            Button { choosing = target } label: {
                Text(id == nil ? "Choose…" : "Change…").frame(minWidth: 72)
            }
                .settingsButton()
                .accessibilityLabel("Choose wallpaper for \(target.title)")
            if id != nil {
                Button {
                    switch target {
                    case .trigger(let trigger): automation.set(trigger, to: nil)
                    case .space: automation.clearCurrentSpace()
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Remove wallpaper for \(target.title)")
                .accessibilityLabel("Remove wallpaper for \(target.title)")
            }
        } label: {
            Label(target.title, systemImage: symbol).fixedSize()
        }
    }
}

private extension WallpaperStore {
    func automationTitle(_ project: WallpaperProject) -> String {
        project.translatesTitle ? titleIndex.translations[project.title] ?? project.title : project.title
    }
}

private struct AutomationThumbnail: View {
    let store: WallpaperStore
    let project: WallpaperProject

    var body: some View {
        Color.clear.frame(width: 44, height: 28)
            .overlay {
                ProjectPreview(project: project, contentRevision: store.libraryContentGeneration,
                               playsAnimatedPreview: false)
                    .id(project.id)
            }
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .accessibilityHidden(true)
    }
}

private struct AutomationPicker: View {
    let store: WallpaperStore
    let target: AutomationTarget
    let currentID: String?
    let assign: (WallpaperProject) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selection: String?

    var body: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let results = store.projects.filter {
            store.allowsAutomation($0) && (store.titleIndex.matches($0, query: term)
                || $0.workshopID?.contains(term) == true)
        }
        let selected = results.first { $0.id == selection }
        VStack(alignment: .leading, spacing: 14) {
            Text("Choose a Wallpaper for \(target.title)").font(.headline)
            TextField("Search wallpapers", text: $query).textFieldStyle(.roundedBorder)
            List(results, selection: $selection) { project in
                HStack {
                    AutomationThumbnail(store: store, project: project)
                    Text(verbatim: store.automationTitle(project)).lineLimit(1)
                    Spacer()
                    if currentID == project.id { Image(systemName: "checkmark").accessibilityLabel("Assigned") }
                }
                .tag(project.id)
            }
            .border(.separator)
            .overlay {
                if results.isEmpty {
                    Text(term.isEmpty ? "No compatible wallpapers in your library." : "No matching wallpapers.")
                        .foregroundStyle(.secondary)
                }
            }
            Text("A matching rule can replace your wallpaper or collection immediately. Rules run while Keira is open.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Assign") {
                    guard let selected, store.allowsAutomation(selected) else { return }
                    assign(selected)
                    dismiss()
                }
                .disabled(selected == nil || selection == currentID)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460, height: 424)
    }
}

struct SolarCoordinates: Equatable {
    let latitude: Double
    let longitude: Double

    init?(_ latitude: String, _ longitude: String) {
        func parse(_ value: String) -> Double? {
            Double(value.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: ",", with: "."))
        }
        guard let lat = parse(latitude), let lon = parse(longitude),
              (-90...90).contains(lat), (-180...180).contains(lon) else { return nil }
        self.latitude = lat
        self.longitude = lon
    }
}

private struct SolarLocationEditor: View {
    let automation: WallpaperAutomation
    @Environment(\.dismiss) private var dismiss
    @State private var latitude = ""
    @State private var longitude = ""

    var body: some View {
        let coordinates = SolarCoordinates(latitude, longitude)
        VStack(alignment: .leading, spacing: 14) {
            Text("Sunrise & Sunset").font(.headline)
            Text("Enter approximate coordinates. Use negative numbers for south or west. Your location stays on this Mac.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Form {
                TextField("Latitude", text: $latitude, prompt: Text("−90 to 90"))
                TextField("Longitude", text: $longitude, prompt: Text("−180 to 180"))
            }
            .formStyle(.columns)
            HStack {
                if automation.rules.latitude != nil {
                    Button("Clear Location", role: .destructive) {
                        automation.setCoordinates(latitude: nil, longitude: nil)
                        dismiss()
                    }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    guard let coordinates else { return }
                    automation.setCoordinates(latitude: coordinates.latitude, longitude: coordinates.longitude)
                    dismiss()
                }
                .disabled(coordinates == nil)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 410)
        .onAppear {
            latitude = automation.rules.latitude.map { String($0) } ?? ""
            longitude = automation.rules.longitude.map { String($0) } ?? ""
        }
    }
}
