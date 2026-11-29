#!/bin/sh
# platform: host-agnostic
# spec: src/webkit.sh -- lb_wk_overlay merges a layer dir into the tree as Apple's Installer writes (a later file
#       replaces an earlier one, a path through an earlier directory symlink is written through it, a symlink out
#       of the tree is refused), dropping Mach-O files from a no-macho layer; lb_wk_unsupplied names a dropped path
#       nothing supplied and no drop line excuses; lb_wk_manifest prints the tree's manifest and lb_wk_check
#       compares the tree with one. Every fixture has a Web Clip.wdgt path holding a space.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
: "${SHIPYARD_SCRIPTS:=/usr/local/mavergreen/shipyard/share/cmake/MavericksShipyard/scripts}"
LONGBOAT_SHIPYARD_DIR="${LONGBOAT_SHIPYARD_DIR:-$SHIPYARD_SCRIPTS}"
export LONGBOAT_SHIPYARD_DIR

T=$(mktemp -d "${TMPDIR:-/tmp}/longboat-wkoverlay.XXXXXX")
trap 'rm -rf "$T"' EXIT
fail=0
umask 022
mkdir -p "$T/tmp"
TMPDIR="$T/tmp"
export TMPDIR
tab="$(printf '\t')"

check() {
  if "$@"; then echo "ok: $1"; else echo "FAIL: $1" >&2; fail=1; fi
}

# spec: src/webkit.sh -- the overlay and manifest functions, from a subshell that sources the libraries
wk() {
  rc=0
  ( LIBEXEC="$root/src"; . "$root/src/devtools.sh"; . "$root/src/webkit.sh"; "$@" ) >"$T/out" 2>"$T/err" || rc=$?
}

