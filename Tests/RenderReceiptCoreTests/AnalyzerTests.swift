import XCTest
@testable import RenderReceiptCore

final class AnalyzerTests: XCTestCase {
    private func p(_ atMs: Int64, _ watts: Double?) -> Sample {
        Sample(atMs: atMs, gpuWatts: watts)
    }

    private func receipt(_ start: Int64, _ end: Int64, _ samples: [Sample],
                         gap: Int64 = 2_000) throws -> Receipt {
        try ReceiptAnalyzer.analyze(
            Capture(startMs: start, endMs: end, samples: samples),
            maxGapMs: gap
        )
    }

    private func joules(_ value: Receipt) throws -> Double {
        try XCTUnwrap(value.energy.wattHours) * 3_600.0
    }

    private func expect(_ kind: AnalysisError, _ expression: @autoclosure () throws -> Receipt,
                        file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try expression(), file: file, line: line) { error in
            XCTAssertEqual(error as? AnalysisError, kind, file: file, line: line)
        }
    }

    func testConstantPowerConvertsMillisecondsToWattHours() throws {
        let r = try receipt(0, 3_600, [p(0, 100), p(1_800, 100), p(3_600, 100)])
        XCTAssertEqual(try XCTUnwrap(r.energy.wattHours), 0.1, accuracy: 1e-12)
        XCTAssertEqual(r.energy.coverageMs, 3_600)
        XCTAssertEqual(r.energy.coverageFraction, 1)
    }

    func testTrapezoidUsesMeanEndpointPowerNotLastReading() throws {
        let r = try receipt(0, 2_000, [p(0, 10), p(2_000, 30)])
        XCTAssertEqual(try joules(r), 40, accuracy: 1e-10)
    }

    func testIrregularIntervalsGetTheirOwnDurationWeight() throws {
        // 0..500: 7.5 J, 500..2000: 45 J, 2000..4000: 50 J.
        let r = try receipt(0, 4_000, [p(0, 10), p(500, 20), p(2_000, 40), p(4_000, 10)])
        XCTAssertEqual(try joules(r), 102.5, accuracy: 1e-10)
        XCTAssertEqual(r.energy.integratedIntervals, 3)
    }

    func testStartBoundaryInterpolatesWithinBracketingPair() throws {
        let r = try receipt(1_000, 2_000, [p(0, 100), p(2_000, 300)])
        XCTAssertEqual(try joules(r), 250, accuracy: 1e-10)
        XCTAssertEqual(r.sampleCount, 1)
    }

    func testEndBoundaryInterpolatesWithinBracketingPair() throws {
        let r = try receipt(0, 1_000, [p(0, 100), p(2_000, 300)])
        XCTAssertEqual(try joules(r), 150, accuracy: 1e-10)
        XCTAssertEqual(r.peakGPUWatts, 100)
    }

    func testBothBoundariesMayClipOneSegmentWithoutAnInWindowPeak() throws {
        let r = try receipt(500, 1_500, [p(0, 0), p(2_000, 200)])
        XCTAssertEqual(try joules(r), 100, accuracy: 1e-10)
        XCTAssertEqual(r.energy.coverageFraction, 1)
        XCTAssertEqual(r.sampleCount, 0)
        XCTAssertNil(r.peakGPUWatts)
    }

    func testStartsAfterFirstRequestedTimeWithoutExtrapolatingBackward() throws {
        let r = try receipt(0, 2_000, [p(1_000, 30), p(2_000, 30)])
        XCTAssertEqual(r.energy.coverageMs, 1_000)
        XCTAssertEqual(try joules(r), 30, accuracy: 1e-10)
    }

    func testStopsAtLastMeasuredEndpointWithoutExtrapolatingForward() throws {
        let r = try receipt(0, 4_000, [p(0, 30), p(1_000, 30)])
        XCTAssertEqual(r.energy.coverageFraction, 0.25)
        XCTAssertEqual(try joules(r), 30, accuracy: 1e-10)
    }

    func testGapExactlyOnLimitIsIncluded() throws {
        let r = try receipt(0, 2_000, [p(0, 40), p(2_000, 60)], gap: 2_000)
        XCTAssertEqual(r.energy.integratedIntervals, 1)
        XCTAssertEqual(r.energy.skippedGaps, 0)
        XCTAssertEqual(try joules(r), 100, accuracy: 1e-10)
    }

    func testGapOneMillisecondOverLimitIsExcluded() throws {
        let r = try receipt(0, 2_001, [p(0, 40), p(2_001, 60)], gap: 2_000)
        XCTAssertNil(r.energy.wattHours)
        XCTAssertEqual(r.energy.coverageMs, 0)
        XCTAssertEqual(r.energy.skippedGaps, 1)
    }

    func testFullSamplePairGapStillAppliesWhenWindowClipsItToOneMillisecond() throws {
        let r = try receipt(999, 1_000, [p(0, 40), p(8_000, 60)])
        XCTAssertNil(r.energy.wattHours)
        XCTAssertEqual(r.energy.skippedGaps, 1)
    }

    func testGapCountIgnoresPairsNotIntersectingWindow() throws {
        let r = try receipt(10_000, 11_000, [p(0, 200), p(9_000, 100)])
        XCTAssertEqual(r.energy.skippedGaps, 0)
        XCTAssertEqual(r.sampleCount, 0)
    }

    func testTouchingExternalPairAtExactEdgeCountsNoCoverage() throws {
        let r = try receipt(2_000, 3_000, [p(0, 50), p(2_000, 50)])
        XCTAssertEqual(r.energy.coverageMs, 0)
        XCTAssertEqual(r.energy.integratedIntervals, 0)
        XCTAssertEqual(r.sampleCount, 1)
    }

    func testMissingPowerDoesNotBridgeKnownMeasurements() throws {
        let r = try receipt(0, 2_000, [p(0, 30), p(1_000, nil), p(2_000, 30)])
        XCTAssertNil(r.energy.wattHours)
        XCTAssertEqual(r.energy.skippedMissing, 2)
        XCTAssertEqual(r.energy.coverageMs, 0)
    }

    func testLongAndMissingPairCountsOnlyOneSkipReason() throws {
        let r = try receipt(0, 3_000, [p(0, nil), p(3_000, nil)])
        XCTAssertEqual(r.energy.skippedGaps, 1)
        XCTAssertEqual(r.energy.skippedMissing, 0)
    }

    func testCoverageAndEnergySumAcrossDisjointAcceptedIntervals() throws {
        let r = try receipt(0, 8_000, [p(0, 40), p(1_000, 60), p(4_000, 100),
            p(5_000, 120), p(6_000, nil), p(7_000, 20), p(8_000, 20)])
        XCTAssertEqual(r.energy.integratedIntervals, 3)
        XCTAssertEqual(r.energy.skippedGaps, 1)
        XCTAssertEqual(r.energy.skippedMissing, 2)
        XCTAssertEqual(r.energy.coverageMs, 3_000)
        XCTAssertEqual(r.energy.coverageFraction, 0.375)
        XCTAssertEqual(try joules(r), 180, accuracy: 1e-10)
    }

    func testMeasuredZeroEnergyIsDifferentFromMissingEnergy() throws {
        let r = try receipt(0, 1_000, [p(0, 0), p(1_000, 0)])
        XCTAssertEqual(r.energy.wattHours, 0)
        XCTAssertEqual(r.energy.coverageFraction, 1)
        XCTAssertEqual(r.peakGPUWatts, 0)
    }

    func testIsolatedPowerSampleContributesPeakButCannotEstimateEnergy() throws {
        let r = try receipt(0, 4_000, [p(2_000, 25)])
        XCTAssertEqual(r.peakGPUWatts, 25)
        XCTAssertNil(r.energy.wattHours)
        XCTAssertEqual(r.energy.coverageFraction, 0)
    }

    func testEmptySamplesProduceNoFabricatedMeasurement() throws {
        let r = try receipt(10, 20, [])
        XCTAssertEqual(r.durationMs, 10)
        XCTAssertEqual(r.sampleCount, 0)
        XCTAssertNil(r.peakGPUWatts)
        XCTAssertNil(r.peakGPUTemperatureC)
        XCTAssertNil(r.swapDeltaBytes)
        XCTAssertNil(r.energy.wattHours)
    }

    func testPeakTemperatureIsMaximumOfSuppliedSamplesNotAbsoluteValue() throws {
        let r = try receipt(0, 1_000, [
            Sample(atMs: 0, gpuTempC: -20), Sample(atMs: 500, gpuTempC: -5),
            Sample(atMs: 1_000, gpuTempC: -12),
        ])
        XCTAssertEqual(r.peakGPUTemperatureC, -5)
        XCTAssertNil(r.peakGPUWatts)
    }

    func testOutsideSampleDoesNotRaiseReportedTemperatureOrPowerPeak() throws {
        let r = try receipt(500, 1_500, [
            Sample(atMs: 0, gpuWatts: 100, gpuTempC: 95),
            Sample(atMs: 1_000, gpuWatts: 20, gpuTempC: 55),
            Sample(atMs: 2_000, gpuWatts: 200, gpuTempC: 99),
        ])
        XCTAssertEqual(r.peakGPUWatts, 20)
        XCTAssertEqual(r.peakGPUTemperatureC, 55)
        XCTAssertEqual(r.sampleCount, 1)
    }

    func testPressureFrequenciesAreCountsOfObservedSamplesNotDurations() throws {
        let r = try receipt(1_000, 3_000, [
            Sample(atMs: 0, memoryPressure: .critical),
            Sample(atMs: 1_000, memoryPressure: .normal),
            Sample(atMs: 1_010, memoryPressure: .warning),
            Sample(atMs: 1_020, memoryPressure: .warning),
            Sample(atMs: 2_990),
            Sample(atMs: 3_000, memoryPressure: .critical),
        ])
        XCTAssertEqual(r.pressureCounts.normal, 1)
        XCTAssertEqual(r.pressureCounts.warning, 2)
        XCTAssertEqual(r.pressureCounts.critical, 1)
        XCTAssertEqual(r.sampleCount, 5)
    }

    func testSwapDeltaUsesFirstAndLastKnownInWindowNotChangeTotal() throws {
        let r = try receipt(100, 900, [
            Sample(atMs: 0, swapBytes: 9_999),
            Sample(atMs: 100, swapBytes: 900),
            Sample(atMs: 300, swapBytes: 1_800),
            Sample(atMs: 500),
            Sample(atMs: 900, swapBytes: 100),
            Sample(atMs: 1_000, swapBytes: 2_000),
        ])
        XCTAssertEqual(r.swapDeltaBytes, -800)
    }

    func testOneKnownSwapSampleDoesNotBecomeAZeroDelta() throws {
        let r = try receipt(0, 1_000, [Sample(atMs: 0), Sample(atMs: 500, swapBytes: 500), Sample(atMs: 1_000)])
        XCTAssertNil(r.swapDeltaBytes)
    }

    func testStableSwapWithTwoMeasurementsProducesMeasuredZeroDelta() throws {
        let r = try receipt(0, 1_000, [Sample(atMs: 0, swapBytes: 500), Sample(atMs: 1_000, swapBytes: 500)])
        XCTAssertEqual(r.swapDeltaBytes, 0)
    }

    func testTimeOffsetsSubtractBeforeFloatingPointConversion() throws {
        let anchor = Int64.max - 4_000
        let r = try receipt(anchor + 1, anchor + 2, [p(anchor, 0), p(anchor + 4, 40)])
        XCTAssertEqual(r.energy.coverageMs, 1)
        XCTAssertEqual(try joules(r), 0.015, accuracy: 1e-12)
    }

    func testCaptureWindowMustBeStrictAndNonnegative() {
        expect(.invalidWindow, try receipt(1, 1, []))
        expect(.invalidWindow, try receipt(2, 1, []))
        expect(.invalidWindow, try receipt(-1, 2, []))
    }

    func testGapSettingHasAnExplicitUpperAndLowerBound() {
        expect(.invalidMaxGap, try receipt(0, 100, [], gap: 0))
        expect(.invalidMaxGap, try receipt(0, 100, [], gap: 600_001))
    }

    func testDuplicateAndReversedSampleTimesAreNotSortedSilently() {
        expect(.unorderedSamples, try receipt(0, 3, [p(1, 10), p(1, 10)]))
        expect(.unorderedSamples, try receipt(0, 3, [p(2, 10), p(1, 10)]))
    }

    func testNegativeSamplesAreRejectedBeforeArithmetic() {
        expect(.negativeSampleTime, try receipt(0, 2, [p(-1, 10), p(1, 10)]))
    }

    func testInvalidMetricValuesCannotYieldAnEnergyVerdict() {
        expect(.invalidGPUWatts, try receipt(0, 1, [p(0, .nan)]))
        expect(.invalidGPUWatts, try receipt(0, 1, [p(0, -2)]))
        expect(.invalidGPUWatts, try receipt(0, 1, [p(0, 1_000_001)]))
        expect(.invalidGPUTemperature, try receipt(0, 1, [Sample(atMs: 0, gpuTempC: .infinity)]))
        expect(.invalidGPUTemperature, try receipt(0, 1, [Sample(atMs: 0, gpuTempC: -275)]))
        expect(.invalidSwapBytes, try receipt(0, 1, [Sample(atMs: 0, swapBytes: -1)]))
    }
}

