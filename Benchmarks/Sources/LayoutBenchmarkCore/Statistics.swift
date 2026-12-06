import Foundation

public enum Statistics {
    /// Exact median, averaging the two middle samples for an even count.
    public static func median(_ values: [UInt64]) -> UInt64 {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            let lower = sorted[middle - 1]
            let upper = sorted[middle]
            return lower / 2 + upper / 2 + (lower % 2 + upper % 2) / 2
        }
        return sorted[middle]
    }

    /// Nearest-rank percentile. `p` is clamped to `0...1`.
    public static func percentile(_ values: [UInt64], _ p: Double) -> UInt64 {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let clamped = min(max(p, 0), 1)
        let rank = Int((Double(sorted.count - 1) * clamped).rounded(.up))
        return sorted[min(max(rank, 0), sorted.count - 1)]
    }

    public static func sum(_ values: [UInt64]) -> UInt64 {
        values.reduce(0) { partial, value in
            let (result, overflow) = partial.addingReportingOverflow(value)
            return overflow ? UInt64.max : result
        }
    }
}
