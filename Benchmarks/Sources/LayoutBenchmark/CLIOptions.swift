import Foundation
import LayoutBenchmarkCore
import SwiftLayout

enum CLIError: Error, CustomStringConvertible {
    case message(String)

    var description: String {
        switch self {
        case .message(let message): return message
        }
    }
}

struct CLIOptions {
    var corpusRoots: [String] = []
    var includeSynthetic = false
    var syntheticProfile: SyntheticProfile = .standard
    var iterations = 3
    var warmup = 1
    var limit: Int?
    var minNodes: Int?
    var maxNodes: Int?
    var algorithm: FfiAlgorithm = .brandesKopf
    var routing: FfiRoutingStyle = .bezier
    var direction: FfiDirection = .topToBottom
    var hGap: Float = 24
    var vGap: Float = 48
    var relaxPasses: UInt32 = 4
    var sweeps: UInt32 = 4
    var jsonPath: String?
    var baselinePath: String?
    var writeBaselinePath: String?
    var thresholdPercent: Double = 25
    var verify = true
    var parseOnly = false
    var failOnInvalid = false
    var verbose = false
    var top = 15
    var excludes: [String] = []
    var help = false

    var config: FfiConfig {
        FfiConfig(
            hGap: hGap,
            vGap: vGap,
            relaxPasses: relaxPasses,
            sweeps: sweeps,
            algorithm: algorithm,
            routing: routing,
            direction: direction
        )
    }

    static func parse(_ arguments: [String]) throws -> CLIOptions {
        var options = CLIOptions()
        var index = 1

        while index < arguments.count {
            var argument = arguments[index]
            var inlineValue: String?

            if argument.hasPrefix("--"), let equals = argument.firstIndex(of: "=") {
                inlineValue = String(argument[argument.index(after: equals)...])
                argument = String(argument[..<equals])
            }

            func value(_ name: String) throws -> String {
                if let inlineValue { return inlineValue }
                index += 1
                guard index < arguments.count else {
                    throw CLIError.message("\(name) requires a value")
                }
                return arguments[index]
            }

            func intValue(_ name: String) throws -> Int {
                let raw = try value(name)
                guard let parsed = Int(raw) else {
                    throw CLIError.message("\(name) expects an integer, got '\(raw)'")
                }
                return parsed
            }

            func floatValue(_ name: String) throws -> Float {
                let raw = try value(name)
                guard let parsed = Float(raw), parsed.isFinite else {
                    throw CLIError.message("\(name) expects a finite number, got '\(raw)'")
                }
                return parsed
            }

            func doubleValue(_ name: String) throws -> Double {
                let raw = try value(name)
                guard let parsed = Double(raw), parsed.isFinite else {
                    throw CLIError.message("\(name) expects a finite number, got '\(raw)'")
                }
                return parsed
            }

            func uint32Value(_ name: String) throws -> UInt32 {
                let parsed = try intValue(name)
                guard parsed >= 0, let value = UInt32(exactly: parsed) else {
                    throw CLIError.message("\(name) expects a non-negative 32-bit integer")
                }
                return value
            }

            func rejectInlineValue(_ name: String) throws {
                if inlineValue != nil {
                    throw CLIError.message("\(name) does not take a value")
                }
            }

            switch argument {
            case "-h", "--help":
                try rejectInlineValue(argument)
                options.help = true

            case "--corpus":
                options.corpusRoots.append(try value(argument))

            case "--synthetic":
                try rejectInlineValue(argument)
                options.includeSynthetic = true

            case "--synthetic-profile":
                let raw = try value(argument)
                guard let profile = SyntheticProfile.parse(raw) else {
                    throw CLIError.message(
                        "--synthetic-profile expects quick, standard, or large; got '\(raw)'"
                    )
                }
                options.includeSynthetic = true
                options.syntheticProfile = profile

            case "--iterations":
                options.iterations = try intValue(argument)

            case "--warmup":
                options.warmup = try intValue(argument)

            case "--limit":
                options.limit = try intValue(argument)

            case "--min-nodes":
                options.minNodes = try intValue(argument)

            case "--max-nodes":
                options.maxNodes = try intValue(argument)

            case "--algorithm":
                options.algorithm = try parseAlgorithm(try value(argument))

            case "--routing":
                options.routing = try parseRouting(try value(argument))

            case "--direction":
                options.direction = try parseDirection(try value(argument))

            case "--h-gap":
                options.hGap = try floatValue(argument)

            case "--v-gap":
                options.vGap = try floatValue(argument)

            case "--relax-passes":
                options.relaxPasses = try uint32Value(argument)

            case "--sweeps":
                options.sweeps = try uint32Value(argument)

            case "--json":
                options.jsonPath = try value(argument)

            case "--baseline":
                options.baselinePath = try value(argument)

            case "--write-baseline":
                options.writeBaselinePath = try value(argument)

            case "--threshold":
                options.thresholdPercent = try doubleValue(argument)

            case "--verify":
                try rejectInlineValue(argument)
                options.verify = true

            case "--no-verify":
                try rejectInlineValue(argument)
                options.verify = false

            case "--parse-only":
                try rejectInlineValue(argument)
                options.parseOnly = true

            case "--fail-on-invalid":
                try rejectInlineValue(argument)
                options.failOnInvalid = true

            case "--verbose", "-v":
                try rejectInlineValue(argument)
                options.verbose = true

            case "--top":
                options.top = try intValue(argument)

            case "--exclude":
                options.excludes.append(try value(argument))

            default:
                if argument.hasPrefix("-") {
                    throw CLIError.message("unknown option '\(argument)' (try --help)")
                }
                options.corpusRoots.append(argument)
            }

            index += 1
        }

        if options.help {
            return options
        }

        guard options.iterations >= 1 else {
            throw CLIError.message("--iterations must be at least 1")
        }
        guard options.warmup >= 0 else {
            throw CLIError.message("--warmup must be non-negative")
        }
        if let limit = options.limit, limit < 1 {
            throw CLIError.message("--limit must be at least 1")
        }
        if let minNodes = options.minNodes, minNodes < 0 {
            throw CLIError.message("--min-nodes must be non-negative")
        }
        if let maxNodes = options.maxNodes, maxNodes < 0 {
            throw CLIError.message("--max-nodes must be non-negative")
        }
        if let minNodes = options.minNodes, let maxNodes = options.maxNodes, minNodes > maxNodes {
            throw CLIError.message("--min-nodes cannot exceed --max-nodes")
        }
        guard options.top >= 0 else {
            throw CLIError.message("--top must be non-negative")
        }
        guard options.hGap.isFinite, options.hGap >= 0 else {
            throw CLIError.message("--h-gap must be finite and non-negative")
        }
        guard options.vGap.isFinite, options.vGap >= 0 else {
            throw CLIError.message("--v-gap must be finite and non-negative")
        }
        guard options.thresholdPercent >= 0 else {
            throw CLIError.message("--threshold must be non-negative")
        }
        if options.baselinePath != nil && options.writeBaselinePath != nil {
            throw CLIError.message(
                "--baseline and --write-baseline cannot be used together"
            )
        }
        if options.parseOnly
            && (options.baselinePath != nil || options.writeBaselinePath != nil)
        {
            throw CLIError.message(
                "--baseline and --write-baseline cannot be used with --parse-only"
            )
        }

        return options
    }

