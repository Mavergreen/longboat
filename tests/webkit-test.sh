#!/bin/sh
# platform: host-agnostic
# spec: src/webkit.sh -- longboat webkit list and lb_wk_resolve offer the period WebKit sets Longboat's own pins
#       (webkit/pins.tsv) name, by OS or by version, a set being offered only when the copied registry has its
#       short name. Fixture pins point at file:// URLs; a stub registry stands in, so nothing needs root.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
LB="$root/src/longboat"
: "${SHIPYARD_SCRIPTS:=/usr/local/mavergreen/shipyard/share/cmake/MavericksShipyard/scripts}"
LONGBOAT_SHIPYARD_DIR="${LONGBOAT_SHIPYARD_DIR:-$SHIPYARD_SCRIPTS}"
export LONGBOAT_SHIPYARD_DIR

T=$(mktemp -d "${TMPDIR:-/tmp}/longboat-webkit.XXXXXX")
trap 'rm -rf "$T"' EXIT
fail=0

mkdir -p "$T/served" "$T/pins" "$T/root"
echo "pretend 10.9 WebKit" > "$T/served/RecoveryHDUpdate.pkg"
echo "pretend 10.6 WebKit" > "$T/served/MacOSXUpdCombo10.6.8.dmg"
sha() { shasum -a 256 < "$T/served/$1" | cut -c1-64; }
tab="$(printf '\t')"
{
  echo "# fixture"
  echo "9537.78.2${tab}webkit9537-78-2${tab}RecoveryHDUpdate.pkg${tab}file://$T/served/RecoveryHDUpdate.pkg${tab}$(sha RecoveryHDUpdate.pkg)${tab}20${tab}100000000${tab}10.9"
  echo "6534.59.10${tab}webkit6534-59-10${tab}MacOSXUpdCombo10.6.8.dmg${tab}file://$T/served/MacOSXUpdCombo10.6.8.dmg${tab}$(sha MacOSXUpdCombo10.6.8.dmg)${tab}20${tab}200000000${tab}10.6"
} > "$T/pins/webkit.tsv"
{
  echo "webkit9537-78-2 dev.mavergreen.longboat.webkit9537-78-2 longboat"
  echo "webkit6534-59-10 dev.mavergreen.longboat.webkit6534-59-10 longboat"
} > "$T/registry"
LONGBOAT_PINS_DIR="$T/pins"
MAVERGREEN_PRODUCT_NAMES="$T/registry"
LONGBOAT_ROOT="$T/root"
export LONGBOAT_PINS_DIR MAVERGREEN_PRODUCT_NAMES LONGBOAT_ROOT

check() {
  if "$@"; then echo "ok: $1"; else echo "FAIL: $1" >&2; fail=1; fi
}

lb() { rc=0; sh "$LB" "$@" >"$T/out" 2>"$T/err" || rc=$?; }
# spec: src/webkit.sh -- the resolver is a function the verbs call; a subshell sources the libraries to call one
wk() { rc=0; ( LIBEXEC="$root/src"; . "$root/src/devtools.sh"; . "$root/src/webkit.sh"; "$@" ) >"$T/out" 2>"$T/err" || rc=$?; }

test_list_shows_sets_with_their_os() {
  lb webkit list
  [ "$rc" -eq 0 ] && grep -qx '9537.78.2 webkit9537-78-2 10.9 available' "$T/out" \
    && grep -qx '6534.59.10 webkit6534-59-10 10.6 available' "$T/out" \
    || { echo "exit $rc, out '$(cat "$T/out")', err '$(cat "$T/err")'" >&2; return 1; }
}

test_list_says_installed() {
  mkdir -p "$T/root/usr/local/mavergreen/webkit9537-78-2" && : > "$T/root/usr/local/mavergreen/webkit9537-78-2/mavergreen.plist"
  lb webkit list
  rm -rf "$T/root/usr/local/mavergreen/webkit9537-78-2"
  grep -qx '9537.78.2 webkit9537-78-2 10.9 installed' "$T/out" || { echo "out '$(cat "$T/out")'" >&2; return 1; }
}

