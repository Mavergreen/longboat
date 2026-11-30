#!/bin/sh
# platform: host-agnostic
# spec: src/devtools.sh -- longboat xcode and longboat clt list, fetch and uninstall what Longboat's own pins
#       (xcode/pins.tsv, clt/pins.tsv) offer, a version being offered only when the copied registry has its
#       short name; and the free-space and minimum-OS checks install runs before it downloads anything.
#       Fixture pins point at file:// URLs; stub id, uname, df and sw_vers stand in, so nothing needs root.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
LB="$root/src/longboat"
: "${SHIPYARD_SCRIPTS:=/usr/local/mavergreen/shipyard/share/cmake/MavericksShipyard/scripts}"
LONGBOAT_SHIPYARD_DIR="${LONGBOAT_SHIPYARD_DIR:-$SHIPYARD_SCRIPTS}"
export LONGBOAT_SHIPYARD_DIR

T=$(mktemp -d "${TMPDIR:-/tmp}/longboat-devtools.XXXXXX")
trap 'rm -rf "$T"' EXIT
fail=0

mkdir -p "$T/served" "$T/pins" "$T/bin/root" "$T/bin/linux" "$T/bin/darwin" "$T/root/usr/local/bin"
echo "pretend Xcode 6.2" > "$T/served/Xcode_6.2.dmg"
echo "pretend Xcode 5.1.1" > "$T/served/Xcode_5.1.1.dmg"
echo "pretend executables" > "$T/served/CLTools_Executables_OSX109.pkg"
echo "pretend devsdk" > "$T/served/DevSDK_OSX109.pkg"
sha() { shasum -a 256 < "$T/served/$1" | cut -c1-64; }
tab="$(printf '\t')"
{
  echo "# fixture"
  echo "6.2${tab}xcode6-2${tab}file://$T/served/Xcode_6.2.dmg${tab}$(sha Xcode_6.2.dmg)${tab}18${tab}6000000000${tab}10.9.4"
  echo "5.1.1${tab}xcode5-1-1${tab}file://$T/served/Xcode_5.1.1.dmg${tab}$(sha Xcode_5.1.1.dmg)${tab}20${tab}5000000000${tab}10.8.4"
} > "$T/pins/xcode.tsv"
{
  echo "6.2${tab}clt6-2${tab}CLTools_Executables_OSX109${tab}file://$T/served/CLTools_Executables_OSX109.pkg${tab}$(sha CLTools_Executables_OSX109.pkg)${tab}20${tab}218095616${tab}10.9"
  echo "6.2${tab}clt6-2${tab}DevSDK_OSX109${tab}file://$T/served/DevSDK_OSX109.pkg${tab}$(sha DevSDK_OSX109.pkg)${tab}15${tab}196296704${tab}10.9"
} > "$T/pins/clt.tsv"
{
  echo "xcode6-2 dev.mavergreen.longboat.xcode6-2 longboat"
  echo "clt6-2 dev.mavergreen.longboat.clt6-2 longboat"
} > "$T/registry"
LONGBOAT_PINS_DIR="$T/pins"
MAVERGREEN_PRODUCT_NAMES="$T/registry"
LONGBOAT_ROOT="$T/root"
SHIPYARD_FETCH_BACKOFF=0
SHIPYARD_FETCH_TRIES=1
export LONGBOAT_PINS_DIR MAVERGREEN_PRODUCT_NAMES LONGBOAT_ROOT SHIPYARD_FETCH_BACKOFF SHIPYARD_FETCH_TRIES

printf '#!/bin/sh\necho 0\n' > "$T/bin/root/id"
printf '#!/bin/sh\necho Linux\n' > "$T/bin/linux/uname"
printf '#!/bin/sh\necho Darwin\n' > "$T/bin/darwin/uname"
cat > "$T/root/usr/local/bin/mavergreen" <<EOS
#!/bin/sh
printf '%s\n' "\$*" > "$T/helper.argv"
EOS
chmod 755 "$T/bin/root/id" "$T/bin/linux/uname" "$T/bin/darwin/uname" "$T/root/usr/local/bin/mavergreen"

check() {
  if "$@"; then echo "ok: $1"; else echo "FAIL: $1" >&2; fail=1; fi
}

lb() { rc=0; sh "$LB" "$@" >"$T/out" 2>"$T/err" || rc=$?; }
# spec: src/devtools.sh -- the checks are functions install calls; a subshell sources the library to call one
dt() { rc=0; ( LIBEXEC="$root/src"; . "$root/src/devtools.sh"; "$@" ) >"$T/out" 2>"$T/err" || rc=$?; }

