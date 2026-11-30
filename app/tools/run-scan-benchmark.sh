#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

root=""
runs=3
output="build/scan-benchmark.json"
cooldown=5
while (($#)); do
  case "$1" in
    --root) root="$2"; shift 2 ;;
    --runs) runs="$2"; shift 2 ;;
    --output) output="$2"; shift 2 ;;
    --cooldown) cooldown="$2"; shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done
[[ -n "$root" && "$runs" -gt 0 ]] || { echo "--root and positive --runs are required" >&2; exit 2; }
mkdir -p build/benchmark-runs "$(dirname "$output")"
# shellcheck disable=SC2046
swiftc -O -target arm64-apple-macos14.0 -framework CoreServices -framework CryptoKit \
  $(find Sources/Scanner -name '*.swift' | sort) tools/scan-benchmark.swift -o build/scan-benchmark
# Build the release gate beside the benchmark so the documented command is reproducible
# from a clean checkout.
# shellcheck disable=SC2046
swiftc -O -target arm64-apple-macos14.0 -framework CoreServices -framework CryptoKit \
  $(find Sources/Scanner -name '*.swift' | sort) tools/check-scan-budget.swift -o build/check-scan-budget
files=()
for ((i=1;i<=runs;i++)); do
  file="build/benchmark-runs/run-$i.json"
  build/scan-benchmark --root "$root" --output "$file" >/dev/null
  files+=("$file")
  if ((i < runs)) && [[ "$cooldown" != "0" ]]; then sleep "$cooldown"; fi
done
python3 - "$output" "${files[@]}" <<'PY'
import json, statistics, sys
out, *paths = sys.argv[1:]
runs = [json.load(open(path)) for path in paths]
median = dict(runs[-1])
numeric = [k for k, v in median.items() if isinstance(v, (int, float)) and not isinstance(v, bool)]
for key in numeric:
    values = [r[key] for r in runs if r.get(key) is not None]
    if values:
        value = statistics.median(values)
        median[key] = int(value) if isinstance(runs[-1][key], int) else value
with open(out, 'w') as f:
    json.dump({'schema': 1, 'runs': runs, 'median': median}, f, indent=2, sort_keys=True)
PY
echo "$output"
