# Changelog

## 0.3.0 (unreleased)

- Explain elapsed GPU energy coverage with an opt-in breakdown of integrated, long-gap, missing-power, and unbracketed edge time.
- Count present and missing in-window observations per metric with an opt-in availability report. Explicit zero remains present; temperature exclusions are distinguished from absent observations.
- Verify equivalent normalized CSV and NDJSON receipts on synthetic capture pairs.
- Verify the exact extracted Linux x86-64 and macOS arm64 candidate archives with the combined opt-in flags. Include their guides and build checkout metadata.

The default v1 JSON and HTML report remain unchanged. These development
builds do not establish physical sensor accuracy, device safety, wall or
per-process energy, or full OS/architecture compatibility. No release is
published by the CI packaging workflow.

## 0.2.0

See the [published release](https://github.com/gamail767yo-a11y/renderreceipt/releases/tag/v0.2.0)
and the historical [verification](VERIFICATION.md), including optional
explicit temperature-quality screening.
