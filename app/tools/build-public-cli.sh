#!/bin/bash
# Bundle the independently built public Roomy CLI with its matching source.
set -euo pipefail
[[ $# -eq 1 ]] || { echo "Usage: $0 APP_CONTENTS_DIRECTORY" >&2; exit 2; }
contents="$1"
app_dir="$(cd "$(dirname "$0")/.." && pwd -P)"
revision=8b71e79428694f1f3cfc07b29da9a704fda062e5
upstream=https://github.com/underestimatedme/Roomy
architecture="${ROOMY_BUILD_ARCH:-$(uname -m)}"
case "$architecture" in arm64|x86_64) ;; *) echo "Unsupported architecture: $architecture" >&2; exit 2 ;; esac

mkdir -p "$app_dir/build"
stage="$(mktemp -d "$app_dir/build/public-cli.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
export GIT_NO_REPLACE_OBJECTS=1
if [[ -n "${ROOMY_PUBLIC_CLI_REPO:-}" ]]; then
  repository="$ROOMY_PUBLIC_CLI_REPO"
else
  repository="$stage/repo"
  git init --bare --quiet "$repository"
  git -C "$repository" fetch --quiet --depth=1 "$upstream.git" "$revision"
fi
actual="$(git -C "$repository" rev-parse --verify "$revision^{commit}")"
[[ "$actual" == "$revision" ]] || { echo "Missing pinned public CLI commit $revision" >&2; exit 1; }

source_dir="$stage/source"
resources="$stage/resources"
mkdir -p "$source_dir" "$resources"
git -C "$repository" archive --format=tar "$revision" | gzip -n >"$resources/source.tar.gz"
tar -xzf "$resources/source.tar.gz" -C "$source_dir"
ROOMY_BUILD_ARCH="$architecture" bash "$source_dir/app/tools/build-cli.sh"
binary="$source_dir/app/build/roomy"
receipt="$source_dir/app/build/roomy-build.json"
[[ "$(/usr/bin/lipo -archs "$binary")" == "$architecture" ]]
codesign --verify --strict "$binary"
python3 - "$receipt" "$binary" "$architecture" "$revision" "$resources" <<'PY'
import hashlib
import json
from pathlib import Path
import sys

receipt_file, binary, arch, revision, resources_dir = sys.argv[1:]
receipt = json.loads(Path(receipt_file).read_text())
resources = Path(resources_dir)
if receipt["architecture"] != arch or receipt["binarySHA256"] != hashlib.sha256(Path(binary).read_bytes()).hexdigest():
    raise SystemExit("Public CLI build receipt does not match the compiled executable")
receipt.update(sourceCommit=revision, sourceArchiveSHA256=hashlib.sha256((resources / "source.tar.gz").read_bytes()).hexdigest())
(resources / f"build-{arch}.json").write_text(json.dumps(receipt, indent=2, sort_keys=True) + "\n")
PY
cp "$source_dir/LICENSES/GPL-3.0-only.txt" "$source_dir/NOTICE.md" "$resources/"
cat >"$resources/SOURCE.txt" <<EOF
Roomy CLI (Contents/Helpers/roomy), GPL-3.0-only
Public source: $upstream/tree/$revision
Exact source, including build instructions: source.tar.gz
Each build receipt identifies the original ad-hoc signed executable for its architecture.
EOF

mkdir -p "$contents/Helpers" "$contents/Resources/PublicCLI"
install -m 755 "$binary" "$contents/Helpers/roomy"
cp "$resources/"* "$contents/Resources/PublicCLI/"
