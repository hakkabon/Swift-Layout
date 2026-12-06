import Foundation
import SwiftLayout

/// Structural invariants that should hold for every layout result, independent
/// of graph size or routing style. These are deliberately engine-contract
/// checks, not visual-quality judgements: the benchmark corpus includes
/// intentionally ugly graphs.
public enum Verification {
    public static let epsilon: Float = 0.05

    public static func verify(graph: GraphSpec, result: FfiLayoutResult) -> [String] {
        var issues: [String] = []

        let inputNodeIDs = Set(graph.nodes.map(\.id))
        let inputEdgeIDs = Set(graph.edges.map(\.id))
        let edgeByID = Dictionary(uniqueKeysWithValues: graph.edges.map { ($0.id, $0) })

        // --- Positions -----------------------------------------------------
        var positionByID: [UInt64: FfiPosition] = [:]
        positionByID.reserveCapacity(result.positions.count)

        for position in result.positions {
            if positionByID[position.id] != nil {
                issues.append("duplicate position for node \(position.id)")
            }
            positionByID[position.id] = position

            if !position.x.isFinite || !position.y.isFinite {
                issues.append("non-finite position for node \(position.id): (\(position.x), \(position.y))")
            }
        }

        if Set(positionByID.keys) != inputNodeIDs {
            let missing = inputNodeIDs.subtracting(positionByID.keys)
            let extra = Set(positionByID.keys).subtracting(inputNodeIDs)
            if !missing.isEmpty {
                issues.append("missing positions for \(missing.count) node(s): \(sample(missing))")
            }
            if !extra.isEmpty {
                issues.append("positions for \(extra.count) unknown node(s): \(sample(extra))")
            }
        }

        // --- Routes --------------------------------------------------------
        var routeByID: [UInt64: FfiEdgeRoute] = [:]
        routeByID.reserveCapacity(result.routes.count)

        for route in result.routes {
            if routeByID[route.id] != nil {
                issues.append("duplicate route for edge \(route.id)")
            }
            routeByID[route.id] = route

            guard let edge = edgeByID[route.id] else {
                issues.append("route \(route.id) has no matching input edge")
                continue
            }

            if route.from != edge.from || route.to != edge.to {
                issues.append(
                    "route \(route.id) endpoints (\(route.from) -> \(route.to)) " +
                    "do not match input (\(edge.from) -> \(edge.to))"
                )
            }

            let isSelfLoop = edge.from == edge.to
            if route.isSelfLoop != isSelfLoop {
                issues.append("route \(route.id) isSelfLoop=\(route.isSelfLoop), expected \(isSelfLoop)")
            }

            if route.waypoints.count < 2 {
                issues.append("route \(route.id) has only \(route.waypoints.count) waypoint(s)")
            }
            if route.segments.isEmpty {
                issues.append("route \(route.id) has no path segments")
            }

            for (index, point) in route.waypoints.enumerated() {
                if !point.x.isFinite || !point.y.isFinite {
                    issues.append("route \(route.id) waypoint \(index) is non-finite: (\(point.x), \(point.y))")
                    break
                }
            }

            if let arrowhead = route.arrowhead {
                if !arrowhead.tip.x.isFinite || !arrowhead.tip.y.isFinite {
                    issues.append("route \(route.id) arrow tip is non-finite")
                }
                if !arrowhead.left.x.isFinite || !arrowhead.left.y.isFinite ||
                    !arrowhead.right.x.isFinite || !arrowhead.right.y.isFinite ||
                    !arrowhead.angle.isFinite {
                    issues.append("route \(route.id) arrowhead has non-finite geometry")
                }
                if let last = route.waypoints.last {
                    if abs(arrowhead.tip.x - last.x) > epsilon || abs(arrowhead.tip.y - last.y) > epsilon {
                        issues.append(
                            "route \(route.id) arrow tip (\(arrowhead.tip.x), \(arrowhead.tip.y)) " +
                            "does not touch last waypoint (\(last.x), \(last.y))"
                        )
                    }
                }
            } else {
                issues.append("route \(route.id) has no arrowhead")
            }

            let hasLabelDimensions = edge.labelWidth != nil && edge.labelHeight != nil
            if hasLabelDimensions {
                if let labelPosition = route.labelPosition {
                    if !labelPosition.x.isFinite || !labelPosition.y.isFinite {
                        issues.append("route \(route.id) label position is non-finite")
                    }
                } else {
                    issues.append("route \(route.id) has label dimensions but no label position")
                }
            } else if route.labelPosition != nil {
                issues.append("route \(route.id) has a label position but no label dimensions")
            }

            // Reversed routes are still emitted in the caller's original
            // from -> to direction, so the arrow tip above is already at the
            // logical target.
        }

        if Set(routeByID.keys) != inputEdgeIDs {
            let missing = inputEdgeIDs.subtracting(routeByID.keys)
            let extra = Set(routeByID.keys).subtracting(inputEdgeIDs)
            if !missing.isEmpty {
                issues.append("missing routes for \(missing.count) edge(s): \(sample(missing))")
            }
            if !extra.isEmpty {
                issues.append("routes for \(extra.count) unknown edge(s): \(sample(extra))")
            }
        }

        // --- Self-loop metadata -------------------------------------------
        let expectedSelfLoops = Set(graph.edges.filter { $0.from == $0.to }.map(\.id))
        let actualSelfLoops = Set(result.selfLoops.map(\.id))
        if actualSelfLoops != expectedSelfLoops {
            issues.append(
                "self-loop metadata mismatch: expected \(expectedSelfLoops.count), " +
                "got \(actualSelfLoops.count)"
            )
        }

        // --- Bounds --------------------------------------------------------
        let bounds = result.bounds
        if !bounds.minX.isFinite || !bounds.minY.isFinite ||
            !bounds.maxX.isFinite || !bounds.maxY.isFinite ||
            !bounds.width.isFinite || !bounds.height.isFinite {
            issues.append("bounds contain non-finite values")
        } else {
            if bounds.minX > bounds.maxX || bounds.minY > bounds.maxY {
                issues.append("bounds are inverted: min > max")
            }
            if abs(bounds.width - (bounds.maxX - bounds.minX)) > epsilon {
                issues.append("bounds width is inconsistent with min/max")
            }
            if abs(bounds.height - (bounds.maxY - bounds.minY)) > epsilon {
                issues.append("bounds height is inconsistent with min/max")
            }
        }

        if !graph.nodes.isEmpty {
            for node in graph.nodes {
                guard let position = positionByID[node.id] else { continue }
                let halfWidth = node.width / 2
                let halfHeight = node.height / 2
                let minX = position.x - halfWidth
                let maxX = position.x + halfWidth
                let minY = position.y - halfHeight
                let maxY = position.y + halfHeight

                if minX < bounds.minX - epsilon || maxX > bounds.maxX + epsilon ||
                    minY < bounds.minY - epsilon || maxY > bounds.maxY + epsilon {
                    issues.append(
                        "node \(node.id) rectangle [\(minX), \(maxX)] x [\(minY), \(maxY)] " +
                        "is outside bounds [\(bounds.minX), \(bounds.maxX)] x [\(bounds.minY), \(bounds.maxY)]"
                    )
                    break
                }
            }

            for route in result.routes {
                for point in route.waypoints {
                    if point.x < bounds.minX - epsilon || point.x > bounds.maxX + epsilon ||
                        point.y < bounds.minY - epsilon || point.y > bounds.maxY + epsilon {
                        issues.append("route \(route.id) waypoint lies outside engine bounds")
                        break
                    }
                }

                if let labelPosition = route.labelPosition,
                   let edge = edgeByID[route.id],
                   let labelWidth = edge.labelWidth,
                   let labelHeight = edge.labelHeight {
                    let labelMinX = labelPosition.x - labelWidth / 2
                    let labelMaxX = labelPosition.x + labelWidth / 2
                    let labelMinY = labelPosition.y - labelHeight / 2
                    let labelMaxY = labelPosition.y + labelHeight / 2
                    if labelMinX < bounds.minX - epsilon || labelMaxX > bounds.maxX + epsilon ||
                        labelMinY < bounds.minY - epsilon || labelMaxY > bounds.maxY + epsilon {
                        issues.append("route \(route.id) label rectangle lies outside engine bounds")
                    }
                }
            }
        }

        return issues
    }

    private static func sample<S: Sequence>(_ values: S, limit: Int = 5) -> String where S.Element == UInt64 {
        let sorted = values.sorted()
        let head = sorted.prefix(limit).map(String.init).joined(separator: ", ")
        return sorted.count > limit ? "\(head), …" : head
    }
}
