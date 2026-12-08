#!/bin/bash
set -euo pipefail

project="$(cd -- "$(dirname -- "$0")/.." && pwd)"
mkdir -p "$project/build"
exec /usr/bin/xcrun swift -module-cache-path "$project/build/swift-modules" "$project/gui/launch.swift" "$project"
