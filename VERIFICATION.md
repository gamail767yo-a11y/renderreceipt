# RenderReceipt 0.2.0 verification

Built and tested on fresh Linux source with the official, signed Swift 6.4.4 compiler. `swift test`: 135 passed (94 core + 41 CLI), zero failures. Original energy calculations were independently verified on four synthetic windows. The real `swift run` entrypoint produced JSON and HTML for the bundled example and the temperature screening fixture. `evidence/` contains those results plus checked local browser snapshots of the new audit note (Chromium 161.0.8219.4 at 1200 and 390 px, no external requests, page errors or horizontal overflow).

With `--gpu-temp-floor-c 10`, the new fixture has exactly 2 excluded of 2 observed in-window temperature readings and 1 missing temperature. The peak changes from 10 °C to unknown while 40 J of full-coverage energy stays identical. With no flag, results retain the prior shape/behavior; screening never turns missing power into zero. The CLI also tests equivalent older-shape macmon input synthetically.

No Apple Silicon sensors, real render, collector process, GPU hotspot, process attribution or hardware safety threshold was verified. macmon-native source import is pinned to the documented 0.12.3 shape; old sensors and macOS versions vary. Only the fixture/template output is shown; do not equate 10 °C with a general cutoff for devices.
