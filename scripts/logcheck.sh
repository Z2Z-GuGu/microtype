#!/bin/zsh
# Assert the key event sequence is present in the unified log after a dry-run flow.
set -uo pipefail
source "${0:A:h}/common.sh"
[[ -x "$APP_BIN" ]] || build_app || exit 1
export MICROTYPE_RESOURCES_DIR="$ROOT/Resources"
out=$("$APP_BIN" --selftest flow 2>&1)
rc=$?
if [[ $rc -ne 0 ]]; then
  print -r -- "$out"
  fail "selftest flow failed"
fi
run_id=$(print -r -- "$out" | sed -n 's/^FLOW_RUN_ID=//p' | tail -1)
[[ -n "$run_id" ]] || { print -r -- "$out"; fail "no FLOW_RUN_ID in flow output"; }
sleep 1
logged=$(/usr/bin/log show --last 90s --info --debug --predicate 'subsystem == "com.microtype.ime"' 2>/dev/null | grep -F "run=$run_id")
events=(hold_began recording_started recording_stopped asr_request asr_final llm_first_token commit volume_restored)
idx=0
for ev in "${events[@]}"; do
  found=$(print -r -- "$logged" | grep -n -F "event=$ev " | head -1 | cut -d: -f1)
  if [[ -z "$found" ]]; then
    print -r -- "$logged" | head -40
    fail "logcheck missing event: $ev (run=$run_id)"
  fi
  if (( found < idx )); then
    fail "logcheck out of order: $ev"
  fi
  idx=$found
done
log "logcheck OK: ${#events[@]} events in order (run=$run_id)"
