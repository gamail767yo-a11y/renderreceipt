# Explain elapsed energy coverage

Use the opt-in `--coverage-breakdown` flag on one explicit capture to see why
only part of its render window contributes to the existing GPU energy estimate.
With no flag, the v1 JSON and HTML output remain unchanged.

```sh
swift run render-receipt fixtures/partial.ndjson --coverage-breakdown --output json
swift run render-receipt fixtures/partial.ndjson --coverage-breakdown --output html > receipt.html
```

This bundled capture is synthetic. With the default 2,000 ms gap limit, the
optional v1 JSON object is:

```json
"coverage_breakdown": {
  "integrated_ms": 3000,
  "long_gap_ms": 3000,
  "missing_power_ms": 2000,
  "uncovered_edge_ms": 0
}
```

The four integer millisecond values are disjoint and sum to the elapsed
8,000 ms window. Each adjacent sample pair is clipped to the render bounds:
a gap exceeding the configured limit is classified first, including when a
power endpoint is absent; otherwise a missing power endpoint contributes to
missing-power time; an eligible pair contributes to integrated time.
Uncovered edges are time not bracketed by any pair, including the entire
window if no pair overlaps. Outside samples may anchor a boundary without
adding in-window sample counts. This is a breakdown of elapsed sensor
coverage, not a timeline of the rendering process or a hardware safety score.

In this fixture the two eligible intervals account for 105 J. Increasing
`--max-gap-ms 3000` includes the three-second pair and gives 6,000 ms
integrated, 0 ms long gap, 2,000 ms missing power and 0 ms uncovered edges.
That estimates 375 J. The flag alone does not change the energy estimate,
coverage fraction, interval counts, peaks or temperature screening; changing
the gap limit deliberately changes the eligibility rule as before.

If no interval is eligible, existing energy remains unknown (JSON null), not
zero. The new additive object exposes no raw rows, input paths or absolute
timestamps. The same four durations appear as exact millisecond values in
the self-contained HTML report.
