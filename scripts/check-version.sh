#!/bin/bash
# Checks, before a release is tagged, that the docs an adopter copies from do not name a version
# the tag does not have. Run it with the tag you are about to create:
#
#   scripts/check-version.sh <tag>        # v1.0.1, 1.0.1 or v1.0.1-rc.1
#
# It fails when README.md or docs/*.md contain
#   - a pre-release version: any X.Y.Z followed by "-" and an identifier (X.Y.Z-rc.1, X.Y.Z-beta,
#     X.Y.Z-preview.5): the docs pin no pre-release;
#   - an exact version X.Y.Z newer than the tag's X.Y.Z, compared number by number;
# and when CHANGELOG.md's first versioned heading (`## X.Y.Z …`) is not the tag's X.Y.Z.
# The tag itself may be a pre-release (v1.0.1-rc.1), and only its X.Y.Z is compared. That is
# intended: the docs name no patch version and no pre-release, so they are equally true at the
# release candidate's tag and at the final one, and the changelog section is headed X.Y.Z at both.
# Each finding is printed as file:line. CHANGELOG.md and ADOPTION-FEEDBACK.md are history and may
# name any version. DocsReferenceTests holds the docs to the same two rules in `swift test`,
# against the changelog's first heading instead of a tag.
# Exit status: 0 when nothing was found, 1 for findings, 2 for a usage error.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"

if (( $# != 1 )) || [[ ! "$1" =~ ^v?([0-9]+)\.([0-9]+)\.([0-9]+)(-[0-9A-Za-z.-]+)?$ ]]; then
	echo "usage: scripts/check-version.sh <tag>   (v1.0.1, 1.0.1 or v1.0.1-rc.1)" >&2
	exit 2
fi
major="${BASH_REMATCH[1]}"
minor="${BASH_REMATCH[2]}"
patch="${BASH_REMATCH[3]}"
version="$major.$minor.$patch"
status=0

cd "$root"
docs=(README.md docs/*.md)

# A version is three numbers that are not part of a longer dotted number: 127.0.0.1 is none.
findings="$(perl -e '
	my ($major, $minor, $patch, @files) = @ARGV;
	for my $file (@files) {
		open(my $in, "<", $file) or die "cannot read $file: $!\n";
		while (my $line = <$in>) {
			while ($line =~ /(?<![0-9.])(\d+)\.(\d+)\.(\d+)(?!\d|\.\d)(-[0-9A-Za-z][0-9A-Za-z.-]*)?/g) {
				my ($found, $pre) = ("$1.$2.$3", $4 // "");
				$pre =~ s/[.-]+$//;
				if ($pre ne "") {
					print "$file:$.: $found$pre is a pre-release version\n";
				} elsif (($1 <=> $major || $2 <=> $minor || $3 <=> $patch) > 0) {
					print "$file:$.: $found is newer than $major.$minor.$patch\n";
				}
			}
		}
		close($in);
	}
' "$major" "$minor" "$patch" "${docs[@]}")" || { echo "error: could not read the docs" >&2; exit 2; }

if [[ -n "$findings" ]]; then
	echo "$findings"
	echo "FAIL: README.md and docs/*.md must name no pre-release version and no version newer than $version." >&2
	status=1
fi

heading="$(grep -nE '^## [0-9]+\.[0-9]+\.[0-9]+' CHANGELOG.md | head -n 1 || true)"
if [[ -z "$heading" ]]; then
	echo "CHANGELOG.md: no versioned heading (## X.Y.Z …)"
	echo "FAIL: CHANGELOG.md has no section for $version." >&2
	status=1
else
	line="${heading%%:*}"
	first="$(sed -E 's/^[0-9]+:## ([^ ]+).*/\1/' <<< "$heading")"
	if [[ "$first" != "$version" ]]; then
		echo "CHANGELOG.md:$line: the first versioned heading is $first"
		echo "FAIL: CHANGELOG.md's first versioned heading must be $version." >&2
		status=1
	fi
fi

(( status == 0 )) && echo "PASS: the docs and the changelog agree with $version."
exit "$status"
