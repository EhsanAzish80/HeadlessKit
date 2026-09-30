#!/bin/bash
# Builds Examples/FootprintApp in Debug and in Release with xcodebuild, which defines DEBUG as it
# does for an app, and runs check-footprint.sh on the Release build with the Debug build as the
# control. It passes only when the Release build carries nothing of the kit, imports no
# NWListener, and the Debug build shows every counter above 0.
#
#   scripts/check-example-footprint.sh [derived data directory]
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
derived="${1:-$(mktemp -d)/DerivedData}"
mkdir -p "$derived"
derived="$(cd "$derived" && pwd)"   # the builds run from the example's directory
products="$derived/Build/Products"

for configuration in Debug Release; do
	echo "Building FootprintApp ($configuration)..."
	log="$derived/build-$configuration.log"
	if ! (cd "$root/Examples/FootprintApp" && xcodebuild build \
		-scheme FootprintApp \
		-configuration "$configuration" \
		-destination 'generic/platform=macOS' \
		-derivedDataPath "$derived" > "$log" 2>&1); then
		tail -n 40 "$log" >&2
		echo "error: the $configuration build failed; full log: $log" >&2
		exit 2
	fi
done

"$root/scripts/check-footprint.sh" "$products/Release/FootprintApp" \
	--control "$products/Debug/FootprintApp" \
	--string "Headless/endpoint.json" | tee "$derived/footprint.txt"

# The example links nothing but the kit, so here any NWListener import is the kit's.
grep -m 1 '^  total imports ' "$derived/footprint.txt" | grep -q ' 0$' \
	|| { echo "FAIL: the Release example imports NWListener; only the kit could have brought it." >&2; exit 1; }
