#!/bin/zsh
# Assert the key event sequence is present (and in order) for a deterministic dry-run flow.
# The app mirrors its unified-log events to MICROTYPE_EVENT_LOG with run=<id> fields.
set -uo pipefail
source "${0:A:h}/common.sh"
[[ -x "$APP_BIN" ]] || build_app || exit 1
export MICROTYPE_RESOURCES_DIR="$ROOT/Resources"
tmp=$(mktemp "${TMPDIR:-/tmp}/microtype-flow.XXXXXX") || fail "mktemp failed"
trap 'rm -f "$tmp"' EXIT
out=$(MICROTYPE_EVENT_LOG="$tmp" "$APP_BIN" --selftest flow 2>&1)
rc=$?
if [[ $rc -ne 0 ]]; then
  print -r -- "$out"
  fail "selftest flow failed"
fi
run_id=$(print -r -- "$out" | sed -n 's/^FLOW_RUN_ID=//p' | tail -1)
[[ -n "$run_id" ]] || { print -r -- "$out"; fail "no FLOW_RUN_ID in flow output"; }
logged=$(grep -F "run=$run_id" "$tmp" || true)
[[ -n "$logged" ]] || { print -r -- "$out"; fail "no mirrored events for run=$run_id"; }
events=(hold_began recording_started recording_stopped asr_request asr_final llm_first_token llm_final commit volume_restored)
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
