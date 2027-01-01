public enum MemoryPressure: String, Equatable, Sendable {
    case normal, warning, critical
}

public struct Sample: Equatable, Sendable {
    public let atMs: Int64
    public let gpuWatts: Double?
    public let gpuTempC: Double?
    public let memoryPressure: MemoryPressure?
    public let swapBytes: Int64?

    public init(
        atMs: Int64,
        gpuWatts: Double? = nil,
        gpuTempC: Double? = nil,
        memoryPressure: MemoryPressure? = nil,
        swapBytes: Int64? = nil
    ) {
        self.atMs = atMs
        self.gpuWatts = gpuWatts
        self.gpuTempC = gpuTempC
        self.memoryPressure = memoryPressure
        self.swapBytes = swapBytes
    }
}

public struct Capture: Equatable, Sendable {
    public let startMs: Int64
    public let endMs: Int64
    public let samples: [Sample]

    public init(startMs: Int64, endMs: Int64, samples: [Sample]) {
        self.startMs = startMs
        self.endMs = endMs
        self.samples = samples
    }
}

public struct PressureCounts: Equatable, Sendable {
    public var normal: Int
    public var warning: Int
    public var critical: Int

    public init(normal: Int = 0, warning: Int = 0, critical: Int = 0) {
        self.normal = normal
        self.warning = warning
        self.critical = critical
    }
}

public struct EnergySummary: Equatable, Sendable {
    public let wattHours: Double?
    public let coverageMs: Int64
    public let coverageFraction: Double
    public let integratedIntervals: Int
    public let skippedGaps: Int
    public let skippedMissing: Int
    public let maxGapMs: Int64

    public init(
        wattHours: Double?,
        coverageMs: Int64,
        coverageFraction: Double,
        integratedIntervals: Int,
        skippedGaps: Int,
        skippedMissing: Int,
        maxGapMs: Int64
    ) {
        self.wattHours = wattHours
        self.coverageMs = coverageMs
        self.coverageFraction = coverageFraction
        self.integratedIntervals = integratedIntervals
        self.skippedGaps = skippedGaps
        self.skippedMissing = skippedMissing
        self.maxGapMs = maxGapMs
    }
}

/// Audit of an explicit operator cutoff; not a device validity or safety assessment.
public struct TemperatureScreen: Equatable, Sendable {
    public let floorC: Double
    public let observedSamples: Int
    public let excludedSamples: Int

    public init(floorC: Double, observedSamples: Int, excludedSamples: Int) {
        self.floorC = floorC
        self.observedSamples = observedSamples
        self.excludedSamples = excludedSamples
    }
}

/// Disjoint elapsed durations within the selected window, not a timeline or a safety score.
public struct CoverageBreakdown: Equatable, Sendable {
    public let integratedMs: Int64
    public let longGapMs: Int64
    public let missingPowerMs: Int64
    public let uncoveredEdgeMs: Int64

    public init(integratedMs: Int64, longGapMs: Int64, missingPowerMs: Int64, uncoveredEdgeMs: Int64) {
        self.integratedMs = integratedMs
        self.longGapMs = longGapMs
        self.missingPowerMs = missingPowerMs
        self.uncoveredEdgeMs = uncoveredEdgeMs
    }
}

/// Counts of in-window observations, not elapsed sensor coverage.
public struct MetricAvailability: Equatable, Sendable {
    public let presentSamples: Int
    public let missingSamples: Int

    public init(presentSamples: Int, missingSamples: Int) {
        self.presentSamples = presentSamples
        self.missingSamples = missingSamples
    }
}

public struct SampleAvailability: Equatable, Sendable {
    public let gpuWatts: MetricAvailability
    public let gpuTemperature: MetricAvailability
    public let memoryPressure: MetricAvailability
    public let swapBytes: MetricAvailability
    /// A subset of present temperature samples; nil when no cutoff was requested.
    public let temperatureExcludedSamples: Int?

    public init(gpuWatts: MetricAvailability, gpuTemperature: MetricAvailability,
                memoryPressure: MetricAvailability, swapBytes: MetricAvailability,
                temperatureExcludedSamples: Int? = nil) {
        self.gpuWatts = gpuWatts
        self.gpuTemperature = gpuTemperature
        self.memoryPressure = memoryPressure
        self.swapBytes = swapBytes
        self.temperatureExcludedSamples = temperatureExcludedSamples
    }
}

public struct Receipt: Equatable, Sendable {
    public let durationMs: Int64
    public let sampleCount: Int
    public let peakGPUWatts: Double?
    public let peakGPUTemperatureC: Double?
    public let swapDeltaBytes: Int64?
    public let pressureCounts: PressureCounts
    public let energy: EnergySummary
    public let temperatureScreen: TemperatureScreen?
    public let coverageBreakdown: CoverageBreakdown?
    public let sampleAvailability: SampleAvailability?

    public init(
        durationMs: Int64,
        sampleCount: Int,
        peakGPUWatts: Double?,
        peakGPUTemperatureC: Double?,
        swapDeltaBytes: Int64?,
        pressureCounts: PressureCounts,
        energy: EnergySummary,
        temperatureScreen: TemperatureScreen? = nil,
        coverageBreakdown: CoverageBreakdown? = nil,
        sampleAvailability: SampleAvailability? = nil
    ) {
        self.durationMs = durationMs
        self.sampleCount = sampleCount
        self.peakGPUWatts = peakGPUWatts
        self.peakGPUTemperatureC = peakGPUTemperatureC
        self.swapDeltaBytes = swapDeltaBytes
        self.pressureCounts = pressureCounts
        self.energy = energy
        self.temperatureScreen = temperatureScreen
        self.coverageBreakdown = coverageBreakdown
        self.sampleAvailability = sampleAvailability
    }
}
