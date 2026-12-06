//
//  Coordinator.swift
//  Test-FFI
//
//  Created by Ulf Akerstedt-Inoue on 2026/08/12.
//  Copyright © 2026 hakkabon software. All rights reserved.
//

import Foundation

/// A domain node (`Source`) plus the position the layout engine assigned
/// it. This is what the SwiftUI view actually renders — it never sees
/// `FfiPosition` or FFI ids directly.
public struct PositionedNode<Source: AnyObject>: Identifiable {
    public let id: UInt64
    public let source: Source
    public let x: CGFloat
    public let y: CGFloat

    public init(id: UInt64, source: Source, x: CGFloat, y: CGFloat) {
        self.id = id
        self.source = source
        self.x = x
        self.y = y
    }
}

/// A routed edge, normalized back to the caller's original orientation.
public struct PositionedEdgeRoute: Identifiable {
    /// Stable edge identity from `FfiEdge.id`.
    ///
    /// This survives a relayout, so SwiftUI can animate labels between
    /// layouts instead of tearing every edge label down and recreating it.
    public let id: UInt64
    /// Source node's caller-assigned id, exactly as supplied in `FfiEdge.from`.
    public let from: UInt64
    /// Target node's caller-assigned id, exactly as supplied in `FfiEdge.to`.
    public let to: UInt64
    /// `true` if this edge had to be reversed for layout and was then
    /// normalized back.
    ///
    /// Informational only: `points` and `arrowhead` are always normalized
    /// back to the original `from` → `to` direction, so renderers must not
    /// reverse anything themselves.
    public let reversed: Bool
    public let isSelfLoop: Bool
    /// The route path in original `from` → `to` order. Bezier routes use
    /// the engine's packed `(P0, C1, C2, P1, ...)` control-point format.
    public let points: [CGPoint]
    /// Domain-provided label text associated with this route.
    public let label: String?
    /// Precomputed arrowhead geometry at the **`to`** end, straight from
    /// the layout engine. `GraphVisualizationView` draws this directly;
    /// callers building a custom renderer can use it too instead of
    /// re-deriving an arrowhead from `points`' tangent.
    public let arrowhead: FfiArrowhead?
    /// Obstacle-free label center position computed by the layout engine,
    /// if the originating edge had label dimensions. Prefer this over
    /// eyeballing a midpoint from `points` when placing an edge label.
    public let labelPosition: CGPoint?

    public init(
        id: UInt64,
        from: UInt64,
        to: UInt64,
        reversed: Bool,
        isSelfLoop: Bool,
        points: [CGPoint],
        label: String?,
        arrowhead: FfiArrowhead?,
        labelPosition: CGPoint?
    ) {
        self.id = id
        self.from = from
        self.to = to
        self.reversed = reversed
        self.isSelfLoop = isSelfLoop
        self.points = points
        self.label = label
        self.arrowhead = arrowhead
        self.labelPosition = labelPosition
    }
}

public enum GraphLayoutError: Error, LocalizedError {
    /// The layout engine rejected the graph or failed internally.
    case engine(FfiLayoutError)
    /// Anything else that crossed the FFI boundary — a conversion failure,
    /// an engine panic that UniFFI did not classify, etc. These used to be
    /// swallowed silently.
    case unexpected(String)

    public var errorDescription: String? {
        switch self {
        case .engine(.InvalidGraph(let message)):
            return "Invalid graph: \(message)"
        case .engine(.Internal(let message)):
            return "Layout engine error: \(message)"
        case .unexpected(let message):
            return "Layout failed: \(message)"
        }
    }
}

/// Runs the layout engine off the main thread and publishes a
/// domain-agnostic, positioned graph for the view to render.
@MainActor
public final class GraphLayoutCoordinator<Node: AnyObject>: ObservableObject {
    @Published public private(set) var nodes: [PositionedNode<Node>] = []
    @Published public private(set) var routes: [PositionedEdgeRoute] = []
    @Published public private(set) var selfLoops: [FfiEdge] = []
    @Published public private(set) var isLayingOut = false
    @Published public private(set) var routingStyle: FfiRoutingStyle = .straight
    @Published public var lastError: GraphLayoutError?
    /// The graph's bounding box exactly as computed by the layout engine —
    /// accounts for each node's real width/height, not just its center.
    /// `nil` until the first successful `relayout`. See `boundingBox`
    /// below, which is what most callers should actually use.
    @Published public private(set) var engineBounds: CGRect?

    /// Monotonic token used to discard results from superseded relayouts.
    /// A newer call may finish before an older one; only the newest result
    /// is allowed to publish.
    private var relayoutGeneration: UInt64 = 0

