import Foundation
import LayoutBenchmarkCore
import SwiftLayout
#if canImport(Darwin)
import Darwin
#endif

enum MeasurementStatus: String, Codable {
    case ok
    case verifyFailed = "verify-failed"
    case layoutError = "layout-error"
}

struct RunConfiguration: Codable {
    let iterations: Int
    let warmup: Int
    let algorithm: String
    let routing: String
    let direction: String
    let hGap: Float
    let vGap: Float
    let relaxPasses: UInt32
    let sweeps: UInt32
    let corpusRoots: [String]
    let syntheticProfile: String?
}

struct SkippedFile: Codable {
    let name: String
    let reason: String
}

struct CorpusSummary: Codable {
    let discovered: Int
    let excluded: Int
    let attempted: Int
    let skipped: Int
    let filtered: Int
    let loaded: Int
    let nodes: Int
    let edges: Int
    let selfLoops: Int
    let labeledEdges: Int
    let skippedSamples: [SkippedFile]
}

struct GraphMeasurement: Codable {
    let name: String
    let source: String
    let nodes: Int
    let edges: Int
    let selfLoops: Int
    let labeledEdges: Int
    let runsNs: [UInt64]
    let medianNs: UInt64
    let p95Ns: UInt64
    let maxNs: UInt64
    let status: MeasurementStatus
    let error: String?
    let verificationIssues: [String]
}

struct SizeBucket: Codable {
    let label: String
    let graphs: Int
    let nodes: Int
    let edges: Int
    let totalNs: UInt64
    let medianNs: UInt64
}

struct Aggregate: Codable {
    let wallClockNs: UInt64
    let measuredGraphs: Int
    let failedGraphs: Int
    let totalEffectiveNs: UInt64
    let medianNs: UInt64
    let p95Ns: UInt64
    let p99Ns: UInt64
    let maxNs: UInt64
    let graphsPerSecond: Double
    let nodesPerSecond: Double
    let edgesPerSecond: Double
    let peakRSSBytes: UInt64?
}

struct BenchmarkReport: Codable {
    let generatedAt: String
    let configuration: RunConfiguration
    let corpus: CorpusSummary
    let aggregate: Aggregate
    let buckets: [SizeBucket]
    let graphs: [GraphMeasurement]
    let verificationFailureGraphs: Int
}

enum Report {
    static func makeReport(
        options: CLIOptions,
        corpus: CorpusLoadResult,
        measurements: [GraphMeasurement],
        wallClockNs: UInt64
    ) -> BenchmarkReport {
        let measured = measurements.filter { !$0.runsNs.isEmpty }
        let medians = measured.map(\.medianNs)
        let totalEffectiveNs = Statistics.sum(medians)
        let seconds = Double(totalEffectiveNs) / 1_000_000_000
        let graphCount = measured.count
        let nodeCount = measured.reduce(0) { $0 + $1.nodes }
        let edgeCount = measured.reduce(0) { $0 + $1.edges }

        let aggregate = Aggregate(
            wallClockNs: wallClockNs,
            measuredGraphs: graphCount,
            failedGraphs: measurements.filter { $0.status == .layoutError }.count,
            totalEffectiveNs: totalEffectiveNs,
            medianNs: Statistics.median(medians),
            p95Ns: Statistics.percentile(medians, 0.95),
            p99Ns: Statistics.percentile(medians, 0.99),
            maxNs: medians.max() ?? 0,
            graphsPerSecond: seconds > 0 ? Double(graphCount) / seconds : 0,
            nodesPerSecond: seconds > 0 ? Double(nodeCount) / seconds : 0,
            edgesPerSecond: seconds > 0 ? Double(edgeCount) / seconds : 0,
            peakRSSBytes: peakResidentBytes()
        )

        let configuration = RunConfiguration(
            iterations: options.iterations,
            warmup: options.warmup,
            algorithm: algorithmName(options.algorithm),
            routing: routingName(options.routing),
            direction: directionName(options.direction),
            hGap: options.hGap,
            vGap: options.vGap,
            relaxPasses: options.relaxPasses,
            sweeps: options.sweeps,
            corpusRoots: options.corpusRoots,
            syntheticProfile: options.includeSynthetic ? options.syntheticProfile.rawValue : nil
        )

        let summary = CorpusSummary(
            discovered: corpus.discovered,
            excluded: corpus.excluded,
            attempted: corpus.attempted,
            skipped: corpus.skipped,
            filtered: corpus.filtered,
            loaded: corpus.loaded,
            nodes: corpus.totalNodes,
            edges: corpus.totalEdges,
            selfLoops: corpus.totalSelfLoops,
            labeledEdges: corpus.totalLabeledEdges,
            skippedSamples: corpus.skipSamples.map { SkippedFile(name: $0.name, reason: $0.reason) }
        )

        return BenchmarkReport(
            generatedAt: ISO8601DateFormatter().string(from: Date()),
            configuration: configuration,
            corpus: summary,
            aggregate: aggregate,
            buckets: makeBuckets(measured),
            graphs: measurements,
            verificationFailureGraphs: measurements.filter { !$0.verificationIssues.isEmpty }.count
        )
    }

