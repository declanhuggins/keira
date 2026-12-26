// SPDX-License-Identifier: MIT

import CoreImage
import Metal

/// Two bounded byte grids transport the four directional components of a wake.
/// One composition owns the history and encodes all reads and writes on its serial queue.
final class WorkshopRipple {
    private let renderer: SurfaceRenderer
    private let reflect, shading: Bool
    private let stroke, step, shade: MTLComputePipelineState
    private var grids: (MTLTexture, MTLTexture)?
    private var generation = -1
    private var previous: (time: Double, point: CGPoint, active: Bool)?
    private var tick = 0.0
    private var pendingPress = false
    private var lastMotion = -Double.infinity

    init(renderer: SurfaceRenderer, reflect: Bool, shading: Bool) throws {
        self.renderer = renderer
        self.reflect = reflect
        self.shading = shading
        let device = renderer.stream.queue.device
        let library = try device.makeLibrary(source: Self.source, options: nil)
        guard let stroke = library.makeFunction(name: "rippleStroke"),
              let step = library.makeFunction(name: "rippleStep"), let shade = library.makeFunction(name: "rippleShade")
        else { throw SceneDrawingError.invalid("ripple program") }
        self.stroke = try device.makeComputePipelineState(function: stroke)
        self.step = try device.makeComputePipelineState(function: step)
        self.shade = try device.makeComputePipelineState(function: shade)
    }

    /// Cursor input starts at the top left of the display. Image and mask
    /// coordinates start at the bottom left, after undoing layer placement.
    static func project(_ pointer: CGPoint?, output: CGSize, matrix: CGAffineTransform,
                        size: CGSize, pivot: CGPoint, clipToLayer: Bool = true) -> CGPoint? {
        guard let pointer, (0...1).contains(pointer.x), (0...1).contains(pointer.y),
              size.width > 0, size.height > 0, abs(matrix.a * matrix.d - matrix.b * matrix.c) > 1e-12 else { return nil }
        let local = CGPoint(x: pointer.x * output.width, y: (1 - pointer.y) * output.height).applying(matrix.inverted())
        let point = CGPoint(x: local.x / size.width + pivot.x, y: local.y / size.height + pivot.y)
        // A reveal sprite can still overlap the image when its center
        // has moved past an edge. A ripple needs an actual contact point.
        return !clipToLayer || ((0...1).contains(point.x) && (0...1).contains(point.y)) ? point : nil
    }

