#!/usr/bin/env bash
set -euo pipefail

module_dir="$(cd -- "$(dirname -- "$0")/.." && pwd)"
runtime_version=1.31.1
archive_sha=bdccdb9fbb9ab537247c0c734e9b1d2b1b338b4f2a09faa58f0dc1cfa27c312c
license_sha=2f07c72751aed99790b8a4869cf2311df85a860b22ded05fa22803587a48922c
notices_sha=143764b952fdb1a7c69ce653bfba74a7744d6a8a573bfb73e235fba356c83de3
temp_dir="$(mktemp -d)"
trap 'rm -rf -- "$temp_dir"' EXIT

check_sha() {
  local actual_sha
  if command -v sha256sum >/dev/null; then
    actual_sha="$(sha256sum "$1" | cut -d ' ' -f 1)"
  else
    actual_sha="$(shasum -a 256 "$1" | cut -d ' ' -f 1)"
  fi
  if [[ "$actual_sha" != "$2" ]]; then
    printf 'Checksum mismatch for %s.\n' "${1##*/}" >&2
    exit 1
  fi
}

archive="$temp_dir/onnxruntime-web.tgz"
license="$temp_dir/onnxruntime.LICENSE"
notices="$temp_dir/onnxruntime.ThirdPartyNotices.txt"
curl --fail --silent --show-error --location --retry 2 \
  "https://registry.npmjs.org/onnxruntime-web/-/onnxruntime-web-$runtime_version.tgz" \
  --output "$archive"
curl --fail --silent --show-error --location --retry 2 \
  "https://raw.githubusercontent.com/microsoft/onnxruntime/v$runtime_version/LICENSE" \
  --output "$license"
curl --fail --silent --show-error --location --retry 2 \
  "https://raw.githubusercontent.com/microsoft/onnxruntime/v$runtime_version/ThirdPartyNotices.txt" \
  --output "$notices"
check_sha "$archive" "$archive_sha"
check_sha "$license" "$license_sha"
check_sha "$notices" "$notices_sha"

files=(ort.wasm.min.mjs ort-wasm-simd-threaded.mjs ort-wasm-simd-threaded.wasm)
output_dir="$module_dir/assets/web/ort"
for file in "${files[@]}"; do
  tar -xOzf "$archive" "package/dist/$file" > "$temp_dir/$file"
done
mkdir -p -- "$output_dir"
for file in "${files[@]}"; do
  install -m 644 "$temp_dir/$file" "$output_dir/$file"
done
install -m 644 "$license" "$output_dir/onnxruntime.LICENSE"
install -m 644 "$notices" "$output_dir/onnxruntime.ThirdPartyNotices.txt"
