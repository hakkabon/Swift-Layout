import Foundation
import SwiftLayout

public enum SyntheticProfile: String, CaseIterable, Sendable {
    case quick
    case standard
    case large

    public static func parse(_ raw: String) -> SyntheticProfile? {
        switch raw.lowercased() {
        case "quick", "small": return .quick
        case "standard", "default": return .standard
        case "large", "heavy": return .large
        default: return nil
        }
    }
}

/// Deterministic generators for the graph shapes the Graphviz corpus does not
/// cover at scale: long chains, wide layers, dense random DAGs, parallel edges,
/// self-loops, and label-heavy chains.
public enum SyntheticGraphs {
    public static func all(profile: SyntheticProfile) -> [GraphSpec] {
        var graphs: [GraphSpec] = []
        graphs.append(chain(count: profile == .quick ? 500 : 1_000))
        graphs.append(chain(count: 5_000, labeledEvery: 0))
        graphs.append(layered(layers: 10, width: 20))
        graphs.append(layered(layers: 50, width: 100))
        graphs.append(grid(rows: 50, columns: 50))
        graphs.append(cycle(count: 1_000))
        graphs.append(randomDAG(count: 5_000, extraEdgesPerNode: 1))
        graphs.append(parallelChain(count: 500, multiplicity: 3))
        graphs.append(selfLoops(count: 1_000))
        // Keep the quick profile above the BVH label-placement threshold so
        // the CI baseline also covers the 2371.dot regression class.
        graphs.append(labelHeavy(count: profile == .quick ? 5_000 : 1_000))

        if profile == .large {
            graphs.append(chain(count: 20_000))
            graphs.append(layered(layers: 100, width: 200))
            graphs.append(grid(rows: 100, columns: 100))
            graphs.append(randomDAG(count: 20_000, extraEdgesPerNode: 2))
            graphs.append(parallelChain(count: 2_000, multiplicity: 4))
        }

        return graphs
    }

    public static func chain(count: Int, labeledEvery: Int = 7) -> GraphSpec {
        var builder = GraphBuilder()
        var ids: [UInt64] = []
        ids.reserveCapacity(count)
        for _ in 0..<count {
            ids.append(builder.addNode())
        }
        for index in 0..<max(0, count - 1) {
            let label = labeledEvery > 0 && index % labeledEvery == 0 ? "edge \(index)" : nil
            builder.addEdge(from: ids[index], to: ids[index + 1], label: label)
        }
        return builder.finish(name: "synthetic/chain-\(count)-labeled", source: "synthetic")
    }

    public static func layered(layers: Int, width: Int) -> GraphSpec {
        var builder = GraphBuilder()
        var ids: [[UInt64]] = []
        ids.reserveCapacity(layers)

        for _ in 0..<layers {
            var row: [UInt64] = []
            row.reserveCapacity(width)
            for _ in 0..<width {
                row.append(builder.addNode())
            }
            ids.append(row)
        }

        for layer in 0..<max(0, layers - 1) {
            for index in 0..<width {
                let first = (index * 31 + layer * 17) % width
                let second = (first + max(1, width / 7)) % width
                builder.addEdge(from: ids[layer][index], to: ids[layer + 1][first])
                if second != first {
                    builder.addEdge(from: ids[layer][index], to: ids[layer + 1][second])
                }
            }
        }

        return builder.finish(
            name: "synthetic/layered-\(layers)x\(width)",
            source: "synthetic"
        )
    }

    public static func grid(rows: Int, columns: Int) -> GraphSpec {
        var builder = GraphBuilder()
        var ids: [[UInt64]] = []
        ids.reserveCapacity(rows)

        for _ in 0..<rows {
            var row: [UInt64] = []
            row.reserveCapacity(columns)
            for _ in 0..<columns {
                row.append(builder.addNode(width: 48, height: 24))
            }
            ids.append(row)
        }

        for row in 0..<rows {
            for column in 0..<columns {
                if column + 1 < columns {
                    builder.addEdge(from: ids[row][column], to: ids[row][column + 1])
                }
                if row + 1 < rows {
                    builder.addEdge(from: ids[row][column], to: ids[row + 1][column])
                }
            }
        }

        return builder.finish(name: "synthetic/grid-\(rows)x\(columns)", source: "synthetic")
    }

