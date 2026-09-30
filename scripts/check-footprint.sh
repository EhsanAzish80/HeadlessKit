#!/bin/bash
# Checks that a Release product carries nothing of HeadlessKit.
#
#   scripts/check-footprint.sh <product> [--control <product>] [--string <text>]... [--dsym-dir <dir>]...
#
# <product> is an .app, an .xcarchive (its app and its dSYMs), a directory, or a single Mach-O
# file. Every Mach-O inside it is checked for:
#   symbols  defined symbols that name a kit module (nm -U, raw and demangled), read from the
#            file's dSYM when one matches its UUID, because a Release product is usually stripped;
#   imports  imported NWListener / nw_listener symbols (nm -u; plain nm -U hides imports);
#   modules  strings naming a kit module (strings -a), which survive stripping;
#   each --string, for example an adopter's endpoint path. Swift keeps literals of 16 bytes or
#            more in the binary; shorter ones become immediates and are invisible to this count.
#
# The product passes when every count is 0. With --control <product>, the same counts are taken
# from a Debug build, and every one of them must be above 0: a counter that sees nothing in a
# build that does contain the kit proves nothing about the Release build.
#
# A stripped Swift Mach-O whose dSYM is not found fails the check, since its symbols cannot be
# counted. Run it on a build product next to its dSYMs, or on the .xcarchive.
#
# Exit status: 0 pass, 1 footprint found or the control saw nothing, 2 usage or inspection error.
set -euo pipefail

readonly kit_modules='HeadlessKit|HeadlessKitTransport|HeadlessScenario'
# Mangled module names (`$s11HeadlessKit…`) and demangled ones (`HeadlessKit.Route`,
# `module descriptor HeadlessKit`), matched as whole words so `MyHeadlessKitty` does not count.
readonly symbol_pattern="(11HeadlessKit|20HeadlessKitTransport|16HeadlessScenario)|(^|[^A-Za-z0-9_])(${kit_modules})([^A-Za-z0-9_]|\$)"
readonly import_pattern='NWListener|nw_listener'

usage() {
	sed -n '2,4p' "$0" | sed 's/^# \{0,1\}//' >&2
	exit 2
}

fail_usage() {
	echo "error: $*" >&2
	exit 2
}

