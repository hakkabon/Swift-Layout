import XCTest
import CoreGraphics
import SwiftUI
@testable import SwiftLayout

private final class SegmentNode {}

private struct SegmentFlattener: GraphFlattening {
    let source = SegmentNode()
    let target = SegmentNode()

    func flatten() -> (nodes: [FfiNode], edges: [FfiEdge], lookup: [UInt64: SegmentNode]) {
        (
            nodes: [
                FfiNode(id: 1, width: 40, height: 20, rankHint: nil, rankConstraint: .preferred),
                FfiNode(id: 2, width: 40, height: 20, rankHint: nil, rankConstraint: .preferred),
            ],
            edges: [FfiEdge(id: 7, from: 1, to: 2, labelWidth: nil, labelHeight: nil)],
            lookup: [1: source, 2: target]
        )
    }
}

private let bezierConfig = FfiConfig(
    hGap: 24,
    vGap: 48,
    relaxPasses: 4,
    sweeps: 4,
    algorithm: .brandesKopf,
    routing: .bezier,
    direction: .topToBottom
)

final class RouteSegmentsTests: XCTestCase {
    @MainActor
    func testCoordinatorForwardsEngineSegments() async throws {
        let coordinator = GraphLayoutCoordinator<SegmentNode>()
        await coordinator.relayout(SegmentFlattener(), config: bezierConfig)

        XCTAssertNil(coordinator.lastError)
        let route = try XCTUnwrap(coordinator.routes.first)
        XCTAssertEqual(route.points.count, 4)
        XCTAssertEqual(route.segments.count, 1)

        guard case let .cubicCurve(start, control1, control2, end) = try XCTUnwrap(route.segments.first) else {
            return XCTFail("expected one cubic curve segment")
        }

        XCTAssertEqual(CGFloat(start.x), route.points[0].x, accuracy: 0.001)
        XCTAssertEqual(CGFloat(start.y), route.points[0].y, accuracy: 0.001)
        XCTAssertEqual(CGFloat(control1.x), route.points[1].x, accuracy: 0.001)
        XCTAssertEqual(CGFloat(control1.y), route.points[1].y, accuracy: 0.001)
        XCTAssertEqual(CGFloat(control2.x), route.points[2].x, accuracy: 0.001)
        XCTAssertEqual(CGFloat(control2.y), route.points[2].y, accuracy: 0.001)
        XCTAssertEqual(CGFloat(end.x), route.points[3].x, accuracy: 0.001)
        XCTAssertEqual(CGFloat(end.y), route.points[3].y, accuracy: 0.001)
    }

    func testPathBuilderPrefersSegmentsOverPoints() throws {
        // The points describe a straight line, but the segment describes a
        // curve. If the builder re-derived the path from `points`, the
        // result would contain no curve element.
        let route = PositionedEdgeRoute(
            id: 1,
            from: 0,
            to: 1,
            reversed: false,
            isSelfLoop: false,
            points: [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 100)],
            segments: [
                .cubicCurve(
                    start: FfiPoint(x: 0, y: 0),
                    control1: FfiPoint(x: 100, y: 0),
                    control2: FfiPoint(x: 0, y: 100),
                    end: FfiPoint(x: 100, y: 100)
                )
            ],
            label: nil,
            arrowhead: nil,
            labelPosition: nil
        )

        let path = try XCTUnwrap(RoutePathBuilder.path(for: route, routingStyle: .straight))
        var elementTypes: [CGPathElementType] = []
        path.cgPath.applyWithBlock { element in
            elementTypes.append(element.pointee.type)
        }

        XCTAssertTrue(elementTypes.contains(.addCurveToPoint), "expected the segment's cubic curve")
        XCTAssertFalse(elementTypes.contains(.addLineToPoint), "points must not be re-derived when segments exist")
    }

    func testPathBuilderFallsBackToPointsForManuallyBuiltRoutes() throws {
        let route = PositionedEdgeRoute(
            id: 1,
            from: 0,
            to: 1,
            reversed: false,
            isSelfLoop: false,
            points: [CGPoint(x: 0, y: 0), CGPoint(x: 30, y: 40)],
            label: nil,
            arrowhead: nil,
            labelPosition: nil
        )

        let path = try XCTUnwrap(RoutePathBuilder.path(for: route, routingStyle: .straight))
        var elementTypes: [CGPathElementType] = []
        path.cgPath.applyWithBlock { element in
            elementTypes.append(element.pointee.type)
        }

        XCTAssertEqual(elementTypes, [.moveToPoint, .addLineToPoint])
    }

    func testPathBuilderMovesToStartOfNonContiguousSegments() throws {
        let route = PositionedEdgeRoute(
            id: 2,
            from: 0,
            to: 1,
            reversed: false,
            isSelfLoop: false,
            points: [],
            segments: [
                .line(start: FfiPoint(x: 0, y: 0), end: FfiPoint(x: 10, y: 10)),
                .line(start: FfiPoint(x: 30, y: 30), end: FfiPoint(x: 40, y: 40)),
            ],
            label: nil,
            arrowhead: nil,
            labelPosition: nil
        )

        let path = try XCTUnwrap(RoutePathBuilder.path(for: route, routingStyle: .straight))
        var elements: [(CGPathElementType, CGPoint?)] = []
        path.cgPath.applyWithBlock { element in
            let type = element.pointee.type
            let point = type == .closeSubpath ? nil : element.pointee.points[0]
            elements.append((type, point))
        }

        XCTAssertEqual(
            elements.map(\.0),
            [.moveToPoint, .addLineToPoint, .moveToPoint, .addLineToPoint]
        )
        XCTAssertEqual(elements[2].1, CGPoint(x: 30, y: 30))
    }

    func testPathBuilderDoesNotEmitExtraMoveForContiguousSegments() throws {
        let route = PositionedEdgeRoute(
            id: 3,
            from: 0,
            to: 1,
            reversed: false,
            isSelfLoop: false,
            points: [],
            segments: [
                .line(start: FfiPoint(x: 0, y: 0), end: FfiPoint(x: 10, y: 10)),
                .line(start: FfiPoint(x: 10, y: 10), end: FfiPoint(x: 20, y: 0)),
            ],
            label: nil,
            arrowhead: nil,
            labelPosition: nil
        )

        let path = try XCTUnwrap(RoutePathBuilder.path(for: route, routingStyle: .orthogonal))
        var elementTypes: [CGPathElementType] = []
        path.cgPath.applyWithBlock { element in
            elementTypes.append(element.pointee.type)
        }

        XCTAssertEqual(elementTypes, [.moveToPoint, .addLineToPoint, .addLineToPoint])
    }

    @MainActor
    func testGraphVisualizationViewAnimatableDataTracksOffset() {
        let coordinator = GraphLayoutCoordinator<SegmentNode>()
        var view = GraphVisualizationView(
            coordinator: coordinator,
            offset: CGSize(width: 12, height: -8),
            nodeContent: { _ in AnyView(EmptyView()) }
        )

        XCTAssertEqual(view.animatableData.first, 12)
        XCTAssertEqual(view.animatableData.second, -8)

        view.animatableData = AnimatablePair(45, 90)
        XCTAssertEqual(view.offset, CGSize(width: 45, height: 90))
    }
}
