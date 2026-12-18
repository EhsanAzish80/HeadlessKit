#!/bin/bash
# Builds the app-facing products for the iOS Simulator in Debug, where the kit's code compiles, at
# the package's own deployment target (Package.swift's iOS floor): an API newer than the floor
# fails here rather than in an adopter's build.
#
#   scripts/check-ios-floor.sh [derived data directory]
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
derived="${1:-$(mktemp -d)}"
cd "$root"
# HeadlessKitUI pulls in HeadlessKit, HeadlessKitTransport and HeadlessKitUIKit.
for scheme in HeadlessKitUI HeadlessScenario; do
	echo "Building $scheme for the iOS Simulator (Debug)"
	xcodebuild -scheme "$scheme" -destination 'generic/platform=iOS Simulator' -configuration Debug \
		-derivedDataPath "$derived" -quiet build
done
echo "The app-facing products build for iOS at the package's floor."
