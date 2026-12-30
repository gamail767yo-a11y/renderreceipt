/// A measurement error prevents writing a plausible-looking energy estimate.
public enum AnalysisError: Error, Equatable, CustomStringConvertible {
    case invalidWindow
    case invalidMaxGap
    case negativeSampleTime
    case unorderedSamples
    case invalidGPUWatts
    case invalidGPUTemperature
    case invalidTemperatureFloor
    case invalidSwapBytes
    case nonFiniteEnergy

    public var description: String {
        switch self {
        case .invalidWindow: return "Capture must have a nonnegative start and a later end."
        case .invalidMaxGap: return "Maximum sample gap must be in 1...600000 ms."
        case .negativeSampleTime: return "Sample timestamps must be nonnegative."
        case .unorderedSamples: return "Sample timestamps must be strictly increasing."
        case .invalidGPUWatts: return "Sample GPU watts must be finite and in 0...1000000."
        case .invalidGPUTemperature: return "Sample GPU temperature must be finite and in -273.15...1000 C."
        case .invalidTemperatureFloor: return "GPU temperature floor must be finite and in -273.15...1000 C."
        case .invalidSwapBytes: return "Sample swap bytes must be nonnegative."
        case .nonFiniteEnergy: return "Observed energy could not be represented as a finite number."
        }
    }
}

