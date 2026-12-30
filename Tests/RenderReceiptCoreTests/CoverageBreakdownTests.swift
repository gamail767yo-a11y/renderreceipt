import XCTest
@testable import RenderReceiptCore

final class CoverageBreakdownTests: XCTestCase {
    private func sample(_ time: Int64, _ power: Double?) -> Sample {
        Sample(atMs: time, gpuWatts: power)
    }

    private func check(_ capture: Capture, gap: Int64 = 2_000,
                       integrated: Int64, longGap: Int64, missing: Int64, edges: Int64,
                       file: StaticString = #filePath, line: UInt = #line) throws {
        let plain = try ReceiptAnalyzer.analyze(capture, maxGapMs: gap)
        let result = try ReceiptAnalyzer.analyze(capture, maxGapMs: gap, includeCoverageBreakdown: true)
        XCTAssertNil(plain.coverageBreakdown, file: file, line: line)
        XCTAssertEqual(result.coverageBreakdown,
                       CoverageBreakdown(integratedMs: integrated, longGapMs: longGap,
                                         missingPowerMs: missing, uncoveredEdgeMs: edges),
                       file: file, line: line)
        XCTAssertEqual(integrated + longGap + missing + edges, result.durationMs, file: file, line: line)
        XCTAssertEqual(result.energy, plain.energy, file: file, line: line)
        XCTAssertEqual(result.energy.coverageMs, integrated, file: file, line: line)
        XCTAssertEqual(result.sampleCount, plain.sampleCount, file: file, line: line)
        XCTAssertEqual(result.peakGPUWatts, plain.peakGPUWatts, file: file, line: line)
    }

    func testDisjointDurationsAndUnbracketedEdges() throws {
        // 1000..2000 and 9000..10000 have no adjacent pair.
        // 3000..6000 is both long and missing power; only long-gap applies.
        let capture = Capture(startMs: 1_000, endMs: 10_000, samples: [
            sample(2_000, 10), sample(3_000, 10), sample(6_000, nil),
            sample(7_000, 20), sample(9_000, 20),
        ])
        try check(capture, integrated: 3_000, longGap: 3_000, missing: 1_000, edges: 2_000)
        try check(capture, gap: 3_000, integrated: 3_000, longGap: 0, missing: 4_000, edges: 2_000)
        let result = try ReceiptAnalyzer.analyze(capture, includeCoverageBreakdown: true)
        XCTAssertEqual(try XCTUnwrap(result.energy.wattHours) * 3_600, 50, accuracy: 1e-10)
        XCTAssertEqual(result.energy.skippedGaps, 1)
        XCTAssertEqual(result.energy.skippedMissing, 1)
    }

    func testOuterSamplePairCanCoverTheWholeWindowWithoutInWindowObservations() throws {
        let capture = Capture(startMs: 500, endMs: 1_500, samples: [sample(0, 0), sample(2_000, 0)])
        try check(capture, integrated: 1_000, longGap: 0, missing: 0, edges: 0)
        let r = try ReceiptAnalyzer.analyze(capture, includeCoverageBreakdown: true)
        XCTAssertEqual(r.sampleCount, 0)
        XCTAssertEqual(r.energy.wattHours, 0)
    }

    func testClippedLongPairAndMissingPowerTakeDisjointPaths() throws {
        let capture = Capture(startMs: 2_000, endMs: 3_000, samples: [sample(0, nil), sample(5_000, 50)])
        try check(capture, integrated: 0, longGap: 1_000, missing: 0, edges: 0)
        try check(capture, gap: 5_000, integrated: 0, longGap: 0, missing: 1_000, edges: 0)
    }

    func testEmptySingleAndEntirelyOutsideSamplesLeaveFullUnbracketedWindow() throws {
        let cases: [[Sample]] = [[], [sample(1_500, 10)], [sample(0, 10), sample(1_000, 10)],
                                 [sample(2_000, 10), sample(3_000, 10)]]
        for samples in cases {
            try check(Capture(startMs: 1_000, endMs: 2_000, samples: samples),
                      integrated: 0, longGap: 0, missing: 0, edges: 1_000)
        }
    }

    func testMaximumElapsedWindowCanBeUnbracketedWithoutIntegerOverflow() throws {
        try check(Capture(startMs: 0, endMs: Int64.max, samples: []),
                  integrated: 0, longGap: 0, missing: 0, edges: Int64.max)
    }
}
