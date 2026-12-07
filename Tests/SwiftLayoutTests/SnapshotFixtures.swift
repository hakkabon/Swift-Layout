import CoreGraphics
import Foundation
@testable import SwiftLayout

/// A domain node whose visual size is known to the snapshot renderer.
final class SnapshotNode {
    let name: String
    let width: Float
    let height: Float

    init(_ name: String, width: Float, height: Float) {
        self.name = name
        self.width = width
        self.height = height
    }
}

/// A small graph that exercises every route shape the coordinator publishes:
/// parallel edges, a reversed edge, a self-loop, labeled and unlabeled edges,
/// and nodes of different sizes.
struct SnapshotFlattener: GraphFlattening {
    let start = SnapshotNode("start", width: 64, height: 28)
    let end = SnapshotNode("end", width: 48, height: 24)
    let leaf = SnapshotNode("leaf", width: 40, height: 20)

    func flatten() -> (nodes: [FfiNode], edges: [FfiEdge], lookup: [UInt64: SnapshotNode]) {
        (
            nodes: [
                FfiNode(
                    id: 1, width: start.width, height: start.height,
                    rankHint: nil, rankConstraint: .preferred
                ),
                FfiNode(
                    id: 2, width: end.width, height: end.height,
                    rankHint: nil, rankConstraint: .preferred
                ),
                FfiNode(
                    id: 3, width: leaf.width, height: leaf.height,
                    rankHint: nil, rankConstraint: .preferred
                ),
            ],
            edges: [
                FfiEdge(id: 10, from: 1, to: 2, labelWidth: 32, labelHeight: 14),
                FfiEdge(id: 11, from: 1, to: 2, labelWidth: 24, labelHeight: 14),
                FfiEdge(id: 12, from: 2, to: 1, labelWidth: 36, labelHeight: 14),
                FfiEdge(id: 13, from: 1, to: 1, labelWidth: 28, labelHeight: 14),
                FfiEdge(id: 14, from: 2, to: 3, labelWidth: nil, labelHeight: nil),
            ],
            lookup: [1: start, 2: end, 3: leaf]
        )
    }

    func label(for edge: FfiEdge) -> String? {
        switch edge.id {
        case 10: return "alpha"
        case 11: return "beta"
        case 12: return "back"
        case 13: return "loop"
        default: return nil
        }
    }
}

let snapshotConfig = FfiConfig(
    hGap: 32,
    vGap: 56,
    relaxPasses: 4,
    sweeps: 4,
    algorithm: .brandesKopf,
    routing: .bezier,
    direction: .topToBottom
)

@MainActor
func makeSnapshotCoordinator() async -> GraphLayoutCoordinator<SnapshotNode> {
    let coordinator = GraphLayoutCoordinator<SnapshotNode>()
    await coordinator.relayout(SnapshotFlattener(), config: snapshotConfig)
    return coordinator
}

// MARK: - Coordinator snapshot model

struct SnapshotPoint: Encodable, Equatable {
    let x: Double
    let y: Double

    init(x: Double, y: Double) {
        self.x = SnapshotStore.rounded(x)
        self.y = SnapshotStore.rounded(y)
    }

    init(_ point: CGPoint) {
        self.init(x: Double(point.x), y: Double(point.y))
    }

    init(_ point: FfiPoint) {
        self.init(x: Double(point.x), y: Double(point.y))
    }
}

struct SnapshotSize: Encodable, Equatable {
    let width: Double
    let height: Double

    init(width: Double, height: Double) {
        self.width = SnapshotStore.rounded(width)
        self.height = SnapshotStore.rounded(height)
    }

    init(_ size: CGSize) {
        self.init(width: Double(size.width), height: Double(size.height))
    }
}

struct SnapshotRect: Encodable, Equatable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    init(_ rect: CGRect) {
        self.x = SnapshotStore.rounded(rect.minX)
        self.y = SnapshotStore.rounded(rect.minY)
        self.width = SnapshotStore.rounded(rect.width)
        self.height = SnapshotStore.rounded(rect.height)
    }
}

struct SnapshotNodeState: Encodable, Equatable {
    let id: UInt64
    let x: Double
    let y: Double

    init(_ node: PositionedNode<SnapshotNode>) {
        self.id = node.id
        self.x = SnapshotStore.rounded(node.x)
        self.y = SnapshotStore.rounded(node.y)
    }
}

struct SnapshotEdgeState: Encodable, Equatable {
    let id: UInt64
    let from: UInt64
    let to: UInt64
    let labelWidth: Double?
    let labelHeight: Double?

    init(_ edge: FfiEdge) {
        self.id = edge.id
        self.from = edge.from
        self.to = edge.to
        self.labelWidth = edge.labelWidth.map(SnapshotStore.rounded)
        self.labelHeight = edge.labelHeight.map(SnapshotStore.rounded)
    }
}

