#!/bin/bash
# Builds the kit with `swift build -c release`, with and without the HeadlessHost trait, and checks
# the compiled objects: with the trait, a release build keeps the client, the server and the
# scenario runner, as host tools need; without it, the three modules define nothing.
#
#   scripts/check-host-build.sh [scratch directory]
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
scratch="${1:-$(mktemp -d)}"
mkdir -p "$scratch"
modules=(HeadlessKit HeadlessKitTransport HeadlessScenario)
status=0

# Prints the objects of one module under a bin path, for either SwiftPM build system.
objects() {
	find "$1" -maxdepth 3 \( -name "$2.o" -o -path "*/$2.build/*.o" \) -type f
}

# Counts the defined symbols in a module's objects whose demangled name contains a pattern.
count_defined() {
	local bin="$1" module="$2" pattern="$3" object total=0 n
	while IFS= read -r object; do
		n="$(xcrun nm -U -j "$object" | xcrun swift-demangle | grep -cE "$pattern" || true)"
		total=$(( total + n ))
	done < <(objects "$bin" "$module")
	echo "$total"
}

for variant in trait plain; do
	args=(-c release --package-path "$root" --scratch-path "$scratch/$variant")
	[[ "$variant" == plain ]] || args+=(--traits HeadlessHost)
	echo "swift build ${args[*]}"
	swift build "${args[@]}" > "$scratch/$variant.log" 2>&1 || { tail -n 40 "$scratch/$variant.log" >&2; exit 2; }
	bin="$(swift build "${args[@]}" --show-bin-path)"
	for module in "${modules[@]}"; do
		[[ -n "$(objects "$bin" "$module")" ]] || { echo "error: no objects for $module under $bin" >&2; exit 2; }
	done

	if [[ "$variant" == trait ]]; then
		for check in "HeadlessKitTransport HeadlessClient" "HeadlessKitTransport HeadlessServer" "HeadlessScenario ScenarioRunner"; do
			read -r module type <<< "$check"
			n="$(count_defined "$bin" "$module" "$type")"
			echo "  with the trait: $module defines $n symbols naming $type"
			(( n > 0 )) || { echo "FAIL: $type is missing from a HeadlessHost release build." >&2; status=1; }
		done
	else
		for module in "${modules[@]}"; do
			n="$(count_defined "$bin" "$module" '(^|[^A-Za-z0-9_])(HeadlessKit|HeadlessKitTransport|HeadlessScenario)[.]|module descriptor')"
			echo "  without the trait: $module defines $n kit symbols"
			(( n == 0 )) || { echo "FAIL: $module is not empty in a plain release build." >&2; status=1; }
		done
	fi
done

(( status != 0 )) || echo "PASS: the trait keeps the host code; without it the modules are empty."
exit "$status"
