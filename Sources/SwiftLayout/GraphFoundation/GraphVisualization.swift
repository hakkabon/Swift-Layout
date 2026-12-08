//
//  GraphVisualization.swift
//  Test-FFI
//
//  Created by Ulf Akerstedt-Inoue on 2026/08/14.
//  Copyright © 2026 hakkabon software. All rights reserved.
//

import Foundation
import SwiftUI

/// Renders whatever the coordinator currently has laid out. Generic over
/// the domain node type so the same view works for syntax trees, FSA
/// states, SPPF nodes, or GSS nodes — only the flattener passed in at the
/// call site differs.

/// Important: Translate the drawing context inside the Canvas (or pass
/// the placement offset into GraphVisualizationView) so all strokes occur
/// in positive canvas space.

public struct GraphVisualizationView<Node: AnyObject>: View, Animatable {
    @ObservedObject var coordinator: GraphLayoutCoordinator<Node>
    var offset: CGSize = .zero
    var showsErrorAlert: Bool = true
    let nodeContent: (Node) -> AnyView
    let edgeLabelContent: (String) -> AnyView

    public nonisolated var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(offset.width, offset.height) }
        set { offset = CGSize(width: newValue.first, height: newValue.second) }
    }

    public var body: some View {
        ZStack {
            Canvas { context, size in
                // Translate the canvas context by the placement offset so
                // negative engine coordinates become positive canvas coordinates!
                context.translateBy(x: offset.width, y: offset.height)

                for route in coordinator.routes {
                    guard let path = RoutePathBuilder.path(
                        for: route,
                        routingStyle: coordinator.routingStyle
                    ) else { continue }

                    context.stroke(path, with: .color(.primary.opacity(0.8)), lineWidth: 1.5)

                    // Arrowhead, if the engine computed one for this route
                    // (it doesn't for a self-loop's own tip today). Purely
                    // geometric — tip + two wing vertices — so it belongs
                    // here rather than in each call site's node content.
                    if let ah = route.arrowhead {
                        var arrowPath = Path()
                        arrowPath.move(to: CGPoint(x: CGFloat(ah.left.x), y: CGFloat(ah.left.y)))
                        arrowPath.addLine(to: CGPoint(x: CGFloat(ah.tip.x), y: CGFloat(ah.tip.y)))
                        arrowPath.addLine(to: CGPoint(x: CGFloat(ah.right.x), y: CGFloat(ah.right.y)))
                        arrowPath.closeSubpath()
                        context.fill(arrowPath, with: .color(.primary.opacity(0.8)))
                    }
                }
            }

            ForEach(coordinator.nodes) { node in
                nodeContent(node.source)
                    .position(x: node.x + offset.width, y: node.y + offset.height)
            }

            ForEach(coordinator.routes) { route in
                if let label = route.label, let position = route.labelPosition {
                    edgeLabelContent(label)
                        .position(
                            x: position.x + offset.width,
                            y: position.y + offset.height
                        )
                }
            }

            if coordinator.isLayingOut {
                ProgressView()
                    .padding(8)
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .alert(
            "Layout failed",
            isPresented: errorAlertPresented,
            presenting: coordinator.lastError
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { error in
            Text(error.errorDescription ?? "Unknown error")
        }
    }

    private var errorAlertPresented: Binding<Bool> {
        Binding(
            get: { showsErrorAlert && coordinator.lastError != nil },
            set: { isPresented in
                if !isPresented {
                    coordinator.lastError = nil
                }
            }
        )
    }
    
    // Explicitly write this to make it accessible outside the module
    public init(
        coordinator: GraphLayoutCoordinator<Node>,
        offset: CGSize = .zero,
        showsErrorAlert: Bool = true,
        nodeContent: @escaping (Node) -> AnyView,
        edgeLabelContent: @escaping (String) -> AnyView = { label in
            AnyView(
                Text(label)
                    .font(.caption)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 4))
            )
        }
    ) {
        self._coordinator = ObservedObject(wrappedValue: coordinator)
        self.offset = offset
        self.showsErrorAlert = showsErrorAlert
        self.nodeContent = nodeContent
        self.edgeLabelContent = edgeLabelContent
    }
}

/// Builds a drawable `Path` from the engine's explicit line/curve segments.
///
/// The engine already identifies each Bezier segment's start, control
/// points, and end, so the renderer must not re-derive those boundaries
/// from `points` and the routing style. The point-based fallback exists
/// only for routes constructed manually without engine output.
enum RoutePathBuilder {
    static func path(for route: PositionedEdgeRoute, routingStyle: FfiRoutingStyle) -> Path? {
        if !route.segments.isEmpty {
            return path(from: route.segments)
        }
        return path(from: route.points, routingStyle: routingStyle)
    }

    private static func path(from segments: [FfiPathSegment]) -> Path? {
        var path = Path()
        var started = false

        func moveIfNeeded(to start: FfiPoint) {
            let startPoint = CGPoint(start)
            if !started || path.currentPoint != startPoint {
                path.move(to: startPoint)
                started = true
            }
        }

        for segment in segments {
            switch segment {
            case let .line(start, end):
                moveIfNeeded(to: start)
                path.addLine(to: CGPoint(end))

            case let .cubicCurve(start, control1, control2, end):
                moveIfNeeded(to: start)
                path.addCurve(
                    to: CGPoint(end),
                    control1: CGPoint(control1),
                    control2: CGPoint(control2)
                )
            }
        }

        return started ? path : nil
    }

    private static func path(from points: [CGPoint], routingStyle: FfiRoutingStyle) -> Path? {
        guard let first = points.first else { return nil }
        var path = Path()
        path.move(to: first)

        if points.count == 2 {
            path.addLine(to: points[1])
        } else if routingStyle == .bezier && points.count >= 4 && (points.count - 1) % 3 == 0 {
            var index = 1
            while index + 2 < points.count {
                path.addCurve(
                    to: points[index + 2],
                    control1: points[index],
                    control2: points[index + 1]
                )
                index += 3
            }
        } else {
            for point in points.dropFirst() {
                path.addLine(to: point)
            }
        }
        return path
    }
}

private extension CGPoint {
    init(_ point: FfiPoint) {
        self.init(x: CGFloat(point.x), y: CGFloat(point.y))
    }
}

extension GraphLayoutError: Identifiable {
    public var id: String { errorDescription ?? "unknown" }
}
