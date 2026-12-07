import XCTest
@testable import SwiftLayout

/// Golden snapshots of everything `GraphLayoutCoordinator` publishes.
///
/// These pin both the FFI contract as seen from Swift and the transformations
/// the coordinator performs on top of it: edge identity, label reattachment,
/// reversed-route orientation, self-loop metadata, and engine bounds.
final class CoordinatorSnapshotTests: XCTestCase {
    @MainActor
    func testCycleGraphCoordinatorMatchesSnapshot() async {
        let coordinator = await makeSnapshotCoordinator()

        XCTAssertNil(coordinator.lastError)
        XCTAssertFalse(coordinator.isLayingOut)
        XCTAssertEqual(coordinator.nodes.count, 3)
        XCTAssertEqual(coordinator.routes.count, 5)
        XCTAssertEqual(coordinator.selfLoops.count, 1)
        XCTAssertEqual(coordinator.routingStyle, .bezier)
        XCTAssertNotNil(coordinator.engineBounds)

        let state = SnapshotCoordinatorState(coordinator: coordinator)
        assertTextSnapshot(
            SnapshotStore.encodeJSON(state),
            named: "coordinator-cycle.json"
        )
    }

    @MainActor
    func testRepeatedRelayoutIsStable() async {
        let coordinator = await makeSnapshotCoordinator()
        let first = SnapshotStore.encodeJSON(
            SnapshotCoordinatorState(coordinator: coordinator)
        )

        await coordinator.relayout(SnapshotFlattener(), config: snapshotConfig)

        XCTAssertNil(coordinator.lastError)
        let second = SnapshotStore.encodeJSON(
            SnapshotCoordinatorState(coordinator: coordinator)
        )
        XCTAssertEqual(
            first,
            second,
            "the coordinator must publish identical state for an unchanged graph"
        )
    }
}
