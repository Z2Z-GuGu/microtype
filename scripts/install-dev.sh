#!/bin/zsh
# Development install: copy the built app into ~/Library/Input Methods, register it and restart.
set -euo pipefail
source "${0:A:h}/common.sh"
[[ -x "$APP_BIN" ]] || build_app
if [[ -d "/Library/Input Methods/Microtype.app" ]]; then
  fail "found stray copy at /Library/Input Methods/Microtype.app — remove it first: sudo rm -rf '/Library/Input Methods/Microtype.app'"
fi
dest="$HOME/Library/Input Methods/Microtype.app"
mkdir -p "$HOME/Library/Input Methods"
killall Microtype 2>/dev/null || true
sleep 0.5
rm -rf "$dest"
ditto "$APP_BUNDLE" "$dest"
"$dest/Contents/MacOS/Microtype" --register-input-source "$dest" || log "warning: TISRegisterInputSource returned non-zero"
lsregister="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
[[ -x "$lsregister" ]] && "$lsregister" -f "$dest" >/dev/null 2>&1 || true
killall -u "$USER" imklaunchagent 2>/dev/null || true
log "installed to $dest"
log "next: System Settings > Keyboard > Input Sources > Edit > + > Microtype (logout/login if it does not appear)"
