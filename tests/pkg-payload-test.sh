#!/bin/sh
# platform: macOS-only -- expands the built pkg with pkgutil and unpacks its payloads with cpio
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
: "${SHIPYARD_SCRIPTS:=/usr/local/mavergreen/shipyard/share/cmake/MavericksShipyard/scripts}"
pkg=""
for p in dist/longboat-*.pkg; do [ -f "$p" ] && pkg=$p; done
[ -n "$pkg" ] || { echo "SKIP: no dist/longboat-*.pkg; run build/package.sh"; exit 77; }
ver=${pkg#dist/longboat-}
ver=${ver%.pkg}

T=$(mktemp -d "${TMPDIR:-/tmp}/longboat-payload.XXXXXX")
trap 'rm -rf "$T"' EXIT
pkgutil --expand "$pkg" "$T/x" >/dev/null 2>&1 || { echo "FAIL: cannot expand $pkg" >&2; exit 1; }
mkdir "$T/p"
find "$T/x" -type f -name Payload > "$T/payloads"
while IFS= read -r payload; do
  gzip -dc "$payload" > "$T/raw" 2>/dev/null || { echo "FAIL: cannot decompress $payload" >&2; exit 1; }
  (cd "$T/p" && cpio -id --quiet < "$T/raw") >/dev/null 2>&1 || { echo "FAIL: cannot unpack $payload" >&2; exit 1; }
done < "$T/payloads"
L="$T/p/usr/local/mavergreen/longboat"

fail=0
check() {
  if "$@"; then echo "ok: $1"; else echo "FAIL: $1" >&2; fail=1; fi
}

test_payload_has_cli() {
  [ -f "$L/bin/longboat" ] || return 1
  for f in $(cd "$root/src" && ls *.sh) VERSION SOURCE_DATE_EPOCH; do
    [ -f "$L/libexec/longboat/$f" ] || return 1
  done
  [ "$(cat "$L/libexec/longboat/VERSION")" = "$ver" ]
}

# spec: src/webkit.sh lb_wk_dir -- the pkg ships the WebKit pins as pins/webkit.tsv, and each set's recipe and
#       manifest under webkit/<short>/, unchanged
test_payload_has_webkit_sets() {
  cmp -s "$L/libexec/longboat/pins/webkit.tsv" "$root/webkit/pins.tsv" || return 1
  for d in "$root"/webkit/*/; do
    s=$(basename "$d")
    cmp -s "$L/libexec/longboat/webkit/$s/recipe" "$d/recipe" && cmp -s "$L/libexec/longboat/webkit/$s/manifest" "$d/manifest" || return 1
  done
}

# spec: src/devtools.sh lb_dt_pins -- the pkg ships Longboat's own Xcode and CLT pins, unchanged, where
#       devtools.sh looks for them
test_payload_has_devtools_pins() {
  cmp -s "$L/libexec/longboat/pins/xcode.tsv" "$root/xcode/pins.tsv" \
    && cmp -s "$L/libexec/longboat/pins/clt.tsv" "$root/clt/pins.tsv"
}

# spec: docs/longboat.1 -- the pkg ships the manual page where the mavergreen helper links share/man from
test_payload_has_manpage() {
  cmp -s "$L/share/man/man1/longboat.1" "$root/docs/longboat.1"
}

test_payload_has_installmedia() {
  f="$L/libexec/longboat/installmedia"
  [ -f "$f" ] || { echo "no libexec/longboat/installmedia in the payload" >&2; return 1; }
  [ "$(stat -f '%Lp' "$f")" = 755 ] || { echo "installmedia is mode $(stat -f '%Lp' "$f"), want 755" >&2; return 1; }
  file -b "$f" | grep -q '^Mach-O 64-bit.*x86_64' \
    || { echo "installmedia is $(file -b "$f"), want a thin x86_64 Mach-O" >&2; return 1; }
}

test_shipped_copies_match_digest() {
  sh build/shipyard-scripts.sh digest "$L/libexec/longboat/shipyard" > "$T/digest" || return 1
  diff components/shipyard/scripts.sha256 "$T/digest" >&2
}

test_no_sdk_bytes() {
  (cd "$T/p" && find . -print) | grep -E '\.sdk/|\.sdk\.tar\.' > "$T/sdkhits" || true
  [ ! -s "$T/sdkhits" ]
}

test_shipyard_version_staged() {
  [ "$(cat "$L/libexec/longboat/SHIPYARD_VERSION")" = "$(sed 's/^v//' components/shipyard/version)" ]
}

test_installed_cli_runs() {
  mkdir "$T/lbroot"
  ( unset LONGBOAT_SHIPYARD_DIR; LONGBOAT_ROOT="$T/lbroot" sh "$L/bin/longboat" sdk list ) > "$T/list" 2>"$T/listerr" || { cat "$T/listerr" >&2; return 1; }
  grep -qx '10.9 sdk10-9 available' "$T/list"
}

test_installed_cli_help() {
  ( unset LONGBOAT_SHIPYARD_DIR; sh "$L/bin/longboat" --help ) >/dev/null 2>&1
}

test_farm_symlink_runs() {
  mkdir -p "$T/p/usr/local/mavergreen/bin" "$T/lbroot2"
  ln -s ../longboat/bin/longboat "$T/p/usr/local/mavergreen/bin/longboat"
  ( unset LONGBOAT_SHIPYARD_DIR; LONGBOAT_ROOT="$T/lbroot2" sh "$T/p/usr/local/mavergreen/bin/longboat" sdk list ) > "$T/list2" 2>"$T/listerr2" || { cat "$T/listerr2" >&2; return 1; }
  grep -qx '10.9 sdk10-9 available' "$T/list2" \
    && ( unset LONGBOAT_SHIPYARD_DIR; sh "$T/p/usr/local/mavergreen/bin/longboat" --help ) >/dev/null 2>&1
}

component_version() {
  for info in "$1"/PackageInfo "$1"/*/PackageInfo; do
    [ -f "$info" ] || continue
    tr '\n' ' ' < "$info" | sed -n "s/.*<pkg-info[^>]* identifier=\"$2\"[^>]*>.*/&/p" \
      | sed -n 's/.*<pkg-info[^>]* version="\([^"]*\)".*/\1/p'
  done
}

test_base_is_the_packaging_shipyards() {
  mkdir "$T/base"
  sh "$SHIPYARD_SCRIPTS/build-base-component.sh" --out "$T/base/base.pkg" >/dev/null 2>&1 || return 1
  pkgutil --expand "$T/base/base.pkg" "$T/base/x" >/dev/null 2>&1 || return 1
  want="$(component_version "$T/base/x" dev.mavergreen.base)"
  got="$(component_version "$T/x" dev.mavergreen.base)"
  [ -n "$want" ] && [ "$want" = "$got" ] \
    || { echo "the base component carries the packaging shipyard's helper, so it must carry that shipyard's version ($want), not the pin's; got '$got'" >&2; return 1; }
}

test_shipped_set_installs() {
  mkdir -p "$T/sdk/src/MacOSX10.9.sdk/usr/include" "$T/sdk/src/MacOSX10.9.sdk/usr/lib" "$T/sdk/served" "$T/sdk/home"
  echo "int x;" > "$T/sdk/src/MacOSX10.9.sdk/usr/include/stdio.h"
  echo "stub" > "$T/sdk/src/MacOSX10.9.sdk/usr/lib/libSystem.dylib"
  COPYFILE_DISABLE=1 tar cJf "$T/sdk/served/MacOSX10.9.sdk.tar.xz" -C "$T/sdk/src" MacOSX10.9.sdk
  sha=$(shasum -a 256 < "$T/sdk/served/MacOSX10.9.sdk.tar.xz" | cut -c1-64)
  out="$T/sdk/dist with space"
  # spec: src/install.sh lb_own_epoch -- the shipped set stamps the pkg with no git and no SOURCE_DATE_EPOCH,
  #       as on an owner's Mac outside any repo
  # platform: 10.9's env has no -u
  ( cd "$T/sdk/home" && unset LONGBOAT_SHIPYARD_DIR LONGBOAT_VERSION MAVERGREEN_PRODUCT_NAMES SOURCE_DATE_EPOCH \
    && HOME="$T/sdk/home" \
    MAVERICKS_SDK_URL="file://$T/sdk/served/MacOSX10.9.sdk.tar.xz" MAVERICKS_SDK_SHA256="$sha" \
    sh "$L/bin/longboat" install 10.9 --pkg-only "$out" ) > "$T/sdk/out" 2> "$T/sdk/err" \
    || { cat "$T/sdk/err" >&2; echo "the shipped scripts alone could not build an SDK pkg" >&2; return 1; }
  [ "$(cat "$T/sdk/out")" = "$out/sdk10-9-$ver.pkg" ] && [ -f "$out/sdk10-9-$ver.pkg" ] || return 1
  facts="$(sh "$SHIPYARD_SCRIPTS/artifact-facts.sh" "$out" "$ver" "$root")" || return 1
  printf '%s\n' "$facts" | sh "$SHIPYARD_SCRIPTS/check-artifact-conformance.sh" >&2
}

check test_payload_has_cli
check test_payload_has_webkit_sets
check test_payload_has_devtools_pins
check test_payload_has_manpage
check test_payload_has_installmedia
check test_base_is_the_packaging_shipyards
check test_shipped_set_installs
check test_shipped_copies_match_digest
check test_no_sdk_bytes
check test_shipyard_version_staged
check test_installed_cli_runs
check test_installed_cli_help
check test_farm_symlink_runs
exit "$fail"
