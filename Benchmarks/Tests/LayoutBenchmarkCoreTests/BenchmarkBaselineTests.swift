import Foundation
import XCTest
@testable import LayoutBenchmarkCore

final class BenchmarkBaselineTests: XCTestCase {
    private let configuration = BenchmarkBaseline.Configuration(
        algorithm: "brandes-kopf",
        routing: "bezier",
        direction: "top-to-bottom",
        corpusRoots: [],
        syntheticProfile: "quick"
    )

    func testComparisonPassesWithinThreshold() {
        let baseline = makeBaseline(
            graphs: [
                graph("a", median: 100_000_000),
                graph("b", median: 50_000_000)
            ],
            total: 150_000_000
        )
        let result = compare(
            baseline,
            graphs: [
                graph("a", median: 110_000_000),
                graph("b", median: 55_000_000)
            ],
            total: 165_000_000,
            threshold: 25
        )

        XCTAssertTrue(result.passed, "\(result.violations)")
        XCTAssertEqual(result.comparedGraphs, 2)
    }

    func testComparisonFlagsGraphAndAggregateRegression() {
        let baseline = makeBaseline(
            graphs: [graph("a", median: 100_000_000)],
            total: 100_000_000
        )
        let result = compare(
            baseline,
            graphs: [graph("a", median: 200_000_000)],
            total: 200_000_000,
            threshold: 25
        )

        XCTAssertFalse(result.passed)
        XCTAssertTrue(result.violations.contains { $0.kind == .graphRegression })
        XCTAssertTrue(result.violations.contains { $0.kind == .aggregateRegression })
    }

    func testMinimumDeltaSuppressesTinyNoise() {
        let baseline = makeBaseline(
            graphs: [graph("tiny", median: 100)],
            total: 100
        )

        let tolerated = compare(
            baseline,
            graphs: [graph("tiny", median: 500)],
            total: 500,
            threshold: 0,
            minimumDelta: 500
        )
        XCTAssertTrue(tolerated.passed, "\(tolerated.violations)")

        let rejected = compare(
            baseline,
            graphs: [graph("tiny", median: 700)],
            total: 700,
            threshold: 0,
            minimumDelta: 500
        )
        XCTAssertFalse(rejected.passed)
    }

    func testComparisonFlagsMissingUnexpectedAndShapeChanges() {
        let baseline = makeBaseline(
            graphs: [
                graph("kept", median: 1_000_000),
                graph("missing", median: 1_000_000),
                graph("changed", median: 1_000_000)
            ],
            total: 3_000_000
        )
        let result = compare(
            baseline,
            graphs: [
                graph("kept", median: 1_000_000),
                graph("changed", nodes: 11, median: 1_000_000),
                graph("extra", median: 1_000_000)
            ],
            total: 3_000_000,
            threshold: 25
        )

        let kinds = result.violations.map(\.kind)
        XCTAssertTrue(kinds.contains(.missingGraph))
        XCTAssertTrue(kinds.contains(.unexpectedGraph))
        XCTAssertTrue(kinds.contains(.graphShapeMismatch))
        XCTAssertEqual(result.comparedGraphs, 2)
    }

    func testConfigurationMismatchStopsComparison() {
        let baseline = makeBaseline(
            graphs: [graph("a", median: 1_000_000)],
            total: 1_000_000
        )
        let mismatched = BenchmarkBaseline.Configuration(
            algorithm: "median-relax",
            routing: "bezier",
            direction: "top-to-bottom",
            corpusRoots: [],
            syntheticProfile: "quick"
        )
        let result = BenchmarkGate.compare(
            baseline: baseline,
            currentConfiguration: mismatched,
            currentAggregate: baseline.aggregate,
            currentGraphs: baseline.graphs,
            thresholdPercent: 25
        )

        XCTAssertFalse(result.passed)
        XCTAssertEqual(result.comparedGraphs, 0)
        XCTAssertEqual(result.violations.map(\.kind), [.configurationMismatch])
    }

    func testLoadAndWriteRoundTrip() throws {
        let baseline = makeBaseline(
            graphs: [graph("a", median: 1_000_000)],
            total: 1_000_000
        )
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("baseline.json").path

        try baseline.write(to: path)
        XCTAssertEqual(try BenchmarkBaseline.load(from: path), baseline)
    }

    func testCheckedInQuickBaselineLoads() throws {
        let repositoryRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let baseline = try BenchmarkBaseline.load(
            from: repositoryRoot
                .appendingPathComponent("Benchmarks/Baselines/synthetic-quick.json")
                .path
        )

        XCTAssertEqual(baseline.configuration.syntheticProfile, "quick")
        XCTAssertEqual(baseline.aggregate.measuredGraphs, baseline.graphs.count)
        XCTAssertTrue(
            baseline.graphs.contains { $0.name == "synthetic/label-heavy-5000" },
            "baseline must exercise the BVH label-placement path"
        )
    }

    func testLoadRejectsUnsupportedSchemaAndDuplicates() throws {
        let baseline = makeBaseline(
            graphs: [graph("a", median: 1_000_000)],
            total: 1_000_000
        )
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("baseline.json").path

        let unsupported = BenchmarkBaseline(
            schemaVersion: 999,
            generatedAt: baseline.generatedAt,
            configuration: baseline.configuration,
            aggregate: baseline.aggregate,
            graphs: baseline.graphs
        )
        try unsupported.write(to: path)
        XCTAssertThrowsError(try BenchmarkBaseline.load(from: path))

        let duplicate = BenchmarkBaseline(
            generatedAt: baseline.generatedAt,
            configuration: baseline.configuration,
            aggregate: baseline.aggregate,
            graphs: [
                graph("a", median: 1_000_000),
                graph("a", median: 2_000_000)
            ]
        )
        try duplicate.write(to: path)
        XCTAssertThrowsError(try BenchmarkBaseline.load(from: path))
    }

    private func makeBaseline(
        graphs: [BenchmarkBaseline.Graph],
        total: UInt64
    ) -> BenchmarkBaseline {
        BenchmarkBaseline(
            generatedAt: "2026-01-01T00:00:00Z",
            configuration: configuration,
            aggregate: BenchmarkBaseline.Aggregate(
                measuredGraphs: graphs.count,
                totalEffectiveNs: total,
                medianNs: graphs.map(\.medianNs).max() ?? 0
            ),
            graphs: graphs
        )
    }

    private func compare(
        _ baseline: BenchmarkBaseline,
        graphs: [BenchmarkBaseline.Graph],
        total: UInt64,
        threshold: Double,
        minimumDelta: UInt64 = 0
    ) -> BenchmarkGate.Result {
        BenchmarkGate.compare(
            baseline: baseline,
            currentConfiguration: configuration,
            currentAggregate: BenchmarkBaseline.Aggregate(
                measuredGraphs: graphs.count,
                totalEffectiveNs: total,
                medianNs: graphs.map(\.medianNs).max() ?? 0
            ),
            currentGraphs: graphs,
            thresholdPercent: threshold,
            minimumRegressionNs: minimumDelta
        )
    }

    private func graph(
        _ name: String,
        nodes: Int = 10,
        median: UInt64
    ) -> BenchmarkBaseline.Graph {
        BenchmarkBaseline.Graph(
            name: name,
            nodes: nodes,
            edges: max(0, nodes - 1),
            medianNs: median,
            p95Ns: median
        )
    }
}