    static func writeJSON(_ report: BenchmarkReport, to path: String) throws {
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
        try encoder.encode(report).write(to: url, options: .atomic)
    }

    static func printReport(
        _ report: BenchmarkReport,
        options: CLIOptions,
        parseOnly: Bool
    ) {
        let configuration = report.configuration
        print("SwiftLayout DOT benchmark")
        print("  generated: \(report.generatedAt)")
        print(
            "  engine: \(configuration.algorithm), routing=\(configuration.routing), " +
            "direction=\(configuration.direction)"
        )
        print(
            "  gaps: h=\(formatNumber(configuration.hGap)), v=\(formatNumber(configuration.vGap)); " +
            "relax=\(configuration.relaxPasses), sweeps=\(configuration.sweeps)"
        )
        if !parseOnly {
            print(
                "  iterations: \(configuration.iterations) (+\(configuration.warmup) warmup)"
            )
        }

        let corpus = report.corpus
        print("")
        print("Corpus")
        print(
            "  discovered: \(formatCount(corpus.discovered))  " +
            "attempted: \(formatCount(corpus.attempted))  " +
            "loaded: \(formatCount(corpus.loaded))  " +
            "skipped: \(formatCount(corpus.skipped))  " +
            "filtered: \(formatCount(corpus.filtered))  " +
            "excluded: \(formatCount(corpus.excluded))"
        )
        print(
            "  graphs: \(formatCount(corpus.loaded))  nodes: \(formatCount(corpus.nodes))  " +
            "edges: \(formatCount(corpus.edges))  self-loops: \(formatCount(corpus.selfLoops))  " +
            "labeled edges: \(formatCount(corpus.labeledEdges))"
        )
        if !corpus.skippedSamples.isEmpty {
            print("  skipped files:")
            for skipped in corpus.skippedSamples.prefix(8) {
                print("    \(skipped.name): \(skipped.reason)")
            }
            if corpus.skippedSamples.count > 8 {
                print("    … \(corpus.skippedSamples.count - 8) more (see --json report)")
            }
        }

        if parseOnly {
            if options.top > 0 {
                let largest = report.graphs
                    .sorted { $0.nodes > $1.nodes }
                    .prefix(options.top)
                if !largest.isEmpty {
                    print("")
                    print("Largest corpus graphs")
                    let nameWidth = min(60, max(24, largest.map(\.name.count).max() ?? 24))
                    print(
                        "  \(pad("graph", nameWidth))  " +
                        "\(padLeft("nodes", 8))  \(padLeft("edges", 8))  " +
                        "\(padLeft("self-loops", 10))  \(padLeft("labels", 8))"
                    )
                    for graph in largest {
                        print(
                            "  \(pad(truncate(graph.name, nameWidth), nameWidth))  " +
                            "\(padLeft(formatCount(graph.nodes), 8))  " +
                            "\(padLeft(formatCount(graph.edges), 8))  " +
                            "\(padLeft(formatCount(graph.selfLoops), 10))  " +
                            "\(padLeft(formatCount(graph.labeledEdges), 8))"
                        )
                    }
                }
            }
            print("")
            print("Layout skipped (--parse-only).")
            return
        }

        let aggregate = report.aggregate
        print("")
        print("Timing (per-graph median; effective, one layout per graph)")
        if aggregate.measuredGraphs == 0 {
            print("  no successful layouts")
        } else {
            print(
                "  total: \(formatDuration(aggregate.totalEffectiveNs))  " +
                "median: \(formatDuration(aggregate.medianNs))  " +
                "p95: \(formatDuration(aggregate.p95Ns))  " +
                "p99: \(formatDuration(aggregate.p99Ns))  " +
                "max: \(formatDuration(aggregate.maxNs))"
            )
            print(
                "  throughput: \(formatRate(aggregate.graphsPerSecond)) graphs/s, " +
                "\(formatRate(aggregate.nodesPerSecond)) nodes/s, " +
                "\(formatRate(aggregate.edgesPerSecond)) edges/s"
            )
            print(
                "  wall clock (including warmup/verification): " +
                formatDuration(aggregate.wallClockNs)
            )
            if let rss = aggregate.peakRSSBytes {
                print("  peak RSS: \(formatBytes(rss))")
            }
            if aggregate.failedGraphs > 0 {
                print("  layout failures: \(aggregate.failedGraphs)")
            }
        }

        if !report.buckets.isEmpty {
            print("")
            print("Size buckets")
            for bucket in report.buckets {
                let rate = bucket.totalNs > 0
                    ? Double(bucket.graphs) / (Double(bucket.totalNs) / 1_000_000_000)
                    : 0
                print(
                    "  \(pad(bucket.label, 16)) " +
                    "graphs: \(padLeft(formatCount(bucket.graphs), 5))  " +
                    "nodes: \(padLeft(formatCount(bucket.nodes), 8))  " +
                    "edges: \(padLeft(formatCount(bucket.edges), 8))  " +
                    "median: \(padLeft(formatDuration(bucket.medianNs), 9))  " +
                    "throughput: \(formatRate(rate)) graphs/s"
                )
            }
        }

        let successful = report.graphs
            .filter { !$0.runsNs.isEmpty }
            .sorted { $0.medianNs > $1.medianNs }

        if !successful.isEmpty {
            let displayed = options.verbose ? successful : Array(successful.prefix(options.top))
            if !displayed.isEmpty {
                print("")
                print(options.verbose ? "All graphs (slowest first)" : "Slowest \(displayed.count) graphs")
                let nameWidth = min(
                    56,
                    max(24, displayed.map(\.name.count).max() ?? 24)
                )
                print(
                    "  \(pad("graph", nameWidth))  " +
                    "\(padLeft("nodes", 7))  \(padLeft("edges", 7))  " +
                    "\(padLeft("median", 10))  \(padLeft("p95", 10))  \(padLeft("max", 10))  status"
                )
                for graph in displayed {
                    print(
                        "  \(pad(truncate(graph.name, nameWidth), nameWidth))  " +
                        "\(padLeft(formatCount(graph.nodes), 7))  " +
                        "\(padLeft(formatCount(graph.edges), 7))  " +
                        "\(padLeft(formatDuration(graph.medianNs), 10))  " +
                        "\(padLeft(formatDuration(graph.p95Ns), 10))  " +
                        "\(padLeft(formatDuration(graph.maxNs), 10))  " +
                        graph.status.rawValue
                    )
                }
            }
        }

        let failed = report.graphs.filter { $0.status == .layoutError }
        if !failed.isEmpty {
            print("")
            print("Layout errors")
            for graph in failed.prefix(options.verbose ? failed.count : 5) {
                print("  \(graph.name): \(graph.error ?? "unknown error")")
            }
        }

        if report.verificationFailureGraphs > 0 {
            print("")
            print("Verification")
            print(
                "  \(report.verificationFailureGraphs) graph(s) failed invariants"
            )
            for graph in report.graphs where !graph.verificationIssues.isEmpty {
                print("  \(graph.name):")
                for issue in graph.verificationIssues.prefix(options.verbose ? 50 : 3) {
                    print("    - \(issue)")
                }
                if graph.verificationIssues.count > (options.verbose ? 50 : 3) {
                    print("    … \(graph.verificationIssues.count - (options.verbose ? 50 : 3)) more")
                }
                if !options.verbose {
                    break
                }
            }
        } else if options.verify {
            print("")
            print("Verification: all \(formatCount(report.aggregate.measuredGraphs)) graphs passed")
        }
    }

