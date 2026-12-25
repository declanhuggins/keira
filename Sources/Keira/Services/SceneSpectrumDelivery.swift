// SPDX-License-Identifier: MIT
import Darwin
import Foundation
import KeiraAudioBridge

/// A shared, opt-in Core Audio lease, held only while a listening Scene is
/// playing. The child sees quantized amplitudes, never PCM or a capture handle.
@MainActor
final class SceneSpectrumDelivery {
    private var delivery: Task<Void, Never>?

    static func enabled(environment: [String: String], capabilities: Set<String>) -> Bool {
        environment["SCENE_AUDIO_LIVE"] == "1" && environment["SCENE_AUDIO_DISABLE"] == "0"
            && environment["KEIRA_SCENE_PREPARE"] != "1" && environment["KEIRA_SCENE_PREVIEW_SURFACE"] != "1"
            && environment["KEIRA_SCENE_RENDITION_PIXEL_WIDTH"] == nil
            && capabilities.contains("host-spectrum-v1")
    }

    static func packet(_ values: [Float]) -> Data? {
        guard values.count == 128 else { return nil }
        let bins = Data(values.map { a -> UInt8 in
            guard a.isFinite else { return 0 }
            return UInt8((min(1, max(0, a)) * 255).rounded())
        })
        // Preserve the original 0...1 packet for old providers. Loud accents
        // use a second byte per band only when needed, still below PIPE_BUF.
        var extra = ""
        if values.contains(where: { $0.isFinite && $0 > 1 }) {
            let peaks = Data(values.map { value -> UInt8 in
                guard value.isFinite, value > 1 else { return 0 }
                return UInt8(((min(value, 6) - 1) * 51).rounded())
            })
            extra = ",\"peaks\":\"\(peaks.base64EncodedString())\""
        }
        return Data("{\"command\":\"set-spectrum-v1\",\"bins\":\"\(bins.base64EncodedString())\"\(extra)}\n".utf8)
    }

    func start(pipe: FileHandle) {
        guard delivery == nil else { return }
        delivery = Task { @MainActor [weak pipe] in
            guard !Task.isCancelled, pipe != nil else { return }
            let monitor = KeiraSystemAudioSpectrumMonitor.shared()
            // A failed tap still increments the monitor's consumer count.
            let available = monitor.beginConsuming()
            defer { monitor.endConsuming() }
            guard available else { return }
            var values = [Float](repeating: 0, count: 128)
            var previous: Data?
            while !Task.isCancelled, let channel = pipe {
                let hasFrame = values.withUnsafeMutableBufferPointer { buffer in
                    monitor.copyLatestSceneSpectrum(buffer.baseAddress!, count: UInt(buffer.count))
                }
                if !hasFrame { values = [Float](repeating: 0, count: 128) }
                if let data = Self.packet(values), previous != data, Self.send(data, to: channel.fileDescriptor) {
                    previous = data
                }
                do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
            }
        }
    }

    // Packet is smaller than PIPE_BUF. One nonblocking write either completes
    // in full or drops this frame. Control messages stay on the same actor.
    static func send(_ data: Data, to fd: Int32) -> Bool {
        guard fd >= 0, data.count <= 512 else { return false }
        let flags = fcntl(fd, F_GETFL)
        let suppressSignals = fcntl(fd, F_GETNOSIGPIPE)
        guard flags >= 0, suppressSignals >= 0, fcntl(fd, F_SETNOSIGPIPE, 1) == 0 else { return false }
        defer { _ = fcntl(fd, F_SETNOSIGPIPE, suppressSignals) }
        guard fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { return false }
        defer { _ = fcntl(fd, F_SETFL, flags) }
        return data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) } == data.count
    }

    func stop() {
        delivery?.cancel()
        delivery = nil
    }

    deinit { delivery?.cancel() }
}