struct SnapshotArrowhead: Encodable, Equatable {
    let tip: SnapshotPoint
    let left: SnapshotPoint
    let right: SnapshotPoint
    let angle: Double

    init(_ arrowhead: FfiArrowhead) {
        self.tip = SnapshotPoint(arrowhead.tip)
        self.left = SnapshotPoint(arrowhead.left)
        self.right = SnapshotPoint(arrowhead.right)
        self.angle = SnapshotStore.rounded(arrowhead.angle)
    }
}

enum SnapshotSegment: Encodable, Equatable {
    case line(start: SnapshotPoint, end: SnapshotPoint)
    case cubicCurve(
        start: SnapshotPoint,
        control1: SnapshotPoint,
        control2: SnapshotPoint,
        end: SnapshotPoint
    )

    private enum CodingKeys: String, CodingKey {
        case kind
        case start
        case control1
        case control2
        case end
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .line(start, end):
            try container.encode("line", forKey: .kind)
            try container.encode(start, forKey: .start)
            try container.encode(end, forKey: .end)
        case let .cubicCurve(start, control1, control2, end):
            try container.encode("cubicCurve", forKey: .kind)
            try container.encode(start, forKey: .start)
            try container.encode(control1, forKey: .control1)
            try container.encode(control2, forKey: .control2)
            try container.encode(end, forKey: .end)
        }
    }
}

extension SnapshotSegment {
    init(_ segment: FfiPathSegment) {
        switch segment {
        case let .line(start, end):
            self = .line(start: SnapshotPoint(start), end: SnapshotPoint(end))
        case let .cubicCurve(start, control1, control2, end):
            self = .cubicCurve(
                start: SnapshotPoint(start),
                control1: SnapshotPoint(control1),
                control2: SnapshotPoint(control2),
                end: SnapshotPoint(end)
            )
        }
    }
}

struct SnapshotRouteState: Encodable, Equatable {
    let id: UInt64
    let from: UInt64
    let to: UInt64
    let reversed: Bool
    let isSelfLoop: Bool
    let label: String?
    let points: [SnapshotPoint]
    let segments: [SnapshotSegment]
    let arrowhead: SnapshotArrowhead?
    let labelPosition: SnapshotPoint?

    init(_ route: PositionedEdgeRoute) {
        self.id = route.id
        self.from = route.from
        self.to = route.to
        self.reversed = route.reversed
        self.isSelfLoop = route.isSelfLoop
        self.label = route.label
        self.points = route.points.map(SnapshotPoint.init)
        self.segments = route.segments.map(SnapshotSegment.init)
        self.arrowhead = route.arrowhead.map(SnapshotArrowhead.init)
        self.labelPosition = route.labelPosition.map(SnapshotPoint.init)
    }
}

struct SnapshotCoordinatorState: Encodable, Equatable {
    let engineBounds: SnapshotRect?
    let nodes: [SnapshotNodeState]
    let routes: [SnapshotRouteState]
    let routingStyle: String
    let selfLoops: [SnapshotEdgeState]

    @MainActor
    init(coordinator: GraphLayoutCoordinator<SnapshotNode>) {
        self.engineBounds = coordinator.engineBounds.map(SnapshotRect.init)
        self.nodes = coordinator.nodes
            .sorted { $0.id < $1.id }
            .map(SnapshotNodeState.init)
        self.routes = coordinator.routes
            .sorted { $0.id < $1.id }
            .map(SnapshotRouteState.init)
        self.routingStyle = snapshotRoutingStyle(coordinator.routingStyle)
        self.selfLoops = coordinator.selfLoops
            .sorted { $0.id < $1.id }
            .map(SnapshotEdgeState.init)
    }
}

// MARK: - Rendering snapshot model

struct SnapshotPathElement: Encodable, Equatable {
    let kind: String
    let points: [SnapshotPoint]

    init(kind: String, points: [CGPoint]) {
        self.kind = kind
        self.points = points.map(SnapshotPoint.init)
    }
}

struct SnapshotPathState: Encodable, Equatable {
    let id: UInt64
    let elements: [SnapshotPathElement]
    let arrowhead: [SnapshotPoint]?
    let label: String?
    let labelPosition: SnapshotPoint?

    init(route: PositionedEdgeRoute, routingStyle: FfiRoutingStyle) {
        self.id = route.id
        self.elements = RoutePathBuilder.path(
            for: route,
            routingStyle: routingStyle
        )?.cgPath.snapshotElements ?? []
        self.arrowhead = route.arrowhead.map { arrowhead in
            [arrowhead.left, arrowhead.tip, arrowhead.right].map(SnapshotPoint.init)
        }
        self.label = route.label
        self.labelPosition = route.labelPosition.map(SnapshotPoint.init)
    }
}

