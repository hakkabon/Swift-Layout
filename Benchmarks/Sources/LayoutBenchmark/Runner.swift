import Dispatch
import Foundation
import LayoutBenchmarkCore
import SwiftLayout

struct BenchmarkRunner {
    var options: CLIOptions

    mutating func run() throws -> Int32 {
        let start = nowNs()

        var effective = options
        if effective.corpusRoots.isEmpty && !effective.includeSynthetic {
            // Works from the repository root and from the Benchmarks package
            // directory (`swift run` keeps the caller's cwd either way).
            let candidates = [
                ".dot-corpus/graphviz/tests/graphs",
                "../.dot-corpus/graphviz/tests/graphs"
            ]
            let graphsRoot = candidates.first { candidate in
                var isDirectory: ObjCBool = false
                return FileManager.default.fileExists(
                    atPath: candidate,
                    isDirectory: &isDirectory
                ) && isDirectory.boolValue
            }

            if let graphsRoot {
                // The curated default is the `tests/graphs` collection plus
                // the two heavy real-world cases. The rest of `tests/` is a
                // regression/fuzz tree, where the 1864 DOT-dump stress case
                // still takes about a minute and a half; pass
                // `--corpus .dot-corpus/graphviz/tests` for it.
                let testsRoot = (graphsRoot as NSString).deletingLastPathComponent
                let heavy = ["2475_1.dot", "2475_2.dot"]
                    .map { (testsRoot as NSString).appendingPathComponent($0) }
                    .filter { FileManager.default.fileExists(atPath: $0) }
                effective.corpusRoots = [graphsRoot] + heavy
                stderr(
                    "Using default corpus: \(graphsRoot) + \(heavy.count) heavy graph(s)\n"
                )
            } else {
                effective.includeSynthetic = true
                effective.syntheticProfile = .quick
                stderr(
                    "No corpus found at \(candidates[0]); using the quick synthetic profile.\n"
                )
            }
        }
        options = effective

        var corpus = try CorpusLoader.load(options: effective)

        if effective.includeSynthetic {
            for graph in SyntheticGraphs.all(profile: effective.syntheticProfile) {
                if let minNodes = effective.minNodes, graph.nodeCount < minNodes {
                    corpus.filtered += 1
                    continue
                }
                if let maxNodes = effective.maxNodes, graph.nodeCount > maxNodes {
                    corpus.filtered += 1
                    continue
                }
                corpus.graphs.append(graph)
            }
        }

        guard !corpus.graphs.isEmpty else {
            print("No graphs matched the requested corpus/filters.")
            return 0
        }

        if effective.parseOnly {
            // Parse-only reports still list each loaded graph (without timing)
            // so users can pick filters before running the expensive part.
            let summaries = corpus.graphs.map { graph in
                GraphMeasurement(
                    name: graph.name,
                    source: graph.source,
                    nodes: graph.nodeCount,
                    edges: graph.edgeCount,
                    selfLoops: graph.selfLoopCount,
                    labeledEdges: graph.labeledEdgeCount,
                    runsNs: [],
                    medianNs: 0,
                    p95Ns: 0,
                    maxNs: 0,
                    status: .ok,
                    error: nil,
                    verificationIssues: []
                )
            }
            let report = Report.makeReport(
                options: effective,
                corpus: corpus,
                measurements: summaries,
                wallClockNs: nowNs() - start
            )
            Report.printReport(report, options: effective, parseOnly: true)
            if let path = effective.jsonPath {
                try Report.writeJSON(report, to: path)
                print("Wrote \(path)")
            }
            if effective.failOnInvalid && corpus.skipped > 0 {
                return 4
            }
            return 0
        }

        if effective.verbose {
            let sourceLabel = effective.includeSynthetic ? "corpus + synthetic" : "corpus"
            stderr("Loaded \(corpus.loaded) graphs (\(sourceLabel)).\n")
        }

        var measurements: [GraphMeasurement] = []
        measurements.reserveCapacity(corpus.graphs.count)

        for (index, graph) in corpus.graphs.enumerated() {
            let measurement = measure(graph)
            measurements.append(measurement)

            if effective.verbose {
                stderr(
                    "[\(index + 1)/\(corpus.graphs.count)] \(graph.name) " +
                    "(\(graph.nodeCount)n/\(graph.edgeCount)e): " +
                    "\(measurement.runsNs.isEmpty ? "failed" : formatDuration(measurement.medianNs)) " +
                    "\(measurement.status.rawValue)\n"
                )
                for issue in measurement.verificationIssues {
                    stderr("    - \(issue)\n")
                }
            } else if (index + 1) % 25 == 0 || index + 1 == corpus.graphs.count {
                stderr("[\(index + 1)/\(corpus.graphs.count)] graphs measured\n")
            }
        }

        let report = Report.makeReport(
            options: effective,
            corpus: corpus,
            measurements: measurements,
            wallClockNs: nowNs() - start
        )
        Report.printReport(report, options: effective, parseOnly: false)

        if let path = effective.jsonPath {
            try Report.writeJSON(report, to: path)
            print("")
            print("Wrote \(path)")
        }

        if report.verificationFailureGraphs > 0 {
            return 3
        }

        if let path = effective.writeBaselinePath {
            guard report.aggregate.failedGraphs == 0 else {
                stderr(
                    "error: refusing to write a baseline with " +
                    "\(report.aggregate.failedGraphs) layout failure(s)\n"
                )
                return 3
            }
            let baseline = BenchmarkBaseline(report: report)
            try baseline.write(to: path)
            print("")
            print("Wrote benchmark baseline \(path)")
        }

        if let path = effective.baselinePath {
            let baseline = try BenchmarkBaseline.load(from: path)
            let current = BenchmarkBaseline(report: report)
            let result = BenchmarkGate.compare(
                baseline: baseline,
                currentConfiguration: current.configuration,
                currentAggregate: current.aggregate,
                currentGraphs: current.graphs,
                thresholdPercent: effective.thresholdPercent
            )
            printBaselineGate(result, baselinePath: path)
            if !result.passed {
                return 5
            }
        }

        if effective.failOnInvalid && corpus.skipped > 0 {
            return 4
        }
        return 0
    }

