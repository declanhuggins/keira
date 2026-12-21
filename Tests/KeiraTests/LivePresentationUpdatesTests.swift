import XCTest
@testable import Keira

@MainActor
final class LivePresentationUpdatesTests: XCTestCase {
    func testDragDropsBacklogAndAlwaysDeliversFinalPosition() async {
        let (published, output) = AsyncStream<Double>.makeStream()
        let (release, gate) = AsyncStream<Void>.makeStream()
        let updates = LivePresentationUpdates { _, value in
            output.yield(value.horizontalPosition)
            if value.horizontalPosition == 0 {
                for await _ in release { break }
            }
        }
        var iterator = published.makeAsyncIterator()
        updates.submit(projectID: "scene", presentation: .init(scaling: .free))
        let first = await iterator.next()
        XCTAssertEqual(first, 0)
        for i in 1...100 {
            updates.submit(projectID: "scene", presentation: .init(
                scaling: .free, horizontalPosition: Double(i) / 100
            ))
        }
        gate.finish()
        let next = await iterator.next()
        XCTAssertEqual(next, 1)
        withExtendedLifetime(updates) {}
    }
}
