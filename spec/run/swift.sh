#!/bin/sh
# Checks drop-in/PrayerTimes.swift against spec/cases.json.
# Extra arguments go to swiftc, e.g. `sh spec/run/swift.sh -swift-version 6`.
set -eu

root=$(cd "$(dirname "$0")/../.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

swiftc -O -warnings-as-errors "$@" \
  "$root/drop-in/PrayerTimes.swift" \
  "$root/spec/run/swift/main.swift" \
  -o "$tmp/check"

"$tmp/check" "$root/spec/cases.json"
