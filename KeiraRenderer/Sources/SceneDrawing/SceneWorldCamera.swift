// SPDX-License-Identifier: MIT

import Foundation
import simd

/// Perspective scenes supply eye, target and up in the same world coordinates
/// as their surfaces and lights. Keep that space intact until rasterization.
struct SceneWorldCamera {
    struct View {
        let clip: simd_float4x4
        let eye: SIMD3<Float>
    }

    private struct Frame {
        let eye: Vector
        let center: Vector
        let up: Vector
        let timestamp: Double

        func interpolated(to other: Frame, time: Double, twoKeys: Bool) -> Frame {
            let u = (time - timestamp) / (other.timestamp - timestamp)
            // With two poses the camera spline duplicates both endpoints.
            // Its endpoint speed is half the linear speed, not zero.
            let t = twoKeys ? u * (0.5 + u * (1.5 - u)) : u
            return Frame(eye: eye + (other.eye - eye) * t,
                         center: center + (other.center - center) * t,
                         up: up + (other.up - up) * t, timestamp: time)
        }
    }

    private struct Shot {
        let duration: Double
        let frames: [Frame]

        func sample(_ time: Double) -> Frame {
            for i in 1..<frames.count where frames[i].timestamp >= time {
                return frames[i - 1].interpolated(to: frames[i], time: time, twoKeys: frames.count == 2)
            }
            return frames[frames.count - 1]
        }
    }

    private let eye: Track
    private let center: Track
    private let up: Track
    private let fov: Track
    private let near: Double
    private let far: Double
    private let shots: [Shot]
    private let duration: Double

    var isStatic: Bool {
        if !shots.isEmpty { return shots.count == 1 && shots[0].frames.count == 1 && fov.isConstant }
        return eye.isConstant && center.isConstant && up.isConstant && fov.isConstant
    }

    init(camera: Object, general: Object, bindings: Bindings, resources: SceneResources) throws {
        eye = try bindings.track(camera, "eye", .zero, count: 3)
        center = try bindings.track(camera, "center", .zero, count: 3)
        up = try bindings.track(camera, "up", .zero, count: 3)
        fov = try bindings.track(camera["fov"] == nil ? general : camera, "fov", Vector(repeating: 50))
        near = try bindings.scalar(general, "nearz", 0.1)
        far = try bindings.scalar(general, "farz", 10_000)
        guard (0.001...1_000_000).contains(near), near + 0.001 < far, far <= 1_000_000 else {
            throw SceneDrawingError.invalid("camera clipping planes")
        }

        var shots = [Shot]()
        var count = 0
        if let paths = camera.present("paths") {
            guard let paths = paths as? [String], paths.count <= 8 else {
                throw SceneDrawingError.invalid("camera paths")
            }
            for path in paths {
                guard path.utf8.count <= 1_024, path.lowercased().hasSuffix(".json") else {
                    throw SceneDrawingError.invalid("camera path reference")
                }
                let file = try resources.json(path)
                let entries = try file.objects("paths", limit: 64)
                guard !entries.isEmpty, shots.count + entries.count <= 64 else {
                    throw SceneDrawingError.budget("camera shots")
                }
                for entry in entries {
                    let seconds = try bindings.scalar(entry, "duration")
                    let points = try entry.objects("transforms", limit: 512)
                    count += points.count
                    guard count <= 512 else { throw SceneDrawingError.budget("camera transforms") }
                    guard (0.001...86_400).contains(seconds), !points.isEmpty else {
                        throw SceneDrawingError.invalid("camera shot duration or key count")
                    }
                    var frames = [Frame]()
                    for point in points {
                        let t = try bindings.scalar(point, "timestamp", -1)
                        guard t > (frames.last?.timestamp ?? -1), t <= seconds,
                              point["eye"] != nil, point["center"] != nil, point["up"] != nil else {
                            throw SceneDrawingError.invalid("camera key")
                        }
                        let frame = try Frame(eye: bindings.vector(point, "eye"), center: bindings.vector(point, "center"),
                                              up: bindings.vector(point, "up"), timestamp: t)
                        _ = try Self.basis(for: frame)
                        frames.append(frame)
                    }
                    guard frames.first?.timestamp == 0 else { throw SceneDrawingError.invalid("camera start time") }
                    shots.append(Shot(duration: seconds, frames: frames))
                }
            }
        }
        self.shots = shots
        duration = shots.reduce(0) { $0 + $1.duration }
        if isStatic || (!shots.isEmpty && fov.isConstant) { _ = try view(at: 0, aspect: 1) }
    }

    private func frame(at time: Double) -> Frame {
        if duration > 0 {
            var phase = time.truncatingRemainder(dividingBy: duration)
            // Preserve authored order. Adjacent shots cut instead of
            // interpolating through unrelated geometry across a boundary.
            for shot in shots {
                if phase < shot.duration { return shot.sample(phase) }
                phase -= shot.duration
            }
            return shots[0].frames[0]
        }
        return Frame(eye: eye.at(time), center: center.at(time), up: up.at(time), timestamp: time)
    }

    private static func basis(for frame: Frame) throws -> (SIMD3<Double>, SIMD3<Double>, SIMD3<Double>) {
        let delta = frame.center - frame.eye
        let direction = SIMD3(delta.x, delta.y, delta.z)
        let up = SIMD3(frame.up.x, frame.up.y, frame.up.z)
        guard simd_length_squared(direction) > 1e-12, simd_length_squared(up) > 1e-12 else {
            throw SceneDrawingError.invalid("camera direction")
        }
        let forward = simd_normalize(direction)
        let side = simd_cross(forward, simd_normalize(up))
        guard simd_length_squared(side) > 1e-12 else { throw SceneDrawingError.invalid("camera up vector") }
        let right = simd_normalize(side)
        return (right, simd_cross(right, forward), forward)
    }

    func view(at time: Double, aspect: Double, offset: CGPoint = .zero) throws -> View {
        guard time.isFinite, time >= 0, aspect > 0, aspect.isFinite else {
            throw SceneDrawingError.invalid("camera projection")
        }
        let frame = frame(at: time)
        let degrees = fov.at(time).x
        guard (5...170).contains(degrees) else { throw SceneDrawingError.invalid("camera field of view") }
        let (right, up, forward) = try Self.basis(for: frame)
        let eye = SIMD3(frame.eye.x, frame.eye.y, frame.eye.z)
        func row(_ axis: SIMD3<Double>) -> SIMD4<Double> { SIMD4(axis, -simd_dot(axis, eye)) }
        let gain = 1 / tan(degrees * .pi / 360)
        let w = row(forward)
        // CIImage(mtlTexture:) uses bottom-left coordinates. Flip the
        // projected Y here. Metal clips to the depth interval [0, w].
        let x = row(right) * (gain / aspect) + w * offset.x
        let y = row(up) * -gain - w * offset.y
        let z = (w - SIMD4<Double>(0, 0, 0, near)) * (far / (far - near))
        let matrix = simd_float4x4(rows: [SIMD4<Float>(x), SIMD4<Float>(y), SIMD4<Float>(z), SIMD4<Float>(w)])
        guard (0...3).allSatisfy({ all(abs(matrix[$0]) .< SIMD4<Float>(repeating: 1e12)) }) else {
            throw SceneDrawingError.invalid("camera matrix")
        }
        return View(clip: matrix, eye: SIMD3<Float>(eye))
    }
}
