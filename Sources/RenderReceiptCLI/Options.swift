enum CLIError: Error, Equatable {
    case usage, unsupportedFormat, unsupportedOutput, invalidGap, invalidWindow, unexpectedWindow, invalidInput, invalidTemperatureFloor

    var detail: String {
        switch self {
        case .usage: return "Use --help for command syntax."
        case .unsupportedFormat: return "Expected --format ndjson, csv, or macmon-pipe."
        case .unsupportedOutput: return "Expected --output json or html."
        case .invalidGap: return "Expected --max-gap-ms from 1 through 600000."
        case .invalidWindow: return "Macmon input requires both epoch-millisecond render bounds, with end after start."
        case .unexpectedWindow: return "Explicit render bounds apply only to --format macmon-pipe."
        case .invalidTemperatureFloor: return "Expected a finite --gpu-temp-floor-c between -273.15 and 1000."
        case .invalidInput: return "Provide an input file, - for standard input, or --demo."
        }
    }
}

enum Mode: Equatable {
    case help
    case version
    case run(Options)
}

struct Options: Equatable {
    enum Source: Equatable { case file(String), stdin, demo }
    enum Format: String, Equatable { case ndjson, csv, macmonPipe = "macmon-pipe" }
    enum Output: String, Equatable { case json, html }

    let source: Source
    var format: Format = .ndjson
    var output: Output = .json
    var maxGapMs: Int64 = 2_000
    var startMs: Int64?
    var endMs: Int64?
    var gpuTempFloorC: Double?
    var includeCoverageBreakdown = false
    var includeSampleAvailability = false

    static func parse(_ args: [String]) throws -> Mode {
        if args == ["--help"] || args == ["-h"] { return .help }
        if args == ["--version"] || args == ["-V"] { return .version }
        guard !args.isEmpty else { throw CLIError.invalidInput }
        let source: Source
        switch args[0] {
        case "-": source = .stdin
        case "--demo": source = .demo
        case let path where !path.isEmpty && !path.hasPrefix("-"): source = .file(path)
        default: throw CLIError.invalidInput
        }
        var result = Options(source: source)
        var seen = Set<String>()
        var i = 1
        while i < args.count {
            let flag = args[i]
            guard seen.insert(flag).inserted else { throw CLIError.usage }
            if flag == "--coverage-breakdown" {
                result.includeCoverageBreakdown = true
                i += 1
                continue
            }
            if flag == "--sample-availability" {
                result.includeSampleAvailability = true
                i += 1
                continue
            }
            guard i + 1 < args.count else { throw CLIError.usage }
            let value = args[i + 1]
            switch flag {
            case "--format":
                guard let f = Format(rawValue: value) else { throw CLIError.unsupportedFormat }
                result.format = f
            case "--output":
                guard let f = Output(rawValue: value) else { throw CLIError.unsupportedOutput }
                result.output = f
            case "--max-gap-ms":
                guard let n = number(value), (1...600_000).contains(n) else { throw CLIError.invalidGap }
                result.maxGapMs = n
            case "--gpu-temp-floor-c":
                guard let n = Double(value), n.isFinite, (-273.15...1000.0).contains(n) else {
                    throw CLIError.invalidTemperatureFloor
                }
                result.gpuTempFloorC = n
            case "--render-start-ms":
                guard let n = number(value) else { throw CLIError.invalidWindow }
                result.startMs = n
            case "--render-end-ms":
                guard let n = number(value) else { throw CLIError.invalidWindow }
                result.endMs = n
            default: throw CLIError.usage
            }
            i += 2
        }
        if source == .demo && result.format != .ndjson { throw CLIError.unsupportedFormat }
        if result.format == .macmonPipe {
            guard let start = result.startMs, let end = result.endMs, end > start else {
                throw CLIError.invalidWindow
            }
        } else if result.startMs != nil || result.endMs != nil {
            throw CLIError.unexpectedWindow
        }
        return .run(result)
    }

    private static func number(_ value: String) -> Int64? {
        guard !value.isEmpty, value.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }) else { return nil }
        return Int64(value)
    }
}
