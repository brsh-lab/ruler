#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
mkdir -p build
sed '/^@main$/d' gui/App.swift > build/TestApp.swift
sources=()
for file in gui/*.swift; do
    case "$file" in gui/App.swift|gui/launch.swift) continue;; esac
    sources+=("$file")
done
xcrun swiftc -module-cache-path "$PWD/build/swift-modules" -swift-version 5 -parse-as-library build/TestApp.swift "${sources[@]}" tests/CTPlanTest.swift -o build/ct-plan-test
build/ct-plan-test "$@"
