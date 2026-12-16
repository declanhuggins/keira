import SwiftUI

@main
struct KEIRAiOSApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            AppRootView()
                .environment(model)
                .tint(KEIRATheme.motionViolet)
        }
    }
}
