import Foundation
import XCTest
@testable import RenderReceiptCore

final class ReportTests: XCTestCase {
    private func receipt(
        power: Double? = 24.75,
        temperature: Double? = 64.4,
        swap: Int64? = 2_097_152,
        energy: Double? = 0.02516,
        coverage: Double = 0.6,
        measuredMs: Int64 = 3_000,
        durationMs: Int64 = 5_000,
        samples: Int = 8
    ) -> Receipt {
        Receipt(
            durationMs: durationMs,
            sampleCount: samples,
            peakGPUWatts: power,
            peakGPUTemperatureC: temperature,
            swapDeltaBytes: swap,
            pressureCounts: PressureCounts(normal: 5, warning: 2, critical: 1),
            energy: EnergySummary(
                wattHours: energy,
                coverageMs: measuredMs,
                coverageFraction: coverage,
                integratedIntervals: 3,
                skippedGaps: 2,
                skippedMissing: 1,
                maxGapMs: 1_500
            )
        )
    }

    private func json(_ value: Receipt) throws -> [String: Any] {
        let encoded = try ReceiptReport.json(value)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    }

    private func energy(_ value: Receipt) throws -> [String: Any] {
        try XCTUnwrap(json(value)["energy"] as? [String: Any])
    }

    func testJSONHasStableIdentifiableSchema() throws {
        let report = try json(receipt())
        XCTAssertEqual(report["schema_version"] as? Int, 1)
        XCTAssertEqual(report["time_basis"] as? String, "elapsed")
    }

    func testJSONIdentifiesMachineGPUAndNoAttribution() throws {
        let report = try json(receipt())
        XCTAssertEqual(report["scope"] as? String, "system_gpu")
        XCTAssertEqual(report["attributed_to_process"] as? Bool, false)
    }

    func testJSONSpecifiesTemperatureSource() throws {
        XCTAssertEqual(
            try json(receipt())["temperature_basis"] as? String,
            "source_reported_gpu_sensor"
        )
    }

    func testJSONOnlyHasKnownTopLevelKeys() throws {
        XCTAssertEqual(Set(try json(receipt()).keys), [
            "schema_version", "scope", "time_basis", "temperature_basis",
            "attributed_to_process", "duration_ms", "sample_count", "peak_gpu_watts",
            "peak_gpu_temperature_c", "swap_delta_bytes", "pressure_counts", "energy",
        ])
    }

    func testJSONPreservesNumericDurationAndCount() throws {
        let report = try json(receipt())
        XCTAssertEqual(report["duration_ms"] as? Int64, 5_000)
        XCTAssertEqual(report["sample_count"] as? Int, 8)
    }

    func testJSONPreservesFractionalPeaks() throws {
        let report = try json(receipt())
        XCTAssertEqual(report["peak_gpu_watts"] as? Double, 24.75)
        XCTAssertEqual(report["peak_gpu_temperature_c"] as? Double, 64.4)
    }

    func testJSONPreservesSignedSwapWithoutDisplayRounding() throws {
        XCTAssertEqual(try json(receipt(swap: -237_019))["swap_delta_bytes"] as? Int64, -237_019)
    }

    func testJSONPressureExposesCountsByLevel() throws {
        let report = try XCTUnwrap(json(receipt())["pressure_counts"] as? [String: Int])
        XCTAssertEqual(report, ["normal": 5, "warning": 2, "critical": 1])
    }

    func testJSONEnergyAmountAndCoverageAreSeparate() throws {
        let fields = try energy(receipt())
        XCTAssertEqual(fields["watt_hours"] as? Double, 0.02516)
        XCTAssertEqual(fields["coverage_ms"] as? Int64, 3_000)
        XCTAssertEqual(fields["coverage_fraction"] as? Double, 0.6)
    }

    func testJSONRecordsGapAndMissingCountsSeparately() throws {
        let fields = try energy(receipt())
        XCTAssertEqual(fields["integrated_intervals"] as? Int, 3)
        XCTAssertEqual(fields["skipped_gaps"] as? Int, 2)
        XCTAssertEqual(fields["skipped_missing"] as? Int, 1)
        XCTAssertEqual(fields["max_gap_ms"] as? Int64, 1_500)
    }

