#!/usr/bin/env python3
"""Check the real CLI on local invented data only. No collector is invoked."""
import argparse
import json
import math
import subprocess
from fractions import Fraction
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

def hand_sample_summary(fixture):
    """Overlapping baseline: ordinary peak/count/delta arithmetic."""
    header, *rows = [json.loads(line) for line in fixture.read_text().splitlines()]
    inside = [row for row in rows if header["render_start_ms"] <= row["at_ms"] <= header["render_end_ms"]]
    swap = [row["swap_bytes"] for row in inside if row.get("swap_bytes") is not None]
    return dict(
        duration_ms=header["render_end_ms"]-header["render_start_ms"], sample_count=len(inside),
        peak_gpu_watts=max((row["gpu_watts"] for row in inside if row.get("gpu_watts") is not None), default=None),
        peak_gpu_temperature_c=max((row["gpu_temp_c"] for row in inside if row.get("gpu_temp_c") is not None), default=None),
        pressure_counts={name:sum(row.get("memory_pressure")==name for row in inside)
                         for name in ("normal","warning","critical")},
        swap_delta_bytes=swap[-1]-swap[0] if len(swap)>=2 else None,
    )

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path, help="local compiled render-receipt executable")
    args=parser.parse_args()
    binary=args.binary.resolve(strict=True)
    completed=[]
    # Analytical, not a duplicate of the implementation's integration algorithm.
    # partial: 25 J at 1000..2000 plus 80 J at 2000..4000.
    # 3000 ms cap additionally covers 6000..9000, (70+110)/2 * 3 = 270 J.
    # full: 15 J at 1000..2000 plus 25 J at 2000..3000.
    for name, gap, joules, duration, integral, skipped_gap, skipped_missing in (
        ("partial",2000,105,3000,2,1,2),
        ("partial",3000,375,6000,3,0,2),
        ("full",2000,40,2000,2,0,0),
        ("unavailable",2000,None,0,0,0,2),
    ):
        input_file=ROOT/"fixtures"/f"{name}.ndjson"
        report=json.loads(subprocess.check_output(
            [str(binary),str(input_file),"--format","ndjson","--max-gap-ms",str(gap)],text=True,timeout=10))
        baseline=hand_sample_summary(input_file)
        assert all(report[key]==value for key,value in baseline.items()), (name, baseline, report)
        energy=report["energy"]
        assert energy["coverage_ms"]==duration and math.isclose(energy["coverage_fraction"],duration/baseline["duration_ms"]), energy
        assert energy["integrated_intervals"]==integral and energy["skipped_gaps"]==skipped_gap and energy["skipped_missing"]==skipped_missing, energy
        if joules is None:
            assert energy["watt_hours"] is None, energy
        else:
            assert math.isclose(energy["watt_hours"],float(Fraction(joules,3600)),rel_tol=1e-10), energy
        completed.append(dict(fixture=name,max_gap_ms=gap,expected_joules=joules,covered_ms=duration,
                              window_ms=baseline["duration_ms"],in_window_samples=baseline["sample_count"]))
    print(json.dumps({"scope":"Synthetic input; no hardware or process readings.",
                      "matched":len(completed),"cases":completed},indent=2))

if __name__=="__main__":
    main()
