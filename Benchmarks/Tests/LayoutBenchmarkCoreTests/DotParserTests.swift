import XCTest
@testable import LayoutBenchmarkCore

final class DotParserTests: XCTestCase {
    func testParsesBasicDigraphDefaultsSubgraphsAndChains() throws {
        let text = """
        // leading comment
        digraph G {
            rankdir=BT;
            node [shape=box, width=1.0, height=0.5];
            a [label="Alpha"];
            "b node" [label=<B <I>node</I>>];
            a -> "b node" [label="edge one"];
            a -> c -> d;
            subgraph cluster_x {
                d -> e;
            }
        }
        """

        let graph = try DotParser.parse(text)

        XCTAssertTrue(graph.directed)
        XCTAssertFalse(graph.strict)
        XCTAssertEqual(graph.name, "G")
        XCTAssertEqual(graph.nodes.map(\.name), ["a", "b node", "c", "d", "e"])
        XCTAssertEqual(graph.nodes[0].label, "Alpha")
        XCTAssertEqual(graph.nodes[0].widthInches, 1.0)
        XCTAssertEqual(graph.nodes[0].heightInches, 0.5)
        XCTAssertEqual(graph.nodes[1].label, "node")
        XCTAssertEqual(graph.edges.count, 4)
        XCTAssertEqual(graph.edges[0].from, "a")
        XCTAssertEqual(graph.edges[0].to, "b node")
        XCTAssertEqual(graph.edges[0].label, "edge one")
        XCTAssertEqual(graph.edges[3].from, "d")
        XCTAssertEqual(graph.edges[3].to, "e")
    }

    func testStrictGraphMergesDuplicateDirectedEdges() throws {
        let graph = try DotParser.parse(
            """
            strict digraph {
                a -> b;
                a -> b;
                b -> a;
                a -> b [label="last"];
            }
            """
        )

        XCTAssertTrue(graph.strict)
        XCTAssertEqual(graph.edges.count, 2)
        XCTAssertEqual(graph.edges[0].from, "a")
        XCTAssertEqual(graph.edges[0].to, "b")
        XCTAssertEqual(graph.edges[0].label, "last")
        XCTAssertEqual(graph.edges[1].from, "b")
        XCTAssertEqual(graph.edges[1].to, "a")
    }

    func testPortsAndQuotedEscapes() throws {
        let graph = try DotParser.parse(
            #"""
            digraph {
                "a node":out -> "b node":in:ne -> c;
                a -> b [label="line one\nline two \"quoted\""];
            }
            """#
        )

        XCTAssertEqual(graph.edges.count, 3)
        XCTAssertEqual(graph.edges[0].from, "a node")
        XCTAssertEqual(graph.edges[0].to, "b node")
        XCTAssertEqual(graph.edges[1].from, "b node")
        XCTAssertEqual(graph.edges[1].to, "c")
        XCTAssertEqual(graph.edges[2].label, "line one line two \"quoted\"")
    }

    func testHTMLAttributeAndEntityDecoding() throws {
        let graph = try DotParser.parse(
            #"""
            digraph {
                a [label=<<B>Fish &amp; Chips</B>>];
            }
            """#
        )

        XCTAssertEqual(graph.nodes.first?.label, "Fish & Chips")
    }

    func testSubgraphEdgeEndpointsExpandToMembers() throws {
        let graph = try DotParser.parse(
            """
            digraph {
                a -> { b -> c };
                { d e } -> f;
                subgraph cluster_x { g; h; }
                a -> subgraph cluster_x;
            }
            """
        )

        let pairs = graph.edges.map { "\($0.from)->\($0.to)" }
        XCTAssertEqual(
            pairs,
            [
                "b->c",
                "a->b", "a->c",
                "d->f", "e->f",
                "a->g", "a->h"
            ]
        )
    }

    func testMalformedInputThrows() {
        XCTAssertThrowsError(try DotParser.parse("digraph { a -> }"))
        XCTAssertThrowsError(try DotParser.parse("a -> b"))
        XCTAssertThrowsError(try DotParser.parse("digraph { a [label=\"unterminated] }"))
    }

    func testFixtureBuilderAssignsDenseStableIDsAndSizes() throws {
        let graph = try DotParser.parse(
            """
            digraph {
                node [width=1, height=0.5];
                a -> b [label="x"];
                b -> c;
            }
            """
        )

        let fixture = FixtureBuilder.build(from: graph, name: "test", source: "corpus")

        XCTAssertEqual(fixture.nodes.count, 3)
        XCTAssertEqual(fixture.edges.count, 2)
        XCTAssertEqual(fixture.nodes.map(\.id), [0, 1, 2])
        XCTAssertEqual(fixture.edges.map(\.id), [0, 1])
        XCTAssertEqual(fixture.nodes[0].width, 72, accuracy: 0.001)
        XCTAssertEqual(fixture.nodes[0].height, 36, accuracy: 0.001)
        XCTAssertNotNil(fixture.edges[0].labelWidth)
        XCTAssertNotNil(fixture.edges[0].labelHeight)
        XCTAssertNil(fixture.edges[1].labelWidth)
    }

    func testGraphvizJSONFixtureBuilder() throws {
        let json = """
        {
          "name": "tiny",
          "objects": [
            {"_gvid": 0, "name": "a", "label": "\\\\N", "width": "0.75", "height": "0.5"},
            {"_gvid": 1, "name": "b", "label": "B", "width": "1.0", "height": "0.5"}
          ],
          "edges": [
            {"_gvid": 0, "tail": 0, "head": 1, "label": "e"}
          ]
        }
        """

        let fixture = try FixtureBuilder.build(
            fromJSON: Data(json.utf8),
            name: "json-test",
            source: "corpus"
        )

        XCTAssertEqual(fixture.nodes.count, 2)
        XCTAssertEqual(fixture.edges.count, 1)
        XCTAssertEqual(fixture.nodes[0].width, 54, accuracy: 0.001)
        XCTAssertEqual(fixture.nodes[1].width, 72, accuracy: 0.001)
        XCTAssertEqual(fixture.edges[0].from, 0)
        XCTAssertEqual(fixture.edges[0].to, 1)
        XCTAssertNotNil(fixture.edges[0].labelWidth)
    }

    func testLabelResolutionAndHTMLStripping() {
        XCTAssertEqual(DotText.resolveLabel(nil, fallback: "a"), "a")
        XCTAssertEqual(DotText.resolveLabel("", fallback: "a"), "a")
        XCTAssertEqual(DotText.resolveLabel("\\N", fallback: "a"), "a")
        XCTAssertEqual(DotText.resolveLabel("one\\ntwo", fallback: "a"), "one two")
        XCTAssertEqual(DotText.stripHTML("<B>hello</B>"), "hello")
    }
}
