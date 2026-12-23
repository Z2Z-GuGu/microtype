#!/bin/zsh
# Build a distributable (ad-hoc signed) dmg containing Microtype.app and /Applications link.
set -euo pipefail
source "${0:A:h}/common.sh"
mkdir -p "$BUILD_DIR"
"$ROOT/scripts/build.sh"
stage="$BUILD_DIR/dmg-stage"
rm -rf "$stage"; mkdir -p "$stage"
cp -R "$APP_BUNDLE" "$stage/Microtype.app"
ln -s /Applications "$stage/Applications"
dmg="$BUILD_DIR/Microtype.dmg"
rm -f "$dmg"
hdiutil create -volname "Microtype" -srcfolder "$stage" -ov -format UDZO "$dmg" >/dev/null
# Verify: mount, check contents, list signature, detach.
mnt=$(hdiutil attach -nobrowse -readonly -mountpoint "$BUILD_DIR/dmg-mnt" "$dmg" | tail -1)
[[ -d "$BUILD_DIR/dmg-mnt/Microtype.app" && -L "$BUILD_DIR/dmg-mnt/Applications" ]] || { hdiutil detach "$BUILD_DIR/dmg-mnt" >/dev/null 2>&1; fail "dmg contents invalid"; }
codesign -dv "$BUILD_DIR/dmg-mnt/Microtype.app" 2>&1 | grep -q "Identifier=com.microtype.inputmethod.microtype" || { hdiutil detach "$BUILD_DIR/dmg-mnt" >/dev/null 2>&1; fail "codesign -dv unreadable"; }
hdiutil detach "$BUILD_DIR/dmg-mnt" >/dev/null
log "package OK: $dmg"
