#!/usr/bin/env bash
# Build and smoke-test a relocatable release archive on its actual CI runner.
set -Eeuo pipefail
trap 'echo "Packaging failed at line $LINENO." >&2' ERR
cd "$(dirname "$0")/.."
root="$PWD"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
os="$(uname -s)"
arch="$(uname -m)"
platform=
case "$os" in
    Linux) platform=linux; build_flags=(-c release --static-swift-stdlib) ;;
    Darwin) platform=macos; build_flags=(-c release) ;;
    *) echo "Unsupported packaging host: $os" >&2; exit 2 ;;
esac
mkdir -p "$root/dist-release"
# An isolated build ensures the resource bundle cannot silently be found via a
# developer checkout. Move it into the package before any packaged invocation.
swift build --scratch-path "$work/build" "${build_flags[@]}"
bin_dir="$(swift build --scratch-path "$work/build" "${build_flags[@]}" --show-bin-path)"
version_line="$("$bin_dir/render-receipt" --version)"
[[ "$version_line" =~ ^render-receipt[[:space:]]([0-9]+\.[0-9]+\.[0-9]+)$ ]]
version="${BASH_REMATCH[1]}"
name="renderreceipt-v${version}-${platform}-${arch}"
stage="$work/$name"
mkdir -p "$stage"
install -m 0755 "$bin_dir/render-receipt" "$stage/render-receipt"
bundles=()
for candidate in "$bin_dir"/RenderReceipt_RenderReceiptCLI.resources "$bin_dir"/RenderReceipt_RenderReceiptCLI.bundle; do
    if [ -d "$candidate" ]; then bundles+=("$candidate"); fi
done
if [ "${#bundles[@]}" -ne 1 ]; then
    echo "Expected exactly one Swift package resource bundle." >&2
    ls -la "$bin_dir" >&2
    exit 1
fi
echo "Including Swift resource bundle: $(basename "${bundles[0]}")"
mv "${bundles[0]}" "$stage/"
cp LICENSE README.md VERIFICATION.md CHANGELOG.md "$stage/"
cp -R evidence fixtures "$stage/"
mkdir "$stage/docs"
cp docs/coverage-breakdown.md docs/sample-availability.md "$stage/docs/"
printf 'RenderReceipt v%s development CI artifact (not a published release).\n' "$version" > "$stage/START-HERE.txt"
cat >> "$stage/START-HERE.txt" <<'DOC'
Compiled for the OS/architecture in the archive name.
Extract this archive and keep the companion Swift resource bundle beside
render-receipt. From the extracted directory:
  ./render-receipt --version
  ./render-receipt --demo
  ./render-receipt fixtures/temperature-sentinel.ndjson --gpu-temp-floor-c 10 --output html > receipt.html
  ./render-receipt fixtures/partial.ndjson --coverage-breakdown --sample-availability
