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

/// A routed edge in the caller's original orientation.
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
    /// `true` if the engine reversed this edge for layout.
    ///
    /// Informational only: `points` and `arrowhead` are always emitted in
    /// the original `from` → `to` direction, so renderers must not reverse
    /// anything themselves.
    public let reversed: Bool
    public let isSelfLoop: Bool
    /// The route path in original `from` → `to` order. Bezier routes use
    /// the engine's packed `(P0, C1, C2, P1, ...)` control-point format.
    ///
    /// Prefer `segments` for drawing: they already identify each line and
    /// cubic segment, so renderers don't have to re-derive segment
    /// boundaries from the routing style. `points` remains useful for
    /// hit-testing and coarse bounds.
    public let points: [CGPoint]
    /// The same path as `points`, decomposed by the engine into explicit
    /// line and cubic-curve segments. Empty only for routes constructed
    /// manually without engine output.
    public let segments: [FfiPathSegment]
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
        segments: [FfiPathSegment] = [],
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
        self.segments = segments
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

        guard !(ffiNodes.isEmpty && ffiEdges.isEmpty) else {
            nodes = []
            routes = []
            selfLoops = []
            routingStyle = config.routing
            engineBounds = nil
            isLayingOut = false
            return
        }

        isLayingOut = true
        defer {
            if generation == relayoutGeneration {
                isLayingOut = false
            }
        }

        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try layout(nodes: ffiNodes, edges: ffiEdges, config: config)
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
                PositionedEdgeRoute(
                    id: route.id,
                    from: route.from,
                    to: route.to,
                    reversed: route.reversed,
                    isSelfLoop: route.isSelfLoop,
                    points: route.waypoints.map {
                        CGPoint(x: CGFloat($0.x), y: CGFloat($0.y))
                    },
                    segments: route.segments,
                    label: labelsByEdgeID[route.id],
                    arrowhead: route.arrowhead,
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
