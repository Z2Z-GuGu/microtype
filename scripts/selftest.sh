#!/bin/zsh
# Run --selftest subcommands against the built app binary.
# Usage: scripts/selftest.sh [config|volume|asr|llm|flow|all] (default: all)
set -uo pipefail
source "${0:A:h}/common.sh"
[[ -x "$APP_BIN" ]] || build_app || exit 1
sub="${1:-all}"
export MICROTYPE_RESOURCES_DIR="$ROOT/Resources"
run_one() {
  log "selftest $1"
  "$APP_BIN" --selftest "$1"
}
rc=0
if [[ "$sub" == "all" ]]; then
  for s in config volume asr llm flow; do
    run_one "$s" || rc=1
  done
else
  run_one "$sub" || rc=1
fi
exit $rc
