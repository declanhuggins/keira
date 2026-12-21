import SwiftUI

@main
struct KeiraiOSApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            AppRootView()
                .environment(model)
                .tint(KeiraTheme.motionViolet)
        }
    }
}
