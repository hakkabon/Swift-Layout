//
//  EdgeRouteNormalizationTests.swift
//  SwiftLayoutTests
//

import XCTest
@testable import SwiftLayout

/// Two nodes, three parallel edges (two forward, one backward), plus a
/// self-loop. This is intentionally the smallest graph that exercises every
/// route-identity/label case that used to fail:
///
/// - parallel edges with distinct labels (endpoint buckets could not tell
///   them apart),
/// - a reversed edge (its label used to be dropped, and its geometry ran
///   through both nodes before the engine normalized reversed routes),
/// - a self-loop (excluded from cycle breaking but still needs its label).
private final class CycleNode {
    let name: String
    init(_ name: String) { self.name = name }
}

private struct CycleFlattener: GraphFlattening {
    let a = CycleNode("a")
    let b = CycleNode("b")

    func flatten() -> (nodes: [FfiNode], edges: [FfiEdge], lookup: [UInt64: CycleNode]) {
        (
            nodes: [
                FfiNode(id: 1, width: 40, height: 20, rankHint: nil, rankConstraint: .preferred),
                FfiNode(id: 2, width: 40, height: 20, rankHint: nil, rankConstraint: .preferred),
            ],
            edges: [
                FfiEdge(id: 10, from: 1, to: 2, labelWidth: 28, labelHeight: 14),
                FfiEdge(id: 11, from: 1, to: 2, labelWidth: 28, labelHeight: 14),
                FfiEdge(id: 12, from: 2, to: 1, labelWidth: 28, labelHeight: 14),
                FfiEdge(id: 13, from: 1, to: 1, labelWidth: 28, labelHeight: 14),
            ],
            lookup: [1: a, 2: b]
        )
    }

    func label(for edge: FfiEdge) -> String? {
        switch edge.id {
        case 10: return "one"
        case 11: return "two"
        case 12: return "back"
        case 13: return "loop"
        default: return nil
        }
    }
}

private struct EmptyFlattener: GraphFlattening {
    func flatten() -> (nodes: [FfiNode], edges: [FfiEdge], lookup: [UInt64: CycleNode]) {
        ([], [], [:])
    }
}

private struct EdgeOnlyFlattener: GraphFlattening {
    func flatten() -> (nodes: [FfiNode], edges: [FfiEdge], lookup: [UInt64: CycleNode]) {
        (
            [],
            [FfiEdge(id: 0, from: 1, to: 2, labelWidth: nil, labelHeight: nil)],
            [:]
        )
    }
}

private let testConfig = FfiConfig(
    hGap: 24,
    vGap: 48,
    relaxPasses: 4,
    sweeps: 4,
    algorithm: .brandesKopf,
    routing: .straight,
    direction: .topToBottom
)

final class EdgeRouteNormalizationTests: XCTestCase {
    @MainActor
    private func makeCoordinator() async -> GraphLayoutCoordinator<CycleNode> {
        let coordinator = GraphLayoutCoordinator<CycleNode>()
        await coordinator.relayout(CycleFlattener(), config: testConfig)
        return coordinator
    }

    @MainActor
    func testStableEdgeIdentityAndLabelsSurviveParallelReversedAndSelfLoopEdges() async {
        let coordinator = await makeCoordinator()

        XCTAssertNil(coordinator.lastError)
        XCTAssertEqual(coordinator.routes.count, 4)

        let byID = Dictionary(uniqueKeysWithValues: coordinator.routes.map { ($0.id, $0) })
        XCTAssertEqual(byID[10]?.label, "one")
        XCTAssertEqual(byID[11]?.label, "two")
        XCTAssertEqual(byID[12]?.label, "back")
        XCTAssertEqual(byID[13]?.label, "loop")

        XCTAssertEqual(byID[12]?.from, 2)
        XCTAssertEqual(byID[12]?.to, 1)
        XCTAssertTrue(byID[12]?.reversed == true)
        XCTAssertTrue(byID[13]?.isSelfLoop == true)
    }

    @MainActor
    func testReversedRouteIsEmittedInOriginalDirection() async throws {
        let coordinator = await makeCoordinator()
        let route = try XCTUnwrap(coordinator.routes.first { $0.id == 12 })
        let source = try XCTUnwrap(coordinator.nodes.first { $0.id == 2 })
        let target = try XCTUnwrap(coordinator.nodes.first { $0.id == 1 })

        // Node 2 is below node 1 after layout. A 2 -> 1 edge must leave
        // node 2 through its top edge and enter node 1 through its bottom
        // edge — not the other way around.
        XCTAssertGreaterThan(source.y, target.y)
        let first = try XCTUnwrap(route.points.first)
        let last = try XCTUnwrap(route.points.last)
        XCTAssertEqual(first.x, source.x, accuracy: 0.001)
        XCTAssertEqual(first.y, source.y - 10, accuracy: 0.001)
        XCTAssertEqual(last.x, target.x, accuracy: 0.001)
        XCTAssertEqual(last.y, target.y + 10, accuracy: 0.001)

        // Arrowhead belongs at the logical target, pointing along the edge.
        let arrow = try XCTUnwrap(route.arrowhead)
        XCTAssertEqual(CGFloat(arrow.tip.x), last.x, accuracy: 0.001)
        XCTAssertEqual(CGFloat(arrow.tip.y), last.y, accuracy: 0.001)
        XCTAssertLessThan(arrow.angle, 0, "2 -> 1 flows upward, so the arrow angle must point up")
    }

