// SPDX-License-Identifier: MIT

import CoreImage
import Metal

/// Two bounded half-float grids hold surface height and vertical velocity.
/// One composition owns the history and encodes all reads and writes on its serial queue.
final class WorkshopRipple {
    private let renderer: SurfaceRenderer
    private let reflect: Bool
    private let step, shade: MTLComputePipelineState
    private var grids: (MTLTexture, MTLTexture)?
    private var generation = -1
    private var previous: (time: Double, point: CGPoint, active: Bool)?
    private var tick = 0.0
    private var lastMotion = -Double.infinity

    init(renderer: SurfaceRenderer, reflect: Bool) throws {
        self.renderer = renderer
        self.reflect = reflect
        let device = renderer.stream.queue.device
        let library = try device.makeLibrary(source: Self.source, options: nil)
        guard let step = library.makeFunction(name: "rippleStep"), let shade = library.makeFunction(name: "rippleShade")
        else { throw SceneDrawingError.invalid("ripple program") }
        self.step = try device.makeComputePipelineState(function: step)
        self.shade = try device.makeComputePipelineState(function: shade)
    }

    /// Cursor input starts at the top left of the display. Image and mask
    /// coordinates start at the bottom left, after undoing layer placement.
    static func project(_ pointer: CGPoint?, output: CGSize, matrix: CGAffineTransform,
                        size: CGSize, pivot: CGPoint) -> CGPoint? {
        guard let pointer, (0...1).contains(pointer.x), (0...1).contains(pointer.y),
              size.width > 0, size.height > 0, abs(matrix.a * matrix.d - matrix.b * matrix.c) > 1e-12 else { return nil }
        let local = CGPoint(x: pointer.x * output.width, y: (1 - pointer.y) * output.height).applying(matrix.inverted())
        let point = CGPoint(x: local.x / size.width + pivot.x, y: local.y / size.height + pivot.y)
        return (0...1).contains(point.x) && (0...1).contains(point.y) ? point : nil
    }