    func testJSONUsesExplicitNullForUnknownValues() throws {
        let value = receipt(power: nil, temperature: nil, swap: nil, energy: nil, coverage: 0)
        let report = try json(value)
        XCTAssertTrue(report["peak_gpu_watts"] is NSNull)
        XCTAssertTrue(report["peak_gpu_temperature_c"] is NSNull)
        XCTAssertTrue(report["swap_delta_bytes"] is NSNull)
        XCTAssertTrue(try energy(value)["watt_hours"] is NSNull)
    }

    func testJSONPreservesObservedZeroRatherThanMarkingItMissing() throws {
        let value = receipt(power: 0, temperature: 0, swap: 0, energy: 0, coverage: 0)
        let report = try json(value)
        XCTAssertEqual(report["peak_gpu_watts"] as? Double, 0)
        XCTAssertEqual(report["peak_gpu_temperature_c"] as? Double, 0)
        XCTAssertEqual(report["swap_delta_bytes"] as? Int64, 0)
        XCTAssertEqual(try energy(value)["watt_hours"] as? Double, 0)
    }

    func testJSONRejectsNonFiniteMeasurementsWithoutDroppingReceipt() throws {
        let value = receipt(power: .infinity, temperature: .nan, energy: -.infinity, coverage: .nan)
        let report = try json(value)
        XCTAssertTrue(report["peak_gpu_watts"] is NSNull)
        XCTAssertTrue(report["peak_gpu_temperature_c"] is NSNull)
        XCTAssertTrue(try energy(value)["watt_hours"] is NSNull)
        XCTAssertTrue(try energy(value)["coverage_fraction"] is NSNull)
    }

    func testJSONDoesNotEmitInvalidRangeFractionsOrEnergy() throws {
        XCTAssertTrue(try energy(receipt(energy: -1, coverage: 1.01))["watt_hours"] is NSNull)
        XCTAssertTrue(try energy(receipt(coverage: 1.01))["coverage_fraction"] is NSNull)
        XCTAssertTrue(try energy(receipt(coverage: -0.0001))["coverage_fraction"] is NSNull)
    }

    func testJSONAndHTMLAreDeterministicAcrossRepeatedRuns() throws {
        let value = receipt()
        XCTAssertEqual(try ReceiptReport.json(value), try ReceiptReport.json(value))
        XCTAssertEqual(ReceiptReport.html(value), ReceiptReport.html(value))
    }

    func testHTMLProvidesBasicAccessibleDocumentMetadata() {
        let page = ReceiptReport.html(receipt())
        XCTAssertTrue(page.hasPrefix("<!doctype html>"))
        XCTAssertTrue(page.contains("<html lang=\"en\">"))
        XCTAssertTrue(page.contains("<meta name=\"viewport\""))
        XCTAssertTrue(page.contains("<main>"))
        XCTAssertTrue(page.contains("<h1>GPU measurement receipt</h1>"))
    }

    func testHTMLOperatesOfflineWithoutResourcesOrExecutableScripts() {
        let page = ReceiptReport.html(receipt())
        for forbidden in ["<script", "<iframe", "<form ", "<link ", "src=", "href=", "https://", "http://", "@import"] {
            XCTAssertFalse(page.contains(forbidden), "unexpected resource: \(forbidden)")
        }
        XCTAssertTrue(page.contains("default-src 'none'"))
    }

    func testHTMLDisplaysElapsedWindowAndUnits() {
        let page = ReceiptReport.html(receipt())
        XCTAssertTrue(page.contains("Elapsed 5.00 s"))
        XCTAssertTrue(page.contains("8 samples"))
        XCTAssertTrue(page.contains("24.75 W"))
        XCTAssertTrue(page.contains("64.4 °C"))
        XCTAssertTrue(page.contains("0.0252 Wh"))
        XCTAssertTrue(page.contains("+2.00 MiB"))
    }