struct SnapshotPlacementState: Encodable, Equatable {
    let anchor: String
    let offset: SnapshotPoint

    init(anchor: GraphAnchor, offset: CGSize) {
        self.anchor = anchor.rawValue
        self.offset = SnapshotPoint(
            x: Double(offset.width),
            y: Double(offset.height)
        )
    }
}

struct SnapshotPlacementScene: Encodable, Equatable {
    let bounds: SnapshotRect
    let canvas: SnapshotSize
    let anchors: [SnapshotPlacementState]
    let nilBounds: SnapshotPoint

    init(
        bounds: CGRect,
        canvas: CGSize,
        padding: CGFloat,
        nodeMargin: CGFloat
    ) {
        self.bounds = SnapshotRect(bounds)
        self.canvas = SnapshotSize(canvas)
        self.anchors = GraphAnchor.allCases.map { anchor in
            let offset = GraphPlacement.offset(
                boundingBox: bounds,
                canvasSize: canvas,
                anchor: anchor,
                padding: padding,
                nodeMargin: nodeMargin
            )
            return SnapshotPlacementState(anchor: anchor, offset: offset)
        }
        let nilOffset = GraphPlacement.offset(
            boundingBox: nil,
            canvasSize: canvas,
            anchor: .center,
            padding: padding,
            nodeMargin: nodeMargin
        )
        self.nilBounds = SnapshotPoint(
            x: Double(nilOffset.width),
            y: Double(nilOffset.height)
        )
    }
}

struct SnapshotFallbackPaths: Encodable, Equatable {
    let bezier: [SnapshotPathElement]
    let straight: [SnapshotPathElement]
}

struct SnapshotRenderingState: Encodable, Equatable {
    let placement: SnapshotPlacementScene
    let paths: [SnapshotPathState]
    let fallback: SnapshotFallbackPaths

    @MainActor
    init(
        coordinator: GraphLayoutCoordinator<SnapshotNode>,
        placementBounds: CGRect,
        canvasSize: CGSize,
        padding: CGFloat = 24,
        nodeMargin: CGFloat = 24
    ) {
        self.placement = SnapshotPlacementScene(
            bounds: placementBounds,
            canvas: canvasSize,
            padding: padding,
            nodeMargin: nodeMargin
        )
        self.paths = coordinator.routes
            .sorted { $0.id < $1.id }
            .map { SnapshotPathState(route: $0, routingStyle: coordinator.routingStyle) }

        let manualRoute = PositionedEdgeRoute(
            id: 999,
            from: 1,
            to: 2,
            reversed: false,
            isSelfLoop: false,
            points: [
                CGPoint(x: -80, y: 0),
                CGPoint(x: -20, y: -40),
                CGPoint(x: 20, y: 40),
                CGPoint(x: 80, y: 0),
            ],
            segments: [],
            label: nil,
            arrowhead: nil,
            labelPosition: nil
        )
        self.fallback = SnapshotFallbackPaths(
            bezier: RoutePathBuilder.path(for: manualRoute, routingStyle: .bezier)?
                .cgPath.snapshotElements ?? [],
            straight: RoutePathBuilder.path(for: manualRoute, routingStyle: .straight)?
                .cgPath.snapshotElements ?? []
        )
    }
}

// MARK: - Helpers

func snapshotRoutingStyle(_ style: FfiRoutingStyle) -> String {
    switch style {
    case .straight: return "straight"
    case .orthogonal: return "orthogonal"
    case .bezier: return "bezier"
    }
}

extension CGPath {
    var snapshotElements: [SnapshotPathElement] {
        var elements: [SnapshotPathElement] = []
        applyWithBlock { pointer in
            let element = pointer.pointee
            let points = UnsafeBufferPointer(
                start: element.points,
                count: snapshotPointCount(for: element.type)
            )
            elements.append(
                SnapshotPathElement(
                    kind: snapshotKind(for: element.type),
                    points: Array(points)
                )
            )
        }
        return elements
    }

    private func snapshotPointCount(for type: CGPathElementType) -> Int {
        switch type {
        case .moveToPoint, .addLineToPoint: return 1
        case .addQuadCurveToPoint: return 2
        case .addCurveToPoint: return 3
        case .closeSubpath: return 0
        @unknown default: return 0
        }
    }

    private func snapshotKind(for type: CGPathElementType) -> String {
        switch type {
        case .moveToPoint: return "move"
        case .addLineToPoint: return "line"
        case .addQuadCurveToPoint: return "quadCurve"
        case .addCurveToPoint: return "curve"
        case .closeSubpath: return "close"
        @unknown default: return "unknown"
        }
    }
}