    public static func cycle(count: Int) -> GraphSpec {
        var builder = GraphBuilder()
        var ids: [UInt64] = []
        ids.reserveCapacity(count)
        for _ in 0..<count {
            ids.append(builder.addNode())
        }
        for index in 0..<max(0, count - 1) {
            builder.addEdge(from: ids[index], to: ids[index + 1])
        }
        if count > 1 {
            builder.addEdge(from: ids[count - 1], to: ids[0])
        }
        return builder.finish(name: "synthetic/cycle-\(count)", source: "synthetic")
    }

    public static func randomDAG(count: Int, extraEdgesPerNode: Int) -> GraphSpec {
        var builder = GraphBuilder()
        var ids: [UInt64] = []
        ids.reserveCapacity(count)
        for _ in 0..<count {
            ids.append(builder.addNode(width: 52, height: 24))
        }

        var random = SplitMix64(seed: 0x5EED_1234)
        for index in 1..<count {
            let fanout = 1 + Int(random.next() % UInt64(max(1, extraEdgesPerNode + 1)))
            for _ in 0..<fanout {
                let target = Int(random.next() % UInt64(index))
                let label = index % 11 == 0 ? "r\(index)" : nil
                builder.addEdge(from: ids[target], to: ids[index], label: label)
            }
        }

        return builder.finish(
            name: "synthetic/random-dag-\(count)-fan\(extraEdgesPerNode + 1)",
            source: "synthetic"
        )
    }

    public static func parallelChain(count: Int, multiplicity: Int) -> GraphSpec {
        var builder = GraphBuilder()
        var ids: [UInt64] = []
        ids.reserveCapacity(count)
        for _ in 0..<count {
            ids.append(builder.addNode())
        }
        for index in 0..<max(0, count - 1) {
            for copy in 0..<max(1, multiplicity) {
                builder.addEdge(
                    from: ids[index],
                    to: ids[index + 1],
                    label: copy == 0 ? "p\(index)" : nil
                )
            }
        }
        return builder.finish(
            name: "synthetic/parallel-chain-\(count)x\(multiplicity)",
            source: "synthetic"
        )
    }

    public static func selfLoops(count: Int) -> GraphSpec {
        var builder = GraphBuilder()
        var ids: [UInt64] = []
        ids.reserveCapacity(count)
        for _ in 0..<count {
            ids.append(builder.addNode())
        }
        for index in 0..<max(0, count - 1) {
            builder.addEdge(from: ids[index], to: ids[index + 1])
        }
        for index in stride(from: 0, to: count, by: 10) {
            builder.addEdge(from: ids[index], to: ids[index], label: "self\(index)")
        }
        return builder.finish(name: "synthetic/self-loops-\(count)", source: "synthetic")
    }

    public static func labelHeavy(count: Int) -> GraphSpec {
        var builder = GraphBuilder()
        var ids: [UInt64] = []
        ids.reserveCapacity(count)
        for _ in 0..<count {
            ids.append(builder.addNode(width: 64, height: 28))
        }
        for index in 0..<max(0, count - 1) {
            builder.addEdge(
                from: ids[index],
                to: ids[index + 1],
                label: "label \(index) with some text"
            )
        }
        return builder.finish(name: "synthetic/label-heavy-\(count)", source: "synthetic")
    }
}

public struct GraphBuilder {
    public private(set) var nodes: [FfiNode] = []
    public private(set) var edges: [FfiEdge] = []
    private var nextEdgeID: UInt64 = 0

    public init() {}

    @discardableResult
    public mutating func addNode(width: Float = 60, height: Float = 24) -> UInt64 {
        let id = UInt64(nodes.count)
        nodes.append(
            FfiNode(
                id: id,
                width: width,
                height: height,
                rankHint: nil,
                rankConstraint: .preferred
            )
        )
        return id
    }

    public mutating func addEdge(from: UInt64, to: UInt64, label: String? = nil) {
        let size = FixtureBuilder.edgeLabelSize(label)
        edges.append(
            FfiEdge(
                id: nextEdgeID,
                from: from,
                to: to,
                labelWidth: size?.width,
                labelHeight: size?.height
            )
        )
        nextEdgeID += 1
    }

    public func finish(name: String, source: String) -> GraphSpec {
        GraphSpec(name: name, source: source, nodes: nodes, edges: edges)
    }
}

/// Small, reproducible PRNG so synthetic results are identical across runs
/// and platforms without depending on `SystemRandomNumberGenerator`.
private struct SplitMix64 {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
