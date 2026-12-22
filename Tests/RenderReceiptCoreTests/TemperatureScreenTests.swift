import XCTest
@testable import RenderReceiptCore

final class TemperatureScreenTests: XCTestCase {
    private let fixture = Capture(startMs: 1000, endMs: 4000, samples: [
        Sample(atMs: 0, gpuWatts: 5, gpuTempC: -5),
        Sample(atMs: 1000, gpuWatts: 10, gpuTempC: 2.4),
        Sample(atMs: 2000, gpuWatts: 15, gpuTempC: 10),
        Sample(atMs: 3000, gpuWatts: 20, gpuTempC: nil),
        Sample(atMs: 4000, gpuWatts: 25, gpuTempC: 12.5),
        Sample(atMs: 5000, gpuWatts: 30, gpuTempC: 98),
    ])

    func testInWindowScreenCountsOnlyPresentTemperaturesAndIncludesCutoff() throws {
        let report = try ReceiptAnalyzer.analyze(fixture, gpuTempFloorC: 10)
        XCTAssertEqual(report.temperatureScreen, TemperatureScreen(floorC: 10, observedSamples: 3, excludedSamples: 2))
        XCTAssertEqual(report.peakGPUTemperatureC, 12.5)
    }

    func testNoKnownTemperatureDoesNotIncreaseExclusionCount() throws {
        let noSensor = Capture(startMs: 0, endMs: 1, samples: [Sample(atMs: 0)])
        let report = try ReceiptAnalyzer.analyze(noSensor, gpuTempFloorC: 12.5)
        XCTAssertNil(report.peakGPUTemperatureC)
        XCTAssertEqual(report.temperatureScreen, TemperatureScreen(floorC: 12.5, observedSamples: 0, excludedSamples: 0))
    }

    func testFloorInputCannotSilentlyFallBackToUnscreenedWhenInvalid() {
        let invalidFloors: [Double] = [.nan, .infinity, -.infinity, -273.16, 1000.01]
        for floor in invalidFloors {
            XCTAssertThrowsError(try ReceiptAnalyzer.analyze(fixture, gpuTempFloorC: floor)) {
                XCTAssertEqual($0 as? AnalysisError, .invalidTemperatureFloor)
            }
        }
    }

    func testExplicitTemperatureFloorDoesNotMakeInvalidSampleAcceptable() {
        let badSample = Capture(startMs: 0, endMs: 1, samples: [Sample(atMs: 0, gpuTempC: -.infinity)])
        XCTAssertThrowsError(try ReceiptAnalyzer.analyze(badSample, gpuTempFloorC: 10)) {
            XCTAssertEqual($0 as? AnalysisError, .invalidGPUTemperature)
        }
    }
}
