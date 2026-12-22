#!/usr/bin/env bash
set -euo pipefail

module_dir="$(cd -- "$(dirname -- "$0")/.." && pwd)"
output_dir="$module_dir/assets/web"
runtime_version=2.0.4
archive_sha=428dfe500214efcdbac22cb449f1e77f52bd0907bedecba91fc2cb1a7a4196c5
temp_dir="$(mktemp -d)"
trap 'rm -rf -- "$temp_dir"' EXIT
archive="$temp_dir/sherpa_onnx_web.tar.gz"

curl --fail --silent --show-error --location --retry 2 \
  "https://pub.dev/api/archives/sherpa_onnx_web-$runtime_version.tar.gz" \
  --output "$archive"
if command -v sha256sum >/dev/null; then
  actual_sha="$(sha256sum "$archive" | cut -d ' ' -f 1)"
else
  actual_sha="$(shasum -a 256 "$archive" | cut -d ' ' -f 1)"
fi
if [[ "$actual_sha" != "$archive_sha" ]]; then
  printf 'sherpa_onnx_web archive failed checksum verification.\n' >&2
  exit 1
fi

# Both upstream wrappers define freeConfig. Give them independent closures.
bindings="$temp_dir/sherpa_browser_bindings.js"
{
  printf '// sherpa_onnx_web %s, Apache-2.0. See sherpa_onnx.LICENSE.\n' "$runtime_version"
  printf 'self.OfflineAsrSherpa = Object.freeze({\n'
  printf '  createDiarizer: (() => {\n'
  tar -xOzf "$archive" assets/sherpa-onnx-speaker-diarization.js
  printf '\n    return createOfflineSpeakerDiarization;\n  })(),\n'
  printf '  ...(() => {\n'
  tar -xOzf "$archive" assets/sherpa-onnx-asr.js
  printf '\n    return {\n      createRecognizer: createOnlineRecognizer,\n      createOfflineRecognizer: (module, config) => new OfflineRecognizer(config, module),\n    };\n  })(),\n'
  printf '});\n'
} > "$bindings"
tar -xOzf "$archive" LICENSE > "$temp_dir/sherpa_onnx.LICENSE"
mkdir -p -- "$output_dir"
install -m 644 "$bindings" "$temp_dir/sherpa_onnx.LICENSE" "$output_dir"
