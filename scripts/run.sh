#!/bin/sh
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
. "$ROOT/scripts/swift-env.sh"
cd "$ROOT"

# SwiftPM 调试运行没有 .app/Contents/Frameworks，需临时指定 Sparkle 动态框架查找路径。
"$LAUNCHTABLET_SWIFT" package resolve
SPARKLE_FRAMEWORK="$(find "$ROOT/.build/artifacts/sparkle/Sparkle/Sparkle.xcframework" -maxdepth 2 -type d -name Sparkle.framework -print -quit)"
if [ -n "$SPARKLE_FRAMEWORK" ]; then
    SPARKLE_DIRECTORY="$(dirname "$SPARKLE_FRAMEWORK")"
    export DYLD_FRAMEWORK_PATH="$SPARKLE_DIRECTORY${DYLD_FRAMEWORK_PATH:+:$DYLD_FRAMEWORK_PATH}"
fi
exec "$LAUNCHTABLET_SWIFT" run LaunchTablet "$@"
