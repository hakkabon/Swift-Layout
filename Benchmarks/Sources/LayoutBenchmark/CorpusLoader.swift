import Foundation
import LayoutBenchmarkCore

struct CorpusLoadResult {
    var graphs: [GraphSpec] = []
    var discovered = 0
    var excluded = 0
    var attempted = 0
    var skipped = 0
    var filtered = 0
    var skipSamples: [(name: String, reason: String)] = []

    var loaded: Int { graphs.count }
    var totalNodes: Int { graphs.reduce(0) { $0 + $1.nodeCount } }
    var totalEdges: Int { graphs.reduce(0) { $0 + $1.edgeCount } }
    var totalSelfLoops: Int { graphs.reduce(0) { $0 + $1.selfLoopCount } }
    var totalLabeledEdges: Int { graphs.reduce(0) { $0 + $1.labeledEdgeCount } }
}

enum CorpusLoader {
    static func load(options: CLIOptions) throws -> CorpusLoadResult {
        var result = CorpusLoadResult()

        var files: [URL] = []
        for root in options.corpusRoots {
            let url = URL(fileURLWithPath: root)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
                throw CLIError.message("corpus path does not exist: \(root)")
            }

            if isDirectory.boolValue {
                files.append(contentsOf: discover(in: url))
            } else {
                files.append(url)
            }
        }

        // Stable order makes runs reproducible and makes --limit meaningful.
        files.sort { $0.path < $1.path }
        result.discovered = files.count

        if !options.excludes.isEmpty {
            let before = files.count
            files.removeAll { file in
                let display = displayName(file)
                return options.excludes.contains { display.contains($0) }
            }
            result.excluded += before - files.count
        }

        if let limit = options.limit, files.count > limit {
            result.excluded += files.count - limit
            files = Array(files.prefix(limit))
        }

        result.attempted = files.count

        for file in files {
            let display = displayName(file)
            do {
                let graph = try loadFile(file, name: display, source: "corpus")
                guard !graph.nodes.isEmpty else {
                    result.filtered += 1
                    continue
                }
                if let minNodes = options.minNodes, graph.nodeCount < minNodes {
                    result.filtered += 1
                    continue
                }
                if let maxNodes = options.maxNodes, graph.nodeCount > maxNodes {
                    result.filtered += 1
                    continue
                }
                result.graphs.append(graph)
            } catch {
                result.skipped += 1
                result.skipSamples.append((display, String(describing: error)))
            }
        }

        return result
    }

    private static func discover(in directory: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey]
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var files: [URL] = []
        for case let url as URL in enumerator {
            guard isSupported(url) else { continue }
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.isRegularFile == true else { continue }
            files.append(url)
        }
        return files
    }

    private static func isSupported(_ url: URL) -> Bool {
        switch url.pathExtension.lowercased() {
        case "dot", "gv", "json": return true
        default: return false
        }
    }

    private static func loadFile(_ url: URL, name: String, source: String) throws -> GraphSpec {
        switch url.pathExtension.lowercased() {
        case "json":
            let data = try Data(contentsOf: url)
            return try FixtureBuilder.build(fromJSON: data, name: name, source: source)

        case "dot", "gv":
            let text = try readText(url)
            let graph = try DotParser.parse(text)
            return FixtureBuilder.build(from: graph, name: name, source: source)

        default:
            throw CLIError.message("unsupported corpus file: \(url.path)")
        }
    }

    /// Graphviz's test corpus is not uniformly UTF-8: some regression inputs
    /// predate UTF-8 and use Latin-1 or a Windows code page. Read those
    /// losslessly enough for benchmarking instead of skipping them.
    private static func readText(_ url: URL) throws -> String {
        do {
            return try String(contentsOf: url, encoding: .utf8)
        } catch {
            let fallbacks: [String.Encoding] = [.isoLatin1, .windowsCP1252, .macOSRoman]
            for encoding in fallbacks {
                if let text = try? String(contentsOf: url, encoding: encoding) {
                    return text
                }
            }
            throw error
        }
    }

    static func displayName(_ url: URL) -> String {
        let cwd = FileManager.default.currentDirectoryPath
        let path = url.standardizedFileURL.path
        if path.hasPrefix(cwd + "/") {
            return String(path.dropFirst(cwd.count + 1))
        }
        return path
    }
}