    @MainActor
    func testForwardRouteArrowheadStillPointsAtTarget() async throws {
        let coordinator = await makeCoordinator()
        let route = try XCTUnwrap(coordinator.routes.first { $0.id == 10 })
        let target = try XCTUnwrap(coordinator.nodes.first { $0.id == 2 })
        let last = try XCTUnwrap(route.points.last)
        let arrow = try XCTUnwrap(route.arrowhead)

        XCTAssertFalse(route.reversed)
        XCTAssertEqual(CGFloat(arrow.tip.x), last.x, accuracy: 0.001)
        XCTAssertEqual(CGFloat(arrow.tip.y), last.y, accuracy: 0.001)
        XCTAssertGreaterThan(arrow.angle, 0, "1 -> 2 flows downward, so the arrow angle must point down")
        XCTAssertEqual(last.y, target.y - 10, accuracy: 0.001)
    }

    @MainActor
    func testEdgeIdentityIsStableAcrossRelayouts() async {
        let coordinator = await makeCoordinator()
        let first = coordinator.routes.map(\.id)
        await coordinator.relayout(CycleFlattener(), config: testConfig)
        XCTAssertEqual(coordinator.routes.map(\.id), first)
    }

    @MainActor
    func testEmptyRelayoutClearsStaleError() async {
        let coordinator = GraphLayoutCoordinator<CycleNode>()
        await coordinator.relayout(
            CycleFlattener(),
            config: FfiConfig(
                hGap: -1,
                vGap: 48,
                relaxPasses: 4,
                sweeps: 4,
                algorithm: .brandesKopf,
                routing: .straight,
                direction: .topToBottom
            )
        )
        XCTAssertNotNil(coordinator.lastError)

        await coordinator.relayout(EmptyFlattener(), config: testConfig)
        XCTAssertNil(coordinator.lastError)
        XCTAssertTrue(coordinator.nodes.isEmpty)
        XCTAssertTrue(coordinator.routes.isEmpty)
        XCTAssertNil(coordinator.engineBounds)
    }

    @MainActor
    func testEngineErrorsHaveReadableDescriptions() async {
        let coordinator = GraphLayoutCoordinator<CycleNode>()
        await coordinator.relayout(
            CycleFlattener(),
            config: FfiConfig(
                hGap: -1,
                vGap: 48,
                relaxPasses: 4,
                sweeps: 4,
                algorithm: .brandesKopf,
                routing: .straight,
                direction: .topToBottom
            )
        )

        guard case .engine(.InvalidGraph)? = coordinator.lastError else {
            return XCTFail("expected an InvalidGraph engine error, got \(String(describing: coordinator.lastError))")
        }
        let description = coordinator.lastError?.errorDescription ?? ""
        XCTAssertTrue(description.hasPrefix("Invalid graph:"))
        XCTAssertTrue(description.contains("horizontal gap"))
        XCTAssertFalse(description.contains("InvalidGraph(message:"))
    }

    @MainActor
    func testEmptyNodesWithEdgesSurfacesInvalidGraphError() async {
        let coordinator = GraphLayoutCoordinator<CycleNode>()
        await coordinator.relayout(EdgeOnlyFlattener(), config: testConfig)

        guard case .engine(.InvalidGraph)? = coordinator.lastError else {
            return XCTFail("expected an InvalidGraph engine error, got \(String(describing: coordinator.lastError))")
        }
    }

    @MainActor
    func testEmptyRelayoutUpdatesRoutingStyle() async {
        let coordinator = GraphLayoutCoordinator<CycleNode>()
        await coordinator.relayout(
            EmptyFlattener(),
            config: FfiConfig(
                hGap: 24,
                vGap: 48,
                relaxPasses: 4,
                sweeps: 4,
                algorithm: .brandesKopf,
                routing: .orthogonal,
                direction: .topToBottom
            )
        )

        XCTAssertNil(coordinator.lastError)
        XCTAssertEqual(coordinator.routingStyle, .orthogonal)
    }
}
