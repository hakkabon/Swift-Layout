import Foundation

/// A checked-in performance snapshot for a benchmark configuration.
///
/// Baselines intentionally store only the data the gate needs: the engine
/// configuration, aggregate timings, and one median/p95 per graph. Keeping the
/// format small makes reviewed baseline updates easy to read.
public struct BenchmarkBaseline: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1

    public enum BaselineError: Error, CustomStringConvertible {
        case unsupportedSchemaVersion(Int)
        case emptyGraphs
        case duplicateGraphName(String)

        public var description: String {
            switch self {
            case let .unsupportedSchemaVersion(version):
                return "unsupported benchmark baseline schema version \(version)"
            case .emptyGraphs:
                return "benchmark baseline contains no graphs"
            case let .duplicateGraphName(name):
                return "benchmark baseline contains duplicate graph '\(name)'"
            }
        }
    }

    public struct Configuration: Codable, Sendable, Equatable {
        public let algorithm: String
        public let routing: String
        public let direction: String
        public let corpusRoots: [String]
        public let syntheticProfile: String?

        public init(
            algorithm: String,
            routing: String,
            direction: String,
            corpusRoots: [String],
            syntheticProfile: String?
        ) {
            self.algorithm = algorithm
            self.routing = routing
            self.direction = direction
            self.corpusRoots = corpusRoots
            self.syntheticProfile = syntheticProfile
        }
    }

    public struct Graph: Codable, Sendable, Equatable {
        public let name: String
        public let nodes: Int
        public let edges: Int
        public let medianNs: UInt64
        public let p95Ns: UInt64

        public init(
            name: String,
            nodes: Int,
            edges: Int,
            medianNs: UInt64,
            p95Ns: UInt64
        ) {
            self.name = name
            self.nodes = nodes
            self.edges = edges
            self.medianNs = medianNs
            self.p95Ns = p95Ns
        }
    }

    public struct Aggregate: Codable, Sendable, Equatable {
        public let measuredGraphs: Int
        public let totalEffectiveNs: UInt64
        public let medianNs: UInt64

        public init(
            measuredGraphs: Int,
            totalEffectiveNs: UInt64,
            medianNs: UInt64
        ) {
            self.measuredGraphs = measuredGraphs
            self.totalEffectiveNs = totalEffectiveNs
            self.medianNs = medianNs
        }
    }

    public let schemaVersion: Int
    public let generatedAt: String
    public let configuration: Configuration
    public let aggregate: Aggregate
    public let graphs: [Graph]

    public init(
        schemaVersion: Int = BenchmarkBaseline.currentSchemaVersion,
        generatedAt: String,
        configuration: Configuration,
        aggregate: Aggregate,
        graphs: [Graph]
    ) {
        self.schemaVersion = schemaVersion
        self.generatedAt = generatedAt
        self.configuration = configuration
        self.aggregate = aggregate
        self.graphs = graphs
    }

    public static func load(from path: String) throws -> BenchmarkBaseline {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let baseline = try JSONDecoder().decode(BenchmarkBaseline.self, from: data)

        guard baseline.schemaVersion == currentSchemaVersion else {
            throw BaselineError.unsupportedSchemaVersion(baseline.schemaVersion)
        }
        guard !baseline.graphs.isEmpty else {
            throw BaselineError.emptyGraphs
        }

        var names = Set<String>()
        for graph in baseline.graphs where !names.insert(graph.name).inserted {
            throw BaselineError.duplicateGraphName(graph.name)
        }
        return baseline
    }

    public func write(to path: String) throws {
        let url = URL(fileURLWithPath: path)
        let directory = url.deletingLastPathComponent()
        if !directory.path.isEmpty {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}

/// Compares a benchmark run with a saved baseline and reports regressions.
public enum BenchmarkGate {
    public enum ViolationKind: String, Sendable, Equatable {
        case configurationMismatch = "configuration-mismatch"
        case missingGraph = "missing-graph"
        case unexpectedGraph = "unexpected-graph"
        case graphShapeMismatch = "graph-shape-mismatch"
        case graphRegression = "graph-regression"
        case aggregateRegression = "aggregate-regression"
    }

    public struct Violation: Sendable, Equatable {
        public let kind: ViolationKind
        public let name: String
        public let baselineNs: UInt64?
        public let currentNs: UInt64?
        public let detail: String

        public init(
            kind: ViolationKind,
            name: String,
            baselineNs: UInt64?,
            currentNs: UInt64?,
            detail: String
        ) {
            self.kind = kind
            self.name = name
            self.baselineNs = baselineNs
            self.currentNs = currentNs
            self.detail = detail
        }
    }

    public struct Result: Sendable, Equatable {
        public let violations: [Violation]
        public let comparedGraphs: Int
        public let thresholdPercent: Double
        public let minimumRegressionNs: UInt64

        public var passed: Bool { violations.isEmpty }
    }

    public static func compare(
        baseline: BenchmarkBaseline,
        currentConfiguration: BenchmarkBaseline.Configuration,
        currentAggregate: BenchmarkBaseline.Aggregate,
        currentGraphs: [BenchmarkBaseline.Graph],
        thresholdPercent: Double,
        minimumRegressionNs: UInt64 = 250_000
    ) -> Result {
        guard baseline.configuration == currentConfiguration else {
            let violation = Violation(
                kind: .configurationMismatch,
                name: "configuration",
                baselineNs: nil,
                currentNs: nil,
                detail: "engine/corpus configuration differs from the baseline"
            )
            return Result(
                violations: [violation],
                comparedGraphs: 0,
                thresholdPercent: thresholdPercent,
                minimumRegressionNs: minimumRegressionNs
            )
        }

        var violations: [Violation] = []
        var currentByName: [String: BenchmarkBaseline.Graph] = [:]
        var currentDuplicates = Set<String>()

        for graph in currentGraphs {
            if currentByName.updateValue(graph, forKey: graph.name) != nil {
                currentDuplicates.insert(graph.name)
            }
        }
        for name in currentDuplicates.sorted() {
            violations.append(
                Violation(
                    kind: .unexpectedGraph,
                    name: name,
                    baselineNs: nil,
                    currentNs: nil,
                    detail: "graph occurs more than once in the current run"
                )
            )
        }

        let baselineByName = Dictionary(
            uniqueKeysWithValues: baseline.graphs.map { ($0.name, $0) }
        )
        var compared = 0

        for base in baseline.graphs.sorted(by: { $0.name < $1.name }) {
            guard let current = currentByName[base.name] else {
                violations.append(
                    Violation(
                        kind: .missingGraph,
                        name: base.name,
                        baselineNs: base.medianNs,
                        currentNs: nil,
                        detail: "graph was not measured successfully"
                    )
                )
                continue
            }

            compared += 1

            guard current.nodes == base.nodes, current.edges == base.edges else {
                violations.append(
                    Violation(
                        kind: .graphShapeMismatch,
                        name: base.name,
                        baselineNs: base.medianNs,
                        currentNs: current.medianNs,
                        detail: "shape changed from \(base.nodes)n/\(base.edges)e " +
                            "to \(current.nodes)n/\(current.edges)e"
                    )
                )
                continue
            }

            if isRegression(
                baselineNs: base.medianNs,
                currentNs: current.medianNs,
                thresholdPercent: thresholdPercent,
                minimumRegressionNs: minimumRegressionNs
            ) {
                let change = formatPercent(
                    percentChange(base.medianNs, current.medianNs)
                )
                violations.append(
                    Violation(
                        kind: .graphRegression,
                        name: base.name,
                        baselineNs: base.medianNs,
                        currentNs: current.medianNs,
                        detail: "median \(formatNs(current.medianNs)) exceeds baseline " +
                            "\(formatNs(base.medianNs)) by \(change) " +
                            "(threshold \(formatPercent(thresholdPercent)))"
                    )
                )
            }
        }

        for current in currentGraphs.sorted(by: { $0.name < $1.name })
        where baselineByName[current.name] == nil {
            violations.append(
                Violation(
                    kind: .unexpectedGraph,
                    name: current.name,
                    baselineNs: nil,
                    currentNs: current.medianNs,
                    detail: "graph is not in the baseline; regenerate it to accept new coverage"
                )
            )
        }

        if isRegression(
            baselineNs: baseline.aggregate.totalEffectiveNs,
            currentNs: currentAggregate.totalEffectiveNs,
            thresholdPercent: thresholdPercent,
            minimumRegressionNs: minimumRegressionNs
        ) {
            let change = formatPercent(
                percentChange(
                    baseline.aggregate.totalEffectiveNs,
                    currentAggregate.totalEffectiveNs
                )
            )
            violations.append(
                Violation(
                    kind: .aggregateRegression,
                    name: "aggregate",
                    baselineNs: baseline.aggregate.totalEffectiveNs,
                    currentNs: currentAggregate.totalEffectiveNs,
                    detail: "total effective time \(formatNs(currentAggregate.totalEffectiveNs)) " +
                        "exceeds baseline \(formatNs(baseline.aggregate.totalEffectiveNs)) by " +
                        "\(change) (threshold \(formatPercent(thresholdPercent)))"
                )
            )
        }

        return Result(
            violations: violations,
            comparedGraphs: compared,
            thresholdPercent: thresholdPercent,
            minimumRegressionNs: minimumRegressionNs
        )
    }

    private static func isRegression(
        baselineNs: UInt64,
        currentNs: UInt64,
        thresholdPercent: Double,
        minimumRegressionNs: UInt64
    ) -> Bool {
        guard baselineNs > 0 else {
            return currentNs > minimumRegressionNs
        }
        let percentAllowance = Double(baselineNs) * thresholdPercent / 100.0
        let allowance = max(percentAllowance, Double(minimumRegressionNs))
        return Double(currentNs) > Double(baselineNs) + allowance
    }

    private static func percentChange(_ baselineNs: UInt64, _ currentNs: UInt64) -> Double {
        guard baselineNs > 0 else { return currentNs == 0 ? 0 : .infinity }
        return (Double(currentNs) - Double(baselineNs)) / Double(baselineNs) * 100.0
    }

    private static func formatPercent(_ value: Double) -> String {
        guard value.isFinite else { return "∞%" }
        return String(format: "%.1f%%", value)
    }

    private static func formatNs(_ value: UInt64) -> String {
        if value < 1_000 {
            return "\(value)ns"
        }
        if value < 1_000_000 {
            return String(format: "%.1fµs", Double(value) / 1_000)
        }
        if value < 1_000_000_000 {
            return String(format: "%.2fms", Double(value) / 1_000_000)
        }
        return String(format: "%.2fs", Double(value) / 1_000_000_000)
    }
}
