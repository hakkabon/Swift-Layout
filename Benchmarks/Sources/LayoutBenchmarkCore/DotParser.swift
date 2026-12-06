import Foundation

/// A node declaration collected from a DOT file.
public struct DotNode: Equatable {
    public var name: String
    /// Raw `label` attribute, if present. `\N` is preserved so the fixture
    /// builder can substitute the node name.
    public var label: String?
    /// `width` attribute in inches, if present.
    public var widthInches: Float?
    /// `height` attribute in inches, if present.
    public var heightInches: Float?

    public init(name: String, label: String? = nil, widthInches: Float? = nil, heightInches: Float? = nil) {
        self.name = name
        self.label = label
        self.widthInches = widthInches
        self.heightInches = heightInches
    }
}

/// An edge declaration collected from a DOT file.
public struct DotEdge: Equatable {
    public var from: String
    public var to: String
    public var label: String?

    public init(from: String, to: String, label: String? = nil) {
        self.from = from
        self.to = to
        self.label = label
    }
}

public struct DotGraph: Equatable {
    public var name: String
    public var directed: Bool
    public var strict: Bool
    public var nodes: [DotNode]
    public var edges: [DotEdge]

    public init(name: String, directed: Bool, strict: Bool, nodes: [DotNode], edges: [DotEdge]) {
        self.name = name
        self.directed = directed
        self.strict = strict
        self.nodes = nodes
        self.edges = edges
    }
}

public struct DotParseError: Error, CustomStringConvertible {
    public let message: String
    public let offset: Int

    public init(message: String, offset: Int) {
        self.message = message
        self.offset = offset
    }

    public var description: String {
        "DOT parse error at byte \(offset): \(message)"
    }
}

/// A deliberately small DOT reader: enough of the language to benchmark real
/// Graphviz inputs (subgraphs, attribute defaults, edge chains, ports, quoted
/// IDs, comments, HTML labels) without taking a dependency on `dot` or
/// `libgraphviz`.
///
/// Unsupported graph constructs (for example an edge whose endpoint is an
/// anonymous subgraph) throw; the corpus loader counts the file as skipped
/// rather than failing the whole run.
public enum DotParser {
    public static func parse(_ text: String) throws -> DotGraph {
        var parser = Parser(text: text)
        return try parser.parse()
    }
}

