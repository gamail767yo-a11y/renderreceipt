import XCTest
import Foundation
@testable import RenderReceiptCore

final class CaptureParserTests: XCTestCase {
    private let header = #"{"schema_version":1,"format":"renderreceipt","render_start_ms":1000,"render_end_ms":5000}"#
    private let columns = "at_ms,gpu_watts,gpu_temp_c,memory_pressure,swap_bytes"
    private func bytes(_ text: String) -> Data { Data(text.utf8) }
    private func trace(_ lines: String...) -> Data { bytes(([header] + lines).joined(separator: "\n")) }
    private func csv(_ lines: String...) -> Data { bytes((["renderreceipt,1,1000,5000", columns] + lines).joined(separator: "\n")) }
    private func expect(_ type: CaptureParseError.Kind, _ row: Int? = nil, operation: () throws -> Capture) {
        XCTAssertThrowsError(try operation()) { error in
            XCTAssertEqual((error as? CaptureParseError)?.kind, type)
            if let row { XCTAssertEqual((error as? CaptureParseError)?.row, row) }
            XCTAssertFalse(String(describing: error).contains("DO_NOT_ECHO_PRIVATE"))
        }
    }

    func testNDJSONPreservesRenderBoundsAndAllFourUnits() throws {
        let result = try CaptureParser.parse(trace(#"{"at_ms":1234,"gpu_watts":15.25,"gpu_temp_c":67.2,"memory_pressure":"warning","swap_bytes":1048576}"#))
        XCTAssertEqual(result.startMs, 1000)
        XCTAssertEqual(result.endMs, 5000)
        XCTAssertEqual(result.samples, [Sample(atMs:1234, gpuWatts:15.25, gpuTempC:67.2, memoryPressure:.warning, swapBytes:1048576)])
    }
    func testSamplesBeforeAndAfterRenderAreNotDiscardedByParser() throws {
        let result = try CaptureParser.parse(trace(#"{"at_ms":5}"#, #"{"at_ms":9000}"#))
        XCTAssertEqual(result.samples.map(\.atMs), [5, 9000])
    }
    func testNullMetricsRemainNilAndZeroIsRealTelemetry() throws {
        let result = try CaptureParser.parse(trace(
            #"{"at_ms":1000,"gpu_watts":null,"gpu_temp_c":null,"memory_pressure":null,"swap_bytes":null}"#,
            #"{"at_ms":1001,"gpu_watts":0,"gpu_temp_c":0,"memory_pressure":"normal","swap_bytes":0}"#))
        XCTAssertEqual(result.samples[0], Sample(atMs:1000))
        XCTAssertEqual(result.samples[1], Sample(atMs:1001, gpuWatts:0, gpuTempC:0, memoryPressure:.normal, swapBytes:0))
    }
    func testBlankLinesAndWindowsDelimitersAccepted() throws {
        let result = try CaptureParser.parse(bytes(" \t\r\n" + header + "\r\n\r\n" + #"{"at_ms":1100}"# + "\r\n"))
        XCTAssertEqual(result.samples.first?.atMs, 1100)
    }
    func testMissingHeaderAndHeaderOnlyDiffer() {
        expect(.malformedHeader) { try CaptureParser.parse(Data()) }
        expect(.noSamples) { try CaptureParser.parse(bytes(header)) }
    }
    func testWrongVersionIsDistinctFromBrokenHeader() {
        expect(.unknownVersion, 1) {
            try CaptureParser.parse(bytes(header.replacingOccurrences(of:#""schema_version":1"#, with:#""schema_version":2"#)))
        }
        expect(.malformedHeader, 1) { try CaptureParser.parse(bytes(#"{"format":"DO_NOT_ECHO_PRIVATE"}"#)) }
    }
    func testWrongFormatDoesNotFallBackSilently() {
        expect(.malformedHeader, 1) {
            try CaptureParser.parse(bytes(header.replacingOccurrences(of:"renderreceipt", with:"DO_NOT_ECHO_PRIVATE")))
        }
    }
    func testReverseRenderWindowFailsBeforeSamples() {
        expect(.invalidWindow, 1) {
            try CaptureParser.parse(bytes(header.replacingOccurrences(of:"5000", with:"999")))
        }
    }
    func testZeroDurationWindowFails() {
        expect(.invalidWindow, 1) {
            try CaptureParser.parse(bytes(header.replacingOccurrences(of:"5000", with:"1000")))
        }
    }
    func testDuplicateAndReverseClockFailInsteadOfSorting() {
        expect(.outOfOrder, 3) { try CaptureParser.parse(trace(#"{"at_ms":1}"#, #"{"at_ms":1}"#)) }
        expect(.outOfOrder, 3) { try CaptureParser.parse(trace(#"{"at_ms":2}"#, #"{"at_ms":1}"#)) }
    }
    func testBooleanTimestampCannotBeNumericOne() {
        expect(.invalidTimestamp, 2) { try CaptureParser.parse(trace(#"{"at_ms":true}"#)) }
    }
    func testFractionalAndOversizedTimestampsRejected() {
        expect(.invalidTimestamp, 2) { try CaptureParser.parse(trace(#"{"at_ms":1000.5}"#)) }
        expect(.invalidTimestamp, 2) { try CaptureParser.parse(trace(#"{"at_ms":9007199254740992}"#)) }
    }
    func testKnownBadMetricUnitsNotSilentlyIgnored() {
        expect(.invalidMetric, 2) { try CaptureParser.parse(trace(#"{"at_ms":0,"gpu_temp_f":200}"#)) }
        expect(.invalidMetric, 2) { try CaptureParser.parse(trace(#"{"at_ms":0,"swap_mib":1}"#)) }
    }
    func testNegativePowerAndSwapRejected() {
        expect(.invalidMetric, 2) { try CaptureParser.parse(trace(#"{"at_ms":0,"gpu_watts":-1}"#)) }
        expect(.invalidMetric, 2) { try CaptureParser.parse(trace(#"{"at_ms":0,"swap_bytes":-1}"#)) }
    }
    func testNegativeCelsiusPhysicalAndMissingValuesAreDifferent() throws {
        let result = try CaptureParser.parse(trace(#"{"at_ms":1100,"gpu_temp_c":-15.5}"#))
        XCTAssertEqual(result.samples.first?.gpuTempC, -15.5)
        expect(.invalidMetric, 2) { try CaptureParser.parse(trace(#"{"at_ms":0,"gpu_temp_c":-300}"#)) }
    }
    func testUnknownPressureStateDoesNotGetDowngradedToNormal() {
        expect(.invalidMetric, 2) { try CaptureParser.parse(trace(#"{"at_ms":0,"memory_pressure":"DO_NOT_ECHO_PRIVATE"}"#)) }
    }
    func testReportsInvalidSyntaxWithoutLeakingTheSourceLine() {
        expect(.malformedJSON, 3) { try CaptureParser.parse(trace(" ", #"{"at_ms":"DO_NOT_ECHO_PRIVATE"!!!"#)) }
    }
    func testDuplicateKeysIncludingEscapedEquivalentFail() {
        expect(.duplicateKey, 2) { try CaptureParser.parse(trace(#"{"at_ms":1,"at_\u006ds":2}"#)) }
    }
    func testNestingDepthIsBoundedBeforeFoundationParsing() {
        let record = #"{"at_ms":1,"other":"# + String(repeating:"[", count:70) + "0" + String(repeating:"]", count:70) + "}"
        expect(.malformedJSON, 2) { try CaptureParser.parse(trace(record)) }
    }
    func testRowAndEntireInputLimitsApplyBeforeMaterializingSamples() {
        let large = String(repeating:" ", count:CaptureParser.maxRowBytes + 1)
        expect(.rowTooLarge, 2) { try CaptureParser.parse(trace(large)) }
        expect(.inputTooLarge) { try CaptureParser.parse(Data(repeating:32,count:CaptureParser.maxInputBytes+1)) }
    }
    func testBlankRowsCannotAvoidThePhysicalLineLimit() {
        let input = bytes(String(repeating:"\n", count: CaptureParser.maxPhysicalRows + 1) + header)
        expect(.tooManyRows, CaptureParser.maxPhysicalRows + 1) { try CaptureParser.parse(input) }
    }
    func testCSVSameCaptureAsNDJSONWithBlankFields() throws {
        let comma = try CaptureParser.parse(csv("1100,20.5,,warning,0", "2200,,66.2,,1024"), format:.csv)
        let json = try CaptureParser.parse(trace(
            #"{"at_ms":1100,"gpu_watts":20.5,"memory_pressure":"warning","swap_bytes":0}"#,
            #"{"at_ms":2200,"gpu_temp_c":66.2,"swap_bytes":1024}"#))
        XCTAssertEqual(comma, json)
    }
    func testCSVWrongColumnNamesDoNotAllowAssumedUnits() {
        expect(.malformedCSV, 2) {
            try CaptureParser.parse(bytes("renderreceipt,1,1000,5000\nat_ms,gpu_kw,gpu_temp_c,memory_pressure,swap_bytes\n1000,1,,,0"), format:.csv)
        }
    }
    func testCSVHasExactArityAndNoQuotedCells() {
        expect(.malformedCSV, 3) { try CaptureParser.parse(csv("1000,20,50,normal"), format:.csv) }
        expect(.malformedCSV, 3) { try CaptureParser.parse(csv(#"1000,"20",50,normal,0"#), format:.csv) }
    }
    func testCSVRejectsNonfiniteNumericSpellings() {
        expect(.invalidMetric, 3) { try CaptureParser.parse(csv("1000,nan,,,0"), format:.csv) }
        expect(.invalidMetric, 3) { try CaptureParser.parse(csv("1000,,inf,,0"), format:.csv) }
    }
    func testCSVUnsupportedVersionIsExplicit() {
        expect(.unknownVersion, 1) { try CaptureParser.parse(bytes("renderreceipt,5,1000,5000"), format:.csv) }
    }
    func testMacmonTimestampFractionAndUnitsFromPublicSchema() throws {
        let capture = try CaptureParser.parseMacmonPipe(bytes(#"{"timestamp":"1970-01-01T00:00:02.123456+00:00","gpu_power":16.75,"temp":{"cpu_temp_avg":70,"gpu_temp_avg":82},"memory":{"swap_usage":1048576,"pressure_level":2},"chip_power":60,"secret_extra":"DO_NOT_ECHO_PRIVATE"}"#),
            startMs:1000, endMs:5000)
        XCTAssertEqual(capture.samples, [Sample(atMs:2123,gpuWatts:16.75,gpuTempC:82,memoryPressure:.critical,swapBytes:1048576)])
    }
    func testMacmonRequiresCallerWindowAndAValidZone() {
        let sample = bytes(#"{"timestamp":"1970-01-01T00:00:03.005"}"#)
        expect(.invalidWindow) { try CaptureParser.parseMacmonPipe(sample, startMs:5000, endMs:1000) }
        expect(.malformedNativeTimestamp, 1) { try CaptureParser.parseMacmonPipe(sample, startMs:1000, endMs:5000) }
    }
    func testMacmonDatesValidateAndNormalizeBothClockOffsetDirections() {
        XCTAssertEqual(CaptureParser.epochMillis("1970-01-01T02:30:03.002+02:30"),3002)
        XCTAssertEqual(CaptureParser.epochMillis("1969-12-31T23:30:03.002-00:30"),nil)
        XCTAssertEqual(CaptureParser.epochMillis("1970-01-01T00:00:03.002-00:30"),1_803_002)
        XCTAssertNil(CaptureParser.epochMillis("2026-02-30T00:00:03Z"))
    }
    func testMacmonVmZerosAreUnavailableButMemoryTelemetryPreserved() throws {
        let capture = try CaptureParser.parseMacmonPipe(bytes(#"{"timestamp":"1970-01-01T00:00:03Z","gpu_power":0,"temp":{"gpu_temp_avg":0},"memory":{"swap_usage":0,"pressure_level":1},"soc":{"vm":true}}"#),
            startMs:1000, endMs:5000)
        XCTAssertEqual(capture.samples, [Sample(atMs:3000,memoryPressure:.warning,swapBytes:0)])
    }
    func testMacmonNullCanNeverBecomeZeroPowerNormalPressureOrZeroSwap() throws {
        let capture = try CaptureParser.parseMacmonPipe(bytes(#"{"timestamp":"1970-01-01T00:00:03Z","gpu_power":null,"temp":{"gpu_temp_avg":null},"memory":{"swap_usage":null,"pressure_level":null}}"#),
            startMs:1000, endMs:5000)
        XCTAssertEqual(capture.samples, [Sample(atMs:3000)])
    }
    func testMacmonUnknownRawPressureLevelIsNotGuessed() {
        let input = bytes(#"{"timestamp":"1970-01-01T00:00:03Z","memory":{"pressure_level":3}}"#)
        expect(.invalidMetric, 1) { try CaptureParser.parseMacmonPipe(input,startMs:1000,endMs:5000) }
    }
    func testMacmonClockCollisionsAfterMillisecondTruncationFail() {
        let rows = [#"{"timestamp":"1970-01-01T00:00:03.111200Z"}"#, #"{"timestamp":"1970-01-01T00:00:03.111500Z"}"#]
        expect(.outOfOrder, 2) {
            try CaptureParser.parseMacmonPipe(bytes(rows.joined(separator:"\n")), startMs:1000,endMs:5000)
        }
    }
}