    // public initializer
    public init() {}

    /// Re-runs layout for whatever `flattener` currently describes.
    public func relayout<F: GraphFlattening>(_ flattener: F, config: FfiConfig) async where F.Node == Node {
        let (ffiNodes, ffiEdges, lookup) = flattener.flatten()

        // Labels are keyed by the caller's stable edge id, not by endpoint
        // pairs. Endpoint keys cannot distinguish parallel edges, and the
        // engine's route order/`reversed` flag is not a reliable bucket key.
        var labelsByEdgeID: [UInt64: String] = [:]
        for edge in ffiEdges {
            if let label = flattener.label(for: edge), !label.isEmpty {
                labelsByEdgeID[edge.id] = label
            }
        }

        // Every relayout supersedes anything still in flight, including the
        // empty-graph fast path (which must also clear a stale error).
        relayoutGeneration &+= 1
        let generation = relayoutGeneration
        lastError = nil

        guard !ffiNodes.isEmpty else {
            nodes = []
            routes = []
            selfLoops = []
            engineBounds = nil
            isLayingOut = false
            return
        }

        // The pinned engine has a reversed-edge endpoint bug: cycle breaking
        // swaps an edge's endpoints internally, but route generation still
        // attaches waypoints as if the edge ran in the original direction.
        // Breaking cycles here first gives the engine an acyclic graph whose
        // edges are already in layout order, so its attachment math is
        // correct. We then flip those routes back for rendering.
        let cycleBreak = CycleBreakPlan(nodes: ffiNodes, edges: ffiEdges)
        let engineEdges = cycleBreak.engineEdges
        let flippedEdgeIDs = cycleBreak.flippedEdgeIDs

        var originalEdges: [UInt64: FfiEdge] = [:]
        originalEdges.reserveCapacity(ffiEdges.count)
        for edge in ffiEdges {
            originalEdges[edge.id] = edge
        }

        isLayingOut = true
        defer {
            if generation == relayoutGeneration {
                isLayingOut = false
            }
        }

        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try layout(nodes: ffiNodes, edges: engineEdges, config: config)
            }.value

            // A newer relayout started while this one was running (or the
            // surrounding task was cancelled): never publish stale state.
            guard generation == relayoutGeneration, !Task.isCancelled else { return }

            // Rejoin each FfiPosition back to its domain node
            nodes = result.positions.compactMap { pos in
                guard let source = lookup[pos.id] else { return nil }
                return PositionedNode(id: pos.id, source: source, x: CGFloat(pos.x), y: CGFloat(pos.y))
            }
            routes = result.routes.map { route in
                let wasFlipped = flippedEdgeIDs.contains(route.id)
                let enginePoints = route.waypoints.map {
                    CGPoint(x: CGFloat($0.x), y: CGFloat($0.y))
                }
                // The engine packs Bezier control points in path order;
                // reversing the whole array reverses every segment too.
                let points = wasFlipped ? Array(enginePoints.reversed()) : enginePoints
                let arrowhead = wasFlipped
                    ? flippedArrowhead(route.arrowhead, tip: points.last)
                    : route.arrowhead
                let original = originalEdges[route.id]

                return PositionedEdgeRoute(
                    id: route.id,
                    from: original?.from ?? route.from,
                    to: original?.to ?? route.to,
                    reversed: wasFlipped,
                    isSelfLoop: route.isSelfLoop,
                    points: points,
                    label: labelsByEdgeID[route.id],
                    arrowhead: arrowhead,
                    labelPosition: route.labelPosition.map {
                        CGPoint(x: CGFloat($0.x), y: CGFloat($0.y))
                    }
                )
            }
            selfLoops = result.selfLoops
            routingStyle = config.routing
            engineBounds = CGRect(
                x: CGFloat(result.bounds.minX),
                y: CGFloat(result.bounds.minY),
                width: CGFloat(result.bounds.width),
                height: CGFloat(result.bounds.height)
            )
            lastError = nil
        } catch {
            // Ignore failures from a relayout that has already been
            // superseded, and never surface cancellation as a layout error.
            guard generation == relayoutGeneration, !Task.isCancelled else { return }
            if let engineError = error as? FfiLayoutError {
                lastError = .engine(engineError)
            } else {
                lastError = .unexpected(String(describing: error))
            }
        }
    }

    /// Flips an engine arrowhead 180° and moves it to the opposite end of
    /// a route that we reversed for rendering.
    private func flippedArrowhead(_ arrowhead: FfiArrowhead?, tip newTip: CGPoint?) -> FfiArrowhead? {
        guard let arrowhead, let newTip else { return arrowhead }
        let oldTip = CGPoint(x: CGFloat(arrowhead.tip.x), y: CGFloat(arrowhead.tip.y))

        func reflected(_ point: FfiPoint) -> FfiPoint {
            FfiPoint(
                x: Float(newTip.x + oldTip.x - CGFloat(point.x)),
                y: Float(newTip.y + oldTip.y - CGFloat(point.y))
            )
        }

        var angle = arrowhead.angle + Float.pi
        if angle > Float.pi { angle -= 2 * Float.pi }

        return FfiArrowhead(
            tip: FfiPoint(x: Float(newTip.x), y: Float(newTip.y)),
            angle: angle,
            // Point reflection swaps left and right.
            left: reflected(arrowhead.right),
            right: reflected(arrowhead.left)
        )
    }
}

