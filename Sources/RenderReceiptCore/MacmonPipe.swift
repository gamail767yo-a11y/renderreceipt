import Foundation
import CoreFoundation

extension CaptureParser {
    /// Import the selected macmon 0.12.3 pipe fields described by its
    /// versioned public README. Caller supplies render start/end in epoch ms.
    /// https://github.com/vladkens/macmon/blob/v0.12.3/readme.md#output-format
    public static func parseMacmonPipe(_ input: Data, startMs: Int64, endMs: Int64) throws -> Capture {
        try validateWindow(start: startMs, end: endMs, row: nil)
        var samples: [Sample] = []
        try forEachLine(input) { record, row in
            let root = try jsonObject(record, row: row)
            guard let timestamp = root["timestamp"] as? String,
                  let at = epochMillis(timestamp) else {
                throw CaptureParseError(.malformedNativeTimestamp, row: row)
            }
            let temperature = try nested(root, key: "temp", row: row)
            let memory = try nested(root, key: "memory", row: row)
            let soc = try nested(root, key: "soc", row: row)
            var vm = false
            if let value = present(soc["vm"]) {
                guard let raw = value as? NSNumber, CFGetTypeID(raw) == CFBooleanGetTypeID() else {
                    throw CaptureParseError(.invalidMetric, row: row)
                }
                vm = raw.boolValue
            }
            let watts = try optionalDouble(root["gpu_power"], minimum: 0, maximum: 1_000_000, row: row)
            let celsius = try optionalDouble(temperature["gpu_temp_avg"], minimum: -273.15, maximum: 1_000, row: row)
            let swap = try optionalInt(memory["swap_usage"], row: row)
            var pressure: MemoryPressure?
            if let value = try optionalInt(memory["pressure_level"], row: row) {
                switch value {
                case 0: pressure = .normal
                case 1: pressure = .warning
                case 2: pressure = .critical
                default: throw CaptureParseError(.invalidMetric, row: row)
                }
            }
            let sample = Sample(atMs: at, gpuWatts: vm ? nil : watts, gpuTempC: vm ? nil : celsius,
                                memoryPressure: pressure, swapBytes: swap)
            try append(sample, to: &samples, row: row)
        }
        guard !samples.isEmpty else { throw CaptureParseError(.noSamples) }
        return Capture(startMs: startMs, endMs: endMs, samples: samples)
    }

    private static func nested(_ root: Object, key: String, row: Int) throws -> Object {
        guard let raw = present(root[key]) else { return [:] }
        guard let child = raw as? Object else { throw CaptureParseError(.invalidMetric, row: row) }
        return child
    }

    // Parse the explicitly zoned RFC3339 subset emitted by macmon. Fractions
    // are truncated to milliseconds; duplicate normalized timestamps fail.
    static func epochMillis(_ input: String) -> Int64? {
        guard (20...35).contains(input.utf8.count) else { return nil }
        let b = Array(input.utf8)
        guard b[4] == 45, b[7] == 45, b[10] == 84, b[13] == 58, b[16] == 58 else { return nil }
        func digits(_ start: Int, _ width: Int) -> Int? {
            guard start + width <= b.count else { return nil }
            var result = 0
            for byte in b[start..<(start + width)] {
                guard (48...57).contains(byte) else { return nil }
                result = result * 10 + Int(byte - 48)
            }
            return result
        }
        guard let year = digits(0, 4), (1970...9999).contains(year),
              let month = digits(5, 2), (1...12).contains(month),
              let day = digits(8, 2), (1...31).contains(day),
              let hour = digits(11, 2), (0...23).contains(hour),
              let minute = digits(14, 2), (0...59).contains(minute),
              let second = digits(17, 2), (0...59).contains(second) else { return nil }
        var point = 19
        var millis = 0
        if b[point] == 46 {
            point += 1
            let start = point
            while point < b.count, (48...57).contains(b[point]) { point += 1 }
            let width = point - start
            guard (1...9).contains(width), let prefix = digits(start, min(width, 3)) else { return nil }
            millis = width == 1 ? prefix * 100 : width == 2 ? prefix * 10 : prefix
        }
        guard point < b.count else { return nil }
        var offsetSeconds = 0
        if b[point] == 90 {
            guard point + 1 == b.count else { return nil }
        } else {
            guard point + 6 == b.count, b[point] == 43 || b[point] == 45, b[point + 3] == 58,
                  let hours = digits(point + 1, 2), hours <= 23,
                  let minutes = digits(point + 4, 2), minutes <= 59 else { return nil }
            offsetSeconds = (hours * 3600 + minutes * 60) * (b[point] == 43 ? 1 : -1)
        }
        var cal = Calendar(identifier: .gregorian)
        guard let utc = TimeZone(secondsFromGMT: 0) else { return nil }
        cal.timeZone = utc
        let parts = DateComponents(year:year, month:month, day:day, hour:hour, minute:minute, second:second)
        guard let date = cal.date(from: parts) else { return nil }
        let verified = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        guard verified.year == year, verified.month == month, verified.day == day,
              verified.hour == hour, verified.minute == minute, verified.second == second,
              let seconds = Int64(exactly: date.timeIntervalSince1970) else { return nil }
        let result = (seconds - Int64(offsetSeconds)) * 1000 + Int64(millis)
        return (0...maxExactInteger).contains(result) ? result : nil
    }
}

