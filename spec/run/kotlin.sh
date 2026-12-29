#!/bin/sh
# Checks drop-in/PrayerTimes.kt against spec/cases.json. Usage: spec/run/kotlin.sh [extra kotlinc flags]
# Example: spec/run/kotlin.sh -language-version 1.9
# Needs kotlinc on PATH or in $KOTLINC, and java on PATH or under $JAVA_HOME. Exits non-zero on any failure.
set -eu

root=$(cd "$(dirname "$0")/../.." && pwd)
kotlinc_bin=${KOTLINC:-kotlinc}
if ! command -v "$kotlinc_bin" >/dev/null 2>&1; then
  echo "kotlin: kotlinc not found; put it on PATH or set KOTLINC" >&2
  exit 2
fi
java_bin=${JAVA_HOME:+$JAVA_HOME/bin/}java

# A fresh directory for the build output, removed on exit.
work=$(mktemp -d "${TMPDIR:-/tmp}/prayer-times-kotlin.XXXXXX")
trap 'rm -rf "$work"' EXIT

"$kotlinc_bin" -Werror -jvm-target 1.8 "$@" -include-runtime -d "$work/prayer-times.jar" \
  "$root/drop-in/PrayerTimes.kt" "$root/spec/run/kotlin/Main.kt"
"$java_bin" -cp "$work/prayer-times.jar" com.qurangallery.prayertimes.spec.MainKt "$root/spec/cases.json"