Open receipt.html in a browser. All included demo data is synthetic and is
not evidence of real hardware performance or a safety threshold.
The executable was exercised on its build runner only. Linux builds use the
Debian trixie Swift toolchain with static Swift standard library linkage but
still depend on compatible Linux system libraries (see BUILD-INFO.txt).
macOS builds are not a separately notarized distribution and are tested only
on the recorded runner OS/architecture, not all supported versions.
Refer to README.md and LICENSE for the source project.
DOC
{
    printf 'Version string: v%s\nBuild checkout: %s\nCI run: %s\n' "$version" "${GITHUB_SHA:-$(git rev-parse HEAD)}" "${GITHUB_RUN_ID:-local}"
    uname -a
    swift --version
    if [ "$os" = Linux ]; then
        ldd "$stage/render-receipt" | tee "$work/ldd.txt"
        if grep -Eq 'not found|/usr/local/swift/' "$work/ldd.txt"; then
            echo 'Unexpected missing or toolchain-specific dynamic dependencies.' >&2
            exit 1
        fi
    else
        otool -L "$stage/render-receipt"
    fi
} > "$stage/BUILD-INFO.txt"
echo "Smoke testing staged archive contents."
test "$("$stage/render-receipt" --version)" = "$version_line"
"$stage/render-receipt" --demo > "$stage/smoke-demo.json"
"$stage/render-receipt" "$stage/fixtures/temperature-sentinel.ndjson" --gpu-temp-floor-c 10 > "$stage/smoke-screened.json"
"$stage/render-receipt" "$stage/fixtures/temperature-sentinel.ndjson" --gpu-temp-floor-c 10 --output html > "$stage/smoke-screened.html"
grep -q 'Temperature screening:' "$stage/smoke-screened.html"
tar -czf "$root/dist-release/$name.tar.gz" -C "$work" "$name"
mkdir "$work/extracted"
tar -xzf "$root/dist-release/$name.tar.gz" -C "$work/extracted"
extracted="$work/extracted/$name"
# Test the exact archive after extraction (not just the build directory).
echo "Smoke testing extracted archive."
test "$("$extracted/render-receipt" --version)" = "$version_line"
test -f "$extracted/docs/coverage-breakdown.md"
test -f "$extracted/docs/sample-availability.md"
(
    cd "$extracted"
    ./render-receipt --demo > "$work/replayed-demo.json"
    ./render-receipt fixtures/temperature-sentinel.ndjson --gpu-temp-floor-c 10 > "$work/replayed-screened.json"
    ./render-receipt fixtures/temperature-sentinel.ndjson --gpu-temp-floor-c 10 --output html > "$work/replayed-screened.html"
    ./render-receipt fixtures/partial.ndjson --coverage-breakdown --sample-availability > "$work/replayed-expanded.json"
    ./render-receipt fixtures/partial.ndjson --coverage-breakdown --sample-availability --output html > "$work/replayed-expanded.html"
)
# Compare parsed JSON instead of formatting, including energy and exclusions.
swift -e 'import Foundation
let paths = CommandLine.arguments.suffix(4).map { URL(fileURLWithPath: $0) }
for pair in stride(from: 0, to: 4, by: 2) {
    guard let actual = try JSONSerialization.jsonObject(with: Data(contentsOf: paths[pair])) as? NSDictionary,
          let expected = try JSONSerialization.jsonObject(with: Data(contentsOf: paths[pair + 1])) as? NSDictionary,
          actual == expected else { fatalError("Packaged CLI smoke output differs from saved evidence") }
}' "$work/replayed-demo.json" "$root/evidence/demo.json" "$work/replayed-screened.json" "$root/evidence/temperature-screened.json"
cmp "$work/replayed-screened.html" "$extracted/smoke-screened.html"
# The actual extracted binary must expose both new opt-ins, not just report
# their version. Removing the two optional sections restores the old receipt.
swift -e 'import Foundation
let paths = CommandLine.arguments.suffix(2).map { URL(fileURLWithPath: $0) }
func require(_ condition: Bool, _ detail: String) {
    if !condition { fatalError("Expanded packaged receipt: " + detail) }
}
guard var expanded = try JSONSerialization.jsonObject(with: Data(contentsOf: paths[0])) as? [String: Any],
      let ordinary = try JSONSerialization.jsonObject(with: Data(contentsOf: paths[1])) as? NSDictionary,
      let breakdown = expanded.removeValue(forKey: "coverage_breakdown") as? [String: Int],
      let counts = expanded.removeValue(forKey: "sample_availability") as? [String: Any] else {
    fatalError("Missing optional expanded receipt sections")
}
require(breakdown == ["integrated_ms": 3000, "long_gap_ms": 3000,
                      "missing_power_ms": 2000, "uncovered_edge_ms": 0], "elapsed coverage")
for (key, present, missing) in [("gpu_watts", 4, 1), ("gpu_temperature_c", 5, 0),
                                ("memory_pressure", 5, 0), ("swap_bytes", 4, 1)] {
    require((counts[key] as? [String: Int]) == ["present_samples": present, "missing_samples": missing],
            key + " availability")
}
require(counts["temperature_excluded_samples"] == nil, "unexpected cutoff count")
require((expanded as NSDictionary) == ordinary, "default receipt changed")' \
    "$work/replayed-expanded.json" "$root/evidence/demo.json"
grep -Fq 'Elapsed coverage breakdown' "$work/replayed-expanded.html"
grep -Fq 'In-window sample availability' "$work/replayed-expanded.html"
(
    cd "$root/dist-release"
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$name.tar.gz" > "$name.tar.gz.sha256"
        sha256sum -c "$name.tar.gz.sha256"
    else
        shasum -a 256 "$name.tar.gz" > "$name.tar.gz.sha256"
        shasum -a 256 -c "$name.tar.gz.sha256"
    fi
    cat "$name.tar.gz.sha256"
)