    private static func makeBuckets(_ measurements: [GraphMeasurement]) -> [SizeBucket] {
        let definitions: [(String, Range<Int>)] = [
            ("0–99 nodes", 0..<100),
            ("100–999", 100..<1_000),
            ("1k–9,999", 1_000..<10_000),
            ("10k+", 10_000..<Int.max)
        ]

        return definitions.compactMap { label, range in
            let selected = measurements.filter { range.contains($0.nodes) }
            guard !selected.isEmpty else { return nil }
            let medians = selected.map(\.medianNs)
            return SizeBucket(
                label: label,
                graphs: selected.count,
                nodes: selected.reduce(0) { $0 + $1.nodes },
                edges: selected.reduce(0) { $0 + $1.edges },
                totalNs: Statistics.sum(medians),
                medianNs: Statistics.median(medians)
            )
        }
    }

    private static func peakResidentBytes() -> UInt64? {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return nil }
        // macOS reports bytes; Linux reports KiB. This harness is macOS-only.
        return UInt64(max(0, usage.ru_maxrss))
    }

    private static func algorithmName(_ algorithm: FfiAlgorithm) -> String {
        switch algorithm {
        case .medianRelax: return "median-relax"
        case .brandesKopf: return "brandes-kopf"
        @unknown default: return "unknown"
        }
    }

    private static func routingName(_ routing: FfiRoutingStyle) -> String {
        switch routing {
        case .straight: return "straight"
        case .orthogonal: return "orthogonal"
        case .bezier: return "bezier"
        @unknown default: return "unknown"
        }
    }

    private static func directionName(_ direction: FfiDirection) -> String {
        switch direction {
        case .topToBottom: return "top-to-bottom"
        case .leftToRight: return "left-to-right"
        @unknown default: return "unknown"
        }
    }
}

