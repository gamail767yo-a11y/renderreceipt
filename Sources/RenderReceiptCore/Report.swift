import Foundation

/// Formats an already aggregated receipt. No input rows, strings or device metadata
/// are accepted here, so an offline report cannot accidentally include a job log.
public enum ReceiptReport {
    private static let displayLocale = Locale(identifier: "en_US_POSIX")

    public static func json(_ receipt: Receipt) throws -> Data {
        let energy = receipt.energy
        let energyRecord: [String: Any] = [
            "watt_hours": optional(finiteNonnegative(energy.wattHours)),
            "coverage_ms": energy.coverageMs,
            "coverage_fraction": optional(validFraction(energy.coverageFraction)),
            "integrated_intervals": energy.integratedIntervals,
            "skipped_gaps": energy.skippedGaps,
            "skipped_missing": energy.skippedMissing,
            "max_gap_ms": energy.maxGapMs,
        ]
        var object: [String: Any] = [
            "schema_version": 1,
            "scope": "system_gpu",
            "time_basis": "elapsed",
            "temperature_basis": "source_reported_gpu_sensor",
            "attributed_to_process": false,
            "duration_ms": receipt.durationMs,
            "sample_count": receipt.sampleCount,
            "peak_gpu_watts": optional(finiteNonnegative(receipt.peakGPUWatts)),
            "peak_gpu_temperature_c": optional(finite(receipt.peakGPUTemperatureC)),
            "swap_delta_bytes": optional(receipt.swapDeltaBytes),
            "pressure_counts": [
                "normal": receipt.pressureCounts.normal,
                "warning": receipt.pressureCounts.warning,
                "critical": receipt.pressureCounts.critical,
            ],
            "energy": energyRecord,
        ]
        if let breakdown = receipt.coverageBreakdown {
            object["coverage_breakdown"] = [
                "integrated_ms": breakdown.integratedMs,
                "long_gap_ms": breakdown.longGapMs,
                "missing_power_ms": breakdown.missingPowerMs,
                "uncovered_edge_ms": breakdown.uncoveredEdgeMs,
            ]
        }
        if let availability = receipt.sampleAvailability {
            func counts(_ metric: MetricAvailability) -> [String: Int] {
                ["present_samples": metric.presentSamples, "missing_samples": metric.missingSamples]
            }
            var values: [String: Any] = [
                "gpu_watts": counts(availability.gpuWatts),
                "gpu_temperature_c": counts(availability.gpuTemperature),
                "memory_pressure": counts(availability.memoryPressure),
                "swap_bytes": counts(availability.swapBytes),
            ]
            if let excluded = availability.temperatureExcludedSamples {
                values["temperature_excluded_samples"] = excluded
            }
            object["sample_availability"] = values
        }
        if let screen = receipt.temperatureScreen, let floor = finite(screen.floorC) {
            object["temperature_screen"] = [
                "exclude_at_or_below_c": floor,
                "observed_samples": screen.observedSamples,
                "excluded_samples": screen.excludedSamples,
            ]
        }
        return try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    }

