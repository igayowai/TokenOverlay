#!/usr/bin/env bash
# Runs the swift-testing checks with Apple's Command Line Tools only (no Xcode).
# The Tools keep the Testing macro plugin and framework in folders swift test does not search by itself.
set -euo pipefail
cd "$(dirname "$0")/.."
CLT="$(xcode-select -p)"
swift test \
  -Xswiftc -plugin-path -Xswiftc "$CLT/usr/lib/swift/host/plugins/testing" \
  -Xlinker -rpath -Xlinker "$CLT/Library/Developer/Frameworks" \
  -Xlinker -rpath -Xlinker "$CLT/Library/Developer/usr/lib" "$@"
