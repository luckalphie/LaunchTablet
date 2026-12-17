#!/bin/sh
set -eu

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
APP="$ROOT/dist/LaunchTablet.app"
GENERATOR="$ROOT/.build/artifacts/sparkle/Sparkle/bin/generate_appcast"
[ -d "$APP" ] && [ -x "$GENERATOR" ] || { echo "Build LaunchTablet before preparing an update." >&2; exit 1; }
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")
printf '%s\n' "$VERSION" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' || {
    echo "Invalid version: $VERSION." >&2
    exit 1
}
OUTPUT="$ROOT/dist/update-$VERSION"
[ ! -e "$OUTPUT" ] || { echo "Update directory already exists: $OUTPUT" >&2; exit 1; }
mkdir -p "$OUTPUT"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$OUTPUT/LaunchTablet-$VERSION.zip"
# 复用 WebHub 的 Sparkle Keychain 账户；私钥留在 Keychain，由生成器完成 EdDSA 签名。
"$GENERATOR" --account cn.webhub.updates \
    --download-url-prefix "https://github.com/luckalphie/LaunchTablet/releases/download/v$VERSION/" "$OUTPUT"
echo "Upload LaunchTablet-$VERSION.zip and appcast.xml from $OUTPUT to release v$VERSION."