    public static func html(_ receipt: Receipt) -> String {
        let energy = receipt.energy
        let coverage = validFraction(energy.coverageFraction)
        let percent = coverage.map { percentage($0) }
        let power = finiteNonnegative(receipt.peakGPUWatts)
            .map { fixed($0, digits: 2) + " W" }
        let temperature = finite(receipt.peakGPUTemperatureC)
            .map { fixed($0, digits: 1) + " °C" }
        let swap = receipt.swapDeltaBytes.map { signedBytes($0) }
        let wattHours = finiteNonnegative(energy.wattHours).map { formattedEnergy($0) }
        let gaugeWidth = coverage.map { fixed($0 * 10_000, digits: 2) } ?? "0"
        let coverageText = percent.map { "\($0) of the elapsed window" } ?? "Coverage unavailable"
        let coverageAccessible = percent.map { "Energy measurements cover \($0) of elapsed time." }
            ?? "Energy measurement coverage is unavailable."

        let temperatureScreen = receipt.temperatureScreen.flatMap { screen in
            finite(screen.floorC).map { floor in
                "<p class=\"fine note\"><strong>Temperature screening:</strong> excluded \(screen.excludedSamples) of \(screen.observedSamples) present in-window readings at or below \(escaped(String(floor))) °C. Power and energy were not screened.</p>"
            }
        } ?? ""
        let coverageBreakdown = receipt.coverageBreakdown.map { breakdown in
            """
            <h3>Elapsed coverage breakdown</h3>
            <p class="fine">Disjoint elapsed milliseconds within the window; a long gap takes precedence over missing power. Uncovered edges lack an adjacent sample pair. This is system GPU sensor coverage, not time spent rendering or a safety score.</p>
            <dl aria-label="Elapsed coverage breakdown">
              <div class="stat"><dt>Integrated</dt><dd>\(breakdown.integratedMs) ms</dd></div>
              <div class="stat"><dt>Long gaps</dt><dd>\(breakdown.longGapMs) ms</dd></div>
              <div class="stat"><dt>Missing power</dt><dd>\(breakdown.missingPowerMs) ms</dd></div>
              <div class="stat"><dt>Uncovered edges</dt><dd>\(breakdown.uncoveredEdgeMs) ms</dd></div>
            </dl>
            """
        } ?? ""
        let sampleAvailability = receipt.sampleAvailability.map { availability in
            let excluded = availability.temperatureExcludedSamples.map {
                "<p class=\"fine\">Temperature screening excluded \($0) of the present temperature samples. Exclusions are not missing readings.</p>"
            } ?? ""
            return """
            <section class="pane" aria-labelledby="sample-availability">
              <h2 id="sample-availability">In-window sample availability</h2>
              <p class="fine">Counts of recorded observations, not duration coverage or a hardware assessment. An explicit zero is a present value, and unavailable readings stay unknown.</p>
              <dl>
                <div class="stat"><dt>GPU power</dt><dd>\(availability.gpuWatts.presentSamples) present / \(availability.gpuWatts.missingSamples) missing</dd></div>
                <div class="stat"><dt>GPU temperature</dt><dd>\(availability.gpuTemperature.presentSamples) present / \(availability.gpuTemperature.missingSamples) missing</dd></div>
                <div class="stat"><dt>Memory pressure</dt><dd>\(availability.memoryPressure.presentSamples) present / \(availability.memoryPressure.missingSamples) missing</dd></div>
                <div class="stat"><dt>Swap usage</dt><dd>\(availability.swapBytes.presentSamples) present / \(availability.swapBytes.missingSamples) missing</dd></div>
              </dl>
              \(excluded)
            </section>
            """
        } ?? ""
        let cards = [
            card("Peak GPU power", power, "Highest reported system GPU sample; not total machine draw."),
            card("Peak observed temperature", temperature, "Highest source-reported GPU sensor temperature; not a hotspot. Averages stay averages."),
            card("GPU energy covered", wattHours, "Estimate over covered intervals only; missing time is not treated as zero."),
            card("Swap delta", swap, "Last known minus first known machine swap usage; not bytes written or caused by the render."),
        ].joined(separator: "\n")

        return """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
        <title>RenderReceipt | GPU measurement receipt</title>
        <style>
        :root{color-scheme:dark;--bg:#0a1220;--surface:#101d2e;--line:#26384f;--text:#edf4ff;--muted:#a8bdd5;--signal:#7ef2c3;--warning:#ffd78a;--danger:#ffb8ae}
        *{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--text);font:16px/1.5 system-ui,-apple-system,BlinkMacSystemFont,sans-serif}
        main{width:min(1120px,100%);padding:44px 24px 26px;margin:auto}.hero{border:1px solid var(--line);border-radius:26px;padding:clamp(22px,5vw,48px);background:radial-gradient(ellipse at 100% 0,#233a4e,transparent 65%),var(--surface)}
        .eyebrow,.label{font-size:.75rem;font-weight:750;letter-spacing:.11em;text-transform:uppercase;color:var(--signal);margin:0}.hero h1{font-size:clamp(2rem,6vw,4.25rem);line-height:1.02;letter-spacing:-.055em;margin:.32em 0 .24em}.hero p:last-child{margin:.8em 0 0;max-width:56ch;color:var(--muted)}
        .window{display:flex;gap:.6rem;flex-wrap:wrap;margin:1.4rem 0 0}.pill{border:1px solid var(--line);background:#0d1929;border-radius:999px;padding:.33rem .75rem;color:var(--text);font-size:.83rem}
        section{margin:27px 0}.cards{display:grid;grid-template-columns:repeat(4,minmax(0,1fr));gap:12px}.card,.pane{border:1px solid var(--line);border-radius:18px;background:var(--surface);padding:19px}.card h3{font-size:.9rem;font-weight:650;color:var(--muted);margin:0}.card p{margin:.5rem 0 0}.value,.stat dd{font-variant-numeric:tabular-nums;font-weight:740}.value{font-size:clamp(1.08rem,2.5vw,1.85rem);overflow-wrap:anywhere;letter-spacing:-.025em}.explain,.fine{font-size:.85rem;color:var(--muted)}.unknown{color:var(--muted)}
        h2{font-size:1.28rem;margin:0 0 .78rem;letter-spacing:-.025em}.split{display:grid;grid-template-columns:minmax(0,1.55fr) minmax(0,1fr);gap:12px}.pane p{margin:.55rem 0}.gauge{display:block;width:100%;height:12px;margin:.9rem 0 .6rem;background:#283a50;border-radius:8px;overflow:hidden}.gauge svg{display:block;width:100%;height:100%}
        dl{margin:1rem 0 0}.stat{display:flex;gap:1rem;justify-content:space-between;padding:.52rem 0;border-top:1px solid var(--line)}.stat dt{color:var(--muted)}.stat dd{margin:0;text-align:right;overflow-wrap:anywhere}.normal{color:var(--signal)}.warning{color:var(--warning)}.critical{color:var(--danger)}
        footer{font-size:.86rem;color:var(--muted);border-top:1px solid var(--line);padding:15px 0 0;margin:26px 0 0}footer p{margin:.25rem 0}.note{border-left:3px solid var(--signal);padding:.2rem 0 .2rem .75rem}
        @media(max-width:820px){.cards{grid-template-columns:repeat(2,minmax(0,1fr))}}@media(max-width:610px){main{padding:16px 12px}.split,.cards{grid-template-columns:1fr}.card,.pane{padding:16px}}
        @media print{:root{color-scheme:light;--bg:#fff;--surface:#fff;--line:#acbac8;--text:#102033;--muted:#31465d;--signal:#07573b;--warning:#694600;--danger:#8c1d15}.hero,.pill{background:#fff}.card,.pane{break-inside:avoid}.gauge{background:#e3e9ef;print-color-adjust:exact}main{padding:10px}}
        </style>
        </head>
        <body>
        <main>
        <header class="hero">
          <p class="eyebrow">RenderReceipt / Local measurement</p>
          <h1>GPU measurement receipt</h1>
          <p>A system-wide view of the GPU and memory during the capture window. This is an observation, not a per-process attribution or a safety verdict.</p>
          <div class="window"><span class="pill">Elapsed \(duration(receipt.durationMs))</span><span class="pill">\(receipt.sampleCount) samples</span><span class="pill">System GPU</span></div>
        </header>
        <section aria-labelledby="metrics">
          <h2 id="metrics">Measured peaks and totals</h2>
          <div class="cards">
        \(cards)
          </div>
        \(temperatureScreen)
        </section>
        <div class="split">
        <section class="pane" aria-labelledby="coverage">
          <h2 id="coverage">Measurement coverage</h2>
          <p><strong>\(escaped(coverageText))</strong><br><span class="fine">\(duration(energy.coverageMs)) covered out of \(duration(receipt.durationMs)) elapsed</span></p>
          <div class="gauge" role="img" aria-label="\(escaped(coverageAccessible))">
            <svg viewBox="0 0 10000 100" preserveAspectRatio="none" focusable="false" aria-hidden="true"><rect width="\(gaugeWidth)" height="100" fill="#7ef2c3"/></svg>
          </div>
          <p class="fine">Intervals are integrated only when both GPU power samples are present and the gap meets the configured limit. This bar shows the covered fraction, not a timeline.</p>
          <dl>
            <div class="stat"><dt>Integrated intervals</dt><dd>\(energy.integratedIntervals)</dd></div>
            <div class="stat"><dt>Skipped for long gaps</dt><dd>\(energy.skippedGaps)</dd></div>
            <div class="stat"><dt>Skipped for missing power</dt><dd>\(energy.skippedMissing)</dd></div>
            <div class="stat"><dt>Maximum allowed gap</dt><dd>\(duration(energy.maxGapMs))</dd></div>
          </dl>\(coverageBreakdown)
        </section>
        <section class="pane" aria-labelledby="pressure">
          <h2 id="pressure">System memory pressure</h2>
          <p class="fine">Counts of classified samples, not time spent at each level.</p>
          <dl>
            <div class="stat"><dt>Normal</dt><dd class="normal">\(receipt.pressureCounts.normal)</dd></div>
            <div class="stat"><dt>Warning</dt><dd class="warning">\(receipt.pressureCounts.warning)</dd></div>
            <div class="stat"><dt>Critical</dt><dd class="critical">\(receipt.pressureCounts.critical)</dd></div>
          </dl>
          <p class="fine note">Unknown sensor readings stay unknown. Sampling can miss peaks and does not measure local hardware hotspots.</p>
        </section>
        </div>\(sampleAvailability)
        <footer>
          <p>Portable, offline summary. No prompts, commands, paths, device names or absolute timestamps are included.</p>
          <p>Receipt schema 1. Energy is GPU watt-hours over measured intervals; this is not energy for the full machine or the individual task.</p>
        </footer>
        </main>
        </body>
        </html>
        """
    }

