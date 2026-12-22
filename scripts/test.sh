#!/bin/zsh
# Compile and run the unit test suite.
set -euo pipefail
source "${0:A:h}/common.sh"
build_tests
export MICROTYPE_RESOURCES_DIR="$ROOT/Resources"
"$TEST_BIN"