func formatDuration(_ nanoseconds: UInt64) -> String {
    if nanoseconds < 1_000 {
        return "\(nanoseconds)ns"
    }
    if nanoseconds < 1_000_000 {
        return String(format: "%.1fµs", Double(nanoseconds) / 1_000)
    }
    if nanoseconds < 1_000_000_000 {
        return String(format: "%.2fms", Double(nanoseconds) / 1_000_000)
    }
    return String(format: "%.2fs", Double(nanoseconds) / 1_000_000_000)
}

func formatBytes(_ bytes: UInt64) -> String {
    let units = ["B", "KiB", "MiB", "GiB"]
    var value = Double(bytes)
    var unit = 0
    while value >= 1024, unit < units.count - 1 {
        value /= 1024
        unit += 1
    }
    return String(format: "%.1f %@", value, units[unit])
}

func formatCount(_ value: Int) -> String {
    let formatter = NumberFormatter()
    formatter.numberStyle = .decimal
    formatter.locale = Locale(identifier: "en_US_POSIX")
    return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
}

func formatRate(_ value: Double) -> String {
    if value >= 100 {
        return String(format: "%.0f", value)
    }
    if value >= 10 {
        return String(format: "%.1f", value)
    }
    return String(format: "%.2f", value)
}

func formatNumber(_ value: Float) -> String {
    if value.rounded() == value {
        return String(format: "%.0f", value)
    }
    return String(format: "%.1f", value)
}

func pad(_ value: String, _ width: Int) -> String {
    guard value.count < width else { return String(value.prefix(width)) }
    return value + String(repeating: " ", count: width - value.count)
}

func padLeft(_ value: String, _ width: Int) -> String {
    guard value.count < width else { return String(value.prefix(width)) }
    return String(repeating: " ", count: width - value.count) + value
}

func truncate(_ value: String, _ width: Int) -> String {
    guard value.count > width else { return value }
    if width <= 1 { return String(value.prefix(width)) }
    return String(value.prefix(width - 1)) + "…"
}
