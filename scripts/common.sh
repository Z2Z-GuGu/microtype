#!/bin/zsh
# Shared build helpers. Toolchain note: this machine has Command Line Tools only (no xcodebuild),
# so the app bundle and test binary are produced with swiftc directly.

ROOT="${0:A:h:h}"
BUILD_DIR="$ROOT/build"
VENDOR_BUILD="$BUILD_DIR/vendor"
APP_BUNDLE="$BUILD_DIR/Microtype.app"
APP_BIN="$APP_BUNDLE/Contents/MacOS/Microtype"
TEST_BIN="$BUILD_DIR/tests/MicrotypeTests"
VENDOR_DIR="$ROOT/Vendor/TOMLKit"

_mtime() { stat -f %m "$1" 2>/dev/null || echo 0; }

log()  { print -r -- "[microtype] $*" }
fail() { print -ru2 -- "[microtype] ERROR: $*"; exit 1 }

build_vendor() {
  mkdir -p "$VENDOR_BUILD/CTOML" "$VENDOR_BUILD/include"
  local stamp="$VENDOR_BUILD/.stamp"
  local newest=0 f m
  for f in "$VENDOR_DIR"/CTOML/Sources/* "$VENDOR_DIR"/CTOML/include/CTOML/*; do
    m=$(_mtime "$f"); (( m > newest )) && newest=$m
  done
  local swifts=(${(f)"$(find "$VENDOR_DIR/TOMLKit" -name '*.swift' -print)"})
  for f in "${swifts[@]}"; do
    m=$(_mtime "$f"); (( m > newest )) && newest=$m
  done
  if [[ -f "$stamp" && -f "$VENDOR_BUILD/libTOMLKit.a" && $(_mtime "$stamp") -ge $newest ]]; then
    return 0
  fi
  log "building vendored TOMLKit (static)"
  rm -rf "$VENDOR_BUILD/CTOML"; mkdir -p "$VENDOR_BUILD/CTOML"
  local cpp
  for cpp in "$VENDOR_DIR"/CTOML/Sources/*.cpp; do
    clang++ -std=c++17 -O2 -w -c "$cpp" \
      -I "$VENDOR_DIR/CTOML/Sources" \
      -I "$VENDOR_DIR/CTOML/include" \
      -I "$VENDOR_DIR/CTOML/include/CTOML" \
      -o "$VENDOR_BUILD/CTOML/$(basename "$cpp" .cpp).o" || fail "CTOMl compile failed: $cpp"
  done
  # Provide <CTOML/CTOML.h> for the generated module map lookups.
  ln -sfn "$VENDOR_DIR/CTOML/include/CTOML" "$VENDOR_BUILD/include/CTOML"
  swiftc -swift-version 5 -O -suppress-warnings -emit-module -emit-library -static \
    -module-name TOMLKit "${swifts[@]}" \
    -I "$VENDOR_DIR/CTOML/include" \
    -o "$VENDOR_BUILD/libTOMLKit.a" || fail "TOMLKit swift compile failed"
  mv "$VENDOR_BUILD"/TOMLKit.swiftmodule "$VENDOR_BUILD"/TOMLKit.swiftdoc "$VENDOR_BUILD"/TOMLKit.abi.json "$VENDOR_BUILD/" 2>/dev/null
  touch "$stamp"
}

app_sources() {
  find "$ROOT/Sources" -name '*.swift' -print | sort
}

build_app() {
  build_vendor
  mkdir -p "$BUILD_DIR"
  local tmp="$BUILD_DIR/Microtype.app.tmp"
  rm -rf "$tmp"
  mkdir -p "$tmp/Contents/MacOS" "$tmp/Contents/Resources/defaults"
  local sources=(${(f)"$(app_sources)"})
  [[ ${#sources[@]} -eq 0 ]] && fail "no app sources"
  swiftc -swift-version 6 -Onone -g -warnings-as-errors \
    -module-name Microtype \
    "${sources[@]}" \
    -I "$VENDOR_BUILD" -I "$VENDOR_DIR/CTOML/include" -L "$VENDOR_BUILD" -lTOMLKit \
    "$VENDOR_BUILD"/CTOML/*.o -lc++ \
    -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
    -o "$tmp/Contents/MacOS/Microtype" || fail "app compile failed"
  cp "$ROOT/Resources/Info.plist" "$tmp/Contents/Info.plist"
  printf 'APPL????' > "$tmp/Contents/PkgInfo"
  defaults=("$ROOT"/Resources/defaults/*.toml(N)); (( ${#defaults[@]} )) && cp "${defaults[@]}" "$tmp/Contents/Resources/defaults/"
  [[ -f "$ROOT/Resources/menu_icon.pdf" ]] && cp "$ROOT/Resources/menu_icon.pdf" "$tmp/Contents/Resources/"
  [[ -f "$ROOT/Resources/InfoPlist.strings" ]] && cp "$ROOT/Resources/InfoPlist.strings" "$tmp/Contents/Resources/"
  plutil -lint "$tmp/Contents/Info.plist" >/dev/null || fail "Info.plist lint failed"
  if command -v codesign >/dev/null 2>&1; then
    codesign --force --sign - --timestamp=none "$tmp" >/dev/null 2>&1 || log "warning: ad-hoc codesign failed"
  fi
  rm -rf "$APP_BUNDLE"
  mv "$tmp" "$APP_BUNDLE"
  log "built $APP_BUNDLE"
}

test_sources() {
  find "$ROOT/Tests" -name '*.swift' -print | sort
}

build_tests() {
  build_vendor
  mkdir -p "$BUILD_DIR/tests"
  local sources=(${(f)"$(find "$ROOT/Sources" -name '*.swift' ! -name 'main.swift' -print | sort)"})
  local tests=(${(f)"$(test_sources)"})
  [[ ${#tests[@]} -eq 0 ]] && fail "no test sources"
  swiftc -swift-version 6 -Onone -g -warnings-as-errors \
    -module-name MicrotypeTests -parse-as-library \
    "${sources[@]}" "${tests[@]}" \
    -I "$VENDOR_BUILD" -I "$VENDOR_DIR/CTOML/include" -L "$VENDOR_BUILD" -lTOMLKit \
    "$VENDOR_BUILD"/CTOML/*.o -lc++ \
    -o "$TEST_BIN" || fail "test compile failed"
  log "built $TEST_BIN"
}
