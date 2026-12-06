import Foundation
import SwiftLayout

/// Converts parsed DOT/JSON graphs into the exact `FfiNode`/`FfiEdge` input
/// shape the layout engine consumes.
public enum FixtureBuilder {
    public static let defaultNodeWidth: Float = 54   // 0.75in, Graphviz's default
    public static let defaultNodeHeight: Float = 36  // 0.5in
    public static let pointsPerInch: Float = 72

    public static func build(from graph: DotGraph, name: String, source: String) -> GraphSpec {
        var idByName: [String: UInt64] = [:]
        idByName.reserveCapacity(graph.nodes.count)

        var ffiNodes: [FfiNode] = []
        ffiNodes.reserveCapacity(graph.nodes.count)

        for (index, node) in graph.nodes.enumerated() {
            let id = UInt64(index)
            idByName[node.name] = id

            let label = DotText.resolveLabel(node.label, fallback: node.name)
            let size = nodeSize(
                label: label,
                widthInches: node.widthInches,
                heightInches: node.heightInches
            )
            ffiNodes.append(
                FfiNode(
                    id: id,
                    width: size.width,
                    height: size.height,
                    rankHint: nil,
                    rankConstraint: .preferred
                )
            )
        }

        var ffiEdges: [FfiEdge] = []
        ffiEdges.reserveCapacity(graph.edges.count)

        for (index, edge) in graph.edges.enumerated() {
            guard let from = idByName[edge.from], let to = idByName[edge.to] else {
                continue
            }
            let labelSize = edgeLabelSize(edge.label)
            ffiEdges.append(
                FfiEdge(
                    id: UInt64(index),
                    from: from,
                    to: to,
                    labelWidth: labelSize?.width,
                    labelHeight: labelSize?.height
                )
            )
        }

        return GraphSpec(name: name, source: source, nodes: ffiNodes, edges: ffiEdges)
    }

    /// Builds a fixture from Graphviz's `-Tjson0` output.
    public static func build(
        fromJSON data: Data,
        name: String,
        source: String
    ) throws -> GraphSpec {
        let raw = try JSONSerialization.jsonObject(with: data)
        guard let object = raw as? [String: Any] else {
            throw FixtureError.invalidJSON("top-level value is not an object")
        }

        let graphName = object["name"] as? String ?? name
        let objects = object["objects"] as? [[String: Any]] ?? []

        var idByGvid: [Int64: UInt64] = [:]
        var ffiNodes: [FfiNode] = []
        var order: [UInt64] = []

        for item in objects {
            // Cluster/subgraph objects contain a `nodes` array; nodes don't.
            guard item["nodes"] == nil else { continue }
            guard let gvid = integer(item["_gvid"]) else { continue }

            let id = UInt64(idByGvid.count)
            idByGvid[gvid] = id
            order.append(id)

            let nodeName = item["name"] as? String ?? "node\(gvid)"
            let rawLabel = item["label"] as? String
            let label = DotText.resolveLabel(
                rawLabel.map { DotText.stripHTML($0) },
                fallback: nodeName
            )
            let widthInches = float(item["width"])
            let heightInches = float(item["height"])
            let size = nodeSize(
                label: label,
                widthInches: widthInches,
                heightInches: heightInches
            )

            ffiNodes.append(
                FfiNode(
                    id: id,
                    width: size.width,
                    height: size.height,
                    rankHint: nil,
                    rankConstraint: .preferred
                )
            )
        }

        var ffiEdges: [FfiEdge] = []
        let rawEdges = object["edges"] as? [[String: Any]] ?? []
        ffiEdges.reserveCapacity(rawEdges.count)

        for (index, item) in rawEdges.enumerated() {
            guard
                let tail = integer(item["tail"]),
                let head = integer(item["head"]),
                let from = idByGvid[tail],
                let to = idByGvid[head]
            else {
                continue
            }
            let rawLabel = item["label"] as? String
            let label = rawLabel.map { DotText.stripHTML($0) }
            let labelSize = edgeLabelSize(label)
            ffiEdges.append(
                FfiEdge(
                    id: UInt64(index),
                    from: from,
                    to: to,
                    labelWidth: labelSize?.width,
                    labelHeight: labelSize?.height
                )
            )
        }

        return GraphSpec(
            name: name.isEmpty ? graphName : name,
            source: source,
            nodes: ffiNodes,
            edges: ffiEdges
        )
    }

    public static func nodeSize(
        label: String,
        widthInches: Float?,
        heightInches: Float?
    ) -> (width: Float, height: Float) {
        var width = widthInches.map { max(8, $0 * pointsPerInch) } ?? defaultNodeWidth
        var height = heightInches.map { max(8, $0 * pointsPerInch) } ?? defaultNodeHeight

        // Graphviz's default node size is fixed unless `fixedsize` is set.
        // For benchmarks, grow the estimate for long labels so the graph
        // shape remains representative of what a renderer would produce.
        if widthInches == nil, label.count > 12 {
            width = max(width, Float(label.count) * 7 + 16)
        }
        if heightInches == nil, label.count > 24 {
            height = max(height, 36 + Float((label.count - 1) / 24) * 16)
        }
        return (width, height)
    }

    public static func edgeLabelSize(_ label: String?) -> (width: Float, height: Float)? {
        guard let label, !label.isEmpty else { return nil }
        let width = max(20, Float(label.count) * 7 + 12)
        return (width, 16)
    }

    private static func integer(_ value: Any?) -> Int64? {
        if let number = value as? NSNumber {
            return number.int64Value
        }
        if let string = value as? String {
            return Int64(string)
        }
        return nil
    }

    private static func float(_ value: Any?) -> Float? {
        if let number = value as? NSNumber {
            return number.floatValue
        }
        if let string = value as? String {
            return Float(string)
        }
        return nil
    }
}

public enum FixtureError: Error, CustomStringConvertible {
    case invalidJSON(String)

    public var description: String {
        switch self {
        case .invalidJSON(let message):
            return "invalid Graphviz JSON: \(message)"
        }
    }
}
