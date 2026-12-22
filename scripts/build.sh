#!/bin/zsh
# Build Microtype.app (Debug, warnings as errors).
set -euo pipefail
source "${0:A:h}/common.sh"
build_app
