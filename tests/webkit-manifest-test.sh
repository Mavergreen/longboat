#!/bin/sh
# platform: host-agnostic
# spec: build/webkit-manifest.sh -- the maintainer script fetches a set's pinned files, assembles it unchecked and writes
#       its manifest from the tree, keeping the leading # comment block of the one there; a short name the registry
#       lacks is registered for that run only, and any other answer from product-name.sh refuses; a binary a no-macho
#       layer dropped that nothing supplies refuses and leaves the manifest as it was. The fixture set is
#       tests/lib/webkit-fixture.sh's.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
. "$root/tests/lib/webkit-fixture.sh"
WM="$root/build/webkit-manifest.sh"

check() {
  if "$@"; then echo "ok: $1"; else echo "FAIL: $1" >&2; fail=1; fi
}
said() { echo "exit $rc, err '$(cat "$T/err")'" >&2; }
# spec: build/webkit-manifest.sh -- wm <wk dir> <args...>: the script on a copy of the fixture's recipe dir
wm() { _w="$1"; shift; rc=0; LONGBOAT_WEBKIT_DIR="$_w" sh "$WM" "$@" >"$T/out" 2>"$T/err" || rc=$?; }
copywk() { rm -rf "$1"; mkdir -p "$1"; cp -R "$T/wk/$SHORT" "$1/$SHORT"; }
body() { grep -v '^#' "$1"; }

test_writes_the_manifest_and_keeps_the_comment_block() {
  copywk "$T/m1"
  { printf '# a maintainer'"'"'s first line\n# and a second\n'; body "$T/wk/$SHORT/manifest" | sed '1d'; } \
    > "$T/m1/$SHORT/manifest"
  wm "$T/m1" "$SHORT" "$T/c1"
  [ "$rc" -eq 0 ] || { said; return 1; }
  [ "$(head -n 2 "$T/m1/$SHORT/manifest")" = "$(printf '# a maintainer'"'"'s first line\n# and a second')" ] \
    || { echo "comment block lost: $(head -n 3 "$T/m1/$SHORT/manifest")" >&2; return 1; }
  [ "$(grep -c '^#' "$T/m1/$SHORT/manifest")" -eq 2 ] || { echo "comment block doubled" >&2; return 1; }
  body "$T/wk/$SHORT/manifest" | diff - "$(body "$T/m1/$SHORT/manifest" > "$T/m1.body"; echo "$T/m1.body")" >&2 \
    || { echo "the written manifest is not the tree's" >&2; return 1; }
  [ -f "$T/c1/Base.pkg" ] && [ -f "$T/c1/Update.pkg" ] || { echo "nothing cached in $T/c1" >&2; return 1; }
  [ -z "$(ls -A "$TMPDIR" | grep '^longboat-' || true)" ] || { echo "left in TMPDIR: $(ls -A "$TMPDIR")" >&2; return 1; }
}

test_writes_a_first_manifest() {
  copywk "$T/m2"
  rm "$T/m2/$SHORT/manifest"
  wm "$T/m2" "$SHORT" "$T/c2"
  [ "$rc" -eq 0 ] || { said; return 1; }
  body "$T/wk/$SHORT/manifest" | diff - "$T/m2/$SHORT/manifest" >&2
}

test_an_unregistered_set_is_registered_for_the_run_only() {
  copywk "$T/m3"
  echo "other dev.mavergreen.other other" > "$T/bare-registry"
  cp "$T/bare-registry" "$T/bare-registry.before"
  rc=0
  LONGBOAT_WEBKIT_DIR="$T/m3" MAVERGREEN_PRODUCT_NAMES="$T/bare-registry" sh "$WM" "$SHORT" "$T/c3" >"$T/out" 2>"$T/err" || rc=$?
  [ "$rc" -eq 0 ] && grep -q 'registered for this run only' "$T/err" || { said; return 1; }
  cmp -s "$T/bare-registry" "$T/bare-registry.before" || { echo "the registry was changed" >&2; return 1; }
}

test_a_registry_that_cannot_answer_refuses() {
  copywk "$T/m4"
  cp "$T/m4/$SHORT/manifest" "$T/m4.before"
  rc=0
  LONGBOAT_WEBKIT_DIR="$T/m4" MAVERGREEN_PRODUCT_NAMES="$T/no-such-registry" sh "$WM" "$SHORT" "$T/c4" >"$T/out" 2>"$T/err" || rc=$?
  [ "$rc" -eq 1 ] && grep -q 'cannot say whether' "$T/err" && [ ! -e "$T/c4" ] || { said; return 1; }
  cmp -s "$T/m4/$SHORT/manifest" "$T/m4.before" || { echo "the manifest was changed" >&2; return 1; }
}

test_an_unsupplied_binary_refuses() {
  copywk "$T/m5"
  printf 'layer Base.pkg Payload no-macho\ntake %s/Fake.framework\n' "$FW" > "$T/m5/$SHORT/recipe"
  cp "$T/m5/$SHORT/manifest" "$T/m5.before"
  wm "$T/m5" "$SHORT" "$T/c5"
  [ "$rc" -ne 0 ] && grep -q "no layer supplies $FW/Fake.framework/Versions/A/Fake" "$T/err" || { said; return 1; }
  cmp -s "$T/m5/$SHORT/manifest" "$T/m5.before" || { echo "the manifest was changed" >&2; return 1; }
  [ -z "$(ls -A "$TMPDIR" | grep '^longboat-' || true)" ] || { echo "left in TMPDIR: $(ls -A "$TMPDIR")" >&2; return 1; }
}

test_usage() {
  wm "$T/wk"
  [ "$rc" -eq 2 ] && grep -q 'usage: build/webkit-manifest.sh' "$T/err" || { said; return 1; }
  wm "$T/wk" webkit1-2-3
  [ "$rc" -eq 1 ] && grep -q 'pins no webkit1-2-3' "$T/err" || { said; return 1; }
}

for t in test_writes_the_manifest_and_keeps_the_comment_block test_writes_a_first_manifest \
  test_an_unregistered_set_is_registered_for_the_run_only test_a_registry_that_cannot_answer_refuses \
  test_an_unsupplied_binary_refuses test_usage; do
  check "$t"
done
exit "$fail"
