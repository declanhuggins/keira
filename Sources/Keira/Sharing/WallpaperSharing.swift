import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct WallpaperSharingActions: View {
    let store: WallpaperStore
    let projects: [WallpaperProject]

    var body: some View {
        Button("Share…", systemImage: "square.and.arrow.up") {
            WallpaperSharing.begin(projects, store: store, save: false)
        }
        Button("Save a Copy…", systemImage: "square.and.arrow.down") {
            WallpaperSharing.begin(projects, store: store, save: true)
        }
    }
}

@MainActor
extension WallpaperStore {
    func importWallpaperArchives(_ urls: [URL]) {
        let progress = SharingProgress("Importing wallpapers…")
        progress.run {
            var count = 0
            var notes = Set<String>()
            var errors = [String]()
            for url in urls {
                if Task.isCancelled { break }
                do {
                    let installed = try await WallpaperArchive.install(url, paths: .current)
                    count += 1
                    notes.formUnion(installed.notes)
                    try self.restoreSharedSettings(installed)
                } catch is CancellationError { break }
                catch { errors.append("\(url.lastPathComponent) — \(error.localizedDescription)") }
            }
            progress.finish()
            if count > 0 {
                if self.isRefreshing { await self.refreshAndWait() }
                await self.refreshAndWait()
            }
            let message = "Imported \(count) of \(urls.count) wallpapers."
            if !errors.isEmpty || !notes.isEmpty || ApplicationPresentationController.shared.libraryWindow?.isVisible != true {
                WallpaperSharing.report(message, details: errors + notes.sorted())
            } else {
                self.presentNotice(UserNotice(message: message, style: .success))
            }
        }
    }
}

/// A picker is independent of the transient SwiftUI menu that created it.
/// Retain its files through the service callback, not just picker dismissal.
@MainActor
final class WallpaperSharing: NSObject, @preconcurrency NSSharingServicePickerDelegate, NSSharingServiceDelegate {
    nonisolated static let fileExtension = "keirawallpaper"
    nonisolated static let type = UTType(exportedAs: "com.keiraengine.keira.wallpaper", conformingTo: .zip)
    nonisolated static func isArchive(_ url: URL) -> Bool {
        url.isFileURL && !url.hasDirectoryPath && [fileExtension, "zip"].contains(url.pathExtension.lowercased())
    }

    private static var sessions = [UUID: WallpaperSharing]()
    private let id = UUID()
    private let folder: URL
    private let picker: NSSharingServicePicker
    private var service: NSSharingService?

    init(files: [URL], folder: URL) {
        self.folder = folder
        picker = NSSharingServicePicker(items: files)
        super.init()
        picker.delegate = self
    }

    func show(in view: NSView) {
        Self.sessions[id] = self
        let point = view.convert(view.window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil)
        let anchor = view.bounds.contains(point) ? point : NSPoint(x: view.bounds.midX, y: view.bounds.midY)
        picker.show(relativeTo: NSRect(origin: anchor, size: .init(width: 1, height: 1)), of: view, preferredEdge: .minY)
    }

