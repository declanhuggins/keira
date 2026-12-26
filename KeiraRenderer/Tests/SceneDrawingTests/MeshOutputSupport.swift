// SPDX-License-Identifier: MIT

import CoreImage
import Metal
import simd
import XCTest
@testable import SceneDrawing

// GitHub's virtual Macs can advertise Metal but reject the render pass that
// supplies Core Image with a depth-tested mesh. Probe it before pixel tests.
// A physical Mac must always render the frame, including on a self-hosted runner.
func requireMeshOutput() throws {
    guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Requires Metal") }
    guard ProcessInfo.processInfo.environment["KEIRA_RUNNER"] == "github-hosted" else { return }
    let size = CGSize(width: 8, height: 8)
    let plane = try SceneMesh.plane(size: size, anchor: .zero)
    let pass = try MeshPass(meshes: [plane])
    let white = CIImage(color: .white).cropped(to: CGRect(origin: .zero, size: size))
    let draw = MeshDraw(index: 0, transform: matrix_identity_float4x4, perspective: false,
                        color: white, normals: nil, emissive: nil, lighting: false,
                        roughness: 0, metalness: 0, emission: 0, reflection: 0, castsShadow: false)
    do {
        _ = try pass.render([draw], size: size, lights: [], background: white, ambient: .white, focalLength: 8)
    } catch SceneDrawingError.invalid("Metal mesh output") {
        throw XCTSkip("\(device.name) could not render the reference plane. Verify mesh output on a physical Mac.")
    }
}