public enum DotText {
    /// Strips HTML/XML tags and decodes the handful of entities Graphviz uses
    /// in labels, leaving readable text suitable for size estimation.
    public static func stripHTML(_ raw: String) -> String {
        var result = ""
        var inTag = false
        for character in raw {
            if character == "<" {
                inTag = true
            } else if character == ">" {
                inTag = false
                result.append(" ")
            } else if !inTag {
                result.append(character)
            }
        }
        return result
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Resolves the Graphviz `\N` default-label escape and normalizes label
    /// line-break escapes to spaces.
    public static func resolveLabel(_ label: String?, fallback: String) -> String {
        guard var text = label, !text.isEmpty else { return fallback }
        text = text.replacingOccurrences(of: "\\N", with: fallback)
        text = text.replacingOccurrences(of: "\\n", with: " ")
        text = text.replacingOccurrences(of: "\\l", with: " ")
        text = text.replacingOccurrences(of: "\\r", with: " ")
        text = text.replacingOccurrences(of: "\\\"", with: "\"")
        text = text.replacingOccurrences(of: "\\\\", with: "\\")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private enum DotToken {
    case id(String)
    case html(String)
    case edgeOp(String)
    case punct(Character)
    case eof
}

private struct DotScanner {
    private let bytes: [UInt8]
    private(set) var index = 0

    init(_ text: String) {
        var bytes = Array(text.utf8)
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) {
            bytes.removeFirst(3)
        }
        self.bytes = bytes
    }

    mutating func next() throws -> DotToken {
        skipTrivia()
        guard index < bytes.count else { return .eof }

        let byte = bytes[index]
        switch byte {
        case 0x22: // "
            return .id(try scanQuotedString())
        case 0x3C: // <
            return .html(try scanHTMLString())
        case 0x2D: // -
            if peek(1) == 0x3E {
                index += 2
                return .edgeOp("->")
            }
            if peek(1) == 0x2D {
                index += 2
                return .edgeOp("--")
            }
            if isDigit(peek(1)) || peek(1) == 0x2E {
                return .id(try scanNumber())
            }
            throw makeError("unexpected '-'")
        case 0x2E: // .
            if isDigit(peek(1)) {
                return .id(try scanNumber())
            }
            throw makeError("unexpected '.'")
        case 0x7B: index += 1; return .punct("{")
        case 0x7D: index += 1; return .punct("}")
        case 0x5B: index += 1; return .punct("[")
        case 0x5D: index += 1; return .punct("]")
        case 0x3B: index += 1; return .punct(";")
        case 0x2C: index += 1; return .punct(",")
        case 0x3D: index += 1; return .punct("=")
        case 0x3A: index += 1; return .punct(":")
        case 0x2B: index += 1; return .punct("+")
        default:
            if isDigit(byte) {
                return .id(try scanNumber())
            }
            if isIdentifierStart(byte) {
                return .id(scanIdentifier())
            }
            throw makeError("unexpected byte \(byte)")
        }
    }

    private mutating func skipTrivia() {
        while index < bytes.count {
            let byte = bytes[index]
            if byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D {
                index += 1
                continue
            }
            if byte == 0x2F, peek(1) == 0x2F { // //
                index += 2
                while index < bytes.count, bytes[index] != 0x0A {
                    index += 1
                }
                continue
            }
            if byte == 0x2F, peek(1) == 0x2A { // /*
                index += 2
                while index + 1 < bytes.count {
                    if bytes[index] == 0x2A, bytes[index + 1] == 0x2F {
                        index += 2
                        break
                    }
                    index += 1
                }
                continue
            }
            if byte == 0x23 { // # preprocessor line
                while index < bytes.count, bytes[index] != 0x0A {
                    index += 1
                }
                continue
            }
            break
        }
    }

    private mutating func scanIdentifier() -> String {
        let start = index
        index += 1
        while index < bytes.count, isIdentifierContinue(bytes[index]) {
            index += 1
        }
        return String(decoding: bytes[start..<index], as: UTF8.self)
    }

    private mutating func scanNumber() throws -> String {
        let start = index
        if bytes[index] == 0x2D {
            index += 1
        }

        var sawDigit = false
        while index < bytes.count, isDigit(bytes[index]) {
            index += 1
            sawDigit = true
        }

        if index < bytes.count, bytes[index] == 0x2E {
            index += 1
            while index < bytes.count, isDigit(bytes[index]) {
                index += 1
                sawDigit = true
            }
        }

        guard sawDigit else {
            throw makeError("invalid number")
        }

        if index < bytes.count, bytes[index] == 0x65 || bytes[index] == 0x45 {
            let exponentStart = index
            index += 1
            if index < bytes.count, bytes[index] == 0x2B || bytes[index] == 0x2D {
                index += 1
            }
            var sawExponentDigit = false
            while index < bytes.count, isDigit(bytes[index]) {
                index += 1
                sawExponentDigit = true
            }
            if !sawExponentDigit {
                index = exponentStart
            }
        }

        return String(decoding: bytes[start..<index], as: UTF8.self)
    }

    private mutating func scanQuotedString() throws -> String {
        index += 1
        var output: [UInt8] = []
        var segmentStart = index

        while index < bytes.count {
            let byte = bytes[index]

            if byte == 0x22 { // closing quote
                output.append(contentsOf: bytes[segmentStart..<index])
                index += 1
                return String(decoding: output, as: UTF8.self)
            }

            if byte == 0x5C { // backslash escape
                output.append(contentsOf: bytes[segmentStart..<index])
                index += 1
                guard index < bytes.count else { break }
                let escaped = bytes[index]

                switch escaped {
                case 0x22: // \"
                    output.append(0x22)
                    index += 1
                case 0x5C: // \\
                    output.append(0x5C)
                    index += 1
                case 0x0A: // backslash-newline continuation
                    index += 1
                case 0x0D:
                    index += 1
                    if index < bytes.count, bytes[index] == 0x0A {
                        index += 1
                    }
                case 0x6E, 0x6C, 0x72: // \n \l \r -> line break
                    output.append(0x20)
                    index += 1
                default:
                    // Preserve unknown escapes such as \N, \G, \E.
                    output.append(0x5C)
                    output.append(escaped)
                    index += 1
                }

                segmentStart = index
                continue
            }

            index += 1
        }

        throw makeError("unterminated quoted string")
    }

    private mutating func scanHTMLString() throws -> String {
        let start = index
        var depth = 0
        var quote: UInt8?

        while index < bytes.count {
            let byte = bytes[index]

            if let currentQuote = quote {
                if byte == currentQuote {
                    quote = nil
                }
                index += 1
                continue
            }

            if byte == 0x22 || byte == 0x27 { // " or '
                quote = byte
                index += 1
                continue
            }

            if byte == 0x3C { // <
                depth += 1
            } else if byte == 0x3E { // >
                depth -= 1
                if depth == 0 {
                    index += 1
                    return String(decoding: bytes[start..<index], as: UTF8.self)
                }
            }

            index += 1
        }

        throw makeError("unterminated HTML string")
    }

    private func peek(_ offset: Int) -> UInt8 {
        let target = index + offset
        return target < bytes.count ? bytes[target] : 0
    }

    private func isDigit(_ byte: UInt8) -> Bool {
        byte >= 0x30 && byte <= 0x39
    }

    private func isIdentifierStart(_ byte: UInt8) -> Bool {
        (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A) || byte == 0x5F || byte >= 0x80
    }

    private func isIdentifierContinue(_ byte: UInt8) -> Bool {
        isIdentifierStart(byte) || isDigit(byte)
    }

    private func makeError(_ message: String) -> DotParseError {
        DotParseError(message: message, offset: index)
    }
}

private struct Parser {
    private var scanner: DotScanner
    private var token: DotToken = .eof

    private var graphName = ""
    private var directed = true
    private var strict = false
    private var nodes: [DotNode] = []
    private var nodeIndex: [String: Int] = [:]
    private var edges: [DotEdge] = []
    private var nodeDefaults: [String: String] = [:]
    private var edgeDefaults: [String: String] = [:]
    private var edgeIndexByKey: [String: Int] = [:]
    private var namedSubgraphs: [String: [String]] = [:]
    private var subgraphFrames: [NodeCollector] = []

    init(text: String) {
        scanner = DotScanner(text)
    }

    private mutating func advance() throws {
        token = try scanner.next()
    }

    mutating func parse() throws -> DotGraph {
        try advance()

        if case .id(let keyword) = token, keyword.lowercased() == "strict" {
            strict = true
            try advance()
        }

        if case .id(let keyword) = token, keyword.lowercased() == "digraph" {
            directed = true
            try advance()
        } else if case .id(let keyword) = token, keyword.lowercased() == "graph" {
            directed = false
            try advance()
        } else {
            throw makeError("expected 'graph' or 'digraph'")
        }

        if case .id(let name) = token {
            graphName = name
            try advance()
        }

        guard case .punct("{") = token else {
            throw makeError("expected '{' after graph header")
        }
        try advance()
        try parseStatements(until: "}")
        guard case .punct("}") = token else {
            throw makeError("expected '}'")
        }
        try advance()

        return DotGraph(
            name: graphName,
            directed: directed,
            strict: strict,
            nodes: nodes,
            edges: edges
        )
    }

    private mutating func parseStatements(until closing: Character) throws {
        while true {
            switch token {
            case .eof:
                throw makeError("unexpected end of file; expected '\(closing)'")
            case .punct(let character) where character == closing:
                return
            case .punct(","), .punct(";"):
                try advance()
            default:
                try parseStatement()
            }
        }
    }

    private mutating func parseStatement() throws {
        if case .punct("{") = token {
            let members = try parseSubgraphBody()
            if case .edgeOp = token {
                try parseEdgeChain(startingWith: [members])
            } else if case .punct("[") = token {
                _ = try parseAttributeLists()
            }
            return
        }

        guard case .id(let first) = token else {
            throw makeError("expected a node, edge, or subgraph")
        }

        let keyword = first.lowercased()

        if keyword == "subgraph" {
            try advance()
            var name: String?
            if case .id(let subgraphName) = token {
                name = subgraphName
                try advance()
            }

            if case .punct("{") = token {
                let members = try parseSubgraphBody()
                if let name {
                    namedSubgraphs[name] = members
                }
                if case .punct("[") = token {
                    _ = try parseAttributeLists()
                }
                if case .edgeOp = token {
                    try parseEdgeChain(startingWith: [members])
                }
                return
            }

            // A named subgraph reference used as a statement: nothing to do.
            if name != nil {
                return
            }
            throw makeError("expected '{' after 'subgraph'")
        }

        if keyword == "node" || keyword == "edge" || keyword == "graph" {
            try advance()
            if case .punct("[") = token {
                let attrs = try parseAttributeLists()
                switch keyword {
                case "node":
                    merge(&nodeDefaults, attrs)
                case "edge":
                    merge(&edgeDefaults, attrs)
                default:
                    break
                }
            }
            return
        }

        try advance()

        // Graph attribute assignment: rankdir=BT, label=..., etc.
        if case .punct("=") = token {
            try advance()
            _ = try parseValue()
            return
        }

        // Ports: a:port, a:port:compass.
        try skipPorts()

        if case .edgeOp = token {
            ensureNode(first)
            try parseEdgeChain(startingWith: [[first]])
            return
        }

        var attrs = nodeDefaults
        if case .punct("[") = token {
            let local = try parseAttributeLists()
            merge(&attrs, local)
        }
        upsertNode(name: first, attrs: attrs)
    }

    /// Parses `{ ... }` and returns every node mentioned inside it, including
    /// nodes from nested subgraphs. DOT allows a subgraph as an edge endpoint;
    /// such an edge connects every node in the tail set to every node in the
    /// head set.
    private mutating func parseSubgraphBody() throws -> [String] {
        guard case .punct("{") = token else {
            throw makeError("expected '{'")
        }
        try advance()
        subgraphFrames.append(NodeCollector())
        try parseStatements(until: "}")
        let members = subgraphFrames.removeLast()
        try advance()
        return members.order
    }

    private mutating func parseEndpointNodes() throws -> [String] {
        if case .punct("{") = token {
            return try parseSubgraphBody()
        }

        guard case .id(let first) = token else {
            throw makeError("expected a node or subgraph after edge operator")
        }

        let keyword = first.lowercased()

        if keyword == "subgraph" {
            try advance()
            var name: String?
            if case .id(let subgraphName) = token {
                name = subgraphName
                try advance()
            }
            if case .punct("{") = token {
                let members = try parseSubgraphBody()
                if let name {
                    namedSubgraphs[name] = members
                }
                return members
            }
            return name.flatMap { namedSubgraphs[$0] } ?? []
        }

        try advance()
        try skipPorts()
        ensureNode(first)
        return [first]
    }

    private mutating func parseEdgeChain(startingWith initial: [[String]]) throws {
        var groups = initial
        var attrs: [String: String] = [:]

        while case .edgeOp = token {
            try advance()
            groups.append(try parseEndpointNodes())

            if case .punct("[") = token {
                let local = try parseAttributeLists()
                merge(&attrs, local)
            }
        }

        var effective = edgeDefaults
        merge(&effective, attrs)

        for index in 0..<max(0, groups.count - 1) {
            for from in groups[index] {
                for to in groups[index + 1] {
                    addEdge(from: from, to: to, attrs: effective)
                }
            }
        }
    }

    private mutating func skipPorts() throws {
        while case .punct(":") = token {
            try advance()
            guard case .id = token else {
                throw makeError("expected a port or compass point after ':'")
            }
            try advance()
        }
    }

    private mutating func parseAttributeLists() throws -> [String: String] {
        var attrs: [String: String] = [:]

        while case .punct("[") = token {
            try advance()

            while true {
                if case .punct("]") = token {
                    try advance()
                    break
                }
                if case .punct(let character) = token, character == "," || character == ";" {
                    try advance()
                    continue
                }
                if case .eof = token {
                    throw makeError("unterminated attribute list")
                }
                guard case .id(let key) = token else {
                    throw makeError("expected an attribute name")
                }
                try advance()

                if case .punct("=") = token {
                    try advance()
                    attrs[key] = try parseValue()
                } else {
                    attrs[key] = ""
                }
            }
        }

        return attrs
    }

    private mutating func parseValue() throws -> String {
        var value = try parseScalarValue()
        while case .punct("+") = token {
            try advance()
            value += try parseScalarValue()
        }
        return value
    }

    private mutating func parseScalarValue() throws -> String {
        switch token {
        case .id(let value):
            try advance()
            return value
        case .html(let raw):
            try advance()
            return DotText.stripHTML(raw)
        default:
            throw makeError("expected an attribute value")
        }
    }

    private mutating func upsertNode(name: String, attrs: [String: String]) {
        recordInSubgraphs(name)

        if let index = nodeIndex[name] {
            if let label = attrs["label"] {
                nodes[index].label = label.isEmpty ? nil : label
            }
            if let width = attrs["width"].flatMap(Float.init) {
                nodes[index].widthInches = width
            }
            if let height = attrs["height"].flatMap(Float.init) {
                nodes[index].heightInches = height
            }
            return
        }

        let node = DotNode(
            name: name,
            label: attrs["label"].flatMap { $0.isEmpty ? nil : $0 },
            widthInches: attrs["width"].flatMap(Float.init),
            heightInches: attrs["height"].flatMap(Float.init)
        )
        nodeIndex[name] = nodes.count
        nodes.append(node)
    }

    private mutating func ensureNode(_ name: String) {
        if nodeIndex[name] == nil {
            upsertNode(name: name, attrs: nodeDefaults)
        } else {
            recordInSubgraphs(name)
        }
    }

    private mutating func recordInSubgraphs(_ name: String) {
        for index in subgraphFrames.indices {
            subgraphFrames[index].insert(name)
        }
    }

    private mutating func addEdge(from: String, to: String, attrs: [String: String]) {
        ensureNode(from)
        ensureNode(to)

        let label = attrs["label"].flatMap { $0.isEmpty ? nil : $0 }

        if strict {
            let key = edgeKey(from: from, to: to)
            if let existing = edgeIndexByKey[key] {
                if edges[existing].label == nil, let label {
                    edges[existing].label = label
                }
                return
            }
            edgeIndexByKey[key] = edges.count
        }

        edges.append(DotEdge(from: from, to: to, label: label))
    }

    private func edgeKey(from: String, to: String) -> String {
        if directed {
            return "\(from)\u{0}\(to)"
        }
        return from < to
            ? "\(from)\u{0}\(to)"
            : "\(to)\u{0}\(from)"
    }

    private func merge(_ base: inout [String: String], _ extra: [String: String]) {
        for (key, value) in extra {
            base[key] = value
        }
    }

    private func makeError(_ message: String) -> DotParseError {
        DotParseError(message: message, offset: scanner.index)
    }
}

private struct NodeCollector {
    private(set) var order: [String] = []
    private var seen: Set<String> = []

    mutating func insert(_ name: String) {
        if seen.insert(name).inserted {
            order.append(name)
        }
    }
}
