import Foundation
import CoreFoundation

public enum InputFormat: String, CaseIterable, Sendable { case ndjson, csv }

public struct CaptureParseError: Error, Equatable, LocalizedError, CustomStringConvertible, Sendable {
    public enum Kind: String, Sendable {
        case inputTooLarge, rowTooLarge, tooManyRows, tooManySamples
        case malformedJSON, duplicateKey, malformedCSV, malformedHeader, unknownVersion
        case invalidWindow, invalidTimestamp, outOfOrder, invalidMetric, noSamples, malformedNativeTimestamp
    }
    public let row: Int?
    public let kind: Kind
    init(_ kind: Kind, row: Int? = nil) { self.kind = kind; self.row = row }
    public var description: String {
        let message: String
        switch kind {
        case .inputTooLarge: message = "input exceeds the 16 MiB limit"
        case .rowTooLarge: message = "row exceeds the 256 KiB limit"
        case .tooManyRows: message = "input has too many physical rows"
        case .tooManySamples: message = "input has too many samples"
        case .malformedJSON: message = "expected a single valid UTF-8 JSON object"
        case .duplicateKey: message = "duplicate JSON object key"
        case .malformedCSV: message = "expected the fixed five-column unquoted CSV format"
        case .malformedHeader: message = "expected the RenderReceipt header"
        case .unknownVersion: message = "unsupported RenderReceipt schema version"
        case .invalidWindow: message = "render window must have increasing nonnegative millisecond bounds"
        case .invalidTimestamp: message = "sample timestamp must be an exact nonnegative integer in milliseconds"
        case .outOfOrder: message = "sample timestamps must be strictly increasing"
        case .invalidMetric: message = "unsupported metric field, value, or unit"
        case .noSamples: message = "no samples were provided"
        case .malformedNativeTimestamp: message = "macmon sample timestamp must be an RFC3339 time with an explicit zone"
        }
        return row.map { "row \($0): \(message)" } ?? message
    }
    public var errorDescription: String? { description }
}

public enum CaptureParser {
    public static let maxInputBytes = 16 * 1024 * 1024
    public static let maxRowBytes = 256 * 1024
    public static let maxSamples = 20_000
    public static let maxPhysicalRows = 100_000
    static let maxExactInteger: Int64 = 9_007_199_254_740_991
    typealias Object = [String: Any]

    public static func parse(_ input: Data, format: InputFormat = .ndjson) throws -> Capture {
        switch format {
        case .ndjson: return try parseNDJSON(input)
        case .csv: return try parseCSV(input)
        }
    }

    private static func parseNDJSON(_ input: Data) throws -> Capture {
        let headerKeys: Set<String> = ["schema_version", "format", "render_start_ms", "render_end_ms"]
        let sampleKeys: Set<String> = ["at_ms", "gpu_watts", "gpu_temp_c", "memory_pressure", "swap_bytes"]
        var window: (Int64, Int64)?
        var samples: [Sample] = []
        try forEachLine(input) { record, row in
            let object = try jsonObject(record, row: row)
            if window == nil {
                guard Set(object.keys) == headerKeys, object["format"] as? String == "renderreceipt",
                      let version = exactInt(object["schema_version"]) else {
                    throw CaptureParseError(.malformedHeader, row: row)
                }
                guard version == 1 else { throw CaptureParseError(.unknownVersion, row: row) }
                guard let start = exactInt(object["render_start_ms"]), let end = exactInt(object["render_end_ms"]) else {
                    throw CaptureParseError(.invalidWindow, row: row)
                }
                try validateWindow(start: start, end: end, row: row)
                window = (start, end)
                return
            }
            guard object.keys.allSatisfy(sampleKeys.contains) else {
                throw CaptureParseError(.invalidMetric, row: row)
            }
            guard let at = exactInt(object["at_ms"]), at >= 0 else {
                throw CaptureParseError(.invalidTimestamp, row: row)
            }
            let sample = Sample(
                atMs: at,
                gpuWatts: try optionalDouble(object["gpu_watts"], minimum: 0, maximum: 1_000_000, row: row),
                gpuTempC: try optionalDouble(object["gpu_temp_c"], minimum: -273.15, maximum: 1_000, row: row),
                memoryPressure: try optionalPressure(object["memory_pressure"], row: row),
                swapBytes: try optionalInt(object["swap_bytes"], row: row)
            )
            try append(sample, to: &samples, row: row)
        }
        guard let (start, end) = window else { throw CaptureParseError(.malformedHeader) }
        guard !samples.isEmpty else { throw CaptureParseError(.noSamples) }
        return Capture(startMs: start, endMs: end, samples: samples)
    }

