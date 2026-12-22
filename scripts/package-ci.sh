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
name="renderreceipt-v0.2.0-${platform}-${arch}"
stage="$work/$name"
mkdir -p "$stage" "$root/dist-release"
# An isolated build ensures the resource bundle cannot silently be found via a
# developer checkout. Move it into the package before any packaged invocation.
swift build --scratch-path "$work/build" "${build_flags[@]}"
bin_dir="$(swift build --scratch-path "$work/build" "${build_flags[@]}" --show-bin-path)"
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
cp LICENSE README.md VERIFICATION.md "$stage/"
cp -R evidence fixtures "$stage/"
cat > "$stage/START-HERE.txt" <<'DOC'
RenderReceipt v0.2.0, compiled for the OS/architecture in the archive name.
Extract this archive and keep the companion Swift resource bundle beside
render-receipt. From the extracted directory:
  ./render-receipt --version
  ./render-receipt --demo
  ./render-receipt fixtures/temperature-sentinel.ndjson --gpu-temp-floor-c 10 --output html > receipt.html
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
    printf 'Version string: v0.2.0\nBuild checkout: %s\nCI run: %s\n'         "${GITHUB_SHA:-$(git rev-parse HEAD)}" "${GITHUB_RUN_ID:-local}"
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
test "$("$stage/render-receipt" --version)" = 'render-receipt 0.2.0'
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
test "$("$extracted/render-receipt" --version)" = 'render-receipt 0.2.0'
(
    cd "$extracted"
    ./render-receipt --demo > "$work/replayed-demo.json"
    ./render-receipt fixtures/temperature-sentinel.ndjson --gpu-temp-floor-c 10 > "$work/replayed-screened.json"
    ./render-receipt fixtures/temperature-sentinel.ndjson --gpu-temp-floor-c 10 --output html > "$work/replayed-screened.html"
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
(
    cd "$root/dist-release"
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$name.tar.gz" > "$name.tar.gz.sha256"
    else
        shasum -a 256 "$name.tar.gz" > "$name.tar.gz.sha256"
    fi
    cat "$name.tar.gz.sha256"
)
