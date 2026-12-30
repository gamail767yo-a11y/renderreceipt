# Count actual in-window sensor observations

The development CLI accepts the optional `--sample-availability` flag in
addition to the existing gap and temperature-screen policies:

```sh
swift run render-receipt fixtures/partial.ndjson --sample-availability --output json
swift run render-receipt fixtures/temperature-sentinel.ndjson --gpu-temp-floor-c 10 --sample-availability --output html > receipt.html
```

The first synthetic capture has five sample rows within the inclusive
window. The optional v1 JSON object is:

```json
{
  "gpu_watts": {"present_samples": 4, "missing_samples": 1},
  "gpu_temperature_c": {"present_samples": 5, "missing_samples": 0},
  "memory_pressure": {"present_samples": 5, "missing_samples": 0},
  "swap_bytes": {"present_samples": 4, "missing_samples": 1}
}
```

This is the value of the new top-level `sample_availability` field. Every
present-plus-missing pair equals `sample_count`. Explicitly recorded zero
is present; absent or null is missing. Observations outside the window do
not enter these counts, even if they bracket an accepted energy interval.

When a temperature floor is requested, the optional
`temperature_excluded_samples` count is a subset of **present**
temperature values. For the second synthetic capture, two temperatures
are present, one missing and two of the present temperatures are excluded
by the explicit floor. Exclusion is not absence, and the chosen cutoff is
not a recommended device threshold. No cutoff is inferred.

These are counts of observations, not elapsed sensor coverage, GPU active time
or hardware safety. Compare them with `--coverage-breakdown` when you need
elapsed interval evidence. The two flags can coexist and neither changes
energy integration, peaks or other existing fields. Without the new flag,
the JSON and HTML retain the previous output shape.

The [macmon M4 temperature report](https://github.com/vladkens/macmon/issues/12)
describes sensor values disappearing in some states and newer producers
representing unavailable readings as null. RenderReceipt does not correct
sensor readings or claim hardware compatibility; it documents which
observations were present in the supplied capture.