    private static func parseCSV(_ input: Data) throws -> Capture {
        let columns = ["at_ms", "gpu_watts", "gpu_temp_c", "memory_pressure", "swap_bytes"]
        var hasColumns = false
        var window: (Int64, Int64)?
        var samples: [Sample] = []
        try forEachLine(input) { record, row in
            guard let text = String(data: record, encoding: .utf8), !text.contains("\"") else {
                throw CaptureParseError(.malformedCSV, row: row)
            }
            let fields = text.split(separator: ",", omittingEmptySubsequences: false)
                .map { String($0).trimmingCharacters(in: .whitespaces) }
            if window == nil {
                guard fields.count == 4, fields[0] == "renderreceipt", let version = Int64(fields[1]) else {
                    throw CaptureParseError(.malformedHeader, row: row)
                }
                guard version == 1 else { throw CaptureParseError(.unknownVersion, row: row) }
                guard let start = Int64(fields[2]), let end = Int64(fields[3]) else {
                    throw CaptureParseError(.invalidWindow, row: row)
                }
                try validateWindow(start: start, end: end, row: row)
                window = (start, end)
                return
            }
            if !hasColumns {
                guard fields == columns else { throw CaptureParseError(.malformedCSV, row: row) }
                hasColumns = true
                return
            }
            guard fields.count == columns.count else { throw CaptureParseError(.malformedCSV, row: row) }
            guard let at = Int64(fields[0]), (0...maxExactInteger).contains(at) else {
                throw CaptureParseError(.invalidTimestamp, row: row)
            }
            func numeric(_ index: Int, minimum: Double, maximum: Double) throws -> Double? {
                if fields[index].isEmpty { return nil }
                guard let value = Double(fields[index]), value.isFinite, (minimum...maximum).contains(value) else {
                    throw CaptureParseError(.invalidMetric, row: row)
                }
                return value
            }
            var pressure: MemoryPressure?
            if !fields[3].isEmpty {
                guard let value = MemoryPressure(rawValue: fields[3]) else {
                    throw CaptureParseError(.invalidMetric, row: row)
                }
                pressure = value
            }
            var swap: Int64?
            if !fields[4].isEmpty {
                guard let value = Int64(fields[4]), (0...maxExactInteger).contains(value) else {
                    throw CaptureParseError(.invalidMetric, row: row)
                }
                swap = value
            }
            let sample = Sample(atMs: at, gpuWatts: try numeric(1, minimum: 0, maximum: 1_000_000),
                                gpuTempC: try numeric(2, minimum: -273.15, maximum: 1_000), memoryPressure: pressure, swapBytes: swap)
            try append(sample, to: &samples, row: row)
        }
        guard let (start, end) = window else { throw CaptureParseError(.malformedHeader) }
        guard hasColumns else { throw CaptureParseError(.malformedCSV) }
        guard !samples.isEmpty else { throw CaptureParseError(.noSamples) }
        return Capture(startMs: start, endMs: end, samples: samples)
    }

    static func forEachLine(_ input: Data, visit: (Data, Int) throws -> Void) throws {
        guard input.count <= maxInputBytes else { throw CaptureParseError(.inputTooLarge) }
        var row = 1
        var first = input.startIndex
        func process(_ end: Int) throws {
            guard row <= maxPhysicalRows else { throw CaptureParseError(.tooManyRows, row: row) }
            guard end - first <= maxRowBytes else { throw CaptureParseError(.rowTooLarge, row: row) }
            let adjusted = end > first && input[end - 1] == 13 ? end - 1 : end
            let line = input[first..<adjusted]
            if !line.allSatisfy({ $0 == 9 || $0 == 32 }) { try visit(line, row) }
        }
        for index in input.indices {
            if input[index] == 10 {
                try process(index)
                first = index + 1
                row += 1
            } else if index - first >= maxRowBytes {
                throw CaptureParseError(.rowTooLarge, row: row)
            }
        }
        if first < input.endIndex { try process(input.endIndex) }
    }

    static func validateWindow(start: Int64, end: Int64, row: Int?) throws {
        guard start >= 0, end > start, end <= maxExactInteger else {
            throw CaptureParseError(.invalidWindow, row: row)
        }
    }

    static func append(_ sample: Sample, to samples: inout [Sample], row: Int) throws {
        if let last = samples.last, last.atMs >= sample.atMs {
            throw CaptureParseError(.outOfOrder, row: row)
        }
        guard samples.count < maxSamples else { throw CaptureParseError(.tooManySamples, row: row) }
        samples.append(sample)
    }

