// SPDX-License-Identifier: MIT

import CoreImage
import Metal
import SceneInput

/// A trusted fixed kernel interprets validated operands. Source files, defines,
/// paths, and user properties never become Metal source or compiler options.
final class FragmentPass {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let pipeline: MTLComputePipelineState
    let context: CIContext
    let linear: CGColorSpace

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) else {
            throw SceneDrawingError.unsupported("custom materials without Metal")
        }
        self.device = device
        self.queue = queue
        self.linear = linear
        context = CIContext(mtlDevice: device, options: [.cacheIntermediates: false])
        let library = try device.makeLibrary(source: Self.kernel, options: nil)
        guard let operation = library.makeFunction(name: "evaluateMaterial") else {
            throw SceneDrawingError.invalid("material pipeline")
        }
        pipeline = try device.makeComputePipelineState(function: operation)
    }

    func apply(_ plan: FragmentPlan, time: Double, input: CIImage, sources: [Int: CIImage],
               screenSize: CGSize? = nil, repeatMask: UInt32 = 0,
               normalFormat: Int? = nil) throws -> CIImage {
        let bounds = input.extent.integral
        let screen = screenSize ?? bounds.size
        guard (1...16_384).contains(bounds.width), (1...16_384).contains(bounds.height),
              (1...16_384).contains(screen.width), (1...16_384).contains(screen.height) else {
            throw SceneDrawingError.invalid("fragment target size")
        }
        let size = Int(bounds.width * bounds.height)
        guard size > 0, size <= 16_777_216, plan.steps.count * size <= 400_000_000,
              let buffer = queue.makeCommandBuffer() else { throw SceneDrawingError.budget("fragment workload") }
        func make(_ bounds: CGRect) throws -> MTLTexture {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: Int(bounds.width),
                                                                height: Int(bounds.height), mipmapped: false)
            desc.storageMode = .private
            desc.usage = [.shaderRead, .shaderWrite, .renderTarget]
            guard let texture = device.makeTexture(descriptor: desc) else {
                throw SceneDrawingError.budget("fragment texture")
            }
            return texture
        }
        // A normal map is data. Keep its authored channel values, including
        // the alpha channel used by DXT5, out of the linear color transform.
        let encoded = CGColorSpace(name: CGColorSpace.sRGB) ?? linear
        let working = plan.usesEditorUV || plan.usesNormalMap ? encoded : linear
        var total = 0
        var inputs: [Int: MTLTexture] = [:]
        for index in plan.requiredTextures {
            guard let image = sources[index] ?? (index == 0 ? input : nil) else {
                throw SceneDrawingError.invalid("unbound fragment sampler \(index)")
            }
            let rect = image.extent.integral
            guard (1...16_384).contains(rect.width), (1...16_384).contains(rect.height) else {
                throw SceneDrawingError.invalid("fragment sampler size")
            }
            total += Int(rect.width * rect.height)
            guard total <= 33_554_432 else { throw SceneDrawingError.budget("sampler pixels") }
            let texture = try make(rect)
            context.render(image, to: texture, commandBuffer: buffer, bounds: rect, colorSpace: working)
            inputs[index] = texture
        }
        let result = try make(bounds)
        let placeholder = try inputs.values.first ?? make(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let encoder = buffer.makeComputeCommandEncoder() else {
            throw SceneDrawingError.invalid("material encoder")
        }
        let steps = plan.instructions(time: time, screen: screen, textures: inputs.mapValues {
            CGSize(width: $0.width, height: $0.height)
        })
        var options = SIMD4(UInt32(steps.count), repeatMask, UInt32(exactly: normalFormat ?? 0) ?? 0,
                            plan.usesEditorUV ? 1 : 0)
        encoder.setComputePipelineState(pipeline)
        steps.withUnsafeBytes { bytes in
            encoder.setBytes(bytes.baseAddress!, length: bytes.count, index: 0)
        }
        encoder.setBytes(&options, length: MemoryLayout.size(ofValue: options), index: 1)
        for slot in 0..<4 { encoder.setTexture(inputs[slot] ?? placeholder, index: slot) }
        encoder.setTexture(result, index: 4)
        encoder.dispatchThreads(MTLSize(width: result.width, height: result.height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        encoder.endEncoding()
        buffer.commit()
        buffer.waitUntilCompleted()
        guard buffer.status == .completed, let image = CIImage(mtlTexture: result, options: [.colorSpace: working]) else {
            throw SceneDrawingError.invalid("material output")
        }
        return image
    }

    private static let kernel = """
    #include <metal_stdlib>
    using namespace metal;
    \(SurfaceRenderer.blendLibrary)
    struct Step { uint4 op; float4 literal; };
    // Only previously written registers can be read. Immediate constants
    // and scalar lane selects consume no extra interpreter steps.
    inline float4 readOperand(thread const float4 *reg, uint code, uint count, float immediate) {
        if (code == 0xffffffffu) return float4(immediate);
        uint index = code & 63u;
        if (index >= count) return float4(0);
        float4 value = reg[index];
        return code < 64u ? value : float4(value[((code >> 6) - 1) & 3u]);
    }
    kernel void evaluateMaterial(constant Step *steps [[buffer(0)]], constant uint4 &options [[buffer(1)]],
                                 texture2d<float> t0 [[texture(0)]], texture2d<float> t1 [[texture(1)]],
                                 texture2d<float> t2 [[texture(2)]], texture2d<float> t3 [[texture(3)]],
                                 texture2d<float, access::write> image [[texture(4)]],
                                 uint2 point [[thread_position_in_grid]]) {
        constexpr sampler tile(coord::normalized, address::repeat, filter::linear);
        constexpr sampler smp(coord::normalized, address::clamp_to_edge, filter::linear);
        float2 uv = (float2(point) + 0.5) / float2(image.get_width(), image.get_height());
        // The standard header pair uses top-left UVs. Core Image's
        // backing rows run the other way, both at input and on sampling.
        if (options.w != 0) uv.y = 1.0f - uv.y;
        float4 reg[64];
        float4 v = float4(0);
        for (uint i = 0; i < min(64u,options.x); ++i) {
            uint4 op = steps[i].op;
            float4 a = readOperand(reg, op.y, i, steps[i].literal.x);
            float4 b = readOperand(reg, op.z, i, steps[i].literal.y);
            float4 c = readOperand(reg, op.w, i, steps[i].literal.z);
            switch (op.x) {
            case 0: v = steps[i].literal; break;
            case 1: v = float4(uv, 0, 0); break;
            case 2:
                if (options.w != 0) a.y = 1.0f - a.y;
                switch (op.z) {
                    case 0: v = (options.y & 1u) ? t0.sample(tile, a.xy) : t0.sample(smp, a.xy); break;
                    case 1: v = (options.y & 2u) ? t1.sample(tile, a.xy) : t1.sample(smp, a.xy); break;
                    case 2: v = (options.y & 4u) ? t2.sample(tile, a.xy) : t2.sample(smp, a.xy); break;
                    default: v = (options.y & 8u) ? t3.sample(tile, a.xy) : t3.sample(smp, a.xy); break;
                }
                v.rgb /= max(v.a, 0.00001f);
                break;
            case 3: v = float4(a[op.z&3], a[(op.z>>2)&3], a[(op.z>>4)&3], a[(op.z>>6)&3]); break;
            case 4:
                v = a;
                for (uint k = op.w; k < 4; k++) v[k] = b[k - op.w];
                break;
            case 5: v = a+b; break;
            case 6: v = a-b; break;
            case 7: v = a*b; break;
            case 8: v = a/(max(abs(b), 0.000001f) * select(float4(-1), float4(1), b >= 0)); break;
            case 9: v = sin(a); break;
            case 10: v = cos(a); break;
            case 11: v = fract(a); break;
            case 12: v = abs(a); break;
            case 13: v = max(a,b); break;
            case 14: v = min(a,b); break;
            case 15: v = pow(max(a,0.000001f),clamp(b,-32.0f,32.0f)); break;
            case 16: case 20: case 34: case 35: case 37: {
                float4 left = op.x == 35 ? a - b : a;
                float4 right = (op.x == 16 || op.x == 37) ? b : left;
                float sum = 0;
                for (uint k = 0; k < min(4u,op.w); ++k) sum += left[k] * right[k];
                if (op.x == 34) v = sum > 0 ? a * rsqrt(sum) : float4(0);
                else if (op.x == 37) v = a - 2.0f * sum * b;
                else v = float4(op.x == 16 ? sum : sqrt(sum));
                break;
            }
            case 17: v = mix(a,b,c); break;
            case 18: v = min(max(a,b),c); break;
            case 19: v = smoothstep(a,b,c); break;
            case 21: v = floor(a); break;
            case 22: v = ceil(a); break;
            case 23: v = round(a); break;
            case 24: v = sign(a); break;
            case 25: v = step(a,b); break;
            case 26: case 48: {
                float4 divisor = select(b, float4(1), b == 0);
                float4 q = a/divisor;
                float4 remainder = a - divisor * (op.x == 26 ? floor(q) : trunc(q));
                v = select(remainder, float4(0), b == 0);
                break;
            }
            case 27: v = sqrt(max(a, 0.0f)); break;
            case 28: v = rsqrt(max(a, 0.0000001f)); break;
            case 29: v = exp(clamp(a,-80.0f,10.0f)); break;
            case 30: v = exp2(clamp(a,-100.0f,15.0f)); break;
            case 31: v = log(max(a, 0.0000001f)); break;
            case 32: v = log2(max(a, 0.0000001f)); break;
            case 33: v = saturate(a); break;
            case 36: v = float4(cross(a.xyz, b.xyz),0); break;
            case 38: v = tan(a); break;
            case 39: v = asin(clamp(a,-1.0f,1.0f)); break;
            case 40: v = acos(clamp(a,-1.0f,1.0f)); break;
            case 41: v = atan(a); break;
            case 42: v = atan2(a,b); break;
            case 43: v = a * (M_PI_F / 180.0f); break;
            case 44: v = a * (180.0f / M_PI_F); break;
            case 45: v = float4(float2(point) + 0.5, 0, 1); break;
            case 46:
                for (uint k = 0; k < 4; ++k) {
                    uint lane = (op.w >> (k * 4)) & 7;
                    v[k] = lane < 4 ? a[lane] : b[lane - 4];
                }
                break;
            case 47: v = trunc(a); break;
            case 49: v = float4(blendRGB(a.rgb, b.rgb, int(op.w)), 0); break;
            case 50: {
                uint format = options.z;
                // TEX RG88 becomes gray + alpha in SceneInput's CGImage.
                float2 n = (format == 8u ? a.ra : a.ag) * 2.0f - 1.0f;
                if (format == 4u || format == 6u || format == 7u) n.y += 0.035f;
                v = float4(n, sqrt(saturate(1.0f - dot(n,n))), 0.0f);
                break;
            }
            default: v = float4(0); break;
            }
            v = select(float4(0), clamp(v, -65504.0f, 65504.0f), isfinite(v));
            reg[i] = v;
        }
        v.a = saturate(v.a);
        image.write(float4(clamp(v.rgb, 0.0f, 256.0f) * v.a, v.a), point);
    }
    """
}

struct MaterialStep {
    private enum Program {
        case fragment(FragmentPlan, FragmentPass)
        case motion(ImageMotion, ImageMotionPass)
        case coastalClock(SceneWallClock)
        case coastalRain(Double)
    }
    private let program: Program
    private let textures: [Int: Texture]
    private let background: Set<Int>
    private var repeatMask: UInt32 = 0
    var isStatic: Bool {
        guard !textures.values.contains(where: \.isAnimated) else { return false }
        switch program {
        case .fragment(let plan, _): return plan.isStatic
        case .motion(let motion, _): return motion.isStatic
        case .coastalClock: return false
        case let .coastalRain(rate): return rate == 0
        }
    }

    init(coastalRain: Double) {
        textures = [:]
        background = []
        program = .coastalRain(coastalRain)
    }

    init(coastalClock: SceneWallClock) {
        textures = [:]
        background = []
        program = .coastalClock(coastalClock)
    }

    init(motion: ImageMotion, textures: [Int: Texture], resources: SceneResources) throws {
        self.textures = textures
        background = []
        program = .motion(motion, try resources.motionRenderer())
    }

    init(fixed plan: FragmentPlan, textures: [Int: Texture], resources: SceneResources) throws {
        guard plan.requiredTextures == Set(textures.keys).union([0]) else {
            throw SceneDrawingError.invalid("fixed material slots")
        }
        self.textures = textures
        background = []
        program = .fragment(plan, try resources.fragmentRenderer())
    }

    init(_ pass: Object, resources: SceneResources, bindings: Bindings) throws {
        let shader = try pass.text("shader")
        guard !shader.isEmpty, shader.utf8.count <= 256 else {
            throw SceneDrawingError.invalid("shader reference")
        }
        try pass.rejectActive(["target", "vertexshader"])
        guard pass["combos"] == nil || pass["combos"] is Object,
              pass["constantshadervalues"] == nil || pass["constantshadervalues"] is Object,
              pass["textures"] == nil || pass["textures"] is [Any] else {
            throw SceneDrawingError.invalid("fragment settings")
        }
        // A generator with no inputs. Identify the exact pair, including
        // its vertex layout, before selecting the fixed Metal equivalent.
        if pass.count == 5, pass["blending"] as? String == "normal",
           pass["depthtest"] as? String == "disabled", pass["depthwrite"] as? String == "disabled",
           pass["cullmode"] as? String == "nocull", shader == "effects/myfirstshader",
           try MeshProgram.pair(shader, resources: resources) ==
              "8896dea05b667bcbea27ae0aaadb4e59be4b1025f4e1893ebd8bdd8f20be9284" {
            let links = try ImageMotion(.links, settings: [:], bindings: bindings, base: nil)
            textures = [:]
            background = []
            program = .motion(links, try resources.motionRenderer())
            return
        }
        let path = shader.hasPrefix("shaders/") ? shader : "shaders/" + shader
        let fragmentPath = path.hasSuffix(".frag") ? path : path + ".frag"
        let bytes = try resources.archive.shaderData(at: fragmentPath)
        guard bytes.count <= 32_768, let source = String(data: bytes, encoding: .utf8) else {
            throw SceneDrawingError.budget("fragment source")
        }
        let names = pass["textures"] as? [Any] ?? []
        guard names.count <= 16, names.allSatisfy({ $0 is NSNull || $0 is String }) else {
            throw SceneDrawingError.invalid("fragment textures")
        }
        let bound = Set(names.indices.filter { !(names[$0] as? String ?? "").isEmpty }).union([0])
        let parameters = try Self.parameters(pass, bindings: bindings)
        let plan = try FragmentPlan(source, parameters: parameters, bindings: bindings,
                                    combos: pass["combos"] as? Object ?? [:], boundTextures: bound,
                                    siblings: resources.fragmentCombinations?.flags(for: fragmentPath)) {
            let vertexPath = String(fragmentPath.dropLast(5)) + ".vert"
            do {
                return try FragmentVertexLayout(resources.archive.shaderData(at: vertexPath),
                                                parameters: parameters, bindings: bindings)
            } catch SceneInputError.missing {
                return nil
            }
        }
        var textures: [Int: Texture] = [:]
        var background = Set<Int>()
        for index in plan.requiredTextures {
            let value = index < names.count ? names[index] as? String ?? "" : ""
            let path = value.isEmpty ? plan.samplerDefaults[index] ?? "" : value
            switch path.lowercased() {
            case "_rt_fullframebuffer", "_rt_framebuffer": background.insert(index)
            case "", "_rt_effectinput":
                guard index == 0 else { throw SceneDrawingError.invalid("empty material sampler") }
            default:
                guard !path.lowercased().hasPrefix("_rt_") else {
                    throw SceneDrawingError.unsupported("fragment render target")
                }
                textures[index] = try resources.image(path)
                if textures[index]?.repeatsAtEdges == true { repeatMask |= 1 << index }
            }
        }
        self.textures = textures
        self.background = background
        program = .fragment(plan, try resources.fragmentRenderer())
    }

    // Legacy materials map project property names to annotated material
    // aliases. Missing properties keep the pass or shader default.
    static func parameters(_ pass: Object, bindings: Bindings) throws -> Object {
        var values = pass["constantshadervalues"] as? Object ?? [:]
        guard let raw = pass.present("usershadervalues") else { return values }
        guard let mapping = raw as? [String: String], mapping.count <= 64, values.count <= 64 else {
            throw SceneDrawingError.invalid("material property mappings")
        }
        var seen = Set<String>()
        for (property, alias) in mapping {
            guard !property.isEmpty, property.utf8.count <= 256, !alias.isEmpty, alias.utf8.count <= 256,
                  seen.insert(alias.lowercased()).inserted else {
                throw SceneDrawingError.invalid("material property mapping")
            }
            guard bindings.properties[property] != nil else { continue }
            let key = values.keys.first { $0.lowercased() == alias.lowercased() } ?? alias
            values[key] = ["user": property]
        }
        return values
    }

    func apply(to input: CIImage, time: Double, canvas: CIImage) throws -> CIImage {
        var sources = textures.mapValues { $0.frame(at: time) }
        for index in background { sources[index] = canvas }
        switch program {
        case let .fragment(plan, renderer):
            return try renderer.apply(plan, time: time, input: input, sources: sources, screenSize: canvas.extent.size,
                                      repeatMask: repeatMask, normalFormat: textures[1]?.texFormat)
        case let .coastalRain(rate): return try CoastalMaterial.droplets(phase: time * rate)
        case let .coastalClock(clock): return CoastalMaterial.clock(input, fraction: clock.dayFraction)
        case let .motion(motion, renderer):
            return try renderer.apply(motion, time: time, input: input, sources: sources)
        }
    }
}
