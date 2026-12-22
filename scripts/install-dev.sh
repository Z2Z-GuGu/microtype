#!/bin/zsh
# Development install: copy the built app into ~/Library/Input Methods and restart it.
set -euo pipefail
source "${0:A:h}/common.sh"
[[ -x "$APP_BIN" ]] || build_app
dest="$HOME/Library/Input Methods/Microtype.app"
mkdir -p "$HOME/Library/Input Methods"
killall Microtype 2>/dev/null || true
sleep 0.5
rm -rf "$dest"
cp -R "$APP_BUNDLE" "$dest"
log "installed to $dest"
log "next: System Settings > Keyboard > Input Sources > Edit > + > Microtype (logout/login if it does not appear)"
