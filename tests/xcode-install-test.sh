#!/bin/sh
# platform: macOS-only -- makes a real .dmg with hdiutil, builds real pkgs through shipyard's stevedore seams and
#           reads them with pkgutil
# spec: src/xcode.sh lb_xcode_install -- install checks space, fetches the pinned .dmg, copies Xcode.app out of
#       it, checks Apple's signature on the copy, builds the pkg and installs it. A stub codesign stands in
#       for Apple's signature, which a fixture cannot carry; stub id, df and installer stand in, so nothing
#       here needs root.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
LB="$root/src/longboat"
: "${SHIPYARD_SCRIPTS:=/usr/local/mavergreen/shipyard/share/cmake/MavericksShipyard/scripts}"

T=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/longboat-xcode.XXXXXX")" && pwd)
trap 'hdiutil info | awk -v t="$T" "index(\$0, t) == 1 { print \$1 }" | while read -r d; do hdiutil detach -force "$d" >/dev/null 2>&1; done; rm -rf "$T"' EXIT
fail=0
# spec: the cache, work and output paths may hold spaces; pin URLs may not (tests/devtools-pins-test.sh)
mkdir -p "$T/tmp space"
TMPDIR="$T/tmp space"
export TMPDIR

if [ -z "${LONGBOAT_SHIPYARD_DIR:-}" ]; then
  (cd "$root" && sh build/shipyard-scripts.sh extract "$(cat components/shipyard/version)" "$T/shipyard") >/dev/null \
    || { echo "FAIL: cannot extract the pinned shipyard" >&2; exit 1; }
  LONGBOAT_SHIPYARD_DIR="$T/shipyard"
fi
export LONGBOAT_SHIPYARD_DIR

# spec: 2026-11-29-longboat-xcode-design -- the fixture: a .dmg holding a tiny Xcode.app, pinned by its real sha256
mkdir -p "$T/dmgsrc/Xcode.app/Contents/MacOS" "$T/served" "$T/pins" "$T/bin/codesign-ok" "$T/bin/codesign-bad" \
  "$T/bin/user" "$T/bin/root" "$T/bin/lowdisk" "$T/bin/installer-ok"
printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.apple.dt.Xcode</string></dict></plist>\n' \
  > "$T/dmgsrc/Xcode.app/Contents/Info.plist"
printf '#!/bin/sh\necho Xcode\n' > "$T/dmgsrc/Xcode.app/Contents/MacOS/Xcode"
chmod 755 "$T/dmgsrc/Xcode.app/Contents/MacOS/Xcode"
# spec: src/devtools.sh lb_dt_unlink -- Apple's Xcode holds hard links, which the family's pkg builder refuses
ln "$T/dmgsrc/Xcode.app/Contents/MacOS/Xcode" "$T/dmgsrc/Xcode.app/Contents/MacOS/xcode-link"
# spec: src/devtools.sh lb_dt_split -- three platforms of 40 KB each, one with a space in its name, so a
#       50000-byte part limit needs three parts
for p in One Two "Three Space"; do
  mkdir -p "$T/dmgsrc/Xcode.app/Contents/Developer/Platforms/$p.platform"
  dd if=/dev/zero of="$T/dmgsrc/Xcode.app/Contents/Developer/Platforms/$p.platform/blob" bs=1000 count=40 2>/dev/null
done
hdiutil create -quiet -srcfolder "$T/dmgsrc" -volname Xcode -format UDZO -ov "$T/served/Xcode_6.2.dmg"
SHA=$(shasum -a 256 < "$T/served/Xcode_6.2.dmg" | cut -c1-64)
printf '6.2\txcode6-2\tfile://%s\t%s\t%s\t%s\t10.9.4\n' "$T/served/Xcode_6.2.dmg" "$SHA" \
  "$(wc -c < "$T/served/Xcode_6.2.dmg" | tr -d ' ')" 100000 > "$T/pins/xcode.tsv"
