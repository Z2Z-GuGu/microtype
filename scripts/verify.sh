#!/bin/zsh
# Single gate: build + unit tests + selftest + logcheck.
# Usage: scripts/verify.sh [task-id]
set -euo pipefail
source "${0:A:h}/common.sh"
task="${1:-}"
if [[ -n "$task" ]]; then log "verify task $task"; fi
"$ROOT/scripts/build.sh"
"$ROOT/scripts/test.sh"
"$ROOT/scripts/selftest.sh" all
"$ROOT/scripts/logcheck.sh"
log "verify OK${task:+ ($task)}"
