#!/bin/sh
# Runs every language's check, all at the same time. A language whose tools are not installed fails the run; it is never
# passed over. Override a command with PYTHON, PHP, DART, KOTLINC.
cd "$(dirname "$0")/../.." || exit 1
logs=$(mktemp -d) || exit 1 # in the system's temporary directory, which clears itself
names="javascript python php dart swift kotlin examples"
start() {
	name=$1
	shift
	{ "$@" >"$logs/$name" 2>&1; echo $? >"$logs/$name.status"; } &
}
start javascript node spec/run/js.mjs
start python "${PYTHON:-python3}" spec/run/python.py
start php "${PHP:-php}" spec/run/php.php
start dart ${DART:-dart} run spec/run/dart.dart
start swift sh spec/run/swift.sh
start kotlin sh spec/run/kotlin.sh
start examples sh spec/run/examples.sh
wait
status=0
for name in $names; do
	cat "$logs/$name"
	[ "$(cat "$logs/$name.status")" = 0 ] || { echo "FAILED: $name"; status=1; }
done
exit $status
