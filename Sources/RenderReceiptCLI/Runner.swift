import Foundation
import RenderReceiptCore
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

private let version = "0.3.0"
private let help = """
RenderReceipt \(version)
Usage: render-receipt <CAPTURE|-> [--format ndjson|csv|macmon-pipe] [--output json|html] [--max-gap-ms N] [--gpu-temp-floor-c C] [--coverage-breakdown] [--sample-availability]
       render-receipt --demo [--output json|html] [--max-gap-ms N] [--gpu-temp-floor-c C] [--coverage-breakdown] [--sample-availability]

Macmon import also requires --render-start-ms N and --render-end-ms N (source epoch milliseconds).
Optional --gpu-temp-floor-c excludes present in-window GPU temperature samples at or below C,
counts exclusions, and leaves energy and other measurements unchanged. Default: no screening.
Optional --coverage-breakdown adds elapsed durations for integrated, long-gap, missing-power
and unbracketed edge time without changing the existing energy estimate or default report.
Optional --sample-availability adds present/missing in-window observation counts per metric.
Reports use only an explicit sample file, stdin, or the bundled synthetic demo. No sensors are polled.
Exit codes: 0 receipt generated, 2 invalid input or failure. Coverage describes measured input, not process attribution.

"""

private enum CaptureIOError: Error {
    case tooLarge, unreadable, absentDemo
}

@main
enum RenderReceiptApp {
    static func main() {
        do {
            switch try Options.parse(Array(CommandLine.arguments.dropFirst())) {
            case .help: try FileHandle.standardOutput.write(contentsOf: Data(help.utf8))
            case .version: print("render-receipt \(version)")
            case .run(let options): try run(options)
            }
        } catch let error as CLIError {
            fail(error.detail)
        } catch let error as CaptureParseError {
            fail(error.description)
        } catch let error as AnalysisError {
            fail(error.description)
        } catch CaptureIOError.tooLarge {
            fail("Input exceeds the 16 MiB capture limit.")
        } catch CaptureIOError.unreadable {
            fail("Cannot read the given regular file or standard input.")
        } catch CaptureIOError.absentDemo {
            fail("The bundled demo is missing from this installation.")
        } catch {
            // Foundation/toolchain errors may contain the input path or text. Never echo them.
            fail("Could not produce a receipt. Check the capture schema, render bounds and options.")
        }
    }

    private static func run(_ options: Options) throws {
        let bytes: Data
        switch options.source {
        case .stdin:
            do { bytes = try readBounded(FileHandle.standardInput) }
            catch CaptureIOError.tooLarge { throw CaptureIOError.tooLarge }
            catch { throw CaptureIOError.unreadable }
        case .file(let path): bytes = try readFile(path)
        case .demo:
            guard let demo = Bundle.module.url(forResource: "demo", withExtension: "ndjson", subdirectory: "Fixtures") else {
                throw CaptureIOError.absentDemo
            }
            bytes = try readFile(demo.path)
        }

        let capture: Capture
        switch options.format {
        case .ndjson: capture = try CaptureParser.parse(bytes, format: .ndjson)
        case .csv: capture = try CaptureParser.parse(bytes, format: .csv)
        case .macmonPipe:
            guard let start = options.startMs, let end = options.endMs else { throw CLIError.invalidWindow }
            capture = try CaptureParser.parseMacmonPipe(bytes, startMs: start, endMs: end)
        }
        let receipt = try ReceiptAnalyzer.analyze(
            capture, maxGapMs: options.maxGapMs, gpuTempFloorC: options.gpuTempFloorC,
            includeCoverageBreakdown: options.includeCoverageBreakdown,
            includeSampleAvailability: options.includeSampleAvailability
        )
        var output = switch options.output {
        case .json: try ReceiptReport.json(receipt)
        case .html: Data(ReceiptReport.html(receipt).utf8)
        }
        if output.last != 10 { output.append(10) }
        try FileHandle.standardOutput.write(contentsOf: output)
    }

    private static func readFile(_ path: String) throws -> Data {
        // Open without following a symlink or blocking on a special file, then inspect the stable handle.
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw CaptureIOError.unreadable }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else {
            throw CaptureIOError.unreadable
        }
        guard info.st_size <= CaptureParser.maxInputBytes else { throw CaptureIOError.tooLarge }
        do { return try readBounded(handle) }
        catch CaptureIOError.tooLarge { throw CaptureIOError.tooLarge }
        catch { throw CaptureIOError.unreadable }
    }

    private static func readBounded(_ handle: FileHandle) throws -> Data {
        let limit = CaptureParser.maxInputBytes
        var result = Data()
        while let chunk = try handle.read(upToCount: min(65_536, limit + 1 - result.count)), !chunk.isEmpty {
            result.append(chunk)
            if result.count > limit { throw CaptureIOError.tooLarge }
        }
        return result
    }

    private static func fail(_ detail: String) -> Never {
        try? FileHandle.standardError.write(contentsOf: Data("render-receipt: \(detail)\n".utf8))
        exit(2)
    }
}