test_os_resolves_to_its_set() {
  wk lb_wk_resolve 10.9
  [ "$rc" -eq 0 ] && [ "$(cat "$T/out")" = 9537.78.2 ] || { echo "exit $rc, out '$(cat "$T/out")'" >&2; return 1; }
  wk lb_wk_resolve 9537.78.2
  [ "$rc" -eq 0 ] && [ "$(cat "$T/out")" = 9537.78.2 ] || { echo "exit $rc, out '$(cat "$T/out")'" >&2; return 1; }
  wk lb_wk_resolve 10.6
  [ "$rc" -eq 0 ] && [ "$(cat "$T/out")" = 6534.59.10 ] || { echo "exit $rc, out '$(cat "$T/out")'" >&2; return 1; }
}

test_unknown_os_lists_the_offered() {
  wk lb_wk_resolve 10.8
  [ "$rc" -eq 2 ] && grep -q '10\.6' "$T/err" && grep -q '10\.9' "$T/err" && [ ! -s "$T/out" ] \
    || { echo "exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

test_unregistered_set_is_not_offered() {
  grep -v webkit6534 "$T/registry" > "$T/registry2"
  rc=0
  MAVERGREEN_PRODUCT_NAMES="$T/registry2" sh "$LB" webkit list >"$T/out" 2>"$T/err" || rc=$?
  [ "$rc" -eq 0 ] && ! grep -q 6534 "$T/out" && grep -q 9537 "$T/out" || { echo "list: exit $rc, out '$(cat "$T/out")'" >&2; return 1; }
  rc=0
  ( LIBEXEC="$root/src"; MAVERGREEN_PRODUCT_NAMES="$T/registry2"; . "$root/src/devtools.sh"; . "$root/src/webkit.sh"; lb_wk_resolve 10.6 ) >"$T/out" 2>"$T/err" || rc=$?
  [ "$rc" -eq 2 ] && [ ! -s "$T/out" ] || { echo "resolve: exit $rc, out '$(cat "$T/out")'" >&2; return 1; }
}

test_dir_prefers_the_override_then_libexec_then_the_checkout() {
  wk env LONGBOAT_WEBKIT_DIR="$T/wk" sh -c '. "$1/src/devtools.sh"; . "$1/src/webkit.sh"; LIBEXEC="$1/src"; lb_wk_dir webkit9537-78-2' sh "$root"
  [ "$(cat "$T/out")" = "$T/wk/webkit9537-78-2" ] || { echo "override: '$(cat "$T/out")'" >&2; return 1; }
  mkdir -p "$T/lx/webkit/webkit9537-78-2"
  wk env LIBEXEC="$T/lx" sh -c '. "$1/src/webkit.sh"; lb_wk_dir webkit9537-78-2' sh "$root"
  [ "$(cat "$T/out")" = "$T/lx/webkit/webkit9537-78-2" ] || { echo "libexec: '$(cat "$T/out")'" >&2; return 1; }
  wk env LIBEXEC="$T/none" sh -c '. "$1/src/webkit.sh"; lb_wk_dir webkit9537-78-2' sh "$root"
  [ "$(cat "$T/out")" = "$T/none/../webkit/webkit9537-78-2" ] || { echo "checkout: '$(cat "$T/out")'" >&2; return 1; }
}

test_help_names_webkit() {
  sh "$LB" --help > "$T/out"
  grep -q '^  webkit ' "$T/out" \
    && sh "$LB" webkit --help | grep -q 'usage: longboat webkit list' \
    && sh "$LB" --help webkit | grep -qF 'longboat webkit fetch <os-or-version> [--into DIR]'
}

for t in test_list_shows_sets_with_their_os test_list_says_installed test_os_resolves_to_its_set \
  test_unknown_os_lists_the_offered test_unregistered_set_is_not_offered \
  test_dir_prefers_the_override_then_libexec_then_the_checkout test_help_names_webkit; do
  check "$t"
done
exit "$fail"
