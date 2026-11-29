#!/bin/sh
# platform: host-agnostic
# spec: build/webkit-reference.sh -- a set's manifest against a clean OS: list writes, in the manifest's line format,
#       the reference root's entries at the set's paths (the recipe's takes no other take holds, with their parent
#       dirs) and nothing else; compare prints each line that differs, - for the manifest's and + for the reference's,
#       from a root or from a listing list wrote, and exits 1 on any difference. The fixture set is written here.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d "${TMPDIR:-/tmp}/longboat-wkref.XXXXXX")
trap 'rm -rf "$T"' EXIT
fail=0
umask 022
mkdir -p "$T/tmp"
TMPDIR="$T/tmp"
export TMPDIR
tab="$(printf '\t')"
REF="$root/build/webkit-reference.sh"
FW=System/Library/Frameworks
WC="Library/Widgets/Web Clip.wdgt"
SHORT=webkit9537-78-2

check() {
  if "$@"; then echo "ok: $1"; else echo "FAIL: $1" >&2; fail=1; fi
}
said() { echo "exit $rc, out '$(cat "$T/out")', err '$(cat "$T/err")'" >&2; }
ref() { rc=0; LONGBOAT_WEBKIT_DIR="$T/wk" sh "$REF" "$@" >"$T/out" 2>"$T/err" || rc=$?; }

# spec: build/webkit-reference.sh -- a clean OS's root: the set's paths, a header take inside one of them, and an
#       untaken sibling framework that no listing may hold
mkos() {
  mkdir -p "$1/$FW/Fake.framework/Versions/A/Headers" "$1/$FW/Untaken.framework" "$1/$WC"
  ln -s A "$1/$FW/Fake.framework/Versions/Current"
  ln -s Versions/Current/Headers "$1/$FW/Fake.framework/Headers"
  echo '/* h */' > "$1/$FW/Fake.framework/Versions/A/Headers/Fake.h"
  printf 'bin' > "$1/$FW/Fake.framework/Versions/A/Fake"
  chmod 755 "$1/$FW/Fake.framework/Versions/A/Fake"
  echo js > "$1/$WC/clip.js"
  echo no > "$1/$FW/Untaken.framework/u"
}
mkos "$T/set"
mkdir -p "$T/wk/$SHORT"
cat > "$T/wk/$SHORT/recipe" <<EOS
layer Base.pkg Payload
take $FW/Fake.framework
take${tab}$WC
layer Headers.pkg Payload
take $FW/Fake.framework/Versions/A/Headers
EOS
rm -rf "$T/set/$FW/Untaken.framework"
{ echo "# the fixture's manifest"
  ( LIBEXEC="$root/src"; . "$root/src/devtools.sh"; . "$root/src/webkit.sh"; lb_wk_manifest "$T/set" ) || exit 1
} > "$T/wk/$SHORT/manifest" || { echo "FAIL: cannot make the fixture manifest" >&2; exit 1; }

test_list_holds_the_set_paths_only() {
  mkos "$T/os1"
  ref list "$SHORT" "$T/os1"
  [ "$rc" -eq 0 ] || { said; return 1; }
  grep -v '^#' "$T/wk/$SHORT/manifest" | diff - "$T/out" >&2 || { echo "the listing is not the set's manifest" >&2; return 1; }
}

test_same_os_matches() {
  mkos "$T/os2"
  ref "$SHORT" "$T/os2"
  [ "$rc" -eq 0 ] && [ ! -s "$T/out" ] || { said; return 1; }
}

test_differences_are_named() {
  mkos "$T/os3"
  echo changed > "$T/os3/$WC/clip.js"
  echo extra > "$T/os3/$WC/locversion.plist"
  rm "$T/os3/$FW/Fake.framework/Versions/A/Headers/Fake.h"
  ref "$SHORT" "$T/os3"
  [ "$rc" -eq 1 ] || { said; return 1; }
  [ "$(wc -l < "$T/out" | tr -d ' ')" -eq 4 ] \
    && grep -q "^-f${tab}-${tab}[0-9a-f]*${tab}$FW/Fake.framework/Versions/A/Headers/Fake.h\$" "$T/out" \
    && grep -q "^-f.*${tab}$WC/clip.js\$" "$T/out" && grep -q "^+f.*${tab}$WC/clip.js\$" "$T/out" \
    && grep -q "^+f.*${tab}$WC/locversion.plist\$" "$T/out" || { said; return 1; }
}

test_a_listing_compares_as_its_root() {
  mkos "$T/os4"
  echo changed > "$T/os4/$WC/clip.js"
  ref list "$SHORT" "$T/os4"
  [ "$rc" -eq 0 ] || { said; return 1; }
  cp "$T/out" "$T/listing"
  ref "$SHORT" "$T/os4"
  cp "$T/out" "$T/from-root"
  ref "$SHORT" "$T/listing"
  [ "$rc" -eq 1 ] && diff "$T/from-root" "$T/out" >&2 && [ -s "$T/out" ] || { said; return 1; }
}

test_usage() {
  ref
  [ "$rc" -eq 2 ] || { said; return 1; }
  ref "$SHORT" "$T/nothing-here"
  [ "$rc" -eq 1 ] && grep -q 'neither a listing nor a dir' "$T/err" || { said; return 1; }
}

for t in test_list_holds_the_set_paths_only test_same_os_matches test_differences_are_named \
  test_a_listing_compares_as_its_root test_usage; do
  check "$t"
done
exit "$fail"
