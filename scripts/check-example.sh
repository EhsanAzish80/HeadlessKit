#!/bin/bash
# Runs Examples/CounterApp's scenarios end to end with the kit's own `headless` tool: builds the
# example for the iOS Simulator, then runs every scenario on devices named headlesskit-counter-*.
# Needs Xcode and an iOS Simulator runtime, so it is not part of scripts/test.sh.
#   scripts/check-example.sh [headless test options and files…]
# Exit status: the tool's (0 when every scenario passed).
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root/Examples/CounterApp"
exec swift run --package-path "$root" headless test "$@"