# spec: src/webkit.sh lb_wk_overlay -- an overlay the test needs to succeed, its own failure reported, never hidden by
#       the next one's exit
ov() {
  wk lb_wk_overlay "$@"
  [ "$rc" -eq 0 ] || { echo "overlay $2: exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

FW=System/Library/Frameworks
WC="Library/Widgets/Web Clip.wdgt"

# spec: src/webkit.sh lb_wk_overlay -- a fat Mach-O is cafebabe and then anything
macho() { printf '\312\376\272\276padding-for-a-fat-binary' > "$1"; chmod 755 "$1"; }

# spec: src/webkit.sh lb_wk_overlay -- a layer dir as lb_wk_layer leaves one: a framework with its symlinks, and the
#       widget
mklayer() {
  mkdir -p "$1/$FW/F.framework/Versions/A/Resources" "$1/$WC/Contents/MacOS"
  ln -s A "$1/$FW/F.framework/Versions/Current"
  ln -s Versions/Current/Resources "$1/$FW/F.framework/Resources"
  echo plist > "$1/$FW/F.framework/Versions/A/Resources/Info.plist"
  echo js > "$1/$WC/x.js"
}

test_later_file_replaces_earlier() {
  mklayer "$T/r1"
  mkdir -p "$T/r2/$WC"
  echo newer > "$T/r2/$WC/x.js"
  ov "$T/rt" "$T/r1" 0 || return 1
  wk lb_wk_overlay "$T/rt" "$T/r2" 0
  [ "$rc" -eq 0 ] && [ "$(cat "$T/rt/$WC/x.js")" = newer ] \
    && [ "$(cat "$T/rt/$FW/F.framework/Versions/A/Resources/Info.plist")" = plist ] \
    || { echo "exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

test_write_through_directory_symlink() {
  mklayer "$T/s1"
  mkdir -p "$T/s2/$FW/F.framework/Resources"
  echo new > "$T/s2/$FW/F.framework/Resources/new.plist"
  ov "$T/st" "$T/s1" 0 || return 1
  wk lb_wk_overlay "$T/st" "$T/s2" 0
  _f="$T/st/$FW/F.framework"
  [ "$rc" -eq 0 ] || { echo "exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
  [ -h "$_f/Resources" ] && [ "$(readlink "$_f/Resources")" = Versions/Current/Resources ] \
    && [ -h "$_f/Versions/Current" ] && [ "$(readlink "$_f/Versions/Current")" = A ] \
    || { echo "a symlink was replaced" >&2; ls -lR "$_f" >&2; return 1; }
  [ -f "$_f/Versions/A/Resources/new.plist" ] && [ ! -h "$_f/Versions/A/Resources/new.plist" ] \
    && [ "$(cat "$_f/Versions/A/Resources/new.plist")" = new ] \
    || { echo "new.plist is not in Versions/A/Resources" >&2; return 1; }
}

# spec: src/webkit.sh lb_wk_overlay -- a layer symlink to an absolute path or climbing past the root, at the top,
#       nested, or turned outward by a .. after another of the layer's links, is refused when its layer is overlaid,
#       even as the first layer into an empty tree where its dir would move whole; nothing is written, in the tree or
#       outside it
test_overlay_refuses_an_escaping_symlink() {
  mkdir -p "$T/outside"
  for _k in abs up nested via etc dangling chained resumed; do
    rm -rf "$T/e1" "$T/et"
    mkdir -p "$T/e1/$WC" "$T/e1/a/b"
    echo inside > "$T/e1/$WC/first"
    case "$_k" in
      abs) ln -s "$T/outside" "$T/e1/$WC/Evil" ;;
      up) ln -s ../../../../outside "$T/e1/$WC/Evil" ;;
      nested) ln -s ../../../outside "$T/e1/a/b/Evil" ;;
      via) ln -s ../../.. "$T/e1/a/b/Up" ;;
      etc) ln -s /etc "$T/e1/etc" ;;
      dangling) ln -s nothing/../../../../outside "$T/e1/a/b/Evil" ;;
      chained) ln -s .. "$T/e1/a/b/Up"; ln -s Up/../.. "$T/e1/a/b/Evil" ;;
      resumed) ln -s ../.. "$T/e1/a/b/Up"; ln -s nothing/../Up/../.. "$T/e1/a/b/Evil" ;;
    esac
    wk lb_wk_overlay "$T/et" "$T/e1" 0
    [ "$rc" -eq 1 ] && grep -q "refusing" "$T/err" \
      || { echo "$_k: exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
    [ ! -e "$T/et" ] || [ -z "$(ls -A "$T/et")" ] || { echo "$_k: wrote into the tree" >&2; return 1; }
    [ -z "$(ls -A "$T/outside")" ] || { echo "$_k: wrote outside the tree: $(ls -A "$T/outside")" >&2; return 1; }
  done
  # spec: src/webkit.sh lb_wk_overlay -- a link back into the tree through .. is no escape
  rm -rf "$T/e1" "$T/et"
  mkdir -p "$T/e1/a/b" "$T/e1/c"
  ln -s ../../c "$T/e1/a/b/ok"
  ln -s ../missing "$T/e1/a/dangles"
  ov "$T/et" "$T/e1" 0 || return 1
}