    static func present(_ raw: Any?) -> Any? {
        guard let raw, !(raw is NSNull) else { return nil }
        return raw
    }
    static func jsonObject(_ line: Data, row: Int) throws -> Object {
        var guardScanner = JSONKeys(bytes: Array(line), row: row)
        try guardScanner.inspect()
        guard let result = (try? JSONSerialization.jsonObject(with: line)) as? Object else {
            throw CaptureParseError(.malformedJSON, row: row)
        }
        return result
    }
    static func exactInt(_ raw: Any?) -> Int64? {
        guard let num = raw as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else { return nil }
        // Read NSNumber's decimal form before converting to ensure fractions
        // near the 53-bit integer precision bound cannot round into integers.
        let text = num.stringValue
        if let value = Int64(text) { return (-maxExactInteger...maxExactInteger).contains(value) ? value : nil }
        guard let decimal = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        var original = decimal
        var truncated = Decimal()
        NSDecimalRound(&truncated, &original, 0, .down)
        guard truncated == decimal, let value = Int64(exactly: num.doubleValue),
              (-maxExactInteger...maxExactInteger).contains(value) else { return nil }
        return value
    }
    static func optionalInt(_ raw: Any?, row: Int) throws -> Int64? {
        guard let value = present(raw) else { return nil }
        guard let num = exactInt(value), num >= 0 else { throw CaptureParseError(.invalidMetric, row: row) }
        return num
    }
    static func optionalDouble(_ raw: Any?, minimum: Double, maximum: Double, row: Int) throws -> Double? {
        guard let value = present(raw) else { return nil }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
            throw CaptureParseError(.invalidMetric, row: row)
        }
        let result = number.doubleValue
        guard result.isFinite, (minimum...maximum).contains(result) else { throw CaptureParseError(.invalidMetric, row: row) }
        return result
    }
    private static func optionalPressure(_ raw: Any?, row: Int) throws -> MemoryPressure? {
        guard let value = present(raw) else { return nil }
        guard let string = value as? String, let pressure = MemoryPressure(rawValue: string) else {
            throw CaptureParseError(.invalidMetric, row: row)
        }
        return pressure
    }
}

// Foundation takes the last duplicate object key. Walk the syntax first to
// reject repeated keys (including escaped equivalents) and excessive depth.
private struct JSONKeys {
    let bytes: [UInt8]
    let row: Int
    private var index = 0
    init(bytes: [UInt8], row: Int) { self.bytes = bytes; self.row = row }
    private var next: UInt8? { index < bytes.count ? bytes[index] : nil }

    mutating func inspect() throws {
        try value(depth: 0)
        spaces()
        guard index == bytes.count else { throw CaptureParseError(.malformedJSON, row: row) }
    }
    private mutating func spaces() {
        while let char = next, char == 9 || char == 10 || char == 13 || char == 32 { index += 1 }
    }
    private mutating func eat(_ target: UInt8) -> Bool {
        spaces()
        if next == target { index += 1; return true }
        return false
    }
    private mutating func string() throws -> Range<Int> {
        guard eat(34) else { throw CaptureParseError(.malformedJSON, row: row) }
        let begin = index - 1
        while let char = next {
            index += 1
            if char == 34 { return begin..<index }
            if char == 92 {
                guard next != nil else { throw CaptureParseError(.malformedJSON, row: row) }
                index += 1
            }
        }
        throw CaptureParseError(.malformedJSON, row: row)
    }
    private mutating func value(depth: Int) throws {
        guard depth <= 64 else { throw CaptureParseError(.malformedJSON, row: row) }
        spaces()
        switch next {
        case 123:
            _ = eat(123)
            if eat(125) { return }
            var names: Set<String> = []
            repeat {
                let nameRange = try string()
                let data = Data(bytes[nameRange])
                guard let name = (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) as? String,
                      eat(58) else { throw CaptureParseError(.malformedJSON, row: row) }
                guard names.insert(name).inserted else { throw CaptureParseError(.duplicateKey, row: row) }
                try value(depth: depth + 1)
            } while eat(44)
            guard eat(125) else { throw CaptureParseError(.malformedJSON, row: row) }
        case 91:
            _ = eat(91)
            if eat(93) { return }
            repeat { try value(depth: depth + 1) } while eat(44)
            guard eat(93) else { throw CaptureParseError(.malformedJSON, row: row) }
        case 34: _ = try string()
        case .none: throw CaptureParseError(.malformedJSON, row: row)
        default:
            let start = index
            while let char = next, char != 9 && char != 10 && char != 13 && char != 32 &&
                char != 44 && char != 93 && char != 125 { index += 1 }
            guard index > start else { throw CaptureParseError(.malformedJSON, row: row) }
        }
    }
}