    func apply(_ input: CIImage, frame f: WorkshopFrame, active: Bool, collision: Texture?) throws -> CIImage {
        let stream = renderer.stream
        let box = f.rect
        let scale = 192 / max(box.width, box.height)
        let width = max(1, Int((box.width * scale).rounded()))
        let height = max(1, Int((box.height * scale).rounded()))
        let point = f.pointer
        let strength = f.factor("ripplestrength", 0.25)
        var sample = point
        defer { previous = (f.time, sample, active) }
        guard let old = previous, generation == stream.generation, f.time >= old.time,
              strength > 0, f.scalar("ripplescale", 0.25) > 0 else {
            tick = f.time
            generation = stream.generation
            lastMotion = -.infinity
            grids = nil
            return input
        }
        let decay = f.scalar("rippledecay", 1).clamped(to: 0.25...8)
        let duration = min(4, 3 / decay)
        let elapsed = max(0, f.time - tick)
        // Interpolate a stroke on the simulation clock so faster displays do
        // not discard older impulses. Long pauses never induce a catch-up loop.
        let steps = min(8, Int(floor(elapsed * 60 + 1e-7)))
        let moving = active && old.active && hypot(old.point.x - point.x, old.point.y - point.y) > 0.002
        if active == old.active && (steps == 0 || !moving) { sample = old.point }
        if f.time - lastMotion > duration || grids?.0.width != width || grids?.0.height != height || elapsed > 0.25 {
            grids = nil
        }
        if steps > 0 {
            tick = elapsed > 0.25 ? f.time : tick + Double(steps) / 60
            if moving { lastMotion = f.time }
        }
        if grids == nil && (!moving || steps == 0) { return input }

        func grid() throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg16Float, width: width,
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
        let short = Float(min(width, height))
        let speed = Float(f.scalar("ripplespeed", 0.3).clamped(to: 0...2))
        let radius = max(1.25, Float(f.factor("ripplescale", 0.25)) * short * 0.2)
        let start = SIMD2<Float>(Float(old.point.x), Float(old.point.y))
        let delta = SIMD2<Float>(Float(point.x), Float(point.y)) - start
        let travel = min(1, hypot(delta.x * Float(width), delta.y * Float(height)) / Float(max(steps, 1)))
        for j in 0..<steps {
            let cursor = start + delta * (Float(j + 1) / Float(steps))
            try dispatch(step, a, b, [
                SIMD4(cursor.x, cursor.y, radius, moving ? travel : 0),
                SIMD4(min(0.48, speed * speed), Float(exp(-decay * 0.06)), reflect ? 1 : 0, barrier == nil ? 0 : 1),
                SIMD4(reset && j == 0 ? 1 : 0, 0, 0, 0)
            ])
            swap(&a, &b)
        }
        try dispatch(shade, a, output, [SIMD4(Float(strength * strength * strength) * 0.065, barrier == nil ? 0 : 1, 0, 0)])
        try stream.submit(commands, pixels: steps * width * height + output.width * output.height)
        grids = (a, b)
        renderer.reuse(image, output)
        if box == image.extent { return image }
        return image.transformed(by: .init(translationX: box.minX, y: box.minY)).cropped(to: box)
    }

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    constexpr sampler edge(address::clamp_to_edge, filter::linear);
    kernel void rippleStep(texture2d<float, access::read> state [[texture(0)]],
                           texture2d<float, access::write> result [[texture(1)]],
                           texture2d<float> mask [[texture(2)]],
                           constant float4 *u [[buffer(0)]], uint2 p [[thread_position_in_grid]]) {
        uint2 size(state.get_width(), state.get_height());
        float2 uv = (float2(p) + 0.5f) / float2(size);
        bool blocked = u[1].w > 0 && mask.sample(edge, uv).r >= 0.5f;
        if (blocked) { result.write(float4(0), p); return; }
        bool reset = u[2].x > 0;
        float2 current = reset ? float2(0) : state.read(p).rg;
        float laplacian = 0;
        constexpr int2 offsets[4] = {int2(-1,0),int2(1,0),int2(0,-1),int2(0,1)};
        for (int i=0; i<4 && !reset; i++) {
            uint2 q = uint2(int2(p) + offsets[i]);
            bool wall = any(q >= size) || (u[1].w > 0 && mask.sample(edge,(float2(q)+0.5f)/float2(size)).r >= 0.5f);
            laplacian += wall ? 0 : state.read(q).r - current.x;
            if (wall && u[1].z == 0) current.y *= 0.2f;
        }
        float v = (current.y + u[1].x * laplacian) * u[1].y;
        float h = current.x + v;
        if (u[0].w > 0 && (u[1].w == 0 || mask.sample(edge, u[0].xy).r < 0.5f)) {
            float2 d = (uv - u[0].xy) * float2(size) / u[0].z;
            h -= u[0].w * exp(-dot(d,d));
        }
        result.write(float4(clamp(h,-8.0f,8.0f), clamp(v,-4.0f,4.0f),0,0),p);
    }
    kernel void rippleShade(texture2d<float> state [[texture(0)]],
                            texture2d<float, access::write> result [[texture(1)]],
                            texture2d<float> mask [[texture(2)]], texture2d<float> art [[texture(3)]],
                            constant float4 *u [[buffer(0)]], uint2 p [[thread_position_in_grid]]) {
        float2 size(result.get_width(),result.get_height());
        float2 uv = (float2(p)+0.5f)/size;
        if (u[0].y > 0 && mask.sample(edge, uv).r >= 0.5f) { result.write(art.read(p),p); return; }
        float2 d = 1.0f/float2(state.get_width(),state.get_height());
        float2 slope(state.sample(edge,uv+float2(d.x,0)).r - state.sample(edge,uv-float2(d.x,0)).r,
                     state.sample(edge,uv+float2(0,d.y)).r - state.sample(edge,uv-float2(0,d.y)).r);
        result.write(art.sample(edge, uv + slope*u[0].x*min(size.x,size.y)/size),p);
    }
    """
}
