import SwiftUI

struct WallpaperAutomationView: View {
    let store: WallpaperStore
    private let automation = WallpaperAutomation.shared
    @State private var latitude = ""
    @State private var longitude = ""

    private var coordinates: (Double, Double)? {
        guard let lat = Double(latitude), let lon = Double(longitude),
              (-90...90).contains(lat), (-180...180).contains(lon) else { return nil }
        return (lat, lon)
    }

    var body: some View {
        Form {
            Section("Wallpaper Changes") {
                ForEach(WallpaperTrigger.allCases) { trigger in
                    LabeledContent(trigger.title) {
                        if let id = automation.rules.selections[trigger] {
                            Text(store.project(withID: id)?.title ?? "Unavailable").lineLimit(1)
                            Button("Remove") { automation.set(trigger, to: nil) }
                        } else {
                            Text("Off").foregroundStyle(.secondary)
                        }
                    }
                }
                Text("Control-click a wallpaper in the library and choose Automate to assign it. Changes run while Keira is open and replace the current collection.").font(.callout)
            }
            Section("Sunrise and Sunset") {
                TextField("Latitude", text: $latitude, prompt: Text("−90 to 90"))
                TextField("Longitude", text: $longitude, prompt: Text("−180 to 180"))
                HStack {
                    Button("Save Coordinates") {
                        guard let (lat, lon) = coordinates else { return }
                        automation.setCoordinates(latitude: lat, longitude: lon)
                    }.disabled(coordinates == nil)
                    Button("Clear") {
                        latitude = ""
                        longitude = ""
                        automation.setCoordinates(latitude: nil, longitude: nil)
                    }
                }
                Text(automation.rules.latitude == nil
                     ? "Enter approximate decimal degrees, negative for south or west. Coordinates stay on this Mac."
                     : "Coordinates saved on this Mac. Changes follow local daylight at these coordinates.")
                    .font(.callout)
            }
            Section("Spaces") {
                LabeledContent("Assignments this session", value: "\(automation.spaceCount)")
                Button("Forget This Space") { automation.clearCurrentSpace() }.disabled(automation.activeSpaceID == nil)
                Text("Keira switches the active wallpaper when you change desktops. Assignments last until Keira quits.").font(.callout)
            }
            Section("Shortcuts and Focus") {
                Text("Use Shortcuts, Spotlight or Siri to set a wallpaper, toggle playback or advance a collection. In System Settings → Focus, add a Keira Focus Filter to temporarily change the wallpaper.")
            }
        }
        .formStyle(.grouped)
        .onAppear {
            latitude = automation.rules.latitude.map { String($0) } ?? ""
            longitude = automation.rules.longitude.map { String($0) } ?? ""
        }
    }
}
