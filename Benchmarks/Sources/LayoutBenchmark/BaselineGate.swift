import Foundation
import LayoutBenchmarkCore

extension BenchmarkBaseline {
    init(report: BenchmarkReport) {
        let successful = report.graphs.filter {
            $0.status == .ok && !$0.runsNs.isEmpty
        }
        self.init(
            generatedAt: report.generatedAt,
            configuration: Configuration(
                algorithm: report.configuration.algorithm,
                routing: report.configuration.routing,
                direction: report.configuration.direction,
                corpusRoots: report.configuration.corpusRoots,
                syntheticProfile: report.configuration.syntheticProfile
            ),
            aggregate: Aggregate(
                measuredGraphs: report.aggregate.measuredGraphs,
                totalEffectiveNs: report.aggregate.totalEffectiveNs,
                medianNs: report.aggregate.medianNs
            ),
            graphs: successful.map { graph in
                Graph(
                    name: graph.name,
                    nodes: graph.nodes,
                    edges: graph.edges,
                    medianNs: graph.medianNs,
                    p95Ns: graph.p95Ns
                )
            }
        )
    }
}

func printBaselineGate(
    _ result: BenchmarkGate.Result,
    baselinePath: String
) {
    print("")
    print("Baseline gate")
    print("  baseline: \(baselinePath)")
    print(
        "  threshold: \(String(format: "%.1f%%", result.thresholdPercent)) " +
        "(minimum delta \(formatDuration(result.minimumRegressionNs)))"
    )
    print("  compared: \(formatCount(result.comparedGraphs)) graphs")

    guard !result.passed else {
        print("  passed")
        return
    }

    print("  \(formatCount(result.violations.count)) violation(s)")
    for violation in result.violations {
        print("    [\(violation.kind.rawValue)] \(violation.name): \(violation.detail)")
    }
}
