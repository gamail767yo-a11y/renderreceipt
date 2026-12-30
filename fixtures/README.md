# Synthetic captures and hand checks

None of these records came from a Mac or a model. The power and temperature
numbers are invented so the report can be checked by hand.

- `partial.ndjson` (also `--demo`), render range 1–9 s: the first valid
  segment is clipped to 1–2 s, yielding 25 J. The next valid segment yields
  80 J. The remaining 5 s (from 4 s through 9 s on the capture clock) are not
  silently filled: two adjacent intervals lack power and another is too long.
  At the default 2 s maximum gap, 3 of 8 seconds are covered and estimated
  energy for that coverage is **105 J** (0.02917 Wh).
- `partial.csv`: the same partial capture encoded in the normalized CSV schema.
  At a 3 s maximum gap, both formats also cover 6 of 8 seconds and estimate
  **375 J** (0.10417 Wh).
- `full.ndjson`: both accepted pairs are clipped at the window start or
  end. 15 J plus 25 J covers the 2 s window, totaling **40 J** (0.01111 Wh).
- `unavailable.ndjson`: no complete power interval is available. Energy
  must be unavailable, not zero. The in-window temperature is still reported.
- `unavailable.csv`: the same unavailable capture; blank power and swap cells
  remain unknown. `swift test` compares the entire CSV/NDJSON JSON receipts for
  both pairs, including coverage in milliseconds and energy in watt-hours.
- `macmon-partial.ndjson`: the same partial data in the published macmon
  field format, with synthetic absolute timestamps. Bounds
  `1797724801000` and `1797724809000` reproduce the normalized partial receipt.

Reproduce the independent arithmetic checks:

```sh
swift build
python3 scripts/compare.py .build/debug/render-receipt
```

Ordinary maximum/count/delta calculations verify the overlapping summaries;
the expected energy values are computed separately by hand. This checks a
calculation on a known fixture, not sensor accuracy or energy attribution.

`temperature-sentinel.ndjson` is synthetic: three samples in a 2-second window, two reported GPU temperatures (2.4 °C and 10 °C) and one null. At `--gpu-temp-floor-c 10`, exactly 2 of 2 observed readings are excluded and the peak becomes null. Energy remains 40 J and full coverage because the recorded power samples are independent.
