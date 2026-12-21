import Foundation

enum KeiraBrand {
    static let productName = "Keira"
    static let expandedName = "Keira Engine for Interactive Rendering & Animation"
    static let websiteDisplayName = "keiraengine.com"
    static let websiteURL = URL(string: "https://keiraengine.com")!
    private static let appURL = URL(string: "https://app.keiraengine.com")!
    static let updatesURL = appURL.appending(path: "updates")
    static let supportURL = appURL.appending(path: "support")
    static let privacyURL = appURL.appending(path: "privacy")
    static let helpURL = appURL.appending(path: "help")
}
