// SPDX-License-Identifier: MIT
import Foundation
import simd

/// Translations apply after the baked pose and before the inverse bind.
struct ScriptBoneMotion {
    struct Impulse {
        let time: Double
        let displacement, velocity: SIMD3<Float>

        // Solve a damped spring analytically between samples, avoiding an
        // unbounded number of simulation steps after a pause or a seek.
        func sample(_ now: Double) -> (SIMD3<Float>, SIMD3<Float>) {
            let elapsed = now - time
            guard elapsed >= 0, elapsed < 3 else { return (.zero, .zero) }
            let t = Float(elapsed)
            let a = displacement, b = (velocity + a * 6) / 15
            let s = sin(t * 15), c = cos(t * 15), decay = exp(-6 * t)
            let offset = (a * c + b * s) * decay
            return (offset, (b * c - a * s) * (15 * decay) - offset * 6)
        }
    }

    var impulses = [Int: Impulse]()
    var positions = [Int: SIMD3<Float>]()

    func apply(to matrix: inout simd_float4x4, bone: Int, time: Double) {
        if let position = positions[bone] {
            matrix.columns.3 = SIMD4(position, 1)
        } else if let impulse = impulses[bone] {
            matrix.columns.3 += SIMD4(impulse.sample(time).0, 0)
        }
    }
}

/// A frame-local sample for each touched rig. Handles only reference the
/// selected layer. A failed script tick cannot move a bone or add velocity.
final class ScriptBoneChanges {
    private var samples = [Int: ScenePuppet.Pose]()
    private var edits = [Int: ScriptBoneMotion]()

    func result(_ layer: Int, puppet: ScenePuppet, rewind: Bool) -> ScriptBoneMotion {
        edits[layer] ?? ScriptBoneMotion(impulses: rewind ? [:] : puppet.boneEdits.impulses)
    }

    func invoke(layer: Int, puppet: ScenePuppet, method: SceneScriptProgram.Method, args: [ScriptValue],
                frame: ScriptFrame, world: () throws -> simd_double4x4) throws -> ScriptValue {
        guard puppet.scriptedBones else { throw ScriptValue.invalid }
        if method == .getBoneCount, args.isEmpty { return .number(Double(puppet.boneCount)) }
        if method == .getBoneIndex, args.count == 1, case .text(let name) = args[0] {
            return .number(Double(puppet.boneIndex(name) ?? -1))
        }
        guard let first = args.first, case .number(let raw) = first, let index = Int(exactly: raw),
              (0..<puppet.boneCount).contains(index) else { throw ScriptValue.invalid }
        let transform = try world()
        var motion = result(layer, puppet: puppet, rewind: frame.rewind)
        if method == .getBoneTransform, args.count == 1 {
            if samples[layer] == nil { samples[layer] = try puppet.pose(at: frame.time, scripted: false) }
            guard var pose = samples[layer]?.world[index] else { throw ScriptValue.invalid }
            motion.apply(to: &pose, bone: index, time: frame.time)
            let matrix = transform * simd_double4x4(columns: (Vector(pose[0]), Vector(pose[1]), Vector(pose[2]), Vector(pose[3])))
            let data = (0..<16).map { matrix[$0 / 4][$0 % 4] }
            guard data.allSatisfy({ abs($0) <= 10_000_000 }) else { throw ScriptValue.invalid }
            return .transform(data)
        }
        guard args.count == 2, abs(simd_determinant(transform)) > 1e-12 else { throw ScriptValue.invalid }
        let local: SIMD4<Double>
        if method == .setBoneTransform, case .transform(let columns) = args[1], columns.count == 16 {
            local = simd_inverse(transform) * SIMD4(columns[12], columns[13], columns[14], 1)
        } else if method == .applyBonePhysicsImpulse, case .vector(let impulse, 3) = args[1] {
            local = simd_inverse(transform) * SIMD4(impulse.x, impulse.y, impulse.z, 0)
        } else { throw ScriptValue.invalid }
        guard all(abs(local) .<= 10_000_000) else { throw ScriptValue.invalid }
        let value = SIMD3(Float(local.x), Float(local.y), Float(local.z))
        if method == .setBoneTransform {
            motion.positions[index] = value
            motion.impulses[index] = nil
        } else {
            let (displacement, velocity) = motion.impulses[index]?.sample(frame.time) ?? (.zero, .zero)
            guard all(abs(velocity + value) .<= 10_000_000) else { throw ScriptValue.invalid }
            motion.impulses[index] = .init(time: frame.time, displacement: displacement, velocity: velocity + value)
        }
        edits[layer] = motion
        return .undefined
    }
}
