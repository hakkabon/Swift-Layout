import Foundation
#if canImport(Darwin)
import Darwin
#endif

do {
    let options = try CLIOptions.parse(CommandLine.arguments)
    if options.help {
        printUsage()
        exit(0)
    }

    var runner = BenchmarkRunner(options: options)
    let code = try runner.run()
    if code != 0 {
        exit(code)
    }
} catch {
    stderr("error: \(error)\n")
    stderr("Try `layout-benchmark --help` for usage.\n")
    exit(2)
}