product=""
control=""
strings_to_find=()
dsym_dirs=()
while (( $# > 0 )); do
	case "$1" in
		--control) [[ $# -ge 2 ]] || usage; control="$2"; shift 2 ;;
		--string) [[ $# -ge 2 && -n "$2" ]] || usage; strings_to_find+=("$2"); shift 2 ;;
		--dsym-dir) [[ $# -ge 2 ]] || usage; dsym_dirs+=("$2"); shift 2 ;;
		-h|--help) usage ;;
		-*) fail_usage "unknown option $1" ;;
		*) [[ -z "$product" ]] || fail_usage "one product only (got '$product' and '$1')"; product="$1"; shift ;;
	esac
done
[[ -n "$product" ]] || usage

for tool in nm strings otool dwarfdump swift-demangle; do
	xcrun --find "$tool" >/dev/null 2>&1 || fail_usage "xcrun cannot find $tool; install Xcode or its command-line tools."
done

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# Resolves a product argument to the path to scan, and adds its default dSYM location.
# Prints the scan root.
scan_root() {
	local path="${1%/}"
	[[ -e "$path" ]] || fail_usage "no such product: $path"
	if [[ "$path" == *.xcarchive ]]; then
		local apps=("$path"/Products/Applications/*.app)
		[[ -d "${apps[0]}" && ${#apps[@]} -eq 1 ]] || fail_usage "$path: expected exactly one app in Products/Applications"
		echo "${apps[0]}"
	else
		echo "$path"
	fi
}

# Default dSYM directories for a product, one per line: an archive's dSYMs; for a build product,
# the directory it sits in (where Xcode writes App.app.dSYM) and, for a directory, itself.
default_dsym_dirs() {
	local path="${1%/}"
	if [[ "$path" == *.xcarchive ]]; then
		echo "$path/dSYMs"
		return
	fi
	dirname "$path"
	[[ ! -d "$path" ]] || echo "$path"
}

# Writes "UUID<TAB>DWARF path" for every dSYM under the given directories.
index_dsyms() {
	local out="$1"; shift
	: > "$out"
	local dir
	for dir in "$@"; do
		[[ -d "$dir" ]] || continue
		find "$dir" -maxdepth 1 -name '*.dSYM' -print0 | while IFS= read -r -d '' dsym; do
			find "$dsym/Contents/Resources/DWARF" -type f -print0 2>/dev/null | while IFS= read -r -d '' dwarf; do
				xcrun dwarfdump --uuid "$dwarf" | awk -v p="$dwarf" '$1 == "UUID:" { print $2 "\t" p }'
			done
		done >> "$out"
	done
}

# Lists every Mach-O file under a path (or the path itself), NUL-separated.
list_machos() {
	local root="$1"
	# `file -F` puts a separator of our choosing after the name; a fat binary's extra
	# "(for architecture …)" lines lack it and are skipped.
	find "$root" -type f -size +0 -print0 \
		| xargs -0 file --mime-type -F $'\x1f' \
		| awk -F $'\x1f' 'NF == 2 && $2 ~ /application\/x-mach-binary/ { printf "%s%c", $1, 0 }'
}

# Prints the dSYM DWARF file whose UUID matches the Mach-O, or nothing.
matching_dsym() {
	local macho="$1" index="$2" uuid
	for uuid in $(xcrun dwarfdump --uuid "$macho" | awk '$1 == "UUID:" { print $2 }'); do
		awk -F '\t' -v u="$uuid" '$1 == u { print $2; exit }' "$index"
	done | head -n 1
}

count_matches() {
	# grep -c prints 0 and exits 1 when nothing matches; that is a result, not an error.
	grep -cE "$1" || true
}

# Takes the counts for one product. Prints one line per Mach-O and writes totals to "$2".
# Returns 3 when a stripped Swift Mach-O has no dSYM.
measure() {
	local label="$1" totals="$2" root="$3"; shift 3
	local index="$work/$label.dsyms"
	index_dsyms "$index" "$@"

	local machos="$work/$label.machos"
	list_machos "$root" > "$machos"
	local count
	count="$(tr -cd '\0' < "$machos" | wc -c | tr -d ' ')"
	(( count > 0 )) || fail_usage "$label: no Mach-O file found under $root"

	local total_symbols=0 total_imports=0 total_modules=0 unreadable=0
	local total_strings=()
	local i
	for i in "${!strings_to_find[@]}"; do total_strings[i]=0; done

	echo "$label: $root ($count Mach-O files)"
	while IFS= read -r -d '' macho; do
		local symbol_source dsym symbols imports modules note=""
		dsym="$(matching_dsym "$macho" "$index")"
		if [[ -n "$dsym" ]]; then
			symbol_source="$dsym"
			note=" (symbols from dSYM)"
		else
			symbol_source="$macho"
			local non_external swift_sections
			non_external="$(xcrun nm -m "$macho" 2>/dev/null | count_matches 'non-external')"
			swift_sections="$(xcrun otool -l "$macho" | count_matches 'sectname __swift5_')"
			if (( non_external == 0 && swift_sections > 0 )); then
				note=" (STRIPPED, no dSYM: symbols cannot be counted)"
				unreadable=$(( unreadable + 1 ))
			fi
		fi
		symbols="$(xcrun nm -U -j "$symbol_source" 2>/dev/null | paste - <(xcrun nm -U -j "$symbol_source" 2>/dev/null | xcrun swift-demangle) | count_matches "$symbol_pattern")"
		imports="$(xcrun nm -u -j "$macho" 2>/dev/null | count_matches "$import_pattern")"
		local text="$work/strings"
		xcrun strings -a "$macho" > "$text"
		modules="$(count_matches "$kit_modules" < "$text")"

		local name="${macho#"$root"/}"
		[[ "$macho" != "$root" ]] || name="$(basename "$macho")"
		local line="  $name: symbols $symbols, imports $imports, modules $modules"
		for i in "${!strings_to_find[@]}"; do
			local n
			n="$(grep -cF -- "${strings_to_find[i]}" "$text" || true)"
			line+=", \"${strings_to_find[i]}\" $n"
			total_strings[i]=$(( total_strings[i] + n ))
		done
		echo "$line$note"
		total_symbols=$(( total_symbols + symbols ))
		total_imports=$(( total_imports + imports ))
		total_modules=$(( total_modules + modules ))
	done < "$machos"

	{
		echo "symbols $total_symbols"
		echo "imports $total_imports"
		echo "modules $total_modules"
		for i in "${!strings_to_find[@]}"; do
			echo "string:${strings_to_find[i]} ${total_strings[i]}"
		done
	} > "$totals"
	sed 's/^/  total /' "$totals"
	(( unreadable == 0 )) || return 3
}

status=0

release_root="$(scan_root "$product")"
release_dsyms=()
while IFS= read -r dir; do release_dsyms+=("$dir"); done < <(default_dsym_dirs "$product")
(( ${#dsym_dirs[@]} == 0 )) || release_dsyms+=("${dsym_dirs[@]}")
if ! measure release "$work/release.totals" "$release_root" "${release_dsyms[@]}"; then
	echo "FAIL: a stripped Swift Mach-O has no matching dSYM. Pass --dsym-dir, or check the .xcarchive." >&2
	status=1
fi
# The totals file names each counter "<name> <count>"; a string's name may contain spaces.
if awk '{ n = $NF } n != 0 { found = 1 } END { exit found ? 0 : 1 }' "$work/release.totals"; then
	echo "FAIL: the product carries HeadlessKit (every count must be 0)." >&2
	status=1
fi

if [[ -n "$control" ]]; then
	control_root="$(scan_root "$control")"
	control_dsyms=()
	while IFS= read -r dir; do control_dsyms+=("$dir"); done < <(default_dsym_dirs "$control")
	measure control "$work/control.totals" "$control_root" "${control_dsyms[@]}" || true
	if awk '$NF == 0 { found = 1 } END { exit found ? 0 : 1 }' "$work/control.totals"; then
		echo "FAIL: the control saw 0 in at least one count, so this check cannot see the kit there." >&2
		status=1
	fi
fi

if (( status == 0 )); then
	echo "PASS: no HeadlessKit footprint${control:+ (control above 0 in every count)}."
fi
exit "$status"
