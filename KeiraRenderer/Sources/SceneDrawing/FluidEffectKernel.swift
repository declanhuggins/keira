// SPDX-License-Identifier: MIT

extension FluidEffectSolver {
    /// Planar incompressible flow in grid-cell units. Grid rows follow the
    /// source texture, with authored top-left emitter coordinates converted
    /// once at injection. Each dispatch reads only completed prior stages.
    static let kernel = """
    #include <metal_stdlib>
    using namespace metal;

    float2 jetDirection(float angle) { return float2(cos(angle), -sin(angle)); }
    float sourceWeight(float2 displacement, float radius) {
        return exp(-dot(displacement, displacement) / (2.0f * radius * radius));
    }
    float2 sourceOffset(float2 uv, float2 size, float2 shift, constant float4 *u, int emitter) {
        bool line = u[6].z != 0;
        float2 start = u[line ? 0 : emitter].xy;
        float2 offset = (uv - float2(start.x, 1.0f - start.y)) * size - shift;
        if (line) {
            float2 span = (u[1].xy - start) * float2(1, -1) * size;
            offset -= span * saturate(dot(offset, span) / max(dot(span, span), 1e-6f));
        }
        return offset;
    }

    kernel void fluid(uint2 xy [[thread_position_in_grid]], constant uint &stage [[buffer(0)]],
                      constant float4 *u [[buffer(1)]], constant float4 &cursor [[buffer(2)]],
                      texture2d<float> state [[texture(0)]], texture2d<float> field [[texture(1)]],
                      texture2d<float> mask [[texture(2)]], texture2d<float> color [[texture(3)]],
                      texture2d<float> image [[texture(4)]], texture2d<float, access::write> target [[texture(5)]]) {
        constexpr sampler edge(coord::normalized, address::clamp_to_edge, filter::linear);
        constexpr float dt = 1.0f / 30.0f;
        float2 extent = float2(target.get_width(), target.get_height());
        float2 uv = (float2(xy) + 0.5f) / extent;
        float2 size = float2(state.get_width(), state.get_height());
        float2 cell = 1.0f / size;
        if (stage == 17) {
            float4 normal = field.sample(edge, uv);
            float4 base = image.sample(edge, uv + normal.xy * cell);
            float4 tint = color.sample(edge, uv);
            float coverage = pow(saturate(normal.z), u[5].w) * u[6].y;
            // The untextured line layout uses a warm density gradient.
            float heat = u[6].z * saturate(normal.z);
            float3 hue = saturate(abs(fract(u[6].x + heat * 0.13f + float3(0, 2.0f/3.0f, 1.0f/3.0f)) * 6.0f - 3.0f) - 1.0f);
            hue = mix(hue, float3(1.0f), smoothstep(0.85f, 1.0f, heat));
            float relief = max(0.0f, 1.0f + dot(normal.xy, float2(-0.5f, 0.5f)));
            float4 overlay = float4(tint.rgb * hue * u[5].z * relief, saturate(tint.a)) * coverage;
            target.write(overlay + (1.0f - overlay.a) * base, xy);
            return;
        }
        float2 dx = float2(cell.x, 0), dy = float2(0, cell.y);
        float4 s = state.read(xy);
        float4 l = state.sample(edge, uv - dx), r = state.sample(edge, uv + dx);
        float4 b = state.sample(edge, uv - dy), t = state.sample(edge, uv + dy);
        float openness = 1.0f - saturate(mask.sample(edge, uv).r);
        float radius = min(size.x, size.y);
        float4 out = s;
        if (stage == 0) {
            // Scalar curl of the current velocity.
            out.x = 0.5f * (r.y - l.y - t.x + b.x);
        } else if (stage == 1) {
            // Vorticity confinement, directional emission and pointer impulse.
            float2 gradient = float2(abs(field.sample(edge, uv + dy).x) - abs(field.sample(edge, uv - dy).x),
                                     abs(field.sample(edge, uv - dx).x) - abs(field.sample(edge, uv + dx).x));
            out.xy += dt * u[2].z * field.read(xy).x * gradient / max(length(gradient), 0.0001f);
            float width = max(0.5f, u[2].x * radius);
            float weight = sourceWeight(sourceOffset(uv, size, float2(0), u, 0), width);
            out.xy = mix(out.xy, jetDirection(u[0].z) * u[0].w, weight);
            float push = sourceWeight((uv - cursor.xy) * size, max(2.0f, width));
            out.xy += u[3].w * push * cursor.zw * size / dt;
            out.xy = clamp(out.xy, -512.0f, 512.0f) * openness;
        } else if (stage == 2) {
            // Reflect normal velocities at the domain edges for zero net flux.
            float x0 = xy.x == 0 ? -s.x : l.x;
            float x1 = xy.x + 1 == state.get_width() ? -s.x : r.x;
            float y0 = xy.y == 0 ? -s.y : b.y;
            float y1 = xy.y + 1 == state.get_height() ? -s.y : t.y;
            out.x = 0.5f * (x1 - x0 + y1 - y0);
        } else if (stage == 3) {
            out.w = s.w * u[2].w;
        } else if (stage <= 12) {
            // Jacobi relaxation of the pressure Poisson equation.
            out.w = clamp((l.w + r.w + b.w + t.w - field.read(xy).x) * 0.25f, -4096.0f, 4096.0f);
        } else if (stage == 13) {
            out.xy -= 0.5f * float2(r.w - l.w, t.w - b.w);
            out.xy = clamp(out.xy, -512.0f, 512.0f) * openness;
        } else if (stage == 14) {
            // Backtrace velocity, diffuse toward adjacent fluid and add
            // the external force. Painted barriers inhibit transport.
            float2 advected = state.sample(edge, uv - dt * s.xy * cell).xy;
            float2 average = 0.25f * (l.xy + r.xy + b.xy + t.xy);
            float loss = exp(-dt * (u[4].x + 1.0f / u[5].x));
            out.xy = (mix(advected, average, u[3].z) * loss + dt * u[3].xy) * openness;
        } else if (stage == 15) {
            float dye = state.sample(edge, uv - dt * s.xy * cell).z;
            dye *= exp(-dt * (u[4].y * u[4].z + 1.0f / u[5].y));
            float2 travel = jetDirection(u[1].z) * u[1].w * dt;
            float weight = sourceWeight(sourceOffset(uv, size, 0.5f * travel, u, 1), max(0.5f, radius * u[2].y));
            float deposit = 1.0f - exp(-weight * dt * u[1].w);
            out.z = saturate(dye + (1.0f - dye) * deposit) * openness;
        } else {
            out.xy = -0.5f * u[4].w * float2(r.z - l.z, t.z - b.z);
        }
        target.write(out, xy);
    }
    """
}
