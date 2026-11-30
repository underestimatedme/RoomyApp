#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

test_file="$1"
name="$(basename "$test_file" .swift)"
mkdir -p build/tests

# shellcheck disable=SC2046
test_arch="${ROOMY_TEST_ARCH:-$(uname -m)}"
case "$test_arch" in arm64|x86_64) ;; *) echo "Unsupported test architecture: $test_arch" >&2; exit 2 ;; esac

swiftc -Onone -target "$test_arch-apple-macos14.0" \
  -framework CoreServices -framework CryptoKit \
  $(find Sources/Scanner -name '*.swift' | sort) \
  Sources/SecurityPolicy.swift $(find cli -name '*.swift' ! -name main.swift | sort) "$test_file" -o "build/tests/$name"

"build/tests/$name"
