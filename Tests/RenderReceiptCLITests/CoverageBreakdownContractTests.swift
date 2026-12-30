import Foundation
import XCTest
@testable import RenderReceiptCLI

final class CoverageBreakdownContractTests: XCTestCase {
    private struct Output {
        let status: Int32
        let data: Data
        let error: Data
    }

    private func executable() throws -> URL {
        let fm = FileManager.default
        if let forced = ProcessInfo.processInfo.environment["RENDER_RECEIPT_TEST_BINARY"],
           fm.isExecutableFile(atPath: forced) {
            return URL(fileURLWithPath: forced)
        }
        let sourceRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let roots = [
            URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent(),
            Bundle(for: CoverageBreakdownContractTests.self).bundleURL,
            sourceRoot.appendingPathComponent(".build/debug"),
        ]
        for root in roots {
            var dir = root
            for _ in 0..<6 {
                let candidate = dir.appendingPathComponent("render-receipt")
                if fm.isExecutableFile(atPath: candidate.path) { return candidate }
                dir.deleteLastPathComponent()
            }
        }
        throw NSError(domain: "CoverageBreakdownContractTests", code: 1)
    }

    private func run(_ args: [String], input: String? = nil) throws -> Output {
        // File-backed stdout/stderr avoid pipe capacity deadlocks for HTML.
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("coverage-" + UUID().uuidString)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: directory) }
        let stdout = directory.appendingPathComponent("stdout")
        let stderr = directory.appendingPathComponent("stderr")
        let stdin = directory.appendingPathComponent("stdin")
        try Data().write(to: stdout)
        try Data().write(to: stderr)
        try Data((input ?? "").utf8).write(to: stdin)
        let outHandle = try FileHandle(forWritingTo: stdout)
        defer { try? outHandle.close() }
        let errHandle = try FileHandle(forWritingTo: stderr)
        defer { try? errHandle.close() }
        let inHandle = try FileHandle(forReadingFrom: stdin)
        defer { try? inHandle.close() }
        let child = Process()
        child.executableURL = try executable()
        child.arguments = args
        child.standardInput = inHandle
        child.standardOutput = outHandle
        child.standardError = errHandle
        try child.run()
        child.waitUntilExit()
        return Output(status: child.terminationStatus, data: try Data(contentsOf: stdout),
                      error: try Data(contentsOf: stderr))
    }

    private func json(_ output: Output) throws -> [String: Any] {
        XCTAssertEqual(output.status, 0, String(decoding: output.error, as: UTF8.self))
        XCTAssertTrue(output.error.isEmpty)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: output.data) as? [String: Any])
    }

    func testFlagIsOptionalAndMayAppearBeforeValueOptions() throws {
        guard case .run(let defaultOptions) = try Options.parse(["--demo"]),
              case .run(let enabled) = try Options.parse(["--demo", "--coverage-breakdown", "--output", "html"])
        else { return XCTFail("Expected run options") }
        XCTAssertFalse(defaultOptions.includeCoverageBreakdown)
        XCTAssertTrue(enabled.includeCoverageBreakdown)
        XCTAssertEqual(enabled.output, .html)
        XCTAssertThrowsError(try Options.parse(["--demo", "--coverage-breakdown", "--coverage-breakdown"]))
        XCTAssertThrowsError(try Options.parse(["--demo", "--coverage-breakdown", "true"]))
        let duplicate = try run(["--demo", "--coverage-breakdown", "--coverage-breakdown"])
        XCTAssertEqual(duplicate.status, 2)
        XCTAssertTrue(duplicate.data.isEmpty)
    }

    func testDemoChangesOnlyTheOptInJSONSectionAtBothGapLimits() throws {
        for (limit, integrated, longGap) in [(2_000, 3_000, 3_000), (3_000, 6_000, 0)] {
            let args = ["--demo", "--max-gap-ms", String(limit)]
            let plain = try json(run(args))
            var expanded = try json(run(args + ["--coverage-breakdown"]))
            XCTAssertNil(plain["coverage_breakdown"])
            XCTAssertEqual(expanded.removeValue(forKey: "coverage_breakdown") as? [String: Int],
                           ["integrated_ms": integrated, "long_gap_ms": longGap,
                            "missing_power_ms": 2_000, "uncovered_edge_ms": 0])
            XCTAssertEqual(try JSONSerialization.data(withJSONObject: plain, options: [.sortedKeys]),
                           try JSONSerialization.data(withJSONObject: expanded, options: [.sortedKeys]))
        }
    }

    func testNoInWindowSamplesDoesNotInventCoverage() throws {
        let capture = """
        {"schema_version":1,"format":"renderreceipt","render_start_ms":2000,"render_end_ms":3000}
        {"at_ms":0,"gpu_watts":10}
        {"at_ms":1000,"gpu_watts":20}
        """ + "\n"
        let report = try json(run(["-", "--coverage-breakdown"], input: capture))
        XCTAssertEqual(report["sample_count"] as? Int, 0)
        XCTAssertEqual(report["coverage_breakdown"] as? [String: Int],
                       ["integrated_ms": 0, "long_gap_ms": 0, "missing_power_ms": 0, "uncovered_edge_ms": 1_000])
        let energy = try XCTUnwrap(report["energy"] as? [String: Any])
        XCTAssertTrue(energy["watt_hours"] is NSNull)
    }

    func testHTMLDisplaysExactDurationsOnlyWithFlagAndStaysOffline() throws {
        let plain = try run(["--demo", "--output", "html"])
        let expanded = try run(["--demo", "--output", "html", "--coverage-breakdown"])
        XCTAssertEqual(plain.status, 0)
        XCTAssertEqual(expanded.status, 0)
        let before = String(decoding: plain.data, as: UTF8.self)
        let after = String(decoding: expanded.data, as: UTF8.self)
        XCTAssertFalse(before.contains("Elapsed coverage breakdown"))
        XCTAssertTrue(after.contains("Elapsed coverage breakdown"))
        XCTAssertTrue(after.contains("<dt>Integrated</dt><dd>3000 ms</dd>"))
        XCTAssertTrue(after.contains("<dt>Long gaps</dt><dd>3000 ms</dd>"))
        XCTAssertTrue(after.contains("<dt>Missing power</dt><dd>2000 ms</dd>"))
        XCTAssertTrue(after.contains("<dt>Uncovered edges</dt><dd>0 ms</dd>"))
        XCTAssertTrue(after.contains("not time spent rendering or a safety score"))
        XCTAssertTrue(after.contains("Content-Security-Policy"))
        XCTAssertFalse(after.contains("<script"))
    }

    func testSampleAvailabilityFlagDoesNotChangeDefaultReportOrCoverageBreakdown() throws {
        let args = ["--demo", "--coverage-breakdown"]
        let before = try json(run(args))
        var expanded = try json(run(args + ["--sample-availability"]))
        XCTAssertNil(before["sample_availability"])
        let counts = try XCTUnwrap(expanded.removeValue(forKey: "sample_availability") as? [String: Any])
        XCTAssertEqual(counts["gpu_watts"] as? [String: Int], ["present_samples": 4, "missing_samples": 1])
        XCTAssertEqual(counts["gpu_temperature_c"] as? [String: Int], ["present_samples": 5, "missing_samples": 0])
        XCTAssertEqual(counts["memory_pressure"] as? [String: Int], ["present_samples": 5, "missing_samples": 0])
        XCTAssertEqual(counts["swap_bytes"] as? [String: Int], ["present_samples": 4, "missing_samples": 1])
        XCTAssertNil(counts["temperature_excluded_samples"])
        XCTAssertEqual(try JSONSerialization.data(withJSONObject: before, options: [.sortedKeys]),
                       try JSONSerialization.data(withJSONObject: expanded, options: [.sortedKeys]))
        let duplicate = try run(["--demo", "--sample-availability", "--sample-availability"])
        XCTAssertEqual(duplicate.status, 2)
        XCTAssertTrue(duplicate.data.isEmpty)
    }

    func testSampleAvailabilityDistinguishesZeroMissingAndScreenedTemperatures() throws {
        let capture = """
        {"schema_version":1,"format":"renderreceipt","render_start_ms":0,"render_end_ms":2000}
        {"at_ms":0,"gpu_watts":0,"gpu_temp_c":0,"memory_pressure":"normal","swap_bytes":0}
        {"at_ms":1000,"gpu_watts":20,"gpu_temp_c":72}
        {"at_ms":2000,"gpu_watts":null,"gpu_temp_c":null,"swap_bytes":64}
        """ + "\n"
        let args = ["-", "--gpu-temp-floor-c", "10"]
        let plain = try json(run(args, input: capture))
        var expanded = try json(run(args + ["--sample-availability"], input: capture))
        let counts = try XCTUnwrap(expanded.removeValue(forKey: "sample_availability") as? [String: Any])
        XCTAssertEqual(counts["gpu_watts"] as? [String: Int], ["present_samples": 2, "missing_samples": 1])
        XCTAssertEqual(counts["gpu_temperature_c"] as? [String: Int], ["present_samples": 2, "missing_samples": 1])
        XCTAssertEqual(counts["memory_pressure"] as? [String: Int], ["present_samples": 1, "missing_samples": 2])
        XCTAssertEqual(counts["swap_bytes"] as? [String: Int], ["present_samples": 2, "missing_samples": 1])
        XCTAssertEqual(counts["temperature_excluded_samples"] as? Int, 1)
        XCTAssertEqual(try JSONSerialization.data(withJSONObject: plain, options: [.sortedKeys]),
                       try JSONSerialization.data(withJSONObject: expanded, options: [.sortedKeys]))
        let ordinaryHTML = try run(args + ["--output", "html"], input: capture)
        let newHTML = try run(args + ["--output", "html", "--sample-availability"], input: capture)
        XCTAssertEqual(newHTML.status, 0)
        let html = String(decoding: newHTML.data, as: UTF8.self)
        XCTAssertFalse(String(decoding: ordinaryHTML.data, as: UTF8.self).contains("In-window sample availability"))
        XCTAssertTrue(html.contains("In-window sample availability"))
        XCTAssertTrue(html.contains("<dt>GPU temperature</dt><dd>2 present / 1 missing</dd>"))
        XCTAssertTrue(html.contains("excluded 1 of the present temperature samples"))
        XCTAssertTrue(html.contains("not duration coverage"))
        XCTAssertTrue(html.contains("Content-Security-Policy"))
        XCTAssertFalse(html.contains("<script"))
    }

}
