#!/bin/zsh
# Command Line Tools ship the Swift Testing macro plugin outside the default
# search path, so point the compiler at it explicitly.
set -euo pipefail
cd "$(dirname "$0")/.."
PLUGIN=/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib
if [[ -f "$PLUGIN" ]]; then
    swift test -Xswiftc -load-plugin-library -Xswiftc "$PLUGIN" "$@"
else
    swift test "$@"
fi