    func testHTMLDistinguishesZeroFromMissingSensors() {
        let unknown = ReceiptReport.html(receipt(power: nil, temperature: nil, swap: nil, energy: nil))
        XCTAssertEqual(unknown.components(separatedBy: ">Not available<").count - 1, 4)
        let zero = ReceiptReport.html(receipt(power: 0, temperature: 0, swap: 0, energy: 0))
        XCTAssertFalse(zero.contains(">Not available<"))
        XCTAssertTrue(zero.contains(">0.00 W<"))
        XCTAssertTrue(zero.contains(">0.0 °C<"))
        XCTAssertTrue(zero.contains(">0.0000 Wh<"))
        XCTAssertTrue(zero.contains(">0 B<"))
    }

    func testHTMLCoverageShowsTextAndAccessibleGauge() {
        let page = ReceiptReport.html(receipt())
        XCTAssertTrue(page.contains("60.0% of the elapsed window"))
        XCTAssertTrue(page.contains("3.00 s covered out of 5.00 s elapsed"))
        XCTAssertTrue(page.contains("aria-label=\"Energy measurements cover 60.0% of elapsed time.\""))
        XCTAssertTrue(page.contains("<rect width=\"6000.00\""))
    }

    func testHTMLUnknownCoverageIsNotDisplayedAsMeasuredZero() {
        let page = ReceiptReport.html(receipt(coverage: .nan))
        XCTAssertTrue(page.contains("Coverage unavailable"))
        XCTAssertTrue(page.contains("Energy measurement coverage is unavailable."))
        XCTAssertFalse(page.contains("Energy measurements cover 0.0%"))
    }

    func testHTMLKeepsTinyNonzeroValuesAndEscapesComparisonSign() {
        let page = ReceiptReport.html(receipt(energy: 0.00009, coverage: 0.0001))
        XCTAssertTrue(page.contains("&lt;0.0001 Wh"))
        XCTAssertTrue(page.contains("&lt;0.1% of the elapsed window"))
        XCTAssertTrue(page.contains("cover &lt;0.1%"))
        XCTAssertFalse(page.contains("<0.0001 Wh"))
        XCTAssertFalse(page.contains("<0.1% of"))
    }

    func testHTMLDoesNotRoundPartialCoverageToFull() {
        let page = ReceiptReport.html(receipt(coverage: 0.99991))
        XCTAssertTrue(page.contains("&gt;99.9% of the elapsed window"))
        XCTAssertFalse(page.contains("100.0% of the elapsed window"))
    }

    func testHTMLExplainsMeasurementGapsAndSensorLimits() {
        let page = ReceiptReport.html(receipt())
        XCTAssertTrue(page.contains("Skipped for long gaps"))
        XCTAssertTrue(page.contains("Skipped for missing power"))
        XCTAssertTrue(page.contains("Maximum allowed gap"))
        XCTAssertTrue(page.contains("not a timeline"))
        XCTAssertTrue(page.contains("not a hotspot"))
        XCTAssertTrue(page.contains("Averages stay averages."))
        XCTAssertTrue(page.contains("not a per-process attribution or a safety verdict"))
    }

    func testHTMLSafeForMinimumSignedSwapAndUsesCorrectSignedUnit() {
        let extreme = ReceiptReport.html(receipt(swap: .min))
        XCTAssertTrue(extreme.contains("−8589934592.00 GiB"))
        XCTAssertTrue(ReceiptReport.html(receipt(swap: -300)).contains("−300 B"))
        XCTAssertTrue(ReceiptReport.html(receipt(swap: 1_536)).contains("+1.50 KiB"))
    }

    func testHTMLDoesNotEquateMemoryPressureSamplesWithTime() {
        let page = ReceiptReport.html(receipt())
        XCTAssertTrue(page.contains("Counts of classified samples, not time spent at each level."))
        XCTAssertTrue(page.contains("<dd class=\"normal\">5</dd>"))
        XCTAssertTrue(page.contains("<dd class=\"warning\">2</dd>"))
        XCTAssertTrue(page.contains("<dd class=\"critical\">1</dd>"))
        XCTAssertTrue(page.contains("not bytes written"))
    }
}

