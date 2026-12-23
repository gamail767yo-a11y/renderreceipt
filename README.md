# RenderReceipt

**[▶ Watch the short video walkthrough (MP4)](https://github.com/gamail767yo-a11y/renderreceipt/releases/download/v0.2.0/renderreceipt-motion.mp4)**

**Turn one local render's sensor samples into a report you can compare or share.**

RenderReceipt reads a saved NDJSON or CSV capture and reports the part of the render window that your samples actually cover. It estimates **GPU sensor energy in watt-hours**, shows observed temperature and memory-pressure data, and keeps gaps visible. It does not collect sensors, start renders, control fans, or change macOS safeguards.

[**View the synthetic receipt online — no installation**](https://gamail767yo-a11y.github.io/renderreceipt/).

**Example: one synthetic two-second capture, with and without an explicit temperature-quality cutoff.**

| Same input | Original report | With `--gpu-temp-floor-c 10` |
| --- | --- | --- |
| Peak GPU temperature | 10 °C | Unknown (2 reported values excluded) |
| GPU sensor energy, covered only | 0.0111 Wh (40 J) | 0.0111 Wh (40 J) |
| Coverage | 100% | 100% |

<img src="evidence/temperature-screened-1200.png" alt="Synthetic RenderReceipt: temperature not available, 0.0111 Wh measured-interval estimate, 100 percent coverage, and explicit exclusion note" width="700">

[Original JSON](evidence/temperature-unscreened.json) • [Screened JSON](evidence/temperature-screened.json) • [Mobile screenshot](evidence/temperature-screened-390.png) • [Verification](VERIFICATION.md)

**No-install demo:** [Download the source ZIP](https://github.com/gamail767yo-a11y/renderreceipt/archive/refs/heads/main.zip), unzip it, and open `evidence/temperature-screened.html` in a browser. No Swift, Mac, or sensor data required to view the bundled receipt.

**Checked quickstart:** [GitHub Actions](https://github.com/gamail767yo-a11y/renderreceipt/actions/runs/51008860337) passed `swift test` and the JSON/HTML demo commands on Linux and macOS runners. The fixture data is invented: it is not an Apple Silicon measurement and its cutoff is not a recommended device threshold.

## Install on an Apple Silicon Mac

On Apple Silicon with macOS 13 or newer, the [Homebrew formula](https://github.com/gamail767yo-a11y/homebrew-tap/blob/main/Formula/render-receipt.rb) installs the published binary and its resource bundle. The package name is `render-receipt`, with a hyphen:

```sh
brew install gamail767yo-a11y/tap/render-receipt
render-receipt --demo --output json
```

The demo reads bundled synthetic data, not live sensors. For Linux or an Intel Mac, see the source build below; this formula is ARM-only.

## Try it from source

Use [Swift 6.0 or newer](https://www.swift.org/install/) with Swift Package Manager. The source package targets macOS 13 or newer and supports Linux for offline analysis. Open the extracted source folder and run:

```sh
swift run render-receipt --demo
swift run render-receipt --demo --output html > receipt.html
```

The demo uses invented data. It does not need an Apple Silicon Mac, an AI model, or a GPU. It makes no claim about any real device. Open `receipt.html` locally in a browser or keep the default JSON output for analysis.

Run on a capture you acquired elsewhere:

```sh
swift run render-receipt ./capture.ndjson --output json
swift run render-receipt ./capture.csv --format csv --output html > receipt.html
swift run render-receipt - --max-gap-ms 1500 < ./capture.ndjson
```

Exit status **0** means a report was produced, not that a render or device is safe. Invalid input or arguments exit **2**.

## Collect first, report second

1. Start a monitor you already use on the computer doing the render. Record the render's start and end separately on the same clock as the samples. Capture a sample before and after those boundaries when practical.
2. Map the sampler's fields and timestamps to the input format below. Keep unavailable fields missing; do not fill them with zero.
3. Run RenderReceipt anywhere with Swift. Compare like for like: same machine, model, workload settings, power/sensor source, sampling rate, and gap rule. Background tasks may change system-wide GPU power even when your renderer hasn't changed.

On Apple Silicon, [macmon](https://github.com/vladkens/macmon/blob/v0.12.3/readme.md) is one possible **collector**. The optional importer targets the macmon 0.12.3 `pipe` record layout. Run a finite foreground capture separately from RenderReceipt, then supply the actual render start and end as Unix epoch **milliseconds** on the same clock:

```sh
macmon pipe --soc-info -s 30 -i 1000 > macmon.ndjson

# Set START_EPOCH_MS and END_EPOCH_MS to the recorded render bounds.
swift run render-receipt ./macmon.ndjson --format macmon-pipe \
  --render-start-ms "$START_EPOCH_MS" --render-end-ms "$END_EPOCH_MS" \
  --output html > receipt.html
```

This capture example neither starts nor modifies a render. Pick a sample count long enough for the run you are already measuring. The importer uses `gpu_power`, `temp.gpu_temp_avg`, `memory.swap_usage`, and the numeric `memory.pressure_level` when present. It expects time-zone-qualified RFC 3339 timestamps. A capture marked `soc.vm=true` does not provide physical GPU power or temperature; the output treats those readings as unavailable. Do not feed older exports that encode unavailable sensors as ordinary zeroes. When an input sensor is absent or null, it remains unknown. Raw macmon logs may include additional device information; share the report rather than the raw capture.

## Capture format

The first NDJSON record defines the render bounds in milliseconds. Sample times must increase strictly and use the same clock as the bounds. A sample can be outside the window to anchor interpolation at a boundary. Normalized time fields are nonnegative integers. Blank CSV cells and missing or null NDJSON metrics represent unavailable observations. Files must be regular files (not symlinks), or use stdin. Input is limited to 16 MiB.

```jsonl
{"schema_version":1,"format":"renderreceipt","render_start_ms":0,"render_end_ms":1000}
{"at_ms":0,"gpu_watts":10,"gpu_temp_c":50,"memory_pressure":"normal","swap_bytes":0}
{"at_ms":1000,"gpu_watts":14,"gpu_temp_c":54}
```

CSV uses an explicit metadata row, then the exact column order:

```csv
renderreceipt,1,0,1000
at_ms,gpu_watts,gpu_temp_c,memory_pressure,swap_bytes
0,10,50,normal,0
1000,14,54,,
```

| Field | Meaning |
| --- | --- |
| `at_ms` | Capture millisecond; use elapsed time when possible |
| `gpu_watts` | Power from a system GPU sensor in watts, not GPU utilization or wall power |
| `gpu_temp_c` | Temperature reported by the selected GPU sensor in °C; an average is not a hotspot |
| `memory_pressure` | `normal`, `warning`, or `critical`, when the collector actually reports a state |
| `swap_bytes` | Observed swap usage in bytes; not the number of bytes written |

The analyzer integrates only adjacent pairs with both power readings present and a gap at most `--max-gap-ms` (default **2,000 ms**). It clips each eligible pair to the render window, assumes linear change inside the pair, and divides watt-seconds by 3,600 to get watt-hours. It does not bridge missing power, extrapolate beyond the first or last sample, or fill uncovered time. In the small example above, the one valid second at an average 12 W is 12 joules, or about 0.00333 Wh.

## Read the results

- **Energy is for the covered part of the window and the GPU sensor only. `energy.coverage_fraction` is integrated time divided by total render duration, not the fraction of samples included. When energy is unknown it is `null`, not zero.** A short part of a run can have a small Wh value without being more efficient. Compare duration and coverage first.
- **Temperature and pressure are observations.** A sampled maximum is not the hottest point on a chip or a guarantee about what occurred between samples.
- **Pressure and swap are not an SSD wear diagnosis. Pressure counts are numbers of samples, not time spent at a state. Swap delta is last known usage minus first known usage; it can be negative.** Changes coincide with the sampled window; they are not attributed to one app by this tool.
- **No hardware safety threshold is inferred.** Follow [Apple's use and ventilation guidance](https://support.apple.com/en-us/102336) for Mac laptops. The tool is not a hardware diagnostic, thermal controller, or substitute for system protections.

## Related tools and data

[macmon](https://github.com/vladkens/macmon) supplies live readings, charts and JSON exports; RenderReceipt does not replace it. [Phosphene's December 20, 2026 benchmark snapshot](https://phosphene.video/benchmarks/) counted over 200,000 local render records (video, images, music, and other workloads) across over 5,600 Macs in a rolling 90-day window. That was Phosphene's published telemetry, not our adoption, a thermal study, or a benchmark of this package. RenderReceipt complements those duration-oriented comparisons by summarizing a single captured run.

## Development

```sh
swift test
```

The tests and built-in demonstration use synthetic inputs, not measured temperatures or power on real hardware. RenderReceipt runs locally and does not upload data. Review any report before sharing, since measurements can reveal workload and device usage patterns.


### Account for reported low-value sensor sentinels

A [public macmon report on M4](https://github.com/vladkens/macmon/issues/12)
describes unavailable GPU temperature appearing numerically low in older or
headless captures. The maintainer noted in November 2026 that newer macmon
releases drop readings at or below 10 °C, returning null for a powered-down
GPU. Prefer exports that explicitly use null for missing sensors.

If you intentionally choose a cutoff for an older or synthetic capture,
`--gpu-temp-floor-c C` excludes **present in-window GPU temperature** readings
at or below finite `C` (−273.15 through 1000). The default does not guess a
cutoff. The JSON `temperature_screen` and HTML note record the chosen cutoff,
number observed and number excluded. If none remain, peak temperature is null.
Energy, power, pressure and swap are unchanged. A cutoff is an explicit data
quality policy, never a hardware safety threshold or an inference that a
particular sample was definitely invalid.

```sh
swift run render-receipt fixtures/temperature-sentinel.ndjson --gpu-temp-floor-c 10
```

This synthetic input has two reported temperatures at or below the supplied
cutoff, one missing temperature, and complete 40-joule energy data. The two
exclusions are independent of the energy coverage. No Mac is needed to run it.

[MIT License](LICENSE).
