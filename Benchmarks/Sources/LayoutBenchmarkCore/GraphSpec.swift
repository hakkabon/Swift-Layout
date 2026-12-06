import Foundation
import SwiftLayout

/// A graph ready to be handed to the layout engine.
///
/// The benchmark core deliberately works with the raw FFI input shape
/// (`FfiNode`/`FfiEdge`) so timing measures the engine call itself, not the
/// coordinator's SwiftUI-facing bookkeeping.
public struct GraphSpec {
    public let name: String
    public let source: String
    public let nodes: [FfiNode]
    public let edges: [FfiEdge]

    public init(name: String, source: String, nodes: [FfiNode], edges: [FfiEdge]) {
        self.name = name
        self.source = source
        self.nodes = nodes
        self.edges = edges
    }

    public var nodeCount: Int { nodes.count }
    public var edgeCount: Int { edges.count }
    public var selfLoopCount: Int { edges.lazy.filter { $0.from == $0.to }.count }
    public var labeledEdgeCount: Int {
        edges.lazy.filter { $0.labelWidth != nil && $0.labelHeight != nil }.count
    }
    public var isSynthetic: Bool { source == "synthetic" }
}
