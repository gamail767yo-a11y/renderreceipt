import Foundation
import XCTest

final class CLIContractTests: XCTestCase {
    private struct Invocation {
        var status: Int32
        var stdout: Data
        var stderr: Data
    }

    private var sourceRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func fixture(_ name: String) -> URL {
        sourceRoot.appendingPathComponent("fixtures").appendingPathComponent(name + ".ndjson")
    }

    private func executable() throws -> URL {
        let file = FileManager.default
        let forced = ProcessInfo.processInfo.environment["RENDER_RECEIPT_TEST_BINARY"]
        if let forced, file.isExecutableFile(atPath: forced) { return URL(fileURLWithPath: forced) }
        let starts = [
            URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent(),
            Bundle(for: CLIContractTests.self).bundleURL,
            sourceRoot.appendingPathComponent(".build/debug"),
        ]
        for root in starts {
            var dir = root
            for _ in 0..<6 {
                let candidate = dir.appendingPathComponent("render-receipt")
                if file.isExecutableFile(atPath: candidate.path) { return candidate }
                dir.deleteLastPathComponent()
            }
        }
        throw NSError(domain: "CLIContractTests", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "Cannot locate the built render-receipt executable."])
    }

    private func run(_ args: [String], stdin supplied: Data = Data()) throws -> Invocation {
        let child = Process()
        child.executableURL = try executable()
        child.arguments = args
        let input = Pipe()
        let out = Pipe()
        let err = Pipe()
        child.standardInput = input
        child.standardOutput = out
        child.standardError = err
        try child.run()
        try input.fileHandleForWriting.write(contentsOf: supplied)
        try input.fileHandleForWriting.close()
        // The test CLI emits reports under 8 KiB for every synthetic input here.
        let stdout = out.fileHandleForReading.readDataToEndOfFile()
        let stderr = err.fileHandleForReading.readDataToEndOfFile()
        child.waitUntilExit()
        return Invocation(status: child.terminationStatus, stdout: stdout, stderr: stderr)
    }

    private func json(_ invocation: Invocation) throws -> [String: Any] {
        XCTAssertEqual(invocation.status, 0, String(decoding: invocation.stderr, as: UTF8.self))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: invocation.stdout) as? [String: Any])
    }

    private func partial() throws -> [String: Any] {
        try json(run([fixture("partial").path]))
    }

    private func energy(_ report: [String: Any]) throws -> [String: Any] {
        try XCTUnwrap(report["energy"] as? [String: Any])
    }

    func testVersionAndHelpIdentifyTheDevelopmentSource() throws {
        let version = try run(["--version"])
        let help = try run(["--help"])
        XCTAssertEqual(version.status, 0)
        XCTAssertEqual(help.status, 0)
        XCTAssertEqual(String(decoding: version.stdout, as: UTF8.self), "render-receipt 0.3.0\n")
        let usage = String(decoding: help.stdout, as: UTF8.self)
        XCTAssertTrue(usage.contains("RenderReceipt 0.3.0"))
        XCTAssertTrue(usage.contains("--coverage-breakdown"))
        XCTAssertTrue(usage.contains("--sample-availability"))
    }

    func testConsumerDemoProducesTheSameReceiptAsItsPackagedFixture() throws {
        let bundled = try run(["--demo"])
        let passed = try run([fixture("partial").path, "--format", "ndjson"])
        XCTAssertEqual(bundled.status, 0)
        XCTAssertEqual(passed.status, 0)
        XCTAssertEqual(bundled.stdout, passed.stdout)
    }

    func testStdinAndFileProduceSamePathFreeReceipt() throws {
        let fromFile = try run([fixture("full").path])
        let fromPipe = try run(["-"], stdin: Data(contentsOf: fixture("full")))
        XCTAssertEqual(fromFile.status, 0)
        XCTAssertEqual(fromPipe.status, 0)
        XCTAssertEqual(fromFile.stdout, fromPipe.stdout)
        XCTAssertFalse(String(decoding: fromFile.stdout, as: UTF8.self).contains(fixture("full").path))
    }

    func testEquivalentCSVAndNDJSONReportsAcrossCoverageAndMissingReadings() throws {
        let cases: [(String, String, Int, Double?)] = [
            ("partial", "2000", 3000, 105.0),
            ("partial", "3000", 6000, 375.0),
            ("unavailable", "2000", 0, nil)
        ]
        for (name, gap, coveredMs, joules) in cases {
            let ndjson = fixture(name)
            let csv = ndjson.deletingPathExtension().appendingPathExtension("csv")
            let original = try run([ndjson.path, "--format", "ndjson", "--max-gap-ms", gap])
            let converted = try run([csv.path, "--format", "csv", "--max-gap-ms", gap])
            let originalReport = try json(original)
            let convertedReport = try json(converted)
            XCTAssertEqual(original.stdout, converted.stdout, "\(name) / gap \(gap)")
            for report in [originalReport, convertedReport] {
                let measurement = try energy(report)
                XCTAssertEqual(measurement["coverage_ms"] as? Int, coveredMs)
                let duration = try XCTUnwrap(report["duration_ms"] as? Int)
                XCTAssertEqual(try XCTUnwrap(measurement["coverage_fraction"] as? Double),
                               Double(coveredMs) / Double(duration), accuracy: 1e-10)
                if let joules {
                    XCTAssertEqual(try XCTUnwrap(measurement["watt_hours"] as? Double),
                                   joules / 3600.0, accuracy: 1e-10)
                } else {
                    XCTAssertTrue(measurement["watt_hours"] is NSNull)
                    XCTAssertTrue(report["peak_gpu_watts"] is NSNull)
                    XCTAssertTrue(report["swap_delta_bytes"] is NSNull)
                    XCTAssertEqual(report["peak_gpu_temperature_c"] as? Double, 72)
                }
            }
        }
    }

    func testMacmonInputAndNormalizedInputHaveSameReceipt() throws {
        let machine = try run([fixture("macmon-partial").path, "--format", "macmon-pipe",
                               "--render-start-ms", "1797724801000", "--render-end-ms", "1797724809000"])
        let normalized = try run([fixture("partial").path])
        XCTAssertEqual(machine.status, 0, String(decoding: machine.stderr, as: UTF8.self))
        XCTAssertEqual(normalized.status, 0)
        XCTAssertEqual(machine.stdout, normalized.stdout)
        XCTAssertFalse(String(decoding: machine.stdout, as: UTF8.self).contains("SYNTHETIC_EXTRA_TEST_METADATA"))
    }

    func testMacmonCLIRefusesToGuessUnspecifiedRenderBounds() throws {
        let inv = try run([fixture("macmon-partial").path, "--format", "macmon-pipe"])
        XCTAssertEqual(inv.status, 2)
        XCTAssertTrue(inv.stdout.isEmpty)
    }

    func testReportExplicitlyRejectsProcessAttribution() throws {
        let report = try partial()
        XCTAssertEqual(report["scope"] as? String, "system_gpu")
        XCTAssertEqual(report["attributed_to_process"] as? Bool, false)
        XCTAssertEqual(report["time_basis"] as? String, "elapsed")
        XCTAssertEqual(report["temperature_basis"] as? String, "source_reported_gpu_sensor")
    }

    func testCoveredEnergyHasTheAnalyticalPartialAreaAndCoverage() throws {
        let measurement = try energy(partial())
        // Under 0..2000 ms the eligible 1000..2000 slice contributes 25 J.
        // 2000..4000 contributes (30 W + 50 W) / 2 * 2 s = 80 J.
        XCTAssertEqual(try XCTUnwrap(measurement["watt_hours"] as? Double), 105.0 / 3600, accuracy: 1e-10)
        XCTAssertEqual(measurement["coverage_ms"] as? Int, 3000)
        XCTAssertEqual(try XCTUnwrap(measurement["coverage_fraction"] as? Double), 3.0 / 8.0, accuracy: 1e-10)
        XCTAssertEqual(measurement["integrated_intervals"] as? Int, 2)
    }

    func testOutOfWindowHotterAndHigherPowerSamplesDoNotBecomePeaks() throws {
        let report = try partial()
        XCTAssertEqual(report["sample_count"] as? Int, 5)
        XCTAssertEqual(report["duration_ms"] as? Int, 8000)
        XCTAssertEqual(report["peak_gpu_watts"] as? Double, 110)
        XCTAssertEqual(report["peak_gpu_temperature_c"] as? Double, 72)
    }

    func testPressureAndSwapUseInWindowSamplesOnly() throws {
        let report = try partial()
        XCTAssertEqual(report["pressure_counts"] as? [String: Int], ["normal": 3, "warning": 2, "critical": 0])
        XCTAssertEqual(report["swap_delta_bytes"] as? Int, 5120)
    }

    func testOutOfWindowIntervalsAreNotCountedAsMissingOrGaps() throws {
        let measurement = try energy(partial())
        XCTAssertEqual(measurement["skipped_missing"] as? Int, 2)
        XCTAssertEqual(measurement["skipped_gaps"] as? Int, 1)
        XCTAssertEqual(measurement["max_gap_ms"] as? Int, 2000)
    }

    func testLargerGapAllowanceChangesCoverageAndNotMeasuredPeak() throws {
        let receipt = try json(run([fixture("partial").path, "--max-gap-ms", "3000"]))
        let measurement = try energy(receipt)
        // Additional 6000..9000ms trapezoid: (70 W + 110 W) / 2 * 3 s = 270 J.
        XCTAssertEqual(try XCTUnwrap(measurement["watt_hours"] as? Double), 375.0 / 3600, accuracy: 1e-10)
        XCTAssertEqual(measurement["coverage_ms"] as? Int, 6000)
        XCTAssertEqual(measurement["integrated_intervals"] as? Int, 3)
        XCTAssertEqual(measurement["skipped_gaps"] as? Int, 0)
        XCTAssertEqual(receipt["peak_gpu_watts"] as? Double, 110)
    }

    func testFullWindowIsClippedAtBothEdges() throws {
        let receipt = try json(run([fixture("full").path]))
        let measurement = try energy(receipt)
        // 10→20 W for 1 s plus 20→30 W for 1 s gives 40 J.
        XCTAssertEqual(try XCTUnwrap(measurement["watt_hours"] as? Double), 40.0 / 3600, accuracy: 1e-10)
        XCTAssertEqual(measurement["coverage_ms"] as? Int, 2000)
        XCTAssertEqual(measurement["coverage_fraction"] as? Double, 1)
        XCTAssertEqual(receipt["sample_count"] as? Int, 1)
    }

    func testMissingCoverageAndSingleSwapReadingStayUnknown() throws {
        let receipt = try json(run([fixture("unavailable").path]))
        let measurement = try energy(receipt)
        XCTAssertTrue(measurement["watt_hours"] is NSNull)
        XCTAssertEqual(measurement["coverage_ms"] as? Int, 0)
        XCTAssertEqual(measurement["coverage_fraction"] as? Double, 0)
        XCTAssertEqual(measurement["integrated_intervals"] as? Int, 0)
        XCTAssertEqual(measurement["skipped_missing"] as? Int, 2)
        XCTAssertTrue(receipt["peak_gpu_watts"] is NSNull)
        XCTAssertTrue(receipt["swap_delta_bytes"] is NSNull)
        XCTAssertEqual(receipt["peak_gpu_temperature_c"] as? Double, 72)
    }

    func testHTMLNamesTheCoverageAndDoesNotLoadRemoteScripts() throws {
        let inv = try run([fixture("unavailable").path, "--output", "html"])
        XCTAssertEqual(inv.status, 0)
        let html = String(decoding: inv.stdout, as: UTF8.self)
        XCTAssertTrue(html.contains("Measurement coverage"))
        XCTAssertTrue(html.contains("Not available"))
        XCTAssertTrue(html.contains("Content-Security-Policy"))
        XCTAssertFalse(html.contains("<script"))
    }

    func testMalformedRecordCannotProduceAPartialReceiptOrEchoPrivateText() throws {
        var trace = try Data(contentsOf: fixture("full"))
        trace.append(Data("{\"PRIVATE_FIXTURE_SENTINEL\": broken}\n".utf8))
        let inv = try run(["-"], stdin: trace)
        XCTAssertNotEqual(inv.status, 0)
        XCTAssertTrue(inv.stdout.isEmpty)
        XCTAssertFalse(String(decoding: inv.stderr, as: UTF8.self).contains("PRIVATE_FIXTURE_SENTINEL"))
    }

    func testTemperatureFloorProducesUnknownRatherThanZeroWhenAllPresentReadingsAreExcluded() throws {
        let receipt = try json(run([fixture("temperature-sentinel").path, "--gpu-temp-floor-c", "10"]))
        XCTAssertTrue(receipt["peak_gpu_temperature_c"] is NSNull)
        let screen = try XCTUnwrap(receipt["temperature_screen"] as? [String: Double])
        XCTAssertEqual(screen, ["exclude_at_or_below_c": 10, "observed_samples": 2, "excluded_samples": 2])
        XCTAssertEqual(receipt["sample_count"] as? Int, 3)
    }

    func testTemperatureScreenDoesNotChangeOtherMeasurementsAndIsOptIn() throws {
        let baseline = try json(run([fixture("temperature-sentinel").path]))
        let screened = try json(run([fixture("temperature-sentinel").path, "--gpu-temp-floor-c", "10"]))
        XCTAssertEqual(baseline["peak_gpu_temperature_c"] as? Double, 10)
        XCTAssertNil(baseline["temperature_screen"])
        XCTAssertEqual(try energy(baseline) as NSDictionary, try energy(screened) as NSDictionary)
        XCTAssertEqual(screened["peak_gpu_watts"] as? Double, 30)
        XCTAssertEqual(screened["swap_delta_bytes"] as? Int, 128)
    }

    func testTemperatureScreenIsVisibleInHTMLWithAnExplicitNonEnergyScope() throws {
        let result = try run([fixture("temperature-sentinel").path, "--gpu-temp-floor-c", "10", "--output", "html"])
        XCTAssertEqual(result.status, 0)
        let html = String(decoding: result.stdout, as: UTF8.self)
        XCTAssertTrue(html.contains("excluded 2 of 2 present in-window readings at or below 10.0 °C"))
        XCTAssertTrue(html.contains("Power and energy were not screened"))
    }

    func testNativeShapedInputAlsoHandlesLegacyLowTemperatureWithoutInferringMissingPower() throws {
        let native = """
        {"timestamp":"1970-01-01T00:00:00Z","gpu_power":10,"temp":{"gpu_temp_avg":2.4}}
        {"timestamp":"1970-01-01T00:00:01Z","gpu_power":20,"temp":{"gpu_temp_avg":11}}
        """
        let receipt = try json(run(["-", "--format", "macmon-pipe", "--render-start-ms", "0",
                                    "--render-end-ms", "1000", "--gpu-temp-floor-c", "10"], stdin: Data(native.utf8)))
        XCTAssertEqual(receipt["peak_gpu_temperature_c"] as? Double, 11)
        XCTAssertEqual((receipt["temperature_screen"] as? [String: Double])?["excluded_samples"], 1)
        XCTAssertEqual(try XCTUnwrap(energy(receipt)["watt_hours"] as? Double), 15.0 / 3600.0, accuracy: 1e-10)
    }

    func testInvalidTemperatureFloorRefusesBeforeReporting() throws {
        for invalid in ["nan", "infinity", "-274", "1001", "invalid-synthetic-floor"] {
            let result = try run(["--demo", "--gpu-temp-floor-c", invalid])
            XCTAssertEqual(result.status, 2)
            XCTAssertTrue(result.stdout.isEmpty)
            XCTAssertFalse(String(decoding: result.stderr, as: UTF8.self).contains(invalid))
        }
    }
}