test_xcode_list_offers_registered_only() {
  lb xcode list
  [ "$rc" -eq 0 ] && [ "$(cat "$T/out")" = "6.2 xcode6-2 available" ] \
    || { echo "exit $rc, out '$(cat "$T/out")', err '$(cat "$T/err")'" >&2; return 1; }
}

test_list_says_installed() {
  mkdir -p "$T/root/usr/local/mavergreen/xcode6-2" && : > "$T/root/usr/local/mavergreen/xcode6-2/mavergreen.plist"
  lb xcode list
  rm -rf "$T/root/usr/local/mavergreen/xcode6-2"
  [ "$(cat "$T/out")" = "6.2 xcode6-2 installed" ] || { echo "out '$(cat "$T/out")'" >&2; return 1; }
}

test_list_fails_when_the_registry_cannot_answer() {
  rc=0
  LONGBOAT_SHIPYARD_DIR="$T/nowhere" sh "$LB" xcode list >"$T/out" 2>"$T/err" || rc=$?
  [ "$rc" -eq 1 ] && grep -q "$T/nowhere" "$T/err" || { echo "exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

test_clt_list_one_line_per_version() {
  lb clt list
  [ "$(cat "$T/out")" = "6.2 clt6-2 available" ] || { echo "out '$(cat "$T/out")' err '$(cat "$T/err")'" >&2; return 1; }
}

test_fetch_prints_the_verified_path() {
  lb xcode fetch 6.2 --into "$T/d1"
  [ "$rc" -eq 0 ] && [ "$(tail -n 1 "$T/out")" = "$T/d1/Xcode_6.2.dmg" ] && cmp -s "$T/d1/Xcode_6.2.dmg" "$T/served/Xcode_6.2.dmg" \
    || { echo "exit $rc, out '$(cat "$T/out")', err '$(cat "$T/err")'" >&2; return 1; }
}

test_clt_fetch_gets_both_pkgs() {
  lb clt fetch 6.2 --into "$T/d2"
  [ "$rc" -eq 0 ] && [ "$(cat "$T/out")" = "$T/d2/CLTools_Executables_OSX109.pkg
$T/d2/DevSDK_OSX109.pkg" ] || { echo "exit $rc, out '$(cat "$T/out")', err '$(cat "$T/err")'" >&2; return 1; }
}

# spec: 2026-11-29-longboat-xcode-design plan Review Focus 1 -- a bad cached file is never trusted: it is deleted and downloaded afresh, in the same run
test_fetch_replaces_a_bad_cached_file() {
  mkdir -p "$T/d3" && echo tampered > "$T/d3/Xcode_6.2.dmg"
  lb xcode fetch 6.2 --into "$T/d3"
  [ "$rc" -eq 0 ] && cmp -s "$T/d3/Xcode_6.2.dmg" "$T/served/Xcode_6.2.dmg" && grep -q 'not the pinned' "$T/err" \
    || { echo "exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

test_fetch_refuses_a_bad_download() {
  rc=0
  mkdir -p "$T/badpins"
  awk -F '\t' -v OFS='\t' '{ $4 = "0000000000000000000000000000000000000000000000000000000000000000"; print }' "$T/pins/xcode.tsv" > "$T/badpins/xcode.tsv"
  LONGBOAT_PINS_DIR="$T/badpins" sh "$LB" xcode fetch 6.2 --into "$T/d3b" >"$T/out" 2>"$T/err" || rc=$?
  [ "$rc" -eq 1 ] && [ ! -e "$T/d3b/Xcode_6.2.dmg" ] && grep -q 'not the pinned' "$T/err" \
    || { echo "exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

# spec: src/devtools.sh lb_dt_fetch -- an interrupted download's temporary file (shipyard's .<name>.XXXXXX) is
#       swept once it is a day old: a live download keeps touching its file
test_fetch_sweeps_stale_partial_downloads() {
  mkdir -p "$T/d6"
  : > "$T/d6/.Xcode_6.2.dmg.OLDOLD"; touch -t 202001010000 "$T/d6/.Xcode_6.2.dmg.OLDOLD"
  : > "$T/d6/.Xcode_6.2.dmg.NEWNEW"
  lb xcode fetch 6.2 --into "$T/d6"
  [ "$rc" -eq 0 ] && [ ! -e "$T/d6/.Xcode_6.2.dmg.OLDOLD" ] && [ -e "$T/d6/.Xcode_6.2.dmg.NEWNEW" ] \
    || { echo "exit $rc, left: $(ls -a "$T/d6")" >&2; return 1; }
}

test_fetch_unknown_version() {
  lb xcode fetch 4.6 --into "$T/d4"
  [ "$rc" -eq 2 ] && grep -q "no Xcode for version '4.6'; offered: 6.2" "$T/err" \
    || { echo "exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

test_fetch_usage() {
  lb xcode fetch 6.2
  [ "$rc" -eq 2 ] && grep -q 'usage: longboat xcode fetch <version> --into DIR' "$T/err" \
    || { echo "exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

test_fetch_works_off_macos() {
  rc=0
  PATH="$T/bin/linux:$PATH" sh "$LB" xcode fetch 6.2 --into "$T/d5" >"$T/out" 2>"$T/err" || rc=$?
  [ "$rc" -eq 0 ] && [ -f "$T/d5/Xcode_6.2.dmg" ] || { echo "exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

test_space_refuses_with_the_number() {
  mkdir -p "$T/bin/lowdisk"
  printf '#!/bin/sh\necho "Filesystem 1024-blocks Used Available Capacity Mounted on"\necho "/dev/disk0s2 100000000 99000000 1000000 99%% /"\n' > "$T/bin/lowdisk/df"
  chmod 755 "$T/bin/lowdisk/df"
  rc=0
  PATH="$T/bin/lowdisk:$PATH" dt lb_dt_space 6000000000 "$T"
  [ "$rc" -eq 1 ] && grep -q "needs 24 GB free in $T, has 1 GB" "$T/err" \
    || { echo "exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

test_space_passes_with_room() {
  mkdir -p "$T/bin/bigdisk"
  printf '#!/bin/sh\necho "Filesystem 1024-blocks Used Available Capacity Mounted on"\necho "/dev/disk0s2 100000000 1000000 99000000 1%% /"\n' > "$T/bin/bigdisk/df"
  chmod 755 "$T/bin/bigdisk/df"
  PATH="$T/bin/bigdisk:$PATH" dt lb_dt_space 6000000000 "$T" "$T/served"
  [ "$rc" -eq 0 ] || { echo "exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

test_min_os_refuses() {
  mkdir -p "$T/bin/old"
  printf '#!/bin/sh\necho 10.9.3\n' > "$T/bin/old/sw_vers"; chmod 755 "$T/bin/old/sw_vers"
  PATH="$T/bin/old:$PATH" dt lb_dt_min_os "Xcode 6.2" 10.9.4
  [ "$rc" -eq 1 ] && grep -q 'Xcode 6.2 needs OS X 10.9.4 or later; this Mac has 10.9.3' "$T/err" \
    || { echo "exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

test_min_os_passes() {
  mkdir -p "$T/bin/new"
  printf '#!/bin/sh\necho 10.15.7\n' > "$T/bin/new/sw_vers"; chmod 755 "$T/bin/new/sw_vers"
  PATH="$T/bin/new:$PATH" dt lb_dt_min_os "Xcode 6.2" 10.9.4
  [ "$rc" -eq 0 ] || { echo "exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

test_uninstall_runs_the_helper() {
  mkdir -p "$T/root/usr/local/mavergreen/xcode6-2" && : > "$T/root/usr/local/mavergreen/xcode6-2/mavergreen.plist"
  rm -f "$T/helper.argv"
  rc=0
  PATH="$T/bin/root:$T/bin/darwin:$PATH" sh "$LB" xcode uninstall 6.2 >"$T/out" 2>"$T/err" || rc=$?
  rm -rf "$T/root/usr/local/mavergreen/xcode6-2"
  [ "$rc" -eq 0 ] && [ "$(cat "$T/helper.argv" 2>/dev/null)" = "uninstall xcode6-2" ] \
    || { echo "exit $rc, argv '$(cat "$T/helper.argv" 2>/dev/null)', err '$(cat "$T/err")'" >&2; return 1; }
}

test_uninstall_not_installed() {
  rc=0
  PATH="$T/bin/root:$T/bin/darwin:$PATH" sh "$LB" clt uninstall 6.2 >"$T/out" 2>"$T/err" || rc=$?
  [ "$rc" -eq 1 ] && grep -q 'the Command Line Tools 6.2 are not installed' "$T/err" \
    || { echo "exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

test_uninstall_needs_root() {
  rc=0
  PATH="$T/bin/darwin:$PATH" sh "$LB" xcode uninstall 6.2 >"$T/out" 2>"$T/err" || rc=$?
  [ "$(id -u)" -eq 0 ] && return 0
  [ "$rc" -eq 2 ] && grep -q 'sudo longboat xcode uninstall 6.2' "$T/err" \
    || { echo "exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

test_uninstall_is_macos_only() {
  rc=0
  PATH="$T/bin/root:$T/bin/linux:$PATH" sh "$LB" xcode uninstall 6.2 >"$T/out" 2>"$T/err" || rc=$?
  [ "$rc" -eq 2 ] && grep -q 'needs macOS' "$T/err" || { echo "exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

test_help_names_the_nouns() {
  sh "$LB" --help > "$T/out"
  grep -q '^  xcode ' "$T/out" && grep -q '^  clt ' "$T/out" \
    && sh "$LB" xcode --help | grep -q 'usage: longboat xcode list' \
    && sh "$LB" clt --help | grep -q 'longboat clt install <version> \[--pkg-only DIR\] \[--system \[--reinstall\]\]' \
    && sh "$LB" --help xcode | grep -q 'usage: longboat xcode list'
}

# spec: src/devtools.sh lb_dt_detach_under -- a run killed outright (no trap) leaves a Recovery-shaped pair attached,
#       the inner image on the outer's volume; the next run's sweep detaches the inner first, then the outer, and
#       removes the dir. hdiutil lists the outer first, so the order is the helper's, not the listing's.
test_stale_work_dir_with_nested_images_is_swept() {
  [ "$(uname -s)" = Darwin ] || { echo "skip: test_stale_work_dir_with_nested_images_is_swept needs hdiutil" >&2; return 0; }
  _s="$T/sweep"
  mkdir -p "$_s/tmp" "$_s/base/x" "$_s/meta" "$_s/bin"
  echo x > "$_s/base/x/f"
  # platform: guarded macOS-only call -- uname -s is Darwin
  hdiutil create -quiet -srcfolder "$_s/base" -volname 'Sweep Base' -format UDZO "$_s/meta/Base.dmg" || return 1
  # platform: guarded macOS-only call -- uname -s is Darwin
  hdiutil create -quiet -srcfolder "$_s/meta" -volname 'Sweep Meta' -format UDZO "$_s/Meta.dmg" || return 1
  _dead=99999; while kill -0 "$_dead" 2>/dev/null; do _dead=$((_dead - 1)); done
  _w="$_s/tmp/longboat-webkit.$_dead.ABCDEF"
  mkdir -p "$_w/mnt/layer.A/1" "$_w/mnt/layer.A/2"
  # platform: guarded macOS-only call -- uname -s is Darwin
  hdiutil attach -quiet -readonly -nobrowse -noverify -noautoopen -mountpoint "$_w/mnt/layer.A/1" "$_s/Meta.dmg" || return 1
  # platform: guarded macOS-only call -- uname -s is Darwin
  hdiutil attach -quiet -readonly -nobrowse -noverify -noautoopen -mountpoint "$_w/mnt/layer.A/2" \
    "$_w/mnt/layer.A/1/Base.dmg" || return 1
  cat > "$_s/bin/hdiutil" <<EOS
#!/bin/sh
[ "\$1" != detach ] || printf '%s\n' "\$*" >> "$_s/detaches"
exec /usr/bin/hdiutil "\$@"
EOS
  chmod 755 "$_s/bin/hdiutil"
  rc=0
  ( PATH="$_s/bin:$PATH"; TMPDIR="$_s/tmp"; LIBEXEC="$root/src"; . "$root/src/devtools.sh"
    lb_dt_workdir webkit >/dev/null ) >"$T/out" 2>"$T/err" || rc=$?
  _p="$(cd "$_s" && pwd -P)"
  # platform: guarded macOS-only call -- the test returns early unless uname -s is Darwin
  _left="$(/usr/bin/hdiutil info | grep -F "$_p/" | grep '^/dev/' || true)"
  printf '%s\n' "$_left" | awk -F '\t' 'NF > 2 { print $NF }' | sort -r | while IFS= read -r _m; do
    # platform: guarded macOS-only call -- the test returns early unless uname -s is Darwin
    /usr/bin/hdiutil detach -quiet -force "$_m" 2>/dev/null || true
  done
  [ "$rc" -eq 0 ] && [ -z "$_left" ] && [ ! -d "$_w" ] \
    || { echo "exit $rc, left attached '$_left', dir there: $([ -d "$_w" ] && echo yes)" >&2; return 1; }
  head -n 1 "$_s/detaches" | grep -q 'layer\.A/2$' || { echo "detached in this order: $(cat "$_s/detaches")" >&2; return 1; }
}

for t in test_xcode_list_offers_registered_only test_list_says_installed test_list_fails_when_the_registry_cannot_answer \
  test_clt_list_one_line_per_version test_fetch_prints_the_verified_path test_clt_fetch_gets_both_pkgs \
  test_fetch_replaces_a_bad_cached_file test_fetch_refuses_a_bad_download test_fetch_sweeps_stale_partial_downloads test_fetch_unknown_version test_fetch_usage test_fetch_works_off_macos \
  test_space_refuses_with_the_number test_space_passes_with_room test_min_os_refuses test_min_os_passes \
  test_uninstall_runs_the_helper test_uninstall_not_installed test_uninstall_needs_root test_uninstall_is_macos_only \
  test_help_names_the_nouns test_stale_work_dir_with_nested_images_is_swept; do
  check "$t"
done
exit "$fail"
