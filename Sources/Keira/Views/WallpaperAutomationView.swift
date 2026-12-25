import SwiftUI
import CoreLocation
import MapKit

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
    @State private var showsShortcuts = false

    var body: some View {
        Form {
            Section {
                assignment(.trigger(.light), symbol: "sun.max")
                assignment(.trigger(.dark), symbol: "moon")
            } header: {
                Text("Appearance")
            }

            Section {
                assignment(.trigger(.sunrise), symbol: "sunrise")
                assignment(.trigger(.sunset), symbol: "sunset")
                LabeledContent("Location") {
                    if let name = automation.rules.locationName {
                        Text(verbatim: name).lineLimit(1).help(name)
                    } else if let lat = automation.rules.latitude, let lon = automation.rules.longitude {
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
                if automation.rules.latitude == nil && (automation.rules.selections[.sunrise] != nil || automation.rules.selections[.sunset] != nil) {
                    Text("Set a location to activate these rules.")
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
                SettingsDisclosureRow(title: "Shortcuts & Focus", isExpanded: $showsShortcuts)
                if showsShortcuts {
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
                    SettingsWallpaperIcon(store: store, project: project)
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

struct SettingsWallpaperIcon: View {
    let store: WallpaperStore
    let project: WallpaperProject

    var body: some View {
        Color.clear.frame(width: 28, height: 28)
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
                    SettingsWallpaperIcon(store: store, project: project)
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
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Assign") {
                    guard let selected, store.allowsAutomation(selected) else { return }
                    assign(selected)
                    dismiss()
                }
                .help("A matching rule can replace the current wallpaper or collection immediately.")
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

@MainActor @Observable
private final class SolarLocationLookup: NSObject, @preconcurrency CLLocationManagerDelegate {
    struct Place: Identifiable {
        let name: String
        let coordinate: CLLocationCoordinate2D
        var id: String { name }
    }

    private(set) var results: [Place] = []
    private(set) var message: String?
    private(set) var locating = false
    private(set) var searching = false
    @ObservationIgnored private var manager: CLLocationManager?
    @ObservationIgnored private var search: MKLocalSearch?
    @ObservationIgnored private var requested = false

    func cancel() {
        search?.cancel()
        search = nil
        manager?.delegate = nil
        manager?.stopUpdatingLocation()
        manager = nil
        requested = false
        searching = false
        locating = false
        message = nil
        results = []
    }

    func locate() {
        cancel()
        locating = true
        let manager = CLLocationManager()
        self.manager = manager
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
        manager.delegate = self
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        } else {
            locationManagerDidChangeAuthorization(manager)
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard self.manager === manager else { return }
        switch manager.authorizationStatus {
        case .notDetermined: break
        case .denied, .restricted:
            cancel()
            message = "Location access is off. Search for a city or enable Keira in Location Services."
        default:
            guard !requested else { return }
            requested = true
            manager.requestLocation()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard self.manager === manager else { return }
        cancel()
        guard let location = locations.last, location.horizontalAccuracy >= 0,
              CLLocationCoordinate2DIsValid(location.coordinate) else {
            message = "Location unavailable. Try a city instead."
            return
        }
        // Solar timing only needs city-level precision.
        let point = location.coordinate
        results = [Place(name: "Current location", coordinate: .init(
            latitude: (point.latitude * 100).rounded() / 100,
            longitude: (point.longitude * 100).rounded() / 100))]
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard self.manager === manager else { return }
        cancel()
        message = "Location unavailable. Try again or search for a city."
    }

    func findCity(_ query: String) {
        cancel()
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        request.resultTypes = .address
        if #available(macOS 15, *) { request.addressFilter = MKAddressFilter(including: .locality) }
        let lookup = MKLocalSearch(request: request)
        search = lookup
        searching = true
        Task { @MainActor [weak self] in
            let response = try? await lookup.start()
            guard let self, self.search === lookup else { return }
            self.search = nil
            self.searching = false
            var names = Set<String>()
            self.results = (response?.mapItems ?? []).compactMap { item in
                let name: String?
                let coordinate: CLLocationCoordinate2D
                if #available(macOS 26, *) {
                    name = item.address?.fullAddress ?? item.name
                    coordinate = item.location.coordinate
                } else {
                    let mark = item.placemark
                    guard let city = mark.locality else { return nil }
                    name = [city, mark.administrativeArea, mark.country].compactMap { $0 }.joined(separator: ", ")
                    coordinate = mark.coordinate
                }
                guard let name, !name.isEmpty, names.insert(name).inserted,
                      CLLocationCoordinate2DIsValid(coordinate) else { return nil }
                return Place(name: name, coordinate: coordinate)
            }
            if self.results.isEmpty { self.message = "No cities found. Try adding a state or country." }
        }
    }
}

private struct SolarLocationEditor: View {
    let automation: WallpaperAutomation
    @Environment(\.dismiss) private var dismiss
    @State private var lookup = SolarLocationLookup()
    @State private var query = ""
    @State private var manual = false
    @State private var latitude = ""
    @State private var longitude = ""

    @State private var selection: String?

    private var selectedPlace: SolarLocationLookup.Place? {
        lookup.results.first { $0.id == selection }
    }

    var body: some View {
        let coordinates = SolarCoordinates(latitude, longitude)
        VStack(alignment: .leading, spacing: 14) {
            Label("Sunrise & Sunset", systemImage: "sun.horizon")
                .font(.headline)
            Group {
                if manual {
                    VStack(alignment: .leading, spacing: 14) {
                        Button { manual = false } label: {
                            Label("Back to Search", systemImage: "chevron.backward")
                        }
                        .buttonStyle(.link)
                        Form {
                            TextField("Latitude", text: $latitude, prompt: Text("−90 to 90"))
                            TextField("Longitude", text: $longitude, prompt: Text("−180 to 180"))
                        }
                        .formStyle(.columns)
                        .textFieldStyle(.roundedBorder)
                    }
                } else {
                    locationSearch
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider()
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
                    if manual, let coordinates {
                        automation.setCoordinates(latitude: coordinates.latitude, longitude: coordinates.longitude)
                    } else if !manual, let place = selectedPlace {
                        automation.setCoordinates(latitude: place.coordinate.latitude,
                                                  longitude: place.coordinate.longitude, name: place.name)
                    } else { return }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(manual ? coordinates == nil : selectedPlace == nil)
            }
        }
        .padding(20).frame(width: 430, height: 290)
        .onAppear {
            latitude = automation.rules.latitude.map { String($0) } ?? ""
            longitude = automation.rules.longitude.map { String($0) } ?? ""
        }
        .onDisappear { lookup.cancel() }
    }

    private var locationSearch: some View {
        VStack(alignment: .leading, spacing: 10) {
            KeiraNativeSearchField(text: $query, placeholder: "Search cities in Apple Maps", controlSize: .regular)
                .fixedSize(horizontal: false, vertical: true)
                .onChange(of: query) {
                    selection = nil
                    lookup.cancel()
                }
                .task(id: query) {
                    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !term.isEmpty else { return }
                    do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                    guard !Task.isCancelled, !lookup.locating else { return }
                    lookup.findCity(term)
                }
            Group {
                if !lookup.results.isEmpty {
                    List(lookup.results, selection: $selection) { place in
                        Label(place.name, systemImage: "mappin.and.ellipse")
                            .padding(.vertical, 4)
                            .tag(place.id)
                    }
                    .listStyle(.inset)
                    .scrollContentBackground(.hidden)
                    .onAppear { selection = lookup.results.first?.id }
                } else if lookup.locating || lookup.searching {
                    ProgressView().controlSize(.small)
                } else {
                    VStack(spacing: 0) {
                        if let message = lookup.message {
                            Text(message).foregroundStyle(.secondary)
                                .multilineTextAlignment(.center).padding(.horizontal, 12)
                                .frame(maxHeight: .infinity)
                        } else {
                            locationAction("Use Current Location", symbol: "location") { lookup.locate() }
                                .help("Check this Mac’s approximate location once.")
                        }
                        Divider().padding(.leading, 38)
                        locationAction("Enter Coordinates", symbol: "globe") { manual = true }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private func locationAction(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol).foregroundStyle(Color.accentColor).frame(width: 18)
                Text(title)
                Spacer()
                Image(systemName: "chevron.forward").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .controlHoverHighlight(in: .rect(cornerRadius: 9))
    }
}
