// SPDX-License-Identifier: MIT
import Metal
import XCTest
@testable import SceneDrawing

final class MeshPoseBuffersTests: XCTestCase {
    func testReusesOnlyCompletedUploadsAndRespectsByteLimit() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let gate = device.makeSharedEvent() else { throw XCTSkip("Requires shared Metal events") }
        let pool = MeshPoseBuffers()
        let first = try XCTUnwrap(queue.makeCommandBuffer())
        let second = try XCTUnwrap(queue.makeCommandBuffer())
        let third = try XCTUnwrap(queue.makeCommandBuffer())
        first.encodeWaitForEvent(gate, value: 1)
        defer { gate.signaledValue = 1 }
        let a = try XCTUnwrap(pool.acquire(length: 4096, for: first))
        let b = try XCTUnwrap(pool.acquire(length: 4096, for: first))
        first.commit()
        let c = try XCTUnwrap(pool.acquire(length: 4096, for: second))
        XCTAssertFalse(a === b)
        XCTAssertFalse(a === c || b === c)
        let retained = pool.bytes
        gate.signaledValue = 1
        first.waitUntilCompleted()
        XCTAssertEqual(first.status, .completed)
        let d = try XCTUnwrap(pool.acquire(length: 4096, for: third))
        XCTAssertTrue(a === d || b === d)
        XCTAssertEqual(pool.bytes, retained)
        let disabled = MeshPoseBuffers(limit: 0)
        XCTAssertNotNil(disabled.acquire(length: 4096, for: second))
        XCTAssertEqual(disabled.bytes, 0)
        second.commit()
        third.commit()
        third.waitUntilCompleted()
    }
}
