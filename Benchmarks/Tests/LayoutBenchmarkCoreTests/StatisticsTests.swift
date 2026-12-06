import XCTest
@testable import LayoutBenchmarkCore

final class StatisticsTests: XCTestCase {
    func testMedianHandlesOddAndEvenCounts() {
        XCTAssertEqual(Statistics.median([]), 0)
        XCTAssertEqual(Statistics.median([9]), 9)
        XCTAssertEqual(Statistics.median([3, 1, 2]), 2)
        XCTAssertEqual(Statistics.median([4, 1, 3, 2]), 2) // floor((2 + 3) / 2)
    }

    func testPercentileUsesNearestRankAndClamps() {
        let values = Array(1...100).map(UInt64.init)
        XCTAssertEqual(Statistics.percentile(values, 0), 1)
        XCTAssertEqual(Statistics.percentile(values, 0.5), 51)
        XCTAssertEqual(Statistics.percentile(values, 0.95), 96)
        XCTAssertEqual(Statistics.percentile(values, 1), 100)
        XCTAssertEqual(Statistics.percentile(values, -1), 1)
        XCTAssertEqual(Statistics.percentile(values, 2), 100)
    }

    func testSumSaturatesInsteadOfTrapping() {
        XCTAssertEqual(Statistics.sum([1, 2, 3]), 6)
        XCTAssertEqual(Statistics.sum([UInt64.max, 1]), UInt64.max)
    }
}