echo "xcode6-2 dev.mavergreen.longboat.xcode6-2 longboat" > "$T/registry"

# spec: 2026-11-29-longboat-xcode-design -- stubs: codesign logs its argv one per line and exits 0 or 1
for v in ok bad; do
  rc=0; [ "$v" = ok ] || rc=1
  printf '#!/bin/sh\nfor a in "$@"; do printf "%%s\\n" "$a"; done > "%s/codesign.argv"\nexit %s\n' "$T" "$rc" > "$T/bin/codesign-$v/codesign"
done
printf '#!/bin/sh\necho 501\n' > "$T/bin/user/id"
printf '#!/bin/sh\necho 0\n' > "$T/bin/root/id"
printf '#!/bin/sh\necho "Filesystem 1024-blocks Used Available Capacity Mounted on"\necho "/dev/disk0s2 100 99 1 99%% /"\n' > "$T/bin/lowdisk/df"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" > "%s/installer.argv"\necho "installer: The install was successful."\n' "$T" > "$T/bin/installer-ok/installer"
chmod 755 "$T"/bin/*/*

LONGBOAT_PINS_DIR="$T/pins"
MAVERGREEN_PRODUCT_NAMES="$T/registry"
LONGBOAT_VERSION=20261129.1
LONGBOAT_ROOT="$T/root space"
STEVEDORE_CACHE="$T/stevedore"
export LONGBOAT_PINS_DIR MAVERGREEN_PRODUCT_NAMES LONGBOAT_VERSION LONGBOAT_ROOT STEVEDORE_CACHE

check() {
  if "$@"; then echo "ok: $1"; else echo "FAIL: $1" >&2; fail=1; fi
}

# spec: 2026-11-29-longboat-xcode-design -- xi <PATH prefix> <args...>: longboat xcode install, its exit status in $rc
xi() { _p="$1"; shift; rc=0; PATH="$_p:$PATH" sh "$LB" xcode install "$@" >"$T/out" 2>"$T/err" || rc=$?; }

payload() {
  rm -rf "$T/expanded"
  pkgutil --expand "$1" "$T/expanded" || return 1
  comp="$(grep -l 'dev\.mavergreen\.longboat\.xcode6-2' "$T"/expanded/*.pkg/PackageInfo | head -1)"
  [ -n "$comp" ] || { echo "no component names dev.mavergreen.longboat.xcode6-2" >&2; return 1; }
  gzip -dc "$(dirname "$comp")/Payload" | cpio -it 2>/dev/null
}

test_pkg_only_builds_xcode_pkg() {
  xi "$T/bin/codesign-ok" 6.2 --pkg-only "$T/dist space"
  [ "$rc" -eq 0 ] && [ "$(tail -n 1 "$T/out")" = "$T/dist space/xcode6-2-20261129.1.pkg" ] \
    || { echo "exit $rc, out '$(cat "$T/out")', err '$(tail -n 20 "$T/err")'" >&2; return 1; }
  files="$(payload "$T/dist space/xcode6-2-20261129.1.pkg")" || return 1
  printf '%s\n' "$files" | grep -qx './usr/local/mavergreen/xcode6-2/Xcode.app/Contents/Info.plist' \
    && printf '%s\n' "$files" | grep -qx './usr/local/mavergreen/xcode6-2/mavergreen.plist' \
    || { echo "payload: $files" >&2; return 1; }
  stray="$(printf '%s\n' "$files" | grep -v -e '^\.$' -e '^\./usr$' -e '^\./usr/local$' \
    -e '^\./usr/local/mavergreen$' -e '^\./usr/local/mavergreen/xcode6-2\(/\|$\)' || true)"
  [ -z "$stray" ] || { echo "stray payload: $stray" >&2; return 1; }
}

# spec: INGREDIENTS.md -- the Xcode pkg is held to what Longboat declares, as the SDK pkg is
test_pkg_only_is_conformant() {
  [ -f "$T/dist space/xcode6-2-20261129.1.pkg" ] || return 1
  mkdir -p "$T/repo" && cp "$root/INGREDIENTS.md" "$T/repo/INGREDIENTS.md"
  facts="$(sh "$SHIPYARD_SCRIPTS/artifact-facts.sh" "$T/dist space" 20261129.1 "$T/repo")" || return 1
  printf '%s\n' "$facts" | sh "$SHIPYARD_SCRIPTS/check-artifact-conformance.sh"
}

test_codesign_is_asked_for_apple() {
  [ -f "$T/codesign.argv" ] || { echo "codesign never ran" >&2; return 1; }
  grep -qx -- '--verify' "$T/codesign.argv" && grep -qx -- '--deep' "$T/codesign.argv" \
    && grep -qx -- '-R=anchor apple' "$T/codesign.argv" && grep -q '/usr/local/mavergreen/xcode6-2/Xcode.app$' "$T/codesign.argv" \
    || { echo "codesign argv: $(cat "$T/codesign.argv")" >&2; return 1; }
}

test_signature_failure_leaves_nothing() {
  rm -rf "$T/dist2"
  xi "$T/bin/codesign-bad" 6.2 --pkg-only "$T/dist2"
  [ "$rc" -eq 1 ] && grep -q "Apple's signature" "$T/err" || { echo "exit $rc, err '$(tail -n 5 "$T/err")'" >&2; return 1; }
  [ -z "$(ls "$T/dist2"/*.pkg 2>/dev/null)" ] || { echo "a pkg was left" >&2; return 1; }
  ! hdiutil info | grep -q "$T" || { echo "an image is still mounted" >&2; return 1; }
  [ -z "$(ls "$T/tmp space" 2>/dev/null)" ] || { echo "left in TMPDIR: $(ls "$T/tmp space")" >&2; return 1; }
}

test_install_needs_root() {
  xi "$T/bin/user:$T/bin/codesign-ok" 6.2
  [ "$rc" -eq 2 ] && grep -q 'sudo longboat xcode install 6.2' "$T/err" || { echo "exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

test_install_prints_how_to_use_it() {
  xi "$T/bin/root:$T/bin/codesign-ok:$T/bin/installer-ok" 6.2
  [ "$rc" -eq 0 ] && [ "$(cat "$T/out")" = "/usr/local/mavergreen/xcode6-2/Xcode.app
use it with: DEVELOPER_DIR=/usr/local/mavergreen/xcode6-2/Xcode.app/Contents/Developer
its first use may ask you to run: sudo /usr/local/mavergreen/xcode6-2/Xcode.app/Contents/Developer/usr/bin/xcodebuild -license" ] \
    || { echo "exit $rc, out '$(cat "$T/out")', err '$(tail -n 10 "$T/err")'" >&2; return 1; }
  grep -q -- '-pkg .*xcode6-2-20261129.1.pkg -target /' "$T/installer.argv" || { echo "installer argv: $(cat "$T/installer.argv")" >&2; return 1; }
}

test_space_checked_before_download() {
  rm -rf "$T/dist3"
  xi "$T/bin/lowdisk:$T/bin/codesign-ok" 6.2 --pkg-only "$T/dist3"
  [ "$rc" -eq 1 ] && grep -q 'GB free in' "$T/err" && [ ! -e "$T/dist3/cache/Xcode_6.2.dmg" ] \
    || { echo "exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

# spec: 2026-11-29-longboat-xcode-design -- components <pkg>: each component's identifier, in the archive's Distribution order, one per line
components() {
  rm -rf "$T/expanded"
  pkgutil --expand "$1" "$T/expanded" || return 1
  sed -n 's/.*<pkg-ref id="\([^"]*\)".*/\1/p' "$T/expanded/Distribution" | awk '!seen[$0]++'
}