    private static func finite(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return value == 0 ? 0 : value
    }

    private static func finiteNonnegative(_ value: Double?) -> Double? {
        guard let value = finite(value), value >= 0 else { return nil }
        return value
    }

    private static func validFraction(_ value: Double) -> Double? {
        guard value.isFinite, value >= 0, value <= 1 else { return nil }
        return value == 0 ? 0 : value
    }

    private static func optional<T>(_ value: T?) -> Any {
        guard let value else { return NSNull() }
        return value
    }

    private static func fixed(_ value: Double, digits: Int) -> String {
        String(format: "%.*f", locale: displayLocale, digits, value)
    }

    private static func percentage(_ fraction: Double) -> String {
        if fraction > 0, fraction < 0.0005 { return "<0.1%" }
        if fraction > 0.9995, fraction < 1 { return ">99.9%" }
        return fixed(fraction * 100, digits: 1) + "%"
    }

    private static func duration(_ milliseconds: Int64) -> String {
        if milliseconds >= 1_000 { return fixed(Double(milliseconds) / 1_000, digits: 2) + " s" }
        return "\(milliseconds) ms"
    }

    private static func signedBytes(_ bytes: Int64) -> String {
        if bytes == 0 { return "0 B" }
        let sign = bytes < 0 ? "−" : "+"
        let magnitude = bytes.magnitude
        if magnitude >= 1_073_741_824 {
            return sign + fixed(Double(magnitude) / 1_073_741_824, digits: 2) + " GiB"
        }
        if magnitude >= 1_048_576 {
            return sign + fixed(Double(magnitude) / 1_048_576, digits: 2) + " MiB"
        }
        if magnitude >= 1_024 {
            return sign + fixed(Double(magnitude) / 1_024, digits: 2) + " KiB"
        }
        return "\(sign)\(magnitude) B"
    }

    private static func formattedEnergy(_ value: Double) -> String {
        if value > 0, value < 0.0001 { return "<0.0001 Wh" }
        return fixed(value, digits: 4) + " Wh"
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    private static func card(_ label: String, _ value: String?, _ explanation: String) -> String {
        let displayValue = value ?? "Not available"
        let additionalClass = value == nil ? " unknown" : ""
        return """
        <article class="card"><h3>\(escaped(label))</h3><p class="value\(additionalClass)">\(escaped(displayValue))</p><p class="explain">\(escaped(explanation))</p></article>
        """
    }
}