/// The subset of the engine's cycle breaker needed to give the pinned
/// binary an already-acyclic edge list.
///
/// This mirrors `break_cycles` in the Rust engine exactly: iterative
/// three-colour DFS over edges in input order, marking back edges. Because
/// the engine will see the resulting DAG, it performs no reversals of its
/// own, and every route is emitted in layout order with correct node-edge
/// attachments.
private struct CycleBreakPlan {
    let engineEdges: [FfiEdge]
    let flippedEdgeIDs: Set<UInt64>

    init(nodes: [FfiNode], edges: [FfiEdge]) {
        var nodeIndex: [UInt64: Int] = [:]
        nodeIndex.reserveCapacity(nodes.count)
        for (index, node) in nodes.enumerated() {
            nodeIndex[node.id] = index
        }

        // The engine filters self-loops out before running its cycle
        // breaker; keep the adjacency indices aligned with that same list.
        var nonSelfLoopEdges: [FfiEdge] = []
        nonSelfLoopEdges.reserveCapacity(edges.count)
        var adjacency = Array(repeating: [(to: Int, edgeIndex: Int)](), count: nodes.count)

        for edge in edges where edge.from != edge.to {
            let edgeIndex = nonSelfLoopEdges.count
            nonSelfLoopEdges.append(edge)
            guard let from = nodeIndex[edge.from], let to = nodeIndex[edge.to] else { continue }
            adjacency[from].append((to, edgeIndex))
        }

        // 0 = white (unvisited), 1 = gray (on stack), 2 = black (finished)
        var colors = Array(repeating: UInt8(0), count: nodes.count)
        var flipped: Set<UInt64> = []

        for start in nodes.indices where colors[start] == 0 {
            colors[start] = 1
            var stack: [(node: Int, nextEdge: Int)] = [(start, 0)]

            while let top = stack.last {
                let u = top.node
                let cursor = top.nextEdge

                if cursor < adjacency[u].count {
                    stack[stack.count - 1].nextEdge += 1
                    let (v, edgeIndex) = adjacency[u][cursor]

                    if colors[v] == 0 {
                        colors[v] = 1
                        stack.append((v, 0))
                    } else if colors[v] == 1 {
                        flipped.insert(nonSelfLoopEdges[edgeIndex].id)
                    }
                } else {
                    colors[u] = 2
                    stack.removeLast()
                }
            }
        }

        var orientedEdges: [FfiEdge] = []
        orientedEdges.reserveCapacity(edges.count)
        for edge in edges {
            guard flipped.contains(edge.id) else {
                orientedEdges.append(edge)
                continue
            }
            var reversed = edge
            swap(&reversed.from, &reversed.to)
            orientedEdges.append(reversed)
        }

        self.engineEdges = orientedEdges
        self.flippedEdgeIDs = flipped
    }
}

extension GraphLayoutCoordinator {
    /// The graph's bounding box in its own (origin-centered) coordinate
    /// space.
    ///
    /// This now returns `engineBounds` — computed Rust-side from each
    /// node's actual width/height, not just its center — whenever it's
    /// available, which is the accurate box `GraphPlacement.offset` needs.
    /// A node-center/waypoint-only box is still computed as a fallback for
    /// the (normal) case where layout hasn't run yet, so callers keep
    /// getting *some* box back rather than `nil` for one frame.
    public var boundingBox: CGRect? {
        if let engineBounds { return engineBounds }
        guard !nodes.isEmpty else { return nil }
        var minX = CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude
        var maxY = -CGFloat.greatestFiniteMagnitude

        for node in nodes {
            minX = min(minX, node.x); maxX = max(maxX, node.x)
            minY = min(minY, node.y); maxY = max(maxY, node.y)
        }
        for route in routes {
            for point in route.points {
                minX = min(minX, point.x); maxX = max(maxX, point.x)
                minY = min(minY, point.y); maxY = max(maxY, point.y)
            }
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}