    private static func parseAlgorithm(_ raw: String) throws -> FfiAlgorithm {
        switch raw.lowercased() {
        case "median", "median-relax", "medianrelax":
            return .medianRelax
        case "brandes", "brandes-kopf", "brandeskopf", "bk":
            return .brandesKopf
        default:
            throw CLIError.message(
                "--algorithm expects median-relax or brandes-kopf; got '\(raw)'"
            )
        }
    }

    private static func parseRouting(_ raw: String) throws -> FfiRoutingStyle {
        switch raw.lowercased() {
        case "straight", "line": return .straight
        case "orthogonal", "ortho": return .orthogonal
        case "bezier", "curve": return .bezier
        default:
            throw CLIError.message(
                "--routing expects straight, orthogonal, or bezier; got '\(raw)'"
            )
        }
    }

    private static func parseDirection(_ raw: String) throws -> FfiDirection {
        switch raw.lowercased() {
        case "top-to-bottom", "top", "tb", "down": return .topToBottom
        case "left-to-right", "left", "lr", "right": return .leftToRight
        default:
            throw CLIError.message(
                "--direction expects top-to-bottom or left-to-right; got '\(raw)'"
            )
        }
    }
}

func printUsage() {
    print(
        """
        USAGE: layout-benchmark [options] [corpus-path ...]

        Runs the SwiftLayout Rust engine over a DOT corpus and/or deterministic
        synthetic graphs, and reports latency and throughput.

        CORPUS
          --corpus PATH             Add a DOT/GV/JSON file or directory (repeatable)
          --synthetic               Include built-in synthetic graphs
          --synthetic-profile P     quick | standard | large (default: standard)
          --limit N                 Parse at most N corpus files
          --min-nodes N             Skip graphs with fewer nodes
          --max-nodes N             Skip graphs with more nodes
          --exclude TEXT            Skip corpus paths containing TEXT (repeatable)

        ENGINE
          --algorithm A             median-relax | brandes-kopf (default: brandes-kopf)
          --routing R               straight | orthogonal | bezier (default: bezier)
          --direction D             top-to-bottom | left-to-right
          --h-gap N                 Horizontal gap (default: 24)
          --v-gap N                 Vertical gap (default: 48)
          --relax-passes N          Median-relax passes (default: 4)
          --sweeps N                Crossing-reduction sweeps (default: 4)

        MEASUREMENT
          --iterations N            Timed layouts per graph (default: 3)
          --warmup N                Warmup layouts per graph (default: 1)
          --verify / --no-verify    Check result invariants (default: verify)
          --parse-only              Load and report the corpus without layout
          --json PATH               Write a machine-readable report
          --baseline PATH           Compare this run with a saved baseline
          --write-baseline PATH     Save this run as a baseline
          --threshold PCT           Allowed slowdown vs baseline (default: 25)
          --top N                   Show the N slowest graphs (default: 15)
          --fail-on-invalid         Exit non-zero if any corpus file was skipped
          -v, --verbose             Print every graph and all verification issues
          -h, --help                Show this help

        Without --corpus or --synthetic, .dot-corpus/graphviz/tests/graphs plus
        the two heavy 2475 graphs are used when the corpus exists; otherwise the
        quick synthetic profile runs.

        Exit codes: 0 success, 2 usage/IO error, 3 verification failure,
        4 skipped corpus files with --fail-on-invalid, 5 baseline regression.
        """
    )
}
