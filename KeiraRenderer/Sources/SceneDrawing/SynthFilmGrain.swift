// SPDX-License-Identifier: MIT
import Foundation
import SceneInput

/// Verify both authored stages before selecting a fixed sampled effect.
/// Ordinary effect manifests keep their existing generic implementations.
enum SampledEffectLayout: String {
    case grain = "df897657bc78ca998bf6cd8f97666b9452e979ae7db762d468bc636e890aecfe"
    case tint = "bad50608d29fdc6c0f3a2ad09e559ca367385b28cf8b62f32fce4ab4ceacf2c5"

    func resolve(path: String, overrides: [Object], resources: SceneResources,
                 bindings: Bindings) throws -> Object? {
        guard overrides.count <= 1 else { return nil }
        var material: Object
        do {
            let effect = try resources.json(path)
            guard let stages = effect["passes"] as? [Object], stages.count == 1,
                  let reference = stages[0]["material"] as? String else { return nil }
            let data = try resources.json(reference)
            guard let passes = data["passes"] as? [Object], passes.count == 1,
                  let shader = passes[0]["shader"] as? String, !shader.isEmpty, shader.utf8.count <= 256 else { return nil }
            let prefix = shader.hasPrefix("shaders/") ? shader : "shaders/" + shader
            let vert = try resources.archive.shaderData(at: prefix + ".vert")
            let frag = try resources.archive.shaderData(at: prefix + ".frag")
            guard MeshProgram.identity(vertex: vert, fragment: frag) == rawValue else { return nil }
            try effect.rejectActive(["fbos", "commands"])
            try stages[0].rejectActive(["bind", "target", "command"])
            material = passes[0]
        } catch SceneInputError.missing { return nil }

        let update = overrides.first ?? [:]
        for source in [material, update] { try source.rejectActive(["bind", "target", "command", "vertexshader"]) }
        for key in ["combos", "constantshadervalues"] {
            guard let initial = (material.present(key) ?? Object()) as? Object,
                  let edited = (update.present(key) ?? Object()) as? Object,
                  initial.count <= 16, edited.count <= 16 else { throw SceneDrawingError.invalid("sampled effect parameters") }
            material[key] = initial.merging(edited) { _, value in value }
        }
        let defaults: [Any] = self == .grain ? [NSNull(), "util/noise"] : []
        let slots = update.present("textures") ?? material.present("textures") ?? defaults
        guard let textures = slots as? [Any], textures.count == 2 || (self == .grain && textures.count == 3),
              textures[0] is NSNull || textures[0] as? String == "", let map = textures[1] as? String,
              !map.isEmpty, map.utf8.count <= 512 else {
            throw SceneDrawingError.invalid("sampled effect samplers")
        }
        material["textures"] = textures
        material["constantshadervalues"] = try MaterialStep.parameters(material, bindings: bindings)
        return material
    }
}

/// Projected lighting uses the supplied ramp. Red and blue carry the
/// unlit surface and green stores the strength of the colored light.
enum SynthTintWave {
    static let source = """
    float3 sampledTint(texture2d<float> ramp, constant float4 *u, float2 uv, float aspect, float3 base) {
        constexpr sampler tile(coord::normalized, address::repeat, filter::linear);
        float speed = u[1].x;
        float shift = speed * abs(speed) * u[0].y;
        float2 coord = u[5].x > 0.5f ? float2(0.5f) : float2(uv.x, 1.0f - uv.y);
        float mode = u[4].x;
        float2 lookup;
        if (mode <= 0.1f) {
            float2 offset = (coord - 0.5f) * float2(1, aspect);
            lookup = float2(length(offset) * u[3].x - shift, 0);
        } else if (mode >= 1.1f) {
            lookup = float2(shift, 0);
        } else {
            lookup = float2(coord.x + shift, -coord.y);
        }
        float3 light = ramp.sample(tile, lookup).rgb;
        return float3(base.r, base.r * 1.4f, base.b) + light * (base.g * u[2].x);
    }
    """
}

enum SynthFilmGrain {
    static let source = """
    float4 sampledGrain(texture2d<float> scene, texture2d<float> signal, constant float4 *u,
                        float2 uv, float aspect, float4 original, float coverage) {
        if (u[5].x <= 0.0f) return original;
        constexpr sampler linearEdge(address::clamp_to_edge, filter::linear);
        constexpr sampler linearTile(address::repeat, filter::linear);
        float now = u[0].y, phase = fract(now);
        float2 tintShift = smoothstep(float2(-0.5f), float2(0.5f), sin(float2(21, 39) * now));
        tintShift = tintShift * 0.0003f + float2(0.0005f, -0.0005f);
        float3 exposed = float3(scene.sample(linearEdge, uv + float2(tintShift.x, 0)).r,
                                original.g, scene.sample(linearEdge, uv + float2(tintShift.y, 0)).b);
        exposed /= max(original.a, 0.00001f);
        float2 editor = float2(uv.x, 1 - uv.y);
        float2 scale = float2(aspect, -1) * u[3].x;
        float2 a = (editor + phase) * scale;
        float2 b = (editor - 2.5f * phase) * scale * 0.52f;
        float3 slow = signal.sample(linearTile, a * float2(0.5f, 1)).rgb;
        float3 fast = signal.sample(linearTile, b * float2(0.5f, 1)).gbr;
        if (u[7].x > 0) {
            float3 coefficients(0.11f, 0.59f, 0.3f);
            slow = float3(dot(slow, coefficients));
            fast = float3(dot(fast, coefficients));
        }
        float3 noise = pow(saturate(slow * fast), float3(clamp(u[4].x, 0.0f, 5.0f)));
        float amount = coverage * clamp(u[2].x, 0.0f, 5.0f);
        float3 mixed = mix(exposed, blendRGB(exposed, noise, int(clamp(u[6].x, 0.0f, 32.0f))), saturate(amount * 0.4f));
        mixed += saturate(amount) * smoothstep(float3(0.7f), float3(1), noise);
        float2 first = signal.sample(linearTile, a * float2(0.01f, 1)).rg;
        float2 second = signal.sample(linearTile, b * float2(0.001f, 0.2f)).rg;
        if (min(first.x, second.x) >= 0.9f) mixed += first.y * second.y;
        return float4(mix(original.rgb, mixed * original.a, saturate(u[5].x)), original.a);
    }
    """
}
