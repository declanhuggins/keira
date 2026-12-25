// SPDX-License-Identifier: MIT
import AppKit

// Never start a desktop, capture service, or project from an unconfigured launch.
umask(0o077)
let environment = ProcessInfo.processInfo.environment
do {
    let channel = try HostChannel(environment)
    do {
        try channel.respond(starting: true)
        let config = try Launch(environment)
        // Preview surfaces and fixed-size exports only need a run loop for
        // timers and host commands. Never register a GUI application for them.
        let app = config.size == nil ? NSApplication.shared : nil
        if let app, !app.setActivationPolicy(.prohibited) {
            throw ProviderError.configuration("background activation policy")
        }
        let playback = try Playback(config: config, channel: channel)
        try playback.start()
        withExtendedLifetime(playback) {
            if let app { app.run() } else { CFRunLoopRun() }
        }
    } catch {
        try channel.respond(error: error)
        exit(EXIT_FAILURE)
    }
} catch {
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    exit(EXIT_FAILURE)
}
