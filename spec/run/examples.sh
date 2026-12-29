#!/bin/sh
# Builds and runs the example at the top of the Swift, Kotlin and Dart files as it is written there, in a project of its own.
# The Swift project also has types with everyday names, which the file must not collide with.
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d) # in the system's temporary directory, which clears itself

mkdir "$work/swift" "$work/kotlin" "$work/dart"
cp "$root/drop-in/PrayerTimes.swift" "$work/swift/"
cp "$root/drop-in/prayer_times.dart" "$work/dart/"

awk '/^\/\/     /{sub(/^\/\/     /, ""); print} /github.com/{exit}' "$root/drop-in/PrayerTimes.swift" >"$work/swift/main.swift"
echo 'print("swift example:", fajr ?? "none")' >>"$work/swift/main.swift"
for name in Prayer DayTimes PrayerTimes Moment Request Step Rule Rules Margins Method MethodInfo MethodParameters Version Settings \
	Options Event Sun Shadow Night Place Location Coordinates Data Catalog Angle Rounding; do
	echo "struct $name { var host = 1 }"
done | grep -v 'struct Data ' >"$work/swift/Host.swift"
for name in rulesJSON titlesJSON settingsJSON fittedJSON decode methodCache ramadans rad deg sind cosd tand norm floorDiv julianDay dayTimes localDay utcOffset isoDate; do
	echo "let $name = \"host\""
done >>"$work/swift/Host.swift"

example() { sed -n '1,/^package/p' "$root/drop-in/PrayerTimes.kt" | sed -n 's/^ \*     //p'; }
{
	example | grep '^import'
	echo 'fun main() {'
	example | grep -v '^import'
	echo 'println("kotlin example: $fajr") }'
} >"$work/kotlin/Example.kt"

awk '/^\/\/\/ ```dart/{on=1; next} /^\/\/\/ ```/{exit} on{sub(/^\/\/\/ ?/, ""); print}' "$root/drop-in/prayer_times.dart" >"$work/dart/example.dart"

(swiftc -swift-version 6 "$work"/swift/*.swift -o "$work/swift/run" && "$work/swift/run") &
swift=$!
("${KOTLINC:-kotlinc}" -nowarn -include-runtime -d "$work/kotlin/run.jar" "$root/drop-in/PrayerTimes.kt" "$work/kotlin/Example.kt" &&
	"${JAVA_HOME:+$JAVA_HOME/bin/}java" -cp "$work/kotlin/run.jar" ExampleKt) &
kotlin=$!
${DART:-dart} run "$work/dart/example.dart" | sed 's/^/dart example: /' >"$work/dart/out"
cat "$work/dart/out"
status=0
[ -s "$work/dart/out" ] || status=1
wait $swift || status=1
wait $kotlin || status=1
exit $status
