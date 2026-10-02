#!/bin/bash
# Runs an example's scenarios end to end with the kit's own `headless` tool: builds the example for
# the iOS Simulator, then runs every scenario on devices named by its headless.json
# (headlesskit-counter-* for CounterApp, headlesskit-uikit-* for UIKitCounterApp).
# Needs Xcode and an iOS Simulator runtime, so it is not part of scripts/test.sh and CI does not run
# it: run it before a release, and after any change to HeadlessKitUI or HeadlessKitUIKit.
# CounterApp's scenarios cover both views modes of a SwiftUI app: `counter` and `links` launch
# view-free (the default) and `counter` asserts that no view ran; `live-views` launches with
# `-headlessViews live` and asserts on what only the mounted views' own .onAppear, .task and
# .onDisappear write, in the response of the command that caused it. That last part is the only
# check of the live session's transition wait on iOS; the unit tests run on macOS, without UIKit.
#   scripts/check-example.sh [example] [headless test options and files…]
# [example] is a directory under Examples/ that has a headless.json; without one, CounterApp.
# Exit status: the tool's (0 when every scenario passed).
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
example=CounterApp
if (( $# > 0 )) && [[ "$1" != -* && "$1" != */* && -f "$root/Examples/$1/headless.json" ]]; then
	example="$1"
	shift
fi
cd "$root/Examples/$example"
exec swift run --package-path "$root" headless test "$@"
