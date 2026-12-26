// SPDX-License-Identifier: MIT

enum MetalLightShafts {
    static let source = """
    // Follow the distance along each shaft separately from its transverse
    // coordinate. A periodic lattice keeps a radial emitter continuous at zero.
    float shaftField(float x, float y, float period, texture2d<float> field, int flags) {
        constexpr sampler tile(address::repeat, filter::linear);
        float2 p = floor(float2(x,y));
        float2 f = smoothstep(0.0f,1.0f,fract(float2(x,y)));
        float a = p.x - period*floor(p.x/period);
        float b = a+1 == period ? 0 : a+1;
        if (flags & 2) {
            float2 size = float2(field.get_width(),field.get_height());
            float2 row = float2(0.5f,p.y+0.5f+f.y);
            return mix(field.sample(tile,(row+float2(a,0))/size).r,
                       field.sample(tile,(row+float2(b,0))/size).r,f.x);
        }
        return mix(mix(grain(float2(a,p.y)),grain(float2(b,p.y)),f.x),
                   mix(grain(float2(a,p.y+1)),grain(float2(b,p.y+1)),f.x),f.y);
    }

    float4 lightShaft(float2 q, float t, constant float4 *u, texture2d<float> field,
                      texture2d<float> gradient) {
        constexpr sampler noise(coord::normalized, address::repeat, filter::linear);
        float2 feather = max(abs(u[9].xy),float2(0.0001f));
        int mode = int(u[1].w), flags = int(u[0].w);
        bool textured = (flags & 2) != 0;
        float x = q.x, distance = q.y;
        float fade = 1;
        if (mode == 1) {
            float2 delta = q - 0.5f;
            float r = length(delta);
            // The stock map begins at the left edge and measures radius
            // in half-widths. The procedural fallback starts on +X and
            // retains the original full-width units of standalone quads.
            float inner = u[11].y * (textured ? 0.5f : 1.0f);
            if (r <= inner || r >= 0.5f) return 0;
            x = fract(atan2(delta.y,delta.x)/6.2831853f + (textured ? 0.5f : 0.0f));
            float width = u[1].z - u[1].y;
            if (width < 0) width += 1;
            float angle = fract(x-u[1].y);
            if (textured || width < 1) fade *= smoothstep(0.0f,feather.x,min(angle,width-angle));
            distance = textured ? smoothstep(inner, 0.5f, r) : (r-inner)/(0.5f-inner);
        } else if (mode == 2) {
            int corner = int(u[2].y);
            float2 p = float2((corner&1) ? 1-q.x : q.x,(corner&2) ? 1-q.y : q.y);
            x = atan2(p.y,p.x)*0.63661977f;
            if (textured) {
                // A corner fan reaches the two opposite edges of a square.
                // Its radius is perturbed once along each ray, independently
                // of the scrolling light pattern.
                if (u[11].y >= 1) return 0;
                float offset = field.sample(noise,float2(x*u[2].w*0.054111f,0)).r - 0.5f;
                distance = smoothstep(u[11].y, 1.0f, max(p.x,p.y) + offset*u[11].x);
            } else {
                float lengthNoise = shaftField(x*u[2].w*21,t,256,field,flags);
                float reach = max(0.0001f, 1-u[11].y-saturate(u[11].x)*lengthNoise);
                distance = (length(p)-u[11].y)/reach;
            }
        }
        if (mode != 1) fade *= smoothstep(0.0f,feather.x,min(x,1-x));
        fade *= smoothstep(0.0f,feather.y,min(distance,1-distance));
        if (fade <= 0) return 0;
        float along = distance*u[10].y;
        bool linearImage = mode == 0 && u[11].w == 0;
        float value = 1;
        if (textured) {
            // Angular emitters traverse four noise periods per turn. The
            // negative V coordinate accounts for the texture's row order.
            float2 xy = float2(mode == 0 ? x : 4*x, -distance) * u[10].xy;
            float2 a = xy * float2(0.054111f, 0.003111f) + t * float2(0.003f, -0.000375111f);
            float2 b = xy * float2(0.07333f, 0.005967111f) - t * float2(0.0047111f, -0.0007399f);
            float energy = field.sample(noise,a).r * field.sample(noise,b).r;
            float softness = saturate(u[2].z);
            float coverage = smoothstep(0.29999f * (1 - softness), 0.3f + 0.7f * softness,
                                        pow(saturate(energy), u[11].z)) * fade * (1 - distance);
            constexpr sampler ramp(coord::normalized, address::clamp_to_edge, filter::linear);
            float3 color = (flags & 4) ? gradient.sample(ramp,float2(distance,0.5f)).rgb
                                       : mix(u[7].rgb,u[8].rgb,distance);
            float3 light = color * (coverage * u[2].x * u[0].z);
            if (u[11].w != 0) return float4(saturate(light) * coverage, coverage);
            return float4(light,coverage);
        }
        if (linearImage) {
            // An image's parallel shafts sample a continuous strip. Do not
            // wrap the field at the sides of the quad or quantize its scale.
            // Smoothness widens the transition between shadow and light.
            float strip = shaftField(x*16*u[10].x + 0.37f*t,along+1.9f*t,256,field,flags);
            float width = max(0.001f,u[2].z);
            value = smoothstep(0.5f-width,0.5f+width,strip);
        } else {
            float count = max(1.0f,round(80*abs(u[10].x)));
            float band = shaftField(x*count + 0.37f*t,along+1.9f*t,count,field,flags);
            float fine = shaftField(x*count*3 - t,along*2.4f-t,count*3,field,flags);
            value = mix(fine,band,0.42f+0.45f*u[2].z);
        }
        if (u[10].x == 0 && u[10].y == 0) value = 1;
        // A shaft that writes directly into the scene adds its light
        // over the full beam footprint. A masked image owns its coverage.
        float falloff = linearImage ? 1.0f : mode == 1 ? 3.0f : u[11].w > 0 ? 2.4f : 1.4f;
        float density = pow(saturate(value),u[11].z * falloff);
        // The attenuated linear gradient is separate from corner shafts.
        if (mode == 0 && u[11].w == 1) density *= 0.12f;
        float alpha = saturate(u[2].x * u[0].z * fade * density * (1-distance));
        // In the default direct linear pass the beam both emits light and
        // covers the receiving pixel. Fold the two factors together here
        // because the quad is composited additively after this pass.
        if (u[11].w == 2) alpha *= alpha;
        float3 rgb = mix(u[7].xyz,u[8].xyz,distance);
        return float4(rgb*alpha,alpha);
    }
    """
}
