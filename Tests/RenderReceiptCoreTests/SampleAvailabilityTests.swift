import XCTest
@testable import RenderReceiptCore

final class SampleAvailabilityTests: XCTestCase {
    private func counts(_ present: Int, _ missing: Int) -> MetricAvailability {
        MetricAvailability(presentSamples: present, missingSamples: missing)
    }

    private func assertReconciles(_ report: Receipt, file: StaticString = #filePath, line: UInt = #line) throws {
        let availability = try XCTUnwrap(report.sampleAvailability, file: file, line: line)
        for value in [availability.gpuWatts, availability.gpuTemperature,
                      availability.memoryPressure, availability.swapBytes] {
            XCTAssertGreaterThanOrEqual(value.presentSamples, 0, file: file, line: line)
            XCTAssertGreaterThanOrEqual(value.missingSamples, 0, file: file, line: line)
            XCTAssertEqual(value.presentSamples + value.missingSamples, report.sampleCount, file: file, line: line)
        }
        if let excluded = availability.temperatureExcludedSamples {
            XCTAssertGreaterThanOrEqual(excluded, 0, file: file, line: line)
            XCTAssertLessThanOrEqual(excluded, availability.gpuTemperature.presentSamples, file: file, line: line)
            XCTAssertEqual(excluded, report.temperatureScreen?.excludedSamples, file: file, line: line)
        }
    }

    func testExplicitZeroAndMissingMetricsWithOutOfWindowObservations() throws {
        let c = Capture(startMs: 1_000, endMs: 3_000, samples: [
            Sample(atMs: 0, gpuWatts: 90, gpuTempC: 99, memoryPressure: .critical, swapBytes: 99),
            Sample(atMs: 1_000, gpuWatts: 0, gpuTempC: 0, memoryPressure: .normal, swapBytes: 0),
            Sample(atMs: 2_000, gpuTempC: 72),
            Sample(atMs: 3_000, gpuWatts: 20, memoryPressure: .warning, swapBytes: 64),
            Sample(atMs: 4_000, gpuWatts: 90, gpuTempC: 99, memoryPressure: .critical, swapBytes: 99),
        ])
        let plain = try ReceiptAnalyzer.analyze(c, gpuTempFloorC: 10, includeCoverageBreakdown: true)
        let r = try ReceiptAnalyzer.analyze(c, gpuTempFloorC: 10, includeCoverageBreakdown: true,
                                           includeSampleAvailability: true)
        XCTAssertNil(plain.sampleAvailability)
        XCTAssertEqual(r.sampleCount, 3)
        XCTAssertEqual(r.sampleAvailability, SampleAvailability(
            gpuWatts: counts(2, 1), gpuTemperature: counts(2, 1),
            memoryPressure: counts(2, 1), swapBytes: counts(2, 1),
            temperatureExcludedSamples: 1))
        try assertReconciles(r)
        XCTAssertEqual(r.energy, plain.energy)
        XCTAssertEqual(r.coverageBreakdown, plain.coverageBreakdown)
        XCTAssertEqual(r.temperatureScreen, plain.temperatureScreen)
        XCTAssertEqual(r.peakGPUWatts, plain.peakGPUWatts)
        XCTAssertEqual(r.peakGPUTemperatureC, plain.peakGPUTemperatureC)
        XCTAssertEqual(r.swapDeltaBytes, plain.swapDeltaBytes)
        XCTAssertEqual(r.pressureCounts, plain.pressureCounts)
    }

    func testAllMissingRemainsUnknownAndNoCutoffIsInvented() throws {
        let c = Capture(startMs: 0, endMs: 1_000, samples: [Sample(atMs: 0), Sample(atMs: 1_000)])
        let r = try ReceiptAnalyzer.analyze(c, includeSampleAvailability: true)
        XCTAssertEqual(r.sampleAvailability, SampleAvailability(
            gpuWatts: counts(0, 2), gpuTemperature: counts(0, 2),
            memoryPressure: counts(0, 2), swapBytes: counts(0, 2)))
        try assertReconciles(r)
        XCTAssertNil(r.energy.wattHours)
        XCTAssertNil(r.peakGPUWatts)
        XCTAssertNil(r.peakGPUTemperatureC)
        XCTAssertNil(r.swapDeltaBytes)
        XCTAssertNil(r.temperatureScreen)
    }

    func testOutsideAnchorsCanCoverTimeButAreNotInWindowObservations() throws {
        let c = Capture(startMs: 500, endMs: 1_500, samples: [
            Sample(atMs: 0, gpuWatts: 10, gpuTempC: 20),
            Sample(atMs: 2_000, gpuWatts: 10, gpuTempC: 20),
        ])
        let r = try ReceiptAnalyzer.analyze(c, gpuTempFloorC: 10, includeSampleAvailability: true)
        XCTAssertEqual(r.sampleCount, 0)
        XCTAssertEqual(r.energy.coverageMs, 1_000)
        XCTAssertEqual(r.sampleAvailability, SampleAvailability(
            gpuWatts: counts(0, 0), gpuTemperature: counts(0, 0),
            memoryPressure: counts(0, 0), swapBytes: counts(0, 0),
            temperatureExcludedSamples: 0))
        try assertReconciles(r)
    }

    func testZeroPowerAndSwapArePresentAndTemperatureExclusionIsNotMissing() throws {
        let c = Capture(startMs: 0, endMs: 1_000, samples: [
            Sample(atMs: 0, gpuWatts: 0, gpuTempC: 0, swapBytes: 0),
            Sample(atMs: 1_000, gpuWatts: 0, gpuTempC: 10, swapBytes: 0),
        ])
        let r = try ReceiptAnalyzer.analyze(c, gpuTempFloorC: 10, includeSampleAvailability: true)
        XCTAssertEqual(r.energy.wattHours, 0)
        XCTAssertEqual(r.peakGPUWatts, 0)
        XCTAssertEqual(r.swapDeltaBytes, 0)
        XCTAssertNil(r.peakGPUTemperatureC)
        let availability = try XCTUnwrap(r.sampleAvailability)
        XCTAssertEqual(availability.gpuWatts, counts(2, 0))
        XCTAssertEqual(availability.swapBytes, counts(2, 0))
        XCTAssertEqual(availability.gpuTemperature, counts(2, 0))
        XCTAssertEqual(availability.temperatureExcludedSamples, 2)
        try assertReconciles(r)
    }
}
