import AppKit
import CoreAudio
import Foundation

/// Reads Core Audio's public per-process output state without capturing audio.
/// Keira and its Scene provider are excluded so a wallpaper cannot trigger its
/// own "another app is playing audio" rule.
@MainActor
enum ApplicationAudioActivityProvider {
    private static let excludedBundleIdentifiers: Set<String> = [
        "com.keiraengine.keira",
        "com.keiraengine.keira.scene-renderer",
        "com.keiraengine.keira.wallpaper-extension",
    ]

    static func isAnotherApplicationPlayingAudio() -> Bool {
        !activeProcessIDs().isEmpty
    }

    static func activeProcessIDs() -> Set<pid_t> {
        let currentProcessIdentifier = ProcessInfo.processInfo.processIdentifier
        return Set(audioProcessObjectIDs().compactMap { objectID -> pid_t? in
            guard
                scalarProperty(
                    kAudioProcessPropertyIsRunningOutput,
                    objectID: objectID,
                    as: UInt32.self
                ) == 1,
                let rawProcessIdentifier = scalarProperty(
                    kAudioProcessPropertyPID,
                    objectID: objectID,
                    as: pid_t.self
                ),
                rawProcessIdentifier != currentProcessIdentifier,
                !SceneRuntimeManager.activeProviderPIDs.contains(rawProcessIdentifier)
            else {
                return nil
            }

            let process = NSRunningApplication(processIdentifier: rawProcessIdentifier)
            return !isWallpaperOutput(bundleIdentifier: process?.bundleIdentifier,
                                      localizedName: process?.localizedName) ? rawProcessIdentifier : nil
        })
    }

    static func isWallpaperOutput(bundleIdentifier: String?, localizedName: String?) -> Bool {
        guard let bundleIdentifier else { return false }
        if excludedBundleIdentifiers.contains(bundleIdentifier) { return true }

        // Core Audio reports WebKit's GPU process for a WKWebView. The helper
        // ID is shared across apps, but its localized name includes the host
        // (e.g. “Keira Graphics and Media”). Avoid matching the translated suffix.
        guard bundleIdentifier == "com.apple.WebKit.GPU", let localizedName else { return false }
        return localizedName.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .contains { $0.caseInsensitiveCompare("KEIRA") == .orderedSame }
    }

    private static func audioProcessObjectIDs() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var byteCount: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &byteCount
        ) == noErr else {
            return []
        }

        var objectIDs = [AudioObjectID](
            repeating: kAudioObjectUnknown,
            count: Int(byteCount) / MemoryLayout<AudioObjectID>.stride
        )
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &byteCount,
            &objectIDs
        ) == noErr else {
            return []
        }
        return objectIDs
    }

    private static func scalarProperty<Value>(
        _ selector: AudioObjectPropertySelector,
        objectID: AudioObjectID,
        as _: Value.Type
    ) -> Value? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let storage = UnsafeMutableRawPointer.allocate(
            byteCount: MemoryLayout<Value>.size,
            alignment: MemoryLayout<Value>.alignment
        )
        defer { storage.deallocate() }
        storage.initializeMemory(as: UInt8.self, repeating: 0, count: MemoryLayout<Value>.size)
        var byteCount = UInt32(MemoryLayout<Value>.size)
        guard AudioObjectGetPropertyData(
            objectID,
            &address,
            0,
            nil,
            &byteCount,
            storage
        ) == noErr else {
            return nil
        }
        return storage.load(as: Value.self)
    }
}