# spec: src/webkit.sh lb_wk_overlay -- a later layer that replaces a link an earlier one's link runs through, so that
#       the earlier one now leads out of the tree, is refused too
test_overlay_refuses_a_link_a_later_layer_turns_outward() {
  mkdir -p "$T/outside" "$T/c1/z/y" "$T/c2"
  ln -s z/y "$T/c1/b"
  ln -s b/../.. "$T/c1/a"
  ln -s z "$T/c2/b"
  ov "$T/ct" "$T/c1" 0 || return 1
  wk lb_wk_overlay "$T/ct" "$T/c2" 0
  [ "$rc" -eq 1 ] && grep -q "refusing" "$T/err" && grep -q "a," "$T/err" \
    || { echo "exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
  [ -z "$(ls -A "$T/outside")" ] || { echo "wrote outside the tree" >&2; return 1; }
}

# spec: src/webkit.sh lb_wk_overlay -- a loop of symlinks is refused as a loop, not as an escape
test_overlay_refuses_a_symlink_loop() {
  mkdir -p "$T/l1/a"
  ln -s y "$T/l1/a/x"
  ln -s x "$T/l1/a/y"
  wk lb_wk_overlay "$T/lt" "$T/l1" 0
  [ "$rc" -eq 1 ] && grep -q "refusing a/[xy].*loop of symlinks" "$T/err" && ! grep -q "outside" "$T/err" \
    && [ ! -e "$T/lt" ] || { echo "exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

# spec: src/webkit.sh lb_wk_overlay -- a file in a no-macho layer that cannot be read is no proof it is not a Mach-O
test_unreadable_file_in_no_macho_layer_fails() {
  if [ "$(id -u)" -eq 0 ]; then echo "skip: test_unreadable_file_in_no_macho_layer_fails needs a non-root user"; return 0; fi
  mkdir -p "$T/q1/$WC/Contents/MacOS"
  macho "$T/q1/$WC/Contents/MacOS/Web Clip"
  chmod 000 "$T/q1/$WC/Contents/MacOS/Web Clip"
  wk lb_wk_overlay "$T/qt" "$T/q1" 1
  [ "$rc" -eq 1 ] && grep -qF "$WC/Contents/MacOS/Web Clip" "$T/err" \
    || { echo "exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

test_no_macho_drops_binaries_keeps_resources() {
  mklayer "$T/m1"
  macho "$T/m1/$FW/F.framework/Versions/A/F"
  ln -s Versions/Current/F "$T/m1/$FW/F.framework/F"
  macho "$T/m1/$WC/Contents/MacOS/Web Clip"
  printf '\376\355\372\317thin' > "$T/m1/$WC/Contents/MacOS/thin64"
  wk lb_wk_overlay "$T/mt" "$T/m1" 1
  _f="$T/mt/$FW/F.framework"
  [ "$rc" -eq 0 ] || { echo "exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
  [ ! -e "$_f/Versions/A/F" ] && [ ! -e "$T/mt/$WC/Contents/MacOS/Web Clip" ] \
    && [ ! -e "$T/mt/$WC/Contents/MacOS/thin64" ] || { echo "a Mach-O was kept" >&2; return 1; }
  [ -f "$_f/Versions/A/Resources/Info.plist" ] && [ -h "$_f/F" ] && [ -h "$_f/Resources" ] \
    && [ "$(cat "$T/mt/$WC/x.js")" = js ] || { echo "a resource or symlink was lost" >&2; return 1; }
  _want="$(printf '%s\n' "$FW/F.framework/Versions/A/F" "$WC/Contents/MacOS/Web Clip" "$WC/Contents/MacOS/thin64" \
    | LC_ALL=C sort)"
  [ "$(LC_ALL=C sort "$T/mt.dropped")" = "$_want" ] || { echo "dropped:" >&2; cat "$T/mt.dropped" >&2; return 1; }
  # spec: src/webkit.sh lb_wk_overlay -- without no-macho, a Mach-O is an ordinary file
  mklayer "$T/m2"
  macho "$T/m2/$FW/F.framework/Versions/A/F"
  wk lb_wk_overlay "$T/mt2" "$T/m2" 0
  [ "$rc" -eq 0 ] && [ -f "$T/mt2/$FW/F.framework/Versions/A/F" ] && [ ! -e "$T/mt2.dropped" ] \
    || { echo "no-macho 0: exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

# spec: src/webkit.sh lb_wk_overlay -- a binary a no-macho layer drops is never kept as an earlier layer's
test_no_macho_drop_removes_the_earlier_binary() {
  mkdir -p "$T/b1/$WC/Contents/MacOS" "$T/b2/$WC/Contents/MacOS"
  macho "$T/b1/$WC/Contents/MacOS/Web Clip"
  macho "$T/b2/$WC/Contents/MacOS/Web Clip"
  ov "$T/bt" "$T/b1" 0 || return 1
  [ -f "$T/bt/$WC/Contents/MacOS/Web Clip" ] || { echo "layer 1 left no binary" >&2; return 1; }
  wk lb_wk_overlay "$T/bt" "$T/b2" 1
  [ "$rc" -eq 0 ] && [ ! -e "$T/bt/$WC/Contents/MacOS/Web Clip" ] \
    || { echo "exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

recipe_with() {
  {
    printf 'layer\tRecoveryHDUpdate.pkg\tRecoveryHDMeta.dmg>BaseSystem.dmg\tno-macho\n'
    printf 'take\t%s\n' "$WC"
    for _d in "$@"; do printf 'drop\t%s\tSafari supplies no such binary\n' "$_d"; done
    printf 'layer\tSafari.pkg\t\t\n'
  } > "$T/recipe"
}

test_unsupplied_binary_fails_unless_dropped() {
  mklayer "$T/u1"
  macho "$T/u1/$FW/F.framework/Versions/A/F"
  macho "$T/u1/$WC/Contents/MacOS/Web Clip"
  mkdir -p "$T/u2/$FW/F.framework/Versions/A"
  macho "$T/u2/$FW/F.framework/Versions/A/F"
  ov "$T/ut" "$T/u1" 1 || return 1
  ov "$T/ut" "$T/u2" 0 || return 1
  recipe_with
  wk lb_wk_unsupplied "$T/ut" "$T/recipe"
  [ "$rc" -eq 1 ] && grep -qF "$WC/Contents/MacOS/Web Clip" "$T/err" \
    && ! grep -q "Versions/A/F" "$T/err" || { echo "no drop: exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
  recipe_with "$WC/Contents/MacOS/Web Clip"
  wk lb_wk_unsupplied "$T/ut" "$T/recipe"
  [ "$rc" -eq 0 ] || { echo "dropped: exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
  # spec: src/webkit.sh lb_wk_unsupplied -- a drop line names the whole path, not a prefix of it
  recipe_with "$WC/Contents/MacOS/Web"
  wk lb_wk_unsupplied "$T/ut" "$T/recipe"
  [ "$rc" -eq 1 ] || { echo "prefix: exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

# spec: src/webkit.sh lb_wk_manifest -- a tree with each kind of entry, a path with a space in every kind
mkfinal() {
  rm -rf "$1"
  mklayer "$1"
  printf '#!/bin/sh\n' > "$1/$WC/Contents/MacOS/Web Clip"
  chmod 755 "$1/$WC/Contents/MacOS/Web Clip"
  ln -s "Contents/MacOS/Web Clip" "$1/$WC/Web Clip link"
  mkdir -p "$1/$WC/Empty Dir"
}

test_manifest_round_trips_a_path_with_spaces() {
  mkfinal "$T/final"
  wk lb_wk_manifest "$T/final"
  [ "$rc" -eq 0 ] || { echo "manifest: exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
  cp "$T/out" "$T/manifest"
  _sha="$(printf '#!/bin/sh\n' | { shasum -a 256 2>/dev/null || sha256sum; } | cut -c1-64)"
  grep -qxF "f${tab}x${tab}${_sha}${tab}$WC/Contents/MacOS/Web Clip" "$T/manifest" \
    && grep -qxF "l${tab}Contents/MacOS/Web Clip${tab}$WC/Web Clip link" "$T/manifest" \
    && grep -qxF "d${tab}$WC/Empty Dir" "$T/manifest" \
    && grep -qxF "d${tab}$WC" "$T/manifest" \
    && grep -qxF "l${tab}A${tab}$FW/F.framework/Versions/Current" "$T/manifest" \
    && grep -q "^f${tab}-${tab}[0-9a-f]\{64\}${tab}$WC/x.js\$" "$T/manifest" \
    || { echo "manifest:" >&2; cat "$T/manifest" >&2; return 1; }
  [ "$(awk -F '\t' '{ print $NF }' "$T/manifest")" = "$(awk -F '\t' '{ print $NF }' "$T/manifest" | LC_ALL=C sort)" ] \
    && [ "$(wc -l < "$T/manifest" | tr -d ' ')" -eq "$(cd "$T/final" && find . ! -name . | wc -l | tr -d ' ')" ] \
    || { echo "unsorted or incomplete:" >&2; cat "$T/manifest" >&2; return 1; }
  wk lb_wk_check "$T/final" "$T/manifest"
  [ "$rc" -eq 0 ] || { echo "check: exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

# spec: src/webkit.sh lb_wk_manifest, build/webkit-reference.sh -- given paths, only the lines of those entries and all
#       under them, with their parent dirs, as the whole tree's manifest has them; a path the tree lacks gives no line;
#       a path that is a symlink is listed as one, never followed. So a clean OS's root lists like an assembled set.
test_manifest_of_some_paths() {
  mkfinal "$T/some"
  mkdir -p "$T/some/Other/Deep"
  echo other > "$T/some/Other/Deep/o"
  ln -s Other/Deep "$T/some/Linked"
  wk lb_wk_manifest "$T/some"
  [ "$rc" -eq 0 ] || { echo "manifest: exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
  awk -F '\t' '$NF ~ /^Library(\/|$)/ || $NF == "Linked"' "$T/out" > "$T/some.want"
  wk lb_wk_manifest "$T/some" "$WC" Library/Widgets/Missing Linked "$WC/Contents"
  [ "$rc" -eq 0 ] || { echo "manifest of paths: exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
  diff "$T/some.want" "$T/out" >&2 || { echo "the listing differs from the whole manifest's lines" >&2; return 1; }
}

test_check_reports_each_kind_of_difference() {
  mkfinal "$T/diff"
  wk lb_wk_manifest "$T/diff"
  cp "$T/out" "$T/dmanifest"
  echo extra > "$T/diff/$WC/extra file"
  rm "$T/diff/$FW/F.framework/Versions/A/Resources/Info.plist"
  echo changed > "$T/diff/$WC/x.js"
  rm "$T/diff/$WC/Web Clip link"
  ln -s elsewhere "$T/diff/$WC/Web Clip link"
  chmod 644 "$T/diff/$WC/Contents/MacOS/Web Clip"
  wk lb_wk_check "$T/diff" "$T/dmanifest"
  [ "$rc" -eq 1 ] || { echo "exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
  _err="$(cat "$T/err")"
  for _want in "+f${tab}-${tab}*${tab}$WC/extra file" "-f${tab}-${tab}*${tab}$FW/F.framework/Versions/A/Resources/Info.plist" \
    "-f${tab}-${tab}*${tab}$WC/x.js" "+f${tab}-${tab}*${tab}$WC/x.js" \
    "-l${tab}Contents/MacOS/Web Clip${tab}$WC/Web Clip link" "+l${tab}elsewhere${tab}$WC/Web Clip link" \
    "-f${tab}x${tab}*${tab}$WC/Contents/MacOS/Web Clip" "+f${tab}-${tab}*${tab}$WC/Contents/MacOS/Web Clip"; do
    printf '%s\n' "$_err" | while IFS= read -r _line; do
      case "$_line" in $_want) echo hit ;; esac
    done | grep -q hit || { echo "no line like '$_want' in:" >&2; printf '%s\n' "$_err" >&2; return 1; }
  done
  # spec: src/webkit.sh lb_wk_check -- only the first ten differences
  for _i in 1 2 3 4 5 6 7 8 9 10 11 12; do echo "$_i" > "$T/diff/$WC/more $_i"; done
  wk lb_wk_check "$T/diff" "$T/dmanifest"
  [ "$rc" -eq 1 ] && [ "$(grep -c '^[-+]' "$T/err")" -eq 10 ] \
    || { echo "ten: exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

test_manifest_ignores_comment_block() {
  mkfinal "$T/cmt"
  wk lb_wk_manifest "$T/cmt"
  { printf '# checked against a clean 10.9.5 image\n# Web Clip.wdgt differs: an update supplies it\n'
    cat "$T/out"; } > "$T/cmanifest"
  wk lb_wk_check "$T/cmt" "$T/cmanifest"
  [ "$rc" -eq 0 ] || { echo "exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

# spec: src/webkit.sh lb_wk_check -- a line the committed manifest holds twice is a difference, not a match
test_check_notices_a_duplicated_line() {
  mkfinal "$T/dup"
  wk lb_wk_manifest "$T/dup"
  { cat "$T/out"; grep "x.js\$" "$T/out"; } > "$T/dupmanifest"
  wk lb_wk_check "$T/dup" "$T/dupmanifest"
  [ "$rc" -eq 1 ] && grep -q "^-f.*x.js\$" "$T/err" || { echo "exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

for t in test_later_file_replaces_earlier test_write_through_directory_symlink \
  test_overlay_refuses_an_escaping_symlink test_overlay_refuses_a_link_a_later_layer_turns_outward test_overlay_refuses_a_symlink_loop \
  test_unreadable_file_in_no_macho_layer_fails test_no_macho_drops_binaries_keeps_resources \
  test_no_macho_drop_removes_the_earlier_binary test_unsupplied_binary_fails_unless_dropped \
  test_manifest_round_trips_a_path_with_spaces test_manifest_of_some_paths test_check_reports_each_kind_of_difference \
  test_manifest_ignores_comment_block test_check_notices_a_duplicated_line; do
  check "$t"
done
exit "$fail"