public enum ReceiptAnalyzer {
    /// Estimate energy for bounded adjacent system-GPU power samples. Each accepted pair is
    /// linearly interpolated between measured endpoints and clipped to the capture window.
    /// Real power between samples may differ; uncovered intervals contribute no estimate.
    /// This is not a process energy or thermal-hotspot measurement.
    public static func analyze(_ capture: Capture, maxGapMs: Int64 = 2_000,
                               gpuTempFloorC: Double? = nil,
                               includeCoverageBreakdown: Bool = false,
                               includeSampleAvailability: Bool = false) throws -> Receipt {
        let start = capture.startMs
        let end = capture.endMs
        guard start >= 0, end > start else { throw AnalysisError.invalidWindow }
        guard (1...600_000).contains(maxGapMs) else { throw AnalysisError.invalidMaxGap }

        if let floor = gpuTempFloorC, !floor.isFinite || !(-273.15...1000.0).contains(floor) {
            throw AnalysisError.invalidTemperatureFloor
        }

        var observedWatts = 0
        var observedTemperatures = 0
        var excludedTemperatures = 0
        var previousTime: Int64?
        var peakGPUWatts: Double?
        var peakGPUTemperatureC: Double?
        var firstSwap: Int64?
        var lastSwap: Int64?
        var observedSwaps = 0
        var sampleCount = 0
        var normal = 0
        var warning = 0
        var critical = 0

        for sample in capture.samples {
            guard sample.atMs >= 0 else { throw AnalysisError.negativeSampleTime }
            if let previousTime, sample.atMs <= previousTime {
                throw AnalysisError.unorderedSamples
            }
            previousTime = sample.atMs
            if let watts = sample.gpuWatts, !watts.isFinite || watts < 0 || watts > 1_000_000 {
                throw AnalysisError.invalidGPUWatts
            }
            if let temp = sample.gpuTempC, !temp.isFinite || temp < -273.15 || temp > 1_000 {
                throw AnalysisError.invalidGPUTemperature
            }
            if let bytes = sample.swapBytes, bytes < 0 {
                throw AnalysisError.invalidSwapBytes
            }
            guard sample.atMs >= start && sample.atMs <= end else { continue }

            sampleCount += 1
            if let watts = sample.gpuWatts {
                observedWatts += 1
                peakGPUWatts = peakGPUWatts.map { max($0, watts) } ?? watts
            }
            if let temp = sample.gpuTempC {
                observedTemperatures += 1
                if let floor = gpuTempFloorC, temp <= floor {
                    excludedTemperatures += 1
                } else {
                    peakGPUTemperatureC = peakGPUTemperatureC.map { max($0, temp) } ?? temp
                }
            }
            if let bytes = sample.swapBytes {
                if firstSwap == nil { firstSwap = bytes }
                lastSwap = bytes
                observedSwaps += 1
            }

            switch sample.memoryPressure {
            case .some(.normal): normal += 1
            case .some(.warning): warning += 1
            case .some(.critical): critical += 1
            case .none: break
            }
        }

        let durationMs = end - start
        var coveredMs: Int64 = 0
        var longGapMs: Int64 = 0
        var missingPowerMs: Int64 = 0
        var intervals = 0
        var gaps = 0
        var missing = 0
        var sum = 0.0
        var compensation = 0.0

        for (left, right) in zip(capture.samples, capture.samples.dropFirst()) {
            let clipStart = max(start, left.atMs)
            let clipEnd = min(end, right.atMs)
            guard clipEnd > clipStart else { continue }

            let gapMs = right.atMs - left.atMs
            let clippedMs = clipEnd - clipStart
            guard gapMs <= maxGapMs else {
                // Keep interval reasons disjoint when a long gap also lacks power.
                gaps += 1
                longGapMs += clippedMs
                continue
            }
            guard let leftWatts = left.gpuWatts, let rightWatts = right.gpuWatts else {
                missing += 1
                missingPowerMs += clippedMs
                continue
            }

            let whole = Double(gapMs)
            // Form convex combinations instead of subtracting powers. Offsets use
            // integral timestamp subtraction first, retaining precision at large origins.
            func power(at time: Int64) -> Double {
                let leftWeight = Double(right.atMs - time) / whole
                let rightWeight = Double(time - left.atMs) / whole
                return leftWatts * leftWeight + rightWatts * rightWeight
            }
            let averageWatts = power(at: clipStart) * 0.5 + power(at: clipEnd) * 0.5
            let candidate = averageWatts * (Double(clippedMs) / 3_600_000.0)
            let adjusted = candidate - compensation
            let nextSum = sum + adjusted
            guard nextSum.isFinite else { throw AnalysisError.nonFiniteEnergy }
            compensation = (nextSum - sum) - adjusted
            sum = nextSum

            // Accepted adjacent sample pairs do not overlap by construction.
            coveredMs += clippedMs
            intervals += 1
        }

        let delta: Int64?
        if observedSwaps >= 2, let firstSwap, let lastSwap {
            delta = lastSwap - firstSwap
        } else {
            delta = nil
        }
        func availability(_ present: Int) -> MetricAvailability {
            MetricAvailability(presentSamples: present, missingSamples: sampleCount - present)
        }
        return Receipt(
            durationMs: durationMs,
            sampleCount: sampleCount,
            peakGPUWatts: peakGPUWatts,
            peakGPUTemperatureC: peakGPUTemperatureC,
            swapDeltaBytes: delta,
            pressureCounts: PressureCounts(normal: normal, warning: warning, critical: critical),
            energy: EnergySummary(
                wattHours: intervals == 0 ? nil : sum,
                coverageMs: coveredMs,
                coverageFraction: Double(coveredMs) / Double(durationMs),
                integratedIntervals: intervals,
                skippedGaps: gaps,
                skippedMissing: missing,
                maxGapMs: maxGapMs
            ),
            temperatureScreen: gpuTempFloorC.map { TemperatureScreen(
                floorC: $0, observedSamples: observedTemperatures, excludedSamples: excludedTemperatures
            ) },
            // Every intersecting adjacent pair belongs to exactly one category.
            // Subtracting their disjoint clipped lengths leaves only unbracketed time,
            // including the entire window when there are fewer than two samples.
            coverageBreakdown: includeCoverageBreakdown ? CoverageBreakdown(
                integratedMs: coveredMs, longGapMs: longGapMs, missingPowerMs: missingPowerMs,
                uncoveredEdgeMs: durationMs - coveredMs - longGapMs - missingPowerMs
            ) : nil,
            sampleAvailability: includeSampleAvailability ? SampleAvailability(
                gpuWatts: availability(observedWatts),
                gpuTemperature: availability(observedTemperatures),
                memoryPressure: availability(normal + warning + critical),
                swapBytes: availability(observedSwaps),
                temperatureExcludedSamples: gpuTempFloorC.map { _ in excludedTemperatures }
            ) : nil
        )
    }
}