    private func measure(_ graph: GraphSpec) -> GraphMeasurement {
        let config = options.config
        var runs: [UInt64] = []
        runs.reserveCapacity(options.iterations)
        var lastResult: FfiLayoutResult?
        var errorDescription: String?

        do {
            for _ in 0..<options.warmup {
                _ = try layout(nodes: graph.nodes, edges: graph.edges, config: config)
            }
            for _ in 0..<options.iterations {
                let start = nowNs()
                let result = try layout(nodes: graph.nodes, edges: graph.edges, config: config)
                let elapsed = nowNs() - start
                lastResult = result
                runs.append(elapsed)
            }
        } catch {
            errorDescription = describe(error)
            lastResult = nil
        }

        var issues: [String] = []
        if options.verify, let lastResult {
            issues = Verification.verify(graph: graph, result: lastResult)
        }

        let status: MeasurementStatus
        if errorDescription != nil {
            status = .layoutError
        } else if !issues.isEmpty {
            status = .verifyFailed
        } else {
            status = .ok
        }

        return GraphMeasurement(
            name: graph.name,
            source: graph.source,
            nodes: graph.nodeCount,
            edges: graph.edgeCount,
            selfLoops: graph.selfLoopCount,
            labeledEdges: graph.labeledEdgeCount,
            runsNs: runs,
            medianNs: Statistics.median(runs),
            p95Ns: Statistics.percentile(runs, 0.95),
            maxNs: runs.max() ?? 0,
            status: status,
            error: errorDescription,
            verificationIssues: issues
        )
    }

    private func describe(_ error: Error) -> String {
        if let engineError = error as? FfiLayoutError {
            switch engineError {
            case .InvalidGraph(let message):
                return "InvalidGraph: \(message)"
            case .Internal(let message):
                return "Internal: \(message)"
            @unknown default:
                return String(describing: engineError)
            }
        }
        return String(describing: error)
    }
}

func nowNs() -> UInt64 {
    DispatchTime.now().uptimeNanoseconds
}

func stderr(_ message: String) {
    FileHandle.standardError.write(Data(message.utf8))
}