    func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker,
                              delegateFor sharingService: NSSharingService) -> (any NSSharingServiceDelegate)? { self }

    func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker,
                              didChoose service: NSSharingService?) {
        self.service = service
        if service == nil { finish() }
    }

    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) { finish() }

    func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: Error) {
        finish()
        if (error as NSError).code != NSUserCancelledError {
            Self.report("Couldn’t share wallpapers", details: [error.localizedDescription])
        }
    }

    static func endSessions() {
        for session in Array(sessions.values) { session.finish() }
    }

    private func finish() {
        Self.sessions[id] = nil
        try? FileManager.default.removeItem(at: folder)
    }

    static func begin(_ projects: [WallpaperProject], store: WallpaperStore, save: Bool) {
        guard !projects.isEmpty else { return }
        let window = ApplicationPresentationController.shared.libraryWindow
        let items = projects.map { store.sharingItem(for: $0) }
        DispatchQueue.main.async {
            let files = Set(items.flatMap { $0.selectedFiles.values })
            if !files.isEmpty, !review("Include selected files from outside the project?", lines: files.sorted(),
                                       action: "Include Files") { return }
            let destination = save ? chooseDestination(items) : nil
            if save && destination == nil { return }
            let progress = SharingProgress("Preparing wallpapers…")
            progress.run {
                var temp: URL?
                defer {
                    progress.finish()
                    if let temp { try? FileManager.default.removeItem(at: temp) }
                }
                do {
                    let folder = try WallpaperArchive.temporaryFolder()
                    temp = folder
                    let results = try await prepare(items, folder: folder, approved: files,
                                                    ext: destination?.ext ?? fileExtension)
                    progress.finish()
                    try Task.checkCancellation()
                    let lines = results.filter { !$0.notes.isEmpty }.flatMap {
                        [$0.file.lastPathComponent] + $0.notes + $0.names.map { "  " + $0 } + [""]
                    }
                    if !lines.isEmpty, !review("Review wallpaper files", lines: lines,
                                                action: save ? "Save" : "Continue") { return }
                    if let destination {
                        let saving = SharingProgress("Saving wallpapers…")
                        saving.run {
                            defer {
                                saving.finish()
                                try? FileManager.default.removeItem(at: folder)
                            }
                            do {
                                let saved = try await saveCopies(results, destination: destination)
                                NSWorkspace.shared.activateFileViewerSelecting(saved)
                            } catch is CancellationError {}
                            catch { report("Couldn’t save wallpapers", details: [error.localizedDescription]) }
                        }
                        temp = nil
                    } else {
                        guard let window = window ?? ApplicationPresentationController.shared.libraryWindow,
                              let view = window.contentView else {
                            throw SharingFailure("Open the Library and choose Share again.")
                        }
                        NSApp.activate()
                        window.makeKeyAndOrderFront(nil)
                        let session = WallpaperSharing(files: results.map(\.file), folder: folder)
                        temp = nil
                        session.show(in: view)
                    }
                } catch is CancellationError {}
                catch { report("Couldn’t prepare wallpapers", details: [error.localizedDescription]) }
            }
        }
    }

    nonisolated static func prepare(_ items: [WallpaperShareItem], folder: URL, approved: Set<String>,
                                    ext: String) async throws -> [WallpaperArchive.Export] {
        var results = [WallpaperArchive.Export]()
        var used = Set<String>()
        for item in items {
            try Task.checkCancellation()
            var base = item.baseName
            var suffix = 2
            while !used.insert(base.lowercased()).inserted {
                base = "\(item.baseName) \(suffix)"
                suffix += 1
            }
            let file = folder.appendingPathComponent(base).appendingPathExtension(ext)
            do { results.append(try await WallpaperArchive.export(item, to: file, approvedFiles: approved)) }
            catch is CancellationError { throw CancellationError() }
            catch { throw SharingFailure("\(item.project.title) — \(error.localizedDescription)") }
        }
        return results
    }

    private struct Destination: Sendable {
        let url: URL
        let ext: String
    }

    private static func chooseDestination(_ items: [WallpaperShareItem]) -> Destination? {
        let panel: NSSavePanel
        if items.count == 1 {
            panel = NSSavePanel()
            panel.nameFieldStringValue = items[0].baseName + "." + fileExtension
            panel.allowedContentTypes = [type]
            panel.isExtensionHidden = false
        } else {
            let open = NSOpenPanel()
            open.canChooseDirectories = true
            open.canChooseFiles = false
            open.canCreateDirectories = true
            open.prompt = "Save Copies"
            open.message = "Choose a folder for \(items.count) wallpapers."
            panel = open
        }
        let format = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 300, height: 28))
        format.setAccessibilityLabel("File format")
        format.addItems(withTitles: ["Keira Wallpaper (.keirawallpaper)", "ZIP Archive (.zip)"])
        class FormatTarget: NSObject {
            weak var panel: NSSavePanel?
            @MainActor @objc func changed(_ sender: NSPopUpButton) {
                guard let panel, !(panel is NSOpenPanel) else { return }
                let zip = sender.indexOfSelectedItem == 1
                let base = (panel.nameFieldStringValue as NSString).deletingPathExtension
                panel.allowedContentTypes = [zip ? .zip : WallpaperSharing.type]
                panel.nameFieldStringValue = base + "." + (zip ? "zip" : WallpaperSharing.fileExtension)
            }
        }
        let target = FormatTarget()
        target.panel = panel
        format.target = target
        format.action = #selector(FormatTarget.changed(_:))
        panel.accessoryView = format
        (panel as? NSOpenPanel)?.isAccessoryViewDisclosed = true
        guard withExtendedLifetime(target, { panel.runModal() }) == .OK, let url = panel.url else { return nil }
        return Destination(url: url, ext: format.indexOfSelectedItem == 1 ? "zip" : fileExtension)
    }

    nonisolated private static func saveCopies(_ results: [WallpaperArchive.Export], destination: Destination) async throws -> [URL] {
        var saved = [URL]()
        for result in results {
            let chosen = results.count == 1 ? destination.url : destination.url.appendingPathComponent(result.file.lastPathComponent)
            let parent = chosen.deletingLastPathComponent().resolvingSymlinksInPath()
            let file = parent.appendingPathComponent(chosen.lastPathComponent)
            let stage = parent.appendingPathComponent(".keira-\(UUID())")
            let (input, size) = try WallpaperZIP.readFile(result.file)
            defer { try? input.close() }
            let output = try WallpaperZIP.createFile(stage)
            defer { try? output.close(); try? FileManager.default.removeItem(at: stage) }
            _ = try WallpaperZIP.copy(input, count: size, to: output)
            try output.close()
            try Task.checkCancellation()
            guard renamex_np(stage.path, file.path, UInt32(RENAME_EXCL)) == 0 else {
                throw SharingFailure("Couldn’t create \(file.lastPathComponent). Choose a new name or empty folder. \(saved.count) saved.")
            }
            saved.append(file)
        }
        return saved
    }

    static func report(_ message: String, details: [String]) {
        _ = review(message, lines: details, action: nil)
    }

    private static func review(_ message: String, lines: [String], action: String?) -> Bool {
        let alert = NSAlert()
        alert.messageText = message
        let body = lines.joined(separator: "\n")
        if body.count < 350 {
            alert.informativeText = body
        } else {
            let scroll = NSScrollView(frame: .init(x: 0, y: 0, width: 440, height: 240))
            scroll.hasVerticalScroller = true
            let text = NSTextView(frame: scroll.bounds)
            text.isEditable = false
            text.string = body
            text.isVerticallyResizable = true
            text.textContainer?.widthTracksTextView = true
            scroll.documentView = text
            alert.accessoryView = scroll
        }
        alert.addButton(withTitle: action ?? "OK")
        if action != nil { alert.addButton(withTitle: "Cancel") }
        return alert.runModal() == .alertFirstButtonReturn
    }
}

@MainActor
private final class SharingProgress: NSObject {
    private let panel = NSPanel(contentRect: .init(x: 0, y: 0, width: 320, height: 76),
                                styleMask: [.titled], backing: .buffered, defer: false)
    private var task: Task<Void, Never>?
    private var display: Task<Void, Never>?

    init(_ title: String) {
        super.init()
        panel.title = title
        let spinner = NSProgressIndicator(frame: .init(x: 25, y: 24, width: 26, height: 26))
        spinner.style = .spinning
        panel.contentView?.addSubview(spinner)
        spinner.startAnimation(nil)
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelWork))
        cancel.frame = .init(x: 200, y: 20, width: 100, height: 32)
        cancel.keyEquivalent = "\u{1b}"
        panel.contentView?.addSubview(cancel)
    }

    func run(_ operation: @escaping @MainActor () async -> Void) {
        task = Task { await operation() }
        display = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            panel.center()
            panel.makeKeyAndOrderFront(nil)
        }
    }

    func finish() {
        display?.cancel()
        panel.orderOut(nil)
        task = nil
    }

    @objc private func cancelWork() { task?.cancel() }
}
