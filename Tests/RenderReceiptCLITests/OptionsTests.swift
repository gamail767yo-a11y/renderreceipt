import XCTest
@testable import RenderReceiptCLI

final class OptionsTests: XCTestCase {
    private func options(_ argv: [String], file: StaticString = #filePath, line: UInt = #line) throws -> Options {
        guard case .run(let result) = try Options.parse(argv) else {
            XCTFail("Expected a receipt command", file: file, line: line)
            throw CLIError.usage
        }
        return result
    }

    private func rejects(_ argv: [String], as expected: CLIError, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try Options.parse(argv), file: file, line: line) { error in
            XCTAssertEqual(error as? CLIError, expected, file: file, line: line)
        }
    }

    func testHelpAndShortAliasNeedNoCapture() throws {
        XCTAssertEqual(try Options.parse(["--help"]), .help)
        XCTAssertEqual(try Options.parse(["-h"]), .help)
    }

    func testVersionAndShortAliasNeedNoCapture() throws {
        XCTAssertEqual(try Options.parse(["--version"]), .version)
        XCTAssertEqual(try Options.parse(["-V"]), .version)
    }

    func testNoArgumentDoesNotDiscoverLogs() { rejects([], as: .invalidInput) }

    func testUnknownFirstOptionIsNotAPath() {
        rejects(["--all-captures"], as: .invalidInput)
    }

    func testARealPathCanBeExplicitDespiteDashInBasename() throws {
        XCTAssertEqual(try options(["./-literal.csv"]).source, .file("./-literal.csv"))
    }

    func testStandardInputGetsExplicitSaneDefaults() throws {
        let parsed = try options(["-"])
        XCTAssertEqual(parsed.source, .stdin)
        XCTAssertEqual(parsed.format, .ndjson)
        XCTAssertEqual(parsed.output, .json)
        XCTAssertEqual(parsed.maxGapMs, 2_000)
        XCTAssertNil(parsed.startMs)
        XCTAssertNil(parsed.endMs)
    }

    func testCSVSelectsParserWithoutChangingJSONOutput() throws {
        let parsed = try options(["capture.csv", "--format", "csv"])
        XCTAssertEqual(parsed.source, .file("capture.csv"))
        XCTAssertEqual(parsed.format, .csv)
        XCTAssertEqual(parsed.output, .json)
    }

    func testDemoAllowsHTMLForOfflineSharing() throws {
        let parsed = try options(["--demo", "--output", "html"])
        XCTAssertEqual(parsed.source, .demo)
        XCTAssertEqual(parsed.output, .html)
    }

    func testDemoCannotPretendToUseRawMacmonOrCSV() {
        rejects(["--demo", "--format", "csv"], as: .unsupportedFormat)
        rejects(["--demo", "--format", "macmon-pipe"], as: .unsupportedFormat)
    }

    func testGapCanBeOneMillisecondOrMaximumBoundary() throws {
        XCTAssertEqual(try options(["-", "--max-gap-ms", "1"]).maxGapMs, 1)
        XCTAssertEqual(try options(["-", "--max-gap-ms", "600000"]).maxGapMs, 600_000)
    }

    func testNonpositiveGapIsRejected() {
        rejects(["-", "--max-gap-ms", "0"], as: .invalidGap)
        rejects(["-", "--max-gap-ms", "-1"], as: .invalidGap)
    }

    func testImplausiblyLargeGapOrIntegerOverflowCannotBypassValidation() {
        rejects(["-", "--max-gap-ms", "600001"], as: .invalidGap)
        rejects(["-", "--max-gap-ms", "9223372036854775808"], as: .invalidGap)
    }

    func testDurationFlagsRequirePlainASCIIDecimalIntegers() {
        for value in ["1e3", "1.5", "１", "+123", " 123"] {
            rejects(["-", "--max-gap-ms", value], as: .invalidGap)
        }
    }

    func testUnrecognizedFormatAndOutputAreDistinguished() {
        rejects(["-", "--format", "yaml"], as: .unsupportedFormat)
        rejects(["-", "--output", "csv"], as: .unsupportedOutput)
    }

    func testMissingOptionValueIsRejected() { rejects(["-", "--format"], as: .usage) }

    func testDuplicateFlagDoesNotSilentlyOverrideTheFirstValue() {
        rejects(["-", "--output", "html", "--output", "json"], as: .usage)
    }

    func testUnknownFlagIsNotAnInputOrIgnored() {
        rejects(["-", "--run-render", "yes"], as: .usage)
    }

    func testMacmonRequiresAnExplicitStartAndEnd() {
        rejects(["-", "--format", "macmon-pipe"], as: .invalidWindow)
        rejects(["-", "--format", "macmon-pipe", "--render-start-ms", "1"], as: .invalidWindow)
    }

    func testMacmonRejectsZeroOrNegativeWindowDuration() {
        rejects(["-", "--format", "macmon-pipe", "--render-start-ms", "10", "--render-end-ms", "10"], as: .invalidWindow)
        rejects(["-", "--format", "macmon-pipe", "--render-start-ms", "10", "--render-end-ms", "9"], as: .invalidWindow)
    }

    func testMacmonAcceptsEpochBoundariesIndependentOfArgumentOrder() throws {
        let parsed = try options(["-", "--render-end-ms", "1797875283000", "--format", "macmon-pipe",
                                  "--render-start-ms", "1797875281000"])
        XCTAssertEqual(parsed.format, .macmonPipe)
        XCTAssertEqual(parsed.startMs, 1_797_875_281_000)
        XCTAssertEqual(parsed.endMs, 1_797_875_283_000)
    }

    func testExplicitBoundsCannotReplaceNormalizedHeader() {
        rejects(["-", "--render-start-ms", "20", "--render-end-ms", "30"], as: .unexpectedWindow)
        rejects(["-", "--format", "csv", "--render-end-ms", "30"], as: .unexpectedWindow)
    }

    func testErrorDescriptionContainsNoRejectedUserFlagOrText() {
        do { _ = try Options.parse(["-", "--unknown-DUMMY_PRIVATE_LABEL", "bad"]); XCTFail("Expected invalid input") }
        catch let error as CLIError {
            XCTAssertFalse(error.detail.contains("DUMMY_PRIVATE_LABEL"))
            XCTAssertFalse(error.detail.contains("bad"))
        } catch { XCTFail("Unexpected error type") }
    }
}