# spec: 2026-11-29-longboat-xcode-design -- comp_files <identifier>: that component's payload, from the last expanded archive
comp_files() {
  c="$(grep -l "identifier=\"$1\"" "$T"/expanded/*.pkg/PackageInfo | head -1)"
  [ -n "$c" ] || return 1
  gzip -dc "$(dirname "$c")/Payload" | cpio -it 2>/dev/null
}

# spec: src/devtools.sh lb_dt_split, shipyard's ruling -- an Xcode over the BOM's 4 GiB per-component cap is split
#       by subtree into <identifier>.part-<N> components, N from 2, each under the limit, with no scripts and
#       disjoint payloads whose union is the whole tree; the first component keeps the product's identity
test_large_xcode_splits_into_parts() {
  rc=0
  # spec: 2026-11-29-longboat-xcode-design final review Minor 1 -- under root's umask 077 the parts' directories still install world-readable, as the main component's do
  (umask 077; PATH="$T/bin/codesign-ok:$PATH" LONGBOAT_PART_BYTES=50000 sh "$LB" xcode install 6.2 --pkg-only "$T/dist split") \
    >"$T/out" 2>"$T/err" || rc=$?
  [ "$rc" -eq 0 ] || { echo "exit $rc, err '$(tail -n 20 "$T/err")'" >&2; return 1; }
  ids="$(components "$T/dist split/xcode6-2-20261129.1.pkg")" || return 1
  [ "$ids" = "dev.mavergreen.base
dev.mavergreen.longboat.xcode6-2
dev.mavergreen.longboat.xcode6-2.part-2
dev.mavergreen.longboat.xcode6-2.part-3
dev.mavergreen.longboat.xcode6-2.part-4" ] || { echo "components: $ids" >&2; return 1; }
  main="$(comp_files dev.mavergreen.longboat.xcode6-2 | grep -v '/$' | sort)"
  p2="$(comp_files dev.mavergreen.longboat.xcode6-2.part-2 | sort)"
  p3="$(comp_files dev.mavergreen.longboat.xcode6-2.part-3 | sort)"
  p4="$(comp_files dev.mavergreen.longboat.xcode6-2.part-4 | sort)"
  all="$(printf '%s\n%s\n%s\n%s\n' "$main" "$p2" "$p3" "$p4" | grep -v '/$' | sort)"
  want="$(cd "$T/dmgsrc" && find Xcode.app -type f | sed 's|^|./usr/local/mavergreen/xcode6-2/|' | sort)"
  missing="$(printf '%s\n' "$want" | while IFS= read -r f; do printf '%s\n' "$all" | grep -qxF "$f" || echo "$f"; done)"
  [ -z "$missing" ] || { echo "the parts together lack: $missing" >&2; return 1; }
  for part in part-2 part-3 part-4; do
    kb="$(sed -n 's/.*installKBytes="\([0-9]*\)".*/\1/p' "$(grep -l "identifier=\"dev.mavergreen.longboat.xcode6-2.$part\"" "$T"/expanded/*.pkg/PackageInfo)")"
    [ "$((kb * 1024))" -le 50000 ] || { echo "$part is $kb KB, over the limit" >&2; return 1; }
    c="$(dirname "$(grep -l "identifier=\"dev.mavergreen.longboat.xcode6-2.$part\"" "$T"/expanded/*.pkg/PackageInfo)")"
    bad="$(gzip -dc "$c/Payload" | cpio -itv 2>/dev/null | awk '/^d/ && $1 != "drwxr-xr-x"')"
    [ -z "$bad" ] || { echo "$part has directories that are not 0755: $bad" >&2; return 1; }
  done
  A=./usr/local/mavergreen/xcode6-2/Xcode.app/Contents
  printf '%s\n' "$main" | grep -qx "$A/Info.plist" && printf '%s\n' "$main" | grep -qx ./usr/local/mavergreen/xcode6-2/mavergreen.plist \
    || { echo "main lacks Info.plist or the manifest: $main" >&2; return 1; }
  printf '%s\n%s\n%s\n' "$p2" "$p3" "$p4" | grep -qx "$A/Developer/Platforms/One.platform/blob" \
    && printf '%s\n%s\n%s\n' "$p2" "$p3" "$p4" | grep -qx "$A/Developer/Platforms/Two.platform/blob" \
    && printf '%s\n%s\n%s\n' "$p2" "$p3" "$p4" | grep -qx "$A/Developer/Platforms/Three Space.platform/blob" \
    || { echo "parts lack a platform: $p2 / $p3 / $p4" >&2; return 1; }
  ! printf '%s\n' "$main" | grep -q 'Platforms/.*blob' || { echo "main still holds a platform" >&2; return 1; }
  printf '%s\n%s\n%s\n' "$p2" "$p3" "$p4" | grep blob | while IFS= read -r f; do
    [ "$(printf '%s\n%s\n%s\n' "$p2" "$p3" "$p4" | grep -cxF "$f")" -eq 1 ] || { echo "$f is in two parts" >&2; exit 1; }
  done || return 1
  for part in part-2 part-3 part-4; do
    d="$(dirname "$(grep -l "identifier=\"dev.mavergreen.longboat.xcode6-2.$part\"" "$T"/expanded/*.pkg/PackageInfo)")"
    [ ! -d "$d/Scripts" ] || { echo "$part carries scripts" >&2; return 1; }
  done
}

test_a_subtree_over_the_limit_refuses() {
  rc=0
  PATH="$T/bin/codesign-ok:$PATH" LONGBOAT_PART_BYTES=30000 sh "$LB" xcode install 6.2 --pkg-only "$T/dist toobig" \
    >"$T/out" 2>"$T/err" || rc=$?
  [ "$rc" -eq 1 ] && grep -q 'One.platform alone is over the' "$T/err" && [ -z "$(ls "$T/dist toobig"/*.pkg 2>/dev/null)" ] \
    || { echo "exit $rc, err '$(tail -n 5 "$T/err")'" >&2; return 1; }
}

# spec: src/devtools.sh lb_dt_sweep_work -- a work dir left by a run that was killed (its pid is gone) is detached
#       and removed by the next run; a live run's is left alone
test_stale_work_dirs_are_swept() {
  dead=99999; while kill -0 "$dead" 2>/dev/null; do dead=$((dead - 1)); done
  mkdir -p "$TMPDIR/longboat-xcode.$dead.ABCDEF/root" "$TMPDIR/longboat-xcode.$$.GHIJKL"
  xi "$T/bin/codesign-ok" 6.2 --pkg-only "$T/dist sweep"
  [ "$rc" -eq 0 ] && [ ! -d "$TMPDIR/longboat-xcode.$dead.ABCDEF" ] && [ -d "$TMPDIR/longboat-xcode.$$.GHIJKL" ] \
    || { echo "exit $rc, TMPDIR: $(ls "$TMPDIR")" >&2; return 1; }
  rmdir "$TMPDIR/longboat-xcode.$$.GHIJKL"
}

test_unknown_version() {
  xi "$T/bin/codesign-ok" 4.6 --pkg-only "$T/dist4"
  [ "$rc" -eq 2 ] && grep -q "no Xcode for version '4.6'" "$T/err" || { echo "exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

test_install_is_macos_only() {
  mkdir -p "$T/bin/linux" && printf '#!/bin/sh\necho Linux\n' > "$T/bin/linux/uname" && chmod 755 "$T/bin/linux/uname"
  xi "$T/bin/linux" 6.2 --pkg-only "$T/dist5"
  [ "$rc" -eq 2 ] && grep -q 'longboat xcode install needs macOS' "$T/err" || { echo "exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

for t in test_pkg_only_builds_xcode_pkg test_pkg_only_is_conformant test_codesign_is_asked_for_apple \
  test_signature_failure_leaves_nothing test_install_needs_root test_install_prints_how_to_use_it \
  test_space_checked_before_download test_large_xcode_splits_into_parts test_a_subtree_over_the_limit_refuses \
  test_stale_work_dirs_are_swept test_unknown_version test_install_is_macos_only; do
  check "$t"
done
exit "$fail"