    func apply(_ input: CIImage, frame f: WorkshopFrame, active: Bool, pressed: Bool,
               collision: Texture?) throws -> CIImage {
        let stream = renderer.stream
        let box = f.rect
        let scale = 512 / max(box.width, box.height)
        let width = max(1, Int((box.width * scale).rounded()))
        let height = max(1, Int((box.height * scale).rounded()))
        let point = f.pointer
        let strength = f.scalar("ripplestrength", 1).clamped(to: 0...5)
        let brush = f.scalar("ripplescale", 1).clamped(to: 0...2)
        var sample = point
        defer { previous = (f.time, sample, active) }
        guard let old = previous, generation == stream.generation, f.time >= old.time,
              f.time - old.time <= 0.25,
              strength > 0, brush > 0 else {
            pendingPress = active && pressed
            tick = f.time
            generation = stream.generation
            lastMotion = -.infinity
            grids = nil
            return input
        }
        // Run on the same clock at 30, 60 and 120 Hz. A quick press
        // between two simulation ticks still deposits one impulse.
        let elapsed = max(0, f.time - tick)
        let steps = min(8, Int(floor(elapsed * 60 + 1e-7)))
        let moving = active && old.active && old.point != point
        pendingPress = active && (pressed || pendingPress)
        let injecting = moving || pendingPress
        if active == old.active && steps == 0 { sample = old.point }
        // Even at minimum decay, a saturated byte loses at least one
        // level per tick. Do no work for a fully settled surface.
        if f.time - lastMotion > 255.0 / 60 || grids?.0.width != width || grids?.0.height != height {
            grids = nil
        }
        if steps > 0 {
            tick = elapsed >= 0.15 ? f.time : tick + Double(steps) / 60
            if injecting { lastMotion = f.time }
        }
        if grids == nil && (!injecting || steps == 0) { return input }

        func grid() throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width,
                                                                       height: height, mipmapped: false)
            descriptor.storageMode = .private
            descriptor.usage = [.shaderRead, .shaderWrite]
            guard let texture = stream.queue.device.makeTexture(descriptor: descriptor) else {
                throw SceneDrawingError.budget("ripple grid")
            }
            return texture
        }
        let reset = grids == nil
        var (a, b) = try grids ?? (grid(), grid())
        let obstacle = collision?.frame(at: f.time)
        let mask = try obstacle.flatMap { image -> MTLTexture? in
            guard collision?.isAnimated == false, image.extent.width <= 1024, image.extent.height <= 1024 else { return nil }
            return try renderer.originalTexture(for: image)
        }
        guard let commands = stream.commandBuffer() else { throw SceneDrawingError.invalid("ripple command") }
        func texture(_ image: CIImage, bounds: CGRect) throws -> MTLTexture {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
                  width: Int(ceil(bounds.width)), height: Int(ceil(bounds.height)), mipmapped: false)
            desc.storageMode = .private
            desc.usage = [.shaderRead, .shaderWrite, .renderTarget]
            guard let result = stream.temporary(desc) else { throw SceneDrawingError.budget("ripple texture") }
            renderer.context.render(image, to: result, commandBuffer: commands, bounds: bounds, colorSpace: renderer.space)
            return result
        }
        var barrier = mask
        if let collision = obstacle, barrier == nil {
            let rect = CGRect(x: 0, y: 0, width: width, height: height)
            let fit = collision.transformed(by: .init(scaleX: rect.width / collision.extent.width,
                                                      y: rect.height / collision.extent.height))
            barrier = try texture(fit, bounds: rect)
        }
        let art = try renderer.texture(for: input) ?? texture(input, bounds: box)
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: art.width,
                                                            height: art.height, mipmapped: false)
        desc.storageMode = .private
        desc.usage = [.shaderRead, .shaderWrite, .renderTarget]
        guard let output = stream.temporary(desc),
              let image = CIImage(mtlTexture: output, options: [.colorSpace: renderer.space]) else {
            throw SceneDrawingError.budget("ripple output")
        }
        func dispatch(_ pipeline: MTLComputePipelineState, _ source: MTLTexture, _ dest: MTLTexture,
                      _ parameters: [SIMD4<Float>]) throws {
            guard let encoder = commands.makeComputeCommandEncoder() else {
                throw SceneDrawingError.invalid("ripple encoder")
            }
            encoder.setComputePipelineState(pipeline)
            encoder.setTexture(source, index: 0)
            encoder.setTexture(dest, index: 1)
            encoder.setTexture(barrier ?? art, index: 2)
            encoder.setTexture(art, index: 3)
            parameters.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 0) }
            encoder.dispatchThreads(MTLSize(width: dest.width, height: dest.height, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
            encoder.endEncoding()
        }
        let speed = f.scalar("ripplespeed", 1).clamped(to: 0...2)
        let decay = f.scalar("rippledecay", 1).clamped(to: 0...4)
        let flow = SIMD4<Float>(Float(100 * speed / 60), Float(max(1, 1.25 * decay) / 255),
                                reflect ? 1 : 0, barrier == nil ? 0 : 1)
        let end = SIMD2<Float>(Float(point.x), Float(point.y))
        let start = moving ? SIMD2<Float>(Float(old.point.x), Float(old.point.y)) : end
        let stride = (end - start) / Float(max(1, steps))
        // Measure speed in the same units as the circular brush. Equal
        // travel in pixels should inject equal energy along either axis.
        let aspect = Float(height) / Float(width)
        let force = (100 * hypot(stride.x, stride.y * aspect) + (pendingPress ? 5 : 0)) / 1.2
        for j in 0..<steps {
            if injecting {
                let from = start + stride * Float(j)
                try dispatch(stroke, a, b, [SIMD4(lowHalf: from, highHalf: stride),
                    SIMD4(Float(60 / max(0.0001, brush)), force, reset && j == 0 ? 1 : 0, flow.w)])
                swap(&a, &b)
            }
            try dispatch(step, a, b, [flow])
            swap(&a, &b)
        }
        if steps > 0 { pendingPress = false }
        let angle = f.scalar("shadingdirection")
        let light = shading ? f.scalar("shadingamount", 1).clamped(to: 0...5) : 0
        try dispatch(shade, a, output, [
            SIMD4(Float(strength * 0.1), Float(light), Float(sin(angle)), Float(cos(angle))),
            SIMD4<Float>(f.values["shadingtinthigh"] ?? .white),
            SIMD4<Float>(f.values["shadingtintlow"] ?? .zero)
        ])
        let passes = steps * (injecting ? 2 : 1)
        try stream.submit(commands, pixels: passes * width * height + output.width * output.height)
        grids = (a, b)
        renderer.reuse(image, output)
        if box == image.extent { return image }
        return image.transformed(by: .init(translationX: box.minX, y: box.minY)).cropped(to: box)
    }

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    constexpr sampler edge(address::clamp_to_edge, filter::linear);
    // Lanes carry waves travelling east, north, west and south. Paint
    // a capsule around each stroke, splitting its outward-facing normal.
    kernel void rippleStroke(texture2d<float, access::read> prior [[texture(0)]],
                             texture2d<float, access::write> next [[texture(1)]],
                             texture2d<float> mask [[texture(2)]],
                             constant float4 *u [[buffer(0)]], uint2 p [[thread_position_in_grid]]) {
        float2 size(prior.get_width(), prior.get_height());
        float2 uv = (float2(p) + 0.5f) / size;
        // A painted obstacle must not feed the adjacent water during
        // the transport step, even on the initial injection frame.
        if (u[1].w > 0 && mask.sample(edge, uv).r >= 0.5f) {
            next.write(float4(0), p);
            return;
        }
        // Project onto the segment in layer space. Correcting just the
        // final radius skews diagonal strokes on wide or tall surfaces.
        float2 metric(1, size.y / size.x);
        float2 local = (uv - u[0].xy) * metric;
        float2 travel = u[0].zw * metric;
        float t = dot(local, travel) / max(dot(travel, travel), 1e-12f);
        float2 radial = (local - saturate(t) * travel) * u[1].x;
        float pressure = saturate(1 - length(radial)) * u[1].y;
        if (dot(travel,travel) > 0.01f && t != saturate(t)) pressure = 0;
        float4 base = u[1].z > 0 ? float4(0) : prior.read(p);
        next.write(base + pressure * max(float4(radial, -radial), 0.0f), p);
    }

    kernel void rippleStep(texture2d<float> state [[texture(0)]],
                           texture2d<float, access::write> result [[texture(1)]],
                           texture2d<float> mask [[texture(2)]],
                           constant float4 &flow [[buffer(0)]], uint2 p [[thread_position_in_grid]]) {
        float2 size(state.get_width(), state.get_height());
        float2 uv = (float2(p) + 0.5f) / size;
        bool painted = flow.w > 0;
        if (painted && mask.sample(edge, uv).r >= 0.5f) {
            result.write(float4(0), p);
            return;
        }
        float2 radius = flow.x / size;
        float2 x(radius.x * 1.61f, 0), y(0, radius.y * 1.61f);
        // For each side of the cell use the strongest incident wave
        // across a three-sample arc. Share the corners between sides.
        float4 sw = state.sample(edge, uv - radius);
        float4 ne = state.sample(edge, uv + radius);
        float4 se = state.sample(edge, uv + float2(radius.x, -radius.y));
        float4 nw = state.sample(edge, uv + float2(-radius.x, radius.y));
        float4 west = max(state.sample(edge, uv - x), max(sw, nw));
        float4 south = max(state.sample(edge, uv - y), max(sw, se));
        float4 east = max(state.sample(edge, uv + x), max(se, ne));
        float4 north = max(state.sample(edge, uv + y), max(nw, ne));
        // A wave can spread sideways but cannot seed its own wake.
        float4 sides = float4((north + south).xz, (west + east).yw);
        float4 transported = (sides.xzyw + float4(west.x, south.y, east.z, north.w)) / 3.0f;
        if (flow.z > 0) {
            bool4 mirror = bool4(p.x == 0, p.y == 0, p.x + 1 == uint(size.x), p.y + 1 == uint(size.y));
            if (painted) {
                float4 banks(mask.sample(edge, uv - x).r, mask.sample(edge, uv - y).r,
                             mask.sample(edge, uv + x).r, mask.sample(edge, uv + y).r);
                mirror = mirror || (banks >= 0.5f);
            }
            transported = select(transported, transported.zwxy, mirror);
        }
        result.write(transported - flow.y, p);
    }

    kernel void rippleShade(texture2d<float> state [[texture(0)]],
                            texture2d<float, access::write> result [[texture(1)]],
                            texture2d<float> art [[texture(3)]],
                            constant float4 *u [[buffer(0)]], uint2 p [[thread_position_in_grid]]) {
        float2 uv = (float2(p) + 0.5f) / float2(result.get_width(), result.get_height());
        float4 waves = state.sample(edge, uv);
        float2 normal = (waves.xy - waves.zw) * (waves.xy + waves.zw);
        float2 displacement = normal * float2(1, float(state.get_width()) / state.get_height());
        float4 pixel = art.sample(edge, uv - displacement * u[0].x);
        if (u[0].y > 0) {
            float light = dot(normal, u[0].zw) / max(1.0f, length(normal));
            float3 tint = mix(u[2].rgb, 1.0f + u[1].rgb, 0.5f * light + 0.5f);
            pixel.rgb *= mix(float3(1), tint, abs(light) * u[0].y);
        }
        result.write(pixel,p);
    }
    """
}
